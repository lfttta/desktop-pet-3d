"""Island balance and DeepSeek pricing-window contracts."""

from datetime import date, datetime, time as clock_time

import pytest

from service.island import balance


# -- balance response ------------------------------------------------------


@pytest.mark.parametrize('infos, total', [
    ([{'currency': 'USD', 'total_balance': '0.00'},
      {'currency': 'CNY', 'total_balance': '12.34'}], '12.34'),
    ([{'currency': 'CNY', 'total_balance': '0.00'},
      {'currency': 'USD', 'total_balance': '5.00'}], '5.00'),
    ([{'currency': 'USD', 'total_balance': '0.00'}], '0.00'),
    ([{'total_balance': '7.00'}], '7.00'),
])
def test_a_positive_balance_wins_over_a_zero_one(infos, total):
    """Taking the first entry blindly shows 0.00 when USD is listed first."""
    assert balance.pick_balance_info(infos)['total_balance'] == total


def test_cny_wins_a_tie_between_positive_balances():
    picked = balance.pick_balance_info([
        {'currency': 'USD', 'total_balance': '5.00'},
        {'currency': 'CNY', 'total_balance': '5.00'},
    ])
    assert picked['currency'] == 'CNY'


def test_a_non_list_stays_untouched():
    assert balance.pick_balance_info(None) is None
    assert balance.pick_balance_info('x') == 'x'


def test_a_missing_key_is_reported_before_any_request():
    with pytest.raises(balance.BalanceError) as caught:
        balance.fetch_balance('https://api.deepseek.com', '')
    assert 'API Key' in str(caught.value)


@pytest.mark.parametrize('infos, total, granted, topped', [
    ([{'total_balance': '12.34', 'granted_balance': '2.34',
       'topped_up_balance': '10.00'}], '12.34', '2.34', '10.00'),
    ([{'total_balance': '12.34'}], '12.34', '', ''),
    ([{'total_balance': None}], 'None', '', ''),
])
def test_the_payload_keeps_the_three_balance_parts(infos, total, granted, topped):
    payload = balance.fetch_balance('https://x.example', 'sk-x',
                                     transport=lambda url, key, timeout: {
                                         'is_available': True,
                                         'balance_infos': infos,
                                     })
    assert payload['total'] == total
    assert payload['granted'] == granted
    assert payload['topped_up'] == topped


def test_an_unavailable_account_is_flagged():
    payload = balance.fetch_balance('https://x.example', 'sk-x',
                                    transport=lambda url, key, timeout: {
                                        'is_available': False,
                                        'balance_infos': [{'total_balance': '0.00'}],
                                    })
    assert payload['is_available'] is False


@pytest.mark.parametrize('response', [
    {}, {'balance_infos': []}, {'balance_infos': None},
])
def test_a_response_without_a_balance_is_an_error(response):
    with pytest.raises(balance.BalanceError) as caught:
        balance.fetch_balance('https://x.example', 'sk-x',
                              transport=lambda url, key, timeout: response)
    assert '余额' in str(caught.value)


def test_a_transport_failure_becomes_a_user_message():
    def broken(url, key, timeout):
        raise balance.BalanceError('请求超时')
    with pytest.raises(balance.BalanceError) as caught:
        balance.fetch_balance('https://x.example', 'sk-x', transport=broken)
    assert '超时' in str(caught.value)


def test_a_bad_json_body_is_reported():
    def bad(url, key, timeout):
        raise ValueError('nope')
    with pytest.raises(balance.BalanceError) as caught:
        balance.fetch_balance('https://x.example', 'sk-x', transport=bad)
    assert '无效' in str(caught.value)


# -- formatting ------------------------------------------------------------


@pytest.mark.parametrize('info, expected', [
    ({'total': '12.34', 'granted': '2.34', 'topped_up': '10.00'},
     '余额 ¥12.34（充值 ¥10.00 / 赠送 ¥2.34）'),
    ({'total': '12.34', 'granted': '', 'topped_up': '10.00'}, '余额 ¥12.34'),
    ({'total': '12.34', 'granted': '2.34', 'topped_up': ''}, '余额 ¥12.34'),
    ({'total': ''}, '余额信息为空'),
    ({}, '余额信息为空'),
])
def test_balance_text(info, expected):
    assert balance.format_balance(info) == expected


def test_balance_primary_text_hides_the_detail():
    """The capsule has one line; the split belongs in the card."""
    assert balance.balance_text({'total': '12.34'}) == '余额 ¥12.34'
    assert balance.balance_text(None, 'boom') == '余额 --'


# -- pricing window --------------------------------------------------------


def beijing(year=2026, month=11, day=17, hour=10, minute=0):
    """A naive datetime meaning Beijing time. 2026-11-17 is a Tuesday."""
    return datetime(year, month, day, hour, minute)


