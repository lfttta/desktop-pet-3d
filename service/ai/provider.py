"""OpenAI-compatible chat completions over urllib with SSE streaming.

A transport only opens the connection and exposes ``readline``/``read``/``close``;
tests inject a fake transport so no real network call is ever required. Errors
are normalized to ``ProviderError(code, message, retryable, status)`` with
timeouts separate from connection failures.
"""

from dataclasses import dataclass
import errno
import json
import logging
import socket
import ssl
import urllib.error
import urllib.request

from service.ai.budget import parse_usage
from service.jsonutil import dumps

MAX_LINE_BYTES = 256 * 1024
MAX_BODY_BYTES = 4 * 1024 * 1024
MAX_ERROR_MESSAGE_CHARS = 200


def sends_thinking_param(ai_settings):
    """Whether this endpoint should receive the `thinking` block at all.

    `auto` means "whatever the model does by default", which for an arbitrary
    OpenAI-compatible server means sending nothing: a stricter endpoint answers
    400 to unknown fields. DeepSeek's own host is the one place where `auto`
    still sends an explicit `disabled`, because that is what keeps a reasoning
    model from spending the whole budget thinking.
    """
    settings = ai_settings if isinstance(ai_settings, dict) else {}
    mode = str(settings.get('thinking') or 'auto')
    if mode in ('enabled', 'disabled'):
        return True
    return 'deepseek.com' in str(settings.get('base_url') or '').lower()


def thinking_payload(ai_settings, force_disable=False):
    """The thinking-related request fields, or {} when nothing should be sent."""
    settings = ai_settings if isinstance(ai_settings, dict) else {}
    if not sends_thinking_param(settings):
        return {}
    if force_disable:
        return {'thinking': {'type': 'disabled'}}
    mode = str(settings.get('thinking') or 'auto')
    if mode == 'enabled':
        effort = str(settings.get('reasoning_effort') or 'high')
        if effort not in ('low', 'high', 'max'):
            effort = 'high'
        return {'thinking': {'type': 'enabled'}, 'reasoning_effort': effort}
    if mode == 'disabled':
        return {'thinking': {'type': 'disabled'}}
    # `auto` on a DeepSeek host: explicit disable keeps a reasoning model from
    # burning the answer budget on hidden tokens.
    return {'thinking': {'type': 'disabled'}}


class ProviderError(Exception):
    def __init__(self, code, message, retryable=False, status=None):
        super().__init__(message)
        self.code = code
        self.message = message
        self.retryable = bool(retryable)
        self.status = status


class TransportError(Exception):
    """Raised by a transport; ``kind`` is timeout, connection or http."""

    def __init__(self, kind, message, status=None, body=b''):
        super().__init__(message)
        self.kind = kind
        self.message = message
        self.status = status
        self.body = body


@dataclass
class Completion:
    text: str
    usage: dict
    model: str = ''
    finish_reason: str = ''
    reasoning: str = ''


def _status_error(status, body=b'', error_cls=ProviderError):
    message = _error_message(body)
    if status == 402:
        return error_cls('payment_required',
                         message or 'Payment is required.', False, status)
    if status in (401, 403):
        return error_cls('auth_error', message or 'Authentication failed.',
                         False, status)
    if status == 404:
        return error_cls('model_not_found', message or 'Model not found.',
                         False, status)
    if status == 408:
        return error_cls('timeout', message or 'The provider timed out.',
                         True, status)
    if status == 429:
        return error_cls('rate_limited', message or 'Rate limited.', True, status)
    if 500 <= status <= 599:
        return error_cls('server_error',
                         message or 'The provider failed.', True, status)
    if 400 <= status <= 499:
        return error_cls('provider_rejected',
                         message or 'The provider rejected the request.',
                         False, status)
    return error_cls('provider_error', message or 'Provider error.', False, status)


