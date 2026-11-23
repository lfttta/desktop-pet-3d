"""Schema v16: the dialogue group and per-endpoint `verify_ssl`.

v16 adds one top-level group (`dialogue`) that the prompt builder reads, and one
endpoint key (`verify_ssl`) that the transport reads. Both are stored settings
whose only value is that a consumer acts on them, so the tests here pin the
storage contract (defaults, rejection, round trip) and the v15 migration that
has to fill the group without resetting every other setting.
"""

from copy import deepcopy
import json

import pytest

from service.settings import (AI_PROVIDER_DEFAULTS, DEFAULTS,
                              DIALOGUE_CAST_MAX, DIALOGUE_DEFAULTS,
                              DIALOGUE_SCENE_MAX, SCHEMA_VERSION, SettingsStore,
                              ValidationError, validate_document, validate_patch)


def _write(tmp_path, document):
    path = tmp_path / 'settings.json'
    path.write_bytes((json.dumps(document, ensure_ascii=False) + '\n').encode('utf-8'))
    return path


def test_v16_defaults_describe_the_dialogue_group():
    # v16 is a historical version now; the group it introduced still has to hold
    # its original four keys with the values it shipped them at.
    assert SCHEMA_VERSION >= 16
    assert DEFAULTS['schema_version'] == SCHEMA_VERSION
    # `reply_voice_enabled` ships on: that is the pre-v16 behaviour, when the
    # app wired a reply's spoken line straight to the player. The switch is the
    # user's opt-out.
    for key, value in {
        'roleplay_enabled': False,
        'roleplay_scene': '',
        'roleplay_cast': '',
        'reply_voice_enabled': True,
    }.items():
        assert DIALOGUE_DEFAULTS[key] == value, key
        assert DEFAULTS['dialogue'][key] == value, key
    # The endpoint key ships verifying, which is the behaviour the transport
    # already had before the key existed.
    assert AI_PROVIDER_DEFAULTS['verify_ssl'] is True
    assert DEFAULTS['ai']['verify_ssl'] is True
    assert DEFAULTS['ai']['providers']['default']['verify_ssl'] is True
    # A fresh document validates and needs no migration.
    assert validate_document(deepcopy(DEFAULTS)) == DEFAULTS


def test_dialogue_values_round_trip(tmp_path):
    store = SettingsStore(tmp_path)
    saved = store.update({'dialogue': {
        'roleplay_enabled': True,
        'roleplay_scene': '雨夜的便利店，她值班。',
        'roleplay_cast': '你是收银员小满，用户是常来的客人。',
        'reply_voice_enabled': True,
    }})
    assert {key: saved['dialogue'][key] for key in (
        'roleplay_enabled', 'roleplay_scene', 'roleplay_cast',
        'reply_voice_enabled')} == {
        'roleplay_enabled': True,
        'roleplay_scene': '雨夜的便利店，她值班。',
        'roleplay_cast': '你是收银员小满，用户是常来的客人。',
        'reply_voice_enabled': True,
    }
    # The values survive a reopened store, and a partial patch keeps siblings.
    assert SettingsStore(tmp_path).settings['dialogue'] == saved['dialogue']
    saved = store.update({'dialogue': {'roleplay_scene': '换了场景'}})
    assert saved['dialogue']['roleplay_scene'] == '换了场景'
    assert saved['dialogue']['roleplay_cast'] == '你是收银员小满，用户是常来的客人。'
    assert saved['dialogue']['roleplay_enabled'] is True


@pytest.mark.parametrize('patch', [
    {'dialogue': {'roleplay_enabled': 1}},
    {'dialogue': {'roleplay_enabled': 'true'}},
    {'dialogue': {'roleplay_enabled': None}},
    {'dialogue': {'reply_voice_enabled': 0}},
    {'dialogue': {'reply_voice_enabled': 'yes'}},
    {'dialogue': {'roleplay_scene': 1}},
    {'dialogue': {'roleplay_scene': None}},
    {'dialogue': {'roleplay_scene': '字' * (DIALOGUE_SCENE_MAX + 1)}},
    {'dialogue': {'roleplay_cast': 5}},
    {'dialogue': {'roleplay_cast': '字' * (DIALOGUE_CAST_MAX + 1)}},
    {'dialogue': {'unknown': 1}},
    {'dialogue': True},
])
def test_invalid_dialogue_values_are_rejected(tmp_path, patch):
    store = SettingsStore(tmp_path)
    before = store.settings
    raw = (tmp_path / 'settings.json').read_bytes()
    with pytest.raises(ValidationError):
        store.update(patch)
    assert store.settings == before
    assert (tmp_path / 'settings.json').read_bytes() == raw


def test_dialogue_length_caps_are_inclusive(tmp_path):
    """The caps are rejected one over, accepted exactly at the boundary."""
    store = SettingsStore(tmp_path)
    saved = store.update({'dialogue': {
        'roleplay_scene': '场' * DIALOGUE_SCENE_MAX,
        'roleplay_cast': '角' * DIALOGUE_CAST_MAX,
    }})
    assert len(saved['dialogue']['roleplay_scene']) == DIALOGUE_SCENE_MAX
    assert len(saved['dialogue']['roleplay_cast']) == DIALOGUE_CAST_MAX
    assert validate_patch({'dialogue': {'roleplay_scene': ''}})[
        'dialogue']['roleplay_scene'] == ''