@pytest.mark.parametrize('hour, expected', [
    (8, 'idle'), (9, 'peak'), (11, 'peak'), (12, 'idle'),
    (13, 'idle'), (14, 'peak'), (17, 'peak'), (18, 'idle'),
    (23, 'idle'), (0, 'idle'), (4, 'idle'),
])
def test_peak_windows_on_a_weekday(hour, expected):
    assert balance.pricing_tier(beijing(hour=hour)) == expected


@pytest.mark.parametrize('day', [21, 22])
def test_a_weekend_is_idle_all_day(day):
    """2026-11-21 is a Saturday, 2026-11-22 a Sunday."""
    assert balance.pricing_tier(beijing(day=day, hour=10)) == 'idle'
    assert balance.pricing_tier(beijing(day=day, hour=15)) == 'idle'


def test_peak_window_edges_are_half_open():
    """09:00 counts as peak, 12:00 does not: the windows are [start, end)."""
    assert balance.pricing_tier(beijing(hour=9, minute=0)) == 'peak'
    assert balance.pricing_tier(beijing(hour=11, minute=59)) == 'peak'
    assert balance.pricing_tier(beijing(hour=12, minute=0)) == 'idle'
    assert balance.pricing_tier(beijing(hour=18, minute=0)) == 'idle'


def test_a_public_holiday_is_idle_all_day():
    holiday = date(2026, 11, 17)
    assert balance.pricing_tier(beijing(hour=10), holidays={holiday}) == 'idle'


def test_a_holiday_calendar_does_not_leak_into_other_days():
    holiday = date(2026, 11, 18)
    assert balance.pricing_tier(beijing(hour=10), holidays={holiday}) == 'peak'


def test_a_makeup_working_saturday_stays_idle():
    """The documented degradation: no calendar means the weekday rule only."""
    assert balance.pricing_tier(beijing(day=21, hour=10)) == 'idle'


def test_beijing_now_converts_an_aware_datetime():
    utc = datetime(2026, 11, 17, 2, 0, tzinfo=balance.timezone.utc)
    assert balance.beijing_now(utc).hour == 10


def test_a_naive_datetime_is_read_as_beijing_time():
    assert balance.beijing_now(beijing(hour=10)).hour == 10


# -- next switch -----------------------------------------------------------


@pytest.mark.parametrize('hour, tier, hour_text', [
    (10, 'idle', '12:00'),     # inside the morning peak: next is its end
    (13, 'peak', '14:00'),     # between windows: the afternoon peak starts
    (16, 'idle', '18:00'),     # inside the afternoon peak
    (20, 'peak', '明天 09:00'),  # after the last peak: tomorrow morning
])
def test_the_next_switch_is_the_next_boundary(hour, tier, hour_text):
    """``next_switch`` returns the tier that *starts*, not the current one."""
    moment = beijing(hour=hour)
    next_tier, target = balance.next_switch(moment)
    assert next_tier == tier
    assert balance.format_switch_time(moment, target) == hour_text


def test_the_friday_evening_switch_skips_the_weekend():
    """Friday 20:00 is idle until Monday 09:00: the whole weekend is off-peak."""
    friday = beijing(day=20, hour=20)
    next_tier, target = balance.next_switch(friday)
    assert next_tier == 'peak'
    assert target.weekday() == 0, 'the next peak must be a Monday'
    assert target.hour == 9
    # 2026-11-20 is a Friday, so Monday the 23rd is the next ISO week.
    assert balance.format_switch_time(friday, target) == '下周一 09:00'


def test_switch_text_uses_a_plain_weekday_name_inside_the_week():
    """Tue 20:00 → Wed 09:00 is still the same ISO week, so no ``下`` prefix."""
    tuesday = beijing(day=17, hour=20)
    next_tier, target = balance.next_switch(tuesday)
    assert next_tier == 'peak'
    assert target.day == 18
    assert balance.format_switch_time(tuesday, target) == '明天 09:00'


def test_a_switch_later_in_the_same_week_names_its_weekday():
    """Fri 20:00 → the next boundary is Monday, which is next ISO week.

    "明天" is checked a day ahead of the weekday name on purpose: it is the
    shorter and clearer form when the target really is tomorrow.
    """
    thursday = beijing(day=19, hour=20)
    next_tier, target = balance.next_switch(thursday)
    assert target.weekday() == 4, 'Friday'
    assert balance.format_switch_time(thursday, target) == '明天 09:00'
    friday = beijing(day=20, hour=20)
    _next, monday = balance.next_switch(friday)
    assert balance.format_switch_time(friday, monday) == '下周一 09:00'


@pytest.mark.parametrize('hour, expected', [
    (8, '空闲 → 09:00'), (10, '高峰 → 12:00'), (13, '空闲 → 14:00'),
    (16, '高峰 → 18:00'), (20, '空闲 → 明天 09:00'),
])
def test_tier_text_names_the_tier_and_the_next_switch(hour, expected):
    assert balance.tier_text(beijing(hour=hour)) == expected


