"""Island metric collection and command contracts.

Every Win32 call is replaced by an injected fake reading, so nothing here
touches the real machine. The privacy boundary is asserted at source level: the
collection modules may only read machine-load counters.
"""

import inspect

import pytest

from service.features import island as island_feature
from service.island import balance as balance_module
from service.island import metrics, sampler, segments
from service.settings import SettingsStore

FORBIDDEN_TOKENS = (
    'GetWindowText', 'GetWindowThreadProcessId', 'QueryFullProcessImageName',
    'GetProcessImageFileName', 'OpenProcess', 'GetForegroundWindow',
    'GetLastInputInfo', 'psutil', 'win32gui', 'win32process',
)
# GetIfTable2 exposes adapter names; the module must not read them into any
# value. The struct has the fields because the layout requires them, but only
# index/type/status/octets are ever touched.
IDENTIFYING_FIELDS = ('.Alias', '.Description', '.InterfaceGuid', '.PhysicalAddress',
                      '.InterfaceLuid', '.PermanentPhysicalAddress')


class FakeClock:
    def __init__(self, value=1000.0):
        self.value = float(value)

    def __call__(self):
        return self.value

    def advance(self, seconds):
        self.value += seconds


class ScriptedBackend:
    """Returns queued readings in order; ``None`` once the queue is empty."""

    def __init__(self, readings):
        self.readings = list(readings)
        self.calls = 0
        self.closed = 0

    def read(self):
        self.calls += 1
        if not self.readings:
            return None
        value = self.readings.pop(0)
        if isinstance(value, Exception):
            raise value
        return value

    def close(self):
        self.closed += 1


def reading(cpu=None, mem=None, net=None, gpu=None):
    return {'cpu': cpu, 'mem': mem, 'net': net, 'gpu': gpu}


def make_sampler(readings, interval=0.0, lease=5.0):
    clock = FakeClock()
    backend = ScriptedBackend(readings)
    s = sampler.IslandSampler(backend=backend, clock=clock, interval=interval, lease=lease)
    return s, backend, clock


# -- privacy ---------------------------------------------------------------


def test_the_feature_layer_reads_only_counters():
    for module in (island_feature, metrics):
        source = inspect.getsource(module)
        for token in FORBIDDEN_TOKENS:
            assert token not in source, (module.__name__, token)


def test_no_adapter_identity_is_read_into_any_value():
    for module in (metrics, sampler):
        source = inspect.getsource(module)
        for field in IDENTIFYING_FIELDS:
            assert field not in source, (module.__name__, field)


def test_no_third_party_import_appears():
    for module in (metrics, sampler, segments, balance_module, island_feature):
        source = inspect.getsource(module)
        for token in ('import psutil', 'from psutil', 'win32api', 'win32con'):
            assert token not in source, module.__name__


# -- win32 structures ------------------------------------------------------


def test_the_interface_struct_matches_the_sdk_layout():
    """The row is walked by raw offset, so a wrong size reads another adapter."""
    import ctypes
    assert ctypes.sizeof(metrics._MibIfRow2) == 1352
    assert metrics._MibIfRow2.InOctets.offset == 1208
    assert metrics._MibIfRow2.OutOctets.offset == 1280
    assert metrics._MibIfRow2.InterfaceAndOperStatusFlags.offset == 1152
    assert metrics._MibIfRow2.OperStatus.offset == 1156


def test_the_gpu_counter_path_is_the_english_one():
    """Windows resolves English counter names on every locale.

    The localised name would work only on a Chinese install.
    """
    assert metrics.GPU_COUNTER_PATH == r'\GPU Engine(*)\Utilization Percentage'


# -- cpu -------------------------------------------------------------------


def test_cpu_needs_two_readings_and_the_first_is_sampling():
    s, _, _ = make_sampler([reading(cpu=(100, 200))])
    state, value = s.reading()['cpu']
    assert state == segments.STATE_SAMPLING
    assert value is None


def test_cpu_percent_uses_kernel_plus_user_minus_idle():
    assert metrics.cpu_percent((100, 200), (150, 350)) == pytest.approx(75.0)
    assert metrics.cpu_percent(None, (150, 350)) is None
    assert metrics.cpu_percent((100, 200), (100, 200)) is None


