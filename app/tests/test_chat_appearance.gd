extends SceneTree
## 对话窗口外观 (schema v17): 两个窗口样式、三种背景、卡片不透明度。
##
## 设置页那一半查: 控件存在且落在 AI 页、默认值、变灰规则 (只有图片模式能填路径,
## 只有宽屏样式有不透明度)、只发变化键的 patch、以及 v16 服务收不到 v17 的键。
##
## 对话窗口那一半查真正渲染出来的东西: 卡片的 stylebox 透明度、切样式后已有消息
## 不被重建、背景层三选一、图片路径坏了退回纯色, 以及「重复应用同一份设置不会把
## 用户刚拖过的窗口尺寸拍回去」——设置每存一次都会重新应用, 这个回归没人会注意到。

const SettingsWindow = preload("res://scripts/ui/settings_window.gd")
const ChatWindow = preload("res://scripts/ui/chat_window.gd")

var checks := 0
var failures := 0

func check(value: bool, label: String) -> void:
	checks += 1
	if not value:
		failures += 1
		push_error(label)

func _initialize() -> void:
	create_timer(90.0).timeout.connect(func(): quit(3))
	call_deferred("_run")

func _run() -> void:
	await _test_controls_exist_on_the_ai_page()
	await _test_defaults_and_locking()
	await _test_patch_carries_only_changed_appearance_keys()
	await _test_v16_service_never_receives_appearance_keys()
	await _test_unknown_stored_values_render_the_default()
	await _test_image_status_line()
	await _test_window_defaults_and_empty_group()
	await _test_wide_cards_use_the_opacity()
	await _test_classic_has_no_card()
	await _test_restyle_keeps_the_conversation()
	await _test_background_layers()
	await _test_image_background_and_fallback()
	await _test_style_resize_does_not_fight_the_user()
	print("CHAT_APPEARANCE_TESTS checks=", checks, " failures=", failures)
	quit(0 if failures == 0 else 1)


func _settings(dialogue = null, schema := 17) -> Dictionary:
	var entry := {
		"name": "deepseek", "base_url": "https://api.deepseek.com",
		"chat_path": "/v1/chat/completions", "model": "deepseek-chat",
		"vision_model": "", "temperature": 0.8, "max_tokens": 800,
		"connect_timeout_ms": 5000, "request_timeout_ms": 30000,
		"max_retries": 1, "currency": "USD",
		"input_price_per_million": 0.0, "output_price_per_million": 0.0,
		"thinking": "auto", "reasoning_effort": "high", "verify_ssl": true,
		"embedding": {"enabled": false, "model": "", "dimensions": 0},
	}
	var ai := {
		"providers": {"default": entry}, "active": "default",
		"daily_token_budget": 120000, "monthly_cost_budget": 15.0,
		"web_search": {"enabled": false, "engine": "baidu",
			"max_results": 5, "fetch_pages": false},
	}
	for key in ["model", "base_url", "chat_path", "temperature", "max_tokens",
			"connect_timeout_ms", "request_timeout_ms", "max_retries", "currency",
			"input_price_per_million", "output_price_per_million", "thinking",
			"reasoning_effort", "embedding", "verify_ssl", "vision_model"]:
		ai[key] = entry[key]
	ai["provider"] = entry.name
	var document := {
		"schema_version": schema, "user_name": "你", "scale": 1.0, "ai": ai,
		"autonomy": {"enabled": false}, "behavior": {"enabled": true},
		"voice": {"enabled": true}, "memory": {}, "expression": {}, "growth": {},
		"desktop": {}, "performance": {}, "bubble": {}, "greeting": {},
		"hotkeys": {}, "privacy": {}, "vision": {},
	}
	if dialogue != null:
		document["dialogue"] = dialogue
	return document


func _host() -> Array:
	var host := Node.new()
	root.add_child(host)
	var fake := FakeService.new()
	host.add_child(fake)
	var window := SettingsWindow.new()
	window.visible = false
	host.add_child(window)
	return [host, fake, window]


func _save(window) -> Dictionary:
	var patches: Array = []
	var collector = func(value: Dictionary): patches.append(value)
	window.save_requested.connect(collector)
	window._save()
	window.save_requested.disconnect(collector)
	return patches[0] if not patches.is_empty() else {}


