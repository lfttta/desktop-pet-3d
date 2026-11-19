"""Island system-metrics contracts.

Every Win32 call is replaced by an injected fake reading, so nothing here
touches the real machine. The privacy boundary is asserted at source level:
the module may only read processor, memory and interface counters.
"""

import inspect

import pytest

from service import commands
from service.commands import dispatch
from service.features import island as island_feature
from service.features.island import (
    IslandSampler,
    SAMPLE_KEY_ORDER,
    UNKNOWN,
    counter_delta,
    cpu_percent,
    network_rates,
    unknown_status,
)
from service.settings import SettingsStore

FORBIDDEN_TOKENS = (
    'GetWindowText', 'GetWindowThreadProcessId', 'QueryFullProcessImageName',
    'GetProcessImageFileName', 'OpenProcess', 'GetForegroundWindow',
    'GetLastInputInfo', 'psutil', 'win32gui', 'win32process',
)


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

    def read(self):
        self.calls += 1
        if not self.readings:
            return None
        value = self.readings.pop(0)
        if isinstance(value, Exception):
            raise value
        return value


def reading(cpu=None, mem=None, net=None):
    return {'cpu': cpu, 'mem': mem, 'net': net}


def sampler(readings, interval=0.0, lease=5.0):
    clock = FakeClock()
    backend = ScriptedBackend(readings)
    s = IslandSampler(backend=backend, clock=clock, interval=interval, lease=lease)
    return s, backend, clock


# -- fixed shape -----------------------------------------------------------


def test_unknown_status_has_the_declared_fixed_shape():
    document = unknown_status()
    assert tuple(document) == SAMPLE_KEY_ORDER
    for key in ('cpu', 'mem', 'net_down', 'net_up'):
        assert document[key] == UNKNOWN
    assert document['sampled_at'] == 0.0


def test_status_keeps_the_fixed_shape_and_never_names_private_data():
    s, _, _ = sampler([reading(cpu=(100, 200), mem=61, net={7: (10, 20)})])
    document = s.status()
    assert tuple(document) == SAMPLE_KEY_ORDER
    for key in document:
        lowered = key.lower()
        for forbidden in ('title', 'process', 'exe', 'path', 'window', 'text', 'content'):
            assert forbidden not in lowered
    assert document['mem'] == 61.0
    assert document['sampled_at'] == 1000.0


def test_module_reads_only_machine_load_counters():
    source = inspect.getsource(island_feature)
    for token in FORBIDDEN_TOKENS:
        assert token not in source


def test_module_uses_interface_counters_not_identifying_data():
    # GetIfTable2 exposes adapter names; the module must not read them into any
    # value. The struct has the fields because the layout requires them, but
    # only index/type/status/octets are ever touched.
    source = inspect.getsource(island_feature)
    for token in ('.Alias', '.Description', '.InterfaceGuid', '.PhysicalAddress',
                  '.InterfaceLuid', '.PermanentPhysicalAddress'):
        assert token not in source


def test_the_interface_struct_matches_the_sdk_layout():
    # The row is walked by raw offset, so a wrong size reads another adapter's
    # counters. 1352 bytes with InOctets at 1208 is the documented x64 layout.
    import ctypes
    assert ctypes.sizeof(island_feature._MibIfRow2) == 1352
    assert island_feature._MibIfRow2.InOctets.offset == 1208
    assert island_feature._MibIfRow2.OutOctets.offset == 1280
    assert island_feature._MibIfRow2.InterfaceAndOperStatusFlags.offset == 1152
    assert island_feature._MibIfRow2.OperStatus.offset == 1156


def test_module_declares_a_standard_library_only_dependency_set():
    source = inspect.getsource(island_feature)
    for token in ('import psutil', 'from psutil', 'win32api', 'win32con'):
        assert token not in source


# -- degradation -----------------------------------------------------------


def test_a_backend_that_raises_degrades_every_metric_to_unknown():
    s, _, _ = sampler([RuntimeError('boom')])
    document = s.status()
    assert document['cpu'] == UNKNOWN
    assert document['mem'] == UNKNOWN
    assert document['net_down'] == UNKNOWN
    assert document['net_up'] == UNKNOWN


@pytest.mark.parametrize('payload', [None, [], 'reading', 3.5, True])
def test_a_payload_that_is_not_a_dict_degrades_to_unknown(payload):
    s, _, _ = sampler([payload])
    assert s.status() == unknown_status()


def test_a_single_broken_metric_does_not_poison_the_others():
    s, _, _ = sampler([reading(cpu=None, mem=42, net=None)])
    document = s.status()
    assert document['cpu'] == UNKNOWN
    assert document['mem'] == 42.0
    assert document['net_down'] == UNKNOWN


