"""Island commands: system metrics and account balance.

Only machine-load counters and the provider's own balance endpoint are read.
Window titles, process names, screen contents, keyboard content and mouse
content are never read, returned or logged.

The sampling itself lives in :mod:`service.island`; this module is the thin
command layer that composes the wire payload. That split keeps the Win32 access
away from the protocol, and lets the segment contracts be tested on any platform.
"""

from service.island import balance as balance_module
from service.island import sampler as sampler_module
from service.island import segments

NAME = 'island'
CAPABILITY = {
    'available': True,
    'reason': '',
    'commands': ['island.status', 'island.balance'],
}

#: Capability note for the FPS segment. It is advertised so the app can explain
#: the gap in the card instead of showing a segment that silently never fills:
#: the reference implementation reads a game's present rate from PresentMon, and
#: that requires reading which process is in front — which this project's
#: privacy red line forbids.
FPS_UNAVAILABLE_REASON = ('游戏帧率需要读取前台程序身份，本项目的隐私红线不允许；'
                          '该段暂不采集。')
GPU_UNAVAILABLE_REASON = '这台机器没有可读的 GPU 引擎计数器。'


def _reason_for(metric_id, state):
    """Why a segment has no reading, in the card's words."""
    if state == segments.STATE_UNSUPPORTED:
        return FPS_UNAVAILABLE_REASON if metric_id == segments.FPS \
            else GPU_UNAVAILABLE_REASON
    if state == segments.STATE_ERROR:
        return '读取系统计数器失败。'
    if state == segments.STATE_UNKNOWN:
        return '暂时没有读数。'
    if state == segments.STATE_SAMPLING:
        return '采样中。'
    return ''


def _segment_payload(metric_id, state, value, sampled_at):
    """One segment entry: display text, state, severity and its declared sample."""
    if metric_id == segments.NETWORK:
        if state == segments.STATE_OK and isinstance(value, (tuple, list)) \
                and len(value) == 2:
            text = segments.format_network_slot(value[0], value[1])
        else:
            text = segments.UNKNOWN_TEXT
    elif metric_id == segments.FPS:
        text = segments.format_fps(value)
    else:
        text = segments.format_percent(value)
    detail = segments.segment_detail(metric_id, state, value, sampled_at,
                                     _reason_for(metric_id, state))
    detail['text'] = text if state == segments.STATE_OK else segments.UNKNOWN_TEXT
    return detail


def build_status(snapshot, sampled_at, settings=None):
    """Compose the wire document from one sampler reading.

    Every built-in segment appears exactly once, so the app never has to guess
    whether a missing key means "off" or "broken". ``metrics`` is the configured
    order; a segment the user turned off is still reported with
    ``enabled=False`` rather than dropped, which keeps the card able to list it.
    """
    island_settings = (settings or {}).get('island') if isinstance(settings, dict) else None
    configured_value = (island_settings.get('metrics')
                        if isinstance(island_settings, dict) else None)
    configured = segments.normalize_metric_ids(configured_value)
    entries = {}
    for metric_id in segments.BUILTIN_SEGMENT_IDS:
        state, value = snapshot.get(metric_id,
                                    (segments.STATE_UNKNOWN, None))
        entries[metric_id] = _segment_payload(metric_id, state, value, sampled_at)
    for metric_id, entry in entries.items():
        entry['enabled'] = metric_id in configured
    return {
        'sampled_at': float(sampled_at),
        'metrics': list(configured),
        'segments': entries,
    }


def status(request, store, ctx):
    snapshot, sampled_at = sampler_module.current(store)
    return 'result', build_status(snapshot, sampled_at, store.settings)


def balance(request, store, ctx):
    """Query the active endpoint's balance.

    This is a separate command rather than part of ``island.status`` because it
    costs a network round trip: the capsule polls the local counters every
    second, and doing that to a remote endpoint would be both slow and costly.
    """
    payload, code = balance_module.current(store)
    return ('result' if code == '' else 'error'), payload


def register_tick(runtime, store):
    return sampler_module.register_tick(runtime, store)


COMMANDS = {'island.status': status, 'island.balance': balance}
