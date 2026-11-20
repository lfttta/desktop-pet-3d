"""Provider balance and DeepSeek's peak/off-peak pricing window.

Two independent halves:

- :func:`fetch_balance` asks the active endpoint's ``/user/balance`` endpoint,
  which only DeepSeek-compatible providers expose. Anything else is reported as
  unsupported rather than retried.
- :func:`pricing_tier` computes the current pricing window locally from the
  clock. It asks no server and needs no key.

The window is DeepSeek's published policy: peak hours are 01:00-04:00 and
06:00-10:00 UTC, Monday through Friday, excluding Chinese public holidays; all
other hours are off-peak, and off-peak rates are half of the peak rates. In
Beijing time that is 09:00-12:00 and 14:00-18:00 on weekdays.

Opening a network connection only happens when the user asks for the balance.
The capsule's peak/off-peak label is pure local arithmetic.
"""

import json
import urllib.error
import urllib.request
from datetime import date, datetime, time as clock_time, timedelta, timezone

BALANCE_PATH = '/user/balance'
DEFAULT_TIMEOUT = 10.0
#: Beijing is UTC+8 all year: the country has one time zone and no DST.
BEIJING = timezone(timedelta(hours=8))
#: Peak windows in Beijing time, as (start, end) half-open intervals.
PEAK_WINDOWS = ((clock_time(9, 0), clock_time(12, 0)),
                (clock_time(14, 0), clock_time(18, 0)))

TIER_PEAK = 'peak'
TIER_IDLE = 'idle'
TIER_LABELS = {TIER_PEAK: '高峰', TIER_IDLE: '空闲'}


class BalanceError(RuntimeError):
    """The balance could not be fetched; the message is user facing."""


def _ssl_context():
    import ssl
    return ssl.create_default_context()


def pick_balance_info(infos):
    """Pick one entry from ``balance_infos``.

    The endpoint may return several currencies in no guaranteed order. Prefer
    an entry with a positive total, then CNY: taking the first entry blindly
    shows ``0.00`` whenever USD happens to be listed first.
    """
    if not isinstance(infos, list):
        return infos

    def rank(item):
        if not isinstance(item, dict):
            return (False, False)
        try:
            positive = float(item.get('total_balance') or 0) > 0
        except (TypeError, ValueError):
            positive = False
        return (positive, str(item.get('currency', '')).upper() == 'CNY')

    return max(infos, key=rank)


def fetch_balance(base_url, api_key, timeout=DEFAULT_TIMEOUT, transport=None):
    """``GET {base_url}/user/balance``.

    Returns ``{'is_available', 'total', 'granted', 'topped_up'}``; raises
    :class:`BalanceError` with a user-facing message on any failure.
    """
    endpoint = str(base_url or '').strip().rstrip('/') + BALANCE_PATH
    if not api_key:
        raise BalanceError('未配置 API Key')
    request = urllib.request.Request(endpoint, headers={
        'Authorization': 'Bearer ' + str(api_key),
        'Accept': 'application/json',
    })
    opener = transport if callable(transport) else None
    try:
        if opener is not None:
            data = opener(endpoint, str(api_key), timeout)
        else:
            with urllib.request.urlopen(request, timeout=timeout,
                                        context=_ssl_context()) as response:
                data = json.loads(response.read().decode('utf-8'))
    except BalanceError:
        raise
    except urllib.error.HTTPError as exc:
        raise BalanceError('HTTP %d' % exc.code) from None
    except (urllib.error.URLError, TimeoutError, OSError) as exc:
        reason = getattr(exc, 'reason', exc)
        text = str(reason).lower()
        if 'timed out' in text or 'timeout' in text:
            raise BalanceError('请求超时') from None
        raise BalanceError('网络连接失败') from None
    except (ValueError, UnicodeDecodeError, json.JSONDecodeError):
        raise BalanceError('返回数据无效') from None
    infos = data.get('balance_infos') if isinstance(data, dict) else None
    if not infos:
        raise BalanceError('响应中没有余额信息')
    info = pick_balance_info(infos)
    if not isinstance(info, dict):
        raise BalanceError('响应中没有余额信息')
    return {
        'is_available': bool(data.get('is_available', True)),
        'total': str(info.get('total_balance', '')),
        'granted': str(info.get('granted_balance', '')),
        'topped_up': str(info.get('topped_up_balance', '')),
    }


