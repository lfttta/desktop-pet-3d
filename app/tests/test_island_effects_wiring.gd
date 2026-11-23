extends SceneTree
## The island's event effects are only worth anything if `main.gd` actually asks
## for them. This test drives the real reply path and records the calls on an
## island subclass, so deleting the wiring turns it red — a source grep would not.
##
## The pulse is expected at `_on_chat_reply_settled` (the session's
## `assistant_message`), not at `_on_chat_reply` (the bubble path): the bubble
## handler returns early when `bubble.enabled` is off or `bubble.show_replies` is
## false, and the island effect must not depend on the desktop bubble.

const ChatWindow = preload("res://scripts/ui/chat_window.gd")
const Island = preload("res://scripts/ui/island.gd")
const MainWindow = preload("res://scripts/main.gd")

var checks := 0
var failures := 0

func check(value: bool, label: String) -> void:
	checks += 1
	if not value:
		failures += 1
		push_error(label)

## Deterministic stand-in for a font, the same convention as test_island.gd.
func fake_measure(text: String, font_size: int) -> float:
	return float(text.length()) * float(font_size) * 0.62

func _initialize() -> void:
	# A script error aborts _run before its quit, which would hang the headless
	# process; this watchdog guarantees the exit either way.
	create_timer(60.0).timeout.connect(func(): quit(3))
	call_deferred("_run")

func _run() -> void:
	await _test_reply_arrival_pulses_once()
	await _test_effect_off_has_no_visible_impact()
	await _test_bubble_path_does_not_pulse()
	await _test_no_other_chat_signal_pulses()
	await _test_switched_off_island_stops_polling()
	await _test_absent_capability_keeps_polling()
	await _test_clicking_the_capsule_closes_an_open_card()
	print("ISLAND_EFFECTS_WIRING_TESTS checks=", checks, " failures=", failures)
	quit(0 if failures == 0 else 1)


## A session whose reply arrives (the real `assistant_message` signal, the real
## `_connect_chat_phrases`) must make `main.gd` call the island exactly once.
func _test_reply_arrival_pulses_once() -> void:
	var island = await _recorder()
	var parts := await _main_with_chat(island, {"enabled": true, "show_replies": true})
	var main = parts[0]
	var session = parts[2]
	main.bubble = {"enabled": true, "show_replies": true, "duration_seconds": 4}

	session.assistant_message.emit("一条回复")
	check(island.reply_calls == 1,
		"a settled reply calls the island's reply pulse once, got %d" % island.reply_calls)
	check(island._pulse_count == 1,
		"the wiring starts one real pulse, got %d" % island._pulse_count)

	# The speech line and the animation request are parts of the same reply, not
	# extra arrivals: neither may pulse again.
	var player := SpeechProbe.new()
	root.add_child(player)
	main.tts_player = player
	main._connect_chat_speech()
	session.speech_requested.emit("念出来")
	check(island.reply_calls == 1,
		"the spoken line does not pulse again, got %d" % island.reply_calls)

	main.chat_window = null
	main.tts_player = null
	parts[3].free()
	parts[1].free()
	main.free()
	island.free()
	player.free()


## `event_effects: false` is the user's switch: the wiring still calls the island
## (it owns the rule), but nothing visible may happen.
func _test_effect_off_has_no_visible_impact() -> void:
	var island = await _recorder()
	var parts := await _main_with_chat(island, {"enabled": true, "show_replies": true})
	var main = parts[0]
	var session = parts[2]
	island.apply_settings({"event_effects": false})
	check(not island.event_effects, "the island reads event effects as off")
	var pulses: int = island._pulse_count

	session.assistant_message.emit("不弹")
	check(island.reply_calls == 1,
		"the switch does not hide the call itself, got %d" % island.reply_calls)
	await process_frame
	check(island._pulse_count == pulses,
		"event effects off starts no pulse, got %d -> %d"
			% [pulses, island._pulse_count])
	check(island.panel.scale == Vector2.ONE,
		"event effects off leaves the slab at rest, got %s" % island.panel.scale)
	check(island._pulse_tween == null or not island._pulse_tween.is_valid(),
		"event effects off creates no pulse tween")

	main.chat_window = null
	parts[3].free()
	parts[1].free()
	main.free()
	island.free()


