extends Window
## Chat window. Controls stay disabled until the service advertises history and
## a generator, but streaming frames render as they arrive.

signal retry_requested
signal state_updated(state_delta: Dictionary)
## Carries the animation a reply asked for up to the pet window.
signal action_requested(action: String)

const ChatSession = preload("res://scripts/chat/chat_session.gd")
const UNAVAILABLE_TEXT := "聊天功能尚未接入。"
const HISTORY_LIMIT := 50
## Mirrors `service/settings.py` DIALOGUE_DEFAULTS. Every read goes through
## `_appearance_value`, so a document from a service that predates v17 (no keys
## at all) renders exactly like the shipping defaults instead of erroring.
const APPEARANCE_DEFAULTS := {
	"chat_style": "wide",
	"background_mode": "solid",
	"background_image": "",
	"card_opacity": 0.84,
}
const STYLE_WIDE := "wide"
const STYLE_CLASSIC := "classic"
const BACKGROUND_MODES := ["solid", "theme", "image"]
## Each look owns its window size, because "宽屏" is the point of one of them.
## The size is only applied when the style actually changes: settings are
## re-applied on every save, and resetting the window each time would undo a
## resize the user just made.
const STYLE_SIZE := {
	"wide": Vector2i(640, 480),
	"classic": Vector2i(520, 400),
}
const STYLE_MARGIN := {"wide": 24, "classic": 22}
const STYLE_GAP := {"wide": 8, "classic": 4}
const STYLE_SEPARATION := {"wide": 10, "classic": 12}
const STYLE_TITLE_SIZE := {"wide": 24, "classic": 23}
const PALETTE := {
	"wide": {
		"base": Color("151c27"),
		"top": Color("1e2939"),
		"bottom": Color("0f151e"),
		"card": Color("283447"),
		"text": Color("e7edf7"),
		"muted": Color("9fb0c6"),
	},
	"classic": {
		"base": Color("1c2532"),
		"top": Color("22303f"),
		"bottom": Color("151d27"),
		"card": Color("26323f"),
		"text": Color("e4eaf2"),
		"muted": Color("9aa9bb"),
	},
}
## How far the theme gradient is pulled toward black for the `theme` background.
const GRADIENT_STEPS := 64
## Sits over a background image so text keeps its contrast whatever the picture
## is. A user-picked photo can be almost white; without this the chat becomes
## unreadable and the window has no way to know.
const IMAGE_SCRIM_ALPHA := 0.55

var status: Label
var persona_label: Label
var messages: VBoxContainer
var scroll: ScrollContainer
var empty_state: Label
var input: LineEdit
var send_button: Button
var stop_button: Button
var retry_message_button: Button
var _service
var _session
var _settings: Dictionary = {}
var _persona_display := "Godette"
var _active_assistant: Label
var _last_user_text := ""
## The most recent settled assistant reply, or "" before the first one. Public
## because the island card mirrors it: the card is a glance surface and its
## "最近消息" line is exactly this text, clipped. The chat window owns it rather
## than the card so both surfaces can never disagree.
var last_reply := ""
var _streaming := false
var _last_retryable := false
var _chat_blocked := false
var _reasoning_panel: VBoxContainer
var _reasoning_text: Label
var _reasoning_summary: Label
## The appearance currently on screen. Public so the acceptance probe can read
## what was applied instead of re-deriving it from the widgets.
var appearance: Dictionary = APPEARANCE_DEFAULTS.duplicate(true)
## Why the background image could not be used, or "" when it was. The settings
## page shows this: a path that silently does nothing is worse than a message.
var background_error := ""
var _applied_style := ""
var _background: ColorRect
var _gradient: TextureRect
var _image_rect: TextureRect
var _scrim: ColorRect
var _column: VBoxContainer
var _margin: MarginContainer
var _title_label: Label