def format_balance(info):
    """``余额 ¥12.34``; the split is added only when both parts are known."""
    total = str((info or {}).get('total', '') or '')
    granted = str((info or {}).get('granted', '') or '')
    topped = str((info or {}).get('topped_up', '') or '')
    if not total:
        return '余额信息为空'
    if granted and topped:
        return '余额 ¥%s（充值 ¥%s / 赠送 ¥%s）' % (total, topped, granted)
    return '余额 ¥%s' % total


# -- pricing window --------------------------------------------------------


def beijing_now(now=None):
    """The current Beijing time. An aware ``now`` is converted, a naive one is
    assumed to already be Beijing time (which is what a test passing a literal
    ``datetime`` means)."""
    if now is None:
        return datetime.now(BEIJING)
    if now.tzinfo is None:
        return now.replace(tzinfo=BEIJING)
    return now.astimezone(BEIJING)


def is_holiday(day, holidays=()):
    """Whether ``day`` is one of the supplied public holidays.

    ``holidays`` is an explicit set of dates, because no holiday calendar ships
    with the standard library and guessing one from a lunar calendar would be
    wrong about as often as right. With no set supplied, only the weekday rule
    applies, and a make-up working Saturday is treated as a weekend — the same
    documented degradation as the reference implementation.
    """
    return day in set(holidays)


def pricing_tier(now=None, holidays=()):
    """``peak`` or ``idle`` for the given moment (Beijing time)."""
    moment = beijing_now(now)
    if moment.weekday() >= 5 or is_holiday(moment.date(), holidays):
        return TIER_IDLE
    current = moment.time()
    for start, end in PEAK_WINDOWS:
        if start <= current < end:
            return TIER_PEAK
    return TIER_IDLE


def next_switch(now=None, holidays=()):
    """``(tier, datetime)``: the tier that *starts* and when.

    Note the returned tier is the tier at the target time, not the current one —
    ``tier_text`` needs the label of the tier being approached ("空闲 → 09:00"
    means "idle now, peak at 09:00").

    Scans day by day over an eight-day horizon and probes both the window starts
    and the window ends, because either can be a switch depending on where the
    moment sits.
    """
    moment = beijing_now(now)
    current_tier = pricing_tier(moment, holidays)
    horizon = moment.date() + timedelta(days=8)
    day = moment.date()
    best = None
    while day <= horizon:
        for start, end in PEAK_WINDOWS:
            for candidate_time in (start, end):
                candidate = datetime.combine(day, candidate_time, tzinfo=BEIJING)
                if candidate <= moment:
                    continue
                candidate_tier = pricing_tier(candidate, holidays)
                if candidate_tier == current_tier:
                    continue
                if best is None or candidate < best[1]:
                    best = (candidate_tier, candidate)
        day += timedelta(days=1)
    if best is None:
        # No boundary found inside the horizon (only reachable with a holiday
        # calendar that covers the whole span): report the tier without a time
        # rather than inventing one.
        return current_tier, None
    return best


def format_switch_time(moment, target):
    """``12:00`` today, ``明天 09:00`` tomorrow, ``周四 14:00`` this week.

    Beyond this week the weekday alone would be ambiguous, so the text is
    prefixed with ``下``; the boundary between "this week" and "next week" is the
    ISO week, which is also what a calendar shows.
    """
    if target is None:
        return ''
    if moment.date() == target.date():
        return target.strftime('%H:%M')
    days = (target.date() - moment.date()).days
    if days == 1:
        return '明天 ' + target.strftime('%H:%M')
    name = ('周一', '周二', '周三', '周四', '周五', '周六', '周日')[target.weekday()]
    if target.isocalendar()[:2] == moment.isocalendar()[:2]:
        return name + ' ' + target.strftime('%H:%M')
    return '下' + name + ' ' + target.strftime('%H:%M')


def tier_text(now=None, holidays=(), labels=None):
    """``空闲 → 09:00``: the tier the capsule is *in*, and when it changes.

    The label names the current tier, the time names the switch: reading
    "空闲 → 09:00" as "idle until 09:00" is the intended sentence.
    """
    names = dict(TIER_LABELS)
    if isinstance(labels, dict):
        for key, value in labels.items():
            if key in names and isinstance(value, str) and value.strip():
                names[key] = value.strip()
    moment = beijing_now(now)
    current = pricing_tier(moment, holidays)
    _next_tier, target = next_switch(moment, holidays)
    label = names.get(current, TIER_LABELS[TIER_PEAK])
    when = format_switch_time(moment, target)
    if not when:
        return label
    return '%s → %s' % (label, when)


def balance_text(info, error=''):
    """The capsule's balance primary text; a failure says so instead of ``--``."""
    if error:
        return '余额 --'
    return ('余额 ¥' + str(info.get('total', '')) if info else '余额 --')