def translate_transport_error(exc, error_cls=ProviderError):
    """把传输层错误归一化为 provider/embedding 共用的错误码。"""
    if exc.kind == 'timeout':
        return error_cls('timeout', 'The provider timed out.', True)
    if exc.kind == 'connection':
        return error_cls('connection_error',
                         'The provider could not be reached.', True)
    if exc.kind == 'http':
        return _status_error(exc.status, exc.body, error_cls)
    return error_cls('provider_error', 'Provider error.', False)


def read_response_body(response, error_cls=ProviderError, max_bytes=MAX_BODY_BYTES):
    """按块读取响应体；超时/断连/超限归一化为对应错误类。"""
    chunks = []
    total = 0
    while True:
        try:
            chunk = response.read(65536)
        except (socket.timeout, TimeoutError):
            raise error_cls('timeout', 'The provider timed out.', True) from None
        except OSError:
            raise error_cls('connection_error',
                            'The provider connection dropped.', True) from None
        if not chunk:
            break
        total += len(chunk)
        if total > max_bytes:
            raise error_cls('invalid_response',
                            'The provider reply was too large.', True)
        chunks.append(chunk)
    return b''.join(chunks)


def _error_message(body):
    if not body:
        return ''
    try:
        value = json.loads(body.decode('utf-8', errors='replace'))
    except (ValueError, UnicodeError):
        return ''
    if not isinstance(value, dict):
        return ''
    error = value.get('error')
    if isinstance(error, dict):
        text = error.get('message') or error.get('type') or ''
    else:
        text = error or value.get('message') or ''
    if not isinstance(text, str):
        return ''
    return text.strip()[:MAX_ERROR_MESSAGE_CHARS]


def _header(response, name):
    headers = getattr(response, 'headers', None)
    if headers is None:
        return ''
    try:
        value = headers.get(name)
        if value is None:
            value = headers.get(name.lower())
    except AttributeError:
        return ''
    return value if isinstance(value, str) else ''


_LOGGER = logging.getLogger(__name__)


class UrllibTransport:
    """Default transport; separates the connect deadline from the read one.

    ``verify_ssl`` is the endpoint's stored certificate policy. The default
    (True) passes no ``context`` to ``urlopen`` at all, so it uses exactly the
    same verifying default context this transport always did. Only an explicit
    False installs an unverified context, and that is logged at warning level:
    a silent downgrade is worse than a loud one.
    """

    def __init__(self, verify_ssl=True):
        # Settings validation has already made this a bool; the coercion here
        # covers an in-process caller that builds the transport from a raw dict.
        self.verify_ssl = bool(verify_ssl)
        self._warned_unverified = False

    def _context(self, url):
        """The SSL context for one request, or ``None`` for urllib's default."""
        if self.verify_ssl:
            return None
        if not str(url).lower().startswith('https'):
            # Plain http has no certificate to verify; nothing is weakened.
            return None
        if not self._warned_unverified:
            self._warned_unverified = True
            _LOGGER.warning('TLS certificate verification is disabled for %s '
                            '(endpoint verify_ssl=false).', url)
        context = ssl.create_default_context()
        context.check_hostname = False
        context.verify_mode = ssl.CERT_NONE
        return context

    def send(self, url, headers, body, connect_timeout, read_timeout):
        request = urllib.request.Request(url, data=body, headers=headers,
                                         method='POST')
        context = self._context(url)
        try:
            if context is None:
                response = urllib.request.urlopen(
                    request, timeout=max(0.001, float(connect_timeout)))
            else:
                response = urllib.request.urlopen(
                    request, timeout=max(0.001, float(connect_timeout)),
                    context=context)
        except urllib.error.HTTPError as exc:
            try:
                detail = exc.read(8192)
            except Exception:
                detail = b''
            raise TransportError('http', 'HTTP ' + str(exc.code), exc.code,
                                 detail) from None
        except urllib.error.URLError as exc:
            reason = exc.reason
            if isinstance(reason, (socket.timeout, TimeoutError)):
                raise TransportError('timeout', 'Connection timed out.') from None
            raise TransportError('connection', 'Connection failed.') from None
        except (socket.timeout, TimeoutError):
            raise TransportError('timeout', 'Connection timed out.') from None
        except OSError:
            raise TransportError('connection', 'Connection failed.') from None
        self._set_read_timeout(response, read_timeout)
        return response

    @staticmethod
    def _set_read_timeout(response, seconds):
        seconds = max(0.001, float(seconds))
        target = getattr(response, 'fp', None)
        raw = getattr(target, 'raw', None)
        sock = getattr(raw, '_sock', None)
        if sock is not None:
            try:
                sock.settimeout(seconds)
                return
            except OSError:
                pass
        sock = getattr(target, '_sock', None)
        if sock is not None:
            try:
                sock.settimeout(seconds)
            except OSError:
                pass