func _ready() -> void:
	title = "Pet3D 聊天"
	size = STYLE_SIZE[STYLE_WIDE]
	min_size = size
	content_scale_size = size
	content_scale_mode = Window.CONTENT_SCALE_MODE_CANVAS_ITEMS
	unfocusable = false
	transparent = false
	transparent_bg = false
	close_requested.connect(hide)
	# Four layers, back to front: the flat colour, the theme gradient, the user's
	# picture, and a scrim over the picture. They are all created up front and
	# toggled by `_apply_background`, so switching modes never rebuilds the window
	# and never loses the message list.
	_background = ColorRect.new()
	_background.color = PALETTE[STYLE_WIDE].base
	_background.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_background)
	_background.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_gradient = TextureRect.new()
	_gradient.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_gradient.stretch_mode = TextureRect.STRETCH_SCALE
	_gradient.visible = false
	add_child(_gradient)
	_gradient.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_image_rect = TextureRect.new()
	_image_rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_image_rect.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_COVERED
	_image_rect.visible = false
	add_child(_image_rect)
	_image_rect.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_scrim = ColorRect.new()
	_scrim.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_scrim.visible = false
	add_child(_scrim)
	_scrim.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_margin = MarginContainer.new()
	_margin.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	for side in ["left", "right", "top", "bottom"]:
		_margin.add_theme_constant_override("margin_" + side, 22)
	add_child(_margin)
	_column = VBoxContainer.new()
	_column.add_theme_constant_override("separation", 12)
	_margin.add_child(_column)
	var header := HBoxContainer.new()
	_column.add_child(header)
	var title_label := Label.new()
	_title_label = title_label
	title_label.text = "Pet3D 聊天"
	title_label.add_theme_font_size_override("font_size", 23)
	header.add_child(title_label)
	var spacer := Control.new()
	spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	header.add_child(spacer)
	persona_label = Label.new()
	persona_label.text = "人格：Godette（未接入）"
	header.add_child(persona_label)
	scroll = ScrollContainer.new()
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.custom_minimum_size = Vector2(0, 170)
	_column.add_child(scroll)
	messages = VBoxContainer.new()
	messages.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.add_child(messages)
	empty_state = Label.new()
	empty_state.text = "尚无对话。聊天功能尚未接入。"
	empty_state.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	messages.add_child(empty_state)
	status = Label.new()
	status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_column.add_child(status)
	var input_row := HBoxContainer.new()
	_column.add_child(input_row)
	input = LineEdit.new()
	input.placeholder_text = UNAVAILABLE_TEXT
	input.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	input.editable = false
	input.text_submitted.connect(func(_text: String): _send())
	input_row.add_child(input)
	send_button = Button.new()
	send_button.text = "发送"
	send_button.disabled = true
	send_button.pressed.connect(_send)
	input_row.add_child(send_button)
	stop_button = Button.new()
	stop_button.text = "停止"
	stop_button.disabled = true
	stop_button.pressed.connect(_stop)
	input_row.add_child(stop_button)
	var actions := HBoxContainer.new()
	_column.add_child(actions)
	retry_message_button = Button.new()
	retry_message_button.text = "重试上一条"
	retry_message_button.visible = false
	retry_message_button.pressed.connect(_retry_message)
	actions.add_child(retry_message_button)
	var retry := Button.new()
	retry.text = "重新连接后台服务"
	retry.pressed.connect(func(): retry_requested.emit())
	actions.add_child(retry)
	var close := Button.new()
	close.text = "关闭"
	close.pressed.connect(hide)
	actions.add_child(close)


## Applies one `dialogue` group to the window's look.
##
## Called on every settings document, not only when a control changes: the
## window has no other source for these values, and re-applying a value that did
## not change is what keeps one code path instead of a cache that can go stale.
## An absent or damaged group renders the defaults rather than failing, because
## a window that refuses to paint is worse than one showing the shipped look.
func apply_appearance(dialogue: Dictionary) -> void:
	appearance = _appearance_from(dialogue)
	_apply_style(String(appearance.chat_style))
	_apply_background()
	_restyle_cards()


## The appearance keys with defaults backfilled and every value type-checked.
func _appearance_from(dialogue: Dictionary) -> Dictionary:
	var result := APPEARANCE_DEFAULTS.duplicate(true)
	if not dialogue is Dictionary:
		return result
	var style: Variant = dialogue.get("chat_style")
	if style is String and STYLE_SIZE.has(style):
		result["chat_style"] = style
	var mode: Variant = dialogue.get("background_mode")
	if mode is String and BACKGROUND_MODES.has(mode):
		result["background_mode"] = mode
	var path: Variant = dialogue.get("background_image")
	if path is String:
		result["background_image"] = path
	var opacity: Variant = dialogue.get("card_opacity")
	if opacity is int or opacity is float:
		# Clamp rather than reject: a document that reached here has already
		# passed the service, and a window must render something.
		result["card_opacity"] = clampf(float(opacity), 0.0, 1.0)
	return result


