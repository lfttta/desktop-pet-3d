"""Keyless web search plus page reading, with engine adapters and pure parsers.

A DeepSeek-style OpenAI-compatible endpoint has no browsing of its own, so the
orchestrator first asks the model (with tools, thinking disabled) whether the
question needs fresh information, runs the search here, and then feeds the
notes into the real answer.

Engines:
* ``baidu`` and ``duckduckgo`` need no key and scrape the public results page.
  Either one may answer with a captcha challenge; that is reported honestly and
  never bypassed, and the two back each other up so one being blocked does not
  disable search.
* ``bocha`` and ``tavily`` are keyed APIs and are the stable choice.

Standard library only (urllib + re + html), matching the rest of ``service``.
"""

import html as _html
import json
import re
import urllib.error
import urllib.parse
import urllib.request

ENGINE_LABELS = {
    'baidu': '百度',
    'duckduckgo': 'DuckDuckGo',
    'bocha': '博查',
    'tavily': 'Tavily',
}
KEYLESS_ENGINES = ('baidu', 'duckduckgo')
# Either keyless engine may demand a captcha; the other is tried once before the
# search is reported as unavailable.
FREE_FALLBACK = {'baidu': 'duckduckgo', 'duckduckgo': 'baidu'}
_CAPTCHA_HINT = '，请稍后再试；需要稳定联网可改用博查或 Tavily'
MAX_PAGE_BYTES = 2 * 1024 * 1024
MAX_SNIPPET_CHARS = 600
MAX_PAGE_TEXT_CHARS = 5000
_HTML_ACCEPT = 'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8'
# A browser-shaped UA is required by the keyless engines; they reject urllib's.
_USER_AGENT = ('Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
               '(KHTML, like Gecko) Chrome/124.0 Safari/537.36')


class WebSearchError(Exception):
    """A search failure whose message is safe to show the user."""


class SearchResult:
    __slots__ = ('title', 'url', 'snippet')

    def __init__(self, title, url, snippet=''):
        self.title = title
        self.url = url
        self.snippet = snippet

    def as_dict(self):
        return {'title': self.title, 'url': self.url, 'snippet': self.snippet}


def _headers(extra=None):
    base = {
        'User-Agent': _USER_AGENT,
        'Accept': _HTML_ACCEPT,
        'Accept-Language': 'zh-CN,zh;q=0.9,en;q=0.8',
    }
    if extra:
        base.update(extra)
    return base


def _clean_text(fragment):
    """Strip tags and entities; collapse whitespace."""
    fragment = re.sub(r'<(script|style|noscript|svg)\b.*?</\1\s*>', ' ', fragment,
                      flags=re.S | re.I)
    fragment = re.sub(r'<[^>]+>', ' ', fragment)
    return ' '.join(_html.unescape(fragment).split())


def _http_get(url, timeout, accept=_HTML_ACCEPT):
    request = urllib.request.Request(url, headers=_headers({'Accept': accept}),
                                     method='GET')
    try:
        with urllib.request.urlopen(request, timeout=timeout) as response:
            raw = response.read(MAX_PAGE_BYTES)
            charset = response.headers.get_content_charset() or ''
            content_type = response.headers.get('Content-Type', '')
    except urllib.error.HTTPError as exc:
        raise WebSearchError('HTTP %s' % exc.code) from exc
    except (urllib.error.URLError, OSError) as exc:
        raise WebSearchError('网络连接失败：%s' % getattr(exc, 'reason', exc)) from exc
    if not charset:
        match = re.search(rb'<meta[^>]+charset=["\']?([\w-]+)', raw[:4096], re.I)
        charset = match.group(1).decode('ascii', 'ignore') if match else 'utf-8'
    try:
        text = raw.decode(charset, 'replace')
    except LookupError:
        text = raw.decode('utf-8', 'replace')
    return text, content_type


