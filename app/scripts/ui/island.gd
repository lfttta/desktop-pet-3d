extends Window
## Top-of-desktop capsule that shows the local clock and machine load.
##
## It is a native subwindow like `reply_bar.gd`, with one deliberate difference:
## `unfocusable` is on. The island is ambient information, so it must never take
## the keyboard away from whatever the user is typing into. Windows then leaves
## the pet's `no_focus` style alone while the capsule still receives mouse
## presses, which is all a drag needs.
##
## Only system counters reach this window: CPU, memory and network throughput.
## Window titles, process names, screen contents and input are never read.

## Emitted when a drag settles on a new position, so the owner can persist it.
signal position_settled(position: Vector2i)
## Emitted when a segment switch changes, so the owner can persist it.
signal segments_changed(segments: Dictionary)

const MIN_WIDTH := 120
const HEIGHT := 44
const EDGE_MARGIN := 16
const PADDING_H := 12
const SEGMENT_SEPARATION := 10
const BACKGROUND := Color(0.08, 0.09, 0.11, 0.86)
const BORDER := Color(1, 1, 1, 0.10)
const CLOCK_COLOR := Color(0.97, 0.98, 1.0, 1.0)
const METRIC_COLOR := Color(0.75, 0.80, 0.88, 1.0)
const UNKNOWN_TEXT := "--"

const SEGMENT_ORDER := ["time", "cpu", "mem", "net"]

var row: HBoxContainer
var time_label: Label
var cpu_label: Label
var mem_label: Label
var net_label: Label
## Which segments the user wants on screen. Time is the main information and
## stays visible unless a settings file says otherwise; the numerical segments
## default to on because the window exists for exactly those readings.
var segments := {"time": true, "cpu": true, "mem": true, "net": true}
## Last applied status document. Kept so a visibility change can re-render
## without asking the service again.
var status := {}
var now_clock: Callable = Callable()
## Where position and segment switches are persisted. Empty keeps everything
## in memory (tests and a first run without a data directory).
var config_path := ""

var _built := false
## The work area the capsule is currently pinned to, as set by `open`. An empty
## rect means no screen has been resolved yet, so width changes only resize the
## window without moving it.
var work_area := Rect2i()
var _dragging := false
var _drag_offset := Vector2i.ZERO
var _last_clock_minute := -1
var _save_due := 0
var _config := {}


func _init() -> void:
	title = "Pet3D 灵动岛"
	borderless = true
	always_on_top = true
	transparent_bg = true
	# Ambient information must never steal the keyboard.
	unfocusable = true
	size = Vector2i(MIN_WIDTH, HEIGHT)
	visible = false


func _ready() -> void:
	_ensure_nodes()
	_refresh_clock(true)


func _process(_delta: float) -> void:
	_refresh_clock()
	if _save_due > 0 and Time.get_ticks_msec() >= _save_due:
		_save_due = 0
		write_config()


func _ensure_nodes() -> void:
	if _built:
		return
	_built = true
	var panel := PanelContainer.new()
	panel.set_anchors_preset(Control.PRESET_FULL_RECT)
	var style := StyleBoxFlat.new()
	style.bg_color = BACKGROUND
	style.set_corner_radius_all(22)
	style.content_margin_left = PADDING_H
	style.content_margin_right = PADDING_H
	style.content_margin_top = 4
	style.content_margin_bottom = 4
	style.border_color = BORDER
	style.set_border_width_all(1)
	panel.add_theme_stylebox_override("panel", style)
	add_child(panel)
	# The panel covers the whole capsule and is the drag surface: every label
	# sits on top of it, but a press anywhere still reaches this container.
	panel.mouse_filter = Control.MOUSE_FILTER_STOP
	panel.gui_input.connect(_on_gui_input)
	row = HBoxContainer.new()
	row.add_theme_constant_override("separation", SEGMENT_SEPARATION)
	row.alignment = BoxContainer.ALIGNMENT_CENTER
	row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	panel.add_child(row)
	time_label = _make_label("09:05", 16, CLOCK_COLOR)
	cpu_label = _make_label("CPU --", 12, METRIC_COLOR)
	mem_label = _make_label("内存 --", 12, METRIC_COLOR)
	net_label = _make_label("↓-- ↑--", 12, METRIC_COLOR)
	_apply_visibility()
	_fit_width()


func _make_label(text: String, font_size: int, color: Color) -> Label:
	var label := Label.new()
	label.text = text
	label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	label.add_theme_font_size_override("font_size", font_size)
	label.add_theme_color_override("font_color", color)
	label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	row.add_child(label)
	return label


## Applies the per-segment switches to the labels without asking the service.
func _apply_visibility() -> void:
	if not _built:
		return
	time_label.visible = bool(segments.get("time", true))
	cpu_label.visible = bool(segments.get("cpu", true))
	mem_label.visible = bool(segments.get("mem", true))
	net_label.visible = bool(segments.get("net", true))
	_fit_width()


