"""Win32 counter collection for the island, standard library only.

The one signal collected is interface octet counters, from which the sampler
derives network throughput. Window titles, process names, screen contents,
keyboard content and mouse content are never read.

Every Win32 access is lazy and wrapped: an unsupported platform or a failing
probe yields ``None`` for that reading instead of an exception, so a broken
counter degrades only its own segment.
"""

import ctypes
import sys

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

UNKNOWN = 'unknown'


def counter_delta(current, previous, mask=COUNTER_MASK):
    """Octet delta between two cumulative counters, wrapping at ``mask``.

    ``GetIfTable2`` reports 64-bit counters, so the default mask is 64 bits and
    the wrap is unreachable in practice. The mask parameter exists because the
    32-bit ``GetIfTable`` counters (and the equivalent DWORD arithmetic in
    Windows itself) genuinely wrap, and that arithmetic is the one this
    function has to reproduce.
    """
    return (int(current) - int(previous)) & mask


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


class WindowsMetricsBackend:
    """Reads the network octet counters without touching window or input state.

    ``read`` returns ``None`` when the platform is unsupported or the probe
    failed, and otherwise a dict whose ``net`` key may still be ``None``.
    """

    def __init__(self):
        self._iphlpapi = None

    def read(self):
        """Return one raw reading, or ``None`` when no reading is possible."""
        try:
            return self._read()
        except Exception:
            return None

    def _read(self):
        if sys.platform != 'win32':
            # Every counter on this platform is missing.
            return {'net': None}
        iphlpapi = self._iphlp()
        reading = {
            'net': self._net_octets(iphlpapi),
        }
        if all(value is None for value in reading.values()):
            return None
        return reading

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
