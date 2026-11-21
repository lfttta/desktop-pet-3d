extends SceneTree
## Schema v16 对话群与端点 TLS 开关: AI 页新增的四个控件、默认值、变灰规则、
## 只发变化键的 patch、v15 服务收不到 dialogue 群, 以及 verify_ssl 取反的极性。
##
## 也覆盖 B/D 的朗读闸门: main.gd 不再把 `speech_requested` 直连播放器, 而是
## 先查 dialogue.reply_voice_enabled; chat_window.gd 用公开方法交出同一个答案,
## 调用方不必反射读私有字段。朗读默认是开的——v16 之前回复本来就是直连朗读的,
## 这个开关是给用户关掉用的; 没有 dialogue 群的升级文档同样按开处理。

const SettingsWindow = preload("res://scripts/ui/settings_window.gd")
const ChatWindow = preload("res://scripts/ui/chat_window.gd")
const MainWindow = preload("res://scripts/main.gd")
const TtsPlayer = preload("res://scripts/audio/tts_player.gd")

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
	await _test_controls_and_defaults()
	await _test_fields_grey_out_with_roleplay_off()
	await _test_patch_only_carries_changed_keys()
	await _test_schema_boundaries()
	await _test_verify_ssl_polarity()
	await _test_automation_page_holds_the_automations()
	await _test_chat_window_reply_voice_accessor()
	await _test_main_speech_gate()
	await _test_speech_switch_layers()
	await _test_upgraded_document_still_speaks()
	print("DIALOGUE_SETTINGS_TESTS checks=", checks, " failures=", failures)
	quit(0 if failures == 0 else 1)


func _endpoint(extra: Dictionary = {}) -> Dictionary:
	var entry := {
		"name": "deepseek", "base_url": "https://api.deepseek.com",
		"chat_path": "/v1/chat/completions", "model": "deepseek-chat",
		"vision_model": "", "temperature": 0.8, "max_tokens": 800,
		"connect_timeout_ms": 5000, "request_timeout_ms": 30000,
		"max_retries": 1, "currency": "USD",
		"input_price_per_million": 0.0, "output_price_per_million": 0.0,
		"thinking": "auto", "reasoning_effort": "high",
		"verify_ssl": true,
		"embedding": {"enabled": false, "model": "", "dimensions": 0},
	}
	entry.merge(extra, true)
	return entry


## A v16 document shaped the way the service projects one: an endpoint map plus
## the flat mirror of the active entry.
func _settings(dialogue = null, schema := 16, verify_ssl := true) -> Dictionary:
	var entry := _endpoint({"verify_ssl": verify_ssl})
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
		"schema_version": schema, "user_name": "你", "scale": 1.0,
		"ai": ai,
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
	check(patches.size() == 1, "saving emits exactly one patch")
	return patches[0] if not patches.is_empty() else {}

