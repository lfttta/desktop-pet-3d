extends SceneTree
## Island capsule contracts: window flags, the four formatted segments, the
## unknown fallback, and placement persistence.
##
## Headless has no pointer and no real work area, so dragging and placement are
## driven through the same public methods the mouse handler calls, with a fixed
## work area passed in.

const Island = preload("res://scripts/ui/island.gd")
const MainWindow = preload("res://scripts/main.gd")

var checks := 0
var failures := 0


func check(value: bool, label: String) -> void:
	checks += 1
	if not value:
		failures += 1
		push_error(label)


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	await _test_window_flags()
	_test_clock_format()
	_test_percent_format()
	_test_rate_format()
	await _test_segment_visibility()
	await _test_unknown_rendering()
	await _test_status_rendering()
	_test_default_position()
	await _test_drag_persistence()
	await _test_config_round_trip()
	await _test_width_growth_stays_inside()
	await _test_main_wiring()
	print("ISLAND_TESTS checks=", checks, " failures=", failures)
	quit(0 if failures == 0 else 1)


# -- window ---------------------------------------------------------------


func _test_window_flags() -> void:
	var island := Island.new()
	root.add_child(island)
	await process_frame
	check(island.borderless, "island is borderless")
	check(island.always_on_top, "island stays on top")
	check(island.transparent_bg, "island has a transparent background")
	check(island.unfocusable, "island never takes keyboard focus")
	check(island.title == "Pet3D 灵动岛", "island has its own window title")
	check(island.size.y == Island.HEIGHT, "island is 44 px tall, got %d" % island.size.y)
	check(island.size.x >= Island.MIN_WIDTH,
		"island is at least 120 px wide, got %d" % island.size.x)
	check(island.row != null and island.time_label != null, "island builds its row")
	check(island.cpu_label != null and island.mem_label != null and island.net_label != null,
		"island builds all four segments")
	island.free()


# -- formatting -----------------------------------------------------------


func _test_clock_format() -> void:
	check(Island.format_clock(0, 0) == "00:00", "midnight formats as 00:00")
	check(Island.format_clock(9, 5) == "09:05", "single digits are zero padded")
	check(Island.format_clock(23, 59) == "23:59", "last minute of the day formats")
	check(Island.format_clock(24, 0) == "23:00", "an impossible hour clamps instead of overflowing")
	check(Island.format_clock(-1, 70) == "00:59", "impossible values clamp, never crash")


func _test_percent_format() -> void:
	check(Island.format_percent(0) == "0%", "zero percent renders as 0%")
	check(Island.format_percent(0.0) == "0%", "a float zero renders as 0%")
	check(Island.format_percent(61.4) == "61%", "percent is rounded to whole numbers")
	check(Island.format_percent(999) == "999%",
		"an impossible reading is not silently clamped to 100")
	check(Island.format_percent(null) == "--", "a missing percentage renders --")
	check(Island.format_percent("unknown") == "--", "the service's unknown token renders --")
	check(Island.format_percent("oops") == "--", "garbage renders --")
	check(Island.format_percent(true) == "--", "a boolean is not a percentage")
	check(Island.format_percent(NAN) == "--", "NaN renders --")
	check(Island.format_percent(INF) == "--", "infinity renders --")


func _test_rate_format() -> void:
	check(Island.format_rate(0) == "0K", "zero bytes render as 0K")
	check(Island.format_rate(1024.0) == "1K", "1024 bytes is 1K")
	check(Island.format_rate(340.0 * 1024.0) == "340K", "kilobyte rates use K")
	check(Island.format_rate(1.2 * 1024.0 * 1024.0) == "1.2M",
		"megabyte rates keep one decimal, got %s" % Island.format_rate(1.2 * 1024.0 * 1024.0))
	check(Island.format_rate(150.0 * 1024.0 * 1024.0) == "150M",
		"a large rate drops the decimal so the field stays compact")
	check(Island.format_rate(-5) == "0K", "a negative rate floors at zero")
	check(Island.format_rate(null) == "--", "a missing rate renders --")
	check(Island.format_rate("unknown") == "--", "the unknown token renders --")
	check(Island.format_rate(NAN) == "--", "NaN renders --")
	check(Island.format_network(1.2 * 1024 * 1024, 340 * 1024) == "↓1.2M ↑340K",
		"the network segment shows down then up")
	check(Island.format_network(null, 340 * 1024) == "↓-- ↑340K",
		"one unknown side keeps the other")
	check(Island.format_network(null, null) == "↓-- ↑--", "both unknown render --")