def _http_post_json(url, payload, headers, timeout):
    body = json.dumps(payload, ensure_ascii=False).encode('utf-8')
    request = urllib.request.Request(
        url, data=body,
        headers=_headers({'Content-Type': 'application/json',
                          'Accept': 'application/json', **headers}),
        method='POST')
    try:
        with urllib.request.urlopen(request, timeout=timeout) as response:
            return json.loads(response.read(MAX_PAGE_BYTES).decode('utf-8', 'replace'))
    except urllib.error.HTTPError as exc:
        detail = exc.read(1024).decode('utf-8', 'replace')
        if exc.code in (401, 403):
            raise WebSearchError('搜索 API Key 无效或无权限（HTTP %s）' % exc.code) from exc
        raise WebSearchError('HTTP %s：%s' % (exc.code, ' '.join(detail.split())[:200])) from exc
    except (urllib.error.URLError, OSError) as exc:
        raise WebSearchError('网络连接失败：%s' % getattr(exc, 'reason', exc)) from exc
    except ValueError as exc:
        raise WebSearchError('搜索服务返回了无效 JSON') from exc


# --- parsers -----------------------------------------------------------------
#
# Pure functions over the engine's HTML so the extraction rules can be tested
# without touching the network.

def parse_duckduckgo_html(page, limit):
    """Extract results from html.duckduckgo.com."""
    results = []
    for chunk in re.split(r'<div class="result results_links', page)[1:]:
        if 'result--ad' in chunk[:300]:
            continue
        match = re.search(r'class="result__a"[^>]*href="([^"]+)"[^>]*>(.*?)</a>',
                          chunk, re.S)
        if not match:
            continue
        href = _html.unescape(match.group(1))
        if href.startswith('//'):
            href = 'https:' + href
        # DuckDuckGo wraps links in a redirector; the real target is in `uddg`.
        target = urllib.parse.parse_qs(
            urllib.parse.urlparse(href).query).get('uddg', [href])[0]
        if 'duckduckgo.com/y.js' in target:
            continue
        snippet = re.search(r'class="result__snippet"[^>]*>(.*?)</a>', chunk, re.S)
        results.append(SearchResult(
            _clean_text(match.group(2)), target,
            _clean_text(snippet.group(1)) if snippet else ''))
        if len(results) >= limit:
            break
    return results


def parse_baidu_html(page, limit):
    """Extract results from www.baidu.com/s. Ads and Baidu's own links are dropped."""
    results = []
    seen = set()
    for chunk in re.split(r'(?=<div[^>]*class="result(?:-op)? c-container)', page)[1:]:
        url_match = re.search(r'\bmu="([^"]*)"', chunk[:2000])
        title_match = re.search(r'<h3[^>]*>(.*?)</h3>', chunk, re.S)
        if not url_match or not title_match:
            continue
        url = _html.unescape(url_match.group(1)).strip()
        host = urllib.parse.urlparse(url).netloc
        if (not url.startswith('http') or 'nourl' in url or url in seen
                or (host.endswith('baidu.com') and ('/s?' in url or 'recommend' in host))):
            continue
        title = _clean_text(title_match.group(1))
        snippet = _clean_text(chunk[title_match.end():title_match.end() + 8000])
        snippet = re.split(r'"\}|"clamp"|\{"', snippet)[0].strip()[:300]
        if not title:
            continue
        seen.add(url)
        results.append(SearchResult(title, url, snippet))
        if len(results) >= limit:
            break
    return results


def html_to_text(page):
    """Rough article extraction: drop chrome, turn blocks into line breaks."""
    title_match = re.search(r'<title[^>]*>(.*?)</title>', page, re.S | re.I)
    body = re.sub(r'<(script|style|noscript|svg|nav|footer|header|form|iframe)\b.*?</\1\s*>',
                  ' ', page, flags=re.S | re.I)
    body = re.sub(r'<!--.*?-->', ' ', body, flags=re.S)
    body = re.sub(r'<(br|/p|/div|/li|/h[1-6]|/tr|/section|/article)\b[^>]*>', '\n',
                  body, flags=re.I)
    body = _html.unescape(re.sub(r'<[^>]+>', ' ', body))
    lines = [' '.join(line.split()) for line in body.splitlines()]
    text = '\n'.join(line for line in lines if len(line) > 1)
    title = _clean_text(title_match.group(1)) if title_match else ''
    return ('标题：%s\n' % title if title else '') + text