## Every new control exists, and an empty document shows the service defaults:
## role-play off, both text fields empty, reply reading on (the pre-v16
## behaviour, which the switch opts out of), certificate check on (so the skip
## switch is unticked).
func _test_controls_and_defaults() -> void:
	var parts := _host()
	var window = parts[2]
	await process_frame
	check(window.dialogue_roleplay_enabled != null, "the AI page has a role-play switch")
	check(window.dialogue_roleplay_scene != null, "the AI page has a scene text field")
	check(window.dialogue_roleplay_cast != null, "the AI page has a cast text field")
	check(window.dialogue_reply_voice != null, "the AI page has a reply-reading switch")
	check(window.ai_verify_ssl_skip != null, "the AI page has a certificate skip switch")
	check(window.ai_verify_ssl_hint != null, "the certificate skip switch has an explanation")
	# They belong to the AI page, not to the automation page or 基础.
	for control in [window.dialogue_roleplay_enabled, window.dialogue_reply_voice,
			window.ai_verify_ssl_skip]:
		check(_page_owner(control) == "AiPage",
			"the dialogue and TLS controls sit on AiPage, got '%s'" % _page_owner(control))
	check(window.ai_verify_ssl_hint.text.contains("被读到")
		and window.ai_verify_ssl_hint.text.contains("篡改"),
		"the explanation names reading and tampering, got '%s'" % window.ai_verify_ssl_hint.text)
	check(window.dialogue_roleplay_scene is TextEdit and window.dialogue_roleplay_cast is TextEdit,
		"the scene and cast fields are multiline")

	window.populate(_settings(null, 16, true))
	await process_frame
	check(not window.dialogue_roleplay_enabled.button_pressed, "role-play defaults to off")
	check(window.dialogue_roleplay_scene.text == "", "the scene defaults to empty")
	check(window.dialogue_roleplay_cast.text == "", "the cast defaults to empty")
	check(window.dialogue_reply_voice.button_pressed,
		"reply reading defaults to on, the pre-v16 behaviour")
	# The switch shows the *opt-out*, so a stored verify_ssl=true must read as
	# "do not skip".
	check(not window.ai_verify_ssl_skip.button_pressed,
		"verify_ssl=true shows as a cleared skip switch")

	# Stored values come back, and a value one character past the cap is clipped
	# to the cap instead of travelling and being rejected.
	var long_scene := "场".repeat(SettingsWindow.DIALOGUE_SCENE_MAX + 1)
	var long_cast := "人".repeat(SettingsWindow.DIALOGUE_CAST_MAX + 1)
	window.populate(_settings({
		"roleplay_enabled": true, "roleplay_scene": long_scene,
		"roleplay_cast": long_cast, "reply_voice_enabled": true,
	}, 16, true))
	await process_frame
	check(window.dialogue_roleplay_enabled.button_pressed,
		"populate restores dialogue.roleplay_enabled")
	check(window.dialogue_reply_voice.button_pressed,
		"populate restores dialogue.reply_voice_enabled")
	check(window.dialogue_roleplay_scene.text.length() == SettingsWindow.DIALOGUE_SCENE_MAX,
		"a stored scene is clipped to 500 chars, got %d" % window.dialogue_roleplay_scene.text.length())
	check(window.dialogue_roleplay_cast.text.length() == SettingsWindow.DIALOGUE_CAST_MAX,
		"a stored cast is clipped to 600 chars, got %d" % window.dialogue_roleplay_cast.text.length())
	window.free()
	parts[0].free()


## With role-play off the service ignores scene and cast, so both fields lock;
## switching it on unlocks them. A pre-v16 service locks every dialogue control.
func _test_fields_grey_out_with_roleplay_off() -> void:
	var parts := _host()
	var window = parts[2]
	await process_frame
	window.show_status("ready", "后台服务已连接")
	window.populate(_settings({"roleplay_enabled": false, "roleplay_scene": "旧场景"}, 16))
	await process_frame
	check(not window.dialogue_roleplay_scene.editable,
		"the scene field is greyed out while role-play is off")
	check(not window.dialogue_roleplay_cast.editable,
		"the cast field is greyed out while role-play is off")
	check(not window.dialogue_roleplay_enabled.disabled,
		"the switch itself stays clickable so role-play can be turned on")

	window.dialogue_roleplay_enabled.button_pressed = true
	window._refresh_dialogue_controls()
	check(window.dialogue_roleplay_scene.editable, "the scene field unlocks with role-play on")
	check(window.dialogue_roleplay_cast.editable, "the cast field unlocks with role-play on")

	# Reply reading is independent of the role-play switch.
	window.dialogue_roleplay_enabled.button_pressed = false
	window._refresh_dialogue_controls()
	check(not window.dialogue_reply_voice.disabled,
		"the reply-reading switch is independent of role-play")
	window.free()
	parts[0].free()

	# A v15 service rejects the whole dialogue group, so nothing there is editable.
	var parts15 := _host()
	var v15 = parts15[2]
	await process_frame
	v15.show_status("ready", "后台服务已连接")
	v15.populate(_settings(null, 15))
	await process_frame
	check(v15.dialogue_roleplay_enabled.disabled, "a v15 service locks the role-play switch")
	check(v15.dialogue_reply_voice.disabled, "a v15 service locks the reply-reading switch")
	check(not v15.dialogue_roleplay_scene.editable and not v15.dialogue_roleplay_cast.editable,
		"a v15 service locks both text fields")
	v15.free()
	parts15[0].free()


