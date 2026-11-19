"""Island system metrics command.

Only three classes of signal are collected: processor time, physical memory
load and interface octet counters. Window titles, process names, screen
contents, keyboard content and mouse content are never read, returned, or
logged — the island shows machine load, not what the user is doing.

Every Win32 access is lazy and wrapped: an unsupported platform, a failing
probe or a partial reading yields ``unknown`` for that metric instead of an
exception. The module imports only the Python standard library because the
packaged service ships without third-party dependencies.

Sampling is lazy twice over. The sampler itself is created on the first
``island.status`` request (the same pattern as ``service/desktop/monitor.py``),
and its tick hook reads the system only while a request has subscribed within
``SUBSCRIBER_LEASE_SECONDS``. An app that hides the island stops polling,
the lease expires and the service stops touching the counters.
"""

import ctypes
import sys
import time

NAME = 'island'
CAPABILITY = {
    'available': True,
    'reason': '',
    'commands': ['island.status'],
}

# The fixed payload shape. Every value is a finite number when the reading
# succeeded, or the string ``unknown`` when it did not; ``sampled_at`` is the
# epoch seconds of the reading, or 0.0 when nothing was read at all.
SAMPLE_KEY_ORDER = ('cpu', 'mem', 'net_down', 'net_up', 'sampled_at')
UNKNOWN = 'unknown'

SAMPLE_INTERVAL_SECONDS = 1.0
SUBSCRIBER_LEASE_SECONDS = 5.0
# GetIfTable2 reports 64-bit octet counters; the mask only matters for a
# theoretical wrap, unlike GetIfTable's 32-bit DWORDs which wrap in about 34
# seconds at gigabit speed.
COUNTER_MASK = 0xFFFFFFFFFFFFFFFF
LOOPBACK_IF_TYPE = 24
# MIB_IF_OPER_STATUS: 1 up, 2 down, 3 admin-down, 4 admin-down (no media),
# 5 dormant. Dormant interfaces (an idle Wi-Fi adapter, for instance) can still
# carry traffic, and Windows reports them as dormant rather than up, so they
# count. Down and admin-down adapters cannot send anything, so they do not.
OPER_STATUS_SKIPPED = (2, 3, 4)
# MIB_IF_ROW2.InterfaceAndOperStatusFlags bit 1. Windows lists one row per NDIS
# filter layer on top of each adapter, and every layer reports the same octet
# counters as its parent: summing them all multiplies the rate by the number of
# filters installed (seen at 4x on a machine with WFP, QoS, NDIS and virtual
# WiFi filters). Only the rows that are not filters contribute.
FILTER_INTERFACE_BIT = 0x02
# MIB_IF_ROW2.InterfaceAndOperStatusFlags bit 4: the adapter has no media
# connection, so its counters cannot move.
NOT_MEDIA_CONNECTED_BIT = 0x10
# GetIfTable2's buffer is a ULONG count followed by rows aligned to 8 bytes.
_MIB_IF_ROW2_OFFSET = 8
# A table claiming more rows than this does not describe real hardware; the
# guard keeps a corrupt count from walking unmapped memory.
_MAX_INTERFACE_ROWS = 4096
_MAX_INTERFACE_STRING = 257


def unknown_status(sampled_at=0.0):
    """Return a fresh fixed-shape status document with every metric unknown."""
    values = {
        'cpu': UNKNOWN,
        'mem': UNKNOWN,
        'net_down': UNKNOWN,
        'net_up': UNKNOWN,
        'sampled_at': float(sampled_at),
    }
    return {key: values[key] for key in SAMPLE_KEY_ORDER}


def counter_delta(current, previous, mask=COUNTER_MASK):
    """Octet delta between two cumulative counters, wrapping at ``mask``.

    ``GetIfTable2`` reports 64-bit counters, so the default mask is 64 bits and
    the wrap is unreachable in practice. The mask parameter exists because the
    32-bit ``GetIfTable`` counters (and the equivalent DWORD arithmetic in
    Windows itself) genuinely wrap, and that arithmetic is the one this
    function has to reproduce.
    """
    return (int(current) - int(previous)) & mask


def cpu_percent(previous, current):
    """CPU utilisation from two cumulative ``(idle, busy)`` readings.

    ``busy`` is ``kernel + user - idle``: GetSystemTimes counts idle time
    inside kernel time, so subtracting it back out is what makes the ratio
    meaningful. A missing baseline, a non-increasing total or a negative delta
    returns ``None`` rather than a fabricated zero.
    """
    if not previous or not current:
        return None
    idle = int(current[0]) - int(previous[0])
    busy = int(current[1]) - int(previous[1])
    total = idle + busy
    if total <= 0 or idle < 0 or busy < 0:
        return None
    return min(100.0, max(0.0, busy * 100.0 / total))


