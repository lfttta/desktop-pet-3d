"""The features group: module-level switches that gate commands."""

import pytest

from service.commands import dispatch, module_for
from service.protocol import ProtocolError
from service.settings import (FEATURE_IDS, FEATURES_DEFAULTS, SettingsStore,
                              ValidationError, validate_patch)


def test_every_module_ships_on():
    """A fresh install must not silently lose a documented capability.

    Each module already carries its own behaviour switch (vision.enabled,
    autonomy.enabled, voice.enabled), so this list is only "may it answer".
    """
    assert FEATURES_DEFAULTS['enabled'] == list(FEATURE_IDS)
    for name in ('chat', 'memory', 'voice', 'vision', 'island', 'autonomy'):
        assert name in FEATURES_DEFAULTS['enabled'], name


def test_the_module_list_matches_the_capability_table():
    """A switch for a module that does not exist would be a dead control."""
    from service.features import capabilities
    table = capabilities()
    for name in FEATURE_IDS:
        assert name in table, name


@pytest.mark.parametrize('command, module', [
    ('chat.send', 'chat'),
    ('chat.cancel', 'chat'),
    ('memory.search', 'memory'),
    ('island.status', 'island'),
    ('island.balance', 'island'),
    ('desktop.status', 'desktop'),
    ('tts.synthesize', 'voice'),
    ('vision.analyze', 'vision'),
    ('timer.set', 'timers'),
    ('personality.lock', 'growth'),
    ('state.get', 'state'),
    ('usage.get', 'usage'),
    ('diag.export', 'diag'),
    ('autonomy.get', 'autonomy'),
    ('expression.phrases.list', 'expression'),
])
def test_each_command_maps_to_its_module(command, module):
    assert module_for(command) == module


@pytest.mark.parametrize('command', ['ai.set_key', 'ai.test', 'settings.get',
                                    'settings.update', 'hello', 'shutdown'])
def test_configuration_commands_belong_to_no_switchable_module(command):
    """Turning "chat" off must not lock the user out of editing its key."""
    assert module_for(command) is None


def test_an_unknown_command_prefix_is_still_reported_as_unknown(tmp_path):
    """A typo must not be mistaken for a switched-off feature."""
    store = SettingsStore(tmp_path)
    with pytest.raises(ProtocolError) as caught:
        dispatch({'id': 'x', 'type': 'nonsense.command', 'payload': {}}, store)
    assert caught.value.code == 'unknown_command'


def test_a_switched_off_module_refuses_its_commands(tmp_path):
    store = SettingsStore(tmp_path)
    store.update({'features': {'enabled': ['memory', 'island']}})
    with pytest.raises(ProtocolError) as caught:
        dispatch({'id': 'x', 'type': 'chat.history', 'payload': {}}, store)
    assert caught.value.code == 'feature_disabled'
    assert 'chat' in str(caught.value)


def test_the_settings_commands_are_never_gated(tmp_path):
    """Otherwise a user could not switch a module back on."""
    store = SettingsStore(tmp_path)
    store.update({'features': {'enabled': []}})
    result = dispatch({'id': 'x', 'type': 'settings.get', 'payload': {}}, store)
    assert result[0] == 'result'
    saved = store.update({'features': {'enabled': ['chat']}})
    assert saved['features']['enabled'] == ['chat']


def test_the_transport_still_starts_and_stops_with_every_module_off(tmp_path):
    """`hello` and `shutdown` are not modules, and nothing may gate them.

    Reading them as modules would mean a settings document that switches
    everything off also refuses the handshake — the app could not even launch
    to fix it.
    """
    store = SettingsStore(tmp_path)
    store.update({'features': {'enabled': []}})
    hello = dispatch({'id': 'x', 'type': 'hello',
                      'payload': {'protocol_version': 1}}, store)
    assert hello[0] == 'ready'
    assert dispatch({'id': 'y', 'type': 'shutdown', 'payload': {}}, store)[0] == 'result'


def test_a_switched_off_module_is_advertised_as_unavailable(tmp_path):
    """The app must be able to say "off in settings", not "not supported"."""
    from service.commands import _advertised_capabilities
    store = SettingsStore(tmp_path)
    store.update({'features': {'enabled': ['memory']}})
    table = _advertised_capabilities(store)
    assert table['chat']['available'] is False
    assert '关闭' in table['chat']['reason']
    assert table['memory']['available'] is True
    # The command list stays visible: hiding it would make the entry
    # indistinguishable from "this build does not have it".
    assert table['chat']['commands']


def test_a_saved_document_carries_the_new_capability_table(tmp_path):
    """Switching a module off must reach the app in the same reply.

    The handshake is the only other place the table is sent, so without this a
    client would keep polling a command the service has started refusing until
    it restarted — one wasted round trip per second for as long as the window
    stayed open.
    """
    store = SettingsStore(tmp_path)
    result = dispatch({'id': 'x', 'type': 'settings.update',
                       'payload': {'features': {'enabled': ['memory']}}}, store)
    assert result[0] == 'result'
    table = result[1]['features']
    assert table['memory']['available'] is True
    assert table['island']['available'] is False
    # The document itself still travels, so the page can re-render from one reply.
    assert result[1]['settings']['features']['enabled'] == ['memory']


def test_a_read_only_settings_fetch_still_answers_plainly(tmp_path):
    """`settings.get` may omit the table; nothing may start depending on it."""
    store = SettingsStore(tmp_path)
    result = dispatch({'id': 'x', 'type': 'settings.get', 'payload': {}}, store)
    assert result[0] == 'result'
    assert result[1]['settings']['features']['enabled']


def test_an_absent_group_means_unconstrained_not_everything_off():
    """An upgraded file has no features group; it must keep every module."""
    from types import SimpleNamespace
    from service.commands import _advertised_capabilities
    store = SimpleNamespace(settings={})
    table = _advertised_capabilities(store)
    for name, entry in table.items():
        assert entry['available'] is True, name


@pytest.mark.parametrize('value', [
    ['chat', 'bogus'],
    'chat',
    None,
    1,
])
def test_a_bad_module_list_is_rejected(value):
    with pytest.raises(ValidationError):
        validate_patch({'features': {'enabled': value}})


def test_duplicate_ids_are_collapsed_not_rejected():
    """A repeat is redundant, not wrong: accept it and store one copy.

    Unlike an unknown id — which can never take effect and so must fail loudly —
    a duplicate takes effect exactly once anyway; refusing the save would only
    make a hand-edited file unopenable for no behavioural gain.
    """
    assert validate_patch({'features': {'enabled': ['chat', 'chat', 'memory']}})['features']['enabled'] == ['chat', 'memory']


def test_an_empty_module_list_is_legal(tmp_path):
    """Everything off is a real configuration, not an error."""
    store = SettingsStore(tmp_path)
    assert store.update({'features': {'enabled': []}})['features']['enabled'] == []


def test_the_module_list_round_trips(tmp_path):
    store = SettingsStore(tmp_path)
    saved = store.update({'features': {'enabled': ['island', 'memory']}})
    assert saved['features']['enabled'] == ['island', 'memory']
    assert SettingsStore(tmp_path).settings['features']['enabled'] == ['island', 'memory']