func _palette() -> Dictionary:
	return PALETTE.get(String(appearance.chat_style), PALETTE[STYLE_WIDE])


## Geometry for the current look.
##
## The window size is only written when the style actually changed. Settings are
## re-applied on every save, so writing it every time would snap a window the
## user had just resized back to the default.
func _apply_style(style: String) -> void:
	if _column == null:
		return
	var changed := style != _applied_style
	_applied_style = style
	var palette := _palette()
	_column.add_theme_constant_override("separation",
		int(STYLE_SEPARATION.get(style, 12)))
	if _margin != null:
		for side in ["left", "right", "top", "bottom"]:
			_margin.add_theme_constant_override("margin_" + side,
				int(STYLE_MARGIN.get(style, 22)))
	if messages != null:
		messages.add_theme_constant_override("separation",
			int(STYLE_GAP.get(style, 4)))
	if _title_label != null:
		_title_label.add_theme_font_size_override("font_size",
			int(STYLE_TITLE_SIZE.get(style, 23)))
		_title_label.add_theme_color_override("font_color", palette.text)
	if changed:
		var target: Vector2i = STYLE_SIZE.get(style, STYLE_SIZE[STYLE_WIDE])
		# Lower the floor before shrinking: `size` is clamped to `min_size`, so
		# going from the wide layout to the compact one with the old minimum still
		# in place would leave the window at 640 while reporting the new style.
		min_size = Vector2i.ZERO
		size = target
		min_size = target
		content_scale_size = target
		# `main.gd` positions utility windows from this meta; without the update
		# a 640-wide window would be placed as if it were 520 and hang off the
		# edge of a small screen.
		set_meta("preferred_size", target)


## Picks which background layer is visible. The layers never change order, so a
## mode switch is three visibility flags and at most one image decode.
func _apply_background() -> void:
	if _background == null:
		return
	var palette := _palette()
	var mode := String(appearance.background_mode)
	_background.color = palette.base
	_gradient.visible = mode == "theme"
	if _gradient.visible:
		_gradient.texture = _gradient_texture(palette)
	_image_rect.visible = false
	_image_rect.texture = null
	_scrim.visible = false
	background_error = ""
	if mode == "image":
		var texture := _load_background_image(String(appearance.background_image))
		if texture != null:
			_image_rect.texture = texture
			_image_rect.visible = true
			_scrim.visible = true
		else:
			# A missing or unreadable file falls back to the flat colour, and the
			# settings page shows `background_error` instead of leaving the user
			# to wonder why their picture did not appear.
			_gradient.visible = false
	_scrim.color = Color(palette.base.r, palette.base.g, palette.base.b,
		IMAGE_SCRIM_ALPHA)


func _gradient_texture(palette: Dictionary) -> Texture2D:
	var gradient := Gradient.new()
	gradient.set_color(0, palette.top)
	gradient.set_color(1, palette.bottom)
	var texture := GradientTexture2D.new()
	texture.gradient = gradient
	texture.width = 4
	texture.height = GRADIENT_STEPS
	texture.fill = GradientTexture2D.FILL_LINEAR
	texture.fill_from = Vector2(0.5, 0.0)
	texture.fill_to = Vector2(0.5, 1.0)
	return texture


## Reads the picture the user picked, or returns null and sets `background_error`.
##
## Only the path is stored; the file itself is read here and never copied or
## uploaded. A huge photo is downscaled before it becomes a texture, because a
## 12000 px image would cost tens of megabytes for a 640 px window.
func _load_background_image(path: String) -> Texture2D:
	var clean := path.strip_edges()
	if clean.is_empty():
		background_error = "还没有选择图片。"
		return null
	if not FileAccess.file_exists(clean):
		background_error = "找不到图片：%s" % clean
		return null
	var image := Image.load_from_file(clean)
	if image == null or image.is_empty():
		background_error = "无法读取图片：%s" % clean
		return null
	var limit := 3840
	if image.get_width() > limit or image.get_height() > limit:
		var factor := minf(float(limit) / float(image.get_width()),
			float(limit) / float(image.get_height()))
		image.resize(maxi(1, int(float(image.get_width()) * factor)),
			maxi(1, int(float(image.get_height()) * factor)),
			Image.INTERPOLATE_BILINEAR)
	return ImageTexture.create_from_image(image)


