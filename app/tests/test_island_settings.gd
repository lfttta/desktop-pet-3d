extends SceneTree
## Schema v13 island section on the settings window: the controls, backfill from
## a missing or damaged group, the partial save patch, and the metric list that
## must travel whole and in order.
##
## The page owns every island key except `dock_edge`: the capsule writes that one
## when a drag settles against an edge, so a save must never carry it.

const SettingsWindow = preload("res://scripts/ui/settings_window.gd")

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
	await _test_controls_exist()
	await _test_populate_backfills()
	await _test_custom_text_editing()
	await _test_patch_is_partial()
	await _test_every_control_maps_to_its_key()
	await _test_metric_toggle_resends_whole_list()
	await _test_metric_toggle_back_to_stored_is_a_noop()
	await _test_missing_group_falls_back()
	await _test_v12_service_gets_no_island_group()
	print("ISLAND_SETTINGS_TESTS checks=", checks, " failures=", failures)
	quit(0 if failures == 0 else 1)


func _settings(island: Dictionary = {}) -> Dictionary:
	var document := {
		"schema_version": 13, "user_name": "你", "scale": 1.0,
		"ai": {"providers": {"default": {"name": "deepseek",
			"base_url": "https://api.deepseek.com",
			"chat_path": "/v1/chat/completions", "model": "deepseek-chat",
			"vision_model": "", "temperature": 0.8, "max_tokens": 800,
			"connect_timeout_ms": 5000, "request_timeout_ms": 30000,
			"max_retries": 1, "currency": "USD",
			"input_price_per_million": 0.0, "output_price_per_million": 0.0,
			"thinking": "auto", "reasoning_effort": "high",
			"embedding": {"enabled": false, "model": "", "dimensions": 0}}},
			"active": "default", "provider": "deepseek",
			"base_url": "https://api.deepseek.com",
			"chat_path": "/v1/chat/completions", "model": "deepseek-chat",
			"vision_model": "", "temperature": 0.8, "max_tokens": 800,
			"connect_timeout_ms": 5000, "request_timeout_ms": 30000,
			"max_retries": 1, "currency": "USD",
			"input_price_per_million": 0.0, "output_price_per_million": 0.0,
			"thinking": "auto", "reasoning_effort": "high",
			"daily_token_budget": 120000, "monthly_cost_budget": 15.0,
			"web_search": {"enabled": false, "engine": "baidu",
				"max_results": 5, "fetch_pages": false},
			"embedding": {"enabled": false, "model": "", "dimensions": 0}},
		"autonomy": {"enabled": false}, "behavior": {"enabled": true},
		"voice": {"enabled": true}, "memory": {}, "expression": {}, "growth": {},
		"desktop": {}, "performance": {}, "bubble": {}, "greeting": {},
		"hotkeys": {}, "privacy": {}, "vision": {},
	}
	if not island.is_empty():
		document["island"] = island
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


## Saves once and returns the patch, with the emission count asserted.
func _save(window) -> Dictionary:
	var patches: Array = []
	var collector = func(value: Dictionary): patches.append(value)
	window.save_requested.connect(collector)
	window._save()
	window.save_requested.disconnect(collector)
	check(patches.size() == 1, "saving emits exactly one patch")
	return patches[0] if not patches.is_empty() else {}


