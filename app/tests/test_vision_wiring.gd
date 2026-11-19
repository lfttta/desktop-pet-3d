extends SceneTree
## Vision (roadmap 3-E) application wiring.
##
## The service side was finished in an earlier round; this suite covers the three
## app-side seams that make it reachable: the transport treats `vision.analyze` as
## an asynchronous command whose terminal frames are `vision.done`/`vision.error`
## (and whose timeout must fail locally, never tear the pipe down), the client
## subclass relays the request-less `vision.proactive` frame, and the settings
## page carries the v11 group behind the capability gate.

const ServiceClient = preload("res://scripts/service_client.gd")
const SettingsWindow = preload("res://scripts/ui/settings_window.gd")
const ReplyBar = preload("res://scripts/ui/reply_bar.gd")
const PetWindow = preload("res://scripts/pet_window.gd")
const MainWindow = preload("res://scripts/main.gd")

var checks := 0
var failures := 0

func check(value: bool, label: String) -> void:
	checks += 1
	if not value:
		failures += 1
		push_error(label)

func _initialize() -> void:
	# A script error aborts _run before its quit, which would hang the headless
	# process; this watchdog guarantees the exit either way.
	create_timer(90.0).timeout.connect(func(): quit(3))
	call_deferred("_run")

func _run() -> void:
	_test_transport_contract()
	_test_client_relay()
	await _test_reply_bar_button()
	await _test_settings_group()
	await _test_settings_gate()
	_test_button_gate()
	print("VISION_WIRING_TESTS checks=", checks, " failures=", failures)
	quit(0 if failures == 0 else 1)


## The transport half: `vision.analyze` must be a locally-failing async command,
## so one slow capture cannot take the whole pipe (and the pet) down.
func _test_transport_contract() -> void:
	var client := ServiceClient.new()
	check("vision.done" in client.TERMINAL_EVENTS, "vision.done ends the pending capture")
	check("vision.error" in client.TERMINAL_EVENTS, "vision.error ends the pending capture")
	check("chat.done" in client.TERMINAL_EVENTS and "chat.error" in client.TERMINAL_EVENTS,
		"the chat terminal events are still registered")
	check("vision.analyze" in client.LOCAL_TIMEOUT_COMMANDS,
		"a vision timeout fails locally instead of killing the transport")
	check(not client.LOCAL_TIMEOUT_COMMANDS.has("settings.update"),
		"other commands keep the transport-failure behaviour")
	client.free()


## The app-side relay: unpending `vision.proactive` reaches `event_received`, and
## a pending analysis result is still emitted exactly once by the stock client.
func _test_client_relay() -> void:
	var client := MainWindow.DesktopServiceClient.new()
	var seen: Array = []
	client.event_received.connect(func(id: String, type: String, payload: Dictionary):
		seen.append([id, type, payload]))

	# The heartbeat capture has no request of its own, so it must be relayed.
	client._dispatch({"version": 1, "id": "vision", "type": "vision.proactive",
		"payload": {"text": "用户正在写代码。"}})
	check(seen.size() == 1 and seen[0][1] == "vision.proactive",
		"an unpending vision.proactive frame is relayed")
	check(str(seen[0][2].get("text", "")) == "用户正在写代码。",
		"the relayed proactive description survives intact")

	# A manual analysis stays pending, so the transport emits it and the subclass
	# must not emit it a second time.
	var accepted_id := "g1-r1"
	client.pending[accepted_id] = {"type": "vision.analyze", "token": accepted_id,
		"stream_id": "", "deadline": 0, "timeout_ms": 1000}
	client._dispatch({"version": 1, "id": accepted_id, "type": "accepted",
		"payload": {"request_id": "vision-abc"}})
	check(seen.size() == 2 and seen[1][1] == "accepted",
		"the accepted frame of a pending analysis is emitted once")
	client._dispatch({"version": 1, "id": accepted_id, "type": "vision.done",
		"payload": {"text": "桌面上有一个编辑器。"}})
	check(seen.size() == 3 and seen[2][1] == "vision.done",
		"the terminal frame of a pending analysis is emitted once")
	check(str(seen[2][2].get("text", "")) == "桌面上有一个编辑器。",
		"the terminal frame keeps the service description")
	client.free()