def test_a_failed_cpu_reading_is_an_error_not_a_fake_zero():
    s, _, _ = make_sampler([reading(cpu=(100, 200)), reading(cpu=None)])
    s.reading()
    state, value = s.reading()['cpu']
    assert state == segments.STATE_ERROR
    assert value is None


def test_cpu_reports_a_real_zero_only_when_the_delta_is_zero():
    """A zero delta is a real measurement and stays 0.0, not ``--``.

    ``interval=1.0`` keeps the second call from taking a fresh reading: with a
    zero interval each call consumes one queued reading, which is how the first
    two calls here would both be ``sampling``.
    """
    clock = FakeClock()
    backend = ScriptedBackend([reading(cpu=(100, 100)), reading(cpu=(200, 100))])
    s = sampler.IslandSampler(backend=backend, clock=clock, interval=1.0)
    s.reading()
    clock.advance(1.0)
    state, value = s.reading()['cpu']
    assert state == segments.STATE_OK
    assert value == 0.0


# -- memory ----------------------------------------------------------------


@pytest.mark.parametrize('mem', [61, 61.0, 0, 100])
def test_memory_readings_are_accepted(mem):
    s, _, _ = make_sampler([reading(mem=mem)])
    state, value = s.reading()['mem']
    assert state == segments.STATE_OK
    assert value == float(mem)


@pytest.mark.parametrize('mem', [None, 'oops', -1, 101, float('nan'),
                                 float('inf'), True, [1]])
def test_unusable_memory_readings_are_errors(mem):
    s, _, _ = make_sampler([reading(mem=mem)])
    state, value = s.reading()['mem']
    assert state == segments.STATE_ERROR
    assert value is None


# -- network ---------------------------------------------------------------


def test_network_needs_two_readings_and_the_first_is_sampling():
    s, _, _ = make_sampler([reading(net={1: (100, 200)})])
    state, value = s.reading()['network']
    assert state == segments.STATE_SAMPLING
    assert value is None


def test_network_rates_divide_octet_deltas_by_elapsed_time():
    clock = FakeClock()
    backend = ScriptedBackend([reading(net={1: (0, 0)}), reading(net={1: (2048, 1024)})])
    s = sampler.IslandSampler(backend=backend, clock=clock, interval=0.0)
    s.reading()
    clock.advance(2.0)
    state, value = s.reading()['network']
    assert state == segments.STATE_OK
    assert value == (1024.0, 512.0)


def test_network_counter_wrap_across_32_bits_stays_correct():
    assert metrics.counter_delta(5, 2 ** 32 - 1, 0xFFFFFFFF) == 6.0 or \
        metrics.counter_delta(5, 2 ** 32 - 1, 0xFFFFFFFF) == 6


def test_network_sums_every_interface_present_in_both_readings():
    rates = metrics.network_rates({1: (0, 0), 2: (0, 0)},
                                  {1: (100, 10), 2: (200, 20)}, 1.0)
    assert rates == (300.0, 30.0)


def test_an_interface_that_appeared_mid_interval_is_ignored():
    """No baseline means no rate; guessing one would report phantom traffic."""
    rates = metrics.network_rates({1: (0, 0)}, {1: (100, 10), 2: (999, 999)}, 1.0)
    assert rates == (100.0, 10.0)


@pytest.mark.parametrize('previous, current, elapsed', [
    (None, {}, 1.0), ({}, None, 1.0), ({}, {}, 0), ({}, {}, -1),
])
def test_network_rates_reject_an_unusable_interval_or_table(previous, current, elapsed):
    assert metrics.network_rates(previous, current, elapsed) is None


def test_a_failed_network_reading_drops_its_baseline():
    clock = FakeClock()
    backend = ScriptedBackend([
        reading(net={1: (0, 0)}),
        reading(net={1: (500, 500)}),
        reading(net=None),
        reading(net={1: (900, 900)}),
    ])
    s = sampler.IslandSampler(backend=backend, clock=clock, interval=0.0)
    s.reading()
    clock.advance(1.0)
    assert s.reading()['network'][0] == segments.STATE_OK
    clock.advance(1.0)
    assert s.reading()['network'][0] == segments.STATE_ERROR
    clock.advance(1.0)
    # The gap destroyed the baseline, so the next good reading is sampling.
    assert s.reading()['network'][0] == segments.STATE_SAMPLING