func _test_controls_exist() -> void:
	var parts := _host()
	var window = parts[2]
	await process_frame
	# A ready, schema v13 service is what unlocks the controls; without it the
	# fps checkbox would read as disabled for the wrong reason.
	window.show_status("ready", "后台服务已连接")
	window.populate(_settings({"metrics": ["cpu", "mem", "network", "gpu"]}))
	await process_frame
	check(window.island_enabled != null, "the island section has an enabled switch")
	check(window.island_show_info != null, "the island section has a show_info switch")
	check(window.island_show_status != null, "the island section has a show_status switch")
	check(window.island_info_mode != null, "the island section has an info mode selector")
	check(window.island_info_mode.item_count == 4,
		"the info mode selector offers four modes, got %d" % window.island_info_mode.item_count)
	var info_labels := ["当前时间", "余额数值", "余额峰谷", "自定义短文本"]
	for index in range(info_labels.size()):
		check(window.island_info_mode.get_item_text(index) == info_labels[index],
			"info mode %d is labelled %s, got '%s'" % [index, info_labels[index],
				window.island_info_mode.get_item_text(index)])
	check(window.island_custom_text != null, "the island section has a custom text field")
	check(window.island_custom_text.max_length == 40,
		"the custom text field stops at 40 characters, got %d" % window.island_custom_text.max_length)
	check(window.island_click_action != null, "the island section has a click action selector")
	check(window.island_click_action.item_count == 2,
		"the click action selector offers two actions, got %d" % window.island_click_action.item_count)
	check(window.island_click_action.get_item_text(0) == "展开快捷卡片",
		"the first click action is the card expand")
	check(window.island_click_action.get_item_text(1) == "切换桌宠显隐",
		"the second click action is the pet toggle")
	check(window.island_hidden_chat != null, "the island section has a hidden_chat switch")
	check(window.island_edge_dock != null, "the island section has an edge_dock switch")
	check(window.island_metric_checks.size() == 5,
		"the island section has five metric checkboxes, got %d" % window.island_metric_checks.size())
	for id in ["network", "cpu", "mem", "gpu", "fps"]:
		check(window.island_metric_checks.has(id), "the metric checkbox for %s exists" % id)
	# fps is legal but unfed; the checkbox must stay usable and say why.
	var fps = window.island_metric_checks["fps"]
	check(fps.text == "游戏帧率（暂不可用）",
		"the fps checkbox is labelled as unavailable, got '%s'" % fps.text)
	check(not fps.disabled, "the fps checkbox stays clickable")
	var hint := _find_label(fps.get_parent(), "隐私红线")
	check(hint != null, "the fps hint line explains the privacy red line")
	if hint != null:
		check(hint.text == "本项目的隐私红线不允许读取前台程序身份，该段暂不采集读数。",
			"the hint line carries the exact privacy wording")
	# The section sits on the existing 基础 page; the tab strip must not grow.
	# Eight tabs is the current count: 基础, 功能, AI, 记忆, 表达, 主动, 成长, 用量与诊断.
	check(window.tabs.get_tab_count() == 8,
		"the island section adds no tab, got %d tabs" % window.tabs.get_tab_count())
	check(_find_label(window.tabs.get_node("BasicPage"), "灵动岛") != null,
		"the 基础 page carries a 灵动岛 section heading")
	window.free()
	parts[0].free()


func _find_label(node: Node, needle: String) -> Label:
	for child in node.get_children():
		if child is Label and (child as Label).text.contains(needle):
			return child
		var nested := _find_label(child, needle)
		if nested != null:
			return nested
	return null


func _test_populate_backfills() -> void:
	var parts := _host()
	var window = parts[2]
	await process_frame
	window.show_status("ready", "后台服务已连接")
	window.populate(_settings({
		"enabled": false, "show_info": false, "show_status": true,
		"info_mode": "balance_tier", "custom_text": "专注中",
		"click_action": "toggle_pet", "hidden_chat": false, "edge_dock": false,
		"dock_edge": "bottom", "metrics": ["gpu", "fps", "network"],
	}))
	await process_frame

	check(not window.island_enabled.button_pressed, "populate restores island.enabled")
	check(not window.island_show_info.button_pressed, "populate restores island.show_info")
	check(window.island_show_status.button_pressed, "populate restores island.show_status")
	check(not window.island_hidden_chat.button_pressed,
		"populate restores island.hidden_chat")
	check(not window.island_edge_dock.button_pressed, "populate restores island.edge_dock")
	check(window._metadata_value(window.island_info_mode, "") == "balance_tier",
		"populate restores island.info_mode")
	check(window._metadata_value(window.island_click_action, "") == "toggle_pet",
		"populate restores island.click_action")
	check(window.island_custom_text.text == "专注中",
		"populate restores island.custom_text")
	check(window.island_metric_checks["gpu"].button_pressed, "populate ticks gpu")
	check(window.island_metric_checks["fps"].button_pressed, "populate ticks fps")
	check(window.island_metric_checks["network"].button_pressed, "populate ticks network")
	check(not window.island_metric_checks["cpu"].button_pressed, "populate leaves cpu off")
	check(not window.island_metric_checks["mem"].button_pressed,
		"populate leaves mem off")
	# The stored order is the display order and must survive the round trip.
	var order: Array = window._island_metric_order
	check(order.size() == 3 and order[0] == "gpu" and order[1] == "fps"
		and order[2] == "network",
		"the stored metric order is kept, got %s" % [order])
	window.free()
	parts[0].free()


func _test_custom_text_editing() -> void:
	var parts := _host()
	var window = parts[2]
	await process_frame
	window.show_status("ready", "后台服务已连接")
	window.populate(_settings({"info_mode": "time"}))
	await process_frame
	check(not window.island_custom_text.editable,
		"the custom text field is locked in time mode")

	window._select_metadata(window.island_info_mode, "custom")
	window._refresh_island_controls()
	check(window.island_custom_text.editable,
		"the custom text field unlocks in custom mode")

	# Every other mode locks it again, not only the clock.
	for mode in ["balance", "balance_tier", "time"]:
		window._select_metadata(window.island_info_mode, mode)
		window._refresh_island_controls()
		check(not window.island_custom_text.editable,
			"the custom text field is locked in %s mode" % mode)
	window.free()
	parts[0].free()


