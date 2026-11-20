"""Interval-limited island sampler with a subscriber lease.

The sampler does not know how a status document is shaped for the wire; it
reports per-metric ``(state, value)`` pairs and lets the command layer compose
the payload. Keeping the state decision here means "no reading yet" and "this
reading failed" stay distinguishable all the way to the capsule, which is what
stops a first sample from looking like a real zero.

Two laziness layers, both inherited from the module this one replaces:

- the sampler is created on the first ``island.status`` request, and
- its tick hook reads the machine only while a request subscribed within
  ``SUBSCRIBER_LEASE_SECONDS``. An app that hides the island stops polling, the
  lease expires, and the service stops touching the counters.
"""

import time

from . import metrics, segments

SAMPLE_INTERVAL_SECONDS = 1.0
SUBSCRIBER_LEASE_SECONDS = 5.0

#: Raw backend value meaning "this machine has no such counter at all". Re-exported
#: from :mod:`metrics` so the two modules cannot drift apart on the spelling.
UNSUPPORTED = metrics.GPU_UNSUPPORTED


def _pair(value):
    """Two non-negative integers, or ``None``."""
    if not isinstance(value, (tuple, list)) or len(value) != 2:
        return None
    try:
        first = int(value[0])
        second = int(value[1])
    except (TypeError, ValueError, OverflowError):
        return None
    if first < 0 or second < 0:
        return None
    return (first, second)


def _octet_table(value):
    """``{interface index: (in, out)}`` with integer counters, or ``None``."""
    if not isinstance(value, dict):
        return None
    table = {}
    for index, counters in value.items():
        pair = _pair(counters)
        if pair is None:
            continue
        try:
            table[int(index)] = pair
        except (TypeError, ValueError, OverflowError):
            continue
    return table


def _percent(value):
    """Finite 0..100 reading, or ``None``."""
    if isinstance(value, bool):
        return None
    try:
        number = float(value)
    except (TypeError, ValueError):
        return None
    if number != number or number in (float('inf'), float('-inf')):
        return None
    if not 0.0 <= number <= 100.0:
        return None
    return number


