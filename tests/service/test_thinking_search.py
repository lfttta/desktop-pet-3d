"""Deep thinking and web search (schema v12), plus their streaming events.

Pins three things the UI cannot check by itself:
* `thinking_payload` only sends what the endpoint tolerates, because a strict
  OpenAI-compatible server answers 400 to unknown request fields;
* the stream reader separates the chain of thought from the answer text;
* the research planner runs a bounded number of search rounds and never blocks
  the answer when a search fails.
"""

import json
import sys

import pytest

from service.ai import research, web_search
from service.ai.provider import (Completion, OpenAICompatibleProvider,
                                 ProviderError, sends_thinking_param,
                                 thinking_payload)


# --- thinking payload --------------------------------------------------------

def test_auto_sends_nothing_to_a_generic_endpoint():
    settings = {'base_url': 'https://api.example.com', 'thinking': 'auto'}
    assert sends_thinking_param(settings) is False
    assert thinking_payload(settings) == {}


def test_auto_disables_thinking_on_a_deepseek_host():
    """A reasoning model would otherwise spend the answer budget thinking."""
    settings = {'base_url': 'https://api.deepseek.com', 'thinking': 'auto'}
    assert sends_thinking_param(settings) is True
    assert thinking_payload(settings) == {'thinking': {'type': 'disabled'}}


def test_enabled_sends_the_block_and_the_effort():
    settings = {'base_url': 'https://api.example.com', 'thinking': 'enabled',
                'reasoning_effort': 'max'}
    assert thinking_payload(settings) == {
        'thinking': {'type': 'enabled'}, 'reasoning_effort': 'max',
    }


@pytest.mark.parametrize('effort', ['low', 'high', 'max'])
def test_every_documented_effort_round_trips(effort):
    settings = {'base_url': 'https://api.example.com', 'thinking': 'enabled',
                'reasoning_effort': effort}
    assert thinking_payload(settings)['reasoning_effort'] == effort


def test_an_unknown_effort_falls_back_to_high():
    settings = {'base_url': 'https://api.example.com', 'thinking': 'enabled',
                'reasoning_effort': 'extreme'}
    assert thinking_payload(settings)['reasoning_effort'] == 'high'


def test_disabled_sends_only_the_disabling_block():
    settings = {'base_url': 'https://api.deepseek.com', 'thinking': 'disabled',
                'reasoning_effort': 'max'}
    assert thinking_payload(settings) == {'thinking': {'type': 'disabled'}}


def test_force_disable_wins_over_an_enabled_mode():
    """The research planner must never think: it carries tools."""
    settings = {'base_url': 'https://api.deepseek.com', 'thinking': 'enabled'}
    assert thinking_payload(settings, force_disable=True) == {
        'thinking': {'type': 'disabled'},
    }


def test_a_provider_payload_carries_the_thinking_fields():
    provider = OpenAICompatibleProvider({
        'base_url': 'https://api.deepseek.com', 'model': 'deepseek-chat',
        'thinking': 'enabled', 'reasoning_effort': 'high',
    })
    payload = provider._payload([{'role': 'user', 'content': 'hi'}], True)
    assert payload['thinking'] == {'type': 'enabled'}
    assert payload['reasoning_effort'] == 'high'
    # A forced-off payload used by the research planner drops the effort key.
    forced = provider._payload([{'role': 'user', 'content': 'hi'}], False,
                               force_thinking_off=True)
    assert forced['thinking'] == {'type': 'disabled'}
    assert 'reasoning_effort' not in forced


# --- reasoning stream --------------------------------------------------------

class StreamTransport:
    """Serves one fixed SSE body; records the request payload."""

    def __init__(self, body):
        self.body = body
        self.requests = []

    def send(self, url, headers, body, connect_timeout, read_timeout):
        self.requests.append({'url': url, 'body': json.loads(body.decode())})
        return FakeResponse(self.body)