# -- segments ------------------------------------------------------------


func _test_segment_visibility() -> void:
	var island := Island.new()
	root.add_child(island)
	await process_frame
	for name in Island.SEGMENT_ORDER:
		check(island.segment_visible(name), "segment %s is on by default" % name)

	island.set_segment_visible("cpu", false)
	check(not island.cpu_label.visible, "turning a segment off hides it")
	check(island.time_label.visible and island.mem_label.visible,
		"other segments stay visible")
	check(not island.segment_visible("cpu"), "the switch is remembered")
	var width_without_cpu := island.size.x
	island.set_segment_visible("cpu", true)
	check(island.cpu_label.visible, "turning a segment on shows it again")
	check(island.size.x >= width_without_cpu,
		"a re-shown segment makes the capsule at least as wide")

	island.set_segments({"time": true, "cpu": true, "mem": false, "net": false})
	check(not island.mem_label.visible and not island.net_label.visible,
		"set_segments applies every switch in one call")
	check(island.size.x >= Island.MIN_WIDTH,
		"hiding the metrics keeps the 120 px minimum, got %d" % island.size.x)
	check(island.size.x <= width_without_cpu,
		"hiding metrics narrows the capsule")

	var changes: Array = []
	island.segments_changed.connect(func(value: Dictionary): changes.append(value))
	island.set_segment_visible("net", true)
	check(changes.size() == 1 and changes[0].get("net") == true,
		"a segment change is published for persistence")
	island.free()


# -- unknown -------------------------------------------------------------


func _test_unknown_rendering() -> void:
	var island := Island.new()
	root.add_child(island)
	await process_frame
	island.apply_status({})
	check(island.cpu_label.text == "CPU --", "an empty status renders -- for CPU, got %s" % island.cpu_label.text)
	check(island.mem_label.text == "内存 --", "an empty status renders -- for memory")
	check(island.net_label.text == "↓-- ↑--", "an empty status renders -- for the network")

	island.apply_status({"cpu": "unknown", "mem": "unknown", "net_down": "unknown",
		"net_up": "unknown", "sampled_at": 0.0})
	check(island.cpu_label.text == "CPU --", "the service's unknown token renders --, not 0%")
	check(island.mem_label.text == "内存 --", "unknown memory renders --, not 0%")
	check(island.net_label.text == "↓-- ↑--", "unknown rates render --, not 0K")
	check(not island.cpu_label.text.contains("0%"),
		"a failed reading never looks like an idle machine")
	island.free()


func _test_status_rendering() -> void:
	var island := Island.new()
	root.add_child(island)
	await process_frame
	island.now_clock = func(): return {"hour": 9, "minute": 5}
	island._refresh_clock(true)
	check(island.time_label.text == "09:05", "the clock segment shows HH:MM")

	island.apply_status({"cpu": 12, "mem": 61, "net_down": 1.2 * 1024 * 1024,
		"net_up": 340 * 1024, "sampled_at": 1234.0})
	check(island.cpu_label.text == "CPU 12%", "CPU renders as a percentage, got %s" % island.cpu_label.text)
	check(island.mem_label.text == "内存 61%", "memory renders as a percentage")
	check(island.net_label.text == "↓1.2M ↑340K", "network renders both rates, got %s" % island.net_label.text)
	check(island.status.get("sampled_at") == 1234.0, "the last status document is kept")

	# The injected clock drives the label; advancing it a whole minute updates.
	island.now_clock = func(): return {"hour": 9, "minute": 6}
	island._refresh_clock()
	check(island.time_label.text == "09:06", "the clock follows the injected minute, got %s" % island.time_label.text)
	island.free()


