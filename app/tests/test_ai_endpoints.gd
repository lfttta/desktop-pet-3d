extends SceneTree
## Schema v12 AI page: the endpoint dropdown, per-endpoint field editing, the
## add/remove flow, and the thinking + web-search controls.
##
## The page edits the selected endpoint; the flat keys are still sent so an older
## service keeps working, and `providers` travels whole so a save never drops an
## endpoint the user did not touch.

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
	await _test_populate_two_endpoints()
	await _test_switching_endpoints()
	await _test_add_and_remove()
	await _test_thinking_and_web_search()
	await _test_v11_service_gets_no_v12_keys()
	await _test_key_commands_name_the_endpoint()
	print("AI_ENDPOINTS_TESTS checks=", checks, " failures=", failures)
	quit(0 if failures == 0 else 1)


func _endpoint(model: String, extra: Dictionary = {}) -> Dictionary:
	var entry := {
		"name": "deepseek", "base_url": "https://api.deepseek.com",
		"chat_path": "/v1/chat/completions", "model": model,
		"vision_model": "", "temperature": 0.8, "max_tokens": 800,
		"connect_timeout_ms": 5000, "request_timeout_ms": 30000,
		"max_retries": 1, "currency": "USD",
		"input_price_per_million": 0.0, "output_price_per_million": 0.0,
		"thinking": "auto", "reasoning_effort": "high",
		"embedding": {"enabled": false, "model": "", "dimensions": 0},
	}
	entry.merge(extra, true)
	return entry


func _settings(providers: Dictionary, active: String, extra_ai: Dictionary = {}) -> Dictionary:
	var ai := {
		"providers": providers,
		"active": active,
		"daily_token_budget": 120000,
		"monthly_cost_budget": 15.0,
		"web_search": {"enabled": false, "engine": "baidu",
			"max_results": 5, "fetch_pages": false},
	}
	ai.merge(extra_ai, true)
	# The flat keys mirror the active endpoint, as the service projects them.
	var entry: Dictionary = providers[active]
	ai["provider"] = entry.name
	for key in ["base_url", "chat_path", "model", "vision_model", "temperature",
			"max_tokens", "connect_timeout_ms", "request_timeout_ms", "max_retries",
			"currency", "input_price_per_million", "output_price_per_million",
			"thinking", "reasoning_effort", "embedding"]:
		ai[key] = entry[key]
	return {
		"schema_version": 12, "user_name": "你", "scale": 1.0,
		"ai": ai,
		"autonomy": {"enabled": false}, "behavior": {"enabled": true},
		"voice": {"enabled": true}, "memory": {}, "expression": {}, "growth": {},
		"desktop": {}, "performance": {}, "bubble": {}, "greeting": {},
		"hotkeys": {}, "privacy": {}, "vision": {},
	}


func _host() -> Array:
	var host := Node.new()
	root.add_child(host)
	var fake := FakeService.new()
	host.add_child(fake)
	var window := SettingsWindow.new()
	window.visible = false
	host.add_child(window)
	return [host, fake, window]


func _test_populate_two_endpoints() -> void:
	var parts := _host()
	var window = parts[2]
	await process_frame
	window.show_status("ready", "后台服务已连接")
	window.populate(_settings({
		"default": _endpoint("deepseek-chat"),
		"second": _endpoint("qwen3-vl", {"name": "qwen"}),
	}, "default"))
	await process_frame

	check(window.ai_endpoint_select != null, "the AI page has an endpoint dropdown")
	check(window.ai_endpoint_select.item_count == 2, "the dropdown lists both endpoints")
	check(window._endpoint_id() == "default", "the active endpoint is selected")
	check(window.ai_model.text == "deepseek-chat", "the active endpoint's model is shown")
	check(window.ai_endpoint_add != null and window.ai_endpoint_remove != null,
		"the page exposes add and remove buttons")
	window.free()
	parts[0].free()


func _test_switching_endpoints() -> void:
	var parts := _host()
	var window = parts[2]
	await process_frame
	window.show_status("ready", "后台服务已连接")
	window.populate(_settings({
		"default": _endpoint("deepseek-chat"),
		"second": _endpoint("qwen3-vl", {"name": "qwen", "thinking": "enabled",
			"reasoning_effort": "max"}),
	}, "default"))
	await process_frame

	# Selecting the other row must reload every field, not only the model.
	window.ai_endpoint_select.select(1)
	window._on_endpoint_selected(1)
	check(window._endpoint_id() == "second", "selecting the second row switches the id")
	check(window.ai_model.text == "qwen3-vl", "the switch shows the other model")
	check(window.ai_provider.text == "qwen", "the switch shows the other name")
	check(window._metadata_value(window.ai_thinking, "") == "enabled",
		"the switch shows the other thinking mode")
	check(window._metadata_value(window.ai_reasoning_effort, "") == "max",
		"the switch shows the other reasoning effort")

	# Saving sends both endpoints back, untouched ones included.
	var patches: Array = []
	window.save_requested.connect(func(value: Dictionary): patches.append(value))
	window._save()
	check(patches.size() == 1, "saving emits one patch")
	var ai: Dictionary = patches[0].ai
	check(ai.has("providers"), "a v12 patch carries the endpoint list")
	check(ai.providers.has("default") and ai.providers.has("second"),
		"both endpoints travel back")
	check(ai.active == "second", "the newly selected endpoint is the active one")
	check(str(ai.providers["default"].model) == "deepseek-chat",
		"the untouched endpoint keeps its model")
	window.free()
	parts[0].free()