class FakeResponse:
    def __init__(self, body):
        self._lines = [line.encode() + b'\n' for line in body.splitlines()]
        self.headers = {'Content-Type': 'text/event-stream'}
        self.fp = None

    def readline(self, _limit=0):
        return self._lines.pop(0) if self._lines else b''

    def read(self, _limit=0):
        data = b''.join(self._lines)
        self._lines = []
        return data

    def close(self):
        pass


def _sse(chunks):
    return '\n'.join('data: ' + json.dumps(chunk) for chunk in chunks) + '\ndata: [DONE]'


def test_the_chain_of_thought_is_separated_from_the_answer():
    body = _sse([
        {'choices': [{'delta': {'reasoning_content': '先想一下…'}}]},
        {'choices': [{'delta': {'reasoning': '再想一点…'}}]},
        {'choices': [{'delta': {'content': '答案是 42。'}}],
         'usage': {'prompt_tokens': 10, 'completion_tokens': 5, 'total_tokens': 15}},
    ])
    transport = StreamTransport(body)
    provider = OpenAICompatibleProvider({'base_url': 'https://api.deepseek.com',
                                         'model': 'deepseek-chat'}, transport=transport)
    thoughts = []
    completion = provider.stream_chat([{'role': 'user', 'content': 'hi'}], 'k',
                                      on_delta=None, on_reasoning=thoughts.append)
    assert completion.text == '答案是 42。'
    assert completion.reasoning == '先想一下…再想一点…'
    assert thoughts == ['先想一下…', '再想一点…']


def test_a_reasoning_only_reply_is_not_reported_as_empty():
    """finish_reason=length with only thinking is a real reply, not a defect."""
    body = _sse([
        {'choices': [{'delta': {'reasoning_content': '想了很久'}, 'finish_reason': 'length'}],
         'usage': {'completion_tokens': 800}},
    ])
    transport = StreamTransport(body)
    provider = OpenAICompatibleProvider({'base_url': 'https://api.deepseek.com',
                                         'model': 'deepseek-chat'}, transport=transport)
    completion = provider.stream_chat([{'role': 'user', 'content': 'hi'}], 'k')
    assert completion.text == ''
    assert completion.reasoning == '想了很久'


def test_no_content_and_no_reasoning_still_raises():
    body = _sse([{'choices': [{'delta': {}}]}])
    transport = StreamTransport(body)
    provider = OpenAICompatibleProvider({'base_url': 'https://api.deepseek.com',
                                         'model': 'deepseek-chat'}, transport=transport)
    with pytest.raises(ProviderError):
        provider.stream_chat([{'role': 'user', 'content': 'hi'}], 'k')


def test_the_thinking_fields_reach_the_request_body():
    body = _sse([{'choices': [{'delta': {'content': 'ok'}}],
                  'usage': {'total_tokens': 3}}])
    transport = StreamTransport(body)
    provider = OpenAICompatibleProvider({
        'base_url': 'https://api.deepseek.com', 'model': 'deepseek-chat',
        'thinking': 'enabled', 'reasoning_effort': 'max',
    }, transport=transport)
    provider.stream_chat([{'role': 'user', 'content': 'hi'}], 'k')
    sent = transport.requests[0]['body']
    assert sent['thinking'] == {'type': 'enabled'}
    assert sent['reasoning_effort'] == 'max'


# --- search parsers (pure) ---------------------------------------------------

BAIDU_PAGE = '''
<div class="result c-container" srcid="1">
  <h3><a mu="https://example.com/a" href="https://example.com/a">标题一</a></h3>
  <div>摘要一 内容</div>
</div>
<div class="result-op c-container" srcid="2">
  <h3><a mu="https://baidu.com/s?wd=x" href="#">百度自己的跳转</a></h3>
</div>
<div class="result c-container" srcid="3">
  <h3><a mu="https://example.com/b" href="https://example.com/b">标题二</a></h3>
  <div>摘要二</div>
</div>
'''