class OpenAICompatibleProvider:
    def __init__(self, ai_settings, transport=None):
        settings = ai_settings if isinstance(ai_settings, dict) else {}
        self.base_url = str(settings.get('base_url') or 'https://api.deepseek.com').rstrip('/')
        path = str(settings.get('chat_path') or '/v1/chat/completions')
        self.chat_path = path if path.startswith('/') else '/' + path
        self.model = str(settings.get('model') or 'deepseek-chat')
        self.temperature = float(settings.get('temperature', 0.8))
        self.max_tokens = int(settings.get('max_tokens', 800))
        self.connect_timeout = max(0.001, int(settings.get('connect_timeout_ms', 5000)) / 1000.0)
        self.request_timeout = max(0.001, int(settings.get('request_timeout_ms', 30000)) / 1000.0)
        # Only the transport this provider builds itself follows the endpoint's
        # TLS policy; an injected transport (tests, a shared fake) keeps its own.
        self.transport = transport or UrllibTransport(
            verify_ssl=settings.get('verify_ssl', True))
        # Kept for `_payload`: thinking is a per-request decision, not a per-call
        # argument, because the vision and web-search paths must be able to
        # force it off without rebuilding the provider.
        self.settings = settings

    def thinking_fields(self, force_disable=False):
        return thinking_payload(self.settings, force_disable=force_disable)

    @property
    def endpoint(self):
        return self.base_url + self.chat_path

    def _headers(self, key):
        return {
            'Authorization': 'Bearer ' + key,
            'Content-Type': 'application/json',
            'Accept': 'text/event-stream, application/json',
        }

    def _open(self, payload, key, cancel_event):
        if cancel_event is not None and cancel_event.is_set():
            raise ProviderError('cancelled', 'The request was cancelled.', False)
        if type(key) is not str or not key:
            raise ProviderError('missing_key', 'No API key is configured.', False)
        try:
            return self.transport.send(
                self.endpoint, self._headers(key), dumps(payload),
                connect_timeout=self.connect_timeout,
                read_timeout=self.request_timeout)
        except TransportError as exc:
            raise self._translate(exc) from None
        except (socket.timeout, TimeoutError):
            raise ProviderError('timeout', 'The provider timed out.', True) from None
        except OSError:
            raise ProviderError('connection_error',
                                'The provider could not be reached.', True) from None

    @staticmethod
    def _translate(exc):
        return translate_transport_error(exc, ProviderError)

    def _payload(self, messages, stream, max_tokens=None, tools=None,
                 force_thinking_off=False):
        payload = {
            'model': self.model,
            'messages': messages,
            'stream': stream,
            'temperature': self.temperature,
            'max_tokens': self.max_tokens if max_tokens is None else max_tokens,
        }
        if tools:
            payload['tools'] = tools
        payload.update(self.thinking_fields(force_disable=force_thinking_off))
        return payload

    def stream_chat(self, messages, key, on_delta=None, cancel_event=None,
                    on_usage=None, on_reasoning=None, tools=None,
                    force_thinking_off=False):
        response = self._open(self._payload(messages, True, tools=tools,
                                            force_thinking_off=force_thinking_off),
                              key, cancel_event)
        try:
            content_type = _header(response, 'Content-Type').lower()
            if 'application/json' in content_type and 'event-stream' not in content_type:
                completion = self._read_json(response)
                if completion.text and on_delta is not None:
                    on_delta(completion.text)
                if on_usage is not None and completion.usage.get('total_tokens'):
                    on_usage(completion.usage, completion.model)
                return completion
            return self._read_stream(response, on_delta, cancel_event,
                                     on_usage=on_usage, on_reasoning=on_reasoning)
        finally:
            close = getattr(response, 'close', None)
            if close is not None:
                try:
                    close()
                except Exception:
                    pass

    def probe(self, key):
        response = self._open(self._payload(
            [{'role': 'user', 'content': 'ping'}], False, max_tokens=1), key, None)
        try:
            content_type = _header(response, 'Content-Type').lower()
            if 'event-stream' in content_type:
                return self._read_stream(response, None, None)
            return self._read_json(response)
        finally:
            close = getattr(response, 'close', None)
            if close is not None:
                try:
                    close()
                except Exception:
                    pass

    def complete_with_tools(self, messages, key, tools, force_thinking_off=True,
                            temperature=None):
        """One non-streaming call that may return tool calls.

        The research planner needs the raw assistant message (with its
        `tool_calls`) rather than a Completion, so this returns the choice and
        message unparsed apart from the text.
        """
        payload = self._payload(messages, False, max_tokens=self.max_tokens,
                                tools=tools, force_thinking_off=force_thinking_off)
        if temperature is not None:
            payload['temperature'] = float(temperature)
        response = self._open(payload, key, None)
        try:
            body = self._read_body(response)
        finally:
            close = getattr(response, 'close', None)
            if close is not None:
                try:
                    close()
                except Exception:
                    pass
        try:
            value = json.loads(body.decode('utf-8'))
        except (ValueError, UnicodeDecodeError):
            raise ProviderError('invalid_response',
                                'The provider reply was not valid JSON.', True) from None
        if not isinstance(value, dict):
            raise ProviderError('invalid_response',
                                'The provider reply was not an object.', True)
        error = value.get('error')
        if isinstance(error, dict):
            message = error.get('message') or error.get('type') or 'Provider error.'
            raise ProviderError('provider_error',
                                str(message)[:MAX_ERROR_MESSAGE_CHARS], False)
        choices = value.get('choices')
        if not isinstance(choices, list) or not choices or not isinstance(choices[0], dict):
            raise ProviderError('invalid_response',
                                'The provider reply has no choices.', True)
        message = choices[0].get('message')
        message = dict(message) if isinstance(message, dict) else {}
        content = message.get('content')
        message['content'] = content if isinstance(content, str) else ''
        return {
            'message': message,
            'text': message['content'],
            'usage': parse_usage(value.get('usage')),
            'model': str(value.get('model') or self.model),
            'finish_reason': str(choices[0].get('finish_reason') or ''),
        }

    def _read_stream(self, response, on_delta, cancel_event, on_usage=None,
                     on_reasoning=None):
        pieces = []
        reasoning_pieces = []
        usage = {}
        model = ''
        finish_reason = ''
        while True:
            if cancel_event is not None and cancel_event.is_set():
                raise ProviderError('cancelled', 'The request was cancelled.', False)
            try:
                line = response.readline(MAX_LINE_BYTES + 1)
            except (socket.timeout, TimeoutError):
                raise ProviderError('timeout', 'The provider timed out.', True) from None
            except OSError as exc:
                if getattr(exc, 'errno', None) == errno.ETIMEDOUT:
                    raise ProviderError('timeout', 'The provider timed out.', True) from None
                raise ProviderError('connection_error',
                                    'The provider connection dropped.', True) from None
            if not line:
                break
            if len(line) > MAX_LINE_BYTES:
                raise ProviderError('invalid_response',
                                    'The provider sent an oversized stream line.', True)
            try:
                text = line.decode('utf-8').strip()
            except UnicodeDecodeError:
                raise ProviderError('invalid_response',
                                    'The provider stream was not valid UTF-8.', True) from None
            if not text or text.startswith(':'):
                continue
            if not text.startswith('data:'):
                continue
            data = text[5:].strip()
            if data == '[DONE]':
                break
            try:
                chunk = json.loads(data)
            except ValueError:
                raise ProviderError('invalid_response',
                                    'The provider sent a malformed stream chunk.', True) from None
            if not isinstance(chunk, dict):
                continue
            error = chunk.get('error')
            if isinstance(error, dict):
                message = error.get('message')
                raise ProviderError('provider_error',
                                    str(message or 'Provider error.')[:MAX_ERROR_MESSAGE_CHARS],
                                    False)
            model = str(chunk.get('model') or model)
            if isinstance(chunk.get('usage'), dict):
                usage = chunk['usage']
                if on_usage is not None:
                    normalized = parse_usage(usage)
                    if normalized.get('total_tokens'):
                        on_usage(normalized, model)
            choices = chunk.get('choices')
            if isinstance(choices, list) and choices and isinstance(choices[0], dict):
                finish_reason = str(choices[0].get('finish_reason') or finish_reason)
                delta = choices[0].get('delta')
                if isinstance(delta, dict):
                    # `reasoning_content` is DeepSeek's and Zhipu's field for the
                    # visible chain of thought; `reasoning` is what OpenRouter
                    # and several gateways call the same thing.
                    thought = delta.get('reasoning_content') or delta.get('reasoning')
                    if isinstance(thought, str) and thought:
                        reasoning_pieces.append(thought)
                        if on_reasoning is not None:
                            on_reasoning(thought)
                    piece = delta.get('content')
                    if isinstance(piece, str) and piece:
                        pieces.append(piece)
                        if on_delta is not None:
                            on_delta(piece)
        if not pieces and not usage:
            # A reasoning-only reply (finish_reason=length) is still a reply;
            # reporting it as "no content" hid the token exhaustion behind a
            # generic retryable error.
            if not reasoning_pieces:
                raise ProviderError('invalid_response',
                                    'The provider returned no content.', True)
        return Completion(''.join(pieces), parse_usage(usage), model, finish_reason,
                          ''.join(reasoning_pieces))

    def _read_json(self, response):
        body = self._read_body(response)
        try:
            value = json.loads(body.decode('utf-8'))
        except (ValueError, UnicodeDecodeError):
            raise ProviderError('invalid_response',
                                'The provider reply was not valid JSON.', True) from None
        if not isinstance(value, dict):
            raise ProviderError('invalid_response',
                                'The provider reply was not an object.', True)
        error = value.get('error')
        if isinstance(error, dict):
            message = error.get('message') or error.get('type') or 'Provider error.'
            raise ProviderError('provider_error',
                                str(message)[:MAX_ERROR_MESSAGE_CHARS], False)
        choices = value.get('choices')
        if not isinstance(choices, list) or not choices or not isinstance(choices[0], dict):
            raise ProviderError('invalid_response',
                                'The provider reply has no choices.', True)
        message = choices[0].get('message')
        content = message.get('content') if isinstance(message, dict) else ''
        if not isinstance(content, str):
            raise ProviderError('invalid_response',
                                'The provider reply has no text.', True)
        return Completion(content, parse_usage(value.get('usage')),
                          str(value.get('model') or self.model),
                          str(choices[0].get('finish_reason') or ''))

    @staticmethod
    def _read_body(response):
        return read_response_body(response, ProviderError, MAX_BODY_BYTES)