## Shows every enabled segment. At least the clock keeps the capsule anchored
## even when the user turned every metric off.
func set_segments(next: Dictionary) -> void:
	for key in SEGMENT_ORDER:
		if next.has(key):
			segments[key] = bool(next[key])
	_apply_visibility()
	segments_changed.emit(segments.duplicate())


func set_segment_visible(name: String, value: bool) -> void:
	if not SEGMENT_ORDER.has(name):
		return
	segments[name] = value
	_apply_visibility()
	segments_changed.emit(segments.duplicate())


func segment_visible(name: String) -> bool:
	return bool(segments.get(name, false))


## Sizes the capsule to its content, with the 120 px floor from the spec.
##
## The capsule normally sits against the work area's right edge, so a width
## change must grow it leftwards. Anchoring the top-left corner instead pushed
## the right edge past the screen whenever the first sample arrived (observed:
## 197 px at x=2347 growing to 245 px, right edge 2592 on a 2560 px screen).
func _fit_width() -> void:
	if not _built:
		return
	var content := row.get_combined_minimum_size()
	var width := maxi(MIN_WIDTH, int(ceil(content.x)) + PADDING_H * 2)
	var height := maxi(HEIGHT, int(ceil(content.y)) + 8)
	var old_size := size
	if old_size == Vector2i(width, height):
		return
	var right_anchored := work_area.size.x > 0 \
		and absf(float(position.x + old_size.x - work_area.end.x)) <= EDGE_MARGIN + 1.0
	size = Vector2i(width, height)
	if right_anchored:
		position.x = work_area.end.x - width
	if work_area.size.x > 0 and work_area.size.y > 0:
		_clamp_to_work(work_area)


## Renders one `island.status` document. A missing or `unknown` metric shows
## `--`, never a fabricated zero.
func apply_status(sample: Dictionary) -> void:
	_ensure_nodes()
	status = sample.duplicate(true) if sample is Dictionary else {}
	cpu_label.text = "CPU " + format_percent(status.get("cpu", null))
	mem_label.text = "内存 " + format_percent(status.get("mem", null))
	net_label.text = format_network(status.get("net_down", null), status.get("net_up", null))
	_fit_width()


## Rewrites the clock at most once per minute. `force` is for the first frame
## and for tests that inject a fixed clock.
func _refresh_clock(force := false) -> void:
	_ensure_nodes()
	var now := _now()
	var minute := int(now.get("hour", 0)) * 60 + int(now.get("minute", 0))
	if not force and minute == _last_clock_minute:
		return
	_last_clock_minute = minute
	time_label.text = format_clock(int(now.get("hour", 0)), int(now.get("minute", 0)))
	_fit_width()


func _now() -> Dictionary:
	if now_clock.is_valid():
		var value: Variant = now_clock.call()
		if value is Dictionary:
			return value
	var moment := Time.get_time_dict_from_system()
	return {"hour": int(moment.hour), "minute": int(moment.minute)}


# -- formatting -------------------------------------------------------------


## `HH:MM` on a 24-hour clock. The hour is never abbreviated, so a narrow
## capsule still shows the whole reading.
static func format_clock(hour: int, minute: int) -> String:
	return "%02d:%02d" % [clampi(hour, 0, 23), clampi(minute, 0, 59)]


## CPU/memory percentage: `0%`, `61%`, `999%`. Anything unreadable is `--`.
## Values are rounded, not clamped, so an impossible reading is visibly wrong
## instead of silently pinned to 100.
static func format_percent(value: Variant) -> String:
	var number: Variant = _finite(value)
	if number == null:
		return UNKNOWN_TEXT
	return "%d%%" % int(round(float(number)))


## Bytes per second as a compact token: `0K`, `340K`, `1.2M`. K is KB/s and M
## is MB/s; the units are compact so a changing value does not resize the
## capsule every second. An unreadable rate is `--`.
static func format_rate(value: Variant) -> String:
	var number: Variant = _finite(value)
	if number == null:
		return UNKNOWN_TEXT
	var rate := maxf(0.0, float(number))
	if rate < 1024.0 * 1024.0:
		return "%dK" % int(round(rate / 1024.0))
	if rate < 100.0 * 1024.0 * 1024.0:
		return "%.1fM" % (rate / 1024.0 / 1024.0)
	return "%dM" % int(round(rate / 1024.0 / 1024.0))


## The network segment: debit then credit, both compact. Either side unknown
## shows `--` for that side only.
static func format_network(down: Variant, up: Variant) -> String:
	return "↓%s ↑%s" % [format_rate(down), format_rate(up)]


static func _finite(value: Variant) -> Variant:
	if value == null or value is bool or value is String:
		return null
	if not (value is int or value is float):
		return null
	var number := float(value)
	if is_nan(number) or is_inf(number):
		return null
	return number


# -- placement --------------------------------------------------------------


