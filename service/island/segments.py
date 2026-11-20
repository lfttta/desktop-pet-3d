"""Island segment contracts: ids, states, width samples, thresholds and formatting.

This module holds the part of the island that needs no Win32 access: what a
segment is called, what it looks like when it has no reading, how wide its
value box is allowed to be, and when a reading turns into a warning. It is a
zero-dependency module on purpose — the packaged service ships without third
party packages, and every rule here has to hold on a platform that cannot
sample at all.

Width discipline
    A segment declares the widest text it will ever show (``max_text``). The
    value box is measured from that sample, never from the current reading, so
    ``9%`` becoming ``100%`` cannot push its neighbours sideways. A reading
    that exceeds the declared sample is elided inside the box and logged rather
    than allowed to widen the capsule.

State discipline
    Only ``ok`` carries a number. ``sampling``, ``unknown`` and ``error`` all
    render the same ``--`` (they differ in colour and in the card's reason line);
    ``unsupported`` means this machine has no such capability and the segment
    takes no space at all. ``--`` is never a stand-in for a real zero.
"""

# ------------------------------------------------------------------ segment ids
NETWORK = 'network'
CPU = 'cpu'
MEM = 'mem'
GPU = 'gpu'
FPS = 'fps'
#: Built-in ids are reserved: an unknown id in the config is not the same thing
#: as a capability this machine lacks, and the two must stay distinguishable.
BUILTIN_SEGMENT_IDS = frozenset({NETWORK, CPU, MEM, GPU, FPS})
#: The order a fresh install shows. Time is the primary segment and is not in
#: this list; these are the metric segments beside it.
DEFAULT_METRIC_IDS = (CPU, MEM, NETWORK)

# ------------------------------------------------------------------ states
STATE_OK = 'ok'
STATE_SAMPLING = 'sampling'
STATE_UNKNOWN = 'unknown'
STATE_ERROR = 'error'
STATE_UNSUPPORTED = 'unsupported'
STATES = frozenset({STATE_OK, STATE_SAMPLING, STATE_UNKNOWN, STATE_ERROR,
                    STATE_UNSUPPORTED})
#: The shared placeholder. Exactly one string, so every fallback state has the
#: same box width and switching states never resizes the capsule.
UNKNOWN_TEXT = '--'

# ------------------------------------------------------------------ alert tiers
ALERT_WARN = 'warn'
ALERT_CRIT = 'crit'
ALERT_LEVELS = frozenset({ALERT_WARN, ALERT_CRIT})
#: Per-metric two-level thresholds as percent (warn, crit). Only metrics with a
#: cross-machine comparable scale belong here: network latency and throughput
#: vary by orders of magnitude between a home line and a datacenter, so a fixed
#: line for them would be false precision.
ALERT_THRESHOLDS = {
    CPU: (80.0, 92.0),
    MEM: (85.0, 95.0),
}
#: Hysteresis in points: a level only clears once the reading falls this far
#: below the line that raised it, so 79/80 oscillation cannot flicker the colour.
ALERT_HYSTERESIS = 3.0
_ALERT_ORDER = {'': 0, ALERT_WARN: 1, ALERT_CRIT: 2}
_ALERT_BY_ORDER = ('', ALERT_WARN, ALERT_CRIT)

# ------------------------------------------------------------------ geometry samples
#: Per-segment worst-case value text. These are measured once and cached by
#: (segment id, font fingerprint); a current reading never enters the width.
#: The numbers are the reference implementation's declared samples, so a reading
#: that grows inside them (`9%` → `100%`) cannot move a neighbour. Network takes
#: the "gigabit saturated" envelope rather than the pathological worst case:
#: taking the latter would leave a wide empty gap beside typical readings.
MAX_TEXT = {
    CPU: '888',
    MEM: '888',
    GPU: '100',
    FPS: '9999+',
    NETWORK: '↓1023M ↑1023M 999ms',
}
assert NETWORK in MAX_TEXT
#: Slot width of the network fields, in characters. The format right-aligns each
#: into this many columns, which is what makes a changing rate unable to resize
#: the capsule (the reference implementation's 5-column contract).
NET_SLOT_COLUMNS = 5
#: Capsule labels. Network carries its own ↓↑ glyphs and has no label.
LABELS = {
    CPU: 'CPU',
    MEM: '内存',
    GPU: 'GPU',
    FPS: 'FPS',
    NETWORK: '',
}
#: Human names for the card, where the network segment must be spelled out.
CARD_NAMES = {
    NETWORK: '网络',
    CPU: 'CPU',
    MEM: '内存',
    GPU: 'GPU',
    FPS: 'FPS',
}
#: Unit spelled out in the card. The capsule only shows compact readings.
CARD_UNIT_FULL = {
    NETWORK: '速率 KB/s',
    CPU: '百分比',
    MEM: '百分比',
    GPU: '最忙引擎',
    FPS: '帧每秒',
}
#: Where the number comes from, in plain words. The capsule says nothing about
#: provenance; the card is the one place that explains it.
CARD_SOURCE = {
    NETWORK: '本机采样',
    CPU: '本机采样',
    MEM: '本机采样',
    GPU: '本机采样',
    FPS: '本机采样',
}

# ------------------------------------------------------------------ pure helpers


def _finite(value):
    """A finite number, or ``None`` for anything that is not one."""
    if value is None or isinstance(value, bool) or isinstance(value, str):
        return None
    if not isinstance(value, (int, float)):
        return None
    number = float(value)
    if number != number or number in (float('inf'), float('-inf')):
        return None
    return number


