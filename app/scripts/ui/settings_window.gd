extends Window

signal save_requested(patch: Dictionary)
signal recover_requested
signal retry_requested
## Emitted when the user applies a growth candidate, so the pet can react.
signal growth_applied

const MemoryPanel = preload("res://scripts/ui/memory_panel.gd")
const ExpressionPanel = preload("res://scripts/ui/expression_panel.gd")
const GrowthPanel = preload("res://scripts/ui/growth_panel.gd")
const UsagePanel = preload("res://scripts/ui/usage_panel.gd")
const Autostart = preload("res://scripts/platform/autostart.gd")
const Hotkeys = preload("res://scripts/platform/hotkeys.gd")
# The flat `ai` keys the service projects from the active endpoint, plus the
# shared budget fields that belong to the group rather than to one endpoint.
const AI_DEFAULTS := {
	"provider": "deepseek",
	"base_url": "https://api.deepseek.com",
	"chat_path": "/v1/chat/completions",
	"model": "deepseek-chat",
	"temperature": 0.8,
	"connect_timeout_ms": 5000,
	"request_timeout_ms": 30000,
	"daily_token_budget": 120000,
	"monthly_cost_budget": 15.0,
	"max_tokens": 800,
	"max_retries": 1,
	"verify_ssl": true,
	"currency": "USD",
	"input_price_per_million": 0.0,
	"output_price_per_million": 0.0,
}
# Defaults mirror service/settings.py AI_PROVIDER_DEFAULTS. One endpoint is the
# unit the user edits; the service keeps several and projects the active one
# onto the flat `ai` keys every consumer reads.
const AI_PROVIDER_DEFAULTS := {
	"name": "deepseek",
	"base_url": "https://api.deepseek.com",
	"chat_path": "/v1/chat/completions",
	"model": "deepseek-chat",
	"temperature": 0.8,
	"max_tokens": 800,
	"connect_timeout_ms": 5000,
	"request_timeout_ms": 30000,
	"max_retries": 1,
	"verify_ssl": true,
	"currency": "USD",
	"input_price_per_million": 0.0,
	"output_price_per_million": 0.0,
	"vision_model": "",
	"thinking": "auto",
	"reasoning_effort": "high",
}
# Mirrors service/settings.py THINKING_MODES / REASONING_EFFORT_MODES, plus the
# labels the user sees. `auto` sends no thinking parameter at all.
const THINKING_CHOICES := {
	"auto": "跟随模型默认",
	"enabled": "开启",
	"disabled": "关闭",
}
const REASONING_EFFORT_CHOICES := {
	"low": "低",
	"high": "高",
	"max": "最高",
}
# Mirrors service/settings.py WEB_SEARCH_ENGINES. The first four need no key.
const WEB_SEARCH_ENGINES := {
	"baidu": "百度（免 Key）",
	"bing": "Bing（免 Key）",
	"so360": "360 搜索（免 Key）",
	"duckduckgo": "DuckDuckGo（免 Key）",
	"bocha": "博查（需 Key）",
	"tavily": "Tavily（需 Key）",
}
const WEB_SEARCH_DEFAULTS := {
	"enabled": false,
	"engine": "bing",
	"max_results": 5,
	"fetch_pages": false,
}
# The schema version that introduced the endpoint list. Sending the v12 keys to
# an older service rejects the whole patch, so the AI page gates on it.
const AI_ENDPOINTS_SCHEMA := 12
const PRIVACY_DEFAULTS := {
	"log_prompts": false,
}
const MEMORY_DEFAULTS := {
	"enabled": true,
	"auto_capture": false,
	"max_injected": 5,
	"max_entry_chars": 500,
}
const MEMORY_COMPACTION_DEFAULTS := {
	"enabled": false,
	"model_compress": false,
	"daily_limit": 20,
	"min_age_days": 7,
	"max_per_run": 10,
	"protect_importance": 0.8,
}
const MEMORY_ARCHIVE_DEFAULTS := {
	"enabled": true,
	"topic_stale_days": 14,
}
const EMBEDDING_DEFAULTS := {
	"enabled": false,
	"model": "",
	"dimensions": 0,
}
const VOICE_DEFAULTS := {
	# Speech is on by default: synthesis runs on the service's speech worker, so
	# a long line no longer blocks the loop. A stored `false` in an existing
	# settings file is honoured as it is — never migrated back on. See
	# service/settings.py VOICE_DEFAULTS.
	"enabled": true,
	"voice": "",
	"rate": 0,
	"volume": 70,
}
# Mirrors service/settings.py DIALOGUE_DEFAULTS. The dialogue group is schema
# v16; an older service rejects the whole patch when it sees the key, so the
# page locks its controls and the save omits the group entirely.
#
# `roleplay_scene`/`roleplay_cast` are injected into the system prompt by the
# service and `reply_voice_enabled` only decides whether the app speaks a reply,
# so every key here is stored where it is used rather than duplicated app-side.
const DIALOGUE_DEFAULTS := {
	"roleplay_enabled": false,
	"roleplay_scene": "",
	"roleplay_cast": "",
	# On by default: before schema v16 the app wired the reply's spoken line
	# straight to the speech player, so replies that asked to be read were read.
	# This switch is the user's opt-out, not a factory-off default.
	"reply_voice_enabled": true,
	# Chat window appearance (schema v17). `wide` is the card layout; `classic`
	# is the plain-label layout the window shipped with.
	"chat_style": "wide",
	"background_mode": "solid",
	"background_image": "",
	"card_opacity": 0.84,
}
const DIALOGUE_SCHEMA := 16
const DIALOGUE_SCENE_MAX := 500
const DIALOGUE_CAST_MAX := 600
## The appearance keys arrived in schema v17 inside the same `dialogue` group.
## They are gated separately from the v16 keys: a v16 service accepts the group
## but rejects an unknown key, and it rejects the *whole patch*, so sending an
## appearance key to it would silently throw away the role-play change too.
const APPEARANCE_SCHEMA := 17
const BACKGROUND_IMAGE_MAX := 500
## Label, stored value. One list drives the combo box, the value lookup and the
## test, so a new choice cannot exist in one place and be missing from another.
const CHAT_STYLE_CHOICES := [["宽屏卡片", "wide"], ["紧凑经典", "classic"]]
const CHAT_BACKGROUND_CHOICES := [["纯色", "solid"], ["内置渐变", "theme"],
	["自定义图片", "image"]]
const CHAT_IMAGE_FILTER := "*.png, *.jpg, *.jpeg, *.webp, *.bmp"
## `ai.verify_ssl` arrived with the same v16 step as the dialogue group, so the
## page gates the TLS switch on that version: a v12-v15 service rejects an
## unknown endpoint field and would drop the whole patch.
const VERIFY_SSL_SCHEMA := 16
## The sentence under the TLS switch. Turning verification off is a real
## downgrade: anyone on the path can read and rewrite the conversation.
const VERIFY_SSL_HINT := "跳过校验后，对话内容在网络上可能被读到或被篡改。仅用于自签名的本地服务。"
# Mirrors service/settings.py EXPRESSION_TONES; expression.tone only exists
# from schema v9, and the service rejects any value outside this list.
const EXPRESSION_TONES := {
	"godette": "Godette",
	"sharp": "犀利",
	"clingy": "黏人",
	"tool": "工具感",
	"custom": "自定义",
}
const EXPRESSION_DEFAULTS := {
	"enabled": true,
	"phrases_enabled": true,
	"tone": "godette",
}
## `desktop.dnd_policy` only accepts these two; the service rejects anything else.
const DND_POLICIES := ["silent", "minimal"]
const GROWTH_DEFAULTS := {
	"enabled": false,
	"min_sessions": 3,
	"min_memories": 2,
	"max_step": 0.05,
	"cooldown_days": 7,
}
const AUTONOMY_DEFAULTS := {
	"enabled": false,
	"quiet_start": "23:00",
	"quiet_end": "08:00",
	"cloud_enabled": true,
	"default_quiet_minutes": 30,
	"min_seconds_between": 1800,
	"max_per_hour": 2,
}
# Mirrors service/settings.py BEHAVIOR_DEFAULTS (schema v6). Sent only when the
# connected service reports v6 or later; an older service rejects the group.
const BEHAVIOR_DEFAULTS := {
	"enabled": true,
	"walk_enabled": true,
}
# Mirrors service/settings.py PERFORMANCE_DEFAULTS and its ranges.
const PERFORMANCE_DEFAULTS := {
	"idle_fps": 30,
	"drag_fps": 60,
	"hidden_fps": 5,
}
const IDLE_FPS_MIN := 10
const IDLE_FPS_MAX := 60
const DRAG_FPS_MIN := 30
const DRAG_FPS_MAX := 120
const HIDDEN_FPS_MIN := 1
const HIDDEN_FPS_MAX := 15
# Defaults mirror service/settings.py BUBBLE_DEFAULTS/GREETING_DEFAULTS; the
# spin box bounds mirror _validate_bubble and _validate_greeting.
const BUBBLE_DEFAULTS := {
	"enabled": true,
	"duration_seconds": 4,
	"show_replies": true,
}
const GREETING_DEFAULTS := {
	"enabled": true,
	"on_start": true,
	"cooldown_minutes": 60,
}
const BUBBLE_DURATION_MIN := 2
const BUBBLE_DURATION_MAX := 15
const GREETING_COOLDOWN_MIN := 5
const GREETING_COOLDOWN_MAX := 1440
# Defaults mirror service/settings.py HOTKEYS_DEFAULTS; text is canonicalised
# through app/scripts/platform/hotkeys.gd before it reaches the patch.
const HOTKEYS_DEFAULTS := {
	"recover": "Ctrl+Alt+F10",
	"exit": "Ctrl+Alt+Q",
	"chat": "Ctrl+Alt+C",
}
## Offsets offered for the manual quiet action; the service accepts 5..240,
## and a stored value outside this list is kept as an extra option.
const QUIET_MINUTE_CHOICES := [15, 30, 60, 120]
# Defaults mirror service/settings.py DESKTOP_DEFAULTS. The desktop group is
# only sent when the connected service advertises schema v5 or later; an older
# service rejects the whole patch, so it must receive none of these keys.
const DESKTOP_DEFAULTS := {
	"enabled": true,
	"poll_seconds": 3,
	"idle_after_seconds": 300,
	"fullscreen_policy": "silent",
	"dnd_policy": "silent",
	"work_focus_policy": "minimal",
	"idle_policy": "gentle",
}
# Option values match the service policy vocabulary in service/behavior/proactive.py.
const FULLSCREEN_POLICIES := ["silent", "minimal"]
const WORK_FOCUS_POLICIES := ["silent", "minimal", "normal"]
const IDLE_POLICIES := ["silent", "gentle", "normal"]
# spin boxes must cover the full service range or a saved value is clamped:
# service/settings.py allows idle_after_seconds 30..86400.
const DESKTOP_IDLE_MIN := 30
const DESKTOP_IDLE_MAX := 86400
const DESKTOP_STATUS_THROTTLE_MS := 10000
const DESKTOP_LABELS := {
	"unknown": "未知",
	"do_not_disturb": "勿扰模式",
	"fullscreen": "全屏",
	"sleep_hours": "休息时段",
	"idle": "空闲",
	"active_interaction": "交互中",
	"active_work": "专注工作",
}
# Defaults mirror service/settings.py VISION_DEFAULTS. The vision group only
# exists from schema v11; a v10 or older service rejects the whole patch when it
# sees the key, so it must receive none of these.
const VISION_DEFAULTS := {
	"enabled": false,
	"model": "",
	"max_dimension": 1280,
	"proactive_interval_seconds": 1800,
	"min_seconds_between": 300,
	"max_per_day": 12,
	"change_threshold": 0.02,
	"quiet_start": "23:00",
	"quiet_end": "08:00",
}
# spin boxes must cover the full service ranges or a saved value is silently
# clamped on the way back: service/settings.py allows max_dimension 64..7680 and
# proactive_interval_seconds 60..86400.
const VISION_MAX_DIMENSION_MIN := 64
const VISION_MAX_DIMENSION_MAX := 7680
const VISION_INTERVAL_MIN := 60
const VISION_INTERVAL_MAX := 86400
const VISION_MIN_GAP_MIN := 30
const VISION_MIN_GAP_MAX := 3600
const VISION_MAX_PER_DAY_MIN := 0
const VISION_MAX_PER_DAY_MAX := 96
# The service hands `vision.model` to the provider as-is; an empty value means
# "use ai.model", which is why the placeholder names the chat model instead.
const VISION_MODEL_MAX_CHARS := 200
# Mirrors service/settings.py ISLAND_DEFAULTS. The island group is schema v13;
# an older service rejects the whole patch when it sees the key. `dock_edge` is
# deliberately not here: the island window writes it when a drag settles on an
# edge, and the settings page must never submit a value it does not own.
const ISLAND_DEFAULTS := {
	"enabled": true,
	"show_info": true,
	"show_status": true,
	"info_mode": "time",
	"custom_text": "",
	"click_action": "expand",
	"hidden_chat": true,
	"edge_dock": true,
	"hover_feedback": false,
	"card_enabled": true,
	"style": "dark",
	"accent": "blue",
	"opacity": 1.0,
	"event_effects": true,
}
const ISLAND_SCHEMA := 13
# Mirrors service/settings.py ISLAND_STYLES / ISLAND_ACCENTS.
const ISLAND_STYLES := {
	"dark": "深色",
	"light": "亮色",
	"glass": "玻璃",
}
const ISLAND_ACCENTS := {
	"blue": "蓝",
	"green": "绿",
	"purple": "紫",
	"pink": "粉",
	"orange": "橙",
}
const BALANCE_SCHEMA := 14
const BALANCE_TIER_MODES := {
	"default": "空闲 / 高峰（默认）",
	"liangwen": "梁文谷 / 梁文峰",
	"custom": "自定义",
}
const BALANCE_TIER_TEXT_MAX := 32
const BALANCE_DEFAULTS := {
	"refresh_minutes": 0,
	"tier_labels_mode": "default",
	"tier_label_peak": "",
	"tier_label_idle": "",
	"tier_color_enabled": true,
}
# Mirrors service/settings.py ISLAND_INFO_MODES / ISLAND_CLICK_ACTIONS, plus the
# labels the page shows.
const ISLAND_INFO_MODES := {
	"time": "当前时间",
	"balance": "余额数值",
	"balance_tier": "余额峰谷",
	"custom": "自定义短文本",
}
const ISLAND_CLICK_ACTIONS := {
	"expand": "展开快捷卡片",
	"toggle_pet": "切换桌宠显隐",
}
# The metric ids service/settings.py accepts, in the page's fixed checkbox
# order. The stored `metrics` list is a separate thing: its order is the
# display order, so the checkboxes only decide membership.
#
# CPU, GPU and memory are gone from the service as well as the page: the capsule
# reports the clock, network throughput, the balance and a status dot, and a
# checkbox with no sampling behind it would be a switch that does nothing.
const ISLAND_METRIC_IDS := ["network", "fps"]
const ISLAND_METRIC_LABELS := {
	"network": "网络",
	"fps": "游戏帧率（暂不可用）",
}
const ISLAND_DEFAULT_METRICS := ["network"]
const ISLAND_CUSTOM_TEXT_MAX := 40
## The privacy red line forbids reading the foreground program identity, which
## is what a frame-rate segment would need. The checkbox stays clickable; it
## simply never has a reading behind it, so the explanation is the only hint.
const ISLAND_FPS_HINT := "本项目的隐私红线不允许读取前台程序身份，该段暂不采集读数。"
## The features page: one card per module the service can gate.
##
## The list is a literal copy of service/settings.py FEATURE_IDS rather than
## something read from the handshake, because the page must render before the
## service answers — a card list built from the capabilities table would be
## empty on a disconnected window and the user would see no switches at all.
## `test_features_page.gd` pins the two lists against each other.
##
## A card is [id, group, label, description, badges]. `badges` is the reference
## page's warning line: what turning this on actually costs. It is empty for
## modules that neither go online nor read the screen.
const FEATURE_SCHEMA := 15
const FEATURE_CARDS := [
	["chat", "对话", "聊天", "发送对话、流式回复与取消。", "联网 · 按 token 计费"],
	["memory", "对话", "记忆", "长期记忆的搜索、修改、归档与压缩。", "整理时可能联网"],
	["voice", "对话", "朗读", "把回复念出来，用系统语音在本机合成。", ""],
	["expression", "对话", "台词与语气", "本地台词库、语气风格与表情短语。", ""],
	["vision", "感知", "识屏", "截图理解与主动识屏。", "联网 · 要 AI 密钥 · 读屏幕"],
	["desktop", "感知", "桌面感知", "全屏 / 免打扰 / 锁屏 / 空闲四态，决定什么时候适合说话。", "只读四种状态"],
	["island", "感知", "灵动岛", "顶部胶囊的指标与余额显示。", "余额会联网"],
	["autonomy", "感知", "主动行为", "自发问候与主动消息。", "联网 · 云端主动消息计费"],
	["state", "角色", "心情状态", "心情、精力与表情呈现。", ""],
	["growth", "角色", "性格成长", "从长期互动里提出性格调整建议，需手动批准。", ""],
	["timers", "工具", "提醒", "定时提醒，到点弹气泡。", ""],
	["usage", "工具", "用量", "Token 用量与费用报表。", ""],
	["diag", "工具", "诊断导出", "导出脱敏的诊断包，不含对话与密钥。", ""],
]
## Group order on the page. A module whose group is not listed here would
## silently lose its card, so the test pins the two sets against each other.
const FEATURE_GROUP_ORDER := ["对话", "感知", "角色", "工具"]
## The shortcuts above the cards. "推荐套件" is this project's answer to the
## reference preset: the modules that make the pet feel alive without reading
## the screen or spending money. Voice is in it because synthesis is local;
## vision and autonomy are not, because both cost money.
const FEATURE_SUITE_RECOMMENDED := ["chat", "memory", "voice", "expression",
	"state", "timers", "island", "desktop"]