# --- engines -----------------------------------------------------------------

def _engine_search(engine, query, limit, settings, timeout):
    if engine == 'baidu':
        page, _ = _http_get('https://www.baidu.com/s?ie=utf-8&wd='
                            + urllib.parse.quote(query), timeout)
        if 'wappass.baidu.com' in page[:5000] or '百度安全验证' in page[:5000]:
            raise WebSearchError('百度要求人机验证' + _CAPTCHA_HINT)
        return parse_baidu_html(page, limit)
    if engine == 'duckduckgo':
        page, _ = _http_get('https://html.duckduckgo.com/html/?q='
                            + urllib.parse.quote(query), timeout)
        if 'anomaly-modal' in page or 'bots use DuckDuckGo too' in page:
            raise WebSearchError('DuckDuckGo 要求人机验证' + _CAPTCHA_HINT)
        return parse_duckduckgo_html(page, limit)
    key = str(settings.get(engine + '_key') or '').strip()
    if not key:
        raise WebSearchError('%s 未配置 API Key' % ENGINE_LABELS.get(engine, engine))
    if engine == 'bocha':
        data = _http_post_json(
            'https://api.bochaai.com/v1/web-search',
            {'query': query, 'summary': True, 'count': limit, 'freshness': 'noLimit'},
            {'Authorization': 'Bearer ' + key}, timeout)
        pages = (((data or {}).get('data') or {}).get('webPages') or {}).get('value') or []
        return [SearchResult(str(p.get('name', '')), str(p.get('url', '')),
                             str(p.get('summary') or p.get('snippet') or '')[:MAX_SNIPPET_CHARS])
                for p in pages[:limit] if isinstance(p, dict)]
    data = _http_post_json(
        'https://api.tavily.com/search',
        {'query': query, 'max_results': limit, 'search_depth': 'basic'},
        {'Authorization': 'Bearer ' + key}, timeout)
    return [SearchResult(str(item.get('title', '')), str(item.get('url', '')),
                         str(item.get('content', ''))[:MAX_SNIPPET_CHARS])
            for item in (data or {}).get('results', [])[:limit] if isinstance(item, dict)]


def search(query, settings, timeout=15.0):
    """Return up to `max_results` results; keyless engines fall back to each other."""
    query = ' '.join(str(query or '').split())
    if not query:
        raise WebSearchError('搜索词为空')
    settings = settings if isinstance(settings, dict) else {}
    engine = str(settings.get('engine') or 'baidu')
    try:
        limit = max(1, min(10, int(settings.get('max_results') or 5)))
    except (TypeError, ValueError):
        limit = 5
    if engine not in FREE_FALLBACK:
        return _engine_search(engine, query, limit, settings, timeout)
    try:
        return _engine_search(engine, query, limit, settings, timeout)
    except WebSearchError as first:
        try:
            return _engine_search(FREE_FALLBACK[engine], query, limit, settings, timeout)
        except WebSearchError as second:
            raise WebSearchError('%s；备用引擎也失败：%s' % (first, second)) from second


def fetch_page_text(url, timeout=15.0, max_chars=MAX_PAGE_TEXT_CHARS):
    """Read one page's text, truncated. Only http/https is accepted."""
    url = str(url or '').strip()
    if urllib.parse.urlparse(url).scheme not in ('http', 'https'):
        raise WebSearchError('只支持 http/https 网址')
    page, content_type = _http_get(url, timeout)
    if content_type and 'html' not in content_type and 'text' not in content_type:
        raise WebSearchError('不支持的网页类型：%s' % content_type.split(';')[0])
    text = html_to_text(page) if '<' in page[:2000] else page
    return text[:max_chars] + ('…（已截断）' if len(text) > max_chars else '')


def format_results(query, results):
    """Render results as the note block the answer model reads."""
    if not results:
        return '搜索「%s」没有找到结果。' % query
    lines = ['搜索「%s」的结果：' % query]
    for index, item in enumerate(results, 1):
        lines.append('[%d] %s\n链接：%s\n摘要：%s'
                     % (index, item.title, item.url, item.snippet or '（无）'))
    return '\n\n'.join(lines)