def format_percent(value):
    """``0%`` / ``61%`` / ``999%``; anything unreadable is ``--``.

    Rounded, never clamped: an impossible reading has to look wrong instead of
    being silently pinned to 100.
    """
    number = _finite(value)
    if number is None:
        return UNKNOWN_TEXT
    return '%d%%' % int(round(number))


def format_rate(value):
    """Bytes per second as a compact token: ``1023B``, ``1K``, ``1.2M``, ``1.0G``.

    The step ladder is <1024 B, <1 MiB K, <100 MiB M with one decimal, <1 GiB M
    whole, <100 GiB G with one decimal, else G whole. The decimal is dropped as a
    unit gets large so a busy reading cannot widen the token past its slot.
    """
    number = _finite(value)
    if number is None:
        return UNKNOWN_TEXT
    rate = max(0.0, float(number))
    mib = 1024.0 * 1024.0
    gib = mib * 1024.0
    if rate < 1024.0:
        return '%dB' % int(round(rate))
    if rate < mib:
        return '%dK' % int(round(rate / 1024.0))
    if rate < 100.0 * mib:
        return '%.1fM' % (rate / mib)
    if rate < gib:
        return '%dM' % int(round(rate / mib))
    if rate < 100.0 * gib:
        return '%.1fG' % (rate / gib)
    return '%dG' % int(round(rate / gib))


def format_latency(value, lost=False):
    """``23ms``; a lost or unmeasured probe is ``--``."""
    if lost:
        return UNKNOWN_TEXT
    number = _finite(value)
    if number is None:
        return UNKNOWN_TEXT
    return '%dms' % int(round(max(0.0, float(number))))


def _slot(text, columns=NET_SLOT_COLUMNS):
    """Right-align one field into its fixed column count."""
    return str(text).rjust(columns)


def format_network_slot(down, up, latency=None, lost=False):
    """The capsule's network string, fixed at three 5-column slots.

    ``↓ 1.2M ↑ 340K  23ms`` — every field is right-aligned into five columns, so
    a reading changing inside its slot cannot resize the capsule. ``max_text``
    is generated from this same function, which is what keeps the declared
    sample and the real formatter from drifting apart.
    """
    return '%s%s %s%s %s' % (
        '↓', _slot(format_rate(down)),
        '↑', _slot(format_rate(up)),
        _slot(format_latency(latency, lost)))


def format_network(down, up):
    """Debit and credit only, no latency: the pre-latency compact form."""
    return format_network_slot(down, up)


def format_fps(value):
    """``60`` / ``144``; anything past four digits is ``9999+``.

    The cap is a marker, not a clamp: showing ``9999`` for 20000 fps would be a
    number that never happened. The comparison is made on the rounded value, so
    ``9999.6`` rounds to ``10000`` and overflows instead of rendering five
    digits and widening the box past its declared sample.
    """
    number = _finite(value)
    if number is None:
        return UNKNOWN_TEXT
    frames = float(number)
    if frames < 0.0:
        return UNKNOWN_TEXT
    rounded = int(round(frames))
    if rounded > 9999:
        return '9999+'
    return '%d' % rounded


def format_clock(hour, minute):
    """``HH:MM`` on a 24-hour clock, zero padded and clamped."""
    return '%02d:%02d' % (max(0, min(23, int(hour))), max(0, min(59, int(minute))))


def state_text(state, value):
    """Only ``ok`` shows a reading; every other state shows the shared ``--``."""
    return value if state == STATE_OK else UNKNOWN_TEXT


def alert_severity(metric_id, value, previous=''):
    """Two-level alert for one reading, with 3 pt hysteresis.

    ``previous`` is the level held by the caller from the last sample. A level
    is only left once the reading drops ``ALERT_HYSTERESIS`` points below the
    line that raised it, so a value hovering at the threshold cannot flicker.
    Returns ``''`` for metrics without thresholds and for unusable readings.
    """
    limits = ALERT_THRESHOLDS.get(metric_id)
    number = _finite(value)
    if limits is None or number is None:
        return ''
    warn, crit = limits
    held = previous if previous in ALERT_LEVELS else ''
    if number >= crit:
        return ALERT_CRIT
    if held == ALERT_CRIT and number >= crit - ALERT_HYSTERESIS:
        return ALERT_CRIT
    if number >= warn:
        return ALERT_WARN
    if held == ALERT_WARN and number >= warn - ALERT_HYSTERESIS:
        return ALERT_WARN
    return ''


def highest_severity(levels):
    """The most severe level in an iterable of levels (``''`` when none apply)."""
    order = 0
    for level in levels:
        if level in _ALERT_ORDER:
            order = max(order, _ALERT_ORDER[level])
    return _ALERT_BY_ORDER[order]


def normalize_metric_ids(value):
    """A config value → a tuple of unique known ids, in the order given.

    Unknown ids are dropped rather than kept: a stale id in a hand-edited file
    must not turn into a segment the sampler can never answer for. A non-list
    value becomes the default list, so a broken config still shows something.
    """
    if not isinstance(value, (list, tuple)):
        return DEFAULT_METRIC_IDS
    ids = []
    for item in value:
        if not isinstance(item, str) or item not in BUILTIN_SEGMENT_IDS:
            continue
        if item in ids:
            continue
        ids.append(item)
    return tuple(ids)


def segment_detail(metric_id, state, value=None, sampled_at=0.0, reason=''):
    """One segment's payload: state, value, when it was read, why it is missing."""
    return {
        'id': metric_id,
        'state': state,
        'value': value,
        'max_text': MAX_TEXT.get(metric_id, UNKNOWN_TEXT),
        'label': LABELS.get(metric_id, ''),
        'severity': alert_severity(metric_id, value),
        'sampled_at': float(sampled_at),
        'reason': reason,
    }