@pytest.mark.parametrize('mem', [None, 'oops', -1, 101, float('nan'), float('inf'),
                                 True, [1]])
def test_unusable_memory_readings_are_unknown(mem):
    s, _, _ = sampler([reading(mem=mem)])
    assert s.status()['mem'] == UNKNOWN


def test_a_closed_sampler_stops_reading_and_reports_unknown():
    backend = ScriptedBackend([reading(cpu=(10, 20), mem=50, net={1: (0, 0)})])
    s = IslandSampler(backend=backend, clock=FakeClock())
    s.status()
    assert backend.calls == 1
    s.close()
    s.close()
    assert s.status()['cpu'] == UNKNOWN
    assert backend.calls == 1


# -- CPU --------------------------------------------------------------------


def test_cpu_needs_two_readings_and_the_first_is_unknown():
    s, _, _ = sampler([reading(cpu=(100, 50)), reading(cpu=(150, 150))])
    assert s.status()['cpu'] == UNKNOWN
    document = s.status()
    # idle delta 50, busy delta 100 -> 100 / 150 = 66.7 %
    assert document['cpu'] == pytest.approx(66.7, abs=0.1)


def test_cpu_percent_uses_kernel_plus_user_minus_idle():
    assert cpu_percent((100, 60), (160, 160)) == pytest.approx(100 * 100.0 / 160)
    assert cpu_percent(None, (1, 1)) is None
    assert cpu_percent((0, 0), (0, 0)) is None
    assert cpu_percent((10, 5), (5, 5)) is None   # non-increasing total


def test_a_failed_cpu_reading_drops_the_baseline_instead_of_faking_zero():
    s, _, _ = sampler([reading(cpu=(100, 50)), reading(cpu=None), reading(cpu=(200, 150))])
    assert s.status()['cpu'] == UNKNOWN   # baseline of the first reading
    assert s.status()['cpu'] == UNKNOWN   # failure cleared the baseline
    assert s.status()['cpu'] == pytest.approx(300 * 100.0 / 600, abs=0.1)


# -- network ----------------------------------------------------------------


def test_network_needs_two_readings_and_the_first_is_unknown():
    s, _, _ = sampler([reading(net={7: (1000, 500)})], interval=0.0)
    first = s.status()
    assert first['net_down'] == UNKNOWN and first['net_up'] == UNKNOWN
    second = s.status()
    # The backend queue is empty now, so no second reading existed at all.
    assert second['net_down'] == UNKNOWN


def test_network_rates_divide_octet_deltas_by_elapsed_time():
    clock = FakeClock()
    backend = ScriptedBackend([reading(net={7: (1000, 500)}), reading(net={7: (3048, 1524)})])
    s = IslandSampler(backend=backend, clock=clock, interval=0.0)
    s.status()
    clock.advance(1.0)
    document = s.status()
    assert document['net_down'] == pytest.approx(2048.0)
    assert document['net_up'] == pytest.approx(1024.0)


def test_network_counter_wrap_across_32_bits_stays_correct():
    # GetIfTable2 counters are 64-bit, so the default mask never wraps. The
    # modular arithmetic still has to reproduce the 32-bit wrap that DWORD
    # counters (and the earlier GetIfTable path) exhibit, so the mask is
    # exercised explicitly.
    assert counter_delta(0x00000100, 0xFFFFFF00, 0xFFFFFFFF) == 0x200
    assert counter_delta(10, 5, 0xFFFFFFFF) == 5
    assert counter_delta(10, 5) == 5


def test_network_sums_every_interface_present_in_both_readings():
    previous = {1: (100, 100), 2: (500, 500)}
    current = {1: (300, 200), 2: (700, 900), 3: (999999, 999999)}
    down, up = network_rates(previous, current, 1.0)
    # Interface 3 is new and has no baseline; its counters are not guessed.
    assert down == 400.0
    assert up == 500.0


def test_network_rates_reject_an_unusable_interval_or_table():
    assert network_rates({1: (0, 0)}, {1: (10, 10)}, 0) is None
    assert network_rates(None, {1: (10, 10)}, 1.0) is None
    assert network_rates({1: (0, 0)}, 'oops', 1.0) is None


def test_a_failed_network_reading_drops_its_baseline():
    s, _, clock = sampler([reading(net={7: (0, 0)}), reading(net=None),
                           reading(net={7: (100, 100)})], interval=0.0)
    s.status()
    clock.advance(1.0)
    assert s.status()['net_down'] == UNKNOWN
    clock.advance(1.0)
    assert s.status()['net_down'] == UNKNOWN


# -- lazy creation and the subscriber lease ---------------------------------


