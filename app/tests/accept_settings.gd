extends SceneTree
## Visual acceptance probe: one PNG per settings tab, plus every scroll offset
## that reveals content below the fold.
##
## Headless assertions answer "is the control there and is its value right". They
## cannot answer "can the user see it" — a row below the scroll edge passes every
## check and is still invisible. This probe renders for real and crops the tab's
## visible rectangle, so a clipped row shows up as a clipped row.

const SettingsWindow = preload("res://scripts/ui/settings_window.gd")
const OUT_DIR := "res://../build/reports/accept"

var failures := 0
var checks := 0

func check(value: bool, label: String) -> void:
	checks += 1
	if not value:
		failures += 1
		print("ACCEPT_FAIL ", label)

func _initialize() -> void:
	# This probe needs a real renderer: `Window.get_texture()` is null under
	# `--headless`, so every capture below would fail and the run would sit on a
	# live window instead of exiting. Refuse early with a clear line rather than
	# report a wall of false failures.
	if DisplayServer.get_name() == "headless":
		print("ACCEPT_SETTINGS_SKIPPED headless has no drawable window texture")
		quit(2)
		return
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(OUT_DIR))
	create_timer(90.0).timeout.connect(func():
		print("ACCEPT_FAIL timeout")
		quit(3))
	call_deferred("_run")

func _document() -> Dictionary:
	return {
		"schema_version": 16, "user_name": "你", "scale": 1.0,
		"ai": {"providers": {"default": {"name": "deepseek",
			"base_url": "https://api.deepseek.com",
			"chat_path": "/v1/chat/completions", "model": "deepseek-chat",
			"vision_model": "", "temperature": 0.8, "max_tokens": 800,
			"connect_timeout_ms": 5000, "request_timeout_ms": 30000,
			"max_retries": 1, "currency": "USD", "verify_ssl": true,
			"input_price_per_million": 0.0, "output_price_per_million": 0.0,
			"thinking": "auto", "reasoning_effort": "high",
			"embedding": {"enabled": false, "model": "", "dimensions": 0}}},
			"active": "default", "provider": "deepseek",
			"base_url": "https://api.deepseek.com",
			"chat_path": "/v1/chat/completions", "model": "deepseek-chat",
			"vision_model": "", "temperature": 0.8, "max_tokens": 800,
			"connect_timeout_ms": 5000, "request_timeout_ms": 30000,
			"max_retries": 1, "currency": "USD", "verify_ssl": true,
			"input_price_per_million": 0.0, "output_price_per_million": 0.0,
			"daily_token_budget": 120000, "monthly_cost_budget": 15.0,
			"web_search": {"enabled": false, "engine": "baidu",
				"max_results": 5, "fetch_pages": false},
			"embedding": {"enabled": false, "model": "", "dimensions": 0}},
		"dialogue": {"roleplay_enabled": true,
			"roleplay_scene": "雨夜的书房，台灯下摊着一本翻旧的书。",
			"roleplay_cast": "你：在这里写了很久。她：嗯，还差最后一页。",
			"reply_voice_enabled": true},
		"memory": {}, "expression": {}, "growth": {}, "autonomy": {},
		"desktop": {}, "performance": {}, "bubble": {}, "greeting": {},
		"hotkeys": {}, "privacy": {}, "vision": {}, "island": {}, "balance": {},
		"features": {"enabled": ["chat", "memory", "voice", "expression",
			"vision", "desktop", "island", "autonomy", "state", "growth",
			"timers", "usage", "diag"]},
	}

func _run() -> void:
	var host := Node.new()
	root.add_child(host)
	var fake := FakeService.new()
	host.add_child(fake)
	var window := SettingsWindow.new()
	window.visible = true
	host.add_child(window)
	await process_frame
	window.show_status("ready", "后台服务已连接")
	window.populate(_document())
	await process_frame
	await RenderingServer.frame_post_draw

	for index in range(window.tabs.get_tab_count()):
		window.tabs.current_tab = index
		await process_frame
		await process_frame
		await RenderingServer.frame_post_draw
		var title := window.tabs.get_tab_title(index)
		var page: Node = window.tabs.get_child(index)
		await _capture_tab(window, page, title, index)
	# The row that decides whether a setting is usable at all: a page whose