def test_baidu_parser_extracts_results_and_drops_baidu_links():
    results = web_search.parse_baidu_html(BAIDU_PAGE, 5)
    titles = [item.title for item in results]
    assert titles == ['标题一', '标题二']
    assert all('baidu.com' not in item.url for item in results)
    assert results[0].snippet.startswith('摘要一')


def test_baidu_parser_honours_the_limit_and_dedupes():
    results = web_search.parse_baidu_html(BAIDU_PAGE + BAIDU_PAGE, 2)
    assert len(results) == 2


BING_PAGE = '''
<li class="b_algo">
  <h2><a href="https://example.com/a">Bing &amp; 标题一</a></h2>
  <div class="b_caption"><p>摘要一 正文</p></div>
</li>
<li class="b_algo">
  <h2><a href="https://example.com/b">标题二</a></h2>
  <div class="b_caption"><p>摘要二</p></div>
</li>
'''


def test_bing_parser_extracts_titles_urls_and_snippets():
    results = web_search.parse_bing_html(BING_PAGE, 5)
    assert [item.title for item in results] == ['Bing & 标题一', '标题二']
    assert [item.url for item in results] == ['https://example.com/a',
                                              'https://example.com/b']
    assert results[0].snippet == '摘要一 正文'


def test_bing_parser_honours_the_limit_and_dedupes():
    results = web_search.parse_bing_html(BING_PAGE + BING_PAGE, 1)
    assert len(results) == 1


SO360_PAGE = '''
<li class="res-list">
  <h3 class="res-title"><a href="https://www.so.com/link?m=abc123" target="_blank">标题一</a></h3>
  <p class="res-desc">摘要一 内容</p>
</li>
<li class="res-list">
  <h3 class="res-title"><a href="https://www.so.com/link?m=def456" target="_blank">标题&amp;二</a></h3>
  <p class="res-desc">摘要二</p>
</li>
<li class="res-list">
  <h3 class="res-title"><a href="https://www.so.com/link?m=dead" data-mdurl="https://example.com/real">直链条目</a></h3>
  <p class="res-desc">摘要三</p>
</li>
'''


def test_so360_parser_keeps_the_redirect_link_and_titles():
    """The link?m= URL is returned as-is; data-mdurl wins when present."""
    results = web_search.parse_so360_html(SO360_PAGE, 5)
    assert [item.title for item in results] == ['标题一', '标题&二', '直链条目']
    assert results[0].url == 'https://www.so.com/link?m=abc123'
    assert results[2].url == 'https://example.com/real'
    assert results[0].snippet == '摘要一 内容'


def test_so360_parser_honours_the_limit_and_dedupes():
    results = web_search.parse_so360_html(SO360_PAGE + SO360_PAGE, 2)
    assert len(results) == 2


DUCKDUCKGO_PAGE = '''
<div class="result results_links results_links_deep web-result">
  <a rel="nofollow" class="result__a" href="//duckduckgo.com/l/?uddg=https%3A%2F%2Fexample.com%2Fx">结果一</a>
  <a class="result__snippet">这是摘要一</a>
</div>
'''


def test_duckduckgo_parser_unwraps_the_redirect():
    results = web_search.parse_duckduckgo_html(DUCKDUCKGO_PAGE, 5)
    assert len(results) == 1
    assert results[0].title == '结果一'
    assert results[0].url == 'https://example.com/x'
    assert results[0].snippet == '这是摘要一'


def test_html_to_text_keeps_a_title_and_drops_the_chrome():
    page = ('<html><head><title>文章标题</title></head><body>'
            '<nav>导航</nav><script>var x = 1;</script>'
            '<p>正文第一段</p><p>正文第二段</p></body></html>')
    text = web_search.html_to_text(page)
    assert text.startswith('标题：文章标题')
    assert '正文第一段' in text and '正文第二段' in text
    assert 'var x' not in text
    assert '导航' not in text