## The bubble handler is the *other* candidate for "a reply arrived". It must not
## pulse too (that would be two pulses), and the settled handler must still pulse
## while bubbles are switched off.
func _test_bubble_path_does_not_pulse() -> void:
	var island = await _recorder()
	var parts := await _main_with_chat(island, {"enabled": true, "show_replies": true})
	var main = parts[0]

	main._on_chat_reply("气泡里的回复")
	check(island.reply_calls == 0,
		"the bubble handler alone does not pulse, got %d" % island.reply_calls)

	main._on_chat_reply_settled("结算")
	check(island.reply_calls == 1,
		"the settled handler pulses, got %d" % island.reply_calls)

	# Both handlers listen to the same signal, so one emitted reply still yields
	# exactly one pulse — this is the double-pulse guard.
	var session = parts[2]
	session.assistant_message.emit("同时到达")
	check(island.reply_calls == 2,
		"one emitted reply adds one pulse even with both handlers connected, got %d"
			% island.reply_calls)

	# Bubbles off: the desktop bubble is silenced, the island effect is not.
	main.bubble = {"enabled": false, "show_replies": true, "duration_seconds": 4}
	session.assistant_message.emit("气泡关了")
	check(island.reply_calls == 3,
		"the island pulse survives bubble.enabled off, got %d" % island.reply_calls)

	main.bubble = {"enabled": true, "show_replies": false, "duration_seconds": 4}
	session.assistant_message.emit("不显示回复")
	check(island.reply_calls == 4,
		"the island pulse survives bubble.show_replies off, got %d" % island.reply_calls)

	main.chat_window = null
	parts[3].free()
	parts[1].free()
	main.free()
	island.free()


## Errors, cancellations and unavailable replies are not arrivals: they must not
## pulse. Only the assistant message end of a turn is.
func _test_no_other_chat_signal_pulses() -> void:
	var island = await _recorder()
	var parts := await _main_with_chat(island, {"enabled": true, "show_replies": true})
	var session = parts[2]

	session.request_sent.emit("g1-r1", "问题")
	session.error_received.emit("server_error", "失败了", true)
	session.cancelled.emit()
	session.unavailable.emit("不可用")
	check(island.reply_calls == 0,
		"failed and cancelled turns do not pulse, got %d" % island.reply_calls)

	parts[0].chat_window = null
	parts[3].free()
	parts[1].free()
	parts[0].free()
	island.free()


## The 功能 page's island module switch is *not* the capsule's own `island.enabled`
## switch, so both can be on screen with the module off. In that state the service
## refuses every `island.status` with `feature_disabled`, which is one wasted round
## trip per second and a capsule stuck on `--`. This asserts the poll is skipped; a
## source grep for the capability name would pass even if the call remained.
func _test_switched_off_island_stops_polling() -> void:
	var island = await _recorder()
	var parts := await _main_with_chat(island, {"enabled": true, "show_replies": true})
	var main = parts[0]
	var fake = parts[1]
	island.visible = true
	main._island_poll_ms = -1000

	fake.features = {"island": {"available": true}}
	main.client = fake
	main._poll_island()
	check(fake.requests.size() == 1, "an available island asks once, got %d"
		% fake.requests.size())
	check(fake.requests[0].type == "island.status", "the first poll asks for a sample")
	check(not main._island_module_off(), "an available island reads as on")

	# The switch flips: same visible capsule, module now off.
	fake.features = {"island": {"available": false, "reason": "在设置里已关闭该功能。"}}
	main._island_pending = ""
	main._island_poll_ms = -1000
	main._poll_island()
	check(main._island_module_off(), "a switched-off island reads as off")
	check(fake.requests.size() == 1, "a switched-off island sends nothing, got %d requests"
		% fake.requests.size())
	check(island.status.is_empty(), "a switched-off island renders no stale sample")

	main.chat_window = null
	parts[3].free()
	parts[1].free()
	main.free()
	island.free()


## An older service advertises no `features` map at all. Treating that as "off"
## would take a working capsule away from every install that predates the page.
func _test_absent_capability_keeps_polling() -> void:
	var island = await _recorder()
	var parts := await _main_with_chat(island, {"enabled": true, "show_replies": true})
	var main = parts[0]
	var fake = parts[1]
	island.visible = true
	main._island_poll_ms = -1000

	fake.features = {}
	main.client = fake
	check(not main._island_module_off(), "an absent table is not a switch")
	main._poll_island()
	check(fake.requests.size() == 1, "an absent table keeps polling, got %d"
		% fake.requests.size())

	fake.features = {"island": {"available": "yes"}}
	check(not main._island_module_off(), "a malformed entry is not a switch")

	main.chat_window = null
	parts[3].free()
	parts[1].free()
	main.free()
	island.free()