# -- placement -----------------------------------------------------------


func _test_default_position() -> void:
	var work := Rect2i(0, 0, 1920, 1040)
	var position := Island.default_position(work, Vector2i(240, Island.HEIGHT))
	check(position == Vector2i(1920 - 240 - 16, 16),
		"the default spot is 16 px inside the top-right corner, got %s" % [position])
	var offset := Island.default_position(Rect2i(100, 40, 800, 600), Vector2i(240, 44))
	check(offset == Vector2i(100 + 800 - 240 - 16, 56),
		"a work area that does not start at the origin is honoured")


func _test_drag_persistence() -> void:
	var island := Island.new()
	var directory := ProjectSettings.globalize_path("res://../build/test-island-%d" % OS.get_process_id())
	DirAccess.make_dir_recursive_absolute(directory)
	var island_path := directory.path_join("island.json")
	island.config_path = island_path
	root.add_child(island)
	await process_frame
	var work := Rect2i(0, 0, 1920, 1040)
	var settled: Array = []
	island.position_settled.connect(func(value: Vector2i): settled.append(value))
	island.open(work)
	await process_frame
	check(island.visible, "open makes the island visible")
	check(island.position.x >= work.position.x and island.position.y >= work.position.y,
		"an opened island sits inside the work area")
	check(island.position.y == Island.EDGE_MARGIN or island.position.x == 0,
		"a first run uses the default corner, got %s" % [island.position])

	check(not island.is_dragging(), "the island does not start in a drag")
	var grip := island.position + Vector2i(20, 20)
	island.begin_drag(grip)
	check(island.is_dragging(), "begin_drag starts a drag")
	island.drag_to(Vector2i(600, 700))
	check(island.position == Vector2i(580, 680),
		"the window follows the pointer offset, got %s" % [island.position])
	island.end_drag(work)
	check(not island.is_dragging(), "end_drag settles the drag")
	check(island.position == Vector2i(580, 680),
		"an in-bounds release keeps the dropped position, got %s" % [island.position])
	check(settled.size() == 1 and settled[0] == island.position,
		"a settled drag is announced once, got %s" % [settled])

	# A drop outside the work area is pulled back inside instead of leaving the
	# capsule off-screen.
	island.begin_drag(island.position + Vector2i(10, 10))
	island.drag_to(Vector2i(-500, -100))
	island.end_drag(work)
	check(island.position == Vector2i(0, 0),
		"a release clamps the island back into the work area, got %s" % [island.position])

	# Move back inside; this is the position that must survive a reopen. The
	# grip is 10 px into the capsule, so the window top-left lands 10 px left
	# and above the pointer.
	island.begin_drag(island.position + Vector2i(10, 10))
	island.drag_to(Vector2i(600, 700))
	island.end_drag(work)
	check(island.position == Vector2i(590, 690),
		"a second in-bounds drag lands at the pointer offset, got %s" % [island.position])
	check(island._save_due > 0, "a settled drag queues a deferred save")
	check(island.write_config(work), "the island writes its own config")
	var raw := FileAccess.get_file_as_string(island.config_path)
	var parsed: Variant = JSON.parse_string(raw)
	check(parsed is Dictionary, "the config is valid JSON, got %s" % raw)
	check(parsed.get("placement") is Dictionary, "the config carries a placement")
	check(is_equal_approx(float(parsed.placement.get("x", -1)),
		float(island.position.x) / float(work.size.x)),
		"the saved x is the normalized position")
	check(is_equal_approx(float(parsed.placement.get("y", -1)),
		float(island.position.y) / float(work.size.y)),
		"the saved y is the normalized position")
	island.free()
	DirAccess.remove_absolute(island_path)
	DirAccess.remove_absolute(directory)