## Re-colours every message that is already on screen, so a style or opacity
## change never requires the conversation to be re-rendered (and never loses it).
func _restyle_cards() -> void:
	if messages == null:
		return
	var palette := _palette()
	for child in messages.get_children():
		if child is PanelContainer and child.has_meta("chat_card"):
			_style_card(child)
			for inner in child.get_children():
				if inner is Label:
					inner.add_theme_color_override("font_color", palette.text)
		elif child is Label:
			child.add_theme_color_override("font_color", palette.text)
	if empty_state != null:
		empty_state.add_theme_color_override("font_color", palette.muted)
	if persona_label != null:
		persona_label.add_theme_color_override("font_color", palette.muted)
	if status != null:
		status.add_theme_color_override("font_color", palette.muted)
	if _title_label != null:
		_title_label.add_theme_color_override("font_color", palette.text)


## One message's card. In `classic` the box is fully transparent with almost no
## padding, which is how the plain-label layout is expressed here: every message
## is always a card, so switching looks is a restyle and not a rebuild.
func _style_card(card: PanelContainer) -> void:
	var palette := _palette()
	var box := StyleBoxFlat.new()
	if String(appearance.chat_style) == STYLE_WIDE:
		var fill: Color = palette.card
		fill.a = float(appearance.card_opacity)
		box.bg_color = fill
		box.set_corner_radius_all(10)
		box.content_margin_left = 12
		box.content_margin_right = 12
		box.content_margin_top = 9
		box.content_margin_bottom = 9
	else:
		box.bg_color = Color(0, 0, 0, 0)
		box.set_corner_radius_all(0)
		box.content_margin_left = 2
		box.content_margin_right = 2
		box.content_margin_top = 2
		box.content_margin_bottom = 2
	card.add_theme_stylebox_override("panel", box)


func configure_chat(service, settings: Dictionary) -> void:
	_service = service
	_settings = settings.duplicate(true)
	if _session == null:
		_session = ChatSession.new()
		_session.user_message.connect(_on_user_message)
		_session.assistant_message.connect(_on_assistant_message)
		_session.delta_received.connect(_on_delta)
		_session.accepted.connect(_on_accepted)
		_session.completed.connect(_on_completed)
		_session.error_received.connect(_on_error)
		_session.cancelled.connect(_on_cancelled)
		_session.unavailable.connect(_on_unavailable)
		_session.failed.connect(_on_failed)
		_session.history_loaded.connect(_on_history_loaded)
		_session.history_unavailable.connect(_on_history_unavailable)
		_session.bubble_received.connect(_on_bubble)
		_session.action_requested.connect(_on_action_requested)
		_session.reasoning_received.connect(_on_reasoning)
		_session.status_received.connect(_on_status_note)
	_session.configure(service)
	if service and service.has_signal("capabilities_received") and not service.capabilities_received.is_connected(_on_capabilities):
		service.capabilities_received.connect(_on_capabilities)
	_update_persona(service.personas if service else [])
	apply_appearance(_dialogue_group())
	_refresh_availability()

func update_settings(settings: Dictionary) -> void:
	_settings = settings.duplicate(true)
	apply_appearance(_dialogue_group())
	_update_persona(_service.personas if _service else [])
	_refresh_availability()


## The `dialogue` group of the current settings copy, or `{}`.
func _dialogue_group() -> Dictionary:
	var dialogue: Variant = _settings.get("dialogue")
	return dialogue if dialogue is Dictionary else {}

func show_status(detail: String) -> void:
	status.text = detail
	_refresh_availability()

## Whether assistant replies may be read aloud.
##
## Public because the desktop owner gates the reply speech on it: the
## `dialogue` group lives in this window's settings copy, and reading it here
## keeps that from becoming a reflection call into `_settings`. Before schema
## v16 there was no switch: `speech_requested` went straight to the player, so a
## missing group means "on" (the pre-v16 behaviour), and a group that is present
## but damaged still reads as off.
func reply_voice_enabled() -> bool:
	if not _settings.has("dialogue"):
		return true
	var group: Variant = _settings.get("dialogue")
	if not group is Dictionary:
		return false
	var value: Variant = (group as Dictionary).get("reply_voice_enabled", true)
	return value if value is bool else false