func _page_owner(node: Node) -> String:
	var current := node
	while current != null:
		if current.name.begins_with("AiPage"):
			return str(current.name)
		current = current.get_parent()
	return ""


## A chat window with one message on it, so the card assertions have something
## to look at.
func _chat() -> Window:
	var chat := ChatWindow.new()
	chat.visible = false
	root.add_child(chat)
	chat.apply_appearance({})
	return chat


func _first_card(chat) -> PanelContainer:
	var cards := _cards(chat)
	return cards[0] if not cards.is_empty() else null


## Message cards only. `empty_state` also lives under `messages`, so counting
## children would count the placeholder as a message.
func _cards(chat) -> Array:
	var found: Array = []
	for child in chat.messages.get_children():
		if child is PanelContainer and child.has_meta("chat_card"):
			found.append(child)
	return found


func _card_style(card: PanelContainer) -> StyleBoxFlat:
	var box: Variant = card.get_theme_stylebox("panel")
	return box if box is StyleBoxFlat else null


func _test_controls_exist_on_the_ai_page() -> void:
	var parts := _host()
	var window = parts[2]
	await process_frame
	check(window.dialogue_chat_style is OptionButton, "the AI page has a window-style picker")
	check(window.dialogue_background is OptionButton, "the AI page has a background picker")
	check(window.dialogue_background_image is LineEdit, "the AI page has an image path field")
	check(window.dialogue_image_browse is Button, "the image path has a browse button")
	check(window.dialogue_card_opacity is HSlider, "the AI page has a card-opacity slider")
	for control in [window.dialogue_chat_style, window.dialogue_background,
			window.dialogue_card_opacity]:
		check(_page_owner(control) == "AiPage",
			"the appearance controls sit on AiPage, got '%s'" % _page_owner(control))
	# The picker offers exactly the vocabulary the service accepts.
	var styles: Array = []
	for index in range(window.dialogue_chat_style.item_count):
		styles.append(str(window.dialogue_chat_style.get_item_metadata(index)))
	check(styles == ["wide", "classic"],
		"the style picker offers both stored values, got %s" % str(styles))
	var modes: Array = []
	for index in range(window.dialogue_background.item_count):
		modes.append(str(window.dialogue_background.get_item_metadata(index)))
	check(modes == ["solid", "theme", "image"],
		"the background picker offers all three modes, got %s" % str(modes))
	window.free()
	parts[0].free()


func _test_defaults_and_locking() -> void:
	var parts := _host()
	var window = parts[2]
	await process_frame
	window.show_status("ready", "后台服务已连接")
	window.populate(_settings(null, 17))
	await process_frame
	check(window._option_value(window.dialogue_chat_style) == "wide",
		"an empty document shows the card layout")
	check(window._option_value(window.dialogue_background) == "solid",
		"an empty document shows the flat background")
	check(window.dialogue_background_image.text == "", "no image path by default")
	check(is_equal_approx(float(window.dialogue_card_opacity.value), 0.84),
		"card opacity defaults to 84%%, got %s" % str(window.dialogue_card_opacity.value))
	check(window.dialogue_card_opacity_value.text == "84%",
		"the percentage label follows the slider, got '%s'"
			% window.dialogue_card_opacity_value.text)
	# Only the image mode lets the path be edited.
	check(not window.dialogue_background_image.editable,
		"the path field is locked while the background is flat")
	check(window.dialogue_image_browse.disabled,
		"the browse button is locked while the background is flat")
	window._select_option(window.dialogue_background, "image")
	window._refresh_dialogue_controls()
	check(window.dialogue_background_image.editable,
		"choosing image mode unlocks the path field")
	check(not window.dialogue_image_browse.disabled,
		"choosing image mode unlocks the browse button")
	# The opacity slider only means something in the card layout.
	window._select_option(window.dialogue_chat_style, "classic")
	window._refresh_dialogue_controls()
	check(not window.dialogue_card_opacity.editable,
		"the classic layout has no card, so the opacity slider locks")
	window._select_option(window.dialogue_chat_style, "wide")
	window._refresh_dialogue_controls()
	check(window.dialogue_card_opacity.editable,
		"the card layout unlocks the opacity slider")
	window.free()
	parts[0].free()