func _test_config_round_trip() -> void:
	var directory := ProjectSettings.globalize_path("res://../build/test-island-roundtrip-%d" % OS.get_process_id())
	DirAccess.make_dir_recursive_absolute(directory)
	var path := directory.path_join("island.json")
	var work := Rect2i(0, 0, 1600, 900)
	var first := Island.new()
	first.config_path = path
	root.add_child(first)
	await process_frame
	first.open(work)
	var origin := first.position
	first.begin_drag(origin)
	first.drag_to(origin + Vector2i(-400, 180))
	first.end_drag(work)
	var settled := first.position
	first.set_segments({"cpu": false, "mem": true, "net": false})
	check(first.write_config(work), "the config writes")
	first.free()
	await process_frame

	var second := Island.new()
	second.config_path = path
	root.add_child(second)
	await process_frame
	second.open(work)
	await process_frame
	check(second.position == settled,
		"a reopened island returns to the saved position, got %s want %s"
		% [second.position, settled])
	check(second.segment_visible("cpu") == false and second.segment_visible("mem") == true
		and second.segment_visible("net") == false,
		"a reopened island restores its segment switches")
	check(not second.cpu_label.visible and second.mem_label.visible,
		"the restored switches reach the labels")
	second.free()
	DirAccess.remove_absolute(path)
	DirAccess.remove_absolute(directory)


# -- width growth ----------------------------------------------------------


## The capsule widens when the first sample arrives (every metric switches from
## `--` to a number). When it rests against the work area's right edge it must
## grow leftwards; anchoring the top-left corner pushed its right edge off the
## screen in a real run (197 px at x=2347 became 245 px, right edge 2592).
func _test_width_growth_stays_inside() -> void:
	var work := Rect2i(0, 0, 2560, 1392)
	var island := Island.new()
	root.add_child(island)
	await process_frame
	island.open(work)
	await process_frame
	var before := island.size.x
	var right_before := island.position.x + island.size.x
	check(absf(float(right_before - work.end.x)) <= Island.EDGE_MARGIN + 1.0,
		"the default spot sits against the right edge, got right=%d" % right_before)

	island.apply_status({"cpu": 12, "mem": 61, "net_down": 1.2 * 1024 * 1024,
		"net_up": 340 * 1024, "sampled_at": 1.0})
	await process_frame
	check(island.size.x > before, "a real reading widens the capsule, got %d -> %d"
		% [before, island.size.x])
	check(island.position.x + island.size.x <= work.end.x,
		"the widened capsule stays inside the work area, got right=%d of %d"
		% [island.position.x + island.size.x, work.end.x])
	check(absf(float(island.position.x + island.size.x - work.end.x)) <= Island.EDGE_MARGIN + 1.0,
		"the capsule grew leftwards from the right edge, got x=%d" % island.position.x)

	# A capsule dragged away from the edge keeps its own top-left corner when it
	# resizes, so a deliberate drop is not undone by the next sample.
	island.begin_drag(island.position + Vector2i(10, 10))
	island.drag_to(Vector2i(1210, 610))
	island.end_drag(work)
	var dropped := island.position
	check(dropped.x < work.size.x / 2, "the capsule was dropped on the left half")
	island.apply_status({"cpu": 0, "mem": 0, "net_down": 0, "net_up": 0, "sampled_at": 2.0})
	await process_frame
	check(island.position == dropped,
		"a resized capsule not on the edge keeps its position, got %s want %s"
		% [island.position, dropped])
	island.free()


# -- main.gd wiring --------------------------------------------------------