func _test_patch_is_partial() -> void:
	# Populate, touch nothing, save: the island group must be absent rather than
	# rewrite every key with values the page merely echoed back.
	var parts := _host()
	var window = parts[2]
	await process_frame
	window.show_status("ready", "后台服务已连接")
	window.populate(_settings({
		"enabled": true, "show_info": true, "show_status": true,
		"info_mode": "time", "custom_text": "", "click_action": "expand",
		"hidden_chat": true, "edge_dock": true, "dock_edge": "left",
		"metrics": ["cpu", "mem", "network", "gpu"],
	}))
	await process_frame
	var patch := _save(window)
	check(not patch.has("island"), "an untouched island sends no group at all")

	# Now change one switch and one selector: only those two keys travel.
	window.island_show_status.button_pressed = false
	window._select_metadata(window.island_info_mode, "balance")
	var patch2 := _save(window)
	check(patch2.has("island"), "a changed island sends its group")
	check(patch2.island.size() == 2,
		"the patch carries only the two edited keys, got %s" % [patch2.island.keys()])
	check(patch2.island.get("show_status") == false,
		"the patch carries the edited switch")
	check(str(patch2.island.get("info_mode")) == "balance",
		"the patch carries the edited info mode")
	check(not patch2.island.has("enabled") and not patch2.island.has("metrics"),
		"untouched keys stay out of the patch")
	check(not patch2.island.has("dock_edge"),
		"dock_edge never travels from the settings page")
	check(not patch2.island.has("custom_text") and not patch2.island.has("click_action"),
		"the other untouched keys stay out too")
	window.free()
	parts[0].free()


func _test_every_control_maps_to_its_key() -> void:
	# One control at a time: the key it edits is the key that travels.
	var parts := _host()
	var window = parts[2]
	await process_frame
	window.show_status("ready", "后台服务已连接")
	window.populate(_settings({"custom_text": "旧文本"}))
	await process_frame

	window.island_enabled.button_pressed = false
	check(_save(window).get("island", {}).get("enabled") == false,
		"the enabled switch maps to island.enabled")

	window.island_show_info.button_pressed = false
	check(_save(window).get("island", {}).get("show_info") == false,
		"the show_info switch maps to island.show_info")

	window.island_hidden_chat.button_pressed = false
	check(_save(window).get("island", {}).get("hidden_chat") == false,
		"the hidden_chat switch maps to island.hidden_chat")

	window.island_edge_dock.button_pressed = false
	check(_save(window).get("island", {}).get("edge_dock") == false,
		"the edge_dock switch maps to island.edge_dock")

	window.island_hover_feedback.button_pressed = false
	check(_save(window).get("island", {}).get("hover_feedback") == false,
		"the hover feedback switch maps to island.hover_feedback")

	window.island_card_enabled.button_pressed = false
	check(_save(window).get("island", {}).get("card_enabled") == false,
		"the card switch maps to island.card_enabled")

	window._select_metadata(window.island_click_action, "toggle_pet")
	check(str(_save(window).get("island", {}).get("click_action")) == "toggle_pet",
		"the click action selector maps to island.click_action")

	window._select_metadata(window.island_info_mode, "custom")
	window._refresh_island_controls()
	window.island_custom_text.text = "新文本"
	check(str(_save(window).get("island", {}).get("custom_text")) == "新文本",
		"the text field maps to island.custom_text")

	# A text long enough to be clipped is cut to the service's 40 characters
	# before it leaves, so the patch can never be rejected for length.
	window.island_custom_text.text = "abcdefghij".repeat(6)
	check(str(_save(window).get("island", {}).get("custom_text")).length() == 40,
		"the submitted text is clipped to 40 characters")
	window.free()
	parts[0].free()