## An untouched page sends no dialogue group; changing one key sends only that
## key. This is what keeps a save from rewriting a value the page never saw.
func _test_patch_only_carries_changed_keys() -> void:
	var parts := _host()
	var window = parts[2]
	await process_frame
	window.show_status("ready", "后台服务已连接")
	window.populate(_settings({"roleplay_enabled": true,
		"roleplay_scene": "雨夜便利店", "roleplay_cast": "",
		"reply_voice_enabled": false}, 16))
	await process_frame
	var patch := _save(window)
	check(not patch.has("dialogue"), "an untouched dialogue sends no group at all")

	window.dialogue_reply_voice.button_pressed = true
	patch = _save(window)
	check(patch.has("dialogue"), "a changed switch sends the dialogue group")
	check(patch.dialogue.keys() == ["reply_voice_enabled"],
		"only the changed key travels, got %s" % str(patch.dialogue.keys()))
	check(patch.dialogue.reply_voice_enabled == true, "the patch carries the new value")

	window.dialogue_roleplay_scene.text = "换了个场景"
	patch = _save(window)
	# The diff is against the populated baseline, like the island and balance
	# pages: `reply_voice_enabled` still differs from it, so it travels again,
	# while role-play and the cast were never touched and stay out.
	check(patch.dialogue.has("roleplay_scene"), "an edited scene travels in the patch")
	check(patch.dialogue.keys().size() == 2,
		"only the two keys that differ from the baseline travel, got %s"
			% str(patch.dialogue.keys()))
	check(not patch.dialogue.has("roleplay_enabled"),
		"role-play was echoed back unchanged and stays out of the patch")
	check(not patch.dialogue.has("roleplay_cast"),
		"the untouched cast stays out of the patch")

	# Re-populating with what the save stored makes the page agree with the
	# document again, and the next save carries nothing.
	window.populate(_settings({"roleplay_enabled": true,
		"roleplay_scene": "换了个场景", "roleplay_cast": "",
		"reply_voice_enabled": true}, 16))
	await process_frame
	check(_save(window).has("dialogue") == false,
		"a page repopulated from the saved document sends no dialogue group")
	window.free()
	parts[0].free()


## A v15 service must receive no dialogue group and no verify_ssl key; a v16
## service receives both.
func _test_schema_boundaries() -> void:
	var parts := _host()
	var window = parts[2]
	await process_frame
	window.show_status("ready", "后台服务已连接")
	window.populate(_settings({"roleplay_enabled": true, "roleplay_scene": "场景"}, 15))
	await process_frame
	window.dialogue_roleplay_enabled.button_pressed = false
	window.dialogue_reply_voice.button_pressed = true
	var patch := _save(window)
	check(not patch.has("dialogue"), "a v15 service receives no dialogue group")
	check(not patch.ai.providers["default"].has("verify_ssl"),
		"a v15 endpoint entry carries no verify_ssl key")

	var parts16 := _host()
	var v16 = parts16[2]
	await process_frame
	v16.show_status("ready", "后台服务已连接")
	v16.populate(_settings(null, 16))
	await process_frame
	check(not v16.ai_verify_ssl_skip.disabled, "a v16 service unlocks the TLS switch")
	patch = _save(v16)
	check(patch.ai.providers["default"].has("verify_ssl"),
		"a v16 endpoint entry carries verify_ssl")
	check(patch.ai.providers["default"].verify_ssl == true,
		"an untouched TLS switch keeps verification on")
	v16.free()
	parts16[0].free()
	window.free()
	parts[0].free()


## The switch is the inverse of the stored key: default true reads as unchecked,
## a stored false reads as checked, and ticking it writes false back.
func _test_verify_ssl_polarity() -> void:
	var parts := _host()
	var window = parts[2]
	await process_frame
	window.show_status("ready", "后台服务已连接")
	window.populate(_settings(null, 16, true))
	await process_frame
	check(not window.ai_verify_ssl_skip.button_pressed,
		"verify_ssl=true means the skip switch is NOT on")
	check(window.ai_verify_ssl_hint.visible, "the explanation is on screen")

	window.ai_verify_ssl_skip.button_pressed = true
	var patch := _save(window)
	check(patch.ai.providers["default"].verify_ssl == false,
		"ticking the skip switch stores verify_ssl=false, got %s"
			% str(patch.ai.providers["default"].verify_ssl))

	window.populate(_settings(null, 16, false))
	await process_frame
	check(window.ai_verify_ssl_skip.button_pressed,
		"a stored verify_ssl=false shows the skip switch as on")
	window.ai_verify_ssl_skip.button_pressed = false
	patch = _save(window)
	check(patch.ai.providers["default"].verify_ssl == true,
		"clearing the skip switch restores verify_ssl=true")
	window.free()
	parts[0].free()