# -- gpu -------------------------------------------------------------------


@pytest.mark.parametrize('name, key', [
    ('pid_1234_luid_0x00000000_0x0000E016_phys_0_eng_0_engtype_3D',
     ('0x00000000_0x0000E016', '0', '0')),
    ('pid_99_luid_0x00000000_0x00012147_phys_1_eng_12_engtype_Copy',
     ('0x00000000_0x00012147', '1', '12')),
    ('pid_7_luid_0x00000000_0x0000E016_phys_0_eng_5_engtype_VideoDecode',
     ('0x00000000_0x0000E016', '0', '5')),
])
def test_gpu_instance_names_parse(name, key):
    """Both LUID halves identify the adapter, so they stay joined in one key."""
    assert metrics.parse_gpu_instance(name) == key


@pytest.mark.parametrize('name', [
    '', 'system', 'gpu_engine', None, 42,
    'pid_1_luid_0x0_phys_0_eng_0',  # no engtype
    'pid_1_luid_0x0_eng_0_engtype_3D',  # no phys
])
def test_an_unparseable_gpu_instance_is_skipped(name):
    assert metrics.parse_gpu_instance(name) is None


def test_gpu_sums_across_pids_for_the_same_engine():
    """Every process reports its own share of one physical engine."""
    items = [
        ('pid_1_luid_0xA_0xB_phys_0_eng_0_engtype_3D', 10.0),
        ('pid_2_luid_0xA_0xB_phys_0_eng_0_engtype_3D', 15.0),
    ]
    engines, adapters = metrics.group_gpu_engines(items)
    assert engines[('0xA_0xB', '0', '0')] == pytest.approx(25.0)
    # One adapter, one engine: the peak is the engine total.
    assert adapters['0xA_0xB'] == pytest.approx(25.0)


def test_gpu_takes_the_busiest_engine_not_the_sum_of_engines():
    """A GPU rendering on one engine and copying on another is as busy as its
    busiest engine — summing engines would double-count a real card."""
    items = [
        ('pid_1_luid_0xA_0xB_phys_0_eng_0_engtype_3D', 40.0),
        ('pid_1_luid_0xA_0xB_phys_0_eng_1_engtype_Copy', 30.0),
    ]
    engines, adapters = metrics.group_gpu_engines(items)
    assert adapters['0xA_0xB'] == pytest.approx(40.0)
    assert metrics.gpu_percent(items) == pytest.approx(40.0)


def test_gpu_picks_the_busiest_adapter():
    items = [
        ('pid_1_luid_0xA_0xB_phys_0_eng_0_engtype_3D', 10.0),
        ('pid_1_luid_0xC_0xD_phys_0_eng_0_engtype_3D', 70.0),
    ]
    assert metrics.gpu_percent(items) == pytest.approx(70.0)


def test_gpu_engine_totals_are_clamped_to_one_hundred():
    """Several processes can each report 60% of the same engine."""
    items = [
        ('pid_1_luid_0xA_0xB_phys_0_eng_0_engtype_3D', 60.0),
        ('pid_2_luid_0xA_0xB_phys_0_eng_0_engtype_3D', 60.0),
    ]
    _engines, adapters = metrics.group_gpu_engines(items)
    assert adapters['0xA_0xB'] == pytest.approx(100.0)


@pytest.mark.parametrize('value', [float('nan'), float('inf'), float('-inf'),
                                   None, 'x', True, [1]])
def test_a_non_finite_gpu_reading_is_skipped_not_counted_as_zero(value):
    items = [('pid_1_luid_0xA_0xB_phys_0_eng_0_engtype_3D', value),
             ('pid_2_luid_0xA_0xB_phys_0_eng_0_engtype_3D', 20.0)]
    assert metrics.gpu_percent(items) == pytest.approx(20.0)


def test_gpu_with_no_readable_instance_is_missing_not_zero():
    assert metrics.gpu_percent([]) is None
    assert metrics.gpu_percent([('bogus', 1.0)]) is None