func _test_metric_toggle_resends_whole_list() -> void:
	var parts := _host()
	var window = parts[2]
	await process_frame
	window.show_status("ready", "后台服务已连接")
	window.populate(_settings({"metrics": ["cpu", "mem", "network", "gpu"]}))
	await process_frame

	# Unticking cpu keeps the remaining order intact and sends the whole list.
	window.island_metric_checks["cpu"].button_pressed = false
	window._refresh_island_controls()
	var patch := _save(window)
	check(patch.island.has("metrics"), "an unticked metric resends the list")
	check(patch.island.metrics == ["mem", "network", "gpu"],
		"removing cpu keeps the others in stored order, got %s" % [patch.island.metrics])

	# Ticking fps appends it: the stored band is untouched, the new id goes last.
	window.island_metric_checks["fps"].button_pressed = true
	window._refresh_island_controls()
	var patch2 := _save(window)
	check(patch2.island.metrics == ["mem", "network", "gpu", "fps"],
		"a newly ticked metric appends to the stored order, got %s" % [patch2.island.metrics])
	check(patch2.island.metrics.size() == 4,
		"the whole list travels, not one id")

	# Turning everything off is legal and sends an empty list.
	for id in ["mem", "network", "gpu", "fps"]:
		window.island_metric_checks[id].button_pressed = false
	window._refresh_island_controls()
	var patch3 := _save(window)
	check(patch3.island.has("metrics"), "an empty selection still resends the list")
	check(patch3.island.metrics.is_empty(),
		"an empty selection sends an empty list, got %s" % [patch3.island.metrics])
	window.free()
	parts[0].free()


func _test_metric_toggle_back_to_stored_is_a_noop() -> void:
	# Unticking and re-ticking the same box leaves the document exactly as it
	# arrived: the diff must see that and send nothing, not a reshuffled list.
	var parts := _host()
	var window = parts[2]
	await process_frame
	window.show_status("ready", "后台服务已连接")
	window.populate(_settings({"metrics": ["gpu", "cpu", "mem"]}))
	await process_frame
	window.island_metric_checks["gpu"].button_pressed = false
	window._refresh_island_controls()
	window.island_metric_checks["gpu"].button_pressed = true
	window._refresh_island_controls()
	var patch := _save(window)
	check(not patch.has("island"),
		"re-ticking a metric restores the stored order and sends nothing")
	window.free()
	parts[0].free()


func _test_missing_group_falls_back() -> void:
	var parts := _host()
	var window = parts[2]
	await process_frame
	window.show_status("ready", "后台服务已连接")
	# A stored document from before schema v13 carries no island group at all.
	window.populate(_settings())
	await process_frame

	check(window.island_enabled.button_pressed, "a missing island group defaults to on")
	check(window.island_show_info.button_pressed, "a missing group defaults show_info on")
	check(window.island_show_status.button_pressed, "a missing group defaults show_status on")
	check(window.island_hidden_chat.button_pressed, "a missing group defaults hidden_chat on")
	check(window.island_edge_dock.button_pressed, "a missing group defaults edge_dock on")
	check(window._metadata_value(window.island_info_mode, "") == "time",
		"a missing group defaults info_mode to the clock")
	check(window._metadata_value(window.island_click_action, "") == "expand",
		"a missing group defaults click_action to expand")
	check(window.island_custom_text.text.is_empty(), "a missing group defaults text empty")
	check(window.island_metric_checks["cpu"].button_pressed
		and window.island_metric_checks["mem"].button_pressed
		and window.island_metric_checks["network"].button_pressed
		and window.island_metric_checks["gpu"].button_pressed,
		"a missing group defaults the four metrics on")
	check(not window.island_metric_checks["fps"].button_pressed,
		"a missing group leaves fps off")

	# Saving the backfilled defaults is a no-op: nothing was really edited.
	var patch := _save(window)
	check(not patch.has("island"),
		"a backfilled default island sends nothing on an untouched save")

	# A damaged group (a wrong type, an unknown mode, a bad metric id) must
	# still populate instead of crashing the page.
	window.populate(_settings({"enabled": "yes", "info_mode": "weather",
		"metrics": ["cpu", "bogus", "cpu"], "custom_text": 42}))
	await process_frame
	check(window.island_enabled.button_pressed, "a non-bool enabled falls back to on")
	check(window._metadata_value(window.island_info_mode, "") == "time",
		"an unknown info mode falls back to the clock")
	check(window.island_metric_checks["cpu"].button_pressed, "a known metric survives cleanup")
	check(not window.island_metric_checks["gpu"].button_pressed,
		"the cleaned list drops unknown ids instead of inventing them")
	window.free()
	parts[0].free()


func _test_v12_service_gets_no_island_group() -> void:
	# A v12 service rejects the whole patch when it sees `island`, so the page
	# must omit it and lock its controls.
	var parts := _host()
	var window = parts[2]
	await process_frame
	window.show_status("ready", "后台服务已连接")
	var legacy := _settings({"enabled": false})
	legacy["schema_version"] = 12
	window.populate(legacy)
	await process_frame
	var patch := _save(window)
	check(not patch.has("island"), "a v12 service receives no island group")
	check(patch.has("user_name"), "the rest of the patch still saves")
	check(window.island_enabled.disabled, "the island controls lock on a v12 service")
	check(not window.island_custom_text.editable,
		"the custom text field locks on a v12 service")
	window.free()
	parts[0].free()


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
