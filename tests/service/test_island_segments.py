"""Island segment contracts: ids, states, formatting, thresholds, width samples."""

import pytest

from service.island import segments


def test_segment_ids_are_the_five_builtins():
    assert segments.BUILTIN_SEGMENT_IDS == frozenset({'network', 'cpu', 'mem', 'gpu', 'fps'})
    assert segments.DEFAULT_METRIC_IDS == ('cpu', 'mem', 'network')
    # Time is the primary segment and is deliberately not a metric id: it never
    # folds, and it is not sampled.
    assert 'time' not in segments.BUILTIN_SEGMENT_IDS


def test_every_state_is_declared():
    assert segments.STATES == frozenset({'ok', 'sampling', 'unknown', 'error', 'unsupported'})
    assert segments.UNKNOWN_TEXT == '--'


def test_max_text_covers_every_builtin_segment():
    for metric_id in segments.BUILTIN_SEGMENT_IDS:
        assert metric_id in segments.MAX_TEXT, metric_id
        assert segments.MAX_TEXT[metric_id], metric_id


def test_the_network_sample_is_generated_by_the_real_formatter():
    """A hand-written sample drifts from the formatter; this one cannot."""
    sample = segments.format_network_slot(1023 * 1024 ** 2, 1023 * 1024 ** 2, 999.0)
    assert sample == segments.MAX_TEXT['network']
    assert len(sample) > 0


def test_every_reading_fits_inside_its_declared_sample():
    """The declared sample is a ceiling: no normal reading may be wider."""
    for percent in (0, 9, 99, 100, 888):
        text = segments.format_percent(percent).rstrip('%')
        assert len(text) <= len(segments.MAX_TEXT['cpu']), percent
    for frames in (0, 30, 60, 144, 240, 9999):
        assert len(segments.format_fps(frames)) <= len(segments.MAX_TEXT['fps']), frames
    worst = segments.format_network_slot(1023 * 1024 ** 2, 1023 * 1024 ** 2, 999.0)
    assert len(worst) == len(segments.MAX_TEXT['network'])
    typical = segments.format_network_slot(12400, 350000, 23)
    assert len(typical) <= len(worst)
    assert len(str(typical)) == len(str(worst)), 'slots are fixed width'


@pytest.mark.parametrize('value, expected', [
    (0, '0%'), (0.0, '0%'), (61.4, '61%'), (61.6, '62%'),
    (999, '999%'), (-1, '-1%'), (None, '--'), ('x', '--'),
    (True, '--'), (float('nan'), '--'), (float('inf'), '--'),
])
def test_percent_formatting(value, expected):
    assert segments.format_percent(value) == expected


@pytest.mark.parametrize('value, expected', [
    (None, '--'), ('x', '--'), (True, '--'), (float('nan'), '--'),
    (0, '0B'), (1023, '1023B'), (1024, '1K'), (350000, '342K'),
    (1024 ** 2, '1.0M'), (1023 * 1024 ** 2, '1023M'), (1024 ** 3, '1.0G'),
    (99.9 * 1024 ** 3, '99.9G'), (500 * 1024 ** 3, '500G'),
])
def test_rate_formatting(value, expected):
    assert segments.format_rate(value) == expected


@pytest.mark.parametrize('value, expected', [
    (23, '23ms'), (23.4, '23ms'), (0, '0ms'), (-5, '0ms'),
    (None, '--'), ('x', '--'), (float('nan'), '--'),
])
def test_latency_formatting(value, expected):
    assert segments.format_latency(value) == expected


def test_a_lost_probe_reports_no_latency():
    assert segments.format_latency(23, lost=True) == '--'
    assert segments.format_latency(None, lost=True) == '--'


@pytest.mark.parametrize('value, expected', [
    (60, '60'), (144, '144'), (9999, '9999'),
    (9999.4, '9999'), (9999.6, '9999+'), (10000, '9999+'), (20000, '9999+'),
    (-1, '--'), (None, '--'), ('x', '--'), (float('nan'), '--'),
])
def test_fps_formatting(value, expected):
    assert segments.format_fps(value) == expected


def test_fps_overflow_is_a_marker_not_a_clamped_number():
    """``9999+`` says "more than four digits"; it never claims a real count."""
    assert segments.format_fps(10000) == '9999+'
    assert segments.format_fps(9999) == '9999'


def test_fps_rounding_never_emits_five_digits():
    """``9999.6`` rounds to 10000, which is wider than the declared sample.

    Emitting ``10000`` would widen the box past ``9999+`` and push its
    neighbours; the overflow marker is the only form that keeps the width.
    """
    assert segments.format_fps(9999.6) == '9999+'
    assert len(segments.format_fps(9999.6)) <= len(segments.MAX_TEXT['fps'])


@pytest.mark.parametrize('hour, minute, expected', [
    (0, 0, '00:00'), (9, 5, '09:05'), (23, 59, '23:59'),
    (24, 0, '23:00'), (-1, 70, '00:59'),
])
def test_clock_formatting(hour, minute, expected):
    assert segments.format_clock(hour, minute) == expected