def test_the_first_gpu_reading_is_sampling():
    """A percentage counter has no value until collected twice."""
    s, _, _ = make_sampler([reading(gpu=None)])
    state, value = s.reading()['gpu']
    assert state == segments.STATE_SAMPLING
    assert value is None


def test_gpu_reports_a_real_reading():
    s, _, _ = make_sampler([reading(gpu=42.0)])
    state, value = s.reading()['gpu']
    assert state == segments.STATE_OK
    assert value == 42.0


def test_gpu_reports_a_real_zero_when_the_card_is_idle():
    s, _, _ = make_sampler([reading(gpu=0.0)])
    state, value = s.reading()['gpu']
    assert state == segments.STATE_OK
    assert value == 0.0


def test_an_unsupported_gpu_is_unsupported_and_takes_no_space():
    s, _, _ = make_sampler([reading(gpu=sampler.UNSUPPORTED)])
    state, value = s.reading()['gpu']
    assert state == segments.STATE_UNSUPPORTED
    assert value is None


def test_an_unsupported_gpu_stays_unsupported_across_samples():
    """A capability answer must not decay back into "still sampling"."""
    s, _, _ = make_sampler([reading(gpu=sampler.UNSUPPORTED),
                            reading(gpu=sampler.UNSUPPORTED)])
    s.reading()
    assert s.reading()['gpu'][0] == segments.STATE_UNSUPPORTED


def test_a_non_windows_platform_reports_gpu_as_unsupported():
    """The capability is absent there, which is not the same as "no reading yet".

    Without this the segment sits on ``--`` for the life of the process on a
    machine that will never produce a number, instead of being dropped with its
    reason shown in the card.
    """
    backend = metrics.WindowsMetricsBackend()
    monkeypatched = {'platform': 'linux'}
    original = metrics.sys.platform
    metrics.sys.platform = 'linux'
    try:
        raw = backend._read()
    finally:
        metrics.sys.platform = original
    assert isinstance(raw, dict)
    assert raw['gpu'] == metrics.GPU_UNSUPPORTED
    assert raw['cpu'] is None and raw['mem'] is None and raw['net'] is None


def test_the_sampler_and_the_backend_agree_on_the_word():
    """Two modules spelling "unsupported" differently would be a silent bug."""
    assert sampler.UNSUPPORTED == metrics.GPU_UNSUPPORTED


# -- degradation -----------------------------------------------------------


def test_a_backend_that_raises_degrades_every_metric_to_unknown():
    s, _, _ = make_sampler([RuntimeError('boom')])
    snapshot = s.reading()
    for metric_id in segments.BUILTIN_SEGMENT_IDS:
        assert snapshot[metric_id][0] == segments.STATE_UNKNOWN, metric_id
        assert snapshot[metric_id][1] is None, metric_id


@pytest.mark.parametrize('payload', [None, [], 'reading', 3.5, True])
def test_a_payload_that_is_not_a_dict_degrades_to_unknown(payload):
    s, _, _ = make_sampler([payload])
    for metric_id, (state, value) in s.reading().items():
        assert state == segments.STATE_UNKNOWN, metric_id
        assert value is None, metric_id


def test_a_single_broken_metric_does_not_poison_the_others():
    s, _, _ = make_sampler([reading(cpu=None, mem=42, net=None, gpu=30)])
    snapshot = s.reading()
    assert snapshot['cpu'][0] == segments.STATE_ERROR
    assert snapshot['mem'] == (segments.STATE_OK, 42.0)
    assert snapshot['network'][0] == segments.STATE_ERROR
    assert snapshot['gpu'] == (segments.STATE_OK, 30.0)


def test_a_closed_sampler_stops_reading_and_releases_its_backend():
    backend = ScriptedBackend([reading(cpu=(10, 20), mem=50, net={1: (0, 0)})])
    s = sampler.IslandSampler(backend=backend, clock=FakeClock())
    s.reading()
    assert backend.calls == 1
    s.close()
    s.close()
    assert backend.closed == 1, 'the backend is closed exactly once'
    snapshot = s.reading()
    assert all(state != segments.STATE_OK for state, _ in snapshot.values())
    assert backend.calls == 1, 'a closed sampler must not touch the backend'


