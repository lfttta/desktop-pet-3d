"""Win32 counter collection for the island, standard library only.

Three classes of signal are collected: processor time, physical memory load,
interface octet counters, and GPU engine utilisation. Window titles, process
names, screen contents, keyboard content and mouse content are never read.

Every Win32 access is lazy and wrapped: an unsupported platform, a failing
probe or a partial reading yields ``None`` for that metric instead of an
exception, so one broken counter degrades only its own segment.

GPU specifics
    ``\\GPU Engine(*)\\Utilization Percentage`` reports one instance per
    (pid, adapter, physical engine, engine type). Summing every instance
    double-counts the same engine once per process, so the readings are grouped
    by ``(luid, phys, eng)`` across pids, then the busiest engine per adapter is
    taken, then clamped to 0..100 (the reference implementation's accounting,
    re-implemented here). A percentage counter also has no value until it has
    been collected twice; the first read after one collection fails with
    ``PDH_CSTATUS_INVALID_DATA`` and is reported as a missing reading rather
    than a zero.
"""

import ctypes
import sys
import time

from . import segments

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

# PDH formatting / status codes.
PDH_FMT_DOUBLE = 0x00000200
PDH_MORE_DATA = 0x800007D2
ERROR_SUCCESS = 0

# The English counter path. Windows resolves English names on every locale, so
# this is the one path worth hard-coding; the localised name would break on a
# system running any other language.
GPU_COUNTER_PATH = r'\GPU Engine(*)\Utilization Percentage'
#: Instance names look like
#: ``pid_1234_luid_0x00000000_0x0000E016_phys_0_eng_0_engtype_3D``.
_LUID_TAG = '_luid_'
_PHYS_TAG = '_phys_'
_ENG_TAG = '_eng_'
_ENGTYPE_TAG = '_engtype_'

