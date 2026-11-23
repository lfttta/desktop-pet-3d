"""Validated settings and durable, atomic, single-writer JSON persistence."""

from copy import deepcopy
from datetime import datetime, timezone
import os
from pathlib import Path
import re
import shutil
import tempfile
import time
import uuid

from service.jsonutil import MAX_FRAME_BYTES, dumps, loads
from service.character_catalog import ALLOWED_CHARACTER_IDS
from service.persona import ALLOWED_PERSONA_IDS, DEFAULT_PERSONA_ID

SCHEMA_VERSION = 17
DEFAULTS_V1 = {
    'schema_version': 1, 'character_id': 'godette', 'scale': 1.0,
    'screen_id': '', 'user_name': '你',
    'placement': {'x': 1.0, 'y': 1.0, 'edge_x': 1, 'edge_y': 1},
}
DEFAULTS_V2 = {
    'schema_version': 2, 'character_id': 'godette',
    'persona_id': DEFAULT_PERSONA_ID, 'scale': 1.0,
    'screen_id': '', 'user_name': '你',
    'placement': {'x': 1.0, 'y': 1.0, 'edge_x': 1, 'edge_y': 1},
}
AI_EMBEDDING_DEFAULTS = {
    'enabled': False,
    'model': '',
    'dimensions': 0,
}
# One API endpoint. The user can keep several and switch the active one; only
# the active endpoint's fields are projected onto the flat `ai.*` keys below, so
# every existing consumer keeps reading `settings['ai']` unchanged.
AI_PROVIDER_DEFAULTS = {
    'name': 'deepseek',
    'base_url': 'https://api.deepseek.com',
    'chat_path': '/v1/chat/completions',
    'model': 'deepseek-chat',
    'temperature': 0.8,
    'max_tokens': 800,
    'connect_timeout_ms': 5000,
    'request_timeout_ms': 30000,
    'max_retries': 1,
    # Endpoint-level TLS policy. Turning it off is an explicit opt-out for a
    # self-signed local server; `service/ai/provider.py` builds an unverified
    # context from it and logs every connection it weakens, never silently.
    'verify_ssl': True,
    'currency': 'USD',
    'input_price_per_million': 0.0,
    'output_price_per_million': 0.0,
    # An empty vision model reuses `model`. `deepseek-chat` was measured to
    # accept `image_url` parts (the server routes it to deepseek-flash), so it
    # is a working default rather than a placeholder.
    'vision_model': '',
    # `auto` sends no thinking parameter at all; `enabled` sends the thinking
    # block plus `reasoning_effort`; `disabled` sends the disabling block.
    'thinking': 'auto',
    'reasoning_effort': 'high',
    'embedding': deepcopy(AI_EMBEDDING_DEFAULTS),
}
DEFAULT_PROVIDER_ID = 'default'
THINKING_MODES = ('auto', 'enabled', 'disabled')
REASONING_EFFORT_MODES = ('low', 'high', 'max')
# Keyless engines scrape the public results page; they are tried in the
# web_search module's FREE_FALLBACK order because any one of them can demand a
# captcha or be unreachable. The default is `bing`, not `baidu`: 2026-11 live
# probes on the dev machine had baidu answer with a wappass captcha every time
# while cn.bing.com returned clean results (so360 also worked, duckduckgo
# timed out at the TCP layer).
WEB_SEARCH_ENGINES = ('baidu', 'bing', 'so360', 'duckduckgo', 'bocha', 'tavily')
KEYLESS_SEARCH_ENGINES = ('baidu', 'bing', 'so360', 'duckduckgo')
WEB_SEARCH_DEFAULTS = {
    'enabled': False,
    'engine': 'bing',
    'max_results': 5,
    'fetch_pages': False,
}
# Per-endpoint keys. `provider` is the flat projection of the entry's `name`.
AI_PROVIDER_KEYS = frozenset(AI_PROVIDER_DEFAULTS) - {'embedding'}
FLAT_PROVIDER_KEYS = frozenset(AI_PROVIDER_DEFAULTS) - {'name', 'embedding'} | {'provider'}
AI_SHARED_DEFAULTS = {
    'daily_token_budget': 120000,
    'monthly_cost_budget': 15.0,
    'active': DEFAULT_PROVIDER_ID,
    'web_search': deepcopy(WEB_SEARCH_DEFAULTS),
}
AI_DEFAULTS = {
    # Flat projection of the active endpoint; rebuilt by _normalize_ai on every
    # validated document, so it can never drift from `providers`.
    'provider': AI_PROVIDER_DEFAULTS['name'],
    'base_url': AI_PROVIDER_DEFAULTS['base_url'],
    'chat_path': AI_PROVIDER_DEFAULTS['chat_path'],
    'model': AI_PROVIDER_DEFAULTS['model'],
    'temperature': AI_PROVIDER_DEFAULTS['temperature'],
    'max_tokens': AI_PROVIDER_DEFAULTS['max_tokens'],
    'connect_timeout_ms': AI_PROVIDER_DEFAULTS['connect_timeout_ms'],
    'request_timeout_ms': AI_PROVIDER_DEFAULTS['request_timeout_ms'],
    'max_retries': AI_PROVIDER_DEFAULTS['max_retries'],
    'verify_ssl': AI_PROVIDER_DEFAULTS['verify_ssl'],
    'currency': AI_PROVIDER_DEFAULTS['currency'],
    'input_price_per_million': AI_PROVIDER_DEFAULTS['input_price_per_million'],
    'output_price_per_million': AI_PROVIDER_DEFAULTS['output_price_per_million'],
    'vision_model': AI_PROVIDER_DEFAULTS['vision_model'],
    'thinking': AI_PROVIDER_DEFAULTS['thinking'],
    'reasoning_effort': AI_PROVIDER_DEFAULTS['reasoning_effort'],
    'embedding': deepcopy(AI_EMBEDDING_DEFAULTS),
    'daily_token_budget': AI_SHARED_DEFAULTS['daily_token_budget'],
    'monthly_cost_budget': AI_SHARED_DEFAULTS['monthly_cost_budget'],
    'active': AI_SHARED_DEFAULTS['active'],
    'providers': {DEFAULT_PROVIDER_ID: deepcopy(AI_PROVIDER_DEFAULTS)},
    'web_search': deepcopy(WEB_SEARCH_DEFAULTS),
}
MEMORY_COMPACTION_DEFAULTS = {
    'enabled': False,
    'model_compress': False,
    'daily_limit': 20,
    'min_age_days': 7,
    'max_per_run': 10,
    'protect_importance': 0.8,
}
MEMORY_ARCHIVE_DEFAULTS = {
    'enabled': True,
    'topic_stale_days': 14,
}
MEMORY_DEFAULTS = {
    'enabled': True,
    'auto_capture': False,
    'max_injected': 5,
    'max_entry_chars': 500,
    'compaction': deepcopy(MEMORY_COMPACTION_DEFAULTS),
    'archive': deepcopy(MEMORY_ARCHIVE_DEFAULTS),
}
STYLE_DEFAULTS = {
    'casualness': 0.5,
    'warmth': 0.5,
    'directness': 0.5,
    'playfulness': 0.5,
    'sentence_length': 0.5,
    'emoji_frequency': 0.5,
}
# The speaking tone is a persona-level choice; app/scripts/ui/settings_window.gd
# mirrors this list and only sends the key to a schema v9 or newer service.
EXPRESSION_TONES = ('godette', 'sharp', 'clingy', 'tool', 'custom')
EXPRESSION_DEFAULTS = {
    'enabled': True,
    'phrases_enabled': True,
    'tone': 'godette',
    'style': deepcopy(STYLE_DEFAULTS),
}
AUTONOMY_DEFAULTS = {
    'enabled': False,
    'quiet_start': '23:00',
    'quiet_end': '08:00',
    'min_seconds_between': 1800,
    'max_per_hour': 2,
    'manual_quiet_until': '',
    'cloud_enabled': True,
    'default_quiet_minutes': 30,
}
# `walk_enabled` off removes the walk branch from the behaviour roll;
# user-triggered actions do not go through it.
BEHAVIOR_DEFAULTS = {
    'enabled': True,
    'walk_enabled': True,
}
PERFORMANCE_DEFAULTS = {
    'idle_fps': 30,
    'drag_fps': 60,
    'hidden_fps': 5,
}
DESKTOP_DEFAULTS = {
    'enabled': True,
    'poll_seconds': 3,
    'idle_after_seconds': 300,
    'fullscreen_policy': 'silent',
    'dnd_policy': 'silent',
    'work_focus_policy': 'minimal',
    'idle_policy': 'gentle',
}
# Screenshot vision. Kept here (not in service/vision.py) so this module
# stays free of the AI stack; vision.py imports these values.
VISION_DEFAULTS = {
    'enabled': False,
    'model': '',
    'max_dimension': 1280,
    'proactive_interval_seconds': 1800,
    # Proactive-capture policy. There is no window blacklist: the desktop
    # monitor never reads window titles or process names, so the gate is
    # time/frequency based (see service/vision_gate.py).
    'min_seconds_between': 300,
    'max_per_day': 12,
    'change_threshold': 0.02,
    'quiet_start': '23:00',
    'quiet_end': '08:00',
}
PRIVACY_DEFAULTS = {
    'log_prompts': False,
}
# Which feature modules are switched on. This is a *module existence* switch, not
# a behaviour preference: a disabled module stops advertising its commands and
# stops answering them, so the app can hide the surfaces it owns. The per-feature
# `enabled` keys inside each group stay separate on purpose — "the weather exists"
# and "the weather may bubble on its own" are different questions, and merging
# them was the one thing the reference implementation got confusing enough to
# document twice.
#
# Every module ships on except the ones that cost money or read the screen.
FEATURE_IDS = ('chat', 'memory', 'state', 'expression', 'growth', 'timers',
               'usage', 'diag', 'desktop', 'voice', 'vision', 'island',
               'autonomy')