def test_format_results_lists_links_and_snippets():
    notes = web_search.format_results('天气', [
        web_search.SearchResult('今天晴', 'https://example.com/t', '25 度'),
    ])
    assert '搜索「天气」的结果' in notes
    assert 'https://example.com/t' in notes
    assert '25 度' in notes


def test_no_results_is_reported_not_raised():
    assert '没有找到结果' in web_search.format_results('冷门词', [])


def test_keyless_engines_are_tried_in_free_fallback_order(monkeypatch):
    calls = []

    def fake_engine(engine, query, limit, settings, timeout):
        calls.append(engine)
        if engine == 'baidu':
            raise web_search.WebSearchError('百度要求人机验证')
        return [web_search.SearchResult('a', 'https://a.example')]

    monkeypatch.setattr(web_search, '_engine_search', fake_engine)
    results = web_search.search('x', {'engine': 'baidu', 'max_results': 3})
    assert calls == ['baidu', 'bing']
    assert len(results) == 1


def test_three_keyless_engines_are_tried_in_turn(monkeypatch):
    """Two failures in a row must not stop the chain before an engine answers."""
    calls = []

    def fake_engine(engine, query, limit, settings, timeout):
        calls.append(engine)
        if engine in ('baidu', 'bing'):
            raise web_search.WebSearchError('%s 被拦' % engine)
        return [web_search.SearchResult('a', 'https://a.example')]

    monkeypatch.setattr(web_search, '_engine_search', fake_engine)
    results = web_search.search('x', {'engine': 'baidu'})
    assert calls == ['baidu', 'bing', 'so360']
    assert len(results) == 1


def test_every_keyless_failure_is_named_not_just_the_last(monkeypatch):
    def fake_engine(engine, query, limit, settings, timeout):
        raise web_search.WebSearchError('%s 被拦' % engine)

    monkeypatch.setattr(web_search, '_engine_search', fake_engine)
    with pytest.raises(web_search.WebSearchError) as caught:
        web_search.search('x', {'engine': 'baidu'})
    text = str(caught.value)
    for label in ('百度', 'Bing', '360 搜索', 'DuckDuckGo'):
        assert label in text, 'missing failure reason for %s: %s' % (label, text)
    # The order of the reasons mirrors the order the engines were tried in.
    assert text.index('百度') < text.index('Bing')
    assert text.index('Bing') < text.index('360 搜索')
    assert text.index('360 搜索') < text.index('DuckDuckGo')
    # Short reasons all fit under the cap, so nothing is ellipsised.
    assert '…' not in text


def test_the_failure_summary_is_bounded_but_keeps_two_reasons(monkeypatch):
    """Long reasons must not produce an unbounded message shown to the user."""

    def fake_engine(engine, query, limit, settings, timeout):
        raise web_search.WebSearchError('细节' * 60)

    monkeypatch.setattr(web_search, '_engine_search', fake_engine)
    with pytest.raises(web_search.WebSearchError) as caught:
        web_search.search('x', {'engine': 'baidu'})
    text = str(caught.value)
    # The first two reasons survive in full; the rest are dropped with a mark.
    assert '百度：' in text
    assert 'Bing：' in text
    assert '360 搜索' not in text
    assert text.endswith('…')
    assert len(text) < 300


def test_a_keyed_engine_without_a_key_says_so(monkeypatch):
    with pytest.raises(web_search.WebSearchError) as caught:
        web_search._engine_search('bocha', 'q', 3, {}, 5)
    assert '未配置 API Key' in str(caught.value)


def test_empty_query_is_rejected():
    with pytest.raises(web_search.WebSearchError):
        web_search.search('   ', {'engine': 'baidu'})


def test_fetch_page_text_refuses_non_http():
    with pytest.raises(web_search.WebSearchError):
        web_search.fetch_page_text('file:///etc/passwd')


