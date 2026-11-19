"""AI credential and provider-test commands.

Keys are only ever written through the DPAPI secret store; they are never
echoed in a response, persisted in settings, or logged.
"""

import time

from service.ai.provider import OpenAICompatibleProvider, ProviderError
from service.protocol import ProtocolError
from service.secrets import (SecretsError, active_provider_id, load_key_for,
                             secret_store_for)

MAX_KEY_LENGTH = 4096


def _key(request, store):
    try:
        return load_key_for(store)
    except SecretsError as exc:
        raise ProtocolError(exc.code, exc.message, request['id']) from None


def save_key_for(store, key, provider_id=None):
    """Store one endpoint's key, falling back to the v11 single-key backend."""
    backend = secret_store_for(store)
    target = provider_id if provider_id is not None else active_provider_id(store)
    try:
        backend.save(key, target)
    except TypeError:
        # A v11 backend (or an injected fake) only knows the single-key form.
        backend.save(key)


def clear_key_for(store, provider_id=None):
    backend = secret_store_for(store)
    if provider_id is None:
        return backend.clear()
    try:
        return backend.clear(provider_id)
    except TypeError:
        return backend.clear()


def set_key(request, store, ctx):
    key = request['payload'].get('key')
    if type(key) is not str or not key.strip() or len(key) > MAX_KEY_LENGTH:
        raise ProtocolError('invalid_request', 'ai.set_key requires a non-empty key string.', request['id'])
    provider_id = request['payload'].get('provider_id')
    if provider_id is not None and (type(provider_id) is not str or not provider_id
                                    or len(provider_id) > 64):
        raise ProtocolError('invalid_request',
                            'provider_id must be a short non-empty string.', request['id'])
    try:
        save_key_for(store, key, provider_id)
    except SecretsError as exc:
        raise ProtocolError(exc.code, exc.message, request['id']) from None
    return 'result', {'saved': True, 'provider_id': provider_id or active_provider_id(store)}


def clear_key(request, store, ctx):
    provider_id = request['payload'].get('provider_id')
    if provider_id is not None and (type(provider_id) is not str or not provider_id
                                    or len(provider_id) > 64):
        raise ProtocolError('invalid_request',
                            'provider_id must be a short non-empty string.', request['id'])
    try:
        cleared = clear_key_for(store, provider_id)
    except SecretsError as exc:
        raise ProtocolError(exc.code, exc.message, request['id']) from None
    return 'result', {'cleared': bool(cleared)}


def test(request, store, ctx):
    key = _key(request, store)
    settings = store.settings.get('ai')
    if not isinstance(settings, dict):
        settings = {}
    transport = getattr(store, 'ai_transport', None)
    provider = OpenAICompatibleProvider(settings, transport=transport)
    started = time.monotonic()
    try:
        completion = provider.probe(key)
    except ProviderError as exc:
        raise ProtocolError(exc.code, 'Provider test failed (%s).' % exc.code,
                            request['id']) from None
    except Exception:
        raise ProtocolError('internal_error', 'Provider test failed.',
                            request['id']) from None
    return 'result', {
        'ok': True,
        'model': completion.model or settings.get('model') or '',
        'provider': settings.get('provider') or 'deepseek',
        'latency_ms': int((time.monotonic() - started) * 1000),
    }


COMMANDS = {'ai.set_key': set_key, 'ai.clear_key': clear_key, 'ai.test': test}