## C: the automations live on one page and nowhere else. The 自动化与联动 page
## keeps the 主动 tab slot, so the strip stays eight tabs, and the controls the
## ask listed are hosted by it rather than by 基础.
func _test_automation_page_holds_the_automations() -> void:
	var window := SettingsWindow.new()
	window.visible = false
	root.add_child(window)
	await process_frame
	check(window.tabs.get_tab_count() == 8,
		"the automation page replaces a tab instead of adding one, got %d"
			% window.tabs.get_tab_count())
	check(window.tabs.get_tab_title(5) == "自动化与联动",
		"the sixth tab is 自动化与联动, got '%s'" % window.tabs.get_tab_title(5))
	check(window.tabs.get_node_or_null("AutomationPage") != null,
		"the page node is named AutomationPage")

	var expected_page := {
		"an autonomy switch": window.autonomy_enabled,
		"the cloud proactive switch": window.cloud_proactive,
		"the minimum gap": window.autonomy_min_gap,
		"the per-hour cap": window.autonomy_max_hour,
		"the quiet start": window.quiet_start_input,
		"the quiet end": window.quiet_end_input,
		"the quiet duration": window.quiet_minutes,
		"the manual quiet button": window.quiet_button,
		"the behavior switch": window.behavior_enabled,
		"the walk switch": window.walk_enabled,
		"the desktop switch": window.desktop_enabled,
		"the idle threshold": window.desktop_idle,
		"the sampling interval": window.desktop_poll,
		"the fullscreen policy": window.fullscreen_policy,
		"the dnd policy": window.dnd_policy,
		"the work focus policy": window.work_focus_policy,
		"the idle policy": window.idle_policy,
		"the vision interval": window.vision_interval,
		"the vision gap": window.vision_min_gap,
		"the bubble switch": window.bubble_enabled,
		"the bubble duration": window.bubble_duration,
		"the greeting switch": window.greeting_enabled,
		"the greeting cooldown": window.greeting_cooldown,
	}
	for label in expected_page.keys():
		var control: Node = expected_page[label]
		check(control != null, "the page has %s" % label)
		check(_page_owner(control) == "AutomationPage",
			"%s sits on AutomationPage, got '%s'" % [label, _page_owner(control)])

	# The island section and the frame rates stay on 基础: they are not
	# automation, and moving them would be a change the ask did not request.
	for control in [window.island_enabled, window.name_input, window.idle_fps]:
		check(_page_owner(control) == "BasicPage",
			"non-automation control stays on BasicPage, got '%s'" % _page_owner(control))
	# …and no automation control is left behind on the page it came from.
	check(_page_owner(window.behavior_enabled) == "AutomationPage",
		"the behavior switch left the 基础 page, got '%s'"
			% _page_owner(window.behavior_enabled))
	window.free()


## The page a control is hosted by, found by walking up to the ScrollContainer
## the page builder created. Returns "" when the control is not in a named page.
func _page_owner(control: Node) -> String:
	var node := control
	while node != null:
		if node.name in ["BasicPage", "FeaturesPage", "AiPage", "MemoryPage",
				"ExpressionPage", "AutomationPage", "GrowthPage", "UsagePage"]:
			return str(node.name)
		node = node.get_parent()
	return ""


## D: the chat window hands out the reply-reading answer through a public
## method, so main.gd never reaches into `_settings`.
func _test_chat_window_reply_voice_accessor() -> void:
	var fake := FakeClient.new()
	fake.features = {"chat": {"available": true}}
	root.add_child(fake)
	var chat := ChatWindow.new()
	chat.visible = false
	root.add_child(chat)
	await process_frame
	chat.configure_chat(fake, {"persona_id": "godette"})
	check(chat.reply_voice_enabled(),
		"a document without dialogue reads as on, the pre-v16 behaviour")
	chat.update_settings({"dialogue": {"reply_voice_enabled": true}})
	check(chat.reply_voice_enabled(), "update_settings moves the reply-reading switch")
	chat.update_settings({"dialogue": {"reply_voice_enabled": false}})
	check(not chat.reply_voice_enabled(), "switching it off reads off again")
	# A damaged value must not be truthy: only a real bool counts.
	chat.update_settings({"dialogue": {"reply_voice_enabled": "yes"}})
	check(not chat.reply_voice_enabled(), "a non-bool value reads as off")
	chat.update_settings({"dialogue": "broken"})
	check(not chat.reply_voice_enabled(), "a non-dictionary dialogue group reads as off")
	chat.free()
	fake.free()