# --- the page reader must not be a path into the machine ---------------------
#
# The URL is chosen by the model from a search result, so a poisoned result can
# ask this process to read anything it can reach. These pin the refusal at the
# one place a URL from outside meets a socket.

def test_the_page_reader_refuses_loopback():
    with pytest.raises(web_search.WebSearchError) as caught:
        web_search.check_public('http://127.0.0.1:8080/admin')
    assert '内网' in str(caught.value) or '本机' in str(caught.value)


def test_the_page_reader_refuses_link_local_and_metadata():
    """169.254/16 is where a cloud metadata endpoint lives."""
    with pytest.raises(web_search.WebSearchError):
        web_search.check_public('http://169.254.169.254/latest/meta-data/')


def test_the_page_reader_refuses_private_ranges():
    for host in ('http://10.0.0.1/', 'http://192.168.1.1/',
                 'http://172.16.0.1/', 'http://[::1]/'):
        with pytest.raises(web_search.WebSearchError):
            web_search.check_public(host)


def test_the_page_reader_refuses_a_name_that_resolves_private(monkeypatch):
    """A public-looking hostname that DNS answers with a private address.

    Judgment is on the resolved address, not the string: `localhost.evil.com`
    passes any textual check and still lands on 127.0.0.1.
    """
    monkeypatch.setattr(web_search.socket, 'getaddrinfo',
                        lambda *a, **k: [(2, 1, 6, '', ('127.0.0.1', 80))])
    with pytest.raises(web_search.WebSearchError):
        web_search.check_public('http://looks-public.example.com/')


def test_the_page_reader_refuses_an_unresolvable_host(monkeypatch):
    def boom(*_args, **_kwargs):
        raise web_search.socket.gaierror(11001, 'no such host')
    monkeypatch.setattr(web_search.socket, 'getaddrinfo', boom)
    with pytest.raises(web_search.WebSearchError):
        web_search.check_public('http://nope.invalid/')


def test_a_public_host_is_accepted(monkeypatch):
    """The guard must not turn every page read into a refusal."""
    monkeypatch.setattr(web_search.socket, 'getaddrinfo',
                        lambda *a, **k: [(2, 1, 6, '', ('93.184.216.34', 443))])
    web_search.check_public('https://example.com/page')


def test_a_redirect_target_goes_through_the_same_check(monkeypatch):
    """A 302 is the usual way past a host check on the first URL.

    The opener's redirect hook calls `check_public` on the Location target, so
    this asserts the hook itself refuses a private hop — the first URL being
    public is not enough.
    """
    monkeypatch.setattr(web_search.socket, 'getaddrinfo',
                        lambda host, port, **k: [(2, 1, 6, '', ('10.0.0.5', port))])
    with pytest.raises(web_search.WebSearchError):
        web_search.check_public('http://internal.example.com/private')


# --- research planner --------------------------------------------------------

def test_research_is_only_on_when_the_group_enables_it():
    assert research.wants_research({'web_search': {'enabled': True}}) is True
    assert research.wants_research({'web_search': {'enabled': False}}) is False
    assert research.wants_research({'web_search': None}) is False
    assert research.wants_research({}) is False


def test_planner_messages_start_on_a_user_turn():
    messages = [
        {'role': 'system', 'content': 'persona'},
        {'role': 'assistant', 'content': '早'},
        {'role': 'user', 'content': '今天天气'},
    ]
    planned = research.plan_messages(messages)
    assert planned[0]['role'] == 'system'
    assert planned[1]['role'] == 'user'
    assert planned[1]['content'] == '今天天气'


def test_inject_extends_the_existing_system_turn():
    messages = [{'role': 'system', 'content': 'persona'},
                {'role': 'user', 'content': '问'}]
    injected = research.inject('资料块', messages)
    assert injected[0]['role'] == 'system'
    assert 'persona' in injected[0]['content']
    assert '资料块' in injected[0]['content']
    # The original list is untouched.
    assert messages[0]['content'] == 'persona'