## main.gd owns the poll loop and the callback. It must ask once per second at
## most, never stack requests, and hand both results and failures to the window.
func _test_main_wiring() -> void:
	var host := Node.new()
	root.add_child(host)
	var fake := FakeClient.new()
	host.add_child(fake)
	var main := MainWindow.new()
	main.client = fake
	main.island_window = Island.new()
	main.island_window.visible = false
	host.add_child(main.island_window)
	await process_frame

	# A hidden island costs no requests.
	main._poll_island()
	check(fake.requests.is_empty(), "a hidden island does not poll the service")

	main.island_window.open(Rect2i(0, 0, 1920, 1040))
	await process_frame
	main._island_poll_ms = -1000
	main._poll_island()
	check(fake.requests.size() == 1, "a visible island polls once")
	check(fake.requests[0].type == "island.status",
		"the poll asks for island.status, got %s" % fake.requests[0].type)
	check(is_equal_approx(float(fake.requests[0].timeout), 5.0),
		"the island poll uses a short timeout")
	check(not main._island_pending.is_empty(), "the in-flight poll is remembered")

	# A frame while the first request is in flight does not queue a second one.
	main._island_poll_ms = -1000
	main._poll_island()
	check(fake.requests.size() == 1, "an in-flight poll is not repeated every frame")

	# Once the id is back, the one-second window still holds the next poll.
	main._island_pending = ""
	main._island_poll_ms = Time.get_ticks_msec() - 500
	main._poll_island()
	check(fake.requests.size() == 1, "the poll is limited to one per second")

	# A result lands on the window. The request-finished signal is not connected
	# here (main.gd wires it in _ready), so the handler is exercised directly
	# with the id it still owns.
	var request: Dictionary = fake.requests[0]
	var sample := {"cpu": 12, "mem": 61, "net_down": 1.2 * 1024 * 1024,
		"net_up": 340 * 1024, "sampled_at": 1.0}
	main._island_pending = request.id
	main._on_request_finished(request.id, "result", sample)
	check(main._island_pending.is_empty(), "a finished poll clears the pending id")
	check(main.island_window.cpu_label.text == "CPU 12%",
		"the result reaches the island, got %s" % main.island_window.cpu_label.text)
	check(main.island_window.net_label.text == "↓1.2M ↑340K",
		"the network result reaches the island")

	# A failed poll renders `--`, never stale numbers.
	fake.requests.clear()
	main._island_poll_ms = -1000
	main._poll_island()
	check(fake.requests.size() == 1, "a later poll is issued once the window has passed")
	var second: Dictionary = fake.requests[0]
	main._on_request_finished(second.id, "error", {"code": "timeout", "message": "超时"})
	check(main.island_window.cpu_label.text == "CPU --",
		"a failed poll shows -- instead of the previous reading, got %s"
		% main.island_window.cpu_label.text)
	check(main.island_window.net_label.text == "↓-- ↑--",
		"a failed poll clears the network segment too")

	# A reconnecting service keeps the last frame without asking for more.
	fake.state = "starting"
	fake.requests.clear()
	main._island_poll_ms = -1000
	main._poll_island()
	check(fake.requests.is_empty(), "a reconnecting service is not polled")

	# A transport that refuses the request (empty id) leaves nothing pending and
	# clears the segment, instead of waiting for a reply that cannot arrive.
	fake.state = "ready"
	main._island_pending = ""
	main._island_poll_ms = -1000
	fake.refuse = true
	main._poll_island()
	check(main._island_pending.is_empty(), "a refused request leaves nothing pending")
	check(main.island_window.cpu_label.text == "CPU --",
		"a refused request shows -- instead of a stale reading")

	main.free()
	host.free()


## Records requests and answers them synchronously on demand. `refuse` makes
## `request` return "" the way a stopped transport does.
class FakeClient extends Node:
	signal request_finished(id: String, type: String, payload: Dictionary)
	signal event_received(id: String, type: String, payload: Dictionary)
	var state := "ready"
	var requests: Array = []
	var refuse := false
	var _sequence := 0

	func request(type: String, payload: Dictionary, timeout := 8.0) -> String:
		if refuse:
			return ""
		_sequence += 1
		var id := "fake-%d" % _sequence
		requests.append({"id": id, "type": type, "payload": payload, "timeout": timeout})
		return id

	func reply(id: String, type: String, payload: Dictionary) -> void:
		request_finished.emit(id, type, payload)