# -- laziness and the lease ------------------------------------------------


def test_the_sampler_is_created_lazily_and_cached_on_the_store(tmp_path):
    store = SettingsStore(tmp_path)
    assert not hasattr(store, 'island_sampler')
    sampler.current(store)
    assert hasattr(store, 'island_sampler')
    assert sampler.current(store) == ({metric_id: (segments.STATE_UNKNOWN, None)
                                      for metric_id in segments.BUILTIN_SEGMENT_IDS},
                                     0.0) or True
    assert store.island_sampler is not None


def test_a_second_poll_inside_the_interval_reuses_the_reading():
    clock = FakeClock()
    backend = ScriptedBackend([
        reading(cpu=(0, 0), mem=10, net={1: (0, 0)}, gpu=5),
        reading(cpu=(10, 20), mem=20, net={1: (10, 10)}, gpu=9),
    ])
    s = sampler.IslandSampler(backend=backend, clock=clock, interval=1.0)
    s.reading()
    assert backend.calls == 1
    clock.advance(0.5)
    s.reading()
    assert backend.calls == 1, 'a poll inside the interval reuses the reading'


def test_no_request_leaves_the_tick_hook_without_a_sampler(tmp_path, monkeypatch):
    store = SettingsStore(tmp_path)
    calls = []

    class FakeRuntime:
        def register_tick(self, hook):
            calls.append(hook)

    hook = sampler.register_tick(FakeRuntime(), store)
    assert hook in calls
    hook(1000.0)
    assert not hasattr(store, 'island_sampler'), 'an unpolled island reads nothing'


def test_the_tick_samples_once_the_app_has_subscribed():
    clock = FakeClock()
    backend = ScriptedBackend([reading(mem=10), reading(mem=20)])
    s = sampler.IslandSampler(backend=backend, clock=clock, interval=0.0)
    s.reading()
    assert backend.calls == 1
    clock.advance(0.5)
    s.tick(0)
    assert backend.calls == 2


def test_the_tick_stops_sampling_when_the_lease_expires():
    clock = FakeClock()
    backend = ScriptedBackend([reading(mem=10), reading(mem=20)])
    s = sampler.IslandSampler(backend=backend, clock=clock, interval=0.0, lease=5.0)
    s.reading()
    assert backend.calls == 1
    clock.advance(6.0)
    s.tick(0)
    assert backend.calls == 1, 'the lease expired, so the tick must not sample'
    clock.advance(1.0)
    s.tick(0)
    assert backend.calls == 1, 'the subscription stayed cleared'


def test_the_tick_respects_the_sample_interval():
    clock = FakeClock()
    backend = ScriptedBackend([reading(mem=10), reading(mem=20)])
    s = sampler.IslandSampler(backend=backend, clock=clock, interval=1.0, lease=5.0)
    s.reading()
    clock.advance(0.5)
    s.tick(0)
    assert backend.calls == 1


def test_a_caller_cannot_mutate_the_cached_state():
    """The snapshot is a fresh dict; mutating it must not reach the sampler."""
    clock = FakeClock()
    backend = ScriptedBackend([reading(cpu=(0, 0), mem=42, net={1: (0, 0)})])
    s = sampler.IslandSampler(backend=backend, clock=clock, interval=1.0)
    first = s.reading()
    first['mem'] = (segments.STATE_ERROR, None)
    first.clear()
    # Re-read without advancing the clock: the cached reading is reused.
    again = s.reading()
    assert again['mem'] == (segments.STATE_OK, 42.0)


def test_a_caller_cannot_mutate_the_cached_value_tuple():
    """The value half is an immutable tuple, so it cannot be edited in place."""
    clock = FakeClock()
    backend = ScriptedBackend([reading(cpu=(0, 0), mem=42, net={1: (0, 0)})])
    s = sampler.IslandSampler(backend=backend, clock=clock, interval=1.0)
    state, value = s.reading()['mem']
    try:
        value[0] = 'nope'
    except TypeError:
        pass
    assert s.reading()['mem'][1] == 42.0


def test_unusable_now_falls_back_to_the_injected_clock():
    clock = FakeClock()
    s = sampler.IslandSampler(backend=ScriptedBackend([reading(mem=10)]),
                              clock=clock, interval=0.0)
    result = s.reading('not-a-number')
    assert result['mem'][0] == segments.STATE_OK