def test_inject_adds_a_system_turn_when_there_is_none():
    injected = research.inject('资料块', [{'role': 'user', 'content': '问'}])
    assert injected[0]['role'] == 'system'
    assert injected[0]['content'] == '资料块'


def test_tool_calls_are_parsed_from_the_assistant_message():
    completion = {'message': {'tool_calls': [
        {'id': 'c1', 'function': {'name': 'web_search',
                                  'arguments': json.dumps({'query': '天气'})}},
        {'id': 'c2', 'function': {'name': 'not_a_tool', 'arguments': '{}'}},
    ]}}
    calls = research._calls_of(completion)
    assert len(calls) == 1
    assert calls[0]['name'] == 'web_search'
    assert calls[0]['arguments'] == {'query': '天气'}


def test_a_malformed_argument_payload_is_skipped():
    completion = {'message': {'tool_calls': [
        {'id': 'c1', 'function': {'name': 'web_search', 'arguments': 'not json'}},
    ]}}
    assert research._calls_of(completion) == []


class ScriptedResearchProvider:
    """Feeds one scripted planner reply per round."""

    def __init__(self, rounds):
        self.rounds = rounds
        self.calls = 0

    def complete_with_tools(self, messages, key, tools, force_thinking_off=True,
                            temperature=None):
        assert force_thinking_off is True, 'the planner must never think'
        entry = self.rounds[min(self.calls, len(self.rounds) - 1)]
        self.calls += 1
        return {'message': entry.get('message', {}), 'text': entry.get('text', '')}


def test_a_planner_that_declines_returns_no_notes():
    provider = ScriptedResearchProvider([{'text': '无需搜索'}])
    assert research.research([{'role': 'user', 'content': '你好'}], provider, 'k',
                             {'web_search': {'enabled': True}}) is None


def test_a_search_round_becomes_a_notes_block(monkeypatch):
    monkeypatch.setattr(research.web_search, 'search',
                        lambda q, settings, timeout: [
                            research.web_search.SearchResult('结果', 'https://r.example', '摘要')])
    provider = ScriptedResearchProvider([{
        'message': {'tool_calls': [
            {'id': 'c1', 'function': {'name': 'web_search',
                                      'arguments': json.dumps({'query': '新闻'})}},
        ]},
    }])
    notes = research.research([{'role': 'user', 'content': '今天有什么新闻'}],
                              provider, 'k', {'web_search': {'enabled': True}})
    assert notes is not None
    assert '【联网搜索结果】' in notes
    assert 'https://r.example' in notes


def test_a_failed_tool_call_does_not_sink_the_answer(monkeypatch):
    def failing(q, settings, timeout):
        raise research.web_search.WebSearchError('被拦了')

    monkeypatch.setattr(research.web_search, 'search', failing)
    provider = ScriptedResearchProvider([{
        'message': {'tool_calls': [
            {'id': 'c1', 'function': {'name': 'web_search',
                                      'arguments': json.dumps({'query': 'x'})}},
        ]},
    }])
    notes = research.research([{'role': 'user', 'content': 'x'}], provider, 'k',
                              {'web_search': {'enabled': True}})
    assert notes is not None
    assert '检索失败' in notes


def test_the_round_count_is_bounded(monkeypatch):
    monkeypatch.setattr(research.web_search, 'search',
                        lambda q, settings, timeout: [])
    provider = ScriptedResearchProvider([{
        'message': {'tool_calls': [
            {'id': 'c1', 'function': {'name': 'web_search',
                                      'arguments': json.dumps({'query': 'x'})}},
        ]},
    }])
    research.research([{'role': 'user', 'content': 'x'}], provider, 'k',
                      {'web_search': {'enabled': True}})
    assert provider.calls == research.MAX_ROUNDS