func _test_patch_carries_only_changed_appearance_keys() -> void:
	var parts := _host()
	var window = parts[2]
	await process_frame
	window.show_status("ready", "后台服务已连接")
	window.populate(_settings({
		"roleplay_enabled": false, "roleplay_scene": "", "roleplay_cast": "",
		"reply_voice_enabled": true, "chat_style": "wide",
		"background_mode": "solid", "background_image": "", "card_opacity": 0.84,
	}, 17))
	await process_frame
	check(not _save(window).has("dialogue"),
		"an untouched appearance page sends no dialogue group")

	window._select_option(window.dialogue_chat_style, "classic")
	var patch := _save(window)
	check(patch.has("dialogue"), "a changed style sends the dialogue group")
	check(patch.dialogue.keys() == ["chat_style"],
		"only the changed style travels, got %s" % str(patch.dialogue.keys()))
	check(patch.dialogue.chat_style == "classic", "the patch carries the new style")

	# The slider produces a two-decimal value, never a float with a tail.
	window.populate(_settings({
		"roleplay_enabled": false, "roleplay_scene": "", "roleplay_cast": "",
		"reply_voice_enabled": true, "chat_style": "wide",
		"background_mode": "solid", "background_image": "", "card_opacity": 0.84,
	}, 17))
	await process_frame
	window.dialogue_card_opacity.value = 0.5
	patch = _save(window)
	check(patch.dialogue.keys() == ["card_opacity"],
		"only the changed opacity travels, got %s" % str(patch.dialogue.keys()))
	check(patch.dialogue.card_opacity == 0.5,
		"the opacity travels as 0.5, got %s" % str(patch.dialogue.card_opacity))

	# Unchanged default must not be re-sent because of float noise.
	window.populate(_settings({
		"roleplay_enabled": false, "roleplay_scene": "", "roleplay_cast": "",
		"reply_voice_enabled": true, "chat_style": "wide",
		"background_mode": "solid", "background_image": "", "card_opacity": 0.84,
	}, 17))
	await process_frame
	check(not _save(window).has("dialogue"),
		"re-populating with the stored 84%% produces no patch")
	window.free()
	parts[0].free()


func _test_v16_service_never_receives_appearance_keys() -> void:
	var parts := _host()
	var window = parts[2]
	await process_frame
	window.show_status("ready", "后台服务已连接")
	window.populate(_settings({
		"roleplay_enabled": false, "roleplay_scene": "", "roleplay_cast": "",
		"reply_voice_enabled": true,
	}, 16))
	await process_frame
	check(window.dialogue_chat_style.disabled,
		"a v16 service locks the style picker")
	check(window.dialogue_background.disabled,
		"a v16 service locks the background picker")
	check(window.dialogue_image_status.text.contains("不支持"),
		"the page says why the controls are locked, got '%s'"
			% window.dialogue_image_status.text)
	# Even a forced control change must not leak a v17 key into a v16 patch.
	window._select_option(window.dialogue_chat_style, "classic")
	window.dialogue_card_opacity.value = 0.2
	var patch := _save(window)
	check(not patch.has("dialogue"),
		"a v16 service receives no appearance key at all, got %s" % str(patch))
	window.free()
	parts[0].free()


func _test_unknown_stored_values_render_the_default() -> void:
	var parts := _host()
	var window = parts[2]
	await process_frame
	window.show_status("ready", "后台服务已连接")
	# A hand-edited document: values outside the vocabulary must not leave the
	# page showing option 0 while claiming to store something else.
	window.populate(_settings({
		"roleplay_enabled": false, "roleplay_scene": "", "roleplay_cast": "",
		"reply_voice_enabled": true, "chat_style": "compact",
		"background_mode": "colour", "background_image": "x",
		"card_opacity": 9.0,
	}, 17))
	await process_frame
	check(window._option_value(window.dialogue_chat_style) == "wide",
		"an unknown style falls back to the shipped one")
	check(window._option_value(window.dialogue_background) == "solid",
		"an unknown background falls back to the shipped one")
	check(is_equal_approx(float(window.dialogue_card_opacity.value), 1.0),
		"an out-of-range opacity is clamped, got %s"
			% str(window.dialogue_card_opacity.value))
	# And none of it travels back as an "edit": the baseline holds the clamped form.
	check(not _save(window).has("dialogue"),
		"a normalised document produces no patch")
	window.free()
	parts[0].free()


