"""Schema v12: per-endpoint API list, per-endpoint keys, thinking and web search.

The v12 `ai` group keeps its flat keys so every existing consumer keeps reading
`settings['ai']`, and adds the endpoint list as the authority behind them. These
tests pin the two write paths (endpoint editor vs flat-field caller) and the
per-endpoint key storage.
"""

import json
import sys

import pytest

from service.settings import (AI_DEFAULTS, AI_PROVIDER_DEFAULTS, DEFAULTS,
                              REASONING_EFFORT_MODES, SCHEMA_VERSION,
                              THINKING_MODES, WEB_SEARCH_DEFAULTS,
                              ValidationError, SettingsStore, validate_patch)


def _write(tmp_path, document):
    path = tmp_path / 'settings.json'
    path.write_bytes((json.dumps(document, ensure_ascii=False) + '\n').encode('utf-8'))
    return path


def test_v12_defaults_describe_one_endpoint():
    assert SCHEMA_VERSION >= 12
    ai = DEFAULTS['ai']
    assert type(ai['providers']) is dict
    assert list(ai['providers']) == ['default']
    assert ai['active'] == 'default'
    # The flat keys must already match the active endpoint on a fresh document,
    # otherwise a consumer reading them before any patch sees a stale model.
    entry = ai['providers']['default']
    for key in AI_PROVIDER_DEFAULTS:
        if key == 'embedding':
            continue
        flat = 'provider' if key == 'name' else key
        assert ai[flat] == entry[key], key
    assert ai['web_search'] == WEB_SEARCH_DEFAULTS
    assert ai['thinking'] in THINKING_MODES
    assert ai['reasoning_effort'] in REASONING_EFFORT_MODES


def test_default_vision_model_reuses_the_chat_model():
    """An empty vision_model means "whatever the endpoint's chat model is"."""
    entry = AI_PROVIDER_DEFAULTS
    assert entry['vision_model'] == ''
    assert entry['model'] == 'deepseek-chat'


def test_flat_patch_is_projected_onto_the_active_endpoint(tmp_path):
    store = SettingsStore(tmp_path)
    saved = store.update({'ai': {'model': 'qwen-vl-max', 'temperature': 0.4}})
    assert saved['ai']['model'] == 'qwen-vl-max'
    assert saved['ai']['temperature'] == 0.4
    # The endpoint entry must carry the same values, or a later endpoint edit
    # would silently revert the change.
    entry = saved['ai']['providers']['default']
    assert entry['model'] == 'qwen-vl-max'
    assert entry['temperature'] == 0.4
    assert SettingsStore(tmp_path).settings['ai']['model'] == 'qwen-vl-max'


def test_endpoint_patch_projects_onto_the_flat_keys(tmp_path):
    store = SettingsStore(tmp_path)
    saved = store.update({'ai': {'providers': {'default': {
        'name': 'qwen', 'base_url': 'https://dashscope.example.com',
        'model': 'qwen3-vl', 'vision_model': 'qwen3-vl',
        'thinking': 'enabled', 'reasoning_effort': 'max',
    }}}})
    assert saved['ai']['provider'] == 'qwen'
    assert saved['ai']['model'] == 'qwen3-vl'
    assert saved['ai']['vision_model'] == 'qwen3-vl'
    assert saved['ai']['thinking'] == 'enabled'
    assert saved['ai']['reasoning_effort'] == 'max'
    assert saved['ai']['providers']['default']['base_url'] == 'https://dashscope.example.com'


def test_switching_active_endpoint_switches_the_flat_projection(tmp_path):
    store = SettingsStore(tmp_path)
    store.update({'ai': {'providers': {
        'default': {'model': 'deepseek-chat'},
        'second': {'name': 'backup', 'base_url': 'https://backup.example.com',
                   'model': 'backup-model', 'thinking': 'disabled'},
    }}})
    assert store.settings['ai']['model'] == 'deepseek-chat'
    saved = store.update({'ai': {'active': 'second'}})
    assert saved['ai']['active'] == 'second'
    assert saved['ai']['provider'] == 'backup'
    assert saved['ai']['model'] == 'backup-model'
    assert saved['ai']['thinking'] == 'disabled'
    # Both endpoints stay stored; switching never deletes the other.
    assert set(saved['ai']['providers']) == {'default', 'second'}


def test_endpoint_patch_partial_keeps_siblings(tmp_path):
    store = SettingsStore(tmp_path)
    store.update({'ai': {'model': 'first-model', 'max_tokens': 500}})
    saved = store.update({'ai': {'providers': {'default': {'temperature': 1.1}}}})
    assert saved['ai']['temperature'] == 1.1
    assert saved['ai']['providers']['default']['model'] == 'first-model'
    assert saved['ai']['providers']['default']['max_tokens'] == 500


@pytest.mark.parametrize('patch', [
    {'ai': {'providers': {}}},
    {'ai': {'providers': {'a': {'unknown': 1}}}},
    {'ai': {'providers': {'a': {'base_url': 'ftp://nope'}}}},
    {'ai': {'providers': {'a': {'chat_path': 'v1/chat/completions'}}}},
    {'ai': {'providers': {'a': {'thinking': 'maybe'}}}},
    {'ai': {'providers': {'a': {'reasoning_effort': 'extreme'}}}},
    {'ai': {'providers': {'': {'model': 'x'}}}},
    {'ai': {'providers': {'x' * 65: {'model': 'x'}}}},
])
def test_bad_endpoints_are_rejected(tmp_path, patch):
    store = SettingsStore(tmp_path)
    with pytest.raises(ValidationError):
        store.update(patch)