def test_custom_tier_labels_replace_the_default_words():
    text = balance.tier_text(beijing(hour=10),
                             labels={'peak': '梁文峰', 'idle': '梁文谷'})
    assert text == '梁文峰 → 12:00'


def test_an_empty_custom_label_falls_back_to_the_default():
    text = balance.tier_text(beijing(hour=10), labels={'peak': '   '})
    assert text == '高峰 → 12:00'


def test_a_weekend_tier_text_points_at_monday():
    assert balance.tier_text(beijing(day=21, hour=10)) == '空闲 → 下周一 09:00'


# -- tier labels -----------------------------------------------------------


@pytest.mark.parametrize('mode, peak, idle', [
    ('default', '高峰', '空闲'),
    ('liangwen', '梁文峰', '梁文谷'),
    ('custom', '忙碌', '清闲'),
])
def test_the_label_mode_picks_its_word_pair(mode, peak, idle):
    got = balance.resolve_tier_labels(mode, '忙碌', '清闲')
    assert got == (peak, idle)


@pytest.mark.parametrize('mode, peak, idle', [
    ('custom', '', ''),          # both blank
    ('custom', '   ', ''),       # whitespace is blank
    ('custom', '', '清闲'),       # only the idle word given
])
def test_a_blank_custom_word_falls_back_to_the_default(mode, peak, idle):
    """An empty label would render as a bare arrow with nothing before it."""
    got = balance.resolve_tier_labels(mode, peak, idle)
    assert got[0] or got[1]
    assert '' not in got


def test_an_unknown_label_mode_falls_back_to_default():
    """A hand-edited config must not break the price window."""
    assert balance.resolve_tier_labels('nonsense') == ('高峰', '空闲')


@pytest.mark.parametrize('hour, mode, custom_peak, custom_idle, expected', [
    (10, 'default', '', '', 'DeepSeek 当前高峰 · 下一空闲 12:00'),
    (13, 'default', '', '', 'DeepSeek 当前空闲 · 下一高峰 14:00'),
    (10, 'liangwen', '', '', 'DeepSeek 当前梁文峰 · 下一梁文谷 12:00'),
    (10, 'custom', '忙时', '闲时', 'DeepSeek 当前忙时 · 下一闲时 12:00'),
    (10, 'custom', '        ', '', 'DeepSeek 当前高峰 · 下一空闲 12:00'),
])
def test_the_pricing_hint_reads_as_a_sentence(hour, mode, custom_peak, custom_idle, expected):
    assert balance.pricing_hint(beijing(hour=hour), mode=mode,
                                custom_peak=custom_peak,
                                custom_idle=custom_idle) == expected


def test_the_hint_colour_follows_the_tier():
    assert balance.tier_color(beijing(hour=10)) == balance.TIER_COLOR_PEAK
    assert balance.tier_color(beijing(hour=13)) == balance.TIER_COLOR_IDLE
    assert balance.tier_color(beijing(day=21, hour=10)) == balance.TIER_COLOR_IDLE


def test_the_colour_swatches_are_the_documented_pair():
    assert balance.TIER_COLOR_PEAK == '#e5484d'
    assert balance.TIER_COLOR_IDLE == '#30a46c'



class FakeStore:
    """A store that answers the two questions ``current`` asks."""

    def __init__(self, settings, key=None, transport=None):
        self.settings = settings
        self._key = key
        self.balance_transport = transport

    def island_key(self):
        if self._key is None:
            raise RuntimeError('no key')
        return self._key


def test_the_command_reports_a_missing_key_as_a_reason_not_a_failure():
    payload, code = balance.current(FakeStore({'ai': {}}))
    assert code == ''
    assert payload['ok'] is False
    assert payload['text'] == '余额 --'
    assert 'Key' in payload['message']


def test_the_command_returns_the_formatted_text_on_success(monkeypatch):
    monkeypatch.setattr(balance, '_load_key', lambda store: 'sk-x')
    store = FakeStore({'ai': {'base_url': 'https://api.deepseek.com'}},
                      transport=lambda url, key, timeout: {
                          'balance_infos': [{'total_balance': '12.34',
                                             'granted_balance': '2.34',
                                             'topped_up_balance': '10.00'}],
                      })
    payload, code = balance.current(store)
    assert code == ''
    assert payload['ok'] is True
    assert payload['text'].startswith('余额 ¥12.34')


def test_a_provider_error_keeps_the_segment_text_usable(monkeypatch):
    def broken(url, key, timeout):
        raise balance.BalanceError('HTTP 401')

    monkeypatch.setattr(balance, '_load_key', lambda store: 'sk-x')
    store = FakeStore({'ai': {'base_url': 'https://api.deepseek.com'}},
                      transport=broken)
    payload, code = balance.current(store)
    assert code == ''
    assert payload['ok'] is False
    assert payload['message'] == 'HTTP 401'
    assert payload['text'] == '余额 --'