## The reply bar's "看一眼" button is hidden until the caller enables it, and a
## press emits its own signal instead of the chat one.
func _test_reply_bar_button() -> void:
	var bar = ReplyBar.new()
	root.add_child(bar)
	await process_frame
	var chats := [0]
	var visions := [0]
	bar.chat_requested.connect(func(): chats[0] += 1)
	bar.vision_requested.connect(func(): visions[0] += 1)
	check(not bar.vision_visible(), "the vision button starts hidden")

	bar.set_vision_available(true)
	check(bar.vision_visible(), "set_vision_available(true) shows the button")
	bar.set_vision_available(false)
	check(not bar.vision_visible(), "set_vision_available(false) hides it again")

	bar.set_vision_available(true)
	bar._on_vision_pressed()
	check(visions[0] == 1 and chats[0] == 0,
		"the vision button emits vision_requested, not chat_requested")
	bar._on_chat_pressed()
	check(chats[0] == 1 and visions[0] == 1,
		"the chat button still emits chat_requested")
	bar.free()

## The settings group: populate, save, and the v11 shape.
func _test_settings_group() -> void:
	var host := Node.new()
	root.add_child(host)
	var fake := FakeService.new()
	fake.features = {"vision": {"available": true, "reason": "", "commands": ["vision.analyze"]}}
	host.add_child(fake)
	var window := SettingsWindow.new()
	window.visible = false
	host.add_child(window)
	await process_frame
	window.show_status("ready", "后台服务已连接")
	window.populate(_settings({}, 11))
	await process_frame

	check(window.vision_enabled != null, "the autonomy page has a vision switch")
	check(window.vision_model != null, "the autonomy page has a vision model field")
	check(window.vision_max_dimension != null, "the autonomy page has a max dimension spin box")
	check(window.vision_interval != null, "the autonomy page has a proactive interval spin box")
	check(window.vision_status != null, "the autonomy page has a vision hint label")
	check(not window.vision_enabled.disabled, "a v11 service with the capability unlocks the switch")

	# spin boxes must span the service ranges or a saved value is clamped silently
	check(window.vision_max_dimension.min_value == 64 and window.vision_max_dimension.max_value == 7680,
		"max dimension spans the service range 64..7680")
	check(window.vision_interval.min_value == 60 and window.vision_interval.max_value == 86400,
		"the proactive interval spans the service range 60..86400")

	var patches: Array = []
	window.save_requested.connect(func(value: Dictionary): patches.append(value))
	window.vision_enabled.button_pressed = true
	window.vision_model.text = "vision-small"
	window.vision_max_dimension.value = 1024
	window.vision_interval.value = 600
	window._save()
	check(patches.size() == 1, "saving emits exactly one patch")
	check(patches[0].has("vision"), "a v11 service receives the vision group")
	check(patches[0].vision.enabled == true, "the vision switch is saved")
	check(str(patches[0].vision.model) == "vision-small", "the vision model is saved")
	check(int(patches[0].vision.max_dimension) == 1024, "max dimension is saved")
	check(int(patches[0].vision.proactive_interval_seconds) == 600,
		"the proactive interval is saved")
	window.free()
	host.free()

## The gate: a v10 service, a build without the capability, and a stored-off
## switch each leave the group out of the patch or the controls locked.
func _test_settings_gate() -> void:
	# A v10 service must not receive the group at all: the whole patch would be
	# rejected and even user_name would fail to save.
	var host := Node.new()
	root.add_child(host)
	var fake := FakeService.new()
	host.add_child(fake)
	var window := SettingsWindow.new()
	window.visible = false
	host.add_child(window)
	await process_frame
	window.show_status("ready", "后台服务已连接")
	window.populate(_settings({}, 10))
	var patches: Array = []
	window.save_requested.connect(func(value: Dictionary): patches.append(value))
	window._save()
	check(patches.size() == 1, "a v10 service still saves one patch")
	check(not patches[0].has("vision"), "a v10 service receives no vision group")
	check(window.vision_enabled.disabled, "the vision controls stay locked on a v10 service")
	check(window.vision_status.text.contains("版本过旧"),
		"the hint explains the v10 lock, got '%s'" % window.vision_status.text)
	window.free()
	host.free()

	# The capability gate: `vision.available=false` (a non-Windows build) locks the
	# controls even when the schema is current.
	var host2 := Node.new()
	root.add_child(host2)
	var fake2 := FakeService.new()
	fake2.features = {"vision": {"available": false, "reason": "windows_only",
		"commands": ["vision.analyze"]}}
	host2.add_child(fake2)
	var window2 := SettingsWindow.new()
	window2.visible = false
	host2.add_child(window2)
	await process_frame
	window2.show_status("ready", "后台服务已连接")
	window2.populate(_settings({}, 11))
	var patches2: Array = []
	window2.save_requested.connect(func(value: Dictionary): patches2.append(value))
	window2._save()
	check(not patches2[0].has("vision"),
		"a service without the vision capability receives no vision group")
	check(window2.vision_enabled.disabled, "the capability gate locks the controls")
	check(window2.vision_status.text == "识屏未接入。",
		"the hint names the missing capability, got '%s'" % window2.vision_status.text)
	window2.free()
	host2.free()

	# The pure hint builder covers every cause without a service or a window.
	check(SettingsWindow.vision_hint(false, true, true, true, true) == "识屏：后台服务未连接。",
		"the hint reports a disconnected service")
	check(SettingsWindow.vision_hint(true, false, true, true, true).contains("版本过旧"),
		"the hint reports an old schema")
	check(SettingsWindow.vision_hint(true, true, false, true, true) == "识屏未接入。",
		"the hint reports a missing capability")
	check(SettingsWindow.vision_hint(true, true, true, false, true) == "识屏已关闭。",
		"the hint reports the user's switch")
	check(SettingsWindow.vision_hint(true, true, true, true, false).contains("AI 密钥"),
		"the hint reports a missing key")
	check(SettingsWindow.vision_hint(true, true, true, true, true).contains("看一眼"),
		"the enabled hint names the manual entry point")


