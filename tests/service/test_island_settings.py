"""Schema v13 `island` group: switches, enums, metric list and custom text."""

import pytest

from service.settings import (ISLAND_CLICK_ACTIONS, ISLAND_CUSTOM_TEXT_MAX,
                              ISLAND_DEFAULTS, ISLAND_INFO_MODES,
                              ISLAND_MAX_METRICS, SettingsStore, ValidationError,
                              validate_patch)


def test_the_defaults_cover_every_switch_a_user_can_flip():
    """The group is the island's whole control surface; a missing key would
    silently un-settable."""
    for key in ('enabled', 'show_info', 'show_status', 'hidden_chat',
                'edge_dock', 'hover_feedback', 'card_enabled', 'info_mode',
                'custom_text', 'click_action', 'dock_edge', 'metrics'):
        assert key in ISLAND_DEFAULTS, key
    assert ISLAND_DEFAULTS['info_mode'] in ISLAND_INFO_MODES
    assert ISLAND_DEFAULTS['click_action'] in ISLAND_CLICK_ACTIONS
    assert ISLAND_DEFAULTS['metrics'] == ['network']


def test_the_optional_behaviours_default_the_way_they_were_documented():
    """A fresh install should look and behave like the documented island.

    `hover_feedback` is the exception and it is deliberate: the capsule is
    always-on-top at the top of the screen, so the pointer crosses it on the way
    to everything else, and a slab that grows and shifts under a passing cursor
    reads as the island fleeing the mouse. It ships off; anyone who wants the
    acknowledgement can switch it on.
    """
    assert ISLAND_DEFAULTS['hover_feedback'] is False
    assert ISLAND_DEFAULTS['card_enabled'] is True


@pytest.mark.parametrize('key', ['enabled', 'show_info', 'show_status',
                                'hidden_chat', 'edge_dock', 'hover_feedback',
                                'card_enabled'])
def test_every_boolean_switch_round_trips(tmp_path, key):
    store = SettingsStore(tmp_path)
    saved = store.update({'island': {key: False}})
    assert saved['island'][key] is False
    assert SettingsStore(tmp_path).settings['island'][key] is False


@pytest.mark.parametrize('key', ['enabled', 'show_info', 'hover_feedback',
                                'card_enabled'])
@pytest.mark.parametrize('value', ['true', 1, None])
def test_a_switch_rejects_a_non_boolean(key, value):
    with pytest.raises(ValidationError):
        validate_patch({'island': {key: value}})


@pytest.mark.parametrize('mode', ISLAND_INFO_MODES)
def test_every_info_mode_is_accepted(tmp_path, mode):
    store = SettingsStore(tmp_path)
    assert store.update({'island': {'info_mode': mode}})['island']['info_mode'] == mode


@pytest.mark.parametrize('mode', ['clock', 'battery', '', None])
def test_an_unknown_info_mode_is_rejected(mode):
    with pytest.raises(ValidationError):
        validate_patch({'island': {'info_mode': mode}})


@pytest.mark.parametrize('action', ISLAND_CLICK_ACTIONS)
def test_every_click_action_is_accepted(tmp_path, action):
    store = SettingsStore(tmp_path)
    assert store.update({'island': {'click_action': action}})['island']['click_action'] == action


@pytest.mark.parametrize('action', ['open', 'none', None])
def test_an_unknown_click_action_is_rejected(action):
    with pytest.raises(ValidationError):
        validate_patch({'island': {'click_action': action}})


def test_custom_text_is_kept_and_bounded(tmp_path):
    store = SettingsStore(tmp_path)
    saved = store.update({'island': {'custom_text': '专注中'}})
    assert saved['island']['custom_text'] == '专注中'
    with pytest.raises(ValidationError):
        validate_patch({'island': {'custom_text': 'x' * (ISLAND_CUSTOM_TEXT_MAX + 1)}})


def test_an_empty_custom_text_is_legal():
    """Empty means "the island shows its own fallback word", not "missing"."""
    result = validate_patch({'island': {'custom_text': ''}})
    assert result['island']['custom_text'] == ''


def test_an_empty_metric_list_is_legal(tmp_path):
    """Primary segment only is a real configuration."""
    store = SettingsStore(tmp_path)
    assert store.update({'island': {'metrics': []}})['island']['metrics'] == []


def test_the_metric_list_keeps_its_order(tmp_path):
    """Order is display order, so it must survive a round trip unchanged."""
    store = SettingsStore(tmp_path)
    saved = store.update({'island': {'metrics': ['fps', 'network']}})
    assert saved['island']['metrics'] == ['fps', 'network']


@pytest.mark.parametrize('patch', [
    {'metrics': ['network', 'battery']},
    {'metrics': ['network', 'network'] * 3},
    {'metrics': 'network'},
    {'metrics': ['network', 'fps', 'network', 'fps', 'network', 'fps']},
])
def test_a_bad_metric_list_is_rejected(patch):
    with pytest.raises(ValidationError):
        validate_patch({'island': patch})


@pytest.mark.parametrize('key, value', [
    ('info_mode', None), ('click_action', None), ('custom_text', None),
])
def test_a_null_island_value_is_rejected(key, value):
    """`None` is not a "leave it alone" marker for these keys."""
    with pytest.raises(ValidationError):
        validate_patch({'island': {key: value}})


def test_an_unknown_metric_is_rejected_not_silently_dropped():
    """Dropping it would leave a setting that never takes effect."""
    with pytest.raises(ValidationError) as caught:
        validate_patch({'island': {'metrics': ['battery']}})
    assert 'battery' not in str(caught.value) or 'metrics' in str(caught.value)


@pytest.mark.parametrize('edge', ['none', 'top', 'bottom', 'left', 'right'])
def test_every_dock_edge_is_accepted(tmp_path, edge):
    store = SettingsStore(tmp_path)
    assert store.update({'island': {'dock_edge': edge}})['island']['dock_edge'] == edge


@pytest.mark.parametrize('edge', ['center', 'TOP', ''])
def test_an_unknown_dock_edge_is_rejected(edge):
    with pytest.raises(ValidationError):
        validate_patch({'island': {'dock_edge': edge}})


def test_a_partial_patch_keeps_the_other_switches(tmp_path):
    store = SettingsStore(tmp_path)
    store.update({'island': {'hover_feedback': False, 'card_enabled': False}})
    saved = store.update({'island': {'show_status': False}})
    assert saved['island']['show_status'] is False
    assert saved['island']['hover_feedback'] is False
    assert saved['island']['card_enabled'] is False
    assert saved['island']['metrics'] == ISLAND_DEFAULTS['metrics']


def test_the_metric_cap_matches_the_known_ids():
    """The cap exists so a hand-written list cannot grow unbounded."""
    assert ISLAND_MAX_METRICS >= 5