func _test_add_and_remove() -> void:
	var parts := _host()
	var window = parts[2]
	await process_frame
	window.show_status("ready", "后台服务已连接")
	window.populate(_settings({"default": _endpoint("deepseek-chat")}, "default"))
	await process_frame
	check(window.ai_endpoint_select.item_count == 1, "one endpoint starts the list")

	window._on_endpoint_add()
	check(window.ai_endpoint_select.item_count == 2, "add appends a row")
	check(window._endpoint_id() == "api-2", "the new row becomes selected, got '%s'" % window._endpoint_id())
	check(window.ai_model.text == "deepseek-chat", "the new endpoint copies the current one")
	check(not window._pending_removals.has("api-2"), "a new endpoint is not marked removed")

	var patches: Array = []
	window.save_requested.connect(func(value: Dictionary): patches.append(value))
	window._save()
	check(patches[0].ai.providers.has("api-2"), "the new endpoint is saved")
	check(patches[0].ai.active == "api-2", "the new endpoint becomes active")

	# Removing the selected one falls back to a remaining endpoint.
	window._on_endpoint_remove()
	check(window.ai_endpoint_select.item_count == 1, "remove drops a row")
	check(window._endpoint_id() == "default", "the remaining endpoint is selected")
	patches.clear()
	window._save()
	check(not patches[0].ai.providers.has("api-2"), "the removed endpoint is gone from the patch")
	check(patches[0].ai.active == "default", "the active endpoint falls back")

	# The last endpoint cannot be removed.
	window._on_endpoint_remove()
	check(window.ai_endpoint_select.item_count == 1, "the last endpoint is kept")
	check(window.ai_endpoint_remove.disabled, "the remove button locks on the last endpoint")
	window.free()
	parts[0].free()


func _test_thinking_and_web_search() -> void:
	var parts := _host()
	var window = parts[2]
	await process_frame
	window.show_status("ready", "后台服务已连接")
	window.populate(_settings({"default": _endpoint("deepseek-chat")}, "default",
		{"web_search": {"enabled": true, "engine": "duckduckgo",
			"max_results": 8, "fetch_pages": true}}))
	await process_frame

	check(window.ai_thinking != null, "the page has a thinking selector")
	check(window.ai_reasoning_effort != null, "the page has a reasoning effort selector")
	check(window.web_search_enabled != null, "the page has a web search switch")
	check(window.web_search_enabled.button_pressed, "populate restores web search")
	check(window._metadata_value(window.web_search_engine, "") == "duckduckgo",
		"populate restores the engine")
	check(int(window.web_search_results.value) == 8, "populate restores the result count")
	check(window.web_search_fetch.button_pressed, "populate restores page fetching")

	# Thinking strength is only meaningful while thinking is on.
	check(not window.ai_reasoning_effort.visible,
		"the effort selector hides on the auto mode")
	window._select_metadata(window.ai_thinking, "enabled")
	window._refresh_thinking_controls()
	check(window.ai_reasoning_effort.visible, "the effort selector shows when thinking is on")

	# Web search controls follow the switch.
	window.web_search_enabled.button_pressed = false
	window._refresh_web_search_controls()
	check(window.web_search_engine.disabled, "turning web search off locks its engine")

	var patches: Array = []
	window.save_requested.connect(func(value: Dictionary): patches.append(value))
	window.web_search_enabled.button_pressed = true
	window._save()
	check(patches[0].ai.thinking == "enabled", "the thinking mode is saved on the endpoint")
	check(patches[0].ai.providers["default"].thinking == "enabled",
		"the endpoint entry carries the thinking mode")
	check(patches[0].ai.web_search.enabled, "web search is saved")
	check(str(patches[0].ai.web_search.engine) == "duckduckgo", "the engine is saved")
	window.free()
	parts[0].free()


func _test_v11_service_gets_no_v12_keys() -> void:
	# A v11 service rejects the whole patch when it sees providers/active/
	# web_search, so those must be omitted rather than sent and refused.
	var parts := _host()
	var window = parts[2]
	await process_frame
	window.show_status("ready", "后台服务已连接")
	var legacy := _settings({"default": _endpoint("deepseek-chat")}, "default")
	legacy["schema_version"] = 11
	window.populate(legacy)
	var patches: Array = []
	window.save_requested.connect(func(value: Dictionary): patches.append(value))
	window._save()
	check(patches.size() == 1, "a v11 service still saves one patch")
	var ai: Dictionary = patches[0].ai
	check(not ai.has("providers"), "a v11 service receives no endpoint list")
	check(not ai.has("active"), "a v11 service receives no active id")
	check(not ai.has("web_search"), "a v11 service receives no web search group")
	check(not ai.has("thinking"), "a v11 service receives no thinking key")
	check(ai.has("model"), "the flat keys still travel")
	check(window.ai_endpoint_select.disabled, "the dropdown locks on a v11 service")
	check(window.ai_thinking.disabled, "the thinking selector locks on a v11 service")
	check(window.web_search_enabled.disabled, "the web search switch locks on a v11 service")
	window.free()
	parts[0].free()


func _test_key_commands_name_the_endpoint() -> void:
	var parts := _host()
	var window = parts[2]
	await process_frame
	window.show_status("ready", "后台服务已连接")
	window.populate(_settings({
		"default": _endpoint("deepseek-chat"),
		"second": _endpoint("qwen3-vl"),
	}, "second"))
	await process_frame
	window.ai_key.text = "sk-test"
	window._save_key()
	var requests: Array = parts[1].requests
	check(requests.size() > 0, "saving a key sends a request")
	var last: Dictionary = requests[requests.size() - 1]
	check(last.type == "ai.set_key", "the key command is ai.set_key")
	check(str(last.payload.get("provider_id", "")) == "second",
		"the key command names the selected endpoint")
	check(not str(last.payload.get("key", "")).is_empty(), "the key travels in the request")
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