def network_rates(previous, current, elapsed):
    """Debit and credit bytes per second from two ``{index: (in, out)}`` maps.

    Only interfaces present in both readings contribute: an adapter that
    appeared or disappeared mid-interval has no baseline to diff against, and
    guessing one would report phantom traffic.
    """
    if not isinstance(previous, dict) or not isinstance(current, dict):
        return None
    if not elapsed or elapsed <= 0:
        return None
    down = 0
    up = 0
    for index, counters in current.items():
        before = previous.get(index)
        if before is None:
            continue
        down += counter_delta(counters[0], before[0])
        up += counter_delta(counters[1], before[1])
    return (float(down) / elapsed, float(up) / elapsed)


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


def _counters(value):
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
        pair = _counters(counters)
        if pair is None:
            continue
        try:
            table[int(index)] = pair
        except (TypeError, ValueError, OverflowError):
            continue
    return table


class WindowsMetricsBackend:
    """Reads Win32 counters without touching window or input state.

    ``read`` returns ``None`` when the platform is unsupported or when every
    probe failed, and otherwise a dict whose keys may each still be ``None``:
    one broken probe degrades only its own metric.
    """

    def __init__(self):
        self._kernel32 = None
        self._iphlpapi = None

    def read(self):
        """Return one raw reading, or ``None`` when no reading is possible."""
        try:
            return self._read()
        except Exception:
            return None

    def _read(self):
        if sys.platform != 'win32':
            return None
        kernel32 = self._kernel()
        iphlpapi = self._iphlp()
        reading = {
            'cpu': self._cpu_times(kernel32),
            'mem': self._mem_percent(kernel32),
            'net': self._net_octets(iphlpapi),
        }
        if reading['cpu'] is None and reading['mem'] is None and reading['net'] is None:
            return None
        return reading

    def _kernel(self):
        if self._kernel32 is None:
            kernel32 = ctypes.WinDLL('kernel32', use_last_error=True)
            kernel32.GetSystemTimes.restype = ctypes.c_int
            kernel32.GetSystemTimes.argtypes = (ctypes.POINTER(_FileTime),
                                                ctypes.POINTER(_FileTime),
                                                ctypes.POINTER(_FileTime))
            kernel32.GlobalMemoryStatusEx.restype = ctypes.c_int
            kernel32.GlobalMemoryStatusEx.argtypes = (ctypes.POINTER(_MemoryStatusEx),)
            self._kernel32 = kernel32
        return self._kernel32

    def _iphlp(self):
        if self._iphlpapi is None:
            iphlpapi = ctypes.WinDLL('iphlpapi', use_last_error=True)
            # GetIfTable2 returns 64-bit counters and per-interface flags;
            # GetIfTable's 32-bit counters wrap every 34 s at gigabit speed and
            # expose NDIS filter layers as duplicate rows.
            iphlpapi.GetIfTable2.restype = ctypes.c_ulong
            iphlpapi.GetIfTable2.argtypes = (ctypes.POINTER(ctypes.c_void_p),)
            iphlpapi.FreeMibTable.restype = None
            iphlpapi.FreeMibTable.argtypes = (ctypes.c_void_p,)
            self._iphlpapi = iphlpapi
        return self._iphlpapi

    def _cpu_times(self, kernel32):
        """Cumulative ``(idle, busy)`` ticks, or ``None``."""
        idle = _FileTime()
        kernel = _FileTime()
        user = _FileTime()
        if not kernel32.GetSystemTimes(ctypes.byref(idle), ctypes.byref(kernel),
                                       ctypes.byref(user)):
            return None
        idle_ticks = _filetime_value(idle)
        busy_ticks = _filetime_value(kernel) + _filetime_value(user) - idle_ticks
        if idle_ticks < 0 or busy_ticks < 0:
            return None
        return (idle_ticks, busy_ticks)

    def _mem_percent(self, kernel32):
        status = _MemoryStatusEx()
        status.dwLength = ctypes.sizeof(_MemoryStatusEx)
        if not kernel32.GlobalMemoryStatusEx(ctypes.byref(status)):
            return None
        return _percent(int(status.dwMemoryLoad))

    def _net_octets(self, iphlpapi):
        """``{index: (in, out)}`` for connected, non-filter, non-loopback rows.

        Filter layers report their parent's counters verbatim, so they are
        skipped rather than summed. A row with no media connection cannot move
        its counters and is skipped for the same reason a down adapter is.
        """
        table_ptr = ctypes.c_void_p()
        if iphlpapi.GetIfTable2(ctypes.byref(table_ptr)) != 0 or not table_ptr.value:
            return None
        try:
            count = int(ctypes.c_ulong.from_address(table_ptr.value).value)
            if count <= 0:
                return {}
            if count > _MAX_INTERFACE_ROWS:
                # A count this large means the buffer does not describe the
                # table it claims; walking it would read unmapped memory.
                return None
            rows = (_MibIfRow2 * count).from_address(table_ptr.value + _MIB_IF_ROW2_OFFSET)
            table = {}
            for row in rows:
                if int(row.Type) == LOOPBACK_IF_TYPE:
                    continue
                if int(row.InterfaceAndOperStatusFlags) & FILTER_INTERFACE_BIT:
                    continue
                if int(row.InterfaceAndOperStatusFlags) & NOT_MEDIA_CONNECTED_BIT:
                    continue
                if int(row.OperStatus) in OPER_STATUS_SKIPPED:
                    continue
                table[int(row.InterfaceIndex)] = (int(row.InOctets), int(row.OutOctets))
            return table
        finally:
            iphlpapi.FreeMibTable(table_ptr)