FEATURES_DEFAULTS = {
    # Every module ships on. Each one already carries its own `enabled` switch
    # for its *behaviour* — vision.enabled, autonomy.enabled, voice.enabled — so
    # this list is only "may this module answer at all". Defaulting any of them
    # off would make a fresh install silently lose a capability it documents.
    'enabled': list(FEATURE_IDS),
}
# Balance and service status. Kept in its own group rather than inside `island`
# because the refresh policy and the tier wording are about the account, not about
# the capsule: the same numbers drive the balance bubble, the card and the capsule.
#
# `refresh_minutes` 0 means "only when asked", which is the default: polling a
# paid endpoint in the background without being told to is not something a fresh
# install should do.
#
# `tier_hint_color` tints the peak/off-peak hint in a bubble: red on peak, green
# off-peak, which is what makes the discount window readable at a glance.
BALANCE_TIER_MODES = ('default', 'liangwen', 'custom')
BALANCE_DEFAULTS = {
    'refresh_minutes': 0,
    'tier_labels_mode': 'default',
    'tier_label_peak': '',
    'tier_label_idle': '',
    'tier_color_enabled': True,
}
BALANCE_REFRESH_RANGE = (0, 1440)
BALANCE_TIER_TEXT_MAX = 12
# The dynamic island's own controls. Position stays in the app's `island.json`
# because it is screen geometry, not a preference; everything else a user can
# switch lives here so one settings document describes the whole app.
#
# `info_mode` picks the primary segment:
#   time         the clock, fixed width so digits never push neighbours
#   balance      the provider account balance
#   balance_tier DeepSeek's peak/off-peak pricing window, computed locally
#   custom       a short piece of text the user typed
#
# `click_action` picks what a single click does:
#   expand       open the card (default; the card offers functions explicitly)
#   toggle_pet   show or hide the pet, the pre-island behaviour
#
# `edge_dock` lets a release near a screen edge snap the capsule into a 16 px
# strip that slides out on hover. `dock_edge` is the stored edge and is written
# by the app on release, never by the settings UI.
ISLAND_INFO_MODES = ('time', 'balance', 'balance_tier', 'custom')
ISLAND_CLICK_ACTIONS = ('expand', 'toggle_pet')
ISLAND_DOCK_EDGES = ('none', 'top', 'bottom', 'left', 'right')
# Appearance. Three styles, five accents, and an opacity that only scales the
# background: the outline and the alert colours stay opaque, because an edge that
# fades with the fill stops reading as an edge.
ISLAND_STYLES = ('dark', 'light', 'glass')
ISLAND_ACCENTS = ('blue', 'green', 'purple', 'pink', 'orange')
ISLAND_OPACITY_RANGE = (0.4, 1.0)
ISLAND_DEFAULTS = {
    'enabled': True,
    'show_info': True,
    'show_status': True,
    'info_mode': ISLAND_INFO_MODES[0],
    'custom_text': '',
    'click_action': ISLAND_CLICK_ACTIONS[0],
    'hidden_chat': True,
    'edge_dock': True,
    'dock_edge': 'none',
    # Hover feedback: the capsule grows slightly under the pointer. Off means it
    # stays perfectly still, which some users prefer for an ambient surface.
    #
    # Off by default. The capsule is `always_on_top` at the top of the screen, so
    # the pointer crosses it constantly on the way to something else, and a
    # surface that grows and shifts under a passing cursor reads as the island
    # fleeing the mouse rather than as acknowledgement. Anyone who wants the
    # acknowledgement can switch it on.
    'hover_feedback': False,
    # Whether a click can open the detail card. Off leaves `click_action` to do
    # the only thing a click does, which is what someone who finds the card
    # intrusive wants.
    'card_enabled': True,
    # The metric segments the capsule shows, in display order. The tail folds
    # into `+N` when the capsule runs out of room, so the order is also the
    # user's priority order. Only network throughput is sampled; `fps` is a
    # declared placeholder the privacy red line never feeds.
    'metrics': ['network'],
    # Appearance. `opacity` scales the background only; the keyline, the divider
    # and the alert colours stay opaque so the capsule keeps a readable edge.
    'style': ISLAND_STYLES[0],
    'accent': ISLAND_ACCENTS[0],
    'opacity': 1.0,
    # Event effects: a brief bounce when a reply arrives or the price tier flips.
    'event_effects': True,
}
#: How many metrics a fresh install may show. Kept explicit because the list is
#: validated by membership, and an empty list is legitimate (primary only).
ISLAND_MAX_METRICS = 5
ISLAND_CUSTOM_TEXT_MAX = 40
GROWTH_DEFAULTS = {
    'enabled': False,
    'min_sessions': 3,
    'min_memories': 2,
    'max_step': 0.05,
    'cooldown_days': 7,
    'locked_traits': [],
}
VOICE_DEFAULTS = {
    # Synthesis runs on the runtime's speech worker, so a long line no longer
    # blocks the service loop; speaking is on by default. A stored `false` in
    # an existing settings file is honoured as it is — never migrated back on.
    'enabled': True,
    'voice': '',
    'rate': 0,
    'volume': 70,
}
BUBBLE_DEFAULTS = {
    'enabled': True,
    'duration_seconds': 4,
    'show_replies': True,
}
# Role-play and reply reading. The server only stores these: the scene and the
# cast are injected into the system prompt, while `reply_voice_enabled` is read
# by the Godot side, which owns speech synthesis. Nothing here makes the service
# speak on its own.
#
# `reply_voice_enabled` defaults to True because that is the pre-v16 behaviour:
# before the switch existed the app wired the reply's spoken line straight to the
# speech player, so every reply that asked to be read was read. The switch is the
# user's opt-out, not a factory-off default. A stored `False` is honoured as it
# is — never migrated back on.
DIALOGUE_DEFAULTS = {
    'roleplay_enabled': False,
    'roleplay_scene': '',
    'roleplay_cast': '',
    'reply_voice_enabled': True,
    # Chat window appearance (v17). Two looks, three background sources and one
    # opacity: each of these is a value the window reads on every open, so none
    # of them needs a restart to take effect.
    #
    # `wide` is the card layout the reference calls 宽屏现代; `classic` is the
    # plain-label layout this window shipped with. The default is `wide` because
    # a chat surface with a background image needs cards to stay readable, and
    # `solid` keeps that background flat so the default install looks unchanged.
    'chat_style': 'wide',
    'background_mode': 'solid',
    'background_image': '',
    # Matches the reference's default: enough transparency to see the background
    # through a card, not enough to make text hard to read.
    'card_opacity': 0.84,
}
DIALOGUE_SCENE_MAX = 500
DIALOGUE_CAST_MAX = 600
#: A stored path, not the image itself. Only the file is read, and only when the
#: window paints, so a moved or deleted file degrades to the solid colour instead
#: of breaking the window.
BACKGROUND_IMAGE_MAX = 500
CHAT_STYLES = ('wide', 'classic')
CHAT_BACKGROUND_MODES = ('solid', 'theme', 'image')
GREETING_DEFAULTS = {
    'enabled': True,
    'on_start': True,
    'cooldown_minutes': 60,
}
HOTKEYS_DEFAULTS = {
    'recover': 'Ctrl+Alt+F10',
    'exit': 'Ctrl+Alt+Q',
    'chat': 'Ctrl+Alt+C',
}
GROUP_DEFAULTS = {
    'ai': AI_DEFAULTS,
    'memory': MEMORY_DEFAULTS,
    'expression': EXPRESSION_DEFAULTS,
    'autonomy': AUTONOMY_DEFAULTS,
    'privacy': PRIVACY_DEFAULTS,
    'growth': GROWTH_DEFAULTS,
    'desktop': DESKTOP_DEFAULTS,
    'voice': VOICE_DEFAULTS,
    'behavior': BEHAVIOR_DEFAULTS,
    'performance': PERFORMANCE_DEFAULTS,
    'bubble': BUBBLE_DEFAULTS,
    'dialogue': DIALOGUE_DEFAULTS,
    'greeting': GREETING_DEFAULTS,
    'hotkeys': HOTKEYS_DEFAULTS,
    'vision': VISION_DEFAULTS,
    'island': ISLAND_DEFAULTS,
    'balance': BALANCE_DEFAULTS,
    'features': FEATURES_DEFAULTS,
}
DEFAULTS = {
    'schema_version': SCHEMA_VERSION, 'character_id': 'godette',
    'persona_id': DEFAULT_PERSONA_ID, 'scale': 1.0,
    'screen_id': '', 'user_name': '你',
    'placement': {'x': 1.0, 'y': 1.0, 'edge_x': 1, 'edge_y': 1},
    **deepcopy(GROUP_DEFAULTS),
}
PATCH_KEYS = DEFAULTS.keys() - {'schema_version'}
REPLACE_ATTEMPTS = 4
LEGACY_CHARACTERS = {'swordsman', 'alicia', 'soldier', 'cartoon_skeleton', 'man'}
TIME_OF_DAY = re.compile(r'^([01][0-9]|2[0-3]):[0-5][0-9]$')
# Hotkey text mirrors app/scripts/platform/hotkeys.gd: modifier aliases are
# case-insensitive and the key is a letter, digit, F1..F24 or a named key.
HOTKEY_MODIFIER_ALIASES = {
    'ctrl': 'ctrl', 'control': 'ctrl',
    'alt': 'alt', 'option': 'alt',
    'shift': 'shift',
    'win': 'win', 'meta': 'win', 'super': 'win', 'cmd': 'win',
}
HOTKEY_NAMED = frozenset({
    'space', 'spacebar', 'tab', 'enter', 'return', 'esc', 'escape',
    'backspace', 'delete', 'del', 'insert', 'ins', 'home', 'end',
    'pageup', 'pgup', 'pagedown', 'pgdn', 'up', 'down', 'left', 'right',
    'pause', 'printscreen', 'prtsc', 'capslock',
})
HOTKEY_KEY = re.compile(r'^([a-z0-9]|f([1-9]|1[0-9]|2[0-4]))$')
# Aliases that register the same virtual key must compare equal, mirroring
# NAMED_KEYS in app/scripts/platform/hotkeys.gd.
HOTKEY_KEY_CANONICAL = {
    'spacebar': 'space', 'return': 'enter', 'escape': 'esc',
    'del': 'delete', 'ins': 'insert', 'pgup': 'pageup', 'pgdn': 'pagedown',
    'prtsc': 'printscreen',
}