def test_the_sampler_is_created_lazily_and_cached_on_the_store(tmp_path):
    store = SettingsStore(tmp_path)
    backend = ScriptedBackend([reading(mem=50)])
    store.island_backend = backend
    assert getattr(store, 'island_sampler', None) is None
    event, payload = island_feature.status({'id': 'i', 'payload': {}}, store, None)
    assert event == 'result'
    assert payload['mem'] == 50.0
    assert isinstance(store.island_sampler, IslandSampler)


def test_a_second_poll_inside_the_interval_reuses_the_reading():
    store = SettingsStore.__new__(SettingsStore)
    clock = FakeClock()
    backend = ScriptedBackend([reading(mem=50)])
    store.island_sampler = IslandSampler(backend=backend, clock=clock, interval=1.0)
    island_feature.status({'id': 'i', 'payload': {}}, store, None)
    island_feature.status({'id': 'i2', 'payload': {}}, store, None)
    assert backend.calls == 1
    clock.advance(1.1)
    island_feature.status({'id': 'i3', 'payload': {}}, store, None)
    assert backend.calls == 2


def test_no_request_leaves_the_tick_hook_without_a_sampler(tmp_path, monkeypatch):
    store = SettingsStore(tmp_path)
    backend = ScriptedBackend([reading(mem=50)])
    store.island_backend = backend
    hooked = {}

    class Runtime:
        def register_tick(self, hook):
            hooked['hook'] = hook

    hook = island_feature.register_tick(Runtime(), store)
    assert hooked['hook'] is hook
    for _ in range(5):
        hook(1.0)
    assert backend.calls == 0
    assert getattr(store, 'island_sampler', None) is None


def test_the_tick_samples_once_the_app_has_subscribed():
    clock = FakeClock()
    backend = ScriptedBackend([reading(cpu=(100, 50), mem=60, net={1: (0, 0)})])
    s = IslandSampler(backend=backend, clock=clock, interval=1.0, lease=5.0)
    s.status()
    assert backend.calls == 1
    clock.advance(1.0)
    s.tick()
    assert backend.calls == 2


def test_the_tick_stops_sampling_when_the_lease_expires():
    clock = FakeClock()
    backend = ScriptedBackend([reading(mem=60)])
    s = IslandSampler(backend=backend, clock=clock, interval=1.0, lease=5.0)
    s.status()
    assert backend.calls == 1
    clock.advance(5.5)
    s.tick()
    assert backend.calls == 1, 'an expired lease must not sample'
    clock.advance(10.0)
    s.tick()
    assert backend.calls == 1
    # A new request re-subscribes and sampling resumes.
    s.status()
    assert backend.calls == 2


def test_the_tick_respects_the_sample_interval():
    clock = FakeClock()
    backend = ScriptedBackend([reading(mem=60)])
    s = IslandSampler(backend=backend, clock=clock, interval=1.0, lease=5.0)
    s.status()
    clock.advance(0.4)
    s.tick()
    assert backend.calls == 1
    clock.advance(0.7)
    s.tick()
    assert backend.calls == 2


def test_a_caller_cannot_mutate_the_cached_status():
    clock = FakeClock()
    backend = ScriptedBackend([reading(mem=50), reading(mem=50)])
    s = IslandSampler(backend=backend, clock=clock, interval=1.0)
    first = s.status()
    first['mem'] = 'tampered'
    first['cpu'] = 999
    again = s.status()
    assert again['mem'] == 50.0
    assert again['cpu'] == UNKNOWN
    assert backend.calls == 1


def test_unusable_now_falls_back_to_the_injected_clock():
    s, _, _ = sampler([reading(mem=50), reading(mem=50)])
    assert s.status(now='later')['sampled_at'] == 1000.0
    assert s.status(now=None)['sampled_at'] == 1000.0


# -- command registry -------------------------------------------------------


def test_island_status_is_registered_and_advertised(tmp_path):
    store = SettingsStore(tmp_path)
    assert 'island.status' in commands.HANDLERS
    _, payload = dispatch({'type': 'hello', 'id': 'hello',
                           'payload': {'protocol_version': 1}}, store)
    assert payload['features']['island'] == {
        'available': True, 'reason': '', 'commands': ['island.status'],
    }


def test_island_status_degrades_without_a_working_backend(tmp_path, monkeypatch):
    store = SettingsStore(tmp_path)

    class Broken:
        def read(self):
            raise RuntimeError('no Win32 here')

    store.island_backend = Broken()
    event, payload = island_feature.status({'id': 'i', 'payload': {}}, store, None)
    assert event == 'result'
    assert payload == unknown_status()


def test_island_status_matches_its_capability_and_command_table():
    assert island_feature.NAME == 'island'
    assert island_feature.CAPABILITY['commands'] == ['island.status']
    assert set(island_feature.COMMANDS) == {'island.status'}