## An open card closes on the next click of its own capsule.
##
## Without this the card could not be dismissed at all: the only exit was the 15 s
## collapse clock, and that clock is paused while the pointer rests on the card.
func _test_clicking_the_capsule_closes_an_open_card() -> void:
	var island := ClickableIsland.new()
	var card := RecordingCard.new()
	root.add_child(island)
	root.add_child(card)
	var main := MainProbe.new()
	main.island_window = island
	main.island_card = card

	card.visible = true
	main._on_island_clicked()
	check(card.close_calls == 1, "a click on the capsule closes an open card")
	check(not card.visible, "the card is hidden after that click")

	# The toggle_pet action is not a card action: it must not touch the card.
	island.click_action = "toggle_pet"
	card.visible = true
	main._on_island_clicked()
	check(card.close_calls == 1,
		"toggle_pet leaves an open card alone, got %d closes" % card.close_calls)
	check(main.tray_actions == [1], "toggle_pet still shows or hides the pet")

	main.island_window = null
	main.island_card = null
	main.free()
	island.free()
	card.free()


## An island that records reply pulses but otherwise behaves like the shipping
## one: the pulse gate (event_effects) and the counter stay the real code's, so
## the visible-effect assertions above are not a test-local re-implementation.
func _recorder():
	var island := RecorderIsland.new()
	island.measure_text = fake_measure
	island.now_clock = func(): return {"hour": 9, "minute": 5, "weekday": 1}
	root.add_child(island)
	await process_frame
	return island


## Builds a main window with a chat window wired the way `_create_windows` does,
## minus the service: the fake client only has to satisfy ChatWindow's configure
## path and the session's transport calls. `MainProbe` records bubbles instead of
## building them, and is never added to the tree, so `_ready` never starts the
## Python service.
func _main_with_chat(island, bubble: Dictionary) -> Array:
	var fake := FakeClient.new()
	fake.features = {"chat": {"available": true}}
	root.add_child(fake)
	var chat := ChatWindow.new()
	chat.visible = false
	root.add_child(chat)
	await process_frame
	chat.configure_chat(fake, {"persona_id": "godette"})

	var main := MainProbe.new()
	main.chat_window = chat
	main.island_window = island
	main.bubble = bubble.duplicate(true)
	# The same two connections `_create_windows` makes for a chat reply.
	main._connect_chat_reply()
	main._connect_chat_phrases()
	return [main, fake, chat.get("_session"), chat]


## Records how often main.gd asked for a reply pulse, and leaves the pulse itself
## to the shipping implementation (`event_effects` and `_pulse_count`).
class RecorderIsland extends Island:
	var reply_calls := 0

	func notify_reply_arrived() -> void:
		reply_calls += 1
		super.notify_reply_arrived()


## `main.gd` needs a live client in production; this subclass only records the
## bubbles the reply paths would have shown (the TimerProbe pattern).
class MainProbe extends MainWindow:
	var bubbles: Array = []
	var tray_actions: Array = []

	func show_bubble(text: String, seconds := -1.0, _reply := false) -> void:
		bubbles.append([text, seconds])

	func _handle_tray(action: int) -> void:
		tray_actions.append(action)


## An island whose only behaviour here is the click contract main reads.
class ClickableIsland extends Window:
	var click_action := "expand"
	var card_enabled := true
	var hidden_chat := false


## Records close() the way the real card hides itself.
class RecordingCard extends Window:
	var close_calls := 0

	func close() -> void:
		close_calls += 1
		visible = false


class SpeechProbe extends Node:
	var spoken: Array = []

	func speak(text: String) -> String:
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

	func request(type: String, payload: Dictionary, _timeout := 8.0) -> String:
		requests.append({"type": type, "payload": payload.duplicate(true)})
		return "fake-%d" % requests.size()

	## The same reader `service_client.gd` exposes, so `main.gd`'s capability
	## checks run against real code rather than a test-local shim.
	func feature(name: String) -> Dictionary:
		var value: Variant = features.get(name, {})
		if value is Dictionary:
			return value
		return {}