class ValidationError(ValueError):
    pass


def _number(value, low, high):
    if type(value) not in (int, float) or not low <= value <= high:
        raise ValidationError('number outside allowed range or invalid type')
    return float(value)


def _integer(value, low, high):
    if type(value) is not int or not low <= value <= high:
        raise ValidationError('integer outside allowed range or invalid type')
    return value


def _boolean(value):
    if type(value) is not bool:
        raise ValidationError('expected a boolean')
    return value


def _string(value, max_length=None, allow_empty=True):
    if type(value) is not str:
        raise ValidationError('expected a string')
    try:
        value.encode('utf-8')
    except UnicodeError as exc:
        raise ValidationError('invalid Unicode string') from exc
    if not allow_empty and not value:
        raise ValidationError('expected a non-empty string')
    if max_length is not None and len(value) > max_length:
        raise ValidationError('string exceeds allowed length')
    return value


def _url(value):
    value = _string(value, 2048, allow_empty=False)
    if not (value.startswith('https://') or value.startswith('http://')):
        raise ValidationError('base_url must be an http or https URL')
    return value


def _time_of_day(value):
    value = _string(value, 5, allow_empty=False)
    if not TIME_OF_DAY.match(value):
        raise ValidationError('time must use HH:MM in 24-hour form')
    return value


def _optional_timestamp(value):
    value = _string(value, 64)
    if not value:
        return value
    try:
        datetime.fromisoformat(value.replace('Z', '+00:00'))
    except ValueError as exc:
        raise ValidationError('manual_quiet_until must be empty or ISO 8601') from exc
    return value


def _parse_hotkey(value):
    """Validate one binding and return its (modifier set, key) identity.

    Two spellings such as ``Ctrl+Alt+C`` and ``ctrl + alt + c`` describe the
    same registered combination, so duplicate detection has to compare this
    identity instead of the raw text. The caller keeps the user's spelling.
    """
    text = _string(value, 40, allow_empty=False).strip()
    parts = [part.strip() for part in text.split('+')]
    modifiers = set()
    modifier_tokens = 0
    key = None
    for part in parts:
        token = part.lower()
        if not token:
            raise ValidationError('hotkey has an empty part')
        if token in HOTKEY_MODIFIER_ALIASES:
            modifiers.add(HOTKEY_MODIFIER_ALIASES[token])
            modifier_tokens += 1
            continue
        if key is not None:
            raise ValidationError('hotkey must have exactly one key')
        if not (HOTKEY_KEY.match(token) or token in HOTKEY_NAMED):
            raise ValidationError('hotkey key is not supported')
        key = token
    if key is None:
        raise ValidationError('hotkey is missing a key')
    if not modifiers:
        raise ValidationError('hotkey needs at least one modifier')
    if len(modifiers) != modifier_tokens:
        raise ValidationError('hotkey repeats a modifier')
    return frozenset(modifiers), HOTKEY_KEY_CANONICAL.get(key, key)


def _hotkey(value):
    """Validate one binding; the stored text stays exactly as the user wrote it."""
    text = _string(value, 40, allow_empty=False).strip()
    _parse_hotkey(text)
    return text


def _nested_mapping(value, defaults, label, partial):
    if type(value) is not dict or value.keys() - defaults.keys():
        raise ValidationError(f'{label} contains unsupported fields')
    if not partial:
        # A stored sub-group may predate keys added at this level; fill them from
        # the defaults rather than rejecting a document that is otherwise fine.
        filled = dict(value)
        for key, fallback in defaults.items():
            filled.setdefault(key, deepcopy(fallback))
        value = filled
        if value.keys() != defaults.keys():
            raise ValidationError(f'{label} settings are incomplete')
    return value


def _style(value, partial):
    _nested_mapping(value, STYLE_DEFAULTS, 'expression.style', partial)
    return {key: _number(item, 0.0, 1.0) for key, item in value.items()}


def _compaction(value, partial):
    _nested_mapping(value, MEMORY_COMPACTION_DEFAULTS, 'memory.compaction', partial)
    result = {}
    for key, item in value.items():
        if key in ('enabled', 'model_compress'):
            result[key] = _boolean(item)
        elif key == 'daily_limit':
            result[key] = _integer(item, 0, 10000)
        elif key == 'min_age_days':
            result[key] = _integer(item, 0, 3650)
        elif key == 'max_per_run':
            result[key] = _integer(item, 1, 100)
        elif key == 'protect_importance':
            result[key] = _number(item, 0.0, 1.0)
    return result


def _archive(value, partial):
    _nested_mapping(value, MEMORY_ARCHIVE_DEFAULTS, 'memory.archive', partial)
    result = {}
    for key, item in value.items():
        if key == 'enabled':
            result[key] = _boolean(item)
        elif key == 'topic_stale_days':
            result[key] = _integer(item, 1, 3650)
    return result