func open() -> void:
	show()
	grab_focus()
	_refresh_availability()
	_load_history()

## Puts the caret in the message field, for a bubble click that asked to talk.
func focus_input() -> void:
	if input != null:
		input.grab_focus()

## Sends text that came from somewhere else (the desktop bubble) through the
## same path as the input box, so history, streaming and retry all apply.
## Returns false when the text was not sent (chat unavailable, or a reply is
## still streaming); the text stays in the field so the window can show it
## instead of silently dropping the line.
func submit_text(text: String) -> bool:
	if input == null:
		return false
	var body := text.strip_edges()
	if body.is_empty():
		return false
	input.text = body
	if not _chat_available() or _streaming:
		_refresh_availability()
		return false
	_send()
	return true

func _on_capabilities(features: Dictionary, personas: Array) -> void:
	var chat: Variant = features.get("chat", {})
	_chat_blocked = not (chat is Dictionary and bool(chat.get("available", false)))
	_update_persona(personas)
	_refresh_availability()

func _update_persona(personas: Array) -> void:
	var persona_id := str(_settings.get("persona_id", "godette"))
	_persona_display = persona_id if not persona_id.is_empty() else "未设置"
	for item in personas:
		if item is Dictionary and str(item.get("id", "")) == persona_id:
			_persona_display = str(item.get("display_name", persona_id))
			break
	var suffix := "" if _chat_available() else "（未接入）"
	persona_label.text = "人格：%s%s" % [_persona_display, suffix]

func _chat_available() -> bool:
	return _service != null and _service.state == "ready" and _session != null and _session.is_available() and not _chat_blocked

func _refresh_availability() -> void:
	var available := _chat_available()
	input.editable = available and not _streaming
	send_button.disabled = not available or _streaming
	stop_button.disabled = not _streaming
	input.placeholder_text = "输入消息…" if available else UNAVAILABLE_TEXT
	retry_message_button.visible = _last_retryable and not _last_user_text.is_empty()
	if empty_state and empty_state.visible:
		if available:
			empty_state.text = "尚无对话。"
		else:
			empty_state.text = "尚无对话。聊天功能尚未接入。"
	_update_persona(_service.personas if _service else [])

func _send() -> void:
	if _session == null or not _chat_available() or _streaming:
		return
	var text := input.text.strip_edges()
	if text.is_empty():
		return
	var id: String = _session.send(input.text)
	if id.is_empty():
		return
	_last_user_text = text
	_last_retryable = false
	_streaming = true
	_active_assistant = null
	# A new turn gets its own reasoning panel; the previous one stays in history.
	_reasoning_panel = null
	_reasoning_text = null
	_reasoning_summary = null
	status.text = "正在回复…"
	input.clear()
	_refresh_availability()

func _stop() -> void:
	if _session == null or not _streaming:
		return
	status.text = "正在停止…"
	_session.cancel()

func _retry_message() -> void:
	if _last_user_text.is_empty():
		return
	_retry_message_button_hide()
	input.text = _last_user_text
	_send()

func _retry_message_button_hide() -> void:
	_last_retryable = false
	retry_message_button.visible = false

func _load_history() -> void:
	if _session == null or _service == null or _service.state != "ready" or _streaming:
		return
	_session.load_history(HISTORY_LIMIT)

func _on_user_message(text: String) -> void:
	_add_message("你：", text)
	_scroll_to_bottom()

func _on_delta(text: String) -> void:
	if _active_assistant == null:
		_active_assistant = _add_message(_persona_display + "：", "")
	_active_assistant.text += text
	_scroll_to_bottom()

func _on_assistant_message(text: String) -> void:
	last_reply = text
	if _active_assistant != null:
		_active_assistant.text = _persona_display + "：" + text
		_active_assistant = null
	else:
		_add_message(_persona_display + "：", text)
	_scroll_to_bottom()
	_streaming = false
	_settle_reasoning()
	_refresh_availability()

func _on_bubble(text: String) -> void:
	if text.strip_edges().is_empty():
		return
	_add_message(_persona_display + "：", text)
	_scroll_to_bottom()
	status.text = "主动消息"

func _on_accepted(_id: String, _request_id: String) -> void:
	status.text = "正在回复…"