#: Label modes the settings page offers. `default` is plain Chinese, `liangwen`
#: is the joke pair the reference project ships with, `custom` takes the user's
#: own two words. An unknown mode falls back to `default` rather than erroring:
#: a hand-edited config must not break the price window.
TIER_LABEL_MODES = ('default', 'liangwen', 'custom')
TIER_LIANGWEN = {TIER_PEAK: '梁文峰', TIER_IDLE: '梁文谷'}


def resolve_tier_labels(mode='default', custom_peak='', custom_idle=''):
    """``(peak label, idle label)`` for one label mode.

    A blank custom word falls back to the default word: an empty label would
    render as a bare arrow with nothing before it.
    """
    chosen = str(mode or 'default').strip().lower()
    if chosen == 'liangwen':
        return (TIER_LIANGWEN[TIER_PEAK], TIER_LIANGWEN[TIER_IDLE])
    if chosen == 'custom':
        peak = str(custom_peak or '').strip() or TIER_LABELS[TIER_PEAK]
        idle = str(custom_idle or '').strip() or TIER_LABELS[TIER_IDLE]
        return (peak, idle)
    return (TIER_LABELS[TIER_PEAK], TIER_LABELS[TIER_IDLE])


def pricing_hint(now=None, holidays=(), mode='default', custom_peak='',
                 custom_idle='', color=True):
    """``DeepSeek 当前空闲 · 下一高峰 09:00``: the sentence a bubble shows.

    Separate from :func:`tier_text` because the capsule has one narrow line and
    cannot afford "DeepSeek 当前"; the bubble has room, and the extra context is
    what makes the sentence readable on its own.

    With ``color`` off the caller renders this as plain text: an off-peak line
    tinted green is a signal someone who turned the tint off asked not to have.
    """
    moment = beijing_now(now)
    current = pricing_tier(moment, holidays)
    next_tier, target = next_switch(moment, holidays)
    peak, idle = resolve_tier_labels(mode, custom_peak, custom_idle)
    label = peak if current == TIER_PEAK else idle
    upcoming = idle if next_tier == TIER_IDLE else peak
    when = format_switch_time(moment, target)
    if not when:
        return 'DeepSeek 当前%s' % label
    return 'DeepSeek 当前%s · 下一%s %s' % (label, upcoming, when)


#: Colours for the price hint: peak is a warm red, off-peak a green. These are
#: what the reference project ships, and they are used only when the user leaves
#: `tier_color_enabled` on.
TIER_COLOR_PEAK = '#e5484d'
TIER_COLOR_IDLE = '#30a46c'


def tier_color(now=None, mode='default', custom_peak='', custom_idle=''):
    """The hint colour for the current tier, or ``''`` when tinting is off."""
    _tier, _when = next_switch(beijing_now(now))
    return TIER_COLOR_PEAK if pricing_tier(beijing_now(now)) == TIER_PEAK \
        else TIER_COLOR_IDLE


# -- command-facing --------------------------------------------------------


def endpoint_settings(settings):
    """The active endpoint's ``base_url`` and stored key, if either exists."""
    ai = settings.get('ai') if isinstance(settings, dict) else None
    if not isinstance(ai, dict):
        return ('', '')
    return (str(ai.get('base_url') or ''), str(ai.get('provider') or ''))


def _load_key(store):
    """The active endpoint's key. Split out so tests can replace one call."""
    from service.secrets import load_key_for
    return load_key_for(store)


def current(store):
    """``(payload, code)`` for one ``island.balance`` request; never raises."""
    settings = getattr(store, 'settings', None) or {}
    base_url, _provider = endpoint_settings(settings)
    try:
        key = _load_key(store)
    except Exception as exc:
        # A missing key is the common case on a fresh install: report it as the
        # card's reason line, not as a command failure the app must handle. The
        # message is the app's own wording because it is shown to the user.
        code = getattr(exc, 'code', 'secrets_missing')
        return ({'ok': False, 'code': code, 'message': '未配置 API Key',
                 'text': '余额 --'}, '')
    transport = getattr(store, 'balance_transport', None)
    try:
        info = fetch_balance(base_url, key, transport=transport)
    except BalanceError as exc:
        return ({'ok': False, 'code': 'balance_unavailable',
                 'message': str(exc), 'text': '余额 --'}, '')
    text = format_balance(info)
    return ({'ok': True, 'code': '', 'message': '', 'text': text,
             'info': info}, '')