def _embedding(value, partial):
    _nested_mapping(value, AI_EMBEDDING_DEFAULTS, 'ai.embedding', partial)
    result = {}
    for key, item in value.items():
        if key == 'enabled':
            result[key] = _boolean(item)
        elif key == 'model':
            result[key] = _string(item, 200)
        elif key == 'dimensions':
            result[key] = _integer(item, 0, 4096)
    return result


def _traits(value):
    if type(value) is not list or len(value) > 64:
        raise ValidationError('growth.locked_traits must be a list of at most 64 traits')
    return [_string(item, 64, allow_empty=False) for item in value]


def _group(name, value, partial):
    defaults = GROUP_DEFAULTS[name]
    if type(value) is not dict or value.keys() - defaults.keys():
        raise ValidationError(f'{name} contains unsupported fields')
    if not partial:
        # A stored document may predate keys added inside an existing group (the
        # v12 `ai` group gained providers/active/web_search/thinking without a
        # new top-level key). Those are filled from the defaults instead of
        # rejecting the whole document, which would reset every other setting.
        filled = dict(value)
        for key, fallback in defaults.items():
            filled.setdefault(key, deepcopy(fallback))
        if name == 'ai' and 'providers' not in value:
            # A pre-v12 group has no endpoint list; build one from its flat
            # fields so the document describes a usable single endpoint. The
            # caller chose not to carry those values over, so this is only a
            # projection of what v11 validation already produced.
            filled = {**deepcopy(AI_DEFAULTS), **filled}
        value = filled
        if value.keys() != defaults.keys():
            raise ValidationError(f'{name} settings are incomplete')
    result = {}
    for key, item in value.items():
        if name == 'ai':
            result[key] = _validate_ai(key, item, partial)
        elif name == 'memory':
            result[key] = _validate_memory(key, item, partial)
        elif name == 'expression':
            result[key] = _validate_expression(key, item, partial)
        elif name == 'autonomy':
            result[key] = _validate_autonomy(key, item)
        elif name == 'growth':
            result[key] = _validate_growth(key, item)
        elif name == 'desktop':
            result[key] = _validate_desktop(key, item)
        elif name == 'voice':
            result[key] = _validate_voice(key, item)
        elif name == 'behavior':
            result[key] = _validate_behavior(key, item)
        elif name == 'performance':
            result[key] = _validate_performance(key, item)
        elif name == 'bubble':
            result[key] = _validate_bubble(key, item)
        elif name == 'dialogue':
            result[key] = _validate_dialogue(key, item)
        elif name == 'greeting':
            result[key] = _validate_greeting(key, item)
        elif name == 'hotkeys':
            result[key] = _hotkey(item)
        elif name == 'vision':
            result[key] = _validate_vision(key, item)
        elif name == 'island':
            result[key] = _validate_island(key, item, partial)
        elif name == 'balance':
            result[key] = _validate_balance(key, item, partial)
        elif name == 'features':
            result[key] = _validate_features(key, item, partial)
        else:
            result[key] = _boolean(item)
    if name == 'ai' and not partial:
        # A complete group is projected, so the stored document can never
        # describe two different active endpoints. A partial patch keeps only
        # the keys it carried; `SettingsStore.update` merges and then re-runs
        # the full validation, which performs the same projection.
        return _normalize_ai({**deepcopy(AI_DEFAULTS), **result})
    return result


def _validate_ai(key, value, partial):
    if key == 'providers':
        return _providers(value)
    if key == 'active':
        return _string(value, 64, allow_empty=False)
    if key == 'web_search':
        return _web_search(value, partial)
    if key == 'name':
        return _string(value, 64, allow_empty=False)
    if key == 'provider':
        return _string(value, 64, allow_empty=False)
    if key == 'base_url':
        return _url(value)
    if key == 'chat_path':
        path = _string(value, 512, allow_empty=False)
        if not path.startswith('/'):
            raise ValidationError('chat_path must start with /')
        return path
    if key == 'model':
        return _string(value, 200, allow_empty=False)
    if key == 'vision_model':
        return _string(value, 200)
    if key == 'thinking':
        return _choice(value, THINKING_MODES, 'ai.thinking')
    if key == 'reasoning_effort':
        return _choice(value, REASONING_EFFORT_MODES, 'ai.reasoning_effort')
    if key == 'temperature':
        return _number(value, 0.0, 2.0)
    if key == 'max_tokens':
        return _integer(value, 1, 1000000)
    if key in ('connect_timeout_ms', 'request_timeout_ms'):
        return _integer(value, 1, 600000)
    if key == 'max_retries':
        return _integer(value, 0, 10)
    if key == 'verify_ssl':
        return _boolean(value)
    if key == 'daily_token_budget':
        return _integer(value, 0, 100000000)
    if key == 'monthly_cost_budget':
        return _number(value, 0.0, 1000000000.0)
    if key == 'currency':
        currency = _string(value, 3, allow_empty=False)
        if len(currency) != 3 or not currency.isalpha() or not currency.isupper():
            raise ValidationError('currency must be a three-letter uppercase code')
        return currency
    if key in ('input_price_per_million', 'output_price_per_million'):
        return _number(value, 0.0, 1000000.0)
    if key == 'embedding':
        return _embedding(value, partial)
    raise ValidationError('unsupported ai setting')


def _provider_entry(value, partial):
    """Validate one endpoint.

    Only the fields the caller supplied are validated here; a patch naming one
    field must not be filled from the defaults, or a stored model would be
    replaced by DeepSeek's. `merge_ai_patch` completes the entry with the stored
    siblings, and `validate_document` then sees a whole entry.
    """
    if type(value) is not dict or value.keys() - AI_PROVIDER_DEFAULTS.keys():
        raise ValidationError('ai provider contains unsupported fields')
    result = {}
    for key, item in value.items():
        if key == 'embedding':
            result[key] = _embedding(item, True)
        else:
            result[key] = _validate_ai(key, item, True)
    return result


def _providers(value):
    """Validate the endpoint map. Ids are stable, user-invisible strings."""
    if type(value) is not dict or not value:
        raise ValidationError('ai.providers must be a non-empty object')
    if len(value) > 16:
        raise ValidationError('ai.providers holds at most 16 endpoints')
    result = {}
    for provider_id, entry in value.items():
        if type(provider_id) is not str or not provider_id or len(provider_id) > 64:
            raise ValidationError('ai.providers ids must be short non-empty strings')
        result[provider_id] = _provider_entry(entry, False)
    return result


def _merge_providers(current, patch):
    """Merge a provider patch over the stored entries before validation.

    Without this step a patch naming one field of an existing endpoint would
    be filled from the *defaults* by `_provider_entry`, silently replacing the
    user's stored model and options with DeepSeek's.
    """
    merged = deepcopy(current) if isinstance(current, dict) else {}
    for provider_id, entry in (patch or {}).items():
        if type(entry) is not dict:
            raise ValidationError('ai provider must be an object')
        base = deepcopy(merged.get(provider_id)) if isinstance(merged.get(provider_id), dict) else {}
        base.update(deepcopy(entry))
        merged[provider_id] = base
    return merged


def _web_search(value, partial):
    if type(value) is not dict or value.keys() - WEB_SEARCH_DEFAULTS.keys():
        raise ValidationError('ai.web_search contains unsupported fields')
    if not partial and value.keys() != WEB_SEARCH_DEFAULTS.keys():
        raise ValidationError('ai.web_search settings are incomplete')
    result = {}
    for key, item in value.items():
        if key == 'enabled':
            result[key] = _boolean(item)
        elif key == 'engine':
            result[key] = _choice(item, WEB_SEARCH_ENGINES, 'ai.web_search.engine')
        elif key == 'max_results':
            result[key] = _integer(item, 1, 10)
        elif key == 'fetch_pages':
            result[key] = _boolean(item)
    return result