## B: replies used to go straight from the session's `speech_requested` to the
## speech player. They now pass through the reply-reading gate in main.gd, which
## sits *on top of* the player's own voice.enabled check rather than replacing it.
func _test_main_speech_gate() -> void:
	var fake := FakeClient.new()
	fake.features = {"chat": {"available": true}}
	root.add_child(fake)
	var chat := ChatWindow.new()
	chat.visible = false
	root.add_child(chat)
	await process_frame
	chat.configure_chat(fake, {"persona_id": "godette"})

	var main := MainWindow.new()
	var player := SpeechProbe.new()
	root.add_child(player)
	main.chat_window = chat
	main.tts_player = player
	main.saved_settings = {"dialogue": {"reply_voice_enabled": false}}
	main._connect_chat_speech()
	var session = chat.get("_session")
	check(session != null, "configure_chat created the session")
	check(session.is_connected("speech_requested", Callable(main, "_on_chat_speech")),
		"the reply speech goes through the gate, not straight to the player")
	check(not session.is_connected("speech_requested", Callable(player, "speak")),
		"the session is no longer wired directly to the speech player")

	# The chat window owns the settings copy main.gd consults.
	chat.update_settings({"dialogue": {"reply_voice_enabled": false}})
	session.speech_requested.emit("别读我")
	check(player.spoken.is_empty(), "a reply is not spoken while the switch is off")
	check(not main.reply_voice_enabled(), "the gate reports off")

	chat.update_settings({"dialogue": {"reply_voice_enabled": true}})
	main.saved_settings = {"dialogue": {"reply_voice_enabled": true}}
	check(main.reply_voice_enabled(), "the gate reports on")
	session.speech_requested.emit("读我")
	check(player.spoken == ["读我"], "a reply is spoken once the switch is on, got %s"
		% str(player.spoken))

	# voice.enabled is a separate layer: the player still refuses on its own.
	player.enabled = false
	session.speech_requested.emit("这一条被播放器拒绝")
	check(player.spoken.size() == 1, "the player's own voice.enabled still silences replies")
	check(player.refusals == 1, "the gate forwards to the player, which refuses itself")

	main.chat_window = null
	main.tts_player = null
	chat.free()
	fake.free()
	main.free()
	player.free()


## Both switches are independent layers, and the reply needs both open: the
## player's `voice.enabled` gates the whole speech backend, the gate in main.gd
## gates assistant replies only. Either one closed silences a reply.
func _test_speech_switch_layers() -> void:
	var fake := FakeClient.new()
	fake.features = {"chat": {"available": true}}
	root.add_child(fake)
	var chat := ChatWindow.new()
	chat.visible = false
	root.add_child(chat)
	await process_frame
	chat.configure_chat(fake, {"persona_id": "godette",
		"dialogue": {"reply_voice_enabled": true}})

	var main := MainWindow.new()
	var player := SpeechProbe.new()
	root.add_child(player)
	main.chat_window = chat
	main.tts_player = player
	main.saved_settings = {"dialogue": {"reply_voice_enabled": true}}
	main._connect_chat_speech()
	var session = chat.get("_session")

	# voice on + reply on: spoken.
	session.speech_requested.emit("两个都开")
	check(player.spoken == ["两个都开"],
		"voice on and reply on speaks the reply, got %s" % str(player.spoken))

	# voice off + reply on: the player refuses on its own.
	player.enabled = false
	session.speech_requested.emit("voice 关")
	check(player.spoken.size() == 1 and player.refusals == 1,
		"voice off with reply on is refused by the player, spoken=%s refusals=%d"
			% [str(player.spoken), player.refusals])

	# voice on + reply off: the gate never forwards.
	player.enabled = true
	chat.update_settings({"dialogue": {"reply_voice_enabled": false}})
	main.saved_settings = {"dialogue": {"reply_voice_enabled": false}}
	session.speech_requested.emit("reply 关")
	check(player.spoken.size() == 1 and player.refusals == 1,
		"reply off with voice on never reaches the player, spoken=%s refusals=%d"
			% [str(player.spoken), player.refusals])

	# voice off + reply off: silent as well, and still no second refusal because
	# the closed gate returns before calling the player at all.
	player.enabled = false
	session.speech_requested.emit("两个都关")
	check(player.spoken.size() == 1 and player.refusals == 1,
		"both switches off stays silent and the gate does not call the player")

	# The probe mirrors the player's gate; the real player must refuse too, so a
	# future change to TtsPlayer that drops that check cannot pass unnoticed.
	player.free()
	main.tts_player = null
	chat.update_settings({"dialogue": {"reply_voice_enabled": true}})
	main.saved_settings = {"dialogue": {"reply_voice_enabled": true}}
	var real := TtsPlayer.new()
	root.add_child(real)
	real.configure(fake)
	main.tts_player = real
	real.set_voice_enabled(false)
	var sent_before: int = fake.requests.size()
	session.speech_requested.emit("真实播放器：voice 关")
	check(fake.requests.size() == sent_before,
		"the real player sends no tts.synthesize while voice.enabled is false, %d -> %d"
			% [sent_before, fake.requests.size()])
	real.set_voice_enabled(true)
	session.speech_requested.emit("真实播放器：voice 开")
	check(fake.requests.size() == sent_before + 1,
		"re-opening voice lets the reply through, %d -> %d"
			% [sent_before, fake.requests.size()])

	main.chat_window = null
	main.tts_player = null
	chat.free()
	fake.free()
	main.free()
	real.free()