const FEATURE_INFO_LINE := "关掉的是整个模块：菜单入口和后台能力一起停用。重启前已经发出的请求不受影响。"
const FEATURE_CORE_LINE := "始终开启、不可关闭：3D 渲染与动作、拖拽与点击互动、气泡显示、设置与更新。"

var tabs: TabContainer
var name_input: LineEdit
var size_slider: HSlider
var size_value: Label
var status: Label
var message: Label
var save_button: Button
var retry_button: Button
var ai_base_url: LineEdit
var ai_model: LineEdit
var ai_key: LineEdit
var ai_key_button: Button
var ai_clear_key_button: Button
var ai_test_button: Button
var ai_key_status: Label
var ai_endpoint_select: OptionButton
var ai_endpoint_add: Button
var ai_endpoint_remove: Button
var ai_vision_model: LineEdit
var ai_thinking: OptionButton
var ai_reasoning_effort: OptionButton
var web_search_enabled: CheckButton
var web_search_engine: OptionButton
var web_search_results: SpinBox
var web_search_fetch: CheckButton
var ai_temperature: HSlider
var ai_temperature_value: Label
var ai_connect_timeout: SpinBox
var ai_request_timeout: SpinBox
var ai_daily_tokens: SpinBox
var ai_monthly_budget: SpinBox
var ai_max_tokens: SpinBox
var ai_max_retries: SpinBox
## Inverted display of the selected endpoint's `verify_ssl`: a tick means
## "skip the certificate check". The endpoint stores the positive form, so the
## page never writes the inverted value itself.
var ai_verify_ssl_skip: CheckButton
## The warning that explains what skipping the check costs. Always on screen
## rather than only while the switch is on: it is the reason to leave it alone.
var ai_verify_ssl_hint: Label
var dialogue_roleplay_enabled: CheckButton
var dialogue_roleplay_scene: TextEdit
var dialogue_roleplay_cast: TextEdit
var dialogue_reply_voice: CheckButton
var dialogue_chat_style: OptionButton
var dialogue_background: OptionButton
var dialogue_image_row: HBoxContainer
var dialogue_background_image: LineEdit
var dialogue_image_browse: Button
var dialogue_image_status: Label
var dialogue_card_opacity: HSlider
var dialogue_card_opacity_value: Label
var _image_dialog: FileDialog
var ai_provider: LineEdit
var ai_chat_path: LineEdit
var ai_currency: LineEdit
var ai_input_price: SpinBox
var ai_output_price: SpinBox
var privacy_log_prompts: CheckButton
var voice_enabled: CheckButton
var memory_max_injected: SpinBox
var memory_max_entry_chars: SpinBox
var expression_enabled: CheckButton
var expression_phrases: CheckButton
var expression_tone: OptionButton
var autonomy_min_gap: SpinBox
var autonomy_max_hour: SpinBox
var desktop_poll: SpinBox
var dnd_policy: OptionButton
var memory_enabled: CheckButton
var memory_auto_capture: CheckButton
var compaction_enabled: CheckButton
var compaction_model_compress: CheckButton
var compaction_daily_limit: SpinBox
var compaction_min_age: SpinBox
var compaction_max_per_run: SpinBox
var compaction_protect: SpinBox
var archive_enabled: CheckButton
var archive_stale_days: SpinBox
var embedding_enabled: CheckButton
var embedding_model: LineEdit
var embedding_dimensions: SpinBox
var growth_enabled: CheckButton
var growth_min_sessions: SpinBox
var growth_min_memories: SpinBox
var growth_max_step: SpinBox
var growth_cooldown_days: SpinBox
var memory_panel
var expression_panel
var growth_panel
var usage_panel
var autonomy_enabled: CheckButton
var quiet_start_input: LineEdit
var quiet_end_input: LineEdit
var quiet_minutes: OptionButton
var quiet_button: Button
var autonomy_status: Label
var behavior_enabled: CheckButton
var autostart_enabled: CheckButton
var hotkey_recover: LineEdit
var hotkey_exit: LineEdit
var hotkey_chat: LineEdit
var idle_fps: SpinBox
var drag_fps: SpinBox
var hidden_fps: SpinBox
var desktop_enabled: CheckButton
var desktop_idle: SpinBox
var fullscreen_policy: OptionButton
var work_focus_policy: OptionButton
var idle_policy: OptionButton
var cloud_proactive: CheckButton
var walk_enabled: CheckButton
var desktop_state_label: Label
var bubble_enabled: CheckButton
var bubble_duration: SpinBox
var bubble_show_replies: CheckButton
var greeting_enabled: CheckButton
var greeting_on_start: CheckButton
var greeting_cooldown: SpinBox
var vision_enabled: CheckButton
var vision_model: LineEdit
var vision_max_dimension: SpinBox
var vision_interval: SpinBox
var vision_min_gap: SpinBox
var vision_max_per_day: SpinBox
var vision_quiet_start: LineEdit
var vision_quiet_end: LineEdit
var vision_status: Label
var island_enabled: CheckButton
var island_show_info: CheckButton
var island_show_status: CheckButton
var island_hidden_chat: CheckButton
var island_edge_dock: CheckButton
var island_hover_feedback: CheckButton
var island_card_enabled: CheckButton
var island_style: OptionButton
var island_accent: OptionButton
var island_opacity: HSlider
var island_event_effects: CheckButton
var balance_refresh: SpinBox
var balance_tier_mode: OptionButton
var balance_tier_peak: LineEdit
var balance_tier_idle: LineEdit
var balance_tier_color: CheckButton
var island_info_mode: OptionButton
var island_custom_text: LineEdit
var island_click_action: OptionButton
var island_metric_checks := {}
# The `island` group the page was last populated with, defaults already
# backfilled. The save patch diffs the controls against it so only the keys the
# user really changed travel; a key the user never touched is left to the
# service's stored value.
var _island_baseline := {}
## The `balance` group the page was populated with, so the patch stays partial.
var _balance_baseline := {}
# The metric order the document arrived with. The checkboxes only express
# membership, so a saved list keeps this order and appends newly ticked ids —
# otherwise a pure toggle would silently reshuffle the capsule's segments.
var _island_metric_order: Array = []
## The `features` group the page was populated with, so the patch stays partial.
## An upgraded file has no group at all, and then the baseline is the default
## list: the page would otherwise show every card off.
var _features_baseline: Array = []
# The `dialogue` group the page was populated with, defaults already backfilled.
# The save patch diffs the controls against it so a save that touched nothing
# here sends no dialogue group at all — an older service would reject it.
var _dialogue_baseline := {}

# One CheckButton per module id, keyed by id rather than by index so the page can
# address a card without depending on the section layout.
var _feature_checks := {}
var _service
var _requests := {}
var _service_state := "stopped"
var _ai_available := true
var _autonomy_available := false
var _desktop_available := true
# False once the service reported vision as missing or its group came back as
# `not_available`; saving a switch the service cannot honour would silently
# drop the choice.
var _vision_available := true
var _desktop_status_due := 0
# True once any desktop.status reply has been rendered, so the periodic
# _refresh_controls() call does not replace the rendered text with a placeholder.
var _desktop_known := false
# Values the service reported but the window has no control for. Saving must
# send them back unchanged instead of overwriting them with a constant.
# Same rule for the voice group: only `enabled` has a control, so the voice
# name, rate and volume have to travel back untouched.
var _voice_name := str(VOICE_DEFAULTS.voice)
var _voice_rate := int(VOICE_DEFAULTS.rate)
var _voice_volume := int(VOICE_DEFAULTS.volume)
# Settings schema the connected service reported. The desktop group and
# autonomy.cloud_enabled only exist from schema v5; an older service rejects
# the whole patch when it sees them.
# Settings schema the connected service reported. The desktop group and
# autonomy.cloud_enabled only exist from schema v5; an older service rejects
# the whole patch when it sees them.
var _schema_version := 0
# The settings document the page was last populated with. The endpoint dropdown
# reads it to present each endpoint's name and model without another round trip.
var _settings_document: Dictionary = {}
# Endpoints added in this editing session, keyed by their new id. They are sent
# with the patch on save rather than immediately, so abandoning the window leaves
# the stored document untouched.
var _pending_endpoints: Dictionary = {}
# Endpoint ids removed in this session. The patch teaches the service about them
# by omission: `providers` sent on save is the merged remaining set.
var _pending_removals: Dictionary = {}
# True when the previous service status was not ready, so a reconnect must
# re-query the desktop state instead of keeping the "not connected" label.
var _was_disconnected := true

func _ready() -> void:
	title = "Pet3D 设置"
	# 560 px gave the tab strip a 346 px viewport against a 2766 px AI page —
	# eight scroll screens, and the bottom of most pages was never on screen at
	# once with its own section heading. The window is taller now because the
	# content is: a settings page that cannot show one whole group at a time is
	# a list, not a page.
	size = Vector2i(860, 760)
	min_size = size
	content_scale_size = size
	content_scale_mode = Window.CONTENT_SCALE_MODE_CANVAS_ITEMS
	unfocusable = false
	transparent = false
	transparent_bg = false
	close_requested.connect(hide)
	var background := ColorRect.new()
	background.color = Color("1c2532")
	background.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(background)
	background.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	var margin := MarginContainer.new()
	margin.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	for side in ["left", "right", "top", "bottom"]:
		margin.add_theme_constant_override("margin_" + side, 18)
	add_child(margin)
	var column := VBoxContainer.new()
	column.add_theme_constant_override("separation", 8)
	margin.add_child(column)
	var heading := Label.new()
	heading.text = "让桌宠适合你的桌面"
	heading.add_theme_font_size_override("font_size", 22)
	column.add_child(heading)
	tabs = TabContainer.new()
	tabs.size_flags_vertical = Control.SIZE_EXPAND_FILL
	tabs.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	tabs.custom_minimum_size = Vector2(0, 300)
	column.add_child(tabs)
	_build_basic_page()
	_build_features_page()
	_build_ai_page()
	_build_memory_page()
	_build_expression_page()
	_build_autonomy_page()
	_build_growth_page()
	_build_usage_page()
	# A hairline between the scrolling page and the fixed footer. Without it the
	# status line reads as the last row of the page — on the rendered window it
	# sat directly under a row cut by the viewport edge, which makes a clipped
	# row look like a missing setting.
	var footer_rule := ColorRect.new()
	footer_rule.color = Color("2b3646")
	footer_rule.custom_minimum_size = Vector2(0, 1)
	footer_rule.mouse_filter = Control.MOUSE_FILTER_IGNORE
	column.add_child(footer_rule)
	status = Label.new()
	status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	status.custom_minimum_size.y = 20
	column.add_child(status)
	message = Label.new()
	message.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	message.custom_minimum_size.y = 30
	column.add_child(message)
	var buttons := HBoxContainer.new()
	column.add_child(buttons)
	save_button = Button.new()
	save_button.text = "保存设置"
	save_button.pressed.connect(_save)
	buttons.add_child(save_button)
	var recover := Button.new()
	recover.text = "找回角色"
	recover.pressed.connect(func(): recover_requested.emit())
	buttons.add_child(recover)
	retry_button = Button.new()
	retry_button.text = "重新连接"
	retry_button.pressed.connect(func(): retry_requested.emit())
	buttons.add_child(retry_button)
	var close := Button.new()
	close.text = "关闭"
	close.pressed.connect(hide)
	buttons.add_child(close)
	_bind_service()
	_refresh_controls()

func _page(title: String, node_name: String) -> VBoxContainer:
	var scroll := ScrollContainer.new()
	scroll.name = node_name
	scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	tabs.add_child(scroll)
	tabs.set_tab_title(tabs.get_tab_count() - 1, title)
	var page := VBoxContainer.new()
	page.name = "Content"
	page.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	page.add_theme_constant_override("separation", 10)
	# A row that runs exactly to the viewport edge is cut through its middle on
	# the rendered page, which reads as a broken layout rather than as "scroll
	# for more". The bottom margin makes the cut land in whitespace, so the last
	# visible row is whole.
	var bottom_gap := Control.new()
	bottom_gap.custom_minimum_size = Vector2(0, 16)
	page.add_child(bottom_gap)
	scroll.add_child(page)
	return page

## The 功能 page: an explanation, three shortcuts, then one card per module.
##
## Cards rather than rows because a module switch is not a per-key preference —
## one key holds a whole set, and a `_row()` with a label on the left would invite
## the reader to think each module has its own setting. The card also has room
## for the cost line, which a one-line row cannot carry.
##
## The page goes second in the tab strip, right after 基础: it is a map of what
## the app does, so it should be reachable before the reader drills into any one
## feature's tuning.
func _build_features_page() -> void:
	var page := _page("功能", "FeaturesPage")
	var info := Label.new()
	info.text = FEATURE_INFO_LINE
	info.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	page.add_child(info)
	var shortcuts := HBoxContainer.new()
	for entry in [["推荐套件", _features_apply_recommended],
			["全部开启", _features_enable_all],
			["全部关闭", _features_disable_all]]:
		var button := Button.new()
		button.text = str(entry[0])
		button.pressed.connect(entry[1])
		shortcuts.add_child(button)
	page.add_child(shortcuts)
	# One section per group, in FEATURE_GROUP_ORDER. Cards are built from
	# FEATURE_CARDS rather than from the id order so the page never shows a
	# section whose heading has no card under it.
	for group in FEATURE_GROUP_ORDER:
		var cards := _feature_cards_in(group)
		if cards.is_empty():
			continue
		_section(page, str(group))
		for card in cards:
			_build_feature_card(page, card)
	var core := Label.new()
	core.text = FEATURE_CORE_LINE
	core.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	core.add_theme_color_override("font_color", Color("8b98a8"))
	page.add_child(core)

## The cards of one group, in FEATURE_CARDS order.
##
## Split out so the test can assert the grouping without walking the node tree:
## a card in an unknown group would be dropped silently, and this is the one
## place that decision is made.
static func _feature_cards_in(group: String) -> Array:
	var result: Array = []
	for card in FEATURE_CARDS:
		if str(card[1]) == group:
			result.append(card)
	return result

func _build_feature_card(page: VBoxContainer, card: Array) -> void:
	# A card needs a visible boundary, not just whitespace. On the rendered page
	# the description of one module ran straight into the title of the next, and
	# a reader could not tell where one switch ended — the cost line and the
	# toggle are on the same row, so nothing else marks the boundary either.
	var frame := PanelContainer.new()
	var frame_style := StyleBoxFlat.new()
	frame_style.bg_color = Color("202b3a")
	frame_style.set_corner_radius_all(6)
	frame_style.content_margin_left = 10
	frame_style.content_margin_right = 10
	frame_style.content_margin_top = 6
	frame_style.content_margin_bottom = 8
	frame.add_theme_stylebox_override("panel", frame_style)
	frame.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var box := VBoxContainer.new()
	box.name = "CardBody"
	box.add_theme_constant_override("separation", 2)
	frame.add_child(box)
	page.add_child(frame)
	var head := HBoxContainer.new()
	var title := Label.new()
	title.text = str(card[2])
	title.add_theme_font_size_override("font_size", 16)
	title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	head.add_child(title)
	# The cost line sits at the head, not under the description: it is the
	# sentence that decides whether a module is worth switching on, and a hint
	# line under a long description is the part readers skip.
	var badges := str(card[4])
	if not badges.is_empty():
		var badge := Label.new()
		badge.text = badges
		badge.add_theme_color_override("font_color", Color("d8a657"))
		head.add_child(badge)
	var check := CheckButton.new()
	check.text = "启用"
	check.toggled.connect(func(_on: bool): _refresh_features_controls())
	head.add_child(check)
	box.add_child(head)
	var desc := Label.new()
	desc.text = str(card[3])
	desc.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	desc.add_theme_color_override("font_color", Color("8b98a8"))
	box.add_child(desc)
	_feature_checks[str(card[0])] = check

## The `features.enabled` list the checkboxes currently describe, in card order.
##
## Order is the page's, not the stored one: the service treats the list as a set
## (a module is on or off), and a saved list that matched the page is easier to
## diff against the baseline than one reshuffled by the previous save.
func _features_value() -> Array:
	var result: Array = []
	for card in FEATURE_CARDS:
		var id := str(card[0])
		if _feature_checks.has(id) and (_feature_checks[id] as CheckButton).button_pressed:
			result.append(id)
	return result

func _features_populate(stored: Variant) -> void:
	var enabled: Array = []
	if stored is Array:
		# Unknown ids are dropped rather than kept: the service rejects them, so
		# keeping one would only build a patch that cannot be saved. A module this
		# build does not know about simply has no card to show it on.
		for item in stored:
			var id := str(item)
			if FEATURE_CARDS_IDS.has(id) and not enabled.has(id):
				enabled.append(id)
	else:
		# No group at all: an upgraded document. Show every card on, which is
		# what the service does with an absent group.
		enabled = FEATURE_CARDS_IDS.duplicate()
	_features_baseline = enabled.duplicate()
	for card in FEATURE_CARDS:
		var id := str(card[0])
		(_feature_checks[id] as CheckButton).button_pressed = enabled.has(id)
	_refresh_features_controls()