## The button gate on the real window class: hidden while the service is not
## ready, while the capability is missing, and while `vision.enabled` is stored
## off — and shown only when all three agree.
func _test_button_gate() -> void:
	var pet = PetWindow.new()
	pet._parse_options()
	# The base stage-0 window has no service; the seam must answer false rather
	# than reach for a client it does not own.
	check(not pet._vision_button_available(),
		"a window with no service never offers the vision button")

	# main.gd's override reads the live client and the saved document.
	var host := Node.new()
	root.add_child(host)
	var fake := FakeClient.new()
	host.add_child(fake)
	var main = MainWindow.new()
	main.client = fake
	fake.state = "ready"
	fake.features = {"vision": {"available": true}}
	main.saved_settings = {"vision": {"enabled": true}}
	check(main._vision_button_available(), "an available, enabled vision shows the button")

	fake.features = {"vision": {"available": false}}
	check(not main._vision_button_available(), "a missing capability hides the button")

	fake.features = {"vision": {"available": true}}
	main.saved_settings = {"vision": {"enabled": false}}
	check(not main._vision_button_available(), "a stored-off switch hides the button")

	main.saved_settings = {"vision": {"enabled": true}}
	fake.state = "starting"
	check(not main._vision_button_available(), "a reconnecting service hides the button")

	pet.free()
	main.free()
	host.free()

class FakeClient extends Node:
	signal request_finished(id: String, type: String, payload: Dictionary)
	signal event_received(id: String, type: String, payload: Dictionary)
	signal status_changed(state: String, detail: String)
	var state := "ready"
	var features := {}
	var requests: Array = []
	var _sequence := 0

	func request(type: String, payload: Dictionary, timeout := 8.0) -> String:
		_sequence += 1
		var id := "fake-%d" % _sequence
		requests.append({"id": id, "type": type, "payload": payload, "timeout": timeout})
		return id

	func feature(name: String) -> Dictionary:
		var value: Variant = features.get(name, {})
		return value if value is Dictionary else {}


func _settings(groups: Dictionary, schema: int) -> Dictionary:
	var document := {
		"schema_version": schema,
		"user_name": "你",
		"scale": 1.0,
		"ai": {"provider": "deepseek", "base_url": "https://api.deepseek.com",
			"chat_path": "/v1/chat/completions", "model": "deepseek-chat",
			"temperature": 0.8, "connect_timeout_ms": 5000, "request_timeout_ms": 30000,
			"daily_token_budget": 120000, "monthly_cost_budget": 15.0,
			"max_tokens": 800, "max_retries": 1, "currency": "USD",
			"input_price_per_million": 0.0, "output_price_per_million": 0.0,
			"embedding": {"enabled": false, "model": "", "dimensions": 0}},
		"autonomy": {"enabled": false, "quiet_start": "23:00", "quiet_end": "08:00",
			"min_seconds_between": 1800, "max_per_hour": 2},
		"behavior": {"enabled": true, "walk_enabled": true},
		"vision": {"enabled": false, "model": "", "max_dimension": 1280,
			"proactive_interval_seconds": 1800},
	}
	document.merge(groups, true)
	return document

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