func _test_image_status_line() -> void:
	var parts := _host()
	var window = parts[2]
	await process_frame
	window.show_status("ready", "后台服务已连接")
	window.populate(_settings({
		"roleplay_enabled": false, "roleplay_scene": "", "roleplay_cast": "",
		"reply_voice_enabled": true, "chat_style": "wide",
		"background_mode": "image", "background_image": "", "card_opacity": 0.84,
	}, 17))
	await process_frame
	check(window.dialogue_image_status.text.contains("还没有选择"),
		"image mode with no path says so, got '%s'" % window.dialogue_image_status.text)
	window.dialogue_background_image.text = "D:/definitely/not/here.png"
	window._refresh_dialogue_controls()
	check(window.dialogue_image_status.text.contains("找不到"),
		"a missing file is named, got '%s'" % window.dialogue_image_status.text)
	window.free()
	parts[0].free()


func _test_window_defaults_and_empty_group() -> void:
	var chat := _chat()
	await process_frame
	check(chat.appearance.chat_style == "wide", "the window defaults to the card layout")
	check(chat.appearance.background_mode == "solid",
		"the window defaults to the flat background")
	check(chat.appearance.background_image == "", "the window starts with no image")
	check(is_equal_approx(float(chat.appearance.card_opacity), 0.84),
		"the window defaults to 84%% cards")
	# A document from a service with no dialogue group at all renders the same
	# defaults instead of failing.
	chat.apply_appearance({})
	check(chat.appearance.chat_style == "wide", "an empty group keeps the defaults")
	# A damaged group is per-key: one bad value must not discard the good ones.
	chat.apply_appearance({"chat_style": "classic", "card_opacity": "lots"})
	check(chat.appearance.chat_style == "classic", "a good key survives a bad sibling")
	check(is_equal_approx(float(chat.appearance.card_opacity), 0.84),
		"a non-numeric opacity falls back to the default")
	chat.free()


func _test_wide_cards_use_the_opacity() -> void:
	var chat := _chat()
	chat.apply_appearance({"chat_style": "wide", "card_opacity": 0.6})
	chat._add_message("你：", "你好")
	await process_frame
	var card := _first_card(chat)
	check(card != null, "a message is wrapped in a card")
	var box := _card_style(card)
	check(box != null, "the card carries a flat stylebox")
	if box != null:
		check(is_equal_approx(box.bg_color.a, 0.6),
			"the card alpha is the configured opacity, got %f" % box.bg_color.a)
		check(box.corner_radius_top_left == 10,
			"the card layout rounds its corners, got %d" % box.corner_radius_top_left)
		check(box.content_margin_left >= 10,
			"the card layout pads its text, got %f" % box.content_margin_left)
	chat.free()


func _test_classic_has_no_card() -> void:
	var chat := _chat()
	chat.apply_appearance({"chat_style": "classic", "card_opacity": 0.6})
	chat._add_message("你：", "你好")
	await process_frame
	var card := _first_card(chat)
	check(card != null, "the classic layout still wraps the message")
	var box := _card_style(card)
	if box != null:
		check(box.bg_color.a == 0.0,
			"the classic card is invisible, got alpha %f" % box.bg_color.a)
		check(box.corner_radius_top_left == 0,
			"the classic card has square corners, got %d" % box.corner_radius_top_left)
		check(box.content_margin_left <= 2,
			"the classic card has almost no padding, got %f" % box.content_margin_left)
	# The classic window is the smaller of the two.
	check(chat.size == ChatWindow.STYLE_SIZE["classic"],
		"the classic layout uses its own window size, got %s" % str(chat.size))
	chat.free()


func _test_restyle_keeps_the_conversation() -> void:
	var chat := _chat()
	chat.apply_appearance({"chat_style": "wide", "card_opacity": 0.84})
	chat._add_message("你：", "第一条")
	chat._add_message("她：", "第二条")
	await process_frame
	check(_cards(chat).size() == 2, "two messages are on screen")
	# Switching looks must not rebuild (and so must not lose) the conversation.
	chat.apply_appearance({"chat_style": "classic", "card_opacity": 0.3})
	check(_cards(chat).size() == 2,
		"a style change keeps both messages, got %d" % _cards(chat).size())
	var first := _first_card(chat)
	var box := _card_style(first)
	check(box != null and box.bg_color.a == 0.0,
		"the existing card is restyled without being recreated")
	chat.apply_appearance({"chat_style": "wide", "card_opacity": 0.3})
	box = _card_style(_first_card(chat))
	check(box != null and is_equal_approx(box.bg_color.a, 0.3),
		"switching back applies the new opacity to the same cards")
	chat.free()