## Forward the reply's animation request; the pet window owns the decision.
func _on_action_requested(action: String) -> void:
	if not action.is_empty():
		action_requested.emit(action)

## 思维链增量：收进一个可折叠面板，第一次收到时才创建。
##
## 思考内容和正文分开存放，所以它不会混进回复文字；面板默认折叠，用户想看
## 过程再展开，不想看就完全不占视觉空间。
func _on_reasoning(text: String) -> void:
	if text.is_empty():
		return
	if _reasoning_panel == null:
		_reasoning_panel = _build_reasoning_panel()
	_reasoning_text.text += text
	_reasoning_summary.text = "深度思考中…（%d 字）" % _reasoning_text.text.length()
	_scroll_to_bottom()


func _build_reasoning_panel() -> VBoxContainer:
	var block := VBoxContainer.new()
	var toggle := CheckButton.new()
	toggle.text = "深度思考"
	toggle.button_pressed = false
	_reasoning_text = Label.new()
	_reasoning_text.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_reasoning_text.visible = false
	_reasoning_text.add_theme_color_override("font_color", Color(0.6, 0.68, 0.78))
	_reasoning_summary = Label.new()
	_reasoning_summary.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_reasoning_summary.add_theme_color_override("font_color", Color(0.55, 0.62, 0.7))
	toggle.toggled.connect(func(on: bool): _reasoning_text.visible = on)
	block.add_child(toggle)
	block.add_child(_reasoning_summary)
	block.add_child(_reasoning_text)
	messages.add_child(block)
	if empty_state:
		empty_state.visible = false
	return block


## 联网检索的进度提示直接写状态行，不占消息区。
func _on_status_note(text: String) -> void:
	if text.strip_edges().is_empty():
		return
	status.text = text


## 一条回复结束时收起思考面板的摘要文案，正文增量还要继续可读。
func _settle_reasoning() -> void:
	if _reasoning_summary != null and _reasoning_text != null:
		if _reasoning_text.text.is_empty():
			# 没有思维链的一次回复不该留下空面板。
			if _reasoning_panel != null:
				_reasoning_panel.queue_free()
				_reasoning_panel = null
		else:
			_reasoning_summary.text = "思考过程（%d 字，点击展开）" % _reasoning_text.text.length()

func _on_completed(_message: String, usage: Dictionary, memory_ops: Array, state_delta: Dictionary) -> void:
	_streaming = false
	_active_assistant = null
	_settle_reasoning()
	var total := int(usage.get("total_tokens", 0))
	var notes: Array[String] = []
	# With auto_capture off the service hands back candidates instead of writing
	# them, and the reply used to say "记忆 N 条" while nothing was stored. Offer
	# the choice instead of counting them.
	var pending := pending_memory_entries(memory_ops)
	if not pending.is_empty():
		_render_memory_candidates(pending)
		notes.append("%d 条记忆待确认" % pending.size())
	elif not memory_ops.is_empty():
		notes.append("记忆 %d 条" % memory_ops.size())
	if bool(state_delta.get("applied", false)):
		notes.append("状态已更新")
	status.text = "回复完成" if total <= 0 else "回复完成（%d tokens）" % total
	if not notes.is_empty():
		status.text += "，" + "，".join(PackedStringArray(notes))
	_refresh_availability()
	if state_delta.has("presentation"):
		state_updated.emit(state_delta)

## The pending proposals a reply asked us to remember, with the metadata the
## service attached to them. Missing fields fall back to the manual defaults so
## a plain-text candidate still saves as a general memory.
##
## Static so the filter can be tested without building the whole window.
static func pending_memory_entries(memory_ops: Array) -> Array:
	var entries: Array = []
	for op in memory_ops:
		if typeof(op) != TYPE_DICTIONARY:
			continue
		var entry: Dictionary = op
		if str(entry.get("operation", "")) != "propose":
			continue
		if str(entry.get("status", "")) != "pending":
			continue
		var text := str(entry.get("content", "")).strip_edges()
		if text.is_empty():
			continue
		var category := str(entry.get("category", "general")).strip_edges()
		if category.is_empty():
			category = "general"
		var importance_value: Variant = entry.get("importance", 0.5)
		var importance := 0.5
		if typeof(importance_value) in [TYPE_INT, TYPE_FLOAT]:
			importance = clampf(float(importance_value), 0.0, 1.0)
		var source_type := str(entry.get("source_type", "")).strip_edges()
		entries.append({
			"text": text,
			"category": category,
			"importance": importance,
			"source_type": source_type,
		})
	return entries

