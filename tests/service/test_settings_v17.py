"""Schema v17: the chat window's appearance keys.

v17 adds four keys *inside* the existing `dialogue` group rather than a new
top-level group. That shape is the whole risk: a v16 file already carries the
group, so a migration that only fills missing groups would leave the new keys
absent, validation would reject the document, and the store would back up and
reset every setting on the user's first launch after upgrading. The migration
therefore fills each key on its own, and these tests pin that.

The four keys are stored settings whose only value is that the chat window acts
on them, so the contract is: defaults, rejection of everything a window could
not render, and a v16 file surviving the upgrade untouched.
"""

from copy import deepcopy
import json

import pytest

from service.settings import (BACKGROUND_IMAGE_MAX, CHAT_BACKGROUND_MODES,
                              CHAT_STYLES, DEFAULTS, DIALOGUE_DEFAULTS,
                              SCHEMA_VERSION, SettingsStore, ValidationError,
                              validate_document, validate_patch)


def _write(tmp_path, document):
    path = tmp_path / 'settings.json'
    path.write_bytes((json.dumps(document, ensure_ascii=False) + '\n').encode('utf-8'))
    return path


def test_v17_defaults_describe_the_appearance_keys():
    assert SCHEMA_VERSION == 17
    assert DIALOGUE_DEFAULTS['chat_style'] == 'wide'
    assert DIALOGUE_DEFAULTS['background_mode'] == 'solid'
    assert DIALOGUE_DEFAULTS['background_image'] == ''
    assert DIALOGUE_DEFAULTS['card_opacity'] == 0.84
    # Both vocabularies are closed sets, so the settings page can render one
    # option per member without a second list to keep in step.
    assert CHAT_STYLES == ('wide', 'classic')
    assert CHAT_BACKGROUND_MODES == ('solid', 'theme', 'image')
    assert DEFAULTS['dialogue'] == DIALOGUE_DEFAULTS
    assert validate_document(deepcopy(DEFAULTS)) == DEFAULTS


def test_appearance_values_round_trip(tmp_path):
    store = SettingsStore(tmp_path)
    saved = store.update({'dialogue': {
        'chat_style': 'classic',
        'background_mode': 'image',
        'background_image': r'D:\pictures\rain.png',
        'card_opacity': 0.5,
    }})
    assert saved['dialogue']['chat_style'] == 'classic'
    assert saved['dialogue']['background_mode'] == 'image'
    assert saved['dialogue']['background_image'] == r'D:\pictures\rain.png'
    assert saved['dialogue']['card_opacity'] == 0.5
    # A reopened store keeps them, and a partial patch leaves its siblings alone.
    assert SettingsStore(tmp_path).settings['dialogue']['chat_style'] == 'classic'
    saved = store.update({'dialogue': {'card_opacity': 1.0}})
    assert saved['dialogue']['card_opacity'] == 1.0
    assert saved['dialogue']['background_mode'] == 'image'
    assert saved['dialogue']['background_image'] == r'D:\pictures\rain.png'


def test_opacity_range_is_inclusive(tmp_path):
    """0 is a legal card (invisible) and 1 is a legal card (opaque)."""
    store = SettingsStore(tmp_path)
    assert store.update({'dialogue': {'card_opacity': 0.0}})[
        'dialogue']['card_opacity'] == 0.0
    assert store.update({'dialogue': {'card_opacity': 1.0}})[
        'dialogue']['card_opacity'] == 1.0
    # An integer is accepted and stored as a float, so a JSON `1` is not an error.
    assert store.update({'dialogue': {'card_opacity': 1}})[
        'dialogue']['card_opacity'] == 1.0


def test_image_path_cap_is_inclusive(tmp_path):
    store = SettingsStore(tmp_path)
    exact = 'a' * BACKGROUND_IMAGE_MAX
    assert store.update({'dialogue': {'background_image': exact}})[
        'dialogue']['background_image'] == exact
    assert validate_patch({'dialogue': {'background_image': ''}})[
        'dialogue']['background_image'] == ''


@pytest.mark.parametrize('patch', [
    {'dialogue': {'chat_style': 'compact'}},
    {'dialogue': {'chat_style': ''}},
    {'dialogue': {'chat_style': None}},
    {'dialogue': {'chat_style': 1}},
    {'dialogue': {'background_mode': 'colour'}},
    {'dialogue': {'background_mode': True}},
    {'dialogue': {'background_image': 5}},
    {'dialogue': {'background_image': None}},
    {'dialogue': {'background_image': 'a' * (BACKGROUND_IMAGE_MAX + 1)}},
    {'dialogue': {'card_opacity': -0.1}},
    {'dialogue': {'card_opacity': 1.1}},
    {'dialogue': {'card_opacity': '0.5'}},
    {'dialogue': {'card_opacity': None}},
    {'dialogue': {'card_opacity': True}},
])
def test_invalid_appearance_values_are_rejected(tmp_path, patch):
    store = SettingsStore(tmp_path)
    before = store.settings
    raw = (tmp_path / 'settings.json').read_bytes()
    with pytest.raises(ValidationError):
        store.update(patch)
    assert store.settings == before
    assert (tmp_path / 'settings.json').read_bytes() == raw


def test_a_v16_file_gains_the_keys_without_resetting(tmp_path):
    """The migration risk this feature carries: a v16 file already has the group.

    Its dialogue group holds the four v16 keys and nothing else. Filling only
    missing *groups* would leave this file without `chat_style`; validation would
    then reject it and the store would back up and reset the whole document. Every
    value the user had must survive.
    """
    v16 = deepcopy(DEFAULTS)
    v16['schema_version'] = 16
    v16['dialogue'] = {
        'roleplay_enabled': True,
        'roleplay_scene': '旧场景',
        'roleplay_cast': '旧人物',
        'reply_voice_enabled': False,
    }
    v16['scale'] = 0.72
    v16['user_name'] = '小唐'
    v16['island']['metrics'] = ['network', 'fps']
    path = _write(tmp_path, v16)

    store = SettingsStore(tmp_path)
    assert store.settings['schema_version'] == SCHEMA_VERSION
    # The four v16 values are kept exactly as stored.
    assert store.settings['dialogue']['roleplay_enabled'] is True
    assert store.settings['dialogue']['roleplay_scene'] == '旧场景'
    assert store.settings['dialogue']['roleplay_cast'] == '旧人物'
    assert store.settings['dialogue']['reply_voice_enabled'] is False
    # The new keys arrive at their defaults, not at some inherited value.
    assert store.settings['dialogue']['chat_style'] == 'wide'
    assert store.settings['dialogue']['background_mode'] == 'solid'
    assert store.settings['dialogue']['background_image'] == ''
    assert store.settings['dialogue']['card_opacity'] == 0.84
    # The rest of the document is untouched.
    assert store.settings['scale'] == 0.72
    assert store.settings['user_name'] == '小唐'
    assert store.settings['island']['metrics'] == ['network', 'fps']
    # No backup-and-reset: the migration path recognised the document.
    assert not list(tmp_path.glob('settings.json.broken-*'))
    assert all('Invalid settings' not in warning for warning in store.warnings)
    assert any('schema version %d' % SCHEMA_VERSION in warning
               for warning in store.warnings)
    assert json.loads(path.read_text('utf-8')) == store.settings
    # Written once, migrated once: a reopen says nothing.
    assert SettingsStore(tmp_path).warnings == []


def test_a_v17_file_is_not_migrated_again(tmp_path):
    _write(tmp_path, DEFAULTS)
    store = SettingsStore(tmp_path)
    assert store.warnings == []
    assert store.settings == DEFAULTS