## The ids of every card, kept as a class-level constant so the membership test
## above is one lookup instead of a scan over FEATURE_CARDS per stored item.
const FEATURE_CARDS_IDS := ["chat", "memory", "voice", "expression", "vision",
	"desktop", "island", "autonomy", "state", "growth", "timers", "usage", "diag"]

## The `features` patch: the whole list, and only when it differs from what the
## page was populated with. A set is one value, so a single switch cannot be
## patched without resending the rest.
func _features_patch() -> Dictionary:
	if _features_baseline.is_empty():
		return {}
	var current := _features_value()
	if current == _features_baseline:
		return {}
	return {"enabled": current}

func _features_apply_recommended() -> void:
	_features_set(FEATURE_SUITE_RECOMMENDED)

func _features_enable_all() -> void:
	_features_set(FEATURE_CARDS_IDS)

func _features_disable_all() -> void:
	_features_set([])

## Writes one set into the checkboxes. `toggled` would fire once per box and
## each handler would refresh the page, so the signals are muted for the bulk
## write and the refresh happens once at the end.
func _features_set(enabled: Array) -> void:
	for card in FEATURE_CARDS:
		var id := str(card[0])
		var check: CheckButton = _feature_checks[id]
		check.set_pressed_no_signal(enabled.has(id))
	_refresh_features_controls()

func _refresh_features_controls() -> void:
	if _feature_checks.is_empty():
		return
	var ready := _service != null and _service_state == "ready"
	var features_ready := ready and _supports_schema(FEATURE_SCHEMA)
	for card in FEATURE_CARDS:
		var check: CheckButton = _feature_checks[str(card[0])]
		check.disabled = not features_ready
		# A module that cannot answer at all is still switchable: the switch is
		# about the module, and `available: false` in the handshake can also mean
		# the user switched it off, so greying the card would be circular.

func _build_basic_page() -> void:
	var page := _page("基础", "BasicPage")
	name_input = LineEdit.new()
	name_input.max_length = 80
	_row(page, "称呼", name_input)
	var slider_row := HBoxContainer.new()
	size_slider = HSlider.new()
	size_slider.min_value = 0.5
	size_slider.max_value = 2.0
	size_slider.step = 0.05
	size_slider.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	size_value = Label.new()
	size_value.custom_minimum_size.x = 64
	slider_row.add_child(size_slider)
	slider_row.add_child(size_value)
	size_slider.value_changed.connect(func(value: float): size_value.text = "%d%%" % roundi(value * 100))
	_row(page, "显示大小", slider_row)
	autostart_enabled = CheckButton.new()
	autostart_enabled.text = "登录 Windows 后自动启动"
	_row(page, "开机自启", autostart_enabled)
	_section(page, "全局热键")
	hotkey_recover = LineEdit.new()
	hotkey_recover.max_length = 40
	hotkey_recover.placeholder_text = HOTKEYS_DEFAULTS.recover
	_row(page, "找回桌宠", hotkey_recover)
	hotkey_exit = LineEdit.new()
	hotkey_exit.max_length = 40
	hotkey_exit.placeholder_text = HOTKEYS_DEFAULTS.exit
	_row(page, "退出", hotkey_exit)
	hotkey_chat = LineEdit.new()
	hotkey_chat.max_length = 40
	hotkey_chat.placeholder_text = HOTKEYS_DEFAULTS.chat
	_row(page, "打开聊天", hotkey_chat)
	_section(page, "性能")
	idle_fps = _spin(IDLE_FPS_MIN, IDLE_FPS_MAX, 1)
	_row(page, "待机帧率", idle_fps)
	drag_fps = _spin(DRAG_FPS_MIN, DRAG_FPS_MAX, 1)
	_row(page, "拖拽帧率", drag_fps)
	hidden_fps = _spin(HIDDEN_FPS_MIN, HIDDEN_FPS_MAX, 1)
	_row(page, "隐藏帧率", hidden_fps)
	_build_island_section(page)
	_build_balance_section(page)

## The island section lives on the basic page rather than in a tab of its own:
## the tab strip is already seven pages wide, and these are five switches plus
## three short selectors, not a workflow of their own.
##
## `dock_edge` deliberately has no control. The capsule writes it when a drag
## settles against an edge, and a settings page that showed it could overwrite
## the position the user just dragged to.
func _build_island_section(page: VBoxContainer) -> void:
	_section(page, "灵动岛")
	island_enabled = CheckButton.new()
	# Three lines used to say 灵动岛: the group heading, this row label, and the
	# toggle text. The row now names what the switch does and the toggle says
	# which way it is pointing.
	island_enabled.text = "在桌面顶部显示"
	island_enabled.toggled.connect(func(_on: bool): _refresh_island_controls())
	_row(page, "顶部胶囊", island_enabled)
	island_show_info = CheckButton.new()
	island_show_info.text = "显示主信息"
	_row(page, "主信息", island_show_info)
	island_show_status = CheckButton.new()
	island_show_status.text = "显示状态点"
	_row(page, "状态点", island_show_status)
	island_info_mode = OptionButton.new()
	for value in ISLAND_INFO_MODES.keys():
		island_info_mode.add_item(ISLAND_INFO_MODES[value])
		island_info_mode.set_item_metadata(island_info_mode.item_count - 1, value)
	island_info_mode.item_selected.connect(func(_index: int): _refresh_island_controls())
	_row(page, "主信息内容", island_info_mode)
	island_custom_text = LineEdit.new()
	island_custom_text.max_length = ISLAND_CUSTOM_TEXT_MAX
	island_custom_text.placeholder_text = "例如：专注中"
	_row(page, "自定义文本", island_custom_text)
	var metrics_label := Label.new()
	metrics_label.text = "指标（勾选的段会显示在灵动岛上）"
	page.add_child(metrics_label)
	for id in ISLAND_METRIC_IDS:
		var box := CheckBox.new()
		box.text = str(ISLAND_METRIC_LABELS[id])
		box.toggled.connect(func(_on: bool): _refresh_island_controls())
		page.add_child(box)
		island_metric_checks[id] = box
		if id == "fps":
			# Not disabled: the id is legal, the segment is simply never fed a
			# reading. Locking the checkbox would hide the choice the service
			# accepts, so the hint line says why the numbers stay blank.
			var hint := Label.new()
			hint.text = ISLAND_FPS_HINT
			hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			hint.add_theme_color_override("font_color", Color("8b98a8"))
			page.add_child(hint)
	island_click_action = OptionButton.new()
	for value in ISLAND_CLICK_ACTIONS.keys():
		island_click_action.add_item(ISLAND_CLICK_ACTIONS[value])
		island_click_action.set_item_metadata(island_click_action.item_count - 1, value)
	_row(page, "单击行为", island_click_action)
	island_hidden_chat = CheckButton.new()
	island_hidden_chat.text = "桌宠隐藏时单击岛弹对话"
	_row(page, "隐藏时弹对话", island_hidden_chat)
	island_edge_dock = CheckButton.new()
	island_edge_dock.text = "拖到屏幕边缘收成细条"
	_row(page, "边缘停靠", island_edge_dock)
	island_hover_feedback = CheckButton.new()
	# Not "放大了": hovering no longer changes the capsule's size, only how bright
	# its slab is. Saying it grows would describe the behaviour that made the
	# island look like it was fleeing the pointer.
	island_hover_feedback.text = "鼠标悬停时略亮一点（不改变大小）"
	island_hover_feedback.toggled.connect(func(_on: bool): _refresh_island_controls())
	_row(page, "悬停反馈", island_hover_feedback)
	island_card_enabled = CheckButton.new()
	island_card_enabled.text = "单击时展开详情卡片"
	island_card_enabled.toggled.connect(func(_on: bool): _refresh_island_controls())
	_row(page, "详情卡片", island_card_enabled)
	island_style = OptionButton.new()
	for value in ISLAND_STYLES.keys():
		island_style.add_item(ISLAND_STYLES[value])
		island_style.set_item_metadata(island_style.item_count - 1, value)
	_row(page, "配色风格", island_style)
	island_accent = OptionButton.new()
	for value in ISLAND_ACCENTS.keys():
		island_accent.add_item(ISLAND_ACCENTS[value])
		island_accent.set_item_metadata(island_accent.item_count - 1, value)
	_row(page, "主题色", island_accent)
	island_opacity = HSlider.new()
	island_opacity.min_value = 40
	island_opacity.max_value = 100
	island_opacity.step = 5
	island_opacity.value = 100
	island_opacity.custom_minimum_size = Vector2i(180, 0)
	_row(page, "不透明度（%）", island_opacity)
	island_event_effects = CheckButton.new()
	island_event_effects.text = "回复到达与峰谷切换时弹一下"
	_row(page, "事件动效", island_event_effects)

## The balance and price-window section: five rows, the same five the reference
## project ships. There is no "service availability" switch because availability
## is a field the provider returns, not something a user configures.
func _build_balance_section(page: VBoxContainer) -> void:
	_section(page, "余额与服务状态")
	balance_refresh = SpinBox.new()
	balance_refresh.min_value = 0
	balance_refresh.max_value = 1440
	balance_refresh.step = 5
	balance_refresh.suffix = " 分钟"
	balance_refresh.custom_minimum_size = Vector2i(140, 0)
	balance_refresh.tooltip_text = "0 表示关闭后台刷新；余额仍会在切到余额模式时手动查询一次。"
	_row(page, "余额自动刷新", balance_refresh)
	balance_tier_mode = OptionButton.new()
	for value in BALANCE_TIER_MODES.keys():
		balance_tier_mode.add_item(BALANCE_TIER_MODES[value])
		balance_tier_mode.set_item_metadata(balance_tier_mode.item_count - 1, value)
	balance_tier_mode.item_selected.connect(func(_index: int): _refresh_balance_controls())
	_row(page, "高峰 / 空闲时段提示", balance_tier_mode)
	balance_tier_peak = LineEdit.new()
	balance_tier_peak.max_length = BALANCE_TIER_TEXT_MAX
	balance_tier_peak.placeholder_text = "高峰文本，例如：梁文峰"
	_row(page, "高峰自定义文本", balance_tier_peak)
	balance_tier_idle = LineEdit.new()
	balance_tier_idle.max_length = BALANCE_TIER_TEXT_MAX
	balance_tier_idle.placeholder_text = "空闲文本，例如：梁文谷"
	_row(page, "空闲自定义文本", balance_tier_idle)
	balance_tier_color = CheckButton.new()
	balance_tier_color.text = "高峰显示红色、低谷显示绿色"
	_row(page, "峰谷提示颜色", balance_tier_color)


func _build_ai_page() -> void:
	var page := _page("AI", "AiPage")
	_section(page, "API 列表")
	var endpoint_row := HBoxContainer.new()
	ai_endpoint_select = OptionButton.new()
	ai_endpoint_select.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	ai_endpoint_select.item_selected.connect(_on_endpoint_selected)
	endpoint_row.add_child(ai_endpoint_select)
	ai_endpoint_add = Button.new()
	ai_endpoint_add.text = "新建"
	ai_endpoint_add.tooltip_text = "复制当前 API 另存为一个新端点"
	ai_endpoint_add.pressed.connect(_on_endpoint_add)
	endpoint_row.add_child(ai_endpoint_add)
	ai_endpoint_remove = Button.new()
	ai_endpoint_remove.text = "删除"
	ai_endpoint_remove.tooltip_text = "至少保留一个 API"
	ai_endpoint_remove.pressed.connect(_on_endpoint_remove)
	endpoint_row.add_child(ai_endpoint_remove)
	row_with_label(page, "当前 API", endpoint_row)
	ai_provider = LineEdit.new()
	ai_provider.max_length = 64
	ai_provider.placeholder_text = "deepseek"
	_row(page, "提供方标记", ai_provider)
	ai_base_url = LineEdit.new()
	ai_base_url.max_length = 2048
	_row(page, "服务地址", ai_base_url)
	ai_chat_path = LineEdit.new()
	ai_chat_path.max_length = 512
	ai_chat_path.placeholder_text = "/v1/chat/completions"
	_row(page, "请求路径", ai_chat_path)
	ai_model = LineEdit.new()
	ai_model.max_length = 200
	_row(page, "模型", ai_model)
	ai_vision_model = LineEdit.new()
	ai_vision_model.max_length = 200
	ai_vision_model.placeholder_text = "留空则用上面的模型"
	_row(page, "识图模型", ai_vision_model)
	var key_row := HBoxContainer.new()
	ai_key = LineEdit.new()
	ai_key.secret = true
	ai_key.placeholder_text = "输入 API Key（不写入设置文件）"
	ai_key.max_length = 4096
	ai_key.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	key_row.add_child(ai_key)
	ai_key_button = Button.new()
	ai_key_button.text = "保存密钥"
	ai_key_button.pressed.connect(_save_key)
	key_row.add_child(ai_key_button)
	ai_clear_key_button = Button.new()
	ai_clear_key_button.text = "清除"
	ai_clear_key_button.pressed.connect(_clear_key)
	key_row.add_child(ai_clear_key_button)
	row_with_label(page, "API Key", key_row)
	var temperature_row := HBoxContainer.new()
	ai_temperature = HSlider.new()
	ai_temperature.min_value = 0.0
	ai_temperature.max_value = 2.0
	ai_temperature.step = 0.05
	ai_temperature.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	ai_temperature_value = Label.new()
	ai_temperature_value.custom_minimum_size.x = 48
	temperature_row.add_child(ai_temperature)
	temperature_row.add_child(ai_temperature_value)
	ai_temperature.value_changed.connect(func(value: float): ai_temperature_value.text = "%.2f" % value)
	_row(page, "温度", temperature_row)
	ai_connect_timeout = _spin(1000, 600000, 500)
	_row(page, "连接超时（毫秒）", ai_connect_timeout)
	ai_request_timeout = _spin(1000, 600000, 1000)
	_row(page, "请求超时（毫秒）", ai_request_timeout)
	ai_daily_tokens = _spin(0, 100000000, 1000)
	_row(page, "每日 Token 预算", ai_daily_tokens)
	ai_monthly_budget = _spin(0, 1000000000, 0.5)
	_row(page, "每月费用预算", ai_monthly_budget)
	ai_max_tokens = _spin(1, 32768, 1)
	_row(page, "单次回复上限（tokens）", ai_max_tokens)
	ai_max_retries = _spin(0, 10, 1)
	_row(page, "失败重试次数", ai_max_retries)
	_section(page, "场景扮演")
	dialogue_roleplay_enabled = CheckButton.new()
	dialogue_roleplay_enabled.text = "启用场景扮演"
	dialogue_roleplay_enabled.toggled.connect(func(_on: bool): _refresh_dialogue_controls())
	_row(page, "场景扮演", dialogue_roleplay_enabled)
	dialogue_roleplay_scene = _multiline(DIALOGUE_SCENE_MAX, 80)
	dialogue_roleplay_scene.placeholder_text = "把场景说清楚，例如：雨夜的便利店，柜台后只有你们两个。"
	_row(page, "场景描述", dialogue_roleplay_scene)
	dialogue_roleplay_cast = _multiline(DIALOGUE_CAST_MAX, 110)
	dialogue_roleplay_cast.placeholder_text = "可选。列出场上人物与各自的身份关系，例如：你——常来的客人；我——夜班店员。"
	_row(page, "在场人物", dialogue_roleplay_cast)
	_section(page, "回复朗读")
	dialogue_reply_voice = CheckButton.new()
	dialogue_reply_voice.text = "念出助手回复"
	_row(page, "念出助手回复", dialogue_reply_voice)
	_section(page, "对话窗口外观")
	dialogue_chat_style = OptionButton.new()
	for choice in CHAT_STYLE_CHOICES:
		dialogue_chat_style.add_item(choice[0])
		dialogue_chat_style.set_item_metadata(dialogue_chat_style.item_count - 1,
			choice[1])
	dialogue_chat_style.item_selected.connect(func(_index: int):
		_refresh_dialogue_controls())
	_row(page, "窗口样式", dialogue_chat_style)
	dialogue_background = OptionButton.new()
	for choice in CHAT_BACKGROUND_CHOICES:
		dialogue_background.add_item(choice[0])
		dialogue_background.set_item_metadata(dialogue_background.item_count - 1,
			choice[1])
	dialogue_background.item_selected.connect(func(_index: int):
		_refresh_dialogue_controls())
	_row(page, "对话背景", dialogue_background)
	dialogue_image_row = HBoxContainer.new()
	dialogue_background_image = LineEdit.new()
	dialogue_background_image.placeholder_text = "本地图片路径，只读取，不上传"
	dialogue_background_image.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	dialogue_background_image.text_changed.connect(func(_text: String):
		_refresh_dialogue_controls())
	dialogue_image_row.add_child(dialogue_background_image)
	dialogue_image_browse = Button.new()
	dialogue_image_browse.text = "浏览…"
	dialogue_image_browse.pressed.connect(_pick_background_image)
	dialogue_image_row.add_child(dialogue_image_browse)
	_row(page, "背景图片", dialogue_image_row)
	dialogue_image_status = Label.new()
	dialogue_image_status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	dialogue_image_status.add_theme_color_override("font_color", Color("d8a657"))
	page.add_child(dialogue_image_status)
	var opacity_box := HBoxContainer.new()
	dialogue_card_opacity = HSlider.new()
	dialogue_card_opacity.min_value = 0.0
	dialogue_card_opacity.max_value = 1.0
	dialogue_card_opacity.step = 0.01
	dialogue_card_opacity.custom_minimum_size = Vector2(180, 0)
	dialogue_card_opacity.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	dialogue_card_opacity.value_changed.connect(func(_value: float):
		dialogue_card_opacity_value.text = "%d%%" % int(roundf(
			float(dialogue_card_opacity.value) * 100.0)))
	opacity_box.add_child(dialogue_card_opacity)
	dialogue_card_opacity_value = Label.new()
	dialogue_card_opacity_value.text = "84%"
	opacity_box.add_child(dialogue_card_opacity_value)
	_row(page, "卡片不透明度", opacity_box)
	_section(page, "证书")
	ai_verify_ssl_skip = CheckButton.new()
	ai_verify_ssl_skip.text = "跳过 SSL 证书校验"
	_row(page, "跳过校验", ai_verify_ssl_skip)
	ai_verify_ssl_hint = Label.new()
	ai_verify_ssl_hint.text = VERIFY_SSL_HINT
	ai_verify_ssl_hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	ai_verify_ssl_hint.add_theme_color_override("font_color", Color("d8a657"))
	page.add_child(ai_verify_ssl_hint)
	_section(page, "深度思考")
	ai_thinking = OptionButton.new()
	for value in THINKING_CHOICES.keys():
		ai_thinking.add_item(THINKING_CHOICES[value])
		ai_thinking.set_item_metadata(ai_thinking.item_count - 1, value)
	ai_thinking.item_selected.connect(func(_index: int): _refresh_thinking_controls())
	_row(page, "思考模式", ai_thinking)
	ai_reasoning_effort = OptionButton.new()
	for value in REASONING_EFFORT_CHOICES.keys():
		ai_reasoning_effort.add_item(REASONING_EFFORT_CHOICES[value])
		ai_reasoning_effort.set_item_metadata(ai_reasoning_effort.item_count - 1, value)
	_row(page, "思考强度", ai_reasoning_effort)
	_section(page, "联网搜索")
	web_search_enabled = CheckButton.new()
	web_search_enabled.text = "回答前先联网查资料"
	web_search_enabled.toggled.connect(func(_on: bool): _refresh_web_search_controls())
	_row(page, "联网", web_search_enabled)
	web_search_engine = OptionButton.new()
	for value in WEB_SEARCH_ENGINES.keys():
		web_search_engine.add_item(WEB_SEARCH_ENGINES[value])
		web_search_engine.set_item_metadata(web_search_engine.item_count - 1, value)
	_row(page, "搜索引擎", web_search_engine)
	web_search_results = _spin(1, 10, 1)
	_row(page, "每条结果数", web_search_results)
	web_search_fetch = CheckButton.new()
	web_search_fetch.text = "读取网页正文（更准，更慢）"
	_row(page, "抓正文", web_search_fetch)
	_section(page, "计费")
	ai_currency = LineEdit.new()
	ai_currency.max_length = 3
	ai_currency.placeholder_text = "USD"
	_row(page, "币种", ai_currency)
	ai_input_price = _spin(0.0, 1000000.0, 0.01)
	_row(page, "输入价 / 百万 token", ai_input_price)
	ai_output_price = _spin(0.0, 1000000.0, 0.01)
	_row(page, "输出价 / 百万 token", ai_output_price)
	_section(page, "语音")
	voice_enabled = CheckButton.new()
	voice_enabled.text = "朗读回复"
	_row(page, "朗读", voice_enabled)
	_section(page, "隐私")
	privacy_log_prompts = CheckButton.new()
	privacy_log_prompts.text = "把完整提示词写进诊断日志"
	_row(page, "提示词日志", privacy_log_prompts)
	_section(page, "向量索引")
	embedding_enabled = CheckButton.new()
	embedding_enabled.text = "启用向量索引"
	# The row label repeats the section heading verbatim if it is left as
	# 向量索引; the toggle's own text already says what it turns on, so the
	# label is what the setting *is*, not its name.
	_row(page, "语义检索", embedding_enabled)
	embedding_model = LineEdit.new()
	embedding_model.max_length = 200
	embedding_model.placeholder_text = "例如 text-embedding-3-small"
	_row(page, "嵌入模型", embedding_model)
	embedding_dimensions = _spin(0, 4096, 1)
	_row(page, "向量维度", embedding_dimensions)
	var ai_actions := HBoxContainer.new()
	ai_test_button = Button.new()
	ai_test_button.text = "测试连接"
	ai_test_button.pressed.connect(_test_key)
	ai_actions.add_child(ai_test_button)
	ai_key_status = Label.new()
	ai_key_status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	ai_key_status.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	ai_actions.add_child(ai_key_status)
	page.add_child(ai_actions)

func _build_memory_page() -> void:
	var page := _page("记忆", "MemoryPage")
	memory_enabled = CheckButton.new()
	memory_enabled.text = "启用记忆"
	_row(page, "记忆", memory_enabled)
	memory_auto_capture = CheckButton.new()
	memory_auto_capture.text = "自动记录对话"
	_row(page, "自动记录", memory_auto_capture)
	memory_max_injected = _spin(0, 50, 1)
	_row(page, "每轮注入条数", memory_max_injected)
	memory_max_entry_chars = _spin(1, 100000, 1)
	_row(page, "单条最大字数", memory_max_entry_chars)
	_section(page, "整理与归档")
	compaction_enabled = CheckButton.new()
	compaction_enabled.text = "启用记忆整理"
	_row(page, "记忆整理", compaction_enabled)
	compaction_model_compress = CheckButton.new()
	compaction_model_compress.text = "使用模型压缩正文"
	_row(page, "模型压缩", compaction_model_compress)
	compaction_daily_limit = _spin(0, 10000, 1)
	_row(page, "每日上限", compaction_daily_limit)
	compaction_min_age = _spin(0, 3650, 1)
	_row(page, "最小保留天数", compaction_min_age)
	compaction_max_per_run = _spin(1, 100, 1)
	_row(page, "每次最多整理", compaction_max_per_run)
	compaction_protect = _spin(0.0, 1.0, 0.05)
	_row(page, "保护重要度", compaction_protect)
	archive_enabled = CheckButton.new()
	archive_enabled.text = "自动归档陈旧主题"
	_row(page, "自动归档", archive_enabled)
	archive_stale_days = _spin(1, 3650, 1)
	_row(page, "陈旧天数", archive_stale_days)
	memory_panel = MemoryPanel.new()
	memory_panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	page.add_child(memory_panel)

func _build_expression_page() -> void:
	var page := _page("表达", "ExpressionPage")
	expression_enabled = CheckButton.new()
	expression_enabled.text = "启用表达（表情与语气）"
	_row(page, "表达", expression_enabled)
	expression_phrases = CheckButton.new()
	expression_phrases.text = "启用台词库（仅本地兜底）"
	expression_phrases.tooltip_text = "关闭后只是不再使用本地台词库；云端主动消息仍会发送。要完全关闭主动消息，请到「自动化与联动」页关闭总开关。"
	_row(page, "台词库", expression_phrases)
	expression_tone = OptionButton.new()
	for tone in EXPRESSION_TONES:
		expression_tone.add_item(str(EXPRESSION_TONES[tone]))
		expression_tone.set_item_metadata(expression_tone.item_count - 1, str(tone))
	_row(page, "口吻", expression_tone)
	expression_panel = ExpressionPanel.new()
	expression_panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	page.add_child(expression_panel)

func _build_autonomy_page() -> void:
	# The reference project's first-level 自动化与联动 page, cut down to what this
	# build actually has: quiet hours and the manual quiet action, proactive
	# behaviour pacing, vision cadence, the desktop policies, and the bubble and
	# greeting. There is no todo or agent-link module here, so those cards from
	# the reference page are deliberately absent rather than stubbed.
	#
	# The page keeps the 主动 tab slot (sixth) so the tab count stays eight and
	# every automation control lives in exactly one place. `behavior_enabled`
	# moves here with `walk_enabled`: the whole `behavior` group sits together,
	# and leaving one switch behind would be the two-entry-points problem the
	# move exists to avoid.
	var page := _page("自动化与联动", "AutomationPage")
	_section(page, "主动行为")
	autonomy_enabled = CheckButton.new()
	# The row label repeats the section heading and the toggle's own text if it
	# stays 主动行为; on the rendered page that read as three lines saying the
	# same thing. The label says what the switch does to the pet, not what the
	# switch is called.
	autonomy_enabled.text = "让桌宠自己开口"
	_row(page, "主动开口", autonomy_enabled)
	cloud_proactive = CheckButton.new()
	cloud_proactive.text = "使用云端生成主动消息"
	_row(page, "云端主动消息", cloud_proactive)
	autonomy_min_gap = _spin(0, 86400, 60)
	_row(page, "两次主动最小间隔（秒）", autonomy_min_gap)
	autonomy_max_hour = _spin(0, 1000, 1)
	_row(page, "每小时最多几次", autonomy_max_hour)
	quiet_start_input = LineEdit.new()
	quiet_start_input.max_length = 5
	quiet_start_input.placeholder_text = "HH:MM"
	_row(page, "安静开始", quiet_start_input)
	quiet_end_input = LineEdit.new()
	quiet_end_input.max_length = 5
	quiet_end_input.placeholder_text = "HH:MM"
	_row(page, "安静结束", quiet_end_input)
	_section(page, "免打扰")
	quiet_minutes = OptionButton.new()
	for minutes in QUIET_MINUTE_CHOICES:
		quiet_minutes.add_item("%d 分钟" % minutes)
		quiet_minutes.set_item_metadata(quiet_minutes.item_count - 1, minutes)
	_row(page, "安静时长", quiet_minutes)
	var quiet_row := HBoxContainer.new()
	quiet_button = Button.new()
	quiet_button.text = "进入安静模式"
	quiet_button.pressed.connect(_set_quiet)
	quiet_row.add_child(quiet_button)
	autonomy_status = Label.new()
	autonomy_status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	autonomy_status.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	quiet_row.add_child(autonomy_status)
	page.add_child(quiet_row)
	_section(page, "自主行为")
	behavior_enabled = CheckButton.new()
	# Same repeat as 主动行为 above: the heading, the row label and the toggle
	# text all said 自主行为. The row now names the behaviour, the toggle says
	# what it allows.
	behavior_enabled.text = "让它自己走动、演动作"
	_row(page, "走动与动作", behavior_enabled)
	walk_enabled = CheckButton.new()
	walk_enabled.text = "允许自主行走"
	_row(page, "自主行走", walk_enabled)
	_section(page, "桌面感知")
	desktop_enabled = CheckButton.new()
	desktop_enabled.text = "根据屏幕状态决定何时不说话"
	_row(page, "桌面感知", desktop_enabled)
	desktop_idle = _spin(DESKTOP_IDLE_MIN, DESKTOP_IDLE_MAX, 1)
	_row(page, "空闲判定秒数", desktop_idle)
	desktop_poll = _spin(1, 60, 1)
	_row(page, "采样间隔（秒）", desktop_poll)
	dnd_policy = _policy_option(["静默", "仅关怀"], DND_POLICIES)
	_row(page, "系统免打扰时", dnd_policy)
	fullscreen_policy = _policy_option(["静默", "仅关怀"], FULLSCREEN_POLICIES)
	_row(page, "全屏时", fullscreen_policy)
	work_focus_policy = _policy_option(["静默", "仅关怀", "正常"], WORK_FOCUS_POLICIES)
	_row(page, "专注工作时", work_focus_policy)
	idle_policy = _policy_option(["静默", "温和", "正常"], IDLE_POLICIES)
	_row(page, "空闲时", idle_policy)
	desktop_state_label = Label.new()
	desktop_state_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	desktop_state_label.text = "当前：—"
	page.add_child(desktop_state_label)
	_section(page, "识屏（截图理解）")
	vision_enabled = CheckButton.new()
	vision_enabled.text = "允许拍照看屏幕"
	_row(page, "识屏", vision_enabled)
	vision_model = LineEdit.new()
	vision_model.max_length = VISION_MODEL_MAX_CHARS
	vision_model.placeholder_text = "留空则用上面的聊天模型"
	_row(page, "识屏模型", vision_model)
	vision_max_dimension = _spin(VISION_MAX_DIMENSION_MIN, VISION_MAX_DIMENSION_MAX, 1)
	_row(page, "截图最长边（像素）", vision_max_dimension)
	vision_interval = _spin(VISION_INTERVAL_MIN, VISION_INTERVAL_MAX, 60)
	_row(page, "主动识屏间隔（秒）", vision_interval)
	vision_min_gap = _spin(VISION_MIN_GAP_MIN, VISION_MIN_GAP_MAX, 30)
	_row(page, "两次识屏最小间隔（秒）", vision_min_gap)
	vision_max_per_day = _spin(VISION_MAX_PER_DAY_MIN, VISION_MAX_PER_DAY_MAX, 1)
	_row(page, "每天最多几次", vision_max_per_day)
	vision_quiet_start = LineEdit.new()
	vision_quiet_start.max_length = 5
	vision_quiet_start.placeholder_text = "HH:MM"
	_row(page, "识屏安静开始", vision_quiet_start)
	vision_quiet_end = LineEdit.new()
	vision_quiet_end.max_length = 5
	vision_quiet_end.placeholder_text = "HH:MM"
	_row(page, "识屏安静结束", vision_quiet_end)
	vision_status = Label.new()
	vision_status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	vision_status.text = "识屏未接入。"
	page.add_child(vision_status)
	_section(page, "气泡与问候")
	bubble_enabled = CheckButton.new()
	bubble_enabled.text = "在头顶显示气泡"
	_row(page, "气泡", bubble_enabled)
	bubble_duration = _spin(BUBBLE_DURATION_MIN, BUBBLE_DURATION_MAX, 1)
	_row(page, "显示时长（秒）", bubble_duration)
	bubble_show_replies = CheckButton.new()
	bubble_show_replies.text = "聊天回复也显示气泡"
	_row(page, "回复气泡", bubble_show_replies)
	greeting_enabled = CheckButton.new()
	greeting_enabled.text = "启用问候"
	_row(page, "问候", greeting_enabled)
	greeting_on_start = CheckButton.new()
	greeting_on_start.text = "启动后先打个招呼"
	_row(page, "启动问候", greeting_on_start)
	greeting_cooldown = _spin(GREETING_COOLDOWN_MIN, GREETING_COOLDOWN_MAX, 1)
	_row(page, "问候冷却（分钟）", greeting_cooldown)

func _policy_option(labels: Array, values: Array) -> OptionButton:
	var button := OptionButton.new()
	for index in range(values.size()):
		button.add_item(str(labels[index]))
		button.set_item_metadata(index, str(values[index]))
	button.select(0)
	return button

## Returns the selected metadata value, or the first option when unset.
func _policy_value(button: OptionButton, fallback: String) -> String:
	var index := button.selected
	if index < 0:
		return fallback
	var value: Variant = button.get_item_metadata(index)
	return str(value) if value != null else fallback

func _select_policy(button: OptionButton, value: String) -> void:
	for index in range(button.item_count):
		if str(button.get_item_metadata(index)) == value:
			button.select(index)
			return
	button.select(0)

func _build_growth_page() -> void:
	var page := _page("成长", "GrowthPage")
	growth_enabled = CheckButton.new()
	growth_enabled.text = "启用人格成长"
	_row(page, "成长", growth_enabled)
	growth_min_sessions = _spin(1, 1000, 1)
	_row(page, "最少会话数", growth_min_sessions)
	growth_min_memories = _spin(1, 1000, 1)
	_row(page, "最少记忆数", growth_min_memories)
	growth_max_step = _spin(0.001, 0.2, 0.001)
	_row(page, "单次最大变化", growth_max_step)
	growth_cooldown_days = _spin(0, 365, 1)
	_row(page, "冷却天数", growth_cooldown_days)
	growth_panel = GrowthPanel.new()
	growth_panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	growth_panel.candidate_applied.connect(func(): growth_applied.emit())
	page.add_child(growth_panel)

func _build_usage_page() -> void:
	var page := _page("用量与诊断", "UsagePage")
	usage_panel = UsagePanel.new()
	usage_panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	page.add_child(usage_panel)

func _row(column: VBoxContainer, text: String, control: Control) -> void:
	row_with_label(column, text, control)

func row_with_label(column: VBoxContainer, text: String, control: Control) -> void:
	var row := HBoxContainer.new()
	var label := Label.new()
	label.text = text
	label.custom_minimum_size.x = 120
	row.add_child(label)
	control.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_child(control)
	column.add_child(row)

func _section(column: VBoxContainer, text: String) -> void:
	var label := Label.new()
	label.text = text
	label.add_theme_font_size_override("font_size", 18)
	column.add_child(label)

func _spin(min_value: float, max_value: float, step: float) -> SpinBox:
	var box := SpinBox.new()
	box.min_value = min_value
	box.max_value = max_value
	box.step = step
	box.custom_minimum_size.x = 140
	return box

## A fixed-height multiline field. TextEdit has no `max_length`, so the cap is
## enforced when the value is read (see `_text_edit_value`) instead of silently
## truncating what the user types.
func _multiline(height: int, min_width := 0) -> TextEdit:
	var box := TextEdit.new()
	box.custom_minimum_size = Vector2(min_width, height)
	box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	box.wrap_mode = TextEdit.LINE_WRAPPING_BOUNDARY
	return box

## Reads a multiline field back, capped exactly the way the service validates
## it. A longer value is clipped rather than sent and rejected.
func _text_edit_value(box: TextEdit, max_chars: int) -> String:
	if box == null:
		return ""
	return box.text.strip_edges().substr(0, max_chars)

func _panels() -> Array:
	return [memory_panel, expression_panel, growth_panel, usage_panel]

func _bind_service() -> void:
	var host := get_parent()
	if host == null:
		return
	for child in host.get_children():
		if child.has_method("request") and child.has_signal("request_finished") and child.has_signal("capabilities_received"):
			_service = child
			break
	if _service == null:
		return
	_service_state = str(_service.state)
	if not _service.request_finished.is_connected(_on_request_finished):
		_service.request_finished.connect(_on_request_finished)
	if not _service.capabilities_received.is_connected(_on_capabilities):
		_service.capabilities_received.connect(_on_capabilities)
	_autonomy_available = _feature_available("autonomy")
	_vision_available = _feature_available("vision")
	for panel in _panels():
		if panel and panel.has_method("configure"):
			panel.configure(_service)
			if panel.has_method("set_service_state"):
				panel.set_service_state(_service_state)

func _feature_available(name: String) -> bool:
	if _service == null:
		return false
	var features: Variant = _service.get("features")
	if not features is Dictionary:
		return false
	var feature: Variant = features.get(name, {})
	return feature is Dictionary and bool(feature.get("available", false))

func populate(settings: Dictionary) -> void:
	# The pet always lives on the primary screen, so there is no display list to
	# choose from any more.
	_schema_version = int(settings.get("schema_version", 0))
	name_input.text = str(settings.get("user_name", "你"))
	size_slider.value = float(settings.get("scale", 1))
	size_value.text = "%d%%" % roundi(size_slider.value * 100)
	var ai := _group(settings, "ai")
	_settings_document = settings.duplicate(true)
	_pending_endpoints.clear()
	_pending_removals.clear()
	ai_daily_tokens.value = float(ai.get("daily_token_budget", AI_DEFAULTS.daily_token_budget))
	ai_monthly_budget.value = float(ai.get("monthly_cost_budget", AI_DEFAULTS.monthly_cost_budget))
	# The endpoint dropdown rebuilds from the document, then the per-endpoint
	# fields come from whichever entry ends up selected.
	var ids := _endpoint_ids(ai)
	_rebuild_endpoint_select(ids, str(ai.get("active", ids[0])))
	_load_endpoint_fields()
	_refresh_endpoint_buttons()
	var web_search := _group(ai, "web_search")
	web_search_enabled.button_pressed = bool(web_search.get("enabled", WEB_SEARCH_DEFAULTS.enabled))
	_select_metadata(web_search_engine, str(web_search.get("engine", WEB_SEARCH_DEFAULTS.engine)))
	web_search_results.value = clampf(float(web_search.get("max_results", WEB_SEARCH_DEFAULTS.max_results)), 1, 10)
	web_search_fetch.button_pressed = bool(web_search.get("fetch_pages", WEB_SEARCH_DEFAULTS.fetch_pages))
	_refresh_web_search_controls()
	var privacy := _group(settings, "privacy")
	privacy_log_prompts.button_pressed = bool(privacy.get("log_prompts", PRIVACY_DEFAULTS.log_prompts))
	var voice := _group(settings, "voice")
	voice_enabled.button_pressed = bool(voice.get("enabled", VOICE_DEFAULTS.enabled))
	_voice_name = str(voice.get("voice", VOICE_DEFAULTS.voice))
	_voice_rate = int(voice.get("rate", VOICE_DEFAULTS.rate))
	_voice_volume = int(voice.get("volume", VOICE_DEFAULTS.volume))
	var dialogue := _dialogue_group(_group(settings, "dialogue"))
	dialogue_roleplay_enabled.button_pressed = bool(dialogue.roleplay_enabled)
	dialogue_roleplay_scene.text = str(dialogue.roleplay_scene)
	dialogue_roleplay_cast.text = str(dialogue.roleplay_cast)
	dialogue_reply_voice.button_pressed = bool(dialogue.reply_voice_enabled)
	_select_option(dialogue_chat_style, str(dialogue.chat_style))
	_select_option(dialogue_background, str(dialogue.background_mode))
	dialogue_background_image.text = str(dialogue.background_image)
	dialogue_card_opacity.value = float(dialogue.card_opacity)
	dialogue_card_opacity_value.text = "%d%%" % int(roundf(
		float(dialogue.card_opacity) * 100.0))
	_dialogue_baseline = dialogue.duplicate(true)
	_refresh_dialogue_controls()
	var embedding := _group(ai, "embedding")
	embedding_enabled.button_pressed = bool(embedding.get("enabled", EMBEDDING_DEFAULTS.enabled))
	embedding_model.text = str(embedding.get("model", EMBEDDING_DEFAULTS.model))
	embedding_dimensions.value = float(embedding.get("dimensions", EMBEDDING_DEFAULTS.dimensions))
	ai_key.clear()
	var memory := _group(settings, "memory")
	memory_enabled.button_pressed = bool(memory.get("enabled", MEMORY_DEFAULTS.enabled))
	memory_auto_capture.button_pressed = bool(memory.get("auto_capture", MEMORY_DEFAULTS.auto_capture))
	memory_max_injected.value = float(memory.get("max_injected", MEMORY_DEFAULTS.max_injected))
	memory_max_entry_chars.value = float(memory.get("max_entry_chars", MEMORY_DEFAULTS.max_entry_chars))
	var compaction := _group(memory, "compaction")
	compaction_enabled.button_pressed = bool(compaction.get("enabled", MEMORY_COMPACTION_DEFAULTS.enabled))
	compaction_model_compress.button_pressed = bool(compaction.get("model_compress", MEMORY_COMPACTION_DEFAULTS.model_compress))
	compaction_daily_limit.value = float(compaction.get("daily_limit", MEMORY_COMPACTION_DEFAULTS.daily_limit))
	compaction_min_age.value = float(compaction.get("min_age_days", MEMORY_COMPACTION_DEFAULTS.min_age_days))
	compaction_max_per_run.value = float(compaction.get("max_per_run", MEMORY_COMPACTION_DEFAULTS.max_per_run))
	compaction_protect.value = float(compaction.get("protect_importance", MEMORY_COMPACTION_DEFAULTS.protect_importance))
	var archive := _group(memory, "archive")
	archive_enabled.button_pressed = bool(archive.get("enabled", MEMORY_ARCHIVE_DEFAULTS.enabled))
	archive_stale_days.value = float(archive.get("topic_stale_days", MEMORY_ARCHIVE_DEFAULTS.topic_stale_days))
	var expression := _group(settings, "expression")
	expression_enabled.button_pressed = bool(expression.get("enabled", EXPRESSION_DEFAULTS.enabled))
	expression_phrases.button_pressed = bool(expression.get("phrases_enabled", EXPRESSION_DEFAULTS.phrases_enabled))
	_select_expression_tone(str(expression.get("tone", EXPRESSION_DEFAULTS.tone)))
	if expression_panel:
		expression_panel.populate_style(_group(expression, "style"))
	var growth := _group(settings, "growth")
	growth_enabled.button_pressed = bool(growth.get("enabled", GROWTH_DEFAULTS.enabled))
	growth_min_sessions.value = float(growth.get("min_sessions", GROWTH_DEFAULTS.min_sessions))
	growth_min_memories.value = float(growth.get("min_memories", GROWTH_DEFAULTS.min_memories))
	growth_max_step.value = float(growth.get("max_step", GROWTH_DEFAULTS.max_step))
	growth_cooldown_days.value = float(growth.get("cooldown_days", GROWTH_DEFAULTS.cooldown_days))
	if growth_panel:
		growth_panel.populate_locks(growth.get("locked_traits", []))
	var autonomy := _group(settings, "autonomy")
	autonomy_enabled.button_pressed = bool(autonomy.get("enabled", AUTONOMY_DEFAULTS.enabled))
	cloud_proactive.button_pressed = bool(autonomy.get("cloud_enabled", AUTONOMY_DEFAULTS.cloud_enabled))
	quiet_start_input.text = str(autonomy.get("quiet_start", AUTONOMY_DEFAULTS.quiet_start))
	quiet_end_input.text = str(autonomy.get("quiet_end", AUTONOMY_DEFAULTS.quiet_end))
	autonomy_min_gap.value = float(autonomy.get("min_seconds_between", AUTONOMY_DEFAULTS.min_seconds_between))
	autonomy_max_hour.value = float(autonomy.get("max_per_hour", AUTONOMY_DEFAULTS.max_per_hour))
	_select_quiet_minutes(int(autonomy.get("default_quiet_minutes", AUTONOMY_DEFAULTS.default_quiet_minutes)))
	var behavior := _group(settings, "behavior")
	behavior_enabled.button_pressed = bool(behavior.get("enabled", BEHAVIOR_DEFAULTS.enabled))
	walk_enabled.button_pressed = bool(behavior.get("walk_enabled", BEHAVIOR_DEFAULTS.walk_enabled))
	# Autostart lives in the registry, not the settings document.
	var autostart_ready := Autostart.supported()
	autostart_enabled.disabled = not autostart_ready
	autostart_enabled.button_pressed = Autostart.is_enabled() if autostart_ready else false
	autostart_enabled.tooltip_text = "" if autostart_ready else "只有打包版能写入开机自启"
	var hotkeys := _group(settings, "hotkeys")
	hotkey_recover.text = str(hotkeys.get("recover", HOTKEYS_DEFAULTS.recover))
	hotkey_exit.text = str(hotkeys.get("exit", HOTKEYS_DEFAULTS.exit))
	hotkey_chat.text = str(hotkeys.get("chat", HOTKEYS_DEFAULTS.chat))
	# The spin boxes clamp an out-of-range saved value to their own bounds.
	var performance := _group(settings, "performance")
	idle_fps.value = clampf(float(performance.get("idle_fps", PERFORMANCE_DEFAULTS.idle_fps)), float(IDLE_FPS_MIN), float(IDLE_FPS_MAX))
	drag_fps.value = clampf(float(performance.get("drag_fps", PERFORMANCE_DEFAULTS.drag_fps)), float(DRAG_FPS_MIN), float(DRAG_FPS_MAX))
	hidden_fps.value = clampf(float(performance.get("hidden_fps", PERFORMANCE_DEFAULTS.hidden_fps)), float(HIDDEN_FPS_MIN), float(HIDDEN_FPS_MAX))
	var desktop := _group(settings, "desktop")
	desktop_enabled.button_pressed = bool(desktop.get("enabled", DESKTOP_DEFAULTS.enabled))
	desktop_idle.value = float(desktop.get("idle_after_seconds", DESKTOP_DEFAULTS.idle_after_seconds))
	_select_policy(fullscreen_policy, str(desktop.get("fullscreen_policy", DESKTOP_DEFAULTS.fullscreen_policy)))
	_select_policy(work_focus_policy, str(desktop.get("work_focus_policy", DESKTOP_DEFAULTS.work_focus_policy)))
	_select_policy(idle_policy, str(desktop.get("idle_policy", DESKTOP_DEFAULTS.idle_policy)))
	desktop_poll.value = float(desktop.get("poll_seconds", DESKTOP_DEFAULTS.poll_seconds))
	_select_policy(dnd_policy, str(desktop.get("dnd_policy", DESKTOP_DEFAULTS.dnd_policy)))
	var bubble := _group(settings, "bubble")
	bubble_enabled.button_pressed = bool(bubble.get("enabled", BUBBLE_DEFAULTS.enabled))
	bubble_duration.value = clampf(float(bubble.get("duration_seconds", BUBBLE_DEFAULTS.duration_seconds)),
		float(BUBBLE_DURATION_MIN), float(BUBBLE_DURATION_MAX))
	bubble_show_replies.button_pressed = bool(bubble.get("show_replies", BUBBLE_DEFAULTS.show_replies))
	var greeting := _group(settings, "greeting")
	greeting_enabled.button_pressed = bool(greeting.get("enabled", GREETING_DEFAULTS.enabled))
	greeting_on_start.button_pressed = bool(greeting.get("on_start", GREETING_DEFAULTS.on_start))
	greeting_cooldown.value = clampf(float(greeting.get("cooldown_minutes", GREETING_DEFAULTS.cooldown_minutes)),
		float(GREETING_COOLDOWN_MIN), float(GREETING_COOLDOWN_MAX))
	var vision := _group(settings, "vision")
	vision_enabled.button_pressed = bool(vision.get("enabled", VISION_DEFAULTS.enabled))
	vision_model.text = str(vision.get("model", VISION_DEFAULTS.model))
	vision_max_dimension.value = clampf(float(vision.get("max_dimension", VISION_DEFAULTS.max_dimension)),
		float(VISION_MAX_DIMENSION_MIN), float(VISION_MAX_DIMENSION_MAX))
	vision_interval.value = clampf(float(vision.get("proactive_interval_seconds", VISION_DEFAULTS.proactive_interval_seconds)),
		float(VISION_INTERVAL_MIN), float(VISION_INTERVAL_MAX))
	vision_min_gap.value = clampf(float(vision.get("min_seconds_between", VISION_DEFAULTS.min_seconds_between)),
		float(VISION_MIN_GAP_MIN), float(VISION_MIN_GAP_MAX))
	vision_max_per_day.value = clampf(float(vision.get("max_per_day", VISION_DEFAULTS.max_per_day)),
		float(VISION_MAX_PER_DAY_MIN), float(VISION_MAX_PER_DAY_MAX))
	vision_quiet_start.text = str(vision.get("quiet_start", VISION_DEFAULTS.quiet_start))
	vision_quiet_end.text = str(vision.get("quiet_end", VISION_DEFAULTS.quiet_end))
	_populate_island(_group(settings, "island"))
	_populate_balance(_group(settings, "balance"))
	_features_populate(_features_stored(settings))
	# The schema version decides whether the desktop controls are editable.
	_refresh_controls()
	_request_desktop_status()

## The stored `features.enabled` list, or `null` when the document has no group.
##
## Read from the raw document rather than through `_group()` because `_group()`
## cannot tell "absent" from "present but empty": absent must mean every module
## on, while an explicit empty list means the user switched everything off.
func _features_stored(settings: Dictionary) -> Variant:
	var group: Variant = settings.get("features")
	if not group is Dictionary:
		return null
	return group.get("enabled")

## Backfills a `balance` group from BALANCE_DEFAULTS, then writes it into the controls.
##
## The baseline is kept so the patch stays partial: a save that touched nothing
## here must not send a `balance` group at all, which an older service would reject.
func _populate_balance(group: Dictionary) -> void:
	var resolved: Dictionary = BALANCE_DEFAULTS.duplicate(true)
	for key in resolved.keys():
		if group.has(key):
			resolved[key] = group[key]
	_balance_baseline = resolved.duplicate(true)
	balance_refresh.value = float(resolved.refresh_minutes)
	_select_metadata(balance_tier_mode, str(resolved.tier_labels_mode))
	balance_tier_peak.text = str(resolved.tier_label_peak)
	balance_tier_idle.text = str(resolved.tier_label_idle)
	balance_tier_color.button_pressed = bool(resolved.tier_color_enabled)
	_refresh_balance_controls()


## The `balance` patch: only keys the controls now disagree with the baseline on.
func _balance_patch() -> Dictionary:
	if _balance_baseline.is_empty():
		return {}
	var current := {
		"refresh_minutes": int(balance_refresh.value),
		"tier_labels_mode": _metadata_value(balance_tier_mode, "default"),
		"tier_label_peak": balance_tier_peak.text.substr(0, BALANCE_TIER_TEXT_MAX),
		"tier_label_idle": balance_tier_idle.text.substr(0, BALANCE_TIER_TEXT_MAX),
		"tier_color_enabled": balance_tier_color.button_pressed,
	}
	var patch := {}
	for key in current.keys():
		if current[key] != _balance_baseline.get(key):
			patch[key] = current[key]
	return patch


## The two custom-label fields only matter in `custom` mode, so they lock
## elsewhere instead of inviting edits the service would ignore.
func _refresh_balance_controls() -> void:
	if balance_tier_mode == null:
		return
	var ready := _service != null and _service_state == "ready"
	var balance_ready := ready and _supports_schema(BALANCE_SCHEMA)
	balance_refresh.editable = balance_ready
	balance_tier_mode.disabled = not balance_ready
	var custom := _metadata_value(balance_tier_mode, "default") == "custom"
	balance_tier_peak.editable = balance_ready and custom
	balance_tier_idle.editable = balance_ready and custom
	balance_tier_color.disabled = not balance_ready


## The `ai` patch. From schema v12 the group carries an endpoint list, and the
## controls edit the selected entry; the flat keys are still sent so a service
## that ignores `providers` keeps working, and the service projects them back.
##
## A pre-v12 service rejects the whole patch if it sees `providers`/`active`/
## `web_search`, so those keys are gated on the schema version.
func _ai_patch() -> Dictionary:
	var patch := {
		"provider": ai_provider.text.strip_edges(),
		"base_url": ai_base_url.text.strip_edges(),
		"chat_path": ai_chat_path.text.strip_edges(),
		"model": ai_model.text.strip_edges(),
		"temperature": ai_temperature.value,
		"connect_timeout_ms": int(ai_connect_timeout.value),
		"request_timeout_ms": int(ai_request_timeout.value),
		"daily_token_budget": int(ai_daily_tokens.value),
		"monthly_cost_budget": ai_monthly_budget.value,
		"max_tokens": int(ai_max_tokens.value),
		"max_retries": int(ai_max_retries.value),
		"currency": ai_currency.text.strip_edges().to_upper(),
		"input_price_per_million": ai_input_price.value,
		"output_price_per_million": ai_output_price.value,
		"embedding": {
			"enabled": embedding_enabled.button_pressed,
			"model": embedding_model.text.strip_edges(),
			"dimensions": int(embedding_dimensions.value),
		},
	}
	if _schema_version < AI_ENDPOINTS_SCHEMA:
		return patch
	# The endpoint the controls belong to takes the edited fields; every other
	# stored endpoint travels back unchanged so a save never drops one.
	var selected := _endpoint_id()
	var providers := {}
	for provider_id in _endpoint_ids(_group(_settings_document, "ai")):
		if _pending_removals.has(str(provider_id)):
			continue
		providers[str(provider_id)] = _endpoint_entry(str(provider_id)).duplicate(true)
	for provider_id in _pending_endpoints.keys():
		providers[str(provider_id)] = (_pending_endpoints[provider_id] as Dictionary).duplicate(true)
	providers[selected] = _edited_endpoint_entry()
	patch["providers"] = providers
	# A removed active endpoint must not stay selected; fall back to a remaining
	# one so the service never receives an `active` it cannot resolve.
	if not providers.has(selected):
		selected = str((providers.keys())[0]) if not providers.is_empty() else "default"
	patch["active"] = selected
	patch["vision_model"] = ai_vision_model.text.strip_edges()
	patch["thinking"] = _metadata_value(ai_thinking, AI_PROVIDER_DEFAULTS.thinking)
	patch["reasoning_effort"] = _metadata_value(ai_reasoning_effort, AI_PROVIDER_DEFAULTS.reasoning_effort)
	patch["web_search"] = {
		"enabled": web_search_enabled.button_pressed,
		"engine": _metadata_value(web_search_engine, WEB_SEARCH_DEFAULTS.engine),
		"max_results": int(web_search_results.value),
		"fetch_pages": web_search_fetch.button_pressed,
	}
	return patch


## One endpoint built from the AI page controls. Used for the selected entry in
## `providers` and for the per-endpoint key commands.
##
## `verify_ssl` is the one field the page shows inverted, so it is written back
## in its stored (positive) form here rather than sent as the checkbox reads.
func _edited_endpoint_entry() -> Dictionary:
	var entry := {
		"name": ai_provider.text.strip_edges(),
		"base_url": ai_base_url.text.strip_edges(),
		"chat_path": ai_chat_path.text.strip_edges(),
		"model": ai_model.text.strip_edges(),
		"vision_model": ai_vision_model.text.strip_edges(),
		"temperature": ai_temperature.value,
		"max_tokens": int(ai_max_tokens.value),
		"connect_timeout_ms": int(ai_connect_timeout.value),
		"request_timeout_ms": int(ai_request_timeout.value),
		"max_retries": int(ai_max_retries.value),
		"currency": ai_currency.text.strip_edges().to_upper(),
		"input_price_per_million": ai_input_price.value,
		"output_price_per_million": ai_output_price.value,
		"thinking": _metadata_value(ai_thinking, AI_PROVIDER_DEFAULTS.thinking),
		"reasoning_effort": _metadata_value(ai_reasoning_effort, AI_PROVIDER_DEFAULTS.reasoning_effort),
		"embedding": {
			"enabled": embedding_enabled.button_pressed,
			"model": embedding_model.text.strip_edges(),
			"dimensions": int(embedding_dimensions.value),
		},
	}
	# `verify_ssl` is schema v16; a v12-v15 service rejects the whole patch when
	# an endpoint carries a field it does not know.
	if _supports_schema(VERIFY_SSL_SCHEMA):
		entry["verify_ssl"] = not ai_verify_ssl_skip.button_pressed
	return entry

func _group(settings: Dictionary, name: String) -> Dictionary:
	var value: Variant = settings.get(name, {})
	if value is Dictionary:
		return value
	return {}


## Backfills an `island` group from ISLAND_DEFAULTS. A service that predates
## schema v13 sends no group at all, and a damaged document may send a partial
## one; either way the page must show usable defaults instead of crashing or
## leaving stale values from the previous document.
##
## Unknown metric ids are dropped rather than shown: the service rejects them,
## so keeping them would only build a patch that cannot be saved.
func _island_group(stored: Dictionary) -> Dictionary:
	var group: Dictionary = {}
	for key in ISLAND_DEFAULTS.keys():
		group[key] = stored.get(key, ISLAND_DEFAULTS[key])
	for key in ["enabled", "show_info", "show_status", "hidden_chat", "edge_dock"]:
		# `bool(value)` is not a GDScript conversion for arbitrary variants, so a
		# damaged document gets the default rather than a conversion error.
		var raw: Variant = group[key]
		group[key] = raw if raw is bool else bool(ISLAND_DEFAULTS[key])
	if not ISLAND_INFO_MODES.has(str(group.info_mode)):
		group.info_mode = str(ISLAND_DEFAULTS.info_mode)
	if not ISLAND_CLICK_ACTIONS.has(str(group.click_action)):
		group.click_action = str(ISLAND_DEFAULTS.click_action)
	group.custom_text = str(group.custom_text).substr(0, ISLAND_CUSTOM_TEXT_MAX)
	var metrics: Array = []
	var raw: Variant = stored.get("metrics")
	if raw is Array:
		for item in raw:
			var id := str(item)
			if ISLAND_METRIC_IDS.has(id) and not metrics.has(id):
				metrics.append(id)
	else:
		metrics = ISLAND_DEFAULT_METRICS.duplicate()
	group.metrics = metrics
	return group


func _populate_island(group: Dictionary) -> void:
	var resolved := _island_group(group)
	_island_baseline = resolved.duplicate(true)
	# Keep the stored order so a pure membership change never reshuffles the
	# capsule's segments; newly ticked ids append in checkbox order.
	_island_metric_order = (resolved.metrics as Array).duplicate()
	island_enabled.button_pressed = bool(resolved.enabled)
	island_show_info.button_pressed = bool(resolved.show_info)
	island_show_status.button_pressed = bool(resolved.show_status)
	island_hidden_chat.button_pressed = bool(resolved.hidden_chat)
	island_edge_dock.button_pressed = bool(resolved.edge_dock)
	island_hover_feedback.button_pressed = bool(resolved.hover_feedback)
	island_card_enabled.button_pressed = bool(resolved.card_enabled)
	island_event_effects.button_pressed = bool(resolved.event_effects)
	_select_metadata(island_style, str(resolved.style))
	_select_metadata(island_accent, str(resolved.accent))
	island_opacity.value = float(resolved.opacity) * 100.0
	_select_metadata(island_info_mode, str(resolved.info_mode))
	_select_metadata(island_click_action, str(resolved.click_action))
	island_custom_text.text = str(resolved.custom_text)
	for id in ISLAND_METRIC_IDS:
		var box: CheckBox = island_metric_checks[id]
		box.button_pressed = (resolved.metrics as Array).has(id)
	_refresh_island_controls()


## The saved metric list: the stored order for ids that survived, then any newly
## ticked id in checkbox order. The service validates membership only, but the
## list order is the capsule's display order, so it must not be resorted.
func _island_metrics_value() -> Array:
	var result: Array = []
	for id in _island_metric_order:
		var key := str(id)
		if island_metric_checks.has(key) and (island_metric_checks[key] as CheckBox).button_pressed:
			result.append(key)
	for id in ISLAND_METRIC_IDS:
		var box: CheckBox = island_metric_checks[id]
		if box.button_pressed and not result.has(id):
			result.append(id)
	return result


## The `island` patch: only the keys the controls now disagree with the populated
## baseline on. `dock_edge` is never included — the island window owns it.
##
## `metrics` goes out whole whenever it differs: the list is one value, so a
## single box cannot be patched without rewriting the rest of the order.
func _island_patch() -> Dictionary:
	if _island_baseline.is_empty():
		return {}
	var current := {
		"enabled": island_enabled.button_pressed,
		"show_info": island_show_info.button_pressed,
		"show_status": island_show_status.button_pressed,
		"hidden_chat": island_hidden_chat.button_pressed,
		"edge_dock": island_edge_dock.button_pressed,
		"hover_feedback": island_hover_feedback.button_pressed,
		"card_enabled": island_card_enabled.button_pressed,
		"style": _metadata_value(island_style, "dark"),
		"accent": _metadata_value(island_accent, "blue"),
		"opacity": island_opacity.value / 100.0,
		"event_effects": island_event_effects.button_pressed,
		"info_mode": _metadata_value(island_info_mode, str(ISLAND_DEFAULTS.info_mode)),
		"custom_text": island_custom_text.text.substr(0, ISLAND_CUSTOM_TEXT_MAX),
		"click_action": _metadata_value(island_click_action, str(ISLAND_DEFAULTS.click_action)),
		"metrics": _island_metrics_value(),
	}
	var patch := {}
	for key in current.keys():
		if current[key] != _island_baseline.get(key):
			patch[key] = current[key]
	return patch


## The custom text only matters in `custom` mode, so the field locks everywhere
## else instead of inviting edits the service would ignore.
func _refresh_island_controls() -> void:
	if island_info_mode == null:
		return
	var ready := _service != null and _service_state == "ready"
	var island_ready := ready and _supports_schema(ISLAND_SCHEMA)
	island_enabled.disabled = not island_ready
	island_show_info.disabled = not island_ready
	island_show_status.disabled = not island_ready
	island_info_mode.disabled = not island_ready
	island_custom_text.editable = island_ready \
		and _metadata_value(island_info_mode, "time") == "custom"
	island_click_action.disabled = not island_ready
	island_hidden_chat.disabled = not island_ready
	island_edge_dock.disabled = not island_ready
	island_hover_feedback.disabled = not island_ready
	island_card_enabled.disabled = not island_ready
	island_style.disabled = not island_ready
	island_accent.disabled = not island_ready
	island_opacity.editable = island_ready
	island_event_effects.disabled = not island_ready
	# The card switch only means something when a click is supposed to expand:
	# with `toggle_pet` chosen, a click never reaches the card branch.
	var expands := _metadata_value(island_click_action, "expand") == "expand"
	island_card_enabled.disabled = island_card_enabled.disabled or not expands
	for id in ISLAND_METRIC_IDS:
		(island_metric_checks[id] as CheckBox).disabled = not island_ready


## The endpoint ids the page currently shows: the stored ones minus pending
## removals, plus the ones added in this session. A pre-v12 document carries no
## list, so one synthetic id keeps the page usable.
func _endpoint_ids(_ai: Dictionary = {}) -> Array:
	var ai := _group(_settings_document, "ai")
	var providers: Variant = ai.get("providers")
	var ids: Array = []
	if providers is Dictionary:
		for key in (providers as Dictionary).keys():
			ids.append(str(key))
	else:
		ids.append("default")
	var result: Array = []
	for provider_id in ids:
		if not _pending_removals.has(str(provider_id)):
			result.append(str(provider_id))
	for provider_id in _pending_endpoints.keys():
		result.append(str(provider_id))
	result.sort()
	if result.is_empty():
		result.append("default")
	return result


func _endpoint_id() -> String:
	var index := ai_endpoint_select.selected
	if index < 0:
		return "default"
	var value: Variant = ai_endpoint_select.get_item_metadata(index)
	return str(value) if value != null else "default"


## Rebuilds the dropdown from the stored endpoint ids and selects `active_id`.
## Emits no `item_selected`, so populating never looks like a user switch.
func _rebuild_endpoint_select(ids: Array, active_id: String) -> void:
	ai_endpoint_select.clear()
	for provider_id in ids:
		var entry: Dictionary = _endpoint_entry(provider_id)
		var label := str(entry.get("name", provider_id))
		ai_endpoint_select.add_item("%s（%s）" % [label, str(entry.get("model", ""))])
		ai_endpoint_select.set_item_metadata(ai_endpoint_select.item_count - 1,
			str(provider_id))
	for index in range(ai_endpoint_select.item_count):
		if str(ai_endpoint_select.get_item_metadata(index)) == active_id:
			ai_endpoint_select.select(index)
			return
	if ai_endpoint_select.item_count > 0:
		ai_endpoint_select.select(0)


func _endpoint_entry(provider_id: String) -> Dictionary:
	var ai := _group(_settings_document, "ai")
	var providers: Variant = ai.get("providers")
	if providers is Dictionary and (providers as Dictionary).get(provider_id) is Dictionary:
		return (providers as Dictionary)[provider_id]
	# A pre-v12 document has one flat endpoint; present it under the default id.
	var entry: Dictionary = AI_PROVIDER_DEFAULTS.duplicate(true)
	for key in AI_PROVIDER_DEFAULTS.keys():
		var flat: String = "provider" if str(key) == "name" else str(key)
		if ai.has(flat):
			entry[str(key)] = ai[flat]
	return entry


## Loads the selected endpoint's fields into the AI page controls.
func _load_endpoint_fields() -> void:
	if ai_endpoint_select == null:
		return
	var entry := _endpoint_entry(_endpoint_id())
	ai_provider.text = str(entry.get("name", AI_PROVIDER_DEFAULTS.name))
	ai_base_url.text = str(entry.get("base_url", AI_PROVIDER_DEFAULTS.base_url))
	ai_chat_path.text = str(entry.get("chat_path", AI_PROVIDER_DEFAULTS.chat_path))
	ai_model.text = str(entry.get("model", AI_PROVIDER_DEFAULTS.model))
	ai_vision_model.text = str(entry.get("vision_model", ""))
	ai_temperature.value = clampf(float(entry.get("temperature", AI_PROVIDER_DEFAULTS.temperature)), 0.0, 2.0)
	ai_connect_timeout.value = float(entry.get("connect_timeout_ms", AI_PROVIDER_DEFAULTS.connect_timeout_ms))
	ai_request_timeout.value = float(entry.get("request_timeout_ms", AI_PROVIDER_DEFAULTS.request_timeout_ms))
	ai_max_tokens.value = float(entry.get("max_tokens", AI_PROVIDER_DEFAULTS.max_tokens))
	ai_max_retries.value = float(entry.get("max_retries", AI_PROVIDER_DEFAULTS.max_retries))
	ai_currency.text = str(entry.get("currency", AI_PROVIDER_DEFAULTS.currency))
	ai_input_price.value = float(entry.get("input_price_per_million", AI_PROVIDER_DEFAULTS.input_price_per_million))
	ai_output_price.value = float(entry.get("output_price_per_million", AI_PROVIDER_DEFAULTS.output_price_per_million))
	_select_metadata(ai_thinking, str(entry.get("thinking", AI_PROVIDER_DEFAULTS.thinking)))
	_select_metadata(ai_reasoning_effort, str(entry.get("reasoning_effort", AI_PROVIDER_DEFAULTS.reasoning_effort)))
	# The endpoint stores the positive policy; the switch shows the opt-out.
	ai_verify_ssl_skip.button_pressed = not bool(entry.get("verify_ssl", AI_PROVIDER_DEFAULTS.verify_ssl))
	_refresh_thinking_controls()
	_refresh_verify_ssl_controls()


## Selects the option whose metadata equals `value`, else the first one.
func _select_metadata(button: OptionButton, value: String) -> void:
	for index in range(button.item_count):
		if str(button.get_item_metadata(index)) == value:
			button.select(index)
			return
	if button.item_count > 0:
		button.select(0)


func _metadata_value(button: OptionButton, fallback: String) -> String:
	var index := button.selected
	if index < 0:
		return fallback
	var value: Variant = button.get_item_metadata(index)
	return str(value) if value != null else fallback


## Thinking strength only matters while thinking is on; hiding the row keeps the
## page honest about which combinations the service actually honours.
func _refresh_thinking_controls() -> void:
	if ai_reasoning_effort == null or ai_thinking == null:
		return
	var mode := _metadata_value(ai_thinking, "auto")
	ai_reasoning_effort.visible = mode == "enabled"
	ai_reasoning_effort.get_parent().visible = ai_reasoning_effort.visible


func _refresh_web_search_controls() -> void:
	if web_search_engine == null:
		return
	var on := web_search_enabled.button_pressed
	web_search_engine.disabled = not on
	web_search_results.editable = on
	web_search_fetch.disabled = not on


## Backfills the `dialogue` group the same way the island page does, so a
## pre-v16 document (no group at all) and a damaged partial one both render the
## service defaults instead of stale values from the previous document.
func _dialogue_group(stored: Dictionary) -> Dictionary:
	var group: Dictionary = {}
	for key in DIALOGUE_DEFAULTS.keys():
		group[key] = stored.get(key, DIALOGUE_DEFAULTS[key])
	for key in ["roleplay_enabled", "reply_voice_enabled"]:
		var raw: Variant = group[key]
		group[key] = raw if raw is bool else bool(DIALOGUE_DEFAULTS[key])
	group.roleplay_scene = str(group.roleplay_scene).substr(0, DIALOGUE_SCENE_MAX)
	group.roleplay_cast = str(group.roleplay_cast).substr(0, DIALOGUE_CAST_MAX)
	# A value outside a closed vocabulary renders the combo's first option
	# anyway, so it is normalised here rather than left to disagree with what the
	# page shows (which would then look like an unsaved edit).
	group.chat_style = _choice_value(CHAT_STYLE_CHOICES,
		str(group.chat_style), DIALOGUE_DEFAULTS.chat_style)
	group.background_mode = _choice_value(CHAT_BACKGROUND_CHOICES,
		str(group.background_mode), DIALOGUE_DEFAULTS.background_mode)
	group.background_image = str(group.background_image).substr(0, BACKGROUND_IMAGE_MAX)
	var opacity: Variant = group.card_opacity
	# Clamped here as well as in the window: the slider cannot go past 1, so a
	# stored 9.0 that was only clamped by the widget would look like an edit the
	# moment the page is saved.
	group.card_opacity = clampf(_opacity_round(float(opacity)), 0.0, 1.0) \
		if (opacity is float or opacity is int) else DIALOGUE_DEFAULTS.card_opacity
	return group