func _render_memory_candidates(entries: Array) -> void:
	var block := VBoxContainer.new()
	var title := Label.new()
	title.text = "AI 想记住："
	block.add_child(title)
	for item in entries:
		if typeof(item) != TYPE_DICTIONARY:
			continue
		var entry: Dictionary = item
		var text := str(entry.get("text", ""))
		if text.is_empty():
			continue
		var row := HBoxContainer.new()
		var label := Label.new()
		label.text = text
		label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		row.add_child(label)
		var keep := Button.new()
		keep.text = "记住"
		var drop := Button.new()
		drop.text = "忽略"
		keep.pressed.connect(_remember_candidate.bind(label, keep, drop, entry))
		drop.pressed.connect(_dismiss_candidate.bind(label, keep, drop, text))
		row.add_child(keep)
		row.add_child(drop)
		block.add_child(row)
	messages.add_child(block)
	_scroll_to_bottom()

func _remember_candidate(label: Label, keep: Button, drop: Button, entry: Dictionary) -> void:
	keep.disabled = true
	drop.disabled = true
	var text := str(entry.get("text", ""))
	if _service == null:
		label.text = text + "（服务未连接）"
		return
	var payload := {
		"text": text,
		"category": str(entry.get("category", "general")),
		"importance": clampf(float(entry.get("importance", 0.5)), 0.0, 1.0),
	}
	var source_type := str(entry.get("source_type", ""))
	if not source_type.is_empty():
		payload["source_type"] = source_type
	if _service.request("memory.propose", payload, 10.0).is_empty():
		label.text = text + "（保存失败）"
		return
	label.text = text + "（已记住）"

func _dismiss_candidate(label: Label, keep: Button, drop: Button, text: String) -> void:
	keep.disabled = true
	drop.disabled = true
	label.text = text + "（已忽略）"

func _on_error(_code: String, message: String, retryable: bool) -> void:
	_last_retryable = retryable
	status.text = message + "（可重试）" if retryable else message
	_streaming = false
	_active_assistant = null
	_refresh_availability()

func _on_cancelled() -> void:
	_streaming = false
	_active_assistant = null
	status.text = "已停止生成。"
	_refresh_availability()

func _on_unavailable(_message: String) -> void:
	_chat_blocked = true
	_streaming = false
	_active_assistant = null
	status.text = UNAVAILABLE_TEXT
	_refresh_availability()

func _on_failed(message: String) -> void:
	status.text = message
	_streaming = false
	_active_assistant = null
	_refresh_availability()

func _on_history_loaded(items: Array) -> void:
	if _streaming:
		return
	_clear_messages()
	if items.is_empty():
		empty_state.text = "尚无对话。"
		empty_state.visible = true
		return
	for item in items:
		if not item is Dictionary:
			continue
		var text := str(item.get("text", ""))
		if text.is_empty():
			continue
		var role := str(item.get("role", ""))
		var prefix := ""
		if role == "user":
			prefix = "你："
		elif role == "assistant":
			prefix = _persona_display + "："
		_add_message(prefix, text)
	_scroll_to_bottom()

func _on_history_unavailable(message: String) -> void:
	if message.is_empty():
		status.text = "历史记录未接入。"
	else:
		status.text = "历史记录未接入：%s" % message

func _clear_messages() -> void:
	for child in messages.get_children():
		if child == empty_state:
			continue
		messages.remove_child(child)
		child.queue_free()
	empty_state.visible = true

func _add_message(prefix: String, text: String) -> Label:
	if empty_state:
		empty_state.visible = false
	var label := Label.new()
	label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	label.text = prefix + text
	label.add_theme_color_override("font_color", _palette().text)
	# Always a card, never a bare label: `classic` renders the card fully
	# transparent, so both looks share one message node and a style change is a
	# restyle instead of a rebuild of the conversation.
	var card := PanelContainer.new()
	card.set_meta("chat_card", true)
	card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	card.add_child(label)
	_style_card(card)
	messages.add_child(card)
	return label

func _scroll_to_bottom() -> void:
	if scroll == null:
		return
	await get_tree().process_frame
	scroll.scroll_vertical = int(scroll.get_v_scroll_bar().max_value)
