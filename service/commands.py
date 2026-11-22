"""Single dispatch registry for service commands.

Every command is a handler(request, store, ctx) returning (event, payload) or
None when the handler already emitted its own frames through ctx. Adding a
feature means registering its commands here and publishing a capability; the
transport loop and error envelopes stay unchanged.
"""

from service import PROTOCOL_VERSION, SERVICE_VERSION, vision
from service.feature_gate import enabled_modules
from service.features import (ai, autonomy, capabilities, chat, desktop, diag, expression,
                              growth, island, memory, state, timers, usage, voice)
from service.persona import public_catalog
from service.protocol import ProtocolError
from service.settings import ValidationError


RESERVED_COMMANDS = frozenset()
RESERVED_PREFIXES = (
    'voice', 'tts', 'action', 'personality',
    'memory', 'memory.fuzzy', 'memory.index', 'user',
)


class _NullLog:
    def record(self, level, module, code, message=''):
        pass

    def tail(self, limit=0):
        return []


class _NullContext:
    store = None
    database = None
    log = _NullLog()

    def emit(self, event, payload):
        raise RuntimeError('event emission requires a transport context')

    def post(self, event, payload):
        raise RuntimeError('event emission requires a transport context')

    def register_tick(self, hook):
        raise RuntimeError('tick registration requires a runtime context')


def _hello(request, store, ctx):
    payload = request['payload']
    if type(payload.get('protocol_version')) is not int:
        raise ProtocolError('invalid_request', 'hello requires integer protocol_version.', request['id'])
    if payload['protocol_version'] != PROTOCOL_VERSION:
        raise ProtocolError('unsupported_version', 'Only protocol version 1 is supported.', request['id'])
    return 'ready', {
        'protocol_version': PROTOCOL_VERSION,
        'service_version': SERVICE_VERSION,
        'settings': store.settings,
        'warnings': store.warnings,
        'features': _advertised_capabilities(store),
        'personas': public_catalog(),
    }


def _settings_get(request, store, ctx):
    return 'result', {'settings': store.settings}


def _settings_update(request, store, ctx):
    try:
        saved = store.update(request['payload'])
    except ValidationError as exc:
        raise ProtocolError('invalid_settings', str(exc), request['id']) from None
    except OSError:
        raise ProtocolError('save_failed', 'Settings were not saved; last successful values retained.',
                            request['id']) from None
    # The capability table travels with every saved document, not only with the
    # handshake: switching a module off is exactly the moment the table changes,
    # and a client that only refreshed on `hello` would keep polling a command
    # that now answers `feature_disabled` forever. The table is derived, never
    # stored — no secret and nothing to persist.
    return 'result', {'settings': saved,
                      'features': _advertised_capabilities(store)}


def _shutdown(request, store, ctx):
    return 'result', {}


def _not_available(request, store, ctx):
    raise ProtocolError('not_available', 'This feature is reserved for a later stage.', request['id'])


HANDLERS = {
    'hello': _hello,
    'settings.get': _settings_get,
    'settings.update': _settings_update,
    'shutdown': _shutdown,
    **chat.COMMANDS,
    **memory.COMMANDS,
    **state.COMMANDS,
    **autonomy.COMMANDS,
    **ai.COMMANDS,
    **expression.COMMANDS,
    **growth.COMMANDS,
    **timers.COMMANDS,
    **usage.COMMANDS,
    **diag.COMMANDS,
    **desktop.COMMANDS,
    **voice.COMMANDS,
    **vision.COMMANDS,
    **island.COMMANDS,
}


def _is_reserved(command):
    if command in RESERVED_COMMANDS:
        return True
    return any(command == prefix or command.startswith(prefix + '.')
               for prefix in RESERVED_PREFIXES)


#: Commands whose module id is not the command's first segment. Everything else
#: is matched by prefix, which is enough because every feature registers its
#: commands under its own name except for these.
#:
#: `ai.*` commands manage the provider configuration every chat depends on, so
#: they belong to no switchable module: turning "chat" off must not lock the user
#: out of editing the key they will need when they turn it back on.
_COMMAND_MODULES = {
    'tts.synthesize': 'voice',
    'vision.analyze': 'vision',
    'timer.set': 'timers', 'timer.list': 'timers', 'timer.cancel': 'timers',
    'personality.lock': 'growth',
}
#: Prefixes that are never gated by a module switch.
_UNGATED_PREFIXES = ('ai.', 'settings.', 'persona.')
#: Dotless commands that are never gated. Without this they would be read as
#: "the `hello` module", and switching every module off would also refuse
#: `hello` and `shutdown` — the transport could no longer start or stop.
_UNGATED_COMMANDS = frozenset({'hello', 'shutdown'})


def module_for(command):
    """The feature module that owns one command, or ``None``.

    Used by the dispatch gate: a switched-off module must not answer even though
    its handler is still in the table. The table is static — rebuilding it from a
    settings document at import time would make the service unstartable with a
    broken config — so the check happens per request instead.
    """
    if not isinstance(command, str) or not command:
        return None
    if command in _UNGATED_COMMANDS:
        return None
    if command in _COMMAND_MODULES:
        return _COMMAND_MODULES[command]
    if command.startswith(_UNGATED_PREFIXES):
        return None
    head = command.split('.', 1)[0]
    return head or None


def _enabled_modules(store):
    """The module ids the user left switched on, or ``None`` when unconstrained."""
    return enabled_modules(store)


def _advertised_capabilities(store):
    """The capability table, with switched-off modules marked unavailable.

    They stay listed rather than disappearing: the app renders "switched off in
    settings" differently from "not supported here", and a vanished entry cannot
    tell the user which of those it is.
    """
    table = capabilities()
    enabled = _enabled_modules(store)
    if enabled is None:
        return table
    for name, entry in table.items():
        if name not in enabled:
            table[name] = {'available': False,
                           'reason': '在设置里已关闭该功能。',
                           'commands': entry.get('commands', [])}
    return table


def dispatch(request, store, ctx=None):
    context = _NullContext() if ctx is None else ctx
    command = request['type']
    handler = HANDLERS.get(command)
    if handler is not None:
        # A switched-off module stops answering. `module_for` already exempts the
        # transport commands and the settings/persona editors, so a user can
        # always switch a module back on.
        module = module_for(command)
        enabled = _enabled_modules(store)
        if enabled is not None and module is not None and module not in enabled:
            raise ProtocolError(
                'feature_disabled',
                'The %s feature is switched off in settings.' % module,
                request['id'])
        return handler(request, store, context)
    # Reserved-but-unimplemented commands answer "not available" regardless of
    # feature switches: they were never wired to a module, so a module gate has
    # nothing to say about them.
    if _is_reserved(command):
        return _not_available(request, store, context)
    raise ProtocolError('unknown_command', 'Unknown command.', request['id'])