def _normalize_ai(group):
    """Keep `providers[active]` and the flat keys describing one endpoint.

    Two write paths exist and both must survive:
    * the endpoint editor patches `providers` (and maybe `active`);
    * older callers still patch the flat keys directly (the usage panel test,
      a pre-v12 client, a hand-edited file).

    Resolving that by making `providers` authoritative and mirroring the flat
    keys would silently discard a flat-only patch. Instead the flat keys win
    when they differ *and* the active entry did not change in the same payload,
    and the entry is then written back so the two shapes can never disagree.
    """
    providers = group.get('providers')
    if not isinstance(providers, dict) or not providers:
        providers = deepcopy(AI_DEFAULTS['providers'])
        group['providers'] = providers
    active = str(group.get('active') or '')
    if active not in providers:
        active = next(iter(providers))
        group['active'] = active
    entry = providers.get(active)
    if not isinstance(entry, dict):
        entry = deepcopy(AI_PROVIDER_DEFAULTS)
        providers[active] = entry
    else:
        # A patch validated a partial entry; complete it so a stored document
        # always carries the full endpoint shape.
        for key, fallback in AI_PROVIDER_DEFAULTS.items():
            entry.setdefault(key, deepcopy(fallback))
    for key in AI_PROVIDER_KEYS:
        flat = 'provider' if key == 'name' else key
        if key in entry:
            group[flat] = deepcopy(entry[key])
    group['provider'] = entry.get('name', group.get('provider', ''))
    return group


def merge_ai_patch(current, patch):
    """Merge one `ai` patch into the stored group and re-project it.

    A patch that touches only flat keys is applied to the active endpoint
    first, so editing `ai.model` in an older client changes the endpoint the
    user is actually talking to instead of being overwritten by its stored copy.
    """
    merged = deepcopy(current)
    patch = patch if isinstance(patch, dict) else {}
    providers_patch = patch.get('providers')
    touches_entries = isinstance(providers_patch, dict)
    if touches_entries:
        providers = merged.get('providers')
        if not isinstance(providers, dict):
            providers = {}
        for provider_id, entry in providers_patch.items():
            existing = providers.get(provider_id)
            base = deepcopy(existing) if isinstance(existing, dict) else {}
            if isinstance(entry, dict):
                base.update(deepcopy(entry))
            providers[provider_id] = base
        merged['providers'] = providers
    active = str(patch.get('active') or merged.get('active') or '')
    if active:
        merged['active'] = active
    entry = (merged.get('providers') or {}).get(merged.get('active'))
    # Flat-only edits write into the active entry so the projection keeps them.
    for key in AI_PROVIDER_KEYS:
        flat = 'provider' if key == 'name' else key
        if flat in patch and not (touches_entries and key in providers_patch.get(merged.get('active'), {})):
            if isinstance(entry, dict) and key != 'embedding':
                entry[key] = deepcopy(patch[flat])
    for key, value in patch.items():
        if key in ('providers', 'active'):
            continue
        if key == 'embedding':
            merged['embedding'] = deepcopy(value)
        elif value is not None:
            merged[key] = deepcopy(value)
    return _normalize_ai(merged)


def _validate_memory(key, value, partial):
    if key in ('enabled', 'auto_capture'):
        return _boolean(value)
    if key == 'max_injected':
        return _integer(value, 0, 50)
    if key == 'max_entry_chars':
        return _integer(value, 1, 100000)
    if key == 'compaction':
        return _compaction(value, partial)
    if key == 'archive':
        return _archive(value, partial)
    raise ValidationError('unsupported memory setting')


def _validate_growth(key, value):
    if key == 'enabled':
        return _boolean(value)
    if key == 'min_sessions':
        return _integer(value, 1, 1000)
    if key == 'min_memories':
        return _integer(value, 1, 1000)
    if key == 'max_step':
        return _number(value, 0.001, 0.2)
    if key == 'cooldown_days':
        return _integer(value, 0, 365)
    if key == 'locked_traits':
        return _traits(value)
    raise ValidationError('unsupported growth setting')


def _validate_expression(key, value, partial):
    if key in ('enabled', 'phrases_enabled'):
        return _boolean(value)
    if key == 'tone':
        return _choice(value, EXPRESSION_TONES, 'expression.tone')
    if key == 'style':
        return _style(value, partial)
    raise ValidationError('unsupported expression setting')


def _validate_autonomy(key, value):
    if key in ('enabled', 'cloud_enabled'):
        return _boolean(value)
    if key in ('quiet_start', 'quiet_end'):
        return _time_of_day(value)
    if key == 'min_seconds_between':
        return _integer(value, 0, 86400)
    if key == 'max_per_hour':
        return _integer(value, 0, 1000)
    if key == 'manual_quiet_until':
        return _optional_timestamp(value)
    if key == 'default_quiet_minutes':
        return _integer(value, 5, 240)
    raise ValidationError('unsupported autonomy setting')


DESKTOP_POLICY_CHOICES = {
    'fullscreen_policy': ('silent', 'minimal'),
    'dnd_policy': ('silent', 'minimal'),
    'work_focus_policy': ('silent', 'minimal', 'normal'),
    'idle_policy': ('silent', 'gentle', 'normal'),
}


def _validate_desktop(key, value):
    if key == 'enabled':
        return _boolean(value)
    if key == 'poll_seconds':
        return _integer(value, 1, 60)
    if key == 'idle_after_seconds':
        return _integer(value, 30, 86400)
    if key in DESKTOP_POLICY_CHOICES:
        return _choice(value, DESKTOP_POLICY_CHOICES[key], f'desktop.{key}')
    raise ValidationError('unsupported desktop setting')


def _validate_voice(key, value):
    if key == 'enabled':
        return _boolean(value)
    if key == 'voice':
        return _string(value, 200)
    if key == 'rate':
        return _integer(value, -10, 10)
    if key == 'volume':
        return _integer(value, 0, 100)
    raise ValidationError('unsupported voice setting')


def _validate_behavior(key, value):
    if key in ('enabled', 'walk_enabled'):
        return _boolean(value)
    raise ValidationError('unsupported behavior setting')


def _validate_performance(key, value):
    if key == 'idle_fps':
        return _integer(value, 10, 60)
    if key == 'drag_fps':
        return _integer(value, 30, 120)
    if key == 'hidden_fps':
        return _integer(value, 1, 15)
    raise ValidationError('unsupported performance setting')


def _validate_bubble(key, value):
    if key in ('enabled', 'show_replies'):
        return _boolean(value)
    if key == 'duration_seconds':
        return _integer(value, 2, 15)
    raise ValidationError('unsupported bubble setting')


def _validate_dialogue(key, value):
    if key in ('roleplay_enabled', 'reply_voice_enabled'):
        return _boolean(value)
    if key == 'roleplay_scene':
        return _string(value, DIALOGUE_SCENE_MAX)
    if key == 'roleplay_cast':
        return _string(value, DIALOGUE_CAST_MAX)
    if key == 'chat_style':
        return _choice(value, CHAT_STYLES, 'chat_style')
    if key == 'background_mode':
        return _choice(value, CHAT_BACKGROUND_MODES, 'background_mode')
    if key == 'background_image':
        return _string(value, BACKGROUND_IMAGE_MAX)
    if key == 'card_opacity':
        # 0 would make a card invisible and 1 leaves nothing to see the
        # background through; both are legal, so only the range is enforced.
        return _number(value, 0.0, 1.0)
    raise ValidationError('unsupported dialogue setting')


def _validate_greeting(key, value):
    if key in ('enabled', 'on_start'):
        return _boolean(value)
    if key == 'cooldown_minutes':
        return _integer(value, 5, 1440)
    raise ValidationError('unsupported greeting setting')


VISION_MAX_DIMENSION_RANGE = (64, 7680)
VISION_PROACTIVE_INTERVAL_RANGE = (60, 86400)
VISION_PROACTIVE_MIN_SECONDS_RANGE = (30, 3600)
VISION_PROACTIVE_MAX_PER_DAY_RANGE = (0, 96)
VISION_MAX_MODEL_CHARS = 200


def _validate_vision(key, value):
    if key == 'enabled':
        return _boolean(value)
    if key == 'model':
        if type(value) is not str or len(value) > VISION_MAX_MODEL_CHARS:
            raise ValidationError(
                'vision.model must be a string of at most %d characters'
                % VISION_MAX_MODEL_CHARS)
        return value
    if key == 'max_dimension':
        return _integer(value, *VISION_MAX_DIMENSION_RANGE)
    if key == 'proactive_interval_seconds':
        return _integer(value, *VISION_PROACTIVE_INTERVAL_RANGE)
    if key == 'min_seconds_between':
        return _integer(value, *VISION_PROACTIVE_MIN_SECONDS_RANGE)
    if key == 'max_per_day':
        return _integer(value, *VISION_PROACTIVE_MAX_PER_DAY_RANGE)
    if key == 'change_threshold':
        return _number(value, 0.0, 1.0)
    if key in ('quiet_start', 'quiet_end'):
        return _time_of_day(value)
    raise ValidationError('unsupported vision setting')