def test_web_search_validates_engine_and_bounds(tmp_path):
    store = SettingsStore(tmp_path)
    saved = store.update({'ai': {'web_search': {
        'enabled': True, 'engine': 'duckduckgo', 'max_results': 8, 'fetch_pages': True,
    }}})
    assert saved['ai']['web_search'] == {
        'enabled': True, 'engine': 'duckduckgo', 'max_results': 8, 'fetch_pages': True,
    }
    for bad in ({'engine': 'google'}, {'max_results': 0}, {'max_results': 11},
                {'enabled': 'on'}):
        with pytest.raises(ValidationError):
            validate_patch({'ai': {'web_search': bad}})


def test_v11_document_reshapes_the_ai_group(tmp_path):
    """v11 flat ai fields are replaced by the default endpoint (user's choice)."""
    v11 = json.loads(json.dumps(DEFAULTS))
    v11['schema_version'] = 11
    # The v13 island group did not exist in v11 either.
    del v11['island']
    # The v14 balance group did not exist in v11 either.
    del v11['balance']
    # The v15 features group did not exist yet either.
    del v11['features']
    # The v16 dialogue group did not exist in v11 either.
    del v11['dialogue']
    v11['ai'] = {
        'provider': 'deepseek', 'base_url': 'https://api.deepseek.com',
        'chat_path': '/v1/chat/completions', 'model': 'deepseek-chat',
        'temperature': 0.3, 'max_tokens': 1200, 'connect_timeout_ms': 5000,
        'request_timeout_ms': 30000, 'max_retries': 1,
        'daily_token_budget': 90000, 'monthly_cost_budget': 9.5,
        'currency': 'USD', 'input_price_per_million': 0.1,
        'output_price_per_million': 0.2,
        'embedding': {'enabled': False, 'model': '', 'dimensions': 0},
    }
    _write(tmp_path, v11)
    store = SettingsStore(tmp_path)
    assert store.settings['schema_version'] == SCHEMA_VERSION
    assert store.settings['ai']['temperature'] == AI_DEFAULTS['temperature']
    assert store.settings['ai']['providers'] == AI_DEFAULTS['providers']
    assert store.settings['ai']['active'] == 'default'
    assert store.settings['ai']['web_search'] == WEB_SEARCH_DEFAULTS
    # Other groups are untouched by the ai reshape.
    assert store.settings['memory'] == DEFAULTS['memory']
    assert any('schema version %d' % SCHEMA_VERSION in warning
               for warning in store.warnings)


@pytest.mark.parametrize('version, dropped', [
    (10, ('vision',)),
    (9, ('vision',)),
    (8, ('vision',)),
    (6, ('bubble', 'greeting', 'hotkeys', 'vision')),
])
def test_every_older_version_also_gets_the_ai_reshape(tmp_path, version, dropped):
    """The reshape must ship on every migration path, not only the v11 one.

    A v10 file skipped it during development: the document then failed v12
    validation and the store backed everything up and reset it, so an upgrading
    user lost every setting on first launch.
    """
    document = json.loads(json.dumps(DEFAULTS))
    document['schema_version'] = version
    # The v13 island group did not exist in version 6..10 either.
    del document['island']
    # The v14 balance group did not exist in version 6..10 either.
    del document['balance']
    # The v15 features group did not exist yet either.
    del document['features']
    # The v16 dialogue group did not exist in versions 6..10 either.
    del document['dialogue']
    for key in ('providers', 'active', 'web_search', 'vision_model', 'thinking',
                'reasoning_effort'):
        document['ai'].pop(key, None)
    for key in dropped:
        document.pop(key, None)
    _write(tmp_path, document)
    store = SettingsStore(tmp_path)
    assert store.settings['schema_version'] == SCHEMA_VERSION
    assert isinstance(store.settings['ai'].get('providers'), dict)
    assert store.settings['ai']['providers'] == AI_DEFAULTS['providers']
    assert store.settings['ai']['active'] == 'default'
    # The migration is clean: no backup-and-reset warning appears.
    assert store.warnings == [] or all('Invalid settings' not in w
                                       for w in store.warnings)


@pytest.mark.skipif(sys.platform != 'win32', reason='DPAPI is Windows-only')
def test_keys_are_stored_per_endpoint(tmp_path):
    from service.secrets import SecretsError, SecretStore
    store = SecretStore(tmp_path)
    store.save('key-default', 'default')
    store.save('key-second', 'second')
    assert store.stored_ids() == ['default', 'second']
    assert store.load('default') == 'key-default'
    assert store.load('second') == 'key-second'
    # Removing one endpoint leaves the other intact.
    assert store.clear('default') is True
    assert store.stored_ids() == ['second']
    assert store.load('second') == 'key-second'
    with pytest.raises(SecretsError):
        store.load('default')


@pytest.mark.skipif(sys.platform != 'win32', reason='DPAPI is Windows-only')
def test_a_v11_single_key_file_reads_as_the_default_endpoint(tmp_path):
    """An upgraded install keeps its key without the user re-entering it."""
    from service.secrets import MAGIC, LEGACY_PROVIDER_ID, SecretStore, _protect
    store = SecretStore(tmp_path)
    # Write the v11 layout by hand: one bare key, not a JSON map.
    (tmp_path / 'secrets.bin').write_bytes(MAGIC + _protect(b'sk-legacy'))
    assert store.load() == 'sk-legacy'
    assert store.stored_ids() == [LEGACY_PROVIDER_ID]
    # Saving another endpoint rewrites both in the map form.
    store.save('sk-second', 'second')
    assert store.load(LEGACY_PROVIDER_ID) == 'sk-legacy'
    assert store.load('second') == 'sk-second'