class IslandSampler:
    """Interval-limited reader that reports one state per metric.

    ``reading`` serves a request: it extends the lease and samples when the
    cached reading is missing or old. ``tick`` is the registered hook and only
    samples while a request happened within the lease. The previous raw counters
    are kept per metric, so a transient failure of one probe does not destroy
    another metric's baseline.
    """

    def __init__(self, backend=None, clock=None,
                 interval=SAMPLE_INTERVAL_SECONDS, lease=SUBSCRIBER_LEASE_SECONDS):
        self._backend = backend if backend is not None else metrics.WindowsMetricsBackend()
        self._clock = clock if callable(clock) else time.time
        self._interval = max(0.0, float(interval))
        self._lease = max(0.0, float(lease))
        self._states = {}
        self._values = {}
        self._sampled_at = 0.0
        self._last_sample = None
        self._last_subscription = None
        self._previous_cpu = None
        self._previous_net = None
        self._closed = False

    # -- public ------------------------------------------------------------

    def reading(self, now=None):
        """Serve one request; returns ``{metric id: (state, value)}``."""
        moment = self._moment(now)
        self._last_subscription = moment
        if self._last_sample is None or moment - self._last_sample >= self._interval:
            self._sample(moment)
        return self._snapshot()

    def sampled_at(self):
        """Epoch seconds of the reading currently served."""
        return self._sampled_at

    def tick(self, now=None):
        """Service-thread heartbeat: sample only while someone is subscribed.

        ``now`` is the runtime's monotonic tick clock and is deliberately not
        forwarded: request timestamps come from ``self._clock``, and comparing
        the two bases would make the lease look forever unexpired. Tests advance
        the injected clock instead of passing a tick value.
        """
        moment = self._moment(None)
        if self._closed or self._last_subscription is None:
            return
        if moment - self._last_subscription > self._lease:
            # The app stopped polling (island hidden or service client gone).
            self._last_subscription = None
            return
        if self._last_sample is None or moment - self._last_sample >= self._interval:
            self._sample(moment)

    def close(self):
        """Release the backend. Safe to call repeatedly."""
        self._closed = True
        backend = self._backend
        self._backend = None
        close = getattr(backend, 'close', None)
        if callable(close):
            try:
                close()
            except Exception:
                pass
        self._previous_cpu = None
        self._previous_net = None
        self._states = {}
        self._values = {}

    # -- internals ---------------------------------------------------------

    def _snapshot(self):
        """A copy safe for the caller to own."""
        snapshot = {}
        for metric_id in segments.BUILTIN_SEGMENT_IDS:
            state = self._states.get(metric_id, segments.STATE_SAMPLING)
            snapshot[metric_id] = (state, self._values.get(metric_id))
        return snapshot

    def _moment(self, value):
        """Resolve one moment; an unusable value means "right now"."""
        if value is not None:
            try:
                number = float(value)
            except (TypeError, ValueError):
                number = None
            if number is not None and number == number \
                    and number not in (float('inf'), float('-inf')):
                return number
        try:
            return float(self._clock())
        except Exception:
            return 0.0

    def _sample(self, moment):
        if self._closed:
            self._states = {}
            self._values = {}
            self._sampled_at = moment
            self._last_sample = moment
            return
        raw = None
        backend = self._backend
        if backend is not None:
            try:
                raw = backend.read()
            except Exception:
                raw = None
        if not isinstance(raw, dict):
            # No reading at all: every metric is unknown and no baseline
            # survives, so the next good reading only re-establishes one.
            for metric_id in segments.BUILTIN_SEGMENT_IDS:
                self._states[metric_id] = segments.STATE_UNKNOWN
                self._values[metric_id] = None
            self._previous_cpu = None
            self._previous_net = None
            self._sampled_at = moment
            self._last_sample = moment
            return
        self._sample_cpu(raw.get('cpu'))
        self._sample_mem(raw.get('mem'))
        self._sample_net(raw.get('net'), moment)
        self._sample_gpu(raw.get('gpu'))
        self._sampled_at = moment
        self._last_sample = moment

    def _sample_cpu(self, value):
        counters = _pair(value)
        if counters is None:
            self._previous_cpu = None
            self._set(segments.CPU, segments.STATE_ERROR, None)
            return
        previous = self._previous_cpu
        self._previous_cpu = counters
        if previous is None:
            # One reading is not a rate: report "still sampling", never 0%.
            self._set(segments.CPU, segments.STATE_SAMPLING, None)
            return
        percent = metrics.cpu_percent(previous, counters)
        if percent is None:
            self._previous_cpu = None
            self._set(segments.CPU, segments.STATE_ERROR, None)
            return
        self._set(segments.CPU, segments.STATE_OK, round(percent, 1))

    def _sample_mem(self, value):
        percent = _percent(value)
        if percent is None:
            self._set(segments.MEM, segments.STATE_ERROR, None)
            return
        self._set(segments.MEM, segments.STATE_OK, percent)

    def _sample_net(self, value, moment):
        table = _octet_table(value)
        if table is None:
            # A failed probe drops the baseline: the next good reading only
            # re-establishes it, so no phantom rate is reported across the gap.
            self._previous_net = None
            self._set(segments.NETWORK, segments.STATE_ERROR, None)
            return
        previous = self._previous_net
        self._previous_net = (table, moment)
        if previous is None:
            self._set(segments.NETWORK, segments.STATE_SAMPLING, None)
            return
        rates = metrics.network_rates(previous[0], table, moment - previous[1])
        if rates is None:
            self._set(segments.NETWORK, segments.STATE_ERROR, None)
            return
        self._set(segments.NETWORK, segments.STATE_OK,
                  (round(rates[0], 1), round(rates[1], 1)))

    def _sample_gpu(self, value):
        if value == UNSUPPORTED:
            # A static capability: this machine has no GPU counters. The
            # segment takes no space and the card explains why.
            self._set(segments.GPU, segments.STATE_UNSUPPORTED, None)
            return
        percent = _percent(value)
        if percent is None:
            # A percentage counter has no value until it has been collected
            # twice; that is "not yet", not "zero" and not a failure.
            previous_state = self._states.get(segments.GPU)
            state = (segments.STATE_UNKNOWN
                     if previous_state == segments.STATE_OK
                     else segments.STATE_SAMPLING)
            self._set(segments.GPU, state, None)
            return
        self._set(segments.GPU, segments.STATE_OK, round(percent, 1))

    def _set(self, metric_id, state, value):
        self._states[metric_id] = state
        self._values[metric_id] = value


def _sampler(store):
    """Return the cached sampler, creating it on the first request."""
    sampler = getattr(store, 'island_sampler', None)
    if sampler is None:
        backend = getattr(store, 'island_backend', None)
        sampler = IslandSampler(backend=backend)
        store.island_sampler = sampler
    return sampler


def register_tick(runtime, store):
    """Attach the heartbeat that refreshes a live sample once per second.

    The hook is registered at startup but reads nothing until the first
    ``island.status`` request creates the sampler: a service nobody polls, or
    an app with the island switched off, never touches the counters.
    """

    def tick(_now=None):
        sampler = getattr(store, 'island_sampler', None)
        if sampler is not None:
            sampler.tick()

    runtime.register_tick(tick)
    return tick


def current(store):
    """Return ``({metric id: (state, value)}, sampled_at)``; never raises."""
    try:
        sampler = _sampler(store)
        return sampler.reading(), sampler.sampled_at()
    except Exception:
        empty = {metric_id: (segments.STATE_UNKNOWN, None)
                 for metric_id in segments.BUILTIN_SEGMENT_IDS}
        return empty, 0.0