def _choice(value, choices, label):
    if type(value) is not str or value not in choices:
        raise ValidationError(f'{label} must be one of ' + ', '.join(choices))
    return value


#: Metric ids the island may be configured with. Mirrors
#: ``service/island/segments.py``; kept as a literal here so this module does not
#: import the sampling stack (settings is loaded before anything else).
ISLAND_METRIC_IDS = ('network', 'cpu', 'mem', 'gpu', 'fps')


def _island_metrics(value, partial):
    """A metric-id list: known ids only, de-duplicated, order preserved.

    An unknown id is rejected rather than dropped: silently discarding it
    would leave the user with a setting that never takes effect and no way to
    tell why. An empty list is legal — it means "primary segment only".
    """
    if value is None and partial:
        return None
    if type(value) is not list:
        raise ValidationError('island.metrics must be a list of segment ids')
    if len(value) > ISLAND_MAX_METRICS:
        raise ValidationError('island.metrics may list at most %d segments'
                              % ISLAND_MAX_METRICS)
    result = []
    for item in value:
        if type(item) is not str or item not in ISLAND_METRIC_IDS:
            raise ValidationError(
                'island.metrics may only contain ' + ', '.join(ISLAND_METRIC_IDS))
        if item in result:
            continue
        result.append(item)
    return result


def _validate_features(key, value, partial):
    """The enabled-module list: known ids only, de-duplicated, order preserved.

    An unknown id is rejected rather than dropped, for the same reason the island
    metric list rejects one: a setting that never takes effect and cannot explain
    itself is worse than a save that fails loudly.
    """
    if key != 'enabled':
        raise ValidationError('unsupported features setting')
    if type(value) is not list:
        raise ValidationError('features.enabled must be a list of module ids')
    result = []
    for item in value:
        if type(item) is not str or item not in FEATURE_IDS:
            raise ValidationError(
                'features.enabled may only contain ' + ', '.join(FEATURE_IDS))
        if item in result:
            continue
        result.append(item)
    return result


def _validate_balance(key, value, partial):
    if key == 'refresh_minutes':
        return _integer(value, *BALANCE_REFRESH_RANGE)
    if key == 'tier_labels_mode':
        return _choice(value, BALANCE_TIER_MODES, 'balance.tier_labels_mode')
    if key in ('tier_label_peak', 'tier_label_idle'):
        if type(value) is not str or len(value) > BALANCE_TIER_TEXT_MAX:
            raise ValidationError('balance.%s must be a string of at most %d characters'
                                  % (key, BALANCE_TIER_TEXT_MAX))
        return value
    if key == 'tier_color_enabled':
        return _boolean(value)
    raise ValidationError('unsupported balance setting')


def _validate_island(key, value, partial):
    if key in ('enabled', 'show_info', 'show_status', 'hidden_chat', 'edge_dock',
               'hover_feedback', 'card_enabled', 'event_effects'):
        return _boolean(value)
    if key == 'style':
        return _choice(value, ISLAND_STYLES, 'island.style')
    if key == 'accent':
        return _choice(value, ISLAND_ACCENTS, 'island.accent')
    if key == 'opacity':
        return _number(value, *ISLAND_OPACITY_RANGE)
    if key == 'info_mode':
        return _choice(value, ISLAND_INFO_MODES, 'island.info_mode')
    if key == 'click_action':
        return _choice(value, ISLAND_CLICK_ACTIONS, 'island.click_action')
    if key == 'dock_edge':
        return _choice(value, ISLAND_DOCK_EDGES, 'island.dock_edge')
    if key == 'custom_text':
        if type(value) is not str or len(value) > ISLAND_CUSTOM_TEXT_MAX:
            raise ValidationError('island.custom_text must be a string of at most '
                                  '%d characters' % ISLAND_CUSTOM_TEXT_MAX)
        return value
    if key == 'metrics':
        return _island_metrics(value, partial)
    raise ValidationError('unsupported island setting')


def _scalar(key, value):
    if key == 'character_id':
        if type(value) is not str or value not in ALLOWED_CHARACTER_IDS:
            raise ValidationError('unknown character_id')
        return value
    if key == 'persona_id':
        if type(value) is not str or value not in ALLOWED_PERSONA_IDS:
            raise ValidationError('unknown persona_id')
        return value
    if key == 'scale':
        return _number(value, 0.5, 2.0)
    if key in ('screen_id', 'user_name'):
        _string(value, 80 if key == 'user_name' else None)
        return value
    if key == 'placement':
        if type(value) is not dict or value.keys() != {'x', 'y', 'edge_x', 'edge_y'}:
            raise ValidationError('placement requires x,y,edge_x,edge_y')
        result = {}
        for axis in ('x', 'y'):
            result[axis] = _number(value[axis], 0.0, 1.0)
        for edge in ('edge_x', 'edge_y'):
            if type(value[edge]) is not int or not -1 <= value[edge] <= 1:
                raise ValidationError('placement edges must be integers from -1 to 1')
            result[edge] = value[edge]
        return result
    raise ValidationError('unsupported setting')


def validate_patch(patch):
    if type(patch) is not dict or patch.keys() - PATCH_KEYS:
        raise ValidationError('settings patch contains unsupported fields')
    result = {}
    for key, value in patch.items():
        if key in GROUP_DEFAULTS:
            result[key] = _group(key, value, partial=True)
        else:
            result[key] = _scalar(key, value)
    return result


def validate_document(document):
    if (type(document) is not dict or document.keys() != DEFAULTS.keys()
            or type(document.get('schema_version')) is not int
            or document['schema_version'] != SCHEMA_VERSION):
        raise ValidationError('unsupported or incomplete settings schema')
    normalized = {'schema_version': SCHEMA_VERSION}
    for key, value in document.items():
        if key == 'schema_version':
            continue
        if key in GROUP_DEFAULTS:
            normalized[key] = _group(key, value, partial=False)
        else:
            normalized[key] = _scalar(key, value)
    hotkeys = normalized['hotkeys']
    seen = set()
    for name in ('recover', 'exit', 'chat'):
        # Spacing and modifier order are cosmetic, so two spellings that register
        # the same mods+vk must be rejected here exactly as the app rejects them.
        binding = _parse_hotkey(hotkeys[name])
        if binding in seen:
            raise ValidationError('the recover, exit and chat hotkeys must differ')
        seen.add(binding)
    # Leave room for the ready/result envelope, request ID and recovery warnings.
    if len(dumps(normalized)) > MAX_FRAME_BYTES - 8192:
        raise ValidationError('settings exceed the protocol response budget')
    return normalized


def _add_default_groups(document):
    """Fill every settings group from defaults; used by the v1/v2 paths."""
    document['schema_version'] = SCHEMA_VERSION
    for key, value in GROUP_DEFAULTS.items():
        document[key] = deepcopy(value)
    return document