class _MibIfRow2(ctypes.Structure):
    """MIB_IF_ROW2 from iphlpapi.h (SDK layout, 1352 bytes on x64)."""

    _fields_ = (('InterfaceLuid', ctypes.c_ulonglong),
                ('InterfaceIndex', ctypes.c_ulong),
                ('InterfaceGuid', ctypes.c_ubyte * 16),
                ('Alias', ctypes.c_wchar * _MAX_INTERFACE_STRING),
                ('Description', ctypes.c_wchar * _MAX_INTERFACE_STRING),
                ('PhysicalAddressLength', ctypes.c_ulong),
                ('PhysicalAddress', ctypes.c_ubyte * 32),
                ('PermanentPhysicalAddress', ctypes.c_ubyte * 32),
                ('Mtu', ctypes.c_ulong),
                ('Type', ctypes.c_ulong),
                ('TunnelType', ctypes.c_ulong),
                ('MediaType', ctypes.c_ulong),
                ('PhysicalMediumType', ctypes.c_ulong),
                ('AccessType', ctypes.c_ulong),
                ('DirectionType', ctypes.c_ulong),
                ('InterfaceAndOperStatusFlags', ctypes.c_ubyte),
                ('_flags_padding', ctypes.c_ubyte * 3),
                ('OperStatus', ctypes.c_ulong),
                ('AdminStatus', ctypes.c_ulong),
                ('MediaConnectState', ctypes.c_ulong),
                ('NetworkGuid', ctypes.c_ubyte * 16),
                ('ConnectionType', ctypes.c_ulong),
                ('_connection_padding', ctypes.c_ubyte * 4),
                ('TransmitLinkSpeed', ctypes.c_ulonglong),
                ('ReceiveLinkSpeed', ctypes.c_ulonglong),
                ('InOctets', ctypes.c_ulonglong),
                ('InUcastPkts', ctypes.c_ulonglong),
                ('InNUcastPkts', ctypes.c_ulonglong),
                ('InDiscards', ctypes.c_ulonglong),
                ('InErrors', ctypes.c_ulonglong),
                ('InUnknownProtos', ctypes.c_ulonglong),
                ('InUcastOctets', ctypes.c_ulonglong),
                ('InMulticastOctets', ctypes.c_ulonglong),
                ('InBroadcastOctets', ctypes.c_ulonglong),
                ('OutOctets', ctypes.c_ulonglong),
                ('OutUcastPkts', ctypes.c_ulonglong),
                ('OutNUcastPkts', ctypes.c_ulonglong),
                ('OutDiscards', ctypes.c_ulonglong),
                ('OutErrors', ctypes.c_ulonglong),
                ('OutUcastOctets', ctypes.c_ulonglong),
                ('OutMulticastOctets', ctypes.c_ulonglong),
                ('OutBroadcastOctets', ctypes.c_ulonglong),
                ('OutQLen', ctypes.c_ulonglong))