UNKNOWN = 'unknown'
#: The backend's answer for "this machine has no such counter at all", as opposed
#: to ``None`` which means "this reading did not work right now". The sampler maps
#: it to ``STATE_UNSUPPORTED``, which drops the segment instead of waiting on it.
GPU_UNSUPPORTED = 'unsupported'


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
    meaningful.

    A missing baseline returns ``None``. A *non-increasing total* returns
    ``None`` too: it means the counters did not advance (a frozen or reused
    reading), so no rate can be derived. A total that advanced with zero busy
    time returns ``0.0`` — the machine really was idle for that interval, and
    reporting ``--`` there would hide a valid measurement.
    """
    if not previous or not current:
        return None
    idle = int(current[0]) - int(previous[0])
    busy = int(current[1]) - int(previous[1])
    if idle < 0 or busy < 0:
        return None
    total = idle + busy
    if total <= 0:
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


def parse_gpu_instance(name):
    """``(luid, physical, engine)`` from a PDH GPU Engine instance name.

    The LUID is a pair of 64-bit halves spelled ``_luid_<low>_<high>_``; both
    halves together identify the adapter, so they stay joined. Returns ``None``
    for a name that does not follow the documented shape: a name this collector
    cannot parse is not a reading of an unknown adapter, so it is skipped rather
    than attributed to a made-up key.

    Example: ``pid_1234_luid_0x00000000_0x0000E016_phys_0_eng_0_engtype_3D``
    → ``('0x00000000_0x0000E016', '0', '0')``
    """
    if not isinstance(name, str) or not name.startswith('pid_'):
        return None
    luid_at = name.find(_LUID_TAG)
    if luid_at < 0:
        return None
    phys_at = name.find(_PHYS_TAG, luid_at)
    if phys_at < 0:
        return None
    eng_at = name.find(_ENG_TAG, phys_at)
    if eng_at < 0:
        return None
    engtype_at = name.find(_ENGTYPE_TAG, eng_at)
    if engtype_at < 0:
        return None
    luid = name[luid_at + len(_LUID_TAG):phys_at]
    phys = name[phys_at + len(_PHYS_TAG):eng_at]
    engine = name[eng_at + len(_ENG_TAG):engtype_at]
    if not luid or not engine:
        return None
    return (luid, phys, engine)


def group_gpu_engines(items):
    """``[(instance name, value)]`` → ``(engine totals, adapter peaks)``.

    Engine totals sum across pids for the same ``(luid, phys, eng)``: that is
    one physical engine shared by every process using it, and each process
    reports its own share. Adapter peaks take the busiest engine, because a GPU
    rendering on one engine while copying on another is as busy as its busiest
    engine, not the sum. Values are clamped to 0..100; a non-finite reading is
    skipped, never counted as zero.

    Keys: engine totals are keyed by ``(luid, phys, eng)``, adapter peaks by the
    LUID pair.
    """
    totals = {}
    for item in items or ():
        if not isinstance(item, (tuple, list)) or len(item) != 2:
            continue
        name, raw = item
        key = parse_gpu_instance(name)
        if key is None:
            continue
        if raw is None or isinstance(raw, bool) or isinstance(raw, str):
            continue
        try:
            value = float(raw)
        except (TypeError, ValueError):
            continue
        if value != value or value in (float('inf'), float('-inf')):
            continue
        totals[key] = totals.get(key, 0.0) + value
    adapters = {}
    for (luid, _phys, _engine), value in totals.items():
        clamped = min(100.0, max(0.0, value))
        adapters[luid] = max(adapters.get(luid, 0.0), clamped)
    return (dict(totals), adapters)


def gpu_percent(items):
    """Busiest engine of the busiest adapter, or ``None`` when unreadable."""
    engines, adapters = group_gpu_engines(items)
    # Pick the adapter with the highest peak; ties resolve by key order so the
    # answer is stable between two equally busy adapters.
    if not adapters:
        return None
    return max(adapters.values())


class _PdHFormattedCounterValue(ctypes.Structure):
    _fields_ = (('CStatus', ctypes.c_ulong),
                ('doubleValue', ctypes.c_double))


class _PdHItem(ctypes.Structure):
    _fields_ = (('szName', ctypes.c_wchar_p),
                ('FmtValue', _PdHFormattedCounterValue))


class WindowsMetricsBackend:
    """Reads Win32 counters without touching window or input state.

    ``read`` returns ``None`` when the platform is unsupported or when every
    probe failed, and otherwise a dict whose keys may each still be ``None``:
    one broken probe degrades only its own metric.
    """

    def __init__(self):
        self._kernel32 = None
        self._iphlpapi = None
        self._pdh = None
        self._gpu_query = None

    def read(self):
        """Return one raw reading, or ``None`` when no reading is possible."""
        try:
            return self._read()
        except Exception:
            return None

    def close(self):
        """Release the PDH query. Safe to call repeatedly."""
        self._close_gpu()

    def _read(self):
        if sys.platform != 'win32':
            # Every counter on this platform is missing, and the GPU one is
            # missing because the capability does not exist — say so, so the
            # sampler can drop that segment instead of waiting on it forever.
            return {'cpu': None, 'mem': None, 'net': None, 'gpu': GPU_UNSUPPORTED}
        kernel32 = self._kernel()
        iphlpapi = self._iphlp()
        reading = {
            'cpu': self._cpu_times(kernel32),
            'mem': self._mem_percent(kernel32),
            'net': self._net_octets(iphlpapi),
            'gpu': self._gpu_read(),
        }
        if all(value is None for value in reading.values()):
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
        value = int(status.dwMemoryLoad)
        return float(value) if 0 <= value <= 100 else None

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

    # -- GPU ---------------------------------------------------------------

    def _pdh_api(self):
        if self._pdh is None:
            pdh = ctypes.WinDLL('pdh', use_last_error=True)
            pdh.PdhOpenQueryW.restype = ctypes.c_ulong
            pdh.PdhOpenQueryW.argtypes = (ctypes.c_wchar_p, ctypes.c_size_t,
                                          ctypes.POINTER(ctypes.c_void_p))
            pdh.PdhAddEnglishCounterW.restype = ctypes.c_ulong
            pdh.PdhAddEnglishCounterW.argtypes = (ctypes.c_void_p, ctypes.c_wchar_p,
                                                  ctypes.c_size_t,
                                                  ctypes.POINTER(ctypes.c_void_p))
            pdh.PdhCollectQueryData.restype = ctypes.c_ulong
            pdh.PdhCollectQueryData.argtypes = (ctypes.c_void_p,)
            pdh.PdhGetFormattedCounterArrayW.restype = ctypes.c_ulong
            pdh.PdhGetFormattedCounterArrayW.argtypes = (
                ctypes.c_void_p, ctypes.c_ulong, ctypes.POINTER(ctypes.c_ulong),
                ctypes.POINTER(ctypes.c_ulong), ctypes.c_void_p)
            pdh.PdhCloseQuery.restype = ctypes.c_ulong
            pdh.PdhCloseQuery.argtypes = (ctypes.c_void_p,)
            self._pdh = pdh
        return self._pdh

    def _gpu_read(self):
        """One GPU utilisation reading, or ``None`` when it is not available.

        Returns :data:`GPU_UNSUPPORTED` when this machine has no GPU engine
        counters at all — a non-Windows platform, or a driver that exposes none.
        That is a *capability* answer, not a "not yet" one: the sampler drops the
        segment and the card explains why, instead of showing ``--`` forever on a
        machine that will never produce a number.

        The query is opened once and kept: opening it per sample would rebuild
        the whole instance list every second. The unsupported verdict is
        remembered for the rest of the process, so the probe cost is paid once
        rather than once per second.
        """
        if sys.platform != 'win32':
            self._gpu_query = False
            return GPU_UNSUPPORTED
        pdh = self._pdh_api()
        if self._gpu_query is False:
            return GPU_UNSUPPORTED
        if self._gpu_query is None:
            query = ctypes.c_void_p()
            counter = ctypes.c_void_p()
            if pdh.PdhOpenQueryW(None, 0, ctypes.byref(query)) != ERROR_SUCCESS:
                self._gpu_query = False
                return GPU_UNSUPPORTED
            if pdh.PdhAddEnglishCounterW(query, GPU_COUNTER_PATH, 0,
                                         ctypes.byref(counter)) != ERROR_SUCCESS:
                pdh.PdhCloseQuery(query)
                self._gpu_query = False
                return GPU_UNSUPPORTED
            self._gpu_query = (query, counter)
        query, counter = self._gpu_query
        if pdh.PdhCollectQueryData(query) != ERROR_SUCCESS:
            return None
        return self._gpu_array(pdh, counter)

    def _gpu_array(self, pdh, counter):
        size = ctypes.c_ulong(0)
        count = ctypes.c_ulong(0)
        status = pdh.PdhGetFormattedCounterArrayW(
            counter, PDH_FMT_DOUBLE, ctypes.byref(size), ctypes.byref(count), None)
        if status != PDH_MORE_DATA or size.value == 0:
            # No value yet (a percentage counter needs two collections) or the
            # instance list is empty. Both mean "no reading", never zero.
            return None
        buffer = ctypes.create_string_buffer(size.value)
        status = pdh.PdhGetFormattedCounterArrayW(
            counter, PDH_FMT_DOUBLE, ctypes.byref(size), ctypes.byref(count), buffer)
        if status != ERROR_SUCCESS:
            return None
        items = ctypes.cast(buffer, ctypes.POINTER(_PdHItem))
        readings = []
        for index in range(count.value):
            item = items[index]
            if item.FmtValue.CStatus != ERROR_SUCCESS:
                continue
            readings.append((item.szName, float(item.FmtValue.doubleValue)))
        return gpu_percent(readings)

    def _close_gpu(self):
        if isinstance(self._gpu_query, tuple):
            try:
                self._pdh.PdhCloseQuery(self._gpu_query[0])
            except Exception:
                pass
        self._gpu_query = False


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