# v3 had every group except growth, desktop, voice, behavior, performance,
# bubble, greeting, hotkeys and vision.
V3_TOP_LEVEL_KEYS = V3_KEYS_BASE = frozenset({
    'schema_version', 'character_id', 'persona_id', 'scale', 'screen_id',
    'user_name', 'placement', 'ai', 'memory', 'expression', 'autonomy',
    'privacy',
})
# v4 added growth but neither the desktop/behavior/performance groups nor
# autonomy.cloud_enabled. The voice group was added to v5 later, so a v4
# document may or may not carry it.
V4_TOP_LEVEL_KEYS = V3_KEYS_BASE | {'growth'}
V4_TOP_LEVEL_KEYS_WITHOUT_VOICE = V4_TOP_LEVEL_KEYS
#: A v4 file written after the voice group existed may carry it.
V4_TOP_LEVEL_KEYS_WITH_VOICE = V4_TOP_LEVEL_KEYS | {'voice'}
V4_AUTONOMY_KEYS = frozenset({
    'enabled', 'quiet_start', 'quiet_end', 'min_seconds_between',
    'max_per_hour', 'manual_quiet_until',
})
# v5 added the desktop group and autonomy.cloud_enabled. The voice group was
# added to v5 after the fact, so a v5 document may or may not carry it.
V5_TOP_LEVEL_KEYS = V4_TOP_LEVEL_KEYS | {'desktop'}
V5_TOP_LEVEL_KEYS_WITHOUT_VOICE = V5_TOP_LEVEL_KEYS
#: A v5 file written after the voice group existed may carry it.
V5_TOP_LEVEL_KEYS_WITH_VOICE = V5_TOP_LEVEL_KEYS | {'voice'}
# v6 added the behavior and performance groups; v7 adds bubble and greeting;
# v8 adds the hotkeys group; v9 adds expression.tone without changing the
# top-level shape; v10 adds hotkeys.chat inside the existing group; v11 adds
# the vision group and behavior.walk_enabled inside the existing group.
# v12 changes the *shape* of the existing `ai` group (endpoint list + thinking
# + web search) without adding a top-level key, so v11's shape is the full set.
# v13 adds the `island` group as a top-level key; v14 adds `balance`; v15 adds
# `features`; v16 adds `dialogue`. Each version's shape is a literal snapshot
# one key-set wider than the previous one.
#
# These sets are derived from DEFAULTS by subtraction, so adding a group to
# DEFAULTS would silently rewrite what every older version's file "looks like"
# and stop the migration table from recognising real v11/v12 files (they would
# be treated as invalid and the store would back up and reset them). The
# contemporary key set is therefore pinned to a literal snapshot.
_V11_KEYS = frozenset({
    'schema_version', 'character_id', 'persona_id', 'scale', 'screen_id',
    'user_name', 'placement', 'ai', 'memory', 'expression', 'autonomy',
    'privacy', 'growth', 'desktop', 'voice', 'behavior', 'performance',
    'bubble', 'greeting', 'hotkeys', 'vision',
})
V6_TOP_LEVEL_KEYS = _V11_KEYS - {'bubble', 'greeting', 'hotkeys', 'vision'}
V7_TOP_LEVEL_KEYS = _V11_KEYS - {'hotkeys', 'vision'}
V8_TOP_LEVEL_KEYS = _V11_KEYS - {'vision'}
V9_TOP_LEVEL_KEYS = _V11_KEYS - {'vision'}
V10_TOP_LEVEL_KEYS = _V11_KEYS - {'vision'}
V11_TOP_LEVEL_KEYS = _V11_KEYS
#: v12 is the current-schema-minus-island shape; a v12 file is accepted by
#: `_add_missing_groups` exactly like a v11 one because the island group simply
#: does not exist yet.
#: A v13 file carries the island group but not the v14 balance group.
V13_TOP_LEVEL_KEYS = _V11_KEYS | {'island'}
#: A v14 file carries island and balance but not the v15 features group.
V14_TOP_LEVEL_KEYS = _V11_KEYS | {'island', 'balance'}
#: A v15 file carries features but not the v16 dialogue group.
V15_TOP_LEVEL_KEYS = _V11_KEYS | {'island', 'balance', 'features'}
#: A v16 file carries the dialogue group. Its *keys* are not enough to tell it
#: from a v17 file: v17 adds appearance keys inside that group, which is exactly
#: why the migration fills them one by one instead of replacing the group.
V16_TOP_LEVEL_KEYS = _V11_KEYS | {'island', 'balance', 'features', 'dialogue'}
V12_TOP_LEVEL_KEYS = _V11_KEYS


def _chat_default_for(hotkeys):
    """Pick a chat default that does not collide with the stored bindings.

    Schema v10 added ``hotkeys.chat``. A v8/v9 file may legally hold
    ``recover`` or ``exit`` at Ctrl+Alt+C, and blindly defaulting chat to the
    same combination made ``validate_document`` reject the whole document,
    which the store answered by backing up and resetting every setting. The
    migration must never lose a valid document over one new default, so the
    first free candidate wins.
    """
    taken = set()
    for name in ('recover', 'exit'):
        value = hotkeys.get(name)
        if type(value) is str:
            try:
                taken.add(_parse_hotkey(value))
            except ValidationError:
                # A malformed stored binding already fails validation; do not
                # let it decide the chat default as well.
                continue
    for candidate in ('Ctrl+Alt+C', 'Ctrl+Shift+C', 'Alt+Shift+C',
                      'Ctrl+Alt+K', 'Ctrl+Alt+F9'):
        try:
            if _parse_hotkey(candidate) not in taken:
                return candidate
        except ValidationError:
            continue
    return HOTKEYS_DEFAULTS['chat']


def _add_missing_groups(document):
    """Add the v4..v11 groups/keys, then apply the v12 `ai` reshape.

    This is the one place every older version converges, so the reshape lives
    here: a v3..v11 document all arrive with the pre-v12 flat `ai` group, and
    leaving it unreshaped made `validate_document` reject the whole file (a
    backup-and-reset on the user's first launch after upgrading).
    """
    migrated = deepcopy(document)
    migrated['schema_version'] = SCHEMA_VERSION
    for name in ('voice', 'behavior', 'performance', 'bubble', 'greeting',
                 'hotkeys', 'vision', 'island', 'balance', 'features',
                 'dialogue'):
        migrated.setdefault(name, deepcopy(GROUP_DEFAULTS[name]))
    expression = migrated.get('expression')
    if type(expression) is dict:
        expression.setdefault('tone', EXPRESSION_DEFAULTS['tone'])
    hotkeys = migrated.get('hotkeys')
    if type(hotkeys) is dict:
        hotkeys.setdefault('chat', _chat_default_for(hotkeys))
    # v17 adds the appearance keys inside the existing dialogue group. A v16
    # document already carries the group, so `setdefault` on the group itself
    # would leave the four v16 keys and nothing else — and validation of a
    # group missing the new keys rejects the whole document, which the store
    # answers by backing up and resetting it. Each key is filled on its own for
    # the same reason `expression.tone` and `hotkeys.chat` are.
    dialogue = migrated.get('dialogue')
    if type(dialogue) is dict:
        for name in ('chat_style', 'background_mode', 'background_image',
                     'card_opacity'):
            dialogue.setdefault(name, DIALOGUE_DEFAULTS[name])
    behavior = migrated.get('behavior')
    if type(behavior) is dict:
        behavior.setdefault('walk_enabled', BEHAVIOR_DEFAULTS['walk_enabled'])
    # A v12 "+" marker: a pre-v12 group has no endpoint list. The user chose to
    # reconfigure rather than carry the old flat fields over, so the group is
    # replaced by the default single endpoint.
    ai = migrated.get('ai')
    if type(ai) is dict and 'providers' not in ai:
        migrated['ai'] = deepcopy(AI_DEFAULTS)
    return migrated


def _upgrade_v3(document):
    """Add v4/v5/v6 fields while preserving every value already stored in v3."""
    migrated = _add_missing_groups(document)
    migrated.setdefault('growth', deepcopy(GROWTH_DEFAULTS))
    migrated.setdefault('desktop', deepcopy(DESKTOP_DEFAULTS))
    memory = migrated.get('memory')
    if type(memory) is dict:
        memory.setdefault('compaction', deepcopy(MEMORY_COMPACTION_DEFAULTS))
        memory.setdefault('archive', deepcopy(MEMORY_ARCHIVE_DEFAULTS))
    ai = migrated.get('ai')
    if type(ai) is dict:
        ai.setdefault('embedding', deepcopy(AI_EMBEDDING_DEFAULTS))
    autonomy = migrated.get('autonomy')
    if type(autonomy) is dict:
        autonomy.setdefault('cloud_enabled', AUTONOMY_DEFAULTS['cloud_enabled'])
        autonomy.setdefault('default_quiet_minutes',
                            AUTONOMY_DEFAULTS['default_quiet_minutes'])
    return migrated


def _upgrade_v4(document):
    """Add the desktop group and the new groups/keys to a v4 document."""
    migrated = _add_missing_groups(document)
    migrated.setdefault('desktop', deepcopy(DESKTOP_DEFAULTS))
    autonomy = migrated.get('autonomy')
    if type(autonomy) is dict:
        autonomy.setdefault('cloud_enabled', AUTONOMY_DEFAULTS['cloud_enabled'])
        autonomy.setdefault('default_quiet_minutes',
                            AUTONOMY_DEFAULTS['default_quiet_minutes'])
    return migrated


def _upgrade_v5(document):
    """Add the v6 groups and autonomy.default_quiet_minutes to a v5 document.

    The voice group was added to schema v5 after the fact, so a v5 file may
    already carry it; it must survive untouched.
    """
    migrated = _add_missing_groups(document)
    autonomy = migrated.get('autonomy')
    if type(autonomy) is dict:
        autonomy.setdefault('default_quiet_minutes',
                            AUTONOMY_DEFAULTS['default_quiet_minutes'])
    return migrated