func _test_background_layers() -> void:
	var chat := _chat()
	chat.apply_appearance({"background_mode": "solid"})
	check(chat._background.visible, "the flat colour is always painted")
	check(not chat._gradient.visible, "solid mode hides the gradient")
	check(not chat._image_rect.visible, "solid mode hides the image")
	check(not chat._scrim.visible, "solid mode hides the scrim")

	chat.apply_appearance({"background_mode": "theme"})
	check(chat._gradient.visible, "theme mode shows the gradient")
	check(chat._gradient.texture != null, "the gradient has a texture")
	check(not chat._image_rect.visible, "theme mode hides the image")

	chat.apply_appearance({"background_mode": "solid"})
	check(not chat._gradient.visible, "switching back hides the gradient again")
	chat.free()


func _test_image_background_and_fallback() -> void:
	var chat := _chat()
	# A missing file is the common case (the user moved or deleted it).
	chat.apply_appearance({"background_mode": "image",
		"background_image": "D:/definitely/not/here.png"})
	check(not chat._image_rect.visible,
		"a missing image falls back to the flat colour")
	check(not chat._scrim.visible, "a missing image leaves no scrim behind")
	check(not chat.background_error.is_empty(),
		"a missing image is reported, got '%s'" % chat.background_error)
	check(chat._background.visible, "the flat colour still paints under a failure")

	# A real file, written and read through the same path the app would use.
	var image := Image.create(8, 6, false, Image.FORMAT_RGB8)
	image.fill(Color("2f6f9f"))
	var relative := "user://appearance-test.png"
	var error := image.save_png(relative)
	check(error == OK, "the test image is written, got %d" % error)
	var absolute := ProjectSettings.globalize_path(relative)
	chat.apply_appearance({"background_mode": "image", "background_image": absolute})
	check(chat._image_rect.visible, "a readable image is shown")
	check(chat._image_rect.texture != null, "the image layer has a texture")
	check(chat._scrim.visible, "the scrim covers the image for contrast")
	check(chat.background_error.is_empty(),
		"a readable image reports no error, got '%s'" % chat.background_error)
	check(is_equal_approx(chat._scrim.color.a, ChatWindow.IMAGE_SCRIM_ALPHA),
		"the scrim uses the documented alpha, got %f" % chat._scrim.color.a)
	DirAccess.remove_absolute(absolute)
	chat.free()


func _test_style_resize_does_not_fight_the_user() -> void:
	var chat := _chat()
	chat.apply_appearance({"chat_style": "wide"})
	check(chat.size == ChatWindow.STYLE_SIZE["wide"],
		"the card layout applies its window size, got %s" % str(chat.size))
	check(chat.get_meta("preferred_size") == ChatWindow.STYLE_SIZE["wide"],
		"placeing metadata follows the style size")
	# The user drags the window to a size they like. Every later save re-applies
	# the same style; that must not snap the window back.
	var chosen := Vector2i(700, 520)
	chat.size = chosen
	chat.apply_appearance({"chat_style": "wide", "card_opacity": 0.5})
	check(chat.size == chosen,
		"re-applying the same style keeps the user's size, got %s" % str(chat.size))
	# An actual style change does resize, because that is what the user asked for.
	chat.apply_appearance({"chat_style": "classic"})
	check(chat.size == ChatWindow.STYLE_SIZE["classic"],
		"changing the style applies the new size, got %s" % str(chat.size))
	chat.free()


class FakeService extends Node:
	signal request_finished(id: String, type: String, payload: Dictionary)
	signal event_received(id: String, type: String, payload: Dictionary)
	signal capabilities_received(features: Dictionary, personas: Array)
	var state := "ready"
	var features := {}
	var personas: Array = []
	var requests: Array = []
	var _sequence := 0

	func request(type: String, payload: Dictionary, timeout := 8.0) -> String:
		_sequence += 1
		var id := "fake-%d" % _sequence
		requests.append({"id": id, "type": type, "payload": payload, "timeout": timeout})
		return id