## The stored value of one `[label, value]` choice, or `fallback` when the stored
## string is not in the list.
func _choice_value(choices: Array, stored: String, fallback: String) -> String:
	for choice in choices:
		if str(choice[1]) == stored:
			return stored
	return fallback


## Two decimals, in the same form the slider produces. Rounding here as well as
## when reading the slider is what keeps an untouched 84% from looking edited:
## `snappedf` would give 0.8400000000000001 and never equal the stored 0.84.
func _opacity_round(value: float) -> float:
	return roundf(value * 100.0) / 100.0


## Reads one combo box back as its stored value.
func _option_value(button: OptionButton) -> String:
	if button == null or button.selected < 0:
		return ""
	return str(button.get_item_metadata(button.selected))


## Selects the option carrying `value`; falls back to the first one.
func _select_option(button: OptionButton, value: String) -> void:
	if button == null:
		return
	for index in range(button.item_count):
		if str(button.get_item_metadata(index)) == value:
			button.select(index)
			return
	if button.item_count > 0:
		button.select(0)


## The `dialogue` patch: only the keys the controls now disagree with the
## populated baseline on, so an untouched page sends no group at all.
func _dialogue_patch() -> Dictionary:
	if _dialogue_baseline.is_empty():
		return {}
	var current := {
		"roleplay_enabled": dialogue_roleplay_enabled.button_pressed,
		"roleplay_scene": _text_edit_value(dialogue_roleplay_scene, DIALOGUE_SCENE_MAX),
		"roleplay_cast": _text_edit_value(dialogue_roleplay_cast, DIALOGUE_CAST_MAX),
		"reply_voice_enabled": dialogue_reply_voice.button_pressed,
	}
	# Appearance keys only travel to a service that knows them. A v16 service
	# validates the group strictly, so an unknown key would reject the whole
	# patch — the role-play edit above included.
	if _supports_schema(APPEARANCE_SCHEMA):
		current["chat_style"] = _option_value(dialogue_chat_style)
		current["background_mode"] = _option_value(dialogue_background)
		current["background_image"] = dialogue_background_image.text.strip_edges()\
			.substr(0, BACKGROUND_IMAGE_MAX)
		current["card_opacity"] = _opacity_round(float(dialogue_card_opacity.value))
	var patch := {}
	for key in current.keys():
		if current[key] != _dialogue_baseline.get(key):
			patch[key] = current[key]
	return patch


## The scene and cast fields lock while role-play is off: the service ignores
## both unless `roleplay_enabled` is on, and editable fields would invite edits
## that never reach the prompt. They also lock on a pre-v16 service, which
## rejects the whole dialogue group.
func _refresh_dialogue_controls() -> void:
	if dialogue_roleplay_enabled == null:
		return
	var ready := _service != null and _service_state == "ready"
	var dialogue_ready := ready and _supports_schema(DIALOGUE_SCHEMA)
	var roleplay := dialogue_roleplay_enabled.button_pressed
	dialogue_roleplay_enabled.disabled = not dialogue_ready
	dialogue_reply_voice.disabled = not dialogue_ready
	# `TextEdit.editable` greys the field the same way a locked LineEdit does.
	dialogue_roleplay_scene.editable = dialogue_ready and roleplay
	dialogue_roleplay_cast.editable = dialogue_ready and roleplay
	var appearance_ready := ready and _supports_schema(APPEARANCE_SCHEMA)
	dialogue_chat_style.disabled = not appearance_ready
	dialogue_background.disabled = not appearance_ready
	var image_mode := _option_value(dialogue_background) == "image"
	dialogue_background_image.editable = appearance_ready and image_mode
	dialogue_image_browse.disabled = not (appearance_ready and image_mode)
	# The card opacity only exists in the card layout; the classic look has no
	# card to fade, so the control says so instead of accepting a value that
	# changes nothing.
	var card_style := _option_value(dialogue_chat_style) == "wide"
	dialogue_card_opacity.editable = appearance_ready and card_style
	dialogue_card_opacity_value.add_theme_color_override("font_color",
		Color("e6ecf5") if appearance_ready and card_style else Color("7c8794"))
	_refresh_image_status(appearance_ready, image_mode, card_style)


## The line under the image row: what the file is, or why it cannot be used.
##
## The window is the one that knows whether the file decodes, but the window is
## closed most of the time; the page therefore checks what it can without
## decoding (existence, extension) and leaves "unreadable image" to the window.
func _refresh_image_status(appearance_ready: bool, image_mode: bool,
		card_style: bool) -> void:
	if dialogue_image_status == null:
		return
	if not appearance_ready:
		dialogue_image_status.text = "当前后台服务版本不支持外观设置，升级后才能修改。"
		return
	if not card_style:
		dialogue_image_status.text = "紧凑经典会隐藏消息卡片，卡片不透明度在那里不起作用。"
		return
	if not image_mode:
		dialogue_image_status.text = ""
		return
	var path := dialogue_background_image.text.strip_edges()
	if path.is_empty():
		dialogue_image_status.text = "还没有选择图片。"
		return
	if not FileAccess.file_exists(path):
		dialogue_image_status.text = "找不到这个文件。"
		return
	dialogue_image_status.text = "已选择：%s（只在本机读取，不上传）" % path.get_file()


## Opens the file picker for the background image.
##
## The dialog is created on first use and kept: building it eagerly would cost a
## window object in every headless test that never picks an image, and the
## settings page is constructed in nearly all of them.
func _pick_background_image() -> void:
	if DisplayServer.get_name() == "headless":
		return
	if _image_dialog == null:
		_image_dialog = FileDialog.new()
		_image_dialog.file_mode = FileDialog.FILE_MODE_OPEN_FILE
		_image_dialog.access = FileDialog.ACCESS_FILESYSTEM
		_image_dialog.add_filter(CHAT_IMAGE_FILTER, "图片")
		_image_dialog.title = "选择对话背景图片"
		_image_dialog.size = Vector2i(720, 480)
		_image_dialog.file_selected.connect(func(path: String): _use_background_image(path))
		add_child(_image_dialog)
	_image_dialog.popup_centered()

## Takes one picked path, switches the mode to image and re-renders the row.
func _use_background_image(path: String) -> void:
	dialogue_background_image.text = path
	_select_option(dialogue_background, "image")
	_refresh_dialogue_controls()


## The inverted TLS switch: the endpoint stores the positive policy, the page
## shows the opt-out. Locked on a pre-v16 service, which rejects the key.
func _refresh_verify_ssl_controls() -> void:
	if ai_verify_ssl_skip == null:
		return
	var ready := _ai_available and _service_state == "ready" \
		and _schema_version >= AI_ENDPOINTS_SCHEMA and _supports_schema(VERIFY_SSL_SCHEMA)
	ai_verify_ssl_skip.disabled = not ready


func _on_endpoint_selected(_index: int) -> void:
	_load_endpoint_fields()
	_refresh_endpoint_buttons()


## Adds a copy of the current endpoint under a fresh id and selects it. Nothing
## is sent to the service until the user saves, so a mis-click costs nothing.
func _on_endpoint_add() -> void:
	if ai_endpoint_select == null:
		return
	if ai_endpoint_select.item_count >= 16:
		show_message("最多 16 个 API。", true)
		return
	var ids := _endpoint_ids()
	var next_id := _next_endpoint_id(ids)
	var entry := _endpoint_entry(_endpoint_id()).duplicate(true)
	entry["name"] = str(entry.get("name", "deepseek")) + "-" + str(next_id)
	_pending_endpoints[next_id] = entry
	_rebuild_endpoint_select(_endpoint_ids(), next_id)
	_load_endpoint_fields()
	_refresh_endpoint_buttons()
	show_message("已新建 API「%s」，保存后生效。" % entry["name"])


## Removes the selected endpoint from the pending set. The service keeps at
## least one endpoint, so the last one cannot be deleted.
func _on_endpoint_remove() -> void:
	if ai_endpoint_select == null:
		return
	var ids := _endpoint_ids()
	if ids.size() <= 1:
		show_message("至少要保留一个 API。", true)
		return
	var target := _endpoint_id()
	_pending_removals[target] = true
	_pending_endpoints.erase(target)
	var remaining := _endpoint_ids()
	if remaining.is_empty():
		show_message("至少要保留一个 API。", true)
		return
	_rebuild_endpoint_select(remaining, str(remaining[0]))
	_load_endpoint_fields()
	_refresh_endpoint_buttons()
	show_message("已删除当前 API，保存后生效。")


func _refresh_endpoint_buttons() -> void:
	if ai_endpoint_remove == null:
		return
	var ids := _endpoint_ids(_group(_settings_document, "ai"))
	ai_endpoint_remove.disabled = ids.size() <= 1


## A short unused endpoint id. The service treats it as an opaque key, so it only
## has to be stable and unique within the document.
func _next_endpoint_id(existing: Array) -> String:
	var index := existing.size() + 1
	while true:
		var candidate := "api-" + str(index)
		if not existing.has(candidate):
			return candidate
		index += 1
	return "api-" + str(existing.size() + 1)

func _save() -> void:
	var quiet_start := quiet_start_input.text.strip_edges()
	var quiet_end := quiet_end_input.text.strip_edges()
	if not _valid_time(quiet_start) or not _valid_time(quiet_end):
		show_message("安静时段需使用 HH:MM 格式。", true)
		return
	var patch := {
		"user_name": name_input.text,
		"scale": size_slider.value,
		"ai": _ai_patch(),
		"memory": {
			"enabled": memory_enabled.button_pressed,
			"auto_capture": memory_auto_capture.button_pressed,
			"max_injected": int(memory_max_injected.value),
			"max_entry_chars": int(memory_max_entry_chars.value),
			"compaction": {
				"enabled": compaction_enabled.button_pressed,
				"model_compress": compaction_model_compress.button_pressed,
				"daily_limit": int(compaction_daily_limit.value),
				"min_age_days": int(compaction_min_age.value),
				"max_per_run": int(compaction_max_per_run.value),
				"protect_importance": compaction_protect.value,
			},
			"archive": {
				"enabled": archive_enabled.button_pressed,
				"topic_stale_days": int(archive_stale_days.value),
			},
		},
		"growth": {
			"enabled": growth_enabled.button_pressed,
			"min_sessions": int(growth_min_sessions.value),
			"min_memories": int(growth_min_memories.value),
			"max_step": growth_max_step.value,
			"cooldown_days": int(growth_cooldown_days.value),
		},
		"autonomy": _autonomy_patch(quiet_start, quiet_end),
		"voice": {
			"enabled": voice_enabled.button_pressed,
			"voice": _voice_name,
			"rate": _voice_rate,
			"volume": _voice_volume,
		},
		"privacy": {"log_prompts": privacy_log_prompts.button_pressed},
	}
	if _supports_schema(6):
		# `walk_enabled` is schema v11; sending it to a v6-v10 service would
		# reject the whole behavior group, so only the base key goes out there.
		var behavior_patch := {"enabled": behavior_enabled.button_pressed}
		if _supports_walk_enabled():
			behavior_patch["walk_enabled"] = walk_enabled.button_pressed
		patch["behavior"] = behavior_patch
		patch["performance"] = {
			"idle_fps": int(idle_fps.value),
			"drag_fps": int(drag_fps.value),
			"hidden_fps": int(hidden_fps.value),
		}
	if _supports_desktop() and _desktop_available:
		patch["desktop"] = {
			"enabled": desktop_enabled.button_pressed,
			"poll_seconds": int(desktop_poll.value),
			"idle_after_seconds": int(desktop_idle.value),
			"fullscreen_policy": _policy_value(fullscreen_policy, DESKTOP_DEFAULTS.fullscreen_policy),
			"dnd_policy": _policy_value(dnd_policy, DESKTOP_DEFAULTS.dnd_policy),
			"work_focus_policy": _policy_value(work_focus_policy, DESKTOP_DEFAULTS.work_focus_policy),
			"idle_policy": _policy_value(idle_policy, DESKTOP_DEFAULTS.idle_policy),
		}
	# vision is a schema v11 group; sending it to a v10 or older service rejects
	# the whole patch, so only a service that advertises v11 receives it.
	if _supports_schema(11) and _vision_available:
		patch["vision"] = {
			"enabled": vision_enabled.button_pressed,
			"model": vision_model.text.strip_edges(),
			"max_dimension": int(vision_max_dimension.value),
			"proactive_interval_seconds": int(vision_interval.value),
			"min_seconds_between": int(vision_min_gap.value),
			"max_per_day": int(vision_max_per_day.value),
			"quiet_start": vision_quiet_start.text.strip_edges(),
			"quiet_end": vision_quiet_end.text.strip_edges(),
		}
	# bubble/greeting are schema v7 groups; an older service rejects the whole
	# patch when it sees keys it does not know.
	if _supports_schema(7):
		patch["bubble"] = {
			"enabled": bubble_enabled.button_pressed,
			"duration_seconds": int(bubble_duration.value),
			"show_replies": bubble_show_replies.button_pressed,
		}
		patch["greeting"] = {
			"enabled": greeting_enabled.button_pressed,
			"on_start": greeting_on_start.button_pressed,
			"cooldown_minutes": int(greeting_cooldown.value),
		}
	# hotkeys is a schema v8 group. Validate here so bad text never reaches the
	# service, then store the canonical spelling of what was typed.
	var recover_binding := Hotkeys.parse(hotkey_recover.text)
	if not recover_binding.ok:
		show_message("找回热键：" + str(recover_binding.error), true)
		hotkey_recover.grab_focus()
		return
	var exit_binding := Hotkeys.parse(hotkey_exit.text)
	if not exit_binding.ok:
		show_message("退出热键：" + str(exit_binding.error), true)
		hotkey_exit.grab_focus()
		return
	if str(recover_binding.canonical) == str(exit_binding.canonical):
		show_message("找回和退出不能是同一个热键。", true)
		return
	hotkey_recover.text = str(recover_binding.canonical)
	hotkey_exit.text = str(exit_binding.canonical)
	if _supports_schema(8):
		patch["hotkeys"] = {"recover": hotkey_recover.text, "exit": hotkey_exit.text}
		# hotkeys.chat only exists from schema v10; an older service rejects the
		# whole patch when it sees the key.
		if _supports_schema(10):
			var chat_binding := Hotkeys.parse(hotkey_chat.text)
			if not chat_binding.ok:
				show_message("聊天热键：" + str(chat_binding.error), true)
				hotkey_chat.grab_focus()
				return
			if str(chat_binding.canonical) == str(recover_binding.canonical) \
					or str(chat_binding.canonical) == str(exit_binding.canonical):
				show_message("打开聊天不能和找回或退出用同一个热键。", true)
				return
			hotkey_chat.text = str(chat_binding.canonical)
			patch["hotkeys"]["chat"] = hotkey_chat.text
	if expression_panel:
		var expression := {
			"enabled": expression_enabled.button_pressed,
			"phrases_enabled": expression_phrases.button_pressed,
			"style": expression_panel.style_values(),
		}
		# expression.tone exists from schema v9; an older service rejects the
		# whole patch when it sees the key.
		if _supports_schema(9):
			expression["tone"] = _expression_tone_value()
		patch["expression"] = expression
	# The island group is schema v13, and it is only sent when the page was
	# populated: a save without a baseline has no diff to compute, and inventing
	# one would write defaults over a document the page never saw.
	if _supports_schema(ISLAND_SCHEMA):
		var island_patch := _island_patch()
		if not island_patch.is_empty():
			patch["island"] = island_patch
	# The balance group is schema v14, with the same partial-patch rule.
	if _supports_schema(BALANCE_SCHEMA):
		var balance_patch := _balance_patch()
		if not balance_patch.is_empty():
			patch["balance"] = balance_patch
	# The features group is schema v15, with the same partial-patch rule: a set
	# is one value, so it travels whole or not at all.
	if _supports_schema(FEATURE_SCHEMA):
		var features_patch := _features_patch()
		if not features_patch.is_empty():
			patch["features"] = features_patch
	# The dialogue group is schema v16. It is diffed against the populated
	# baseline, so an untouched page sends no group at all — and a pre-v16
	# service, which rejects the key outright, never receives it.
	if _supports_schema(DIALOGUE_SCHEMA):
		var dialogue_patch := _dialogue_patch()
		if not dialogue_patch.is_empty():
			patch["dialogue"] = dialogue_patch
	_apply_autostart()
	save_requested.emit(patch)

## Puts the set that is really registered back into the fields, so a rejected
## binding never lingers in the UI after the service stored something else.
func show_hotkeys(active: Array) -> void:
	if active.size() < 2:
		return
	hotkey_recover.text = str(active[0])
	hotkey_exit.text = str(active[1])
	if active.size() >= 3:
		hotkey_chat.text = str(active[2])