def _upgrade_v6(document):
    """Add the v7/v8 bubble, greeting and hotkeys groups to a v6 document.

    Every value already stored stays as it is; only the missing groups are
    filled from their defaults.
    """
    return _add_missing_groups(document)


def _upgrade_v7(document):
    """Add the v8 hotkeys group and the v9 tone default to a v7 document."""
    return _add_missing_groups(document)


def _upgrade_v8(document):
    """Add the v9 tone and v10 hotkeys.chat defaults to a v8 document."""
    return _add_missing_groups(document)


def _upgrade_v9(document):
    """Add the v10 hotkeys.chat default to a v9 document."""
    return _add_missing_groups(document)


def _upgrade_v10(document):
    """Add the v11 vision group and behavior.walk_enabled to a v10 document.

    The v12 `ai` reshape comes with `_add_missing_groups`, which every older
    version converges on.
    """
    return _add_missing_groups(document)


def _upgrade_v11(document):
    """Upgrade a v11 document to the current schema.

    The v12 `ai` reshape comes with `_add_missing_groups`; the v13 `island`
    group likewise arrives there as a plain missing group, so no v13-specific
    work exists beyond the group being present in the defaults.
    """
    return _add_missing_groups(document)


def migrate_document(document):
    """Upgrade a recognized older schema; return (document, migrated)."""
    if type(document) is not dict:
        return document, False
    if (document.get('schema_version') == 1
            and document.keys() == DEFAULTS_V1.keys()):
        migrated = deepcopy(document)
        migrated['persona_id'] = DEFAULT_PERSONA_ID
        return _add_default_groups(migrated), True
    if (document.get('schema_version') == 2
            and document.keys() == DEFAULTS_V2.keys()):
        return _add_default_groups(deepcopy(document)), True
    if (document.get('schema_version') == 3
            and document.keys() == V3_TOP_LEVEL_KEYS):
        return _upgrade_v3(document), True
    if (document.get('schema_version') == 4
            and document.keys() in (V4_TOP_LEVEL_KEYS, V4_TOP_LEVEL_KEYS_WITH_VOICE)
            and type(document.get('autonomy')) is dict
            and document['autonomy'].keys() == V4_AUTONOMY_KEYS):
        return _upgrade_v4(document), True
    if (document.get('schema_version') == 5
            and document.keys() in (V5_TOP_LEVEL_KEYS, V5_TOP_LEVEL_KEYS_WITH_VOICE)):
        return _upgrade_v5(document), True
    if (document.get('schema_version') == 6
            and document.keys() == V6_TOP_LEVEL_KEYS):
        return _upgrade_v6(document), True
    if (document.get('schema_version') == 7
            and document.keys() == V7_TOP_LEVEL_KEYS):
        return _upgrade_v7(document), True
    if (document.get('schema_version') == 8
            and document.keys() == V8_TOP_LEVEL_KEYS):
        return _upgrade_v8(document), True
    if (document.get('schema_version') == 9
            and document.keys() == V9_TOP_LEVEL_KEYS):
        return _upgrade_v9(document), True
    if (document.get('schema_version') == 10
            and document.keys() == V10_TOP_LEVEL_KEYS):
        return _upgrade_v10(document), True
    if (document.get('schema_version') == 11
            and document.keys() == V11_TOP_LEVEL_KEYS):
        return _upgrade_v11(document), True
    if (document.get('schema_version') == 12
            and document.keys() == V12_TOP_LEVEL_KEYS):
        return _upgrade_v11(document), True
    if (document.get('schema_version') == 13
            and document.keys() == V13_TOP_LEVEL_KEYS):
        return _upgrade_v11(document), True
    if (document.get('schema_version') == 14
            and document.keys() == V14_TOP_LEVEL_KEYS):
        # v15 only adds the features group; `_add_missing_groups` fills it.
        return _upgrade_v11(document), True
    if (document.get('schema_version') == 15
            and document.keys() == V15_TOP_LEVEL_KEYS):
        # v16 only adds the dialogue group; `_add_missing_groups` fills it.
        return _upgrade_v11(document), True
    if (document.get('schema_version') == 16
            and document.keys() == V16_TOP_LEVEL_KEYS):
        # v17 only adds keys inside the dialogue group, which
        # `_add_missing_groups` fills without touching the stored ones.
        return _upgrade_v11(document), True
    return document, False


def atomic_write(path, content):
    """Only return after fsync + replacement; never replace the old file on failure."""
    descriptor, name = tempfile.mkstemp(prefix='.settings-', suffix='.tmp', dir=path.parent)
    temporary = Path(name)
    try:
        with os.fdopen(descriptor, 'wb') as stream:
            stream.write(content)
            stream.flush()
            os.fsync(stream.fileno())
        for attempt in range(REPLACE_ATTEMPTS):
            try:
                os.replace(temporary, path)
                return
            except OSError:
                if attempt == REPLACE_ATTEMPTS - 1:
                    raise
                time.sleep(0.025 * (attempt + 1))
    finally:
        try:
            temporary.unlink(missing_ok=True)
        except OSError:
            # A failed cleanup must not mask the original failed save.
            pass


def _deep_merge(base, patch):
    """Recursively merge partial nested groups without dropping sibling keys."""
    result = deepcopy(base)
    for key, value in patch.items():
        if isinstance(value, dict) and isinstance(result.get(key), dict):
            result[key] = _deep_merge(result[key], value)
        else:
            result[key] = deepcopy(value)
    return result


class SettingsStore:
    def __init__(self, directory):
        self.path = Path(directory) / 'settings.json'
        self.path.parent.mkdir(parents=True, exist_ok=True)
        self.warnings = []
        try:
            with self.path.open('rb') as stream:
                raw = stream.read(MAX_FRAME_BYTES + 1)
        except FileNotFoundError:
            self._settings = deepcopy(DEFAULTS)
            atomic_write(self.path, dumps(self._settings) + b'\n')
            return
        migrated_character = False
        migrated_schema = False
        try:
            if len(raw) > MAX_FRAME_BYTES:
                raise ValidationError('config too large')
            document = loads(raw)
            if (type(document) is dict and type(document.get('character_id')) is str
                    and document['character_id'] in LEGACY_CHARACTERS):
                document = {**document, 'character_id': 'godette'}
                migrated_character = True
            document, migrated_schema = migrate_document(document)
            self._settings = validate_document(document)
        except (ValueError, UnicodeError, RecursionError):
            backup = self._backup()
            defaults = deepcopy(DEFAULTS)
            atomic_write(self.path, dumps(defaults) + b'\n')
            self._settings = defaults
            self.warnings.append('Invalid settings backed up to ' + backup.name + '; defaults restored.')
            return
        if migrated_character or migrated_schema:
            atomic_write(self.path, dumps(self._settings) + b'\n')
        if migrated_character:
            self.warnings.append('Character changed to Godette; all other settings preserved.')
        if migrated_schema:
            self.warnings.append(f'Settings migrated to schema version {SCHEMA_VERSION}; '
                                 'missing defaults added.')

    def _backup(self):
        stamp = datetime.now(timezone.utc).strftime('%Y%m%dT%H%M%S.%fZ')
        backup = self.path.with_name(self.path.name + '.broken-' + stamp + '-' + uuid.uuid4().hex)
        # Copy bytes unchanged; exclusive creation prevents overwriting older backups.
        with self.path.open('rb') as source, backup.open('xb') as target:
            shutil.copyfileobj(source, target, length=64 * 1024)
            target.flush()
            os.fsync(target.fileno())
        return backup

    @property
    def settings(self):
        return deepcopy(self._settings)

    def update(self, patch):
        validated = validate_patch(patch)
        merged = deepcopy(self._settings)
        for key, value in validated.items():
            if key == 'ai':
                # `ai` is an endpoint list plus a flat projection, so a plain
                # deep merge would let either half overwrite the other. The
                # dedicated merge resolves both write paths into one endpoint.
                merged[key] = merge_ai_patch(merged.get(key) or {}, value)
            elif key in GROUP_DEFAULTS:
                merged[key] = _deep_merge(merged[key], value)
            else:
                merged[key] = value
        candidate = validate_document(merged)
        atomic_write(self.path, dumps(candidate) + b'\n')
        self._settings = candidate
        return self.settings