# content runs past the viewport must scroll, and the bottom of it must still
# be reachable.
	await _check_scrollable(window)
	print("ACCEPT_PILOT checks=", checks, " failures=", failures)
	quit(0 if failures == 0 else 1)

## Captures the whole window and, when the page scrolls, its bottom too.
func _capture_tab(window, page: Node, title: String, index: int) -> void:
	var scroll: ScrollContainer = page
	var total := scroll.get_v_scroll_bar().max_value
	var visible := scroll.size.y
	print("TAB %d '%s' content=%d viewport=%d" % [index, title, int(total), int(visible)])
	await _save(window, "%02d-%s-top" % [index, _slug(title)])
	if total <= visible + 1.0:
		return
	# Scroll to the bottom and capture again: a row the user cannot reach is the
	# defect this probe exists to find.
	scroll.scroll_vertical = int(total)
	await process_frame
	await RenderingServer.frame_post_draw
	await _save(window, "%02d-%s-bottom" % [index, _slug(title)])
	scroll.scroll_vertical = 0
	await process_frame

func _save(window, name: String) -> void:
	var texture: Texture2D = window.get_texture()
	if texture == null:
		check(false, "no texture for " + name)
		return
	var image: Image = texture.get_image()
	if image == null:
		check(false, "no image for " + name)
		return
	var path := OUT_DIR + "/" + name + ".png"
	var error: int = image.save_png(ProjectSettings.globalize_path(path))
	check(error == OK, "saved " + name + " err=" + str(error))

## Every tab must either fit or be able to scroll all the way down.
##
## A row clipped by the viewport edge is normal — that is what a scrollbar is
## for. The defect this probe looks for is the other kind: content that is
## taller than the viewport with no way to reach it, or a scroll range that stops
## short of the content's real height. Both are invisible to a headless assertion
## that only asks "is the control there".
func _check_scrollable(window) -> void:
	for index in range(window.tabs.get_tab_count()):
		var page: Node = window.tabs.get_child(index)
		if not page is ScrollContainer:
			check(false, "tab %d is not a ScrollContainer" % index)
			continue
		var scroll: ScrollContainer = page
		check(scroll.vertical_scroll_mode != ScrollContainer.SCROLL_MODE_DISABLED,
			"tab %d can scroll vertically" % index)
		var content: Control = scroll.get_child(0) if scroll.get_child_count() > 0 else null
		check(content != null, "tab %d has content" % index)
		if content == null:
			continue
		var needed := content.get_combined_minimum_size().y
		var view := scroll.size.y
		if needed <= view + 1.0:
			check(scroll.get_v_scroll_bar().max_value <= view + 1.0,
				"tab %d fits, so it has no scroll range to spare" % index)
			continue
		# It must scroll, and the range must reach the last pixel of the content.
		var range_max := scroll.get_v_scroll_bar().max_value
		check(range_max >= needed - 1.0,
			"tab %d scroll range (%d) reaches its content (%d px)"
				% [index, int(range_max), int(needed)])
		# Scroll to the very bottom and confirm nothing is left below the fold.
		scroll.scroll_vertical = int(needed)
		await process_frame
		var bottom_of_content := content.position.y + needed - scroll.scroll_vertical
		check(bottom_of_content <= view + 1.0,
			"tab %d scrolls to show the content's last pixel (%.0f > %d)"
				% [index, bottom_of_content, int(view)])
		scroll.scroll_vertical = 0
		await process_frame

func _slug(text: String) -> String:
	var out := ""
	for index in range(text.length()):
		var ch := text[index]
		if ch in [" ", "/", "\\", ":", "*", "?", "\""]:
			out += "_"
		else:
			out += ch
	return out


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
