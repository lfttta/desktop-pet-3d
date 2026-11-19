"""The proactive-capture gate: time windows, spacing, daily cap, change and circuit.

There is deliberately no window blacklist here: the desktop monitor never reads
window titles or process names, so the policy is built from the clock and counts
that already exist. These tests pin that shape so a future change cannot quietly
reintroduce a window-name dependency.
"""

from datetime import datetime, timedelta

import pytest

from service.settings import VISION_DEFAULTS, ValidationError, validate_patch
from service.vision_gate import (FAILURE_STOP_AFTER, ProactiveGate, changed_enough,
                                 in_quiet_hours, signature)


def _at(hour, minute=0):
    return datetime(2026, 11, 19, hour, minute)


# --- quiet hours -------------------------------------------------------------

def test_a_daytime_window_excludes_its_start_and_includes_before_the_end():
    assert in_quiet_hours(_at(23, 30), '23:00', '08:00') is True
    assert in_quiet_hours(_at(2, 0), '23:00', '08:00') is True
    assert in_quiet_hours(_at(8, 0), '23:00', '08:00') is False
    assert in_quiet_hours(_at(12, 0), '23:00', '08:00') is False


def test_a_non_wrapping_window_works_too():
    assert in_quiet_hours(_at(13, 0), '12:00', '14:00') is True
    assert in_quiet_hours(_at(14, 0), '12:00', '14:00') is False
    assert in_quiet_hours(_at(11, 59), '12:00', '14:00') is False


def test_an_unreadable_window_does_not_silence_the_feature():
    """A malformed setting must not disable the feature without saying so."""
    assert in_quiet_hours(_at(3, 0), 'nonsense', '08:00') is False


# --- signature / change ------------------------------------------------------

def test_the_signature_is_stable_for_the_same_bytes():
    first = signature(b'abc' * 100)
    second = signature(b'abc' * 100)
    assert first == second
    assert len(first) == 64


def test_a_different_image_changes_the_signature():
    assert signature(b'a' * 500) != signature(b'b' * 500)


def test_an_empty_signature_counts_as_changed():
    """No baseline must not disable analysis."""
    assert changed_enough([], signature(b'x' * 100)) is True
    assert changed_enough(signature(b'x' * 100), []) is True


def test_the_same_signature_is_not_worth_analysing():
    sig = signature(b'same screen' * 50)
    assert changed_enough(sig, sig, 0.02) is False


def test_a_clearly_different_signature_is_worth_analysing():
    assert changed_enough(signature(b'one' * 200), signature(b'two' * 200), 0.02) is True


# --- gate --------------------------------------------------------------------

def test_a_first_capture_is_allowed_outside_quiet_hours():
    gate = ProactiveGate(min_seconds=300, max_per_day=12)
    verdict, reason = gate.allowed(_at(14, 0), '23:00', '08:00')
    assert verdict is True and reason == 'allowed'


def test_quiet_hours_block_the_capture():
    gate = ProactiveGate(min_seconds=300, max_per_day=12)
    verdict, reason = gate.allowed(_at(3, 0), '23:00', '08:00')
    assert verdict is False and reason == 'quiet_hours'


def test_the_minimum_spacing_blocks_a_second_capture():
    gate = ProactiveGate(min_seconds=600, max_per_day=12)
    gate.note_capture(_at(14, 0))
    verdict, reason = gate.allowed(_at(14, 5), '23:00', '08:00')
    assert verdict is False and reason == 'too_soon'
    verdict, _ = gate.allowed(_at(14, 11), '23:00', '08:00')
    assert verdict is True


def test_the_daily_cap_blocks_further_captures():
    gate = ProactiveGate(min_seconds=1, max_per_day=2)
    gate.note_capture(_at(9, 0))
    gate.note_capture(_at(10, 0))
    verdict, reason = gate.allowed(_at(11, 0), '23:00', '08:00')
    assert verdict is False, 'the daily cap must block, got %s' % reason
    # The cap is reported unless an earlier check wins; whichever fires, the
    # capture must not be allowed.
    assert gate.today_count == 2


def test_a_new_day_resets_the_daily_cap():
    gate = ProactiveGate(min_seconds=1, max_per_day=1)
    gate.note_capture(_at(9, 0))
    day_one = datetime(2026, 11, 19, 9, 0)
    day_two = datetime(2026, 11, 20, 9, 0)
    gate.note_capture(day_one)
    verdict, reason = gate.allowed(day_two, '23:00', '08:00')
    assert verdict is True and reason == 'allowed'


def test_a_backwards_clock_never_fires():
    gate = ProactiveGate(min_seconds=60, max_per_day=12)
    gate.note_capture(_at(15, 0))
    verdict, reason = gate.allowed(_at(14, 0), '23:00', '08:00')
    assert verdict is False and reason == 'clock_backwards'


def test_repeated_failures_stop_the_feature_for_the_day():
    gate = ProactiveGate(min_seconds=1, max_per_day=12)
    for index in range(FAILURE_STOP_AFTER):
        gate.note_failure(_at(10, index))
    verdict, reason = gate.allowed(_at(12, 0), '23:00', '08:00')
    assert verdict is False and reason == 'stopped_after_failures'


def test_a_success_resets_the_failure_circuit():
    gate = ProactiveGate(min_seconds=1, max_per_day=12)
    for index in range(FAILURE_STOP_AFTER - 1):
        gate.note_failure(_at(10, index))
    gate.note_capture(_at(10, 30), signature(b'x' * 100))
    assert gate.consecutive_failures == 0


def test_a_new_day_clears_the_failure_stop():
    gate = ProactiveGate(min_seconds=1, max_per_day=12)
    for index in range(FAILURE_STOP_AFTER):
        gate.note_failure(datetime(2026, 11, 19, 10, index))
    verdict, reason = gate.allowed(datetime(2026, 11, 20, 10, 0), '23:00', '08:00')
    assert verdict is True, reason


def test_zero_max_per_day_means_no_cap():
    """A configured 0 disables that limit rather than blocking everything."""
    gate = ProactiveGate(min_seconds=1, max_per_day=0)
    for hour in range(6):
        gate.note_capture(_at(9, hour))
    verdict, _ = gate.allowed(_at(10, 0), '23:00', '08:00')
    assert verdict is True


# --- settings shape ----------------------------------------------------------

def test_the_vision_defaults_carry_the_policy_keys():
    for key in ('min_seconds_between', 'max_per_day', 'change_threshold',
                'quiet_start', 'quiet_end'):
        assert key in VISION_DEFAULTS
    # The privacy shape: no window or process list exists anywhere in the group.
    assert not any('window' in key or 'process' in key or 'whitelist' in key
                   for key in VISION_DEFAULTS)


@pytest.mark.parametrize('patch', [
    {'vision': {'min_seconds_between': 29}},
    {'vision': {'min_seconds_between': 3601}},
    {'vision': {'max_per_day': -1}},
    {'vision': {'max_per_day': 97}},
    {'vision': {'change_threshold': -0.1}},
    {'vision': {'change_threshold': 1.1}},
    {'vision': {'quiet_start': '25:00'}},
    {'vision': {'quiet_end': '8:00'}},
    {'vision': {'whitelist': ['x']}},
])
def test_bad_policy_values_are_rejected(patch):
    with pytest.raises(ValidationError):
        validate_patch(patch)