## The default resting spot: 16 px inside the primary work area's top-right
## corner. Kept a pure function so tests can pass a fixed work area.
static func default_position(work: Rect2i, window_size: Vector2i) -> Vector2i:
	return Vector2i(
		work.position.x + maxi(0, work.size.x - window_size.x - EDGE_MARGIN),
		work.position.y + EDGE_MARGIN)


## Opens the capsule at its saved spot, or at the default one on a first run.
func open(work: Rect2i) -> void:
	_ensure_nodes()
	read_config()
	work_area = work
	var saved: Variant = _config.get("placement")
	if saved is Dictionary:
		position = placement_to_position(saved, work, size)
	else:
		position = default_position(work, size)
	_clamp_to_work(work)
	visible = true
	_refresh_clock(true)


## Normalized top-left corner, the same resolution-independent form the pet's
## own placement uses, so a smaller screen keeps the capsule inside the work
## area instead of hanging it off the desktop.
func placement_from_position(work: Rect2i) -> Dictionary:
	return {
		"x": clampf(float(position.x - work.position.x) / maxf(1.0, float(work.size.x)), 0.0, 1.0),
		"y": clampf(float(position.y - work.position.y) / maxf(1.0, float(work.size.y)), 0.0, 1.0),
	}


static func placement_to_position(saved: Dictionary, work: Rect2i, window_size: Vector2i) -> Vector2i:
	var x := float(saved.get("x", 1.0))
	var y := float(saved.get("y", 0.0))
	x = clampf(x, 0.0, 1.0)
	y = clampf(y, 0.0, 1.0)
	return Vector2i(
		work.position.x + int(round(x * work.size.x)),
		work.position.y + int(round(y * work.size.y)))


func _clamp_to_work(work: Rect2i) -> void:
	position = Vector2i(
		clampi(position.x, work.position.x, maxi(work.position.x, work.position.x + work.size.x - size.x)),
		clampi(position.y, work.position.y, maxi(work.position.y, work.position.y + work.size.y - size.y)))


## Calls `position_settled` once a drag release lands. The owner decides where
## to persist it; this window only remembers the normalized form when a
## `config_path` exists.
func _settle_drag(work: Rect2i) -> void:
	_config["placement"] = placement_from_position(work)
	_queue_save()
	position_settled.emit(position)


func _queue_save() -> void:
	_save_due = Time.get_ticks_msec() + 300


# -- dragging ---------------------------------------------------------------


## Starts a drag at a global cursor position. Mouse input calls with
## `DisplayServer.mouse_get_position()`; tests call it directly because
## headless has no pointer.
func begin_drag(cursor: Vector2i) -> void:
	_dragging = true
	_drag_offset = cursor - position


func drag_to(cursor: Vector2i) -> void:
	if not _dragging:
		return
	position = cursor - _drag_offset


func end_drag(work := Rect2i()) -> void:
	if not _dragging:
		return
	_dragging = false
	if work.size.x > 0 and work.size.y > 0:
		work_area = work
		_clamp_to_work(work)
		_settle_drag(work)
	else:
		position_settled.emit(position)


func is_dragging() -> bool:
	return _dragging


func _on_gui_input(event: InputEvent) -> void:
	var button := event as InputEventMouseButton
	if button != null and button.button_index == MOUSE_BUTTON_LEFT:
		if button.pressed:
			begin_drag(DisplayServer.mouse_get_position())
		else:
			end_drag(_current_work_area())
		return
	var motion := event as InputEventMouseMotion
	if motion != null and _dragging:
		drag_to(DisplayServer.mouse_get_position())


func _current_work_area() -> Rect2i:
	var screen_id := maxi(0, DisplayServer.get_primary_screen())
	return DisplayServer.screen_get_usable_rect(screen_id)


# -- persistence ------------------------------------------------------------


## Reads a previously saved position and segment switches. A missing or broken
## file leaves every default in place; the island is ambient, so it must never
## fail to appear over a bad config.
func read_config() -> void:
	if config_path.is_empty() or not FileAccess.file_exists(config_path):
		return
	var raw := FileAccess.get_file_as_string(config_path)
	if raw.is_empty():
		return
	var parsed: Variant = JSON.parse_string(raw)
	if not parsed is Dictionary:
		return
	_config = parsed
	var saved: Variant = _config.get("segments")
	if saved is Dictionary:
		for key in SEGMENT_ORDER:
			if (saved as Dictionary).has(key):
				segments[key] = bool((saved as Dictionary)[key])
		_apply_visibility()


## Writes the current placement and segment switches. Called 300 ms after the
## last change so a drag does not write the file on every mouse motion.
func write_config(work := Rect2i()) -> bool:
	if config_path.is_empty():
		return false
	if work.size.x > 0 and work.size.y > 0:
		_config["placement"] = placement_from_position(work)
	_config["segments"] = segments.duplicate()
	var file := FileAccess.open(config_path, FileAccess.WRITE)
	if file == null:
		return false
	file.store_string(JSON.stringify(_config))
	file.close()
	return true