def test_verify_ssl_defaults_to_true_and_is_stored_per_endpoint(tmp_path):
    store = SettingsStore(tmp_path)
    saved = store.update({'ai': {'providers': {'default': {'verify_ssl': False}}}})
    assert saved['ai']['providers']['default']['verify_ssl'] is False
    # The flat projection follows the active endpoint, like every other key.
    assert saved['ai']['verify_ssl'] is False
    assert SettingsStore(tmp_path).settings['ai']['verify_ssl'] is False
    # Two endpoints keep independent policies.
    saved = store.update({'ai': {'providers': {
        'default': {'verify_ssl': True},
        'local': {'name': 'local', 'base_url': 'https://127.0.0.1:8443',
                  'model': 'local-model', 'verify_ssl': False},
    }}})
    assert saved['ai']['providers']['default']['verify_ssl'] is True
    assert saved['ai']['providers']['local']['verify_ssl'] is False
    saved = store.update({'ai': {'active': 'local'}})
    assert saved['ai']['verify_ssl'] is False
    assert saved['ai']['providers']['default']['verify_ssl'] is True


@pytest.mark.parametrize('patch', [
    {'ai': {'providers': {'default': {'verify_ssl': 0}}}},
    {'ai': {'providers': {'default': {'verify_ssl': 'no'}}}},
    {'ai': {'providers': {'default': {'verify_ssl': None}}}},
    {'ai': {'verify_ssl': 1}},
])
def test_invalid_verify_ssl_values_are_rejected(tmp_path, patch):
    store = SettingsStore(tmp_path)
    before = store.settings
    raw = (tmp_path / 'settings.json').read_bytes()
    with pytest.raises(ValidationError):
        store.update(patch)
    assert store.settings == before
    assert (tmp_path / 'settings.json').read_bytes() == raw


def test_v15_document_migrates_to_v16_without_resetting(tmp_path):
    """A v15 file gets the dialogue group and keeps everything it stored."""
    v15 = deepcopy(DEFAULTS)
    v15['schema_version'] = 15
    # The v16 dialogue group did not exist in v15; a genuine file has no such key.
    del v15['dialogue']
    v15['scale'] = 0.72
    v15['user_name'] = '小唐'
    v15['memory']['max_injected'] = 9
    v15['expression']['style']['warmth'] = 0.8
    path = _write(tmp_path, v15)

    store = SettingsStore(tmp_path)
    assert store.settings['schema_version'] == SCHEMA_VERSION
    assert store.settings['dialogue'] == DIALOGUE_DEFAULTS
    # Values the v15 file already held survive the migration untouched.
    assert store.settings['scale'] == 0.72
    assert store.settings['user_name'] == '小唐'
    assert store.settings['memory']['max_injected'] == 9
    assert store.settings['expression']['style']['warmth'] == 0.8
    # No backup-and-reset: the migration path recognised the document.
    assert not list(tmp_path.glob('settings.json.broken-*'))
    assert all('Invalid settings' not in warning for warning in store.warnings)
    assert any('schema version %d' % SCHEMA_VERSION in warning
               for warning in store.warnings)
    assert json.loads(path.read_text('utf-8')) == store.settings
    assert SettingsStore(tmp_path).warnings == []


def test_v15_new_endpoint_key_is_backfilled_for_stored_entries(tmp_path):
    """A v15 endpoint entry predates verify_ssl; validation fills it from defaults."""
    v15 = deepcopy(DEFAULTS)
    v15['schema_version'] = 15
    del v15['dialogue']
    for entry in v15['ai']['providers'].values():
        del entry['verify_ssl']
    del v15['ai']['verify_ssl']
    _write(tmp_path, v15)

    store = SettingsStore(tmp_path)
    assert store.settings['ai']['providers']['default']['verify_ssl'] is True
    assert store.settings['ai']['verify_ssl'] is True
    assert all('Invalid settings' not in warning for warning in store.warnings)


def test_a_v16_file_is_not_migrated_again(tmp_path):
    _write(tmp_path, DEFAULTS)
    store = SettingsStore(tmp_path)
    assert store.warnings == []
    assert store.settings == DEFAULTS


def test_dialogue_is_part_of_the_full_group_set():
    """Every group is validated through `_group`, so dialogue must be listed."""
    from service.settings import GROUP_DEFAULTS
    assert 'dialogue' in GROUP_DEFAULTS
    assert DEFAULTS['dialogue'] == GROUP_DEFAULTS['dialogue']
    # A complete document with an unsupported dialogue key is rejected.
    broken = deepcopy(DEFAULTS)
    broken['dialogue']['nope'] = 1
    with pytest.raises(ValidationError):
        validate_document(broken)