## Applies the autostart checkbox to the registry. This is not part of the
## settings patch: the entry describes this installation, not the persona.
func _apply_autostart() -> void:
	if not Autostart.supported():
		return
	var wanted := autostart_enabled.button_pressed
	if wanted == Autostart.is_enabled():
		return
	if not Autostart.set_enabled(wanted):
		# Put the checkbox back to the state the registry is really in; a toggle
		# that silently does nothing is worse than no toggle.
		autostart_enabled.button_pressed = Autostart.is_enabled()
		show_message("开机自启没能写入注册表。", true)

## True only when the connected service understands the keys introduced at
## `minimum`. An unknown schema (older service or no handshake yet) must not
## receive them: the whole patch would be rejected and even user_name/scale
## would fail to save.
func _supports_schema(minimum: int) -> bool:
	return _schema_version >= minimum

func _supports_desktop() -> bool:
	return _supports_schema(5)

## The behavior group arrived with schema v6, but `walk_enabled` only arrived
## with v11; sending it to a v6-v10 service would get the entire patch rejected.
func _supports_walk_enabled() -> bool:
	return _schema_version >= 11

func _autonomy_patch(quiet_start: String, quiet_end: String) -> Dictionary:
	var patch := {
		"enabled": autonomy_enabled.button_pressed,
		"quiet_start": quiet_start,
		"quiet_end": quiet_end,
		"min_seconds_between": int(autonomy_min_gap.value),
		"max_per_hour": int(autonomy_max_hour.value),
	}
	if _supports_desktop():
		patch["cloud_enabled"] = cloud_proactive.button_pressed
	if _supports_schema(6):
		patch["default_quiet_minutes"] = _quiet_minutes_value()
	return patch

## Selects a preset quiet duration, or appends a stored non-preset value so
## saving never silently rewrites it.
func _select_quiet_minutes(minutes: int) -> void:
	minutes = clampi(minutes, 5, 240)
	for index in range(quiet_minutes.item_count):
		if int(quiet_minutes.get_item_metadata(index)) == minutes:
			quiet_minutes.select(index)
			return
	quiet_minutes.add_item("%d 分钟" % minutes)
	quiet_minutes.set_item_metadata(quiet_minutes.item_count - 1, minutes)
	quiet_minutes.select(quiet_minutes.item_count - 1)

func _quiet_minutes_value() -> int:
	var index := quiet_minutes.selected
	if index < 0:
		return int(AUTONOMY_DEFAULTS.default_quiet_minutes)
	return int(quiet_minutes.get_item_metadata(index))

## Selects a stored tone, appending an unknown value so saving never silently
## rewrites a setting this build does not know about.
func _select_expression_tone(tone: String) -> void:
	if tone.is_empty():
		tone = str(EXPRESSION_DEFAULTS.tone)
	for index in range(expression_tone.item_count):
		if str(expression_tone.get_item_metadata(index)) == tone:
			expression_tone.select(index)
			return
	expression_tone.add_item(tone)
	expression_tone.set_item_metadata(expression_tone.item_count - 1, tone)
	expression_tone.select(expression_tone.item_count - 1)

func _expression_tone_value() -> String:
	var index := expression_tone.selected
	if index < 0:
		return str(EXPRESSION_DEFAULTS.tone)
	return str(expression_tone.get_item_metadata(index))

func _valid_time(value: String) -> bool:
	if value.length() != 5 or value[2] != ":":
		return false
	var hours := value.substr(0, 2)
	var minutes := value.substr(3, 2)
	if not hours.is_valid_int() or not minutes.is_valid_int():
		return false
	return int(hours) >= 0 and int(hours) <= 23 and int(minutes) >= 0 and int(minutes) <= 59

func _save_key() -> void:
	var key := ai_key.text.strip_edges()
	if key.is_empty():
		show_message("请输入 API Key。", true)
		return
	# From v12 a key belongs to one endpoint, so the command names the selected
	# one; an older service ignores the extra field and keeps a single key.
	var payload := {"key": key}
	if _schema_version >= AI_ENDPOINTS_SCHEMA:
		payload["provider_id"] = _endpoint_id()
	var id := _send("ai.set_key", payload, 10.0)
	if id.is_empty():
		return
	ai_key.clear()
	ai_key_status.text = "正在保存密钥…"

func _clear_key() -> void:
	var payload := {}
	if _schema_version >= AI_ENDPOINTS_SCHEMA:
		payload["provider_id"] = _endpoint_id()
	_send("ai.clear_key", payload, 10.0)

func _test_key() -> void:
	_send("ai.test", {}, 20.0)

func _set_quiet() -> void:
	if quiet_button:
		quiet_button.disabled = true
	var id := _send("autonomy.set_quiet", {"minutes": _quiet_minutes_value()}, 10.0)
	if id.is_empty():
		_refresh_controls()

## Query the desktop state at most once per throttle window. Pages call this on
## populate/open instead of running a standing timer.
func _request_desktop_status() -> void:
	if _service == null or _service_state != "ready":
		return
	if not _supports_desktop():
		# A pre-v5 service does not understand the desktop group at all; do not
		# fire a request that can only come back as unknown_command.
		return
	var now := Time.get_ticks_msec()
	if _desktop_status_due > 0 and now < _desktop_status_due:
		return
	_desktop_status_due = now + DESKTOP_STATUS_THROTTLE_MS
	var id: String = _service.request("desktop.status", {}, 10.0)
	if id.is_empty():
		desktop_state_label.text = "当前：—"
		return
	_requests[id] = "desktop.status"
	desktop_state_label.text = "当前：查询中…"

func _render_desktop_status(payload: Dictionary) -> void:
	var state := str(payload.get("state", "unknown"))
	var label := str(DESKTOP_LABELS.get(state, DESKTOP_LABELS["unknown"]))
	# The service nests the speaking decision under "policy"; a flat "allowed"
	# key is accepted too so the label works against either shape.
	var allowed := true
	var policy: Variant = payload.get("policy")
	if policy is Dictionary:
		allowed = bool(policy.get("allowed", true))
	elif payload.has("allowed"):
		allowed = bool(payload.get("allowed", true))
	_desktop_known = true
	if not bool(payload.get("enabled", true)):
		desktop_state_label.text = "当前：桌面感知已关闭"
		return
	if str(payload.get("reason", "")) == "sampling_failed":
		desktop_state_label.text = "当前：暂时无法读取桌面状态"
		return
	var suffix := "" if allowed else "，主动消息已暂停"
	desktop_state_label.text = "当前：%s%s" % [label, suffix]

func _send(type: String, payload: Dictionary, timeout: float) -> String:
	if _service == null or _service_state != "ready":
		show_message("后台服务未连接。", true)
		return ""
	var id: String = _service.request(type, payload, timeout)
	if id.is_empty():
		show_message("请求发送失败。", true)
		return ""
	_requests[id] = type
	return id

func _on_capabilities(_features: Dictionary, _personas: Array) -> void:
	_autonomy_available = _feature_available("autonomy")
	_refresh_controls()

func _on_request_finished(id: String, type: String, payload: Dictionary) -> void:
	if not _requests.has(id):
		return
	var command := str(_requests[id])
	_requests.erase(id)
	var detail := str(payload.get("message", ""))
	var code := str(payload.get("code", ""))
	if code == "not_available" or code == "unknown_command":
		if command.begins_with("ai."):
			_ai_available = false
			ai_key_status.text = "AI 未接入。"
		elif command == "autonomy.set_quiet":
			_autonomy_available = false
			autonomy_status.text = "主动行为未接入。"
		elif command == "desktop.status":
			_desktop_available = false
			_desktop_known = false
			desktop_state_label.text = "桌面感知未接入。"
			show_message("该功能未接入。", true)
			_refresh_controls()
			return
		show_message("该功能未接入。", true)
		_refresh_controls()
		return
	if type != "result":
		if detail.is_empty():
			detail = "操作失败。"
		if command == "desktop.status":
			# A timeout or transport failure must not leave the label on the
			# querying placeholder forever; fall back to the unknown text.
			_desktop_known = false
			desktop_state_label.text = "当前：—"
		show_message(detail, true)
		_refresh_controls()
		return
	if command == "ai.set_key":
		ai_key_status.text = "密钥已保存（加密保存在本地）。"
		show_message("API Key 已保存。")
	elif command == "ai.clear_key":
		var cleared := bool(payload.get("cleared", false))
		ai_key_status.text = "密钥已清除。" if cleared else "没有可清除的密钥，或密钥文件未能删除。"
		show_message(ai_key_status.text, not cleared)
	elif command == "ai.test":
		var passed := bool(payload.get("ok", true))
		ai_key_status.text = "连接测试通过。" if passed else "连接测试失败。"
		show_message(ai_key_status.text, not passed)
	elif command == "autonomy.set_quiet":
		var until := str(payload.get("manual_quiet_until", ""))
		autonomy_status.text = "已进入安静模式。" if until.is_empty() else "安静至 %s。" % until
		show_message("已进入安静模式。")
	elif command == "desktop.status":
		_render_desktop_status(payload)
	_refresh_controls()

func _refresh_controls() -> void:
	if ai_base_url == null:
		return
	var ready := _service != null and _service_state == "ready"
	ai_base_url.editable = ready
	ai_model.editable = ready
	ai_temperature.editable = ready
	ai_connect_timeout.editable = ready
	ai_request_timeout.editable = ready
	ai_daily_tokens.editable = ready
	ai_monthly_budget.editable = ready
	memory_enabled.disabled = not ready
	memory_auto_capture.disabled = not ready
	compaction_enabled.disabled = not ready
	compaction_model_compress.disabled = not ready
	compaction_daily_limit.editable = ready
	compaction_min_age.editable = ready
	compaction_max_per_run.editable = ready
	compaction_protect.editable = ready
	archive_enabled.disabled = not ready
	archive_stale_days.editable = ready
	embedding_enabled.disabled = not ready
	embedding_model.editable = ready
	embedding_dimensions.editable = ready
	growth_enabled.disabled = not ready
	growth_min_sessions.editable = ready
	growth_min_memories.editable = ready
	growth_max_step.editable = ready
	growth_cooldown_days.editable = ready
	autonomy_enabled.disabled = not ready
	quiet_start_input.editable = ready
	quiet_end_input.editable = ready
	# behavior/performance and autonomy.default_quiet_minutes exist from schema
	# v6; saving them to an older service rejects the whole patch.
	var local_ready := ready and _supports_schema(6)
	behavior_enabled.disabled = not local_ready
	quiet_minutes.disabled = not local_ready
	idle_fps.editable = local_ready
	drag_fps.editable = local_ready
	hidden_fps.editable = local_ready
	# bubble/greeting exist from schema v7; a v6 service rejects the whole patch
	# if it receives them.
	var bubble_ready := ready and _supports_schema(7)
	bubble_enabled.disabled = not bubble_ready
	bubble_duration.editable = bubble_ready
	bubble_show_replies.disabled = not bubble_ready
	greeting_enabled.disabled = not bubble_ready
	greeting_on_start.disabled = not bubble_ready
	greeting_cooldown.editable = bubble_ready
	# hotkeys exist from schema v8; an older service rejects the whole patch.
	var hotkeys_ready := ready and _supports_schema(8)
	hotkey_recover.editable = hotkeys_ready
	hotkey_exit.editable = hotkeys_ready
	# hotkeys.chat exists from schema v10; an older service rejects the key.
	hotkey_chat.editable = ready and _supports_schema(10)
	# expression.tone exists from schema v9; an older service rejects the key.
	expression_tone.disabled = not (ready and _supports_schema(9))
	# cloud_enabled only exists from schema v5; a legacy service would reject it.
	cloud_proactive.disabled = not (ready and _supports_desktop())
	# The walk gate only arrived with schema v11.
	walk_enabled.disabled = not (ready and _supports_walk_enabled())
	# The vision group is also schema v11, and it additionally needs the service
	# to advertise the capability: on a non-Windows build the service reports
	# vision.available=false and cannot honour the switch at all.
	var vision_ready := ready and _supports_schema(11) and _vision_available
	vision_enabled.disabled = not vision_ready
	vision_model.editable = vision_ready
	vision_max_dimension.editable = vision_ready
	vision_interval.editable = vision_ready
	vision_min_gap.editable = vision_ready
	vision_max_per_day.editable = vision_ready
	vision_quiet_start.editable = vision_ready
	vision_quiet_end.editable = vision_ready
	# Desktop controls stay unavailable once the service reported the command
	# as missing, or when the service is too old to accept the desktop group:
	# saving a setting the service cannot honour silently drops the choice.
	var desktop_ready := ready and _desktop_available and _supports_desktop()
	desktop_enabled.disabled = not desktop_ready
	desktop_idle.editable = desktop_ready
	fullscreen_policy.disabled = not desktop_ready
	work_focus_policy.disabled = not desktop_ready
	idle_policy.disabled = not desktop_ready
	var ai_enabled := ready and _ai_available
	ai_key.editable = ai_enabled
	ai_key_button.disabled = not ai_enabled
	ai_clear_key_button.disabled = not ai_enabled
	ai_test_button.disabled = not ai_enabled
	# The endpoint list, thinking and web search are schema v12 shape; sending
	# them to an older service would reject the whole patch.
	var endpoints_ready := ai_enabled and _schema_version >= AI_ENDPOINTS_SCHEMA
	ai_endpoint_select.disabled = not endpoints_ready
	ai_endpoint_add.disabled = not endpoints_ready
	ai_endpoint_remove.disabled = not endpoints_ready or _endpoint_ids(_group(_settings_document, "ai")).size() <= 1
	ai_vision_model.editable = endpoints_ready
	ai_thinking.disabled = not endpoints_ready
	ai_reasoning_effort.disabled = not endpoints_ready
	web_search_enabled.disabled = not endpoints_ready
	web_search_engine.disabled = not endpoints_ready or not web_search_enabled.button_pressed
	web_search_results.editable = endpoints_ready and web_search_enabled.button_pressed
	web_search_fetch.disabled = not endpoints_ready or not web_search_enabled.button_pressed
	quiet_button.disabled = not (ready and _autonomy_available)
	# The island group is schema v13; an older service rejects the whole patch
	# when it sees the key, so its controls lock rather than offer a save that
	# cannot land.
	_refresh_island_controls()
	# The features group is schema v15, same rule: the cards lock rather than
	# offer a save the connected service would reject.
	_refresh_features_controls()
	# The dialogue group and the endpoint TLS switch are schema v16; both lock
	# for the same reason the island and features controls do.
	_refresh_dialogue_controls()
	_refresh_verify_ssl_controls()
	vision_status.text = vision_hint(ready, _supports_schema(11), _vision_available,
		vision_enabled.button_pressed, _ai_available)
	if not ready:
		ai_key_status.text = "后台服务未连接。"
		autonomy_status.text = "后台服务未连接。"
		desktop_state_label.text = "当前：后台服务未连接。"
		return
	if not _ai_available:
		ai_key_status.text = "AI 未接入。"
	elif ai_key_status.text in ["后台服务未连接。", "AI 未接入。"]:
		ai_key_status.text = ""
	if not _autonomy_available:
		autonomy_status.text = "主动行为未接入。"
	elif autonomy_status.text in ["后台服务未连接。", "主动行为未接入。"]:
		autonomy_status.text = ""
	if not _desktop_available:
		desktop_state_label.text = "桌面感知未接入。"
	elif not _desktop_known:
		desktop_state_label.text = "当前：—"

## Pure text builder behind the vision hint line, so every reason is testable
## without building a service or a window: an old service, a build without the
## capability, the user's own switch, and a missing AI key each leave 识屏
## unusable for a different cause and deserve their own words.
static func vision_hint(ready: bool, schema_ok: bool, available: bool, enabled: bool, ai_ok: bool) -> String:
	if not ready:
		return "识屏：后台服务未连接。"
	if not schema_ok:
		return "识屏：后台服务版本过旧，需要设置 schema v11。"
	if not available:
		return "识屏未接入。"
	if not enabled:
		return "识屏已关闭。"
	if not ai_ok:
		return "识屏需要 AI 密钥，请先在 AI 页保存密钥。"
	return "识屏已开启：点气泡里的「看一眼」或等主动识屏。"

func show_status(state: String, detail: String) -> void:
	# A reconnect invalidates the previous desktop reading and its throttle, so
	# the next open queries again instead of showing "service not connected".
	var reconnected := _was_disconnected and state == "ready"
	_was_disconnected = state != "ready"
	_service_state = state
	status.text = detail
	save_button.disabled = state != "ready"
	retry_button.disabled = state in ["ready", "starting", "restarting"]
	if state == "ready":
		_ai_available = true
		_autonomy_available = _feature_available("autonomy")
		_desktop_available = true
		_vision_available = _feature_available("vision")
		# The window may have been populated before the handshake; refresh the
		# schema so the newer controls unlock once the real service is known.
		if _service != null:
			var live: Variant = _service.get("settings")
			if live is Dictionary and live.has("schema_version"):
				_schema_version = int(live.schema_version)
		if reconnected:
			_desktop_known = false
			_desktop_status_due = 0
			if desktop_state_label:
				desktop_state_label.text = "当前：—"
	for panel in _panels():
		if panel and panel.has_method("set_service_state"):
			panel.set_service_state(state)
	_refresh_controls()

func show_message(text: String, failed := false) -> void:
	message.text = text
	message.modulate = Color(1, 0.55, 0.5) if failed else Color(0.65, 0.9, 0.7)

func open() -> void:
	show()
	grab_focus()
	for panel in _panels():
		if panel and panel.has_method("set_service_state"):
			panel.set_service_state(_service_state)
		if panel and panel.has_method("refresh"):
			panel.refresh()
	_refresh_controls()
	_request_desktop_status()