def test_only_ok_shows_a_reading():
    assert segments.state_text(segments.STATE_OK, '61%') == '61%'
    for state in (segments.STATE_SAMPLING, segments.STATE_UNKNOWN,
                  segments.STATE_ERROR, segments.STATE_UNSUPPORTED):
        assert segments.state_text(state, '61%') == '--', state


def test_the_placeholder_never_becomes_a_fake_zero():
    """``--`` is the one fallback, and it is not ``0%``."""
    assert segments.state_text(segments.STATE_SAMPLING, None) == '--'
    assert segments.format_percent(None) == '--'
    assert '0' not in segments.UNKNOWN_TEXT


# -- alerts ----------------------------------------------------------------


@pytest.mark.parametrize('metric, value, previous, expected', [
    ('cpu', 10, '', ''),
    ('cpu', 79.9, '', ''),
    ('cpu', 80, '', 'warn'),
    ('cpu', 92, '', 'crit'),
    ('cpu', 100, '', 'crit'),
    ('mem', 84.9, '', ''),
    ('mem', 85, '', 'warn'),
    ('mem', 95, '', 'crit'),
    # No declared thresholds: network, gpu and fps never colour.
    ('network', 999, '', ''),
    ('gpu', 100, '', ''),
    ('fps', 240, '', ''),
    # Unusable readings fall through to no alert.
    ('cpu', None, '', ''),
    ('cpu', float('nan'), '', ''),
])
def test_alert_levels(metric, value, previous, expected):
    assert segments.alert_severity(metric, value, previous) == expected


def test_hysteresis_holds_a_raised_level():
    """79/80 oscillation must not flicker: dropping below 80 keeps ``warn``."""
    assert segments.alert_severity('cpu', 80, '') == 'warn'
    assert segments.alert_severity('cpu', 79.5, 'warn') == 'warn'
    assert segments.alert_severity('cpu', 77.5, 'warn') == 'warn'
    assert segments.alert_severity('cpu', 76.9, 'warn') == ''


def test_hysteresis_releases_crit_only_below_89():
    assert segments.alert_severity('cpu', 89.5, 'crit') == 'crit'
    assert segments.alert_severity('cpu', 89, 'crit') == 'crit'
    assert segments.alert_severity('cpu', 88.9, 'crit') == 'warn'


def test_a_higher_reading_raises_the_level_immediately():
    """Hysteresis delays releases, never raises."""
    assert segments.alert_severity('cpu', 92, '') == 'crit'
    assert segments.alert_severity('cpu', 85, 'warn') == 'warn'
    assert segments.alert_severity('mem', 96, 'warn') == 'crit'


def test_an_unusable_previous_level_is_ignored():
    assert segments.alert_severity('cpu', 79, 'bogus') == ''
    assert segments.alert_severity('cpu', 78, None) == ''


def test_highest_severity_orders_its_inputs():
    assert segments.highest_severity(['', 'warn', '']) == 'warn'
    assert segments.highest_severity(['', 'crit', 'warn']) == 'crit'
    assert segments.highest_severity([]) == ''
    assert segments.highest_severity(['', 'bogus']) == ''


# -- config ----------------------------------------------------------------


@pytest.mark.parametrize('value, expected', [
    (['cpu', 'mem'], ('cpu', 'mem')),
    (['network', 'cpu', 'network'], ('network', 'cpu')),
    (['cpu', 'bogus', 'gpu'], ('cpu', 'gpu')),
    (['bogus'], ()),
    ([], ()),
    ('cpu', ('cpu', 'mem', 'network')),
    (None, ('cpu', 'mem', 'network')),
    ({'cpu': True}, ('cpu', 'mem', 'network')),
])
def test_metric_ids_are_normalized(value, expected):
    assert segments.normalize_metric_ids(value) == expected


def test_an_unknown_id_is_dropped_not_kept():
    """A stale id must not become a segment the sampler can never answer for."""
    assert segments.normalize_metric_ids(['nonsense']) == ()
    assert 'nonsense' not in segments.BUILTIN_SEGMENT_IDS


def test_segment_detail_carries_its_sample_and_label():
    detail = segments.segment_detail('cpu', segments.STATE_OK, 42.0, sampled_at=100.0)
    assert detail['id'] == 'cpu'
    assert detail['state'] == 'ok'
    assert detail['value'] == 42.0
    assert detail['max_text'] == '888'
    assert detail['label'] == 'CPU'
    assert detail['sampled_at'] == 100.0
    # 42 is below the warn line.
    assert detail['severity'] == ''


def test_a_warned_reading_gets_its_severity_in_the_detail():
    detail = segments.segment_detail('cpu', segments.STATE_OK, 85.0)
    assert detail['severity'] == 'warn'
    detail = segments.segment_detail('mem', segments.STATE_OK, 96.0)
    assert detail['severity'] == 'crit'


def test_a_missing_reading_has_no_severity_and_no_value():
    detail = segments.segment_detail('gpu', segments.STATE_UNSUPPORTED, None,
                                     reason='这台机器没有 GPU 计数器')
    assert detail['value'] is None
    assert detail['severity'] == ''
    assert detail['reason'] == '这台机器没有 GPU 计数器'
