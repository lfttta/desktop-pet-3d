"""The module switch must stop the background work, not only the commands.

The 功能 page tells the user that switching a module off stops "菜单入口和后台能力
一起停用". Gating only `dispatch()` would make that sentence false: every
background behaviour here is a runtime tick hook, and a hook keeps running after
the request path has been refused. These tests pin the tick half of the switch.
"""

import json

import pytest

from service.feature_gate import enabled_modules, module_enabled
from service.features import growth, memory, timers
from service.features.timers import register_tick as register_timers_tick
from service.settings import SettingsStore


class _Store:
    """The smallest thing `module_enabled` reads: a settings document."""

    def __init__(self, settings):
        self.settings = settings


def _store_with(enabled):
    return _Store({'features': {'enabled': enabled}})


def test_an_absent_group_never_blocks():
    assert enabled_modules(_Store({})) is None
    assert module_enabled(_Store({}), 'autonomy') is True


def test_a_listed_module_runs_and_an_unlisted_one_does_not():
    store = _store_with(['chat', 'memory'])
    assert module_enabled(store, 'memory') is True
    assert module_enabled(store, 'autonomy') is False


def test_an_empty_list_turns_every_module_off():
    """Not the same as an absent group: this is the user's explicit choice."""
    store = _store_with([])
    assert enabled_modules(store) == frozenset()
    assert module_enabled(store, 'chat') is False


@pytest.mark.parametrize('settings', [
    {'features': 'chat'},
    {'features': {'enabled': 'chat'}},
    {'features': {'enabled': None}},
    {'features': {}},
    'not a dict',
    None,
])
def test_a_damaged_group_means_unconstrained(settings):
    """A hand-edited file must not silently lose every feature.

    The store repairs these before they reach the gate in practice; when one
    slips through, "may everything run" is the safer answer than "refuse
    everything", because the latter looks like a broken install.
    """
    assert enabled_modules(_Store({'features': settings} if settings is not None else {})) is None


def test_the_gate_reads_the_same_answer_as_the_command_gate(tmp_path):
    """One reader, not two: the dispatch gate delegates to this module."""
    from service.commands import _enabled_modules
    store = SettingsStore(tmp_path)
    store.update({'features': {'enabled': ['chat']}})
    assert _enabled_modules(store) == enabled_modules(store)
    assert _enabled_modules(store) == frozenset({'chat'})


class _TickRuntime:
    def __init__(self):
        self.hooks = []

    def register_tick(self, hook):
        self.hooks.append(hook)


class _Database:
    """Just enough for the timers hook: a connection that records nothing."""

    def __init__(self):
        self.calls = 0

    def connection(self):
        self.calls += 1
        raise AssertionError('the timer hook must not touch storage when off')

    def transaction(self):
        self.calls += 1
        raise AssertionError('the timer hook must not touch storage when off')


def test_the_timer_hook_stops_reading_storage_when_switched_off():
    store = _store_with(['chat'])
    runtime = _TickRuntime()
    database = _Database()
    hook = register_timers_tick(runtime, database, store)
    assert hook is not None
    hook(1.0)
    assert database.calls == 0


def test_the_timer_hook_runs_when_the_module_is_on():
    store = _store_with(['timers'])
    runtime = _TickRuntime()
    fired = []

    class _Db:
        def transaction(self):
            fired.append('touched')
            raise RuntimeError('stop here: reaching storage is the assertion')

    hook = register_timers_tick(runtime, _Db(), store)
    with pytest.raises(RuntimeError):
        hook(1.0)
    assert fired == ['touched']


def test_an_older_document_with_no_group_still_fires_timers():
    """`register_tick(runtime, database)` with no store keeps working."""
    runtime = _TickRuntime()
    fired = []

    class _Db:
        def transaction(self):
            fired.append('touched')
            raise RuntimeError('stop here')

    hook = register_timers_tick(runtime, _Db())
    with pytest.raises(RuntimeError):
        hook(1.0)
    assert fired == ['touched']


def test_the_growth_scan_skips_a_switched_off_module():
    store = _store_with(['chat'])
    calls = []

    class _Ctx:
        database = None
        store = None

        def register_tick(self, hook):
            calls.append(hook)

    class _Db:
        growth_tick_v1 = False

        def transaction(self):
            calls.append('transaction')
            raise RuntimeError('stop here')

    _Ctx.database = _Db()
    growth.register_tick(_Ctx(), store=store)
    assert len(calls) == 1, 'the hook is still registered; the switch is checked inside'
    hook = calls[0]
    # growth.enabled defaults to False, so the module switch is not the only
    # gate; this asserts the module check itself, before the config read.
    hook(1.0)
    assert 'transaction' not in calls


def test_the_memory_tick_still_flushes_the_outbox_when_off():
    """Accepted writes are data, not new work: a switch-off must not lose them."""
    drained = []
    scheduled = []

    class _Writer:
        def process_outbox(self, _store):
            drained.append('yes')

    class _Store:
        settings = {'features': {'enabled': ['chat']}}

    class _Ctx:
        database = None
        store = _Store()

        def register_tick(self, hook):
            scheduled.append(hook)

    class _Database:
        memory_tick_v3 = False

    class _Jobs:
        def tick(self, *_args, **_kwargs):
            scheduled.append('jobs')

    from service.features import memory as memory_feature
    # The two collaborators are module-level names; patching them for this test
    # must be undone, or every later memory test in the session sees these stubs
    # instead of the real writer.
    original_writer, original_jobs = memory_feature.writer, memory_feature.jobs
    memory_feature.writer = _Writer()
    memory_feature.jobs = _Jobs()
    try:
        memory_feature._register_tick(_Database(), object(), _Ctx())
        hook = scheduled[0]
        hook(1.0)
    finally:
        memory_feature.writer = original_writer
        memory_feature.jobs = original_jobs
    assert drained == ['yes'], 'the outbox is drained before the switch is read'
    assert 'jobs' not in scheduled, 'no new work is scheduled while the module is off'


def test_the_island_sampler_needs_no_tick_gate(tmp_path):
    """The island heartbeat samples only while the app keeps asking.

    There is nothing to stop: the sampler is created by the first
    `island.status` request, and the dispatch gate already refuses that
    request once the module is off.
    """
    from service.island import sampler
    assert not hasattr(sampler, 'module_enabled'), \
        'the sampler is request-driven; a tick gate here would be dead code'