class _FileTime(ctypes.Structure):
    _fields_ = (('dwLowDateTime', ctypes.c_ulong),
                ('dwHighDateTime', ctypes.c_ulong))


class _MemoryStatusEx(ctypes.Structure):
    _fields_ = (('dwLength', ctypes.c_ulong),
                ('dwMemoryLoad', ctypes.c_ulong),
                ('ullTotalPhys', ctypes.c_ulonglong),
                ('ullAvailPhys', ctypes.c_ulonglong),
                ('ullTotalPageFile', ctypes.c_ulonglong),
                ('ullAvailPageFile', ctypes.c_ulonglong),
                ('ullTotalVirtual', ctypes.c_ulonglong),
                ('ullAvailVirtual', ctypes.c_ulonglong),
                ('ullAvailExtendedVirtual', ctypes.c_ulonglong))


def _filetime_value(value):
    return int(value.dwLowDateTime) + (int(value.dwHighDateTime) << 32)


class IslandSampler:
    """Interval-limited reader with a subscriber lease.

    ``status`` serves one request: it extends the lease and samples when the
    cached reading is missing or old. ``tick`` is the registered hook and only
    samples while a request happened within the lease. The previous raw
    counters are kept per metric, so a transient failure of one probe does not
    destroy the baseline of another.
    """

    def __init__(self, backend=None, clock=None,
                 interval=SAMPLE_INTERVAL_SECONDS, lease=SUBSCRIBER_LEASE_SECONDS):
        self._backend = backend if backend is not None else WindowsMetricsBackend()
        self._clock = clock if callable(clock) else time.time
        self._interval = max(0.0, float(interval))
        self._lease = max(0.0, float(lease))
        self._status = unknown_status()
        self._last_sample = None
        self._last_subscription = None
        self._previous_cpu = None
        self._previous_net = None
        self._closed = False

    def status(self, now=None):
        """Serve one request; returns a copy of the fixed-shape status."""
        moment = self._moment(now)
        self._last_subscription = moment
        if self._last_sample is None or moment - self._last_sample >= self._interval:
            self._sample(moment)
        return dict(self._status)

    def tick(self, now=None):
        """Service-thread heartbeat: sample only while someone is subscribed.

        ``now`` is the runtime's monotonic tick clock and is deliberately not
        forwarded: request timestamps come from ``self._clock``, and comparing
        the two bases would make the lease look forever unexpired. Tests
        advance the injected clock instead of passing a tick value.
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
        self._backend = None
        self._previous_cpu = None
        self._previous_net = None

    def _moment(self, value):
        """Resolve one wall-clock moment; an unusable value means "right now"."""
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
            self._status = unknown_status()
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
            # No reading at all: the status is unknown and no baseline survives.
            self._status = unknown_status()
            self._previous_cpu = None
            self._previous_net = None
            self._last_sample = moment
            return
        result = unknown_status(moment)
        mem = _percent(raw.get('mem'))
        if mem is not None:
            result['mem'] = mem
        result['cpu'] = self._cpu(raw.get('cpu'))
        rates = self._network(raw.get('net'), moment)
        if rates is not None:
            result['net_down'] = rates[0]
            result['net_up'] = rates[1]
        self._status = result
        self._last_sample = moment

    def _cpu(self, value):
        counters = _counters(value)
        if counters is None:
            return UNKNOWN
        previous = self._previous_cpu
        self._previous_cpu = (counters[0], counters[1])
        if previous is None:
            return UNKNOWN
        percent = cpu_percent(previous, counters)
        return UNKNOWN if percent is None else round(percent, 1)

    def _network(self, value, moment):
        table = _octet_table(value)
        if table is None:
            # A failed probe drops the baseline: the next good reading only
            # re-establishes it, so no phantom rate is reported across the gap.
            self._previous_net = None
            return None
        previous = self._previous_net
        self._previous_net = (table, moment)
        if previous is None:
            return None
        rates = network_rates(previous[0], table, moment - previous[1])
        if rates is None:
            return None
        return (round(rates[0], 1), round(rates[1], 1))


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
    an app with the island switched off, never touches the Win32 counters.
    """

    def tick(_now=None):
        sampler = getattr(store, 'island_sampler', None)
        if sampler is not None:
            sampler.tick()

    runtime.register_tick(tick)
    return tick


def current(store):
    """Return one status document; never raises."""
    try:
        return _sampler(store).status()
    except Exception:
        return unknown_status()


def status(request, store, ctx):
    event, payload = 'result', current(store)
    return event, payload


COMMANDS = {'island.status': status}