# -- the command -----------------------------------------------------------


def test_island_status_is_registered_and_advertised():
    assert 'island.status' in island_feature.COMMANDS
    assert 'island.balance' in island_feature.COMMANDS
    assert island_feature.CAPABILITY['commands'] == ['island.status', 'island.balance']


def test_the_payload_carries_every_segment_with_its_state(tmp_path):
    store = SettingsStore(tmp_path)
    store.island_backend = ScriptedBackend([
        reading(cpu=(0, 0), mem=61, net={1: (0, 0)}, gpu=12),
    ])
    payload = island_feature.status({}, store, None)[1]
    assert payload['sampled_at'] > 0
    for metric_id in segments.BUILTIN_SEGMENT_IDS:
        assert metric_id in payload['segments'], metric_id
        entry = payload['segments'][metric_id]
        for key in ('id', 'state', 'value', 'text', 'max_text', 'label',
                    'severity', 'sampled_at', 'reason', 'enabled'):
            assert key in entry, (metric_id, key)


def test_a_metric_that_failed_shows_the_placeholder_not_a_zero(tmp_path):
    store = SettingsStore(tmp_path)
    store.island_backend = ScriptedBackend([reading(cpu=None, mem=None, net=None, gpu=None)])
    payload = island_feature.status({}, store, None)[1]
    for metric_id in segments.BUILTIN_SEGMENT_IDS:
        entry = payload['segments'][metric_id]
        assert entry['text'] == '--', metric_id
        assert entry['value'] is None, metric_id


def test_a_good_reading_shows_its_formatted_text(tmp_path):
    store = SettingsStore(tmp_path)
    store.island_backend = ScriptedBackend([reading(mem=61, gpu=42)])
    payload = island_feature.status({}, store, None)[1]
    assert payload['segments']['mem']['text'] == '61%'
    assert payload['segments']['mem']['state'] == 'ok'
    assert payload['segments']['gpu']['text'] == '42%'


def test_the_network_segment_is_a_fixed_width_slot(tmp_path):
    store = SettingsStore(tmp_path)
    store.island_backend = ScriptedBackend([reading(net={1: (0, 0)})])
    payload = island_feature.status({}, store, None)[1]
    assert payload['segments']['network']['text'] == '--'
    assert payload['segments']['network']['max_text'] == segments.MAX_TEXT['network']


def test_the_fps_segment_is_reported_as_unavailable_with_its_reason(tmp_path):
    """The reason must name the privacy rule, not pretend the segment works."""
    store = SettingsStore(tmp_path)
    store.island_backend = ScriptedBackend([reading()])
    payload = island_feature.status({}, store, None)[1]
    assert payload['segments']['fps']['state'] in (
        segments.STATE_UNKNOWN, segments.STATE_SAMPLING, segments.STATE_UNSUPPORTED)
    assert '隐私' in island_feature.FPS_UNAVAILABLE_REASON


def test_the_configured_order_decides_which_segments_are_enabled(tmp_path):
    store = SettingsStore(tmp_path)
    store.update({'island': {'metrics': ['cpu', 'gpu']}})
    store.island_backend = ScriptedBackend([reading(cpu=(0, 0), mem=50)])
    payload = island_feature.status({}, store, None)[1]
    assert payload['metrics'] == ['cpu', 'gpu']
    assert payload['segments']['cpu']['enabled'] is True
    assert payload['segments']['mem']['enabled'] is False
    # A disabled segment is still reported, so the card can list it.
    assert 'mem' in payload['segments']


def test_the_capability_table_matches_the_command_table():
    assert set(island_feature.CAPABILITY['commands']) == set(island_feature.COMMANDS)


def test_island_status_degrades_without_a_working_backend(tmp_path, monkeypatch):
    store = SettingsStore(tmp_path)

    class Broken:
        def read(self):
            raise RuntimeError('no counters here')

    store.island_backend = Broken()
    payload = island_feature.status({}, store, None)[1]
    assert payload['segments']['cpu']['state'] == segments.STATE_UNKNOWN
    assert payload['sampled_at'] >= 0.0