## A document stored before schema v16 has no dialogue group, and the pre-v16
## build wired `speech_requested` straight to the player. The upgrade must keep
## that: no group means speak. This is the assertion that catches a silent
## downgrade of existing users.
func _test_upgraded_document_still_speaks() -> void:
	var fake := FakeClient.new()
	fake.features = {"chat": {"available": true}}
	root.add_child(fake)
	var chat := ChatWindow.new()
	chat.visible = false
	root.add_child(chat)
	await process_frame
	# Only the persona: no dialogue group at all.
	var upgraded := {"persona_id": "godette"}
	chat.configure_chat(fake, upgraded)
	check(chat.reply_voice_enabled(),
		"a document without a dialogue group reads the reply switch as on")

	var main := MainWindow.new()
	var player := SpeechProbe.new()
	root.add_child(player)
	main.chat_window = chat
	main.tts_player = player
	main.saved_settings = upgraded
	main._connect_chat_speech()
	var session = chat.get("_session")
	session.speech_requested.emit("升级用户也要念")
	check(player.spoken == ["升级用户也要念"],
		"a pre-v16 document still speaks the reply, got %s" % str(player.spoken))

	# The saved-document fallback agrees while the chat window does not exist.
	main.chat_window = null
	check(main.reply_voice_enabled(), "the fallback reads on without a chat window")
	main.saved_settings = {}
	check(main.reply_voice_enabled(), "an empty saved document reads on")
	main.saved_settings = {"dialogue": {}}
	check(main.reply_voice_enabled(), "a dialogue group without the key reads on")
	main.saved_settings = {"dialogue": {"reply_voice_enabled": false}}
	check(not main.reply_voice_enabled(), "an explicit off still reads off")
	main.saved_settings = {"dialogue": {"reply_voice_enabled": "yes"}}
	check(not main.reply_voice_enabled(), "a non-bool value in the saved document reads off")
	main.saved_settings = {"dialogue": "broken"}
	check(not main.reply_voice_enabled(), "a non-dictionary group in the saved document reads off")

	main.tts_player = null
	chat.free()
	fake.free()
	main.free()
	player.free()

class SpeechProbe extends Node:
	var spoken: Array = []
	var refusals := 0
	## Mirrors TtsPlayer's own `voice.enabled` gate.
	var enabled := true

	func speak(text: String) -> String:
		if not enabled:
			refusals += 1
			return ""
		spoken.append(text)
		return "spoken"


class FakeClient extends Node:
	signal request_finished(id: String, type: String, payload: Dictionary)
	signal capabilities_received(features: Dictionary, personas: Array)
	signal event_received(id: String, type: String, payload: Dictionary)
	var state := "ready"
	var features := {}
	var personas: Array = []
	var requests: Array = []
	var _sequence := 0

	func request(type: String, payload: Dictionary, _timeout := 8.0) -> String:
		_sequence += 1
		requests.append({"type": type, "payload": payload.duplicate(true)})
		return "fake-%d" % _sequence

	func reply(id: String, type: String, payload: Dictionary) -> void:
		request_finished.emit(id, type, payload)

	func event(id: String, type: String, payload: Dictionary) -> void:
		event_received.emit(id, type, payload)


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

	func reply(id: String, type: String, payload: Dictionary) -> void:
		request_finished.emit(id, type, payload)
