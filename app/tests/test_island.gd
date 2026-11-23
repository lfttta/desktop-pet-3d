extends SceneTree
## Island capsule contracts: window flags, segment composition, the five
## segment states, width discipline, the shrink pipeline, dock geometry, clicks
## and placement persistence.
##
## Headless has no pointer and no real work area, so dragging, docking and
## placement are driven through the same public methods the mouse handler calls,
## with a fixed work area passed in. Text measurement is injected: a real font is
## not available headless and the point of these tests is the geometry rules, not
## glyph metrics.

const Island = preload("res://scripts/ui/island.gd")
const MainWindow = preload("res://scripts/main.gd")

var checks := 0
var failures := 0

const NAN := 0.0 / 0.0
const INF := 1.0 / 0.0


func check(value: bool, label: String) -> void:
	checks += 1
	if not value:
		failures += 1
		push_error(label)


## A deterministic stand-in for a font: 8 px per character, scaled by the font
## size. Real metrics differ per glyph; fixed metrics make the geometry assertions
## exact instead of approximate.
func fake_measure(text: String, font_size: int) -> float:
	return float(text.length()) * float(font_size) * 0.62


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	await _test_window_flags()
	_test_clock_format()
	_test_percent_format()
	_test_rate_format()
	_test_latency_format()
	_test_fps_format()
	_test_pricing_tier()
	_test_pricing_text()
	await _test_segment_composition()
	await _test_segment_states()
	await _test_width_discipline()
	await _test_window_fits_its_content()
	await _test_samples_do_not_walk_a_free_capsule()
	_test_shrink_pipeline()
	_test_anchored_x()
	_test_dock_edges()
	await _test_dock_enter_and_slide_out()
	await _test_dock_back_after_pointer_leaves()
	await _test_docked_strip_survives_samples()
	await _test_strip_art()
	await _test_strip_hover_is_visible()
	await _test_docked_strip_follows_the_fold_set()
	await _test_structure_fade()
	await _test_event_effects()
	await _test_edge_dock_off_releases_the_strip()
	await _test_drag_threshold_and_click()
	await _test_drag_is_clamped_to_the_work_area()
	await _test_a_drag_to_the_edge_still_docks()
	await _test_dragging_out_of_a_dock_restores_the_capsule()
	await _test_click_on_a_peeked_capsule_acts()
	await _test_drag_persistence()
	await _test_config_round_trip()
	await _test_settings_group()
	await _test_main_wiring()
	print("ISLAND_TESTS checks=", checks, " failures=", failures)
	quit(0 if failures == 0 else 1)


# -- window ---------------------------------------------------------------


func _test_window_flags() -> void:
	var island := Island.new()
	island.measure_text = fake_measure
	island.now_clock = func(): return {"hour": 9, "minute": 5, "weekday": 1}
	root.add_child(island)
	await process_frame
	check(island.borderless, "island is borderless")
	check(island.always_on_top, "island stays on top")
	check(island.transparent_bg, "island has a transparent background")
	# `unfocusable` would make the capsule impossible to click at all (Godot
	# documents it as "can't be focused nor interacted with"), so it must stay
	# off — the capsule has no input control, so focusing it costs no keyboard.
	check(not island.unfocusable,
		"the capsule stays clickable, so it is not unfocusable")
	check(island.title == "Pet3D 灵动岛", "island has its own window title")
	check(island.size.y == Island.CAPSULE_HEIGHT + Island.CAPSULE_INSET * 2,
		"the window is the capsule plus its inset, got %d" % island.size.y)
	check(island.size.x >= Island.MIN_WIDTH,
		"island is at least 120 px wide, got %d" % island.size.x)
	check(island.panel != null and island.row != null, "island builds its panel and row")
	island.free()


# -- formatting -----------------------------------------------------------


func _test_clock_format() -> void:
	check(Island.format_clock(0, 0) == "00:00", "midnight formats as 00:00")
	check(Island.format_clock(9, 5) == "09:05", "single digits are zero padded")
	check(Island.format_clock(23, 59) == "23:59", "last minute of the day formats")
	check(Island.format_clock(24, 0) == "23:00", "an impossible hour clamps")
	check(Island.format_clock(-1, 70) == "00:59", "impossible values clamp, never crash")


func _test_percent_format() -> void:
	check(Island.format_percent(0) == "0%", "zero percent renders as 0%")
	check(Island.format_percent(61.4) == "61%", "percent is rounded")
	check(Island.format_percent(999) == "999%", "an impossible reading is not clamped to 100")
	check(Island.format_percent(null) == "--", "a missing percentage renders --")
	check(Island.format_percent("oops") == "--", "garbage renders --")
	check(Island.format_percent(true) == "--", "a boolean is not a percentage")
	check(Island.format_percent(NAN) == "--", "NaN renders --")
	check(Island.format_percent(INF) == "--", "infinity renders --")


func _test_rate_format() -> void:
	check(Island.format_rate(0) == "0B", "zero bytes render as 0B")
	check(Island.format_rate(1023) == "1023B", "under a kilobyte stays in B")
	check(Island.format_rate(1024.0) == "1K", "1024 bytes is 1K")
	check(Island.format_rate(340.0 * 1024.0) == "340K", "kilobyte rates use K")
	check(Island.format_rate(1024.0 * 1024.0) == "1.0M",
		"megabyte rates keep one decimal, got %s" % Island.format_rate(1024.0 * 1024.0))
	check(Island.format_rate(1023.0 * 1024.0 * 1024.0) == "1023M",
		"a large rate drops the decimal, got %s" % Island.format_rate(1023.0 * 1024.0 * 1024.0))
	check(Island.format_rate(1024.0 * 1024.0 * 1024.0) == "1.0G", "gigabyte rates use G")
	check(Island.format_rate(-5) == "0B", "a negative rate floors at zero")
	check(Island.format_rate(null) == "--", "a missing rate renders --")
	check(Island.format_rate(NAN) == "--", "NaN renders --")


func _test_latency_format() -> void:
	check(Island.format_latency(23) == "23ms", "latency renders in ms")
	check(Island.format_latency(null) == "--", "a missing latency renders --")
	check(Island.format_latency(23, true) == "--", "a lost probe renders --")
	check(Island.format_network(1.2 * 1024 * 1024, 340 * 1024) == "↓1.2M ↑340K",
		"the compact network form shows down then up")
	check(Island.format_network(null, null) == "↓-- ↑--", "both unknown render --")


func _test_fps_format() -> void:
	check(Island.format_fps(60) == "60", "a plain frame rate renders as digits")
	check(Island.format_fps(9999) == "9999", "four digits fit")
	check(Island.format_fps(9999.6) == "9999+", "rounding past four digits overflows")
	check(Island.format_fps(10000) == "9999+", "overflow is a marker, not a clamp")
	check(Island.format_fps(-1) == "--", "a negative rate renders --")
	check(Island.format_fps(null) == "--", "a missing rate renders --")
	check(Island.format_fps(NAN) == "--", "NaN renders --")


func _test_pricing_tier() -> void:
	# weekday: 0 = Sunday, 1 = Monday, 5 = Friday, 6 = Saturday.
	check(Island.pricing_tier(8, 1) == "idle", "before nine is off-peak")
	check(Island.pricing_tier(9, 1) == "peak", "nine starts the morning peak")
	check(Island.pricing_tier(11, 1) == "peak", "eleven is inside the morning peak")
	check(Island.pricing_tier(12, 1) == "idle", "noon ends the morning peak")
	check(Island.pricing_tier(13, 1) == "idle", "one is off-peak")
	check(Island.pricing_tier(14, 1) == "peak", "two starts the afternoon peak")
	check(Island.pricing_tier(17, 1) == "peak", "five is inside the afternoon peak")
	check(Island.pricing_tier(18, 1) == "idle", "six ends the afternoon peak")
	check(Island.pricing_tier(10, 0) == "idle", "Sunday is off-peak all day")
	check(Island.pricing_tier(10, 6) == "idle", "Saturday is off-peak all day")
	check(Island.pricing_tier(10, 5) == "peak", "Friday daytime is peak")


func _test_pricing_text() -> void:
	check(Island.pricing_tier_text({"hour": 8, "weekday": 1}) == "空闲 → 09:00",
		"before the peak the label is idle and the switch is nine")
	check(Island.pricing_tier_text({"hour": 10, "weekday": 1}) == "高峰 → 12:00",
		"inside the morning peak the switch is noon")
	check(Island.pricing_tier_text({"hour": 13, "weekday": 1}) == "空闲 → 14:00",
		"between windows the switch is two")
	check(Island.pricing_tier_text({"hour": 16, "weekday": 1}) == "高峰 → 18:00",
		"inside the afternoon peak the switch is six")
	check(Island.pricing_tier_text({"hour": 20, "weekday": 1}) == "空闲 → 明天 09:00",
		"Monday evening points at tomorrow morning")
	check(Island.pricing_tier_text({"hour": 20, "weekday": 5}) == "空闲 → 下周一 09:00",
		"Friday evening points at Monday, not tomorrow")
	check(Island.pricing_tier_text({"hour": 10, "weekday": 6}) == "空闲 → 下周一 09:00",
		"Saturday points at Monday")


# -- segments -------------------------------------------------------------


func _test_segment_composition() -> void:
	var island := Island.new()
	island.measure_text = fake_measure
	island.now_clock = func(): return {"hour": 9, "minute": 5, "weekday": 1}
	root.add_child(island)
	await process_frame
	check(island.metric_ids.size() == 1, "one metric is on by default")
	check(island.metric_visible("network"), "network is visible by default")
	check(not island.metric_visible("fps"), "fps stays off until the user ticks it")
	check(island.show_info, "the primary segment is visible by default")

	# A configured order is the display order.
	island.set_metrics(["network", "fps"])
	check(island.metric_visible("network") and island.metric_visible("fps"),
		"set_metrics applies the new list")

	var changes: Array = []
	island.metrics_changed.connect(func(value: Array): changes.append(value))
	island.set_metric_visible("fps", false)
	check(changes.size() == 1, "a metric switch is announced once")
	check(changes[0] == ["network"],
		"the announcement carries the ordered list, got %s" % [changes])
	check(island.metric_visible("network") and not island.metric_visible("fps"),
		"turning one metric off keeps the rest")

	# "time" stays usable through the older segment API.
	island.set_segment_visible("time", false)
	check(not island.show_info, "the primary segment can be switched off")
	island.set_segment_visible("time", true)
	check(island.show_info, "and back on")
	check(island.segment_visible("network"), "segment_visible reads the metric set")
	check(not island.segment_visible("fps"), "segment_visible reads a metric that is off")
	island.free()


## The five segment states: ok, sampling, unknown, error, unsupported.
##
## The percent/unit-box split has no subject left — `PERCENT_SEGMENTS` is empty
## now that CPU is gone — so only the surviving metrics drive the states here.
func _test_segment_states() -> void:
	var island := Island.new()
	island.measure_text = fake_measure
	island.now_clock = func(): return {"hour": 9, "minute": 5, "weekday": 1}
	root.add_child(island)
	await process_frame
	island.set_metrics(["network", "fps"])

	# No status at all: every metric renders the placeholder, never a zero.
	island.apply_status({})
	var segments := island.compose_segments()
	for segment in segments:
		if String(segment.get("kind", "")) != "metric":
			continue
		check(String(segment.get("text", "")) == "--",
			"an empty status renders -- for %s" % segment.get("id"))

	# A full status: only `ok` carries a reading.
	var payload := {
		"sampled_at": 1234.0,
		"metrics": ["network", "fps"],
		"segments": {
			"network": {"id": "network", "state": "ok",
				"text": "↓   1K ↑ 342K  23ms", "max_text": "↓1023M ↑1023M 999ms",
				"label": "", "severity": "", "value": [1024, 350000]},
			"fps": {"id": "fps", "state": "unsupported", "text": "--", "max_text": "9999+",
				"label": "FPS", "severity": "", "value": null},
		},
	}
	island.apply_status(payload)
	check(island.status.get("sampled_at") == 1234.0, "the last status document is kept")
	var net := _find_segment(island, "network")
	check(String(net.get("text", "")).begins_with("↓"),
		"network renders its slot string, got %s" % net.get("text"))

	# An `unsupported` segment takes no space at all — even one the user ticked.
	for segment in island.compose_segments():
		check(String(segment.get("id", "")) != "fps",
			"an unsupported segment is not composed at all")

	# Every non-ok state renders the same placeholder.
	for state in ["sampling", "unknown", "error"]:
		island.apply_status({"segments": {"network": {"id": "network", "state": state,
			"text": "↓   1K ↑ 342K  23ms", "max_text": "↓1023M ↑1023M 999ms",
			"label": ""}}})
		var entry := _find_segment(island, "network")
		check(String(entry.get("text", "")) == "--",
			"state %s renders --, not its text" % state)
		check(not String(entry.get("text", "")).contains("0"),
			"state %s never looks like an idle machine" % state)
	island.free()


func _find_segment(island: Object, id: String) -> Dictionary:
	for segment in island.compose_segments():
		if String(segment.get("id", "")) == id:
			return segment
	return {}


# -- width ----------------------------------------------------------------


func _test_width_discipline() -> void:
	var island := Island.new()
	island.measure_text = fake_measure
	island.now_clock = func(): return {"hour": 9, "minute": 5, "weekday": 1}
	root.add_child(island)
	await process_frame

	# A reading growing inside its declared sample must not resize the capsule.
	# fps is configured but has no reading yet, so it renders the placeholder —
	# the same declared box in both samples.
	island.set_metrics(["network", "fps"])
	island.apply_status({"segments": {
		"network": {"id": "network", "state": "ok", "text": "↓1K ↑342K 23ms",
			"max_text": "↓1023M ↑1023M 999ms", "label": ""},
	}})
	var narrow := island.size.x
	island.apply_status({"segments": {
		"network": {"id": "network", "state": "ok", "text": "↓1023M ↑1023M 999ms",
			"max_text": "↓1023M ↑1023M 999ms", "label": ""},
	}})
	check(island.size.x == narrow,
		"a reading inside its sample does not resize the capsule (%d -> %d)"
		% [narrow, island.size.x])
	island.free()


## The window must be at least as wide as the layout it holds.
##
## On a real 2560 px screen the capsule came out 496 px wide while the row inside
## it needed 504: the tail of the GPU segment was drawn past the window's right
## edge and never appeared. The plan is arithmetic on the declared samples; the
## panel's minimum width is what the real font needs, and the two disagreed by
## exactly the amount that got clipped.
##
## Measured with the real theme font, because the fake one is a fixed-point table
## and would agree with the arithmetic by construction.
func _test_window_fits_its_content() -> void:
	var island := Island.new()
	var real_measure := func(text: String, font_size: int) -> float:
		return ThemeDB.fallback_font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT,
			-1, font_size).x
	island.measure_text = real_measure
	island.now_clock = func(): return {"hour": 16, "minute": 23, "weekday": 5}
	root.add_child(island)
	await process_frame
	island.open(Rect2i(0, 0, 2560, 1440))
	# The metrics the real capsule can show now: the network reading at its
	# declared worst case, and fps as the service actually ships it — configured,
	# unsupported, dropped from the row.
	island.set_metrics(["network", "fps"])
	island.apply_status({
		"sampled_at": Time.get_unix_time_from_system(),
		"metrics": ["network", "fps"],
		"segments": {
			"network": {"state": "ok", "text": "↓1023M ↑1023M 999ms",
				"max_text": "↓1023M ↑1023M 999ms", "latency": 0},
			"fps": {"state": "unsupported", "text": "--", "max_text": "9999+",
				"reason": "隐私红线不允许读取前台程序身份"},
		},
	})
	await process_frame
	check(island.panel != null, "the capsule builds its panel")
	var needed: float = island.panel.get_combined_minimum_size().x
	check(float(island.size.x) + 0.5 >= needed,
		"the window (%d px) covers the layout it holds (%.1f px)"
			% [island.size.x, needed])
	# Every segment the plan kept must also be inside the window's right edge.
	# A segment list that "fits" while its nodes stick out is the same defect
	# wearing a different coat.
	var right := 0.0
	for child in island.row.get_children():
		var control: Control = child
		if not control.visible:
			continue
		right = maxf(right, control.position.x + control.size.x)
	check(right <= float(island.size.x) + 0.5,
		"the row's rightmost edge (%.1f) stays inside the window (%d)"
			% [right, island.size.x])
	island.free()


## A free capsule that keeps receiving samples must not move on its own.
##
## The gap between two segments was built 19 + 1 + 19 = 39 px wide while
## `row_width` counted the 19 px slot, so every render shrank the window to the
## plan and then grew it to the panel's real minimum. Only the shrink re-anchored,
## so in the right third of the screen each status sample walked the capsule 40 px
## further right — once a second, with nothing clicked — until the edge clamped it.
## Both halves are asserted here: the layout needs exactly what the plan says, and
## a sequence of samples leaves the window where the user put it.
func _test_samples_do_not_walk_a_free_capsule() -> void:
	var island := Island.new()
	var real_measure := func(text: String, font_size: int) -> float:
		return ThemeDB.fallback_font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT,
			-1, font_size).x
	island.measure_text = real_measure
	island.now_clock = func(): return {"hour": 16, "minute": 23, "weekday": 5}
	root.add_child(island)
	await process_frame
	island.open(Rect2i(0, 0, 2560, 1392))
	island.set_metrics(["network"])
	var sample := func(text: String) -> Dictionary:
		return {"segments": {"network": {"id": "network", "state": "ok",
			"text": text, "max_text": "↓1023M ↑1023M 999ms", "label": ""}}}
	island.apply_status(sample.call("↓1K ↑342K 23ms"))
	await process_frame
	var start_position := island.position
	var start_width := island.size.x
	# The layout must need no more than the plan says, or `_fit_width` has to grow
	# the window after anchoring and the two widths can drift apart again.
	var planned: Dictionary = Island.plan_row(island.compose_segments(), 2000,
		real_measure)
	check(island.panel.get_combined_minimum_size().x
			<= float(planned["width"]) + 0.5,
		"the row needs no more than its plan (%d px of %d)"
			% [island.size.x, planned["width"]])
	for index in 12:
		island.apply_status(sample.call("↓%dK ↑%dB %dms" % [index + 1, index * 7, index]))
		await process_frame
	check(island.position == start_position,
		"samples alone do not move a free capsule (started %s, now %s)"
			% [start_position, island.position])
	check(island.size.x == start_width,
		"samples alone do not resize a free capsule (%d -> %d)"
			% [start_width, island.size.x])
	# A plan narrower than the layout must still be resolved in one step. The
	# window ends at the panel's width and x is anchored exactly once for that
	# width; shrinking to the estimate first and growing afterwards — with only
	# the shrink anchored — is the same walk wearing a different coat.
	var panel_min := int(island.panel.get_combined_minimum_size().x)
	var before_position := island.position
	var before_width := island.size.x
	island._fit_width({"width": 100})
	check(island.size.x == panel_min,
		"a too-narrow plan ends at the layout's width (%d, panel %d)"
			% [island.size.x, panel_min])
	var expected := Island.anchored_x(before_position.x, before_width, panel_min, 0, 2560)
	check(island.position.x == expected,
		"a two-width plan anchors once (%d, expected %d)"
			% [island.position.x, expected])
	island.free()


func _test_shrink_pipeline() -> void:
	# The primary segment plus the two metrics, measured with the fake font.
	var metrics: Array = []
	for id in ["network", "fps"]:
		metrics.append({"id": id, "kind": "metric", "label": Island.LABELS[id],
			"text": "--", "max_text": Island.MAX_TEXT[id], "unit": "",
			"state": "ok", "severity": "", "elide_px": 0})
	var primary := {"id": "primary", "kind": "primary", "label": "", "text": "09:05",
		"max_text": "88:88", "unit": "", "state": "ok", "severity": "", "elide_px": 0}
	var segments: Array = [primary] + metrics

	var wide := Island.plan_row(segments, 2000, fake_measure)
	check(wide["folded"].is_empty(), "a wide screen folds nothing")
	check(wide["visible"].size() == 3, "a wide screen keeps every segment")
	check(wide["width"] <= 2000, "the plan records its own width")

	var unknown := Island.plan_row(segments, 0, fake_measure)
	check(unknown["folded"].is_empty(), "an unknown screen width folds nothing")

	# A narrow screen folds from the tail: fps first, then network.
	var narrow := Island.plan_row(segments, 200, fake_measure)
	check(not narrow["folded"].is_empty(), "a narrow screen folds something")
	check(narrow["folded"][0] == "fps",
		"the tail folds first, got %s" % [narrow["folded"]])
	check(narrow["visible"].has("primary"), "the primary segment is never folded")
	var tighter := Island.plan_row(segments, 120, fake_measure)
	check(tighter["folded"].size() >= narrow["folded"].size(),
		"a tighter screen never folds less")

	# The chip's own width is counted, so a folded row is honestly measured.
	check(Island.chip_width(1, fake_measure) >= Island.CHIP_MIN_WIDTH,
		"a chip is at least its declared minimum")
	check(Island.chip_width(1, fake_measure) == Island.CHIP_MIN_WIDTH,
		"a one-digit count fits inside the minimum, got %d"
		% Island.chip_width(1, fake_measure))
	check(Island.chip_width(99, fake_measure) > Island.chip_width(1, fake_measure),
		"more digits widen the chip past the minimum")
	check(Island.chip_width(999, fake_measure) > Island.chip_width(99, fake_measure),
		"three digits are wider still")

	# Severity: error folded segments contribute the critical level.
	var alerted: Array = [
		{"id": "network", "kind": "metric", "label": "", "text": "--",
			"max_text": "↓1023M ↑1023M 999ms",
			"unit": "", "state": "ok", "severity": "crit", "elide_px": 0},
		{"id": "fps", "kind": "metric", "label": "FPS", "text": "--", "max_text": "9999+",
			"unit": "", "state": "ok", "severity": "", "elide_px": 0},
	]
	check(Island.highest_severity(alerted) == "crit", "crit outranks everything")
	check(Island.highest_severity([alerted[1]]) == "", "no alert stays empty")

	# Only the custom primary text may be elided.
	var custom := {"id": "primary", "kind": "primary", "label": "",
		"text": "一段很长的自定义文本", "max_text": "一段很长的自定义文本", "unit": "",
		"state": "ok", "severity": "", "elide_px": Island.PRIMARY_ELIDE_PX}
	var timed := {"id": "primary", "kind": "primary", "label": "", "text": "09:05",
		"max_text": "88:88", "unit": "", "state": "ok", "severity": "", "elide_px": 0}
	check(Island.plan_row([custom], 40, fake_measure)["elide_primary"],
		"the custom primary text can be elided as a last resort")
	check(not Island.plan_row([timed], 40, fake_measure)["elide_primary"],
		"the clock is never elided")
	check(Island.elide_to_width("abcdef", 100, fake_measure) == "abcdef",
		"text that fits is left alone")
	var cut := Island.elide_to_width("abcdefghij", 40, fake_measure)
	check(cut.ends_with("…"), "text that does not fit ends with an ellipsis, got %s" % cut)
	check(cut.length() < 10, "the elided text is shorter than the original")


func _test_anchored_x() -> void:
	# Left third: the left edge is fixed.
	check(Island.anchored_x(100, 120, 200, 0, 1920) == 100,
		"a capsule in the left third keeps its left edge")
	# Right third: the right edge is fixed, so the window grows leftwards.
	check(Island.anchored_x(1700, 120, 200, 0, 1920) == 1620,
		"a capsule in the right third keeps its right edge, got %d"
		% Island.anchored_x(1700, 120, 200, 0, 1920))
	# Middle third: the centre is fixed.
	check(Island.anchored_x(900, 120, 200, 0, 1920) == 860,
		"a capsule in the middle keeps its centre")
	# No screen information: unchanged.
	check(Island.anchored_x(900, 120, 200, 0, 0) == 900,
		"an unknown screen leaves the position alone")


# -- dock -----------------------------------------------------------------


func _test_dock_edges() -> void:
	var work := Rect2i(0, 0, 1920, 1040)
	var rect := Rect2i(900, 10, 200, 44)
	check(Island.dock_edge_for(rect, work) == "top",
		"a rect ten pixels from the top docks to the top")
	var near_bottom := Rect2i(900, 1040 - 44 - 10, 200, 44)
	check(Island.dock_edge_for(near_bottom, work) == "bottom",
		"a rect ten pixels from the bottom docks to the bottom")
	var near_left := Rect2i(10, 500, 200, 44)
	check(Island.dock_edge_for(near_left, work) == "left",
		"a rect ten pixels from the left docks left")
	var near_right := Rect2i(1920 - 200 - 10, 500, 200, 44)
	check(Island.dock_edge_for(near_right, work) == "right",
		"a rect ten pixels from the right docks right")
	var centre := Rect2i(860, 500, 200, 44)
	check(Island.dock_edge_for(centre, work) == "none",
		"a rect in the middle docks nowhere")
	# Exactly at the threshold docks; one pixel past it does not.
	var at_limit := Rect2i(900, Island.DOCK_THRESHOLD, 200, 44)
	check(Island.dock_edge_for(at_limit, work) == "top",
		"a rect exactly at the threshold docks")
	var past_limit := Rect2i(900, Island.DOCK_THRESHOLD + 1, 200, 44)
	check(Island.dock_edge_for(past_limit, work) == "none",
		"a rect past the threshold does not dock")
	check(Island.dock_edge_for(centre, Rect2i()) == "none",
		"an unknown work area docks nowhere")

	# Strip geometry.
	var top_strip := Island.strip_rect_for(rect, "top", work)
	check(top_strip.position.y == 0 and top_strip.size.y == Island.STRIP_THICKNESS,
		"a top dock collapses to a strip on the top edge, got %s" % [top_strip])
	# All four edges collapse to the same short strip. A top dock used to keep
	# the capsule's full width, which on a wide capsule was a bar across the
	# desktop rather than a docked island — and it was inconsistent with the
	# left/right edges, which already used STRIP_LENGTH.
	check(top_strip.size.x == Island.STRIP_LENGTH,
		"the top strip takes the same short length as the side ones, got %d" % top_strip.size.x)
	check(top_strip.position.x == rect.position.x + int(rect.size.x / 2.0)
		- int(Island.STRIP_LENGTH / 2.0),
		"the top strip is centred on the capsule it came from, got %d" % top_strip.position.x)
	var bottom_strip := Island.strip_rect_for(near_bottom, "bottom", work)
	check(bottom_strip.position.y + bottom_strip.size.y == 1040,
		"a bottom strip sits against the bottom edge")
	check(bottom_strip.size.x == Island.STRIP_LENGTH,
		"the bottom strip is short too, got %d" % bottom_strip.size.x)
	var left_strip := Island.strip_rect_for(near_left, "left", work)
	check(left_strip.size.x == Island.STRIP_THICKNESS and left_strip.position.x == 0,
		"a left dock collapses to a vertical strip")
	check(left_strip.size.y == Island.STRIP_LENGTH, "the vertical strip has its length")
	# A strip must never run off the work area: a capsule centred so close to a
	# corner that half the strip would hang outside gets pushed back in.
	var corner := Rect2i(0, 0, 20, 44)
	var corner_strip := Island.strip_rect_for(corner, "top", work)
	check(corner_strip.position.x == 0,
		"a capsule at the left edge clamps its strip inside the screen, got %d"
			% corner_strip.position.x)
	check(corner_strip.position.x + corner_strip.size.x <= work.size.x,
		"the clamped strip stays inside the work area, got %s" % [corner_strip])
	check(Island.strip_rect_for(centre, "none", work) == centre,
		"an undocked rect is unchanged")

	# The capsule slides back out at the same place it docked.
	var capsule := Vector2i(300, Island.CAPSULE_HEIGHT + Island.CAPSULE_INSET * 2)
	var slid := Island.docked_capsule_rect_for(left_strip, "left", work, capsule)
	check(slid.position.x == 0, "a left-docked capsule slides out at the left edge")
	check(slid.size == capsule, "the slide-out restores the capsule's size")
	check(absf(float(slid.position.y + slid.size.y / 2.0)
		- float(left_strip.position.y + left_strip.size.y / 2.0)) <= 1.0,
		"the slide-out is vertically centred on the strip")
	var slid_bottom := Island.docked_capsule_rect_for(bottom_strip, "bottom", work, capsule)
	check(slid_bottom.position.y + slid_bottom.size.y == 1040,
		"a bottom-docked capsule slides out above the bottom edge")


func _test_dock_enter_and_slide_out() -> void:
	var island := Island.new()
	island.measure_text = fake_measure
	island.now_clock = func(): return {"hour": 9, "minute": 5, "weekday": 1}
	root.add_child(island)
	await process_frame
	var work := Rect2i(0, 0, 1920, 1040)
	island.open(work)
	await process_frame

	island._enter_dock("top", work)
	check(island.is_docked(), "entering a dock marks the island docked")
	check(island.size.y == Island.STRIP_THICKNESS,
		"a docked capsule is a strip, got height %d" % island.size.y)
	check(island.position.y == work.position.y, "the strip sits on the docked edge")
	island._slide_out()
	check(island.size.y == Island.CAPSULE_HEIGHT + Island.CAPSULE_INSET * 2,
		"sliding out restores the capsule height")
	check(String(island.dock_edge) == "top", "the dock edge is remembered")
	island.free()


## A slid-out strip must fold back on its own once the pointer leaves.
##
## The event that used to be relied on (`mouse_exited`) fires on the capsule, and
## by then the capsule has moved away from where the pointer is — so no second
## event ever arrives and the peek stayed open forever. The fold is therefore
## driven by `_process`, and this test pins that.
func _test_dock_back_after_pointer_leaves() -> void:
	var island := Island.new()
	island.measure_text = fake_measure
	island.now_clock = func(): return {"hour": 9, "minute": 5, "weekday": 1}
	root.add_child(island)
	await process_frame
	var work := Rect2i(0, 0, 1920, 1040)
	island.open(work)
	await process_frame

	island._enter_dock("top", work)
	var strip := island._strip_rect
	check(strip.size.y == Island.STRIP_THICKNESS,
		"entering a dock records the strip rect, got %s" % [strip])

	# Hovering the strip slides the capsule out and arms the peek.
	island._hover_peek = true
	island._slide_out()
	check(island.size.y == Island.CAPSULE_HEIGHT + Island.CAPSULE_INSET * 2,
		"the slid-out capsule is full height again")
	check(island._strip_rect == strip,
		"the slide-out keeps the strip's true rect for the hover test")

	# The hover zone is a predicate over both rects: headless has no pointer, so
	# the real predicate answers false, which is what the fold path needs.
	check(not island._cursor_in_hover_zone(),
		"with no pointer over either rect the hover zone is empty")
	# With no pointer in either rect, the first `_process` arms the deadline.
	island._dock_back_due = 0
	island._process(0.016)
	check(island._dock_back_due > 0,
		"a pending peek arms its fold deadline")
	check(island._hover_peek, "the peek is still open while the deadline runs")

	# Jumping past the deadline folds the capsule back into the strip.
	island._dock_back_due = Time.get_ticks_msec() - 1
	island._process(0.016)
	check(not island._hover_peek, "the peek closes once the deadline passes")
	check(island.size.y == Island.STRIP_THICKNESS,
		"the closed peek is a strip again, got %d" % island.size.y)
	check(island.position == strip.position, "the strip returns to its own place")
	island.free()


## A docked strip must survive incoming samples.
##
## `apply_status` runs once a second and calls `_render`, which used to re-apply
## the capsule size unconditionally — the 16 px strip popped back to a 44 px
## capsule every second, so docking never held. The strip's size belongs to the
## dock, not to the row.
func _test_docked_strip_survives_samples() -> void:
	var island := Island.new()
	island.measure_text = fake_measure
	island.now_clock = func(): return {"hour": 9, "minute": 5, "weekday": 1}
	root.add_child(island)
	await process_frame
	var work := Rect2i(0, 0, 1920, 1040)
	island.open(work)
	await process_frame
	island._enter_dock("top", work)
	var docked_size := island.size
	check(docked_size.y == Island.STRIP_THICKNESS,
		"entering a dock makes a strip, got height %d" % docked_size.y)

	# Two samples in a row: neither may resize the strip.
	island.apply_status({"segments": {"network": {"id": "network", "state": "ok",
		"text": "↓1K ↑342K 23ms", "max_text": "↓1023M ↑1023M 999ms", "label": ""}}})
	check(island.size == docked_size,
		"a sample does not resize the docked strip (%s -> %s)" % [docked_size, island.size])
	island.apply_status({"segments": {"network": {"id": "network", "state": "ok",
		"text": "↓1023M ↑1023M 999ms", "max_text": "↓1023M ↑1023M 999ms", "label": ""}}})
	check(island.size == docked_size, "a second sample keeps the strip's size")
	check(island.is_docked(), "the capsule is still docked after samples")

	# Sliding out builds the row that was never built while docked.
	island._slide_out()
	check(island.size.y == Island.CAPSULE_HEIGHT + Island.CAPSULE_INSET * 2,
		"the slid-out capsule is full height, got %d" % island.size.y)
	check(island.row.get_child_count() > 0,
		"the slide-out builds the row the strip never drew")
	check(island.is_docked(), "sliding out keeps the dock state")
	island.free()


## A docked strip draws the accent line and one hairline per folded segment.
##
## The strip is the whole window when docked, and it used to be an empty slab:
## the accent line says "the island is here", and the fold hairlines say how
## much is waiting in the card. Every rect comes from `_strip_rect`, so the same
## rules hold on all four edges and the geometry is asserted on each of them.
func _test_strip_art() -> void:
	var horizontal := Rect2i(100, 0, 200, Island.STRIP_THICKNESS)
	var vertical := Rect2i(0, 400, Island.STRIP_THICKNESS, Island.STRIP_LENGTH)

	# Top: the accent line hugs the inner (desktop-facing) bottom edge.
	var top := Island.strip_art_rects(horizontal, "top", 0)
	var top_line: Rect2i = top["line"]
	check(top_line.end.y == horizontal.size.y,
		"a top strip paints its accent line at the inner edge, got %s" % top_line)
	check(top_line.size.y == Island.STRIP_LINE_PX,
		"the resting accent line is 1 px, got %d" % top_line.size.y)
	check(top_line.position.x == Island.STRIP_LINE_INSET
		and top_line.end.x == horizontal.size.x - Island.STRIP_LINE_INSET,
		"the line is inset from both caps, got %s" % top_line)
	check((top["ticks"] as Array).is_empty(), "a strip with nothing folded draws no hairlines")

	# Bottom: the line moves to the inner top edge, the mirror of the top dock.
	var bottom_line: Rect2i = Island.strip_art_rects(horizontal, "bottom", 0)["line"]
	check(bottom_line.position.y == 0, "a bottom strip paints its line at the top, got %s"
		% bottom_line)
	var left_line: Rect2i = Island.strip_art_rects(vertical, "left", 0)["line"]
	check(left_line.position.x + left_line.size.x == vertical.size.x,
		"a left strip paints its line at the inner right edge, got %s" % left_line)
	var right_line: Rect2i = Island.strip_art_rects(vertical, "right", 0)["line"]
	check(right_line.position.x == 0, "a right strip paints its line at the left, got %s"
		% right_line)
	check(vertical.size.x == Island.STRIP_THICKNESS, "the strip stays 16 px thick")

	# Hover: the same line, heavier and opaque.
	var hovered: Rect2i = Island.strip_art_rects(horizontal, "top", 0, true)["line"]
	check(hovered.size.y == Island.STRIP_LINE_HOVER_PX,
		"hovering thickens the line to 2 px, got %d" % hovered.size.y)
	check(hovered.size.y > top_line.size.y, "the hovered line is visibly heavier")

	# One hairline per folded segment.
	for count in [1, 2, 3]:
		var ticks: Array = Island.strip_art_rects(horizontal, "top", count)["ticks"]
		check(ticks.size() == count,
			"%d folded segments draw %d hairlines, got %d" % [count, count, ticks.size()])
		for tick in ticks:
			check((tick as Rect2i).position.y == Island.STRIP_DIVIDER_INSET
				and (tick as Rect2i).end.y == horizontal.size.y - Island.STRIP_DIVIDER_INSET,
				"a hairline is inset inside the strip, got %s" % tick)
			check((tick as Rect2i).position.x > top_line.position.x
				and (tick as Rect2i).position.x < top_line.end.x,
				"a hairline stays inside the line's span, got %s" % tick)
	# On a vertical strip the hairlines are horizontal bars.
	var side_ticks: Array = Island.strip_art_rects(vertical, "left", 2)["ticks"]
	check(side_ticks.size() == 2, "a vertical strip draws its hairlines too")
	check((side_ticks[0] as Rect2i).size.y == Island.STRIP_DIVIDER_PX
		and (side_ticks[0] as Rect2i).size.x == vertical.size.x - Island.STRIP_DIVIDER_INSET * 2,
		"a vertical strip's hairline spans its thickness, got %s" % side_ticks[0])

	# Live nodes: a docked island shows the line in the live accent colour.
	var island := Island.new()
	island.measure_text = fake_measure
	island.now_clock = func(): return {"hour": 9, "minute": 5, "weekday": 1}
	island.accent = "green"
	root.add_child(island)
	await process_frame
	var work := Rect2i(0, 0, 1920, 1040)
	island.open(work)
	await process_frame
	island._enter_dock("left", work)
	check(island.size.x == Island.STRIP_THICKNESS,
		"the docked window is still 16 px thick, got %d" % island.size.x)
	check(island._strip_art.visible, "the strip's artwork is shown while docked")
	check(island._strip_line.visible, "the accent line is shown while docked")
	var accent := island.accent_color()
	check(island._strip_line.color.r == accent.r and island._strip_line.color.g == accent.g
		and island._strip_line.color.b == accent.b,
		"the line uses the current accent swatch, got %s" % island._strip_line.color)
	check(is_equal_approx(island._strip_line.color.a, Island.STRIP_LINE_REST_ALPHA),
		"the resting line is dimmed, got %f" % island._strip_line.color.a)
	check(island._strip_line.size.x == Island.STRIP_LINE_PX,
		"a left strip's line is 1 px wide at rest, got %d" % island._strip_line.size.x)
	check(island.panel.offset_top == 0 and island.panel.offset_bottom == 0,
		"the docked slab fills the 16 px strip instead of leaving a 4 px sliver")

	# Hover: same geometry, full alpha and 2 px.
	island._strip_hover = true
	island._update_strip_art()
	check(island._strip_line.size.x == Island.STRIP_LINE_HOVER_PX,
		"a hovered strip's line thickens to 2 px, got %d" % island._strip_line.size.x)
	check(island._strip_line.color.a == 1.0,
		"a hovered strip's line is at full strength, got %f" % island._strip_line.color.a)

	# The fold count follows `_folded_ids`: two folded metrics, two hairlines.
	island._folded_ids = ["network", "fps"]
	island._strip_hover = false
	island._update_strip_art()
	check(island._strip_ticks.size() == 2,
		"two folded metrics draw two hairlines, got %d" % island._strip_ticks.size())
	for tick in island._strip_ticks:
		check((tick as ColorRect).color == island.theme_palette()["divider"],
			"a hairline uses the style's divider tone")

	# A slide-out hides the strip artwork and restores the capsule's inset.
	island._slide_out()
	check(not island._strip_art.visible, "the slide-out hides the strip artwork")
	check(island.panel.offset_top == Island.CAPSULE_INSET
		and island.panel.offset_bottom == -Island.CAPSULE_INSET,
		"the capsule gets its inset back after the slide-out")
	island.free()


## The pointer entering the strip must light it for a beat before the hand-over.
##
## Entering used to call `_slide_out` in the same frame as the repaint, and the
## slide-out hides `_strip_art`: the bright line and the 2 px width were written
## to the nodes and never drawn. The beat is what makes the hover visible.
func _test_strip_hover_is_visible() -> void:
	var island := Island.new()
	island.measure_text = fake_measure
	island.now_clock = func(): return {"hour": 9, "minute": 5, "weekday": 1}
	root.add_child(island)
	await process_frame
	var work := Rect2i(0, 0, 1920, 1040)
	island.open(work)
	await process_frame
	island._enter_dock("top", work)
	await process_frame
	check(island._strip_art.visible, "the docked strip starts visible")
	# Inject the pointer into the strip: headless has no real mouse, so without
	# this the hover zone would read as outside and the hand-over could never be
	# told apart from a broken one.
	island.hover_cursor = func(): return island._strip_rect.position + Vector2i(2, 2)
	check(island._cursor_in_hover_zone(),
		"the injected pointer is inside the strip's hover zone")
	check(island._strip_line.size.y == Island.STRIP_LINE_PX,
		"a top strip's line is 1 px thick at rest, got %d" % island._strip_line.size.y)

	# The pointer enters. The strip must light up and stay lit — the hand-over is
	# scheduled, not immediate, so the artwork is still on screen this frame.
	island._on_mouse_entered()
	check(island._strip_hover, "entering the strip marks it hovered")
	check(island._strip_art.visible,
		"the strip is still drawn right after the pointer enters")
	check(island._strip_line.size.y == Island.STRIP_LINE_HOVER_PX,
		"a hovered strip's line thickens to 2 px, got %d" % island._strip_line.size.y)
	check(island._strip_line.color.a == 1.0,
		"a hovered strip's line is at full strength, got %f" % island._strip_line.color.a)
	check(not island._hover_peek,
		"the hand-over waits for its beat instead of opening the capsule immediately")
	check(island._strip_lit_due > 0, "the hand-over is scheduled")

	# Force the beat to elapse; the pointer is still inside, so the capsule opens.
	island._strip_lit_due = 1
	island._process(0.0)
	check(island._hover_peek, "the capsule opens once the beat has passed")
	check(not island._strip_art.visible, "the hand-over hides the strip artwork")

	# Folding back rests the line again: a docked strip must never come back lit.
	island._dock_back()
	check(not island._strip_hover, "folding back clears the hovered state")
	check(island._strip_line.color.a == Island.STRIP_LINE_REST_ALPHA
		or island._strip_line.color.a < 1.0,
		"the folded-back line is dimmed again")
	island.free()


## A reading that changes the fold set must redraw the strip's hairlines.
##
## While docked the row is not rebuilt, so `_folded_ids` used to keep whatever
## the last visible row had folded: shrink the window and the strip kept drawing
## the old count. The plan is now computed on every docked render without
## building nodes.
func _test_docked_strip_follows_the_fold_set() -> void:
	var island := Island.new()
	island.measure_text = fake_measure
	island.now_clock = func(): return {"hour": 9, "minute": 5, "weekday": 1}
	root.add_child(island)
	await process_frame
	var work := Rect2i(0, 0, 1920, 1040)
	island.open(work)
	await process_frame
	island._enter_dock("top", work)
	await process_frame
	# A wide work area fits everything, so nothing is folded.
	check(island._folded_ids.is_empty(),
		"a wide strip folds nothing, got %s" % str(island._folded_ids))
	check(island._strip_ticks.is_empty(), "no fold means no hairlines")

	# Narrow the available width while docked: the same readings now have to
	# fold, and the strip's hairline count must follow.
	island.size = Vector2i(Island.MIN_WIDTH, island.size.y)
	island.open(Rect2i(0, 0, Island.MIN_WIDTH + 8, 1040))
	island._enter_dock("top", Rect2i(0, 0, Island.MIN_WIDTH + 8, 1040))
	island._render()
	check(not island._folded_ids.is_empty(),
		"a narrow strip folds some metrics, got %s" % str(island._folded_ids))
	check(island._strip_ticks.size() == island._folded_ids.size(),
		"the strip draws one hairline per folded metric, got %d for %d"
			% [island._strip_ticks.size(), island._folded_ids.size()])
	island.free()


## A structure change fades the new row in; a value change does not.
##
## The capsule re-renders once a second, so a fade on every render would blink
## the island every second. The structural key is the segment set and fold split;
## a sample that only changes readings keeps the key and skips the fade.
func _test_structure_fade() -> void:
	var island := Island.new()
	island.measure_text = fake_measure
	island.now_clock = func(): return {"hour": 9, "minute": 5, "weekday": 1}
	root.add_child(island)
	await process_frame
	island.apply_status(_status_for("↓1K ↑342K 23ms"))

	# Settle after the first build, then let one value-only sample through.
	await create_timer(0.2).timeout
	var fades := island._fade_count
	island.apply_status(_status_for("↓2K ↑342K 23ms"))
	check(island._fade_count == fades,
		"a value-only sample does not start a fade (%d -> %d)"
		% [fades, island._fade_count])
	check(island.row.modulate.a == 1.0,
		"a value-only sample keeps the row opaque, got %f" % island.row.modulate.a)

	# A segment added is a structure change: the new row starts transparent and
	# reaches full opacity. Ticking fps is how a user adds one now.
	island.set_metrics(["network", "fps"])
	check(island._fade_count == fades + 1,
		"adding a segment starts one fade, got %d" % island._fade_count)
	check(island.row.modulate.a == 0.0,
		"the new row starts fully transparent, got %f" % island.row.modulate.a)
	check(Island.STRUCTURE_FADE_SECONDS >= 0.12 and Island.STRUCTURE_FADE_SECONDS <= 0.2,
		"the fade is about 130 ms, got %.3f" % Island.STRUCTURE_FADE_SECONDS)
	await create_timer(0.2).timeout
	check(island.row.modulate.a == 1.0,
		"the fade ends at full opacity, got %f" % island.row.modulate.a)

	# A fold-level change (same segment set, different split) also fades: the
	# capsule is much narrower here, so the metrics move into the chip.
	fades = island._fade_count
	var wide := island.work_area
	island.work_area = Rect2i(0, 0, 260, 1040)
	island.apply_status(_status_for("↓3K ↑342K 23ms"))
	check(island._fade_count == fades + 1,
		"a fold-level change starts a fade, got %d -> %d" % [fades, island._fade_count])
	check(not island.folded_ids().is_empty(),
		"the narrow capsule folded something, got %s" % [island.folded_ids()])
	island.work_area = wide

	# Removing a segment is a structure change in the other direction, and it fades
	# exactly the same way: the "both add and remove" half of the contract.
	fades = island._fade_count
	island.set_metrics(["network"])
	check(island._fade_count == fades + 1,
		"removing a segment starts a fade, got %d -> %d" % [fades, island._fade_count])
	await create_timer(0.2).timeout
	check(island.row.modulate.a == 1.0, "the removal fade also ends opaque")
	island.free()


## A status document with a different network reading and the same segment set.
func _status_for(net_text: String) -> Dictionary:
	return {"segments": {
		"network": {"id": "network", "state": "ok", "text": net_text,
			"max_text": "↓1023M ↑1023M 999ms",
			"label": "", "severity": "", "value": [1024, 350000]},
	}}


## Event effects: a reply arriving or the tier flipping pulses the capsule once,
## and `event_effects: false` is a pure no-op.
func _test_event_effects() -> void:
	var island := Island.new()
	island.measure_text = fake_measure
	island.now_clock = func(): return {"hour": 9, "minute": 5, "weekday": 1}
	root.add_child(island)
	await process_frame

	# Both public methods exist for main.gd to call.
	check(island.has_method("notify_reply_arrived"), "the reply event is a public method")
	check(island.has_method("notify_pricing_tier_changed"),
		"the tier-switch event is a public method")

	# Each event starts exactly one pulse, and the pulse is a real scale bump.
	island.notify_reply_arrived()
	check(island._pulse_count == 1, "a reply starts one pulse, got %d" % island._pulse_count)
	island.notify_pricing_tier_changed()
	check(island._pulse_count == 2,
		"a tier switch starts its own pulse, got %d" % island._pulse_count)
	await process_frame
	check(island.panel.scale.x > 1.0 and island.panel.scale.x <= Island.EVENT_PULSE_SCALE + 0.001,
		"the pulse scales the slab up, got %s" % island.panel.scale)
	check(Island.EVENT_PULSE_SECONDS >= 0.12 and Island.EVENT_PULSE_SECONDS <= 0.16,
		"the pulse lasts 120-160 ms, got %.3f" % Island.EVENT_PULSE_SECONDS)
	await create_timer(0.25).timeout
	check(island.panel.scale == Vector2.ONE,
		"the pulse returns the slab to rest, got %s" % island.panel.scale)

	# With event effects off, both methods are pure no-ops.
	island.apply_settings({"event_effects": false})
	var pulses := island._pulse_count
	island.notify_reply_arrived()
	island.notify_pricing_tier_changed()
	await process_frame
	check(island._pulse_count == pulses,
		"event effects off starts no pulse, got %d -> %d" % [pulses, island._pulse_count])
	check(island.panel.scale == Vector2.ONE,
		"event effects off leaves the slab at rest, got %s" % island.panel.scale)
	check(island._pulse_tween == null or not island._pulse_tween.is_valid(),
		"event effects off creates no pulse tween")
	island.free()


## Turning edge docking off has to release a capsule that is already docked.
##
## The switch reading "off" while the capsule still sits as a strip is the
## setting appearing to do nothing.
func _test_edge_dock_off_releases_the_strip() -> void:
	var island := Island.new()
	island.measure_text = fake_measure
	island.now_clock = func(): return {"hour": 9, "minute": 5, "weekday": 1}
	root.add_child(island)
	await process_frame
	var work := Rect2i(0, 0, 1920, 1040)
	island.open(work)
	await process_frame
	island._enter_dock("left", work)
	check(island.is_docked(), "the capsule starts docked")

	island.apply_settings({"edge_dock": false})
	check(not island.is_docked(), "switching edge docking off releases the dock")
	check(island.size.y == Island.CAPSULE_HEIGHT + Island.CAPSULE_INSET * 2,
		"the released capsule is full height, got %d" % island.size.y)
	check(String(island.dock_edge) == "none", "the released dock edge is cleared")

	# Switching it back on does not re-dock by itself: docking is a drag result.
	island.apply_settings({"edge_dock": true})
	check(not island.is_docked(),
		"switching edge docking back on does not re-dock on its own")
	island.free()


# -- drag and click -------------------------------------------------------
func _test_drag_threshold_and_click() -> void:
	var island := Island.new()
	island.measure_text = fake_measure
	island.now_clock = func(): return {"hour": 9, "minute": 5, "weekday": 1}
	root.add_child(island)
	await process_frame
	var work := Rect2i(0, 0, 1920, 1040)
	island.open(work)
	await process_frame
	var clicks: Array = []
	island.clicked.connect(func(): clicks.append(true))

	check(not island.is_dragging(), "the island does not start in a drag")
	var origin := island.position
	island.begin_drag(origin + Vector2i(20, 20))
	check(not island.is_dragging(), "a press alone is not a drag yet")
	# A tiny movement stays a click.
	island.drag_to(origin + Vector2i(25, 23))
	check(not island.is_dragging(), "movement under the threshold stays a click")
	var settled := island.end_drag(work)
	check(settled == false, "a click is not reported as a drag")
	check(clicks.size() == 1, "a press and release under the threshold is a click")
	check(island.position == origin, "a click does not move the island")

	# Passing the threshold turns the press into a drag.
	var drags: Array = []
	island.drag_started.connect(func(): drags.append(true))
	island.begin_drag(island.position + Vector2i(20, 20))
	island.drag_to(island.position + Vector2i(20, 20) + Vector2i(Island.DRAG_THRESHOLD + 5, 0))
	check(island.is_dragging(), "passing the threshold starts a drag")
	check(drags.size() == 1,
		"a drag announces itself once so the card can close, got %d" % drags.size())
	check(island.end_drag(work), "a drag is reported as a drag")
	check(clicks.size() == 1, "a drag does not also count as a click")

	# A pointer that merely crosses the capsule must not move it. `_press_at`
	# starts at (0,0), so before the press flag existed every mouse-move compared
	# against the screen origin, cleared the threshold instantly and turned into a
	# drag — on screen the island ran away from the cursor that had just arrived.
	var before_cross := island.position
	island.drag_to(island.position + Vector2i(40, 30))
	check(not island.is_dragging(), "a move with no press held is not a drag")
	check(island.position == before_cross,
		"crossing the capsule without pressing leaves it where it was, got %s"
			% [island.position])

	# The window follows the pointer offset once the drag begins. The previous
	# drag ended at the screen edge, which docks the capsule; a grab out of a dock
	# deliberately centres the capsule on the pointer instead of preserving the
	# offset, so the plain-offset case is asserted on a capsule that is not docked.
	if island.is_docked():
		island.apply_settings({"edge_dock": false})
		await process_frame
	island.begin_drag(island.position + Vector2i(20, 20))
	island.drag_to(Vector2i(600, 700))
	check(island.position == Vector2i(580, 680),
		"the window follows the pointer offset, got %s size %s work %s"
			% [island.position, island.size, work])
	island.end_drag(work)
	check(island.position == Vector2i(580, 680),
		"an in-bounds release keeps the dropped position")
	island.free()


## The capsule must stop at the work-area edge while it is being dragged, not
## hang off the screen and jump back on release.
func _test_drag_is_clamped_to_the_work_area() -> void:
	var island := Island.new()
	island.measure_text = fake_measure
	island.now_clock = func(): return {"hour": 9, "minute": 5, "weekday": 1}
	root.add_child(island)
	await process_frame
	var work := Rect2i(0, 0, 1920, 1040)
	island.open(work)
	await process_frame

	var grab := Vector2i(20, 20)
	island.begin_drag(island.position + grab)
	# Far past the right and bottom edges, as a pointer that ran off the screen
	# would be.
	island.drag_to(Vector2i(4000, 4000))
	check(island.position.x == work.size.x - island.size.x,
		"a drag stops at the right edge, got x=%d (max %d)"
			% [island.position.x, work.size.x - island.size.x])
	check(island.position.y == work.size.y - island.size.y,
		"a drag stops at the bottom edge, got y=%d" % island.position.y)
	var dropped := island.position
	# Back inside before releasing: a release at the edge docks the capsule, which
	# is a different behaviour with its own tests. This one is about the drag.
	island.drag_to(Vector2i(900, 500))
	island.end_drag(work)
	check(island.position == Vector2i(880, 480),
		"an in-bounds release keeps the dropped position, got %s" % [island.position])

	# Coming back from the edge resumes following the pointer exactly: the grab
	# offset is never rewritten while the capsule is pinned.
	island.begin_drag(island.position + grab)
	island.drag_to(Vector2i(4000, 4000))
	check(island.position.x == work.size.x - island.size.x,
		"a second drag is clamped too, got x=%d" % island.position.x)
	island.drag_to(Vector2i(800, 600))
	check(island.position == Vector2i(780, 580),
		"a clamped drag resumes following at the same offset, got %s"
			% [island.position])
	island.end_drag(work)
	island.free()


## Docking on release is still allowed: clamping during the drag must not take it
## away, only make the drop position match what the user saw.
func _test_a_drag_to_the_edge_still_docks() -> void:
	var island := Island.new()
	island.measure_text = fake_measure
	island.now_clock = func(): return {"hour": 9, "minute": 5, "weekday": 1}
	root.add_child(island)
	await process_frame
	var work := Rect2i(0, 0, 1920, 1040)
	island.open(work)
	await process_frame
	island.begin_drag(island.position + Vector2i(20, 20))
	island.drag_to(Vector2i(4000, 4000))
	var dragged := island.position
	island.end_drag(work)
	check(dragged.x == work.size.x - island.size.x or island.is_docked(),
		"a release at the edge either docks or stays inside")
	check(island.is_docked(), "releasing at the edge docks the capsule")
	island.free()


## Grabbing a docked strip has to turn it back into a capsule before it moves:
## dragging a 16 px sliver tells the user nothing about what they are placing.
func _test_dragging_out_of_a_dock_restores_the_capsule() -> void:
	var island := Island.new()
	island.measure_text = fake_measure
	island.now_clock = func(): return {"hour": 9, "minute": 5, "weekday": 1}
	root.add_child(island)
	await process_frame
	var work := Rect2i(0, 0, 1920, 1040)
	island.open(work)
	await process_frame
	island.apply_status({})
	await process_frame
	var capsule_height := island.size.y
	check(capsule_height > Island.STRIP_THICKNESS,
		"the capsule is taller than a strip before docking, got %d" % capsule_height)

	island._enter_dock("left", work)
	check(island.size.x == Island.STRIP_THICKNESS,
		"docking makes a 16 px strip, got %d" % island.size.x)

	# Grab the strip and move far enough to start a drag.
	var grab := Vector2i(8, 8)
	island.begin_drag(island.position + grab)
	island.drag_to(island.position + grab + Vector2i(Island.DRAG_THRESHOLD + 20, 60))
	check(island.is_dragging(), "the strip drag started")
	check(island.size.y == capsule_height and island.size.x > Island.STRIP_THICKNESS,
		"the dragged capsule is its full size, got %s" % [island.size])
	check(not island.is_docked(), "dragging out of the dock leaves the dock state")
	# The pointer holds the capsule by its middle after a dock grab.
	var cursor := Vector2i(900, 500)
	island.drag_to(cursor)
	check(island.position == cursor - Vector2i(island.size.x / 2, island.size.y / 2),
		"the restored capsule centres on the pointer, got %s" % [island.position])
	check(island.size.x == Island.row_width(island._visible_segments, fake_measure),
		"the restored width is the row's own width, got %d" % island.size.x)
	island.end_drag(work)
	island.free()


## A click while the capsule is peeked out of a dock must act, not slide out
## again: the peeked capsule is an ordinary capsule on screen.
func _test_click_on_a_peeked_capsule_acts() -> void:
	var island := Island.new()
	island.measure_text = fake_measure
	island.now_clock = func(): return {"hour": 9, "minute": 5, "weekday": 1}
	root.add_child(island)
	await process_frame
	var work := Rect2i(0, 0, 1920, 1040)
	island.open(work)
	await process_frame
	island.apply_status({})
	await process_frame
	var clicks: Array = []
	island.clicked.connect(func(): clicks.append(true))

	island._enter_dock("left", work)
	check(island.is_docked(), "the island is docked before the click test")
	# A click on the resting strip only slides the capsule out.
	island.begin_drag(island.position + Vector2i(4, 4))
	island.end_drag(work)
	check(clicks.is_empty(),
		"a click on the resting strip slides out instead of acting, got %d clicks (mode=%s peek=%s)"
			% [clicks.size(), island._mode, island._hover_peek])
	check(island._hover_peek, "that click put the capsule on screen")
	# The peeked capsule has to keep its readings. `_clear_row` used to empty
	# `_visible_segments` on every render, so the slide-out measured an empty row
	# and the capsule came out at MIN_WIDTH with no metric on it.
	check(not island._visible_segments.is_empty(),
		"the sliding capsule still knows its segments")
	check(island.size.x > Island.MIN_WIDTH,
		"the peeked capsule keeps its readings, got width %d" % island.size.x)

	# The next click is a click on a capsule and must act.
	island.begin_drag(island.position + Vector2i(island.size.x / 2, island.size.y / 2))
	island.end_drag(work)
	check(clicks.size() == 1,
		"a click on the peeked capsule acts once, got %d (mode=%s peek=%s docked=%s)"
			% [clicks.size(), island._mode, island._hover_peek, island.is_docked()])
	island.free()


func _test_drag_persistence() -> void:
	var island := Island.new()
	island.measure_text = fake_measure
	island.now_clock = func(): return {"hour": 9, "minute": 5, "weekday": 1}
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

	# A drop outside the work area is pulled back inside.
	island.begin_drag(island.position + Vector2i(20, 20))
	island.drag_to(Vector2i(-500, -100))
	island.end_drag(work)
	check(island.position == Vector2i(0, 0),
		"a release clamps the island back into the work area, got %s" % [island.position])

	island.begin_drag(island.position + Vector2i(10, 10))
	island.drag_to(Vector2i(600, 700))
	island.end_drag(work)
	check(settled.size() >= 1, "a settled drag is announced, got %s" % [settled])
	check(island._save_due > 0, "a settled drag queues a deferred save")
	check(island.write_config(work), "the island writes its own config")
	var raw := FileAccess.get_file_as_string(island.config_path)
	var parsed: Variant = JSON.parse_string(raw)
	check(parsed is Dictionary, "the config is valid JSON, got %s" % raw)
	check(parsed.get("placement") is Dictionary, "the config carries a placement")
	check(parsed.has("dock_edge"), "the config carries the dock edge")
	check(is_equal_approx(float(parsed.placement.get("x", -1)),
		float(island.position.x) / float(work.size.x)),
		"the saved x is the normalized position")
	island.free()
	DirAccess.remove_absolute(island_path)
	DirAccess.remove_absolute(directory)


func _test_config_round_trip() -> void:
	var island := Island.new()
	island.measure_text = fake_measure
	island.now_clock = func(): return {"hour": 9, "minute": 5, "weekday": 1}
	var directory := ProjectSettings.globalize_path("res://../build/test-island-cfg-%d" % OS.get_process_id())
	DirAccess.make_dir_recursive_absolute(directory)
	var island_path := directory.path_join("island.json")
	island.config_path = island_path
	root.add_child(island)
	await process_frame
	var work := Rect2i(0, 0, 1920, 1040)
	island.open(work)
	await process_frame
	# Dock the island, persist, then reopen: the dock must come back.
	island._enter_dock("left", work)
	island.write_config(work)
	island.free()

	var reopened := Island.new()
	reopened.measure_text = fake_measure
	reopened.now_clock = func(): return {"hour": 9, "minute": 5, "weekday": 1}
	reopened.config_path = island_path
	root.add_child(reopened)
	await process_frame
	reopened.open(work)
	await process_frame
	check(String(reopened.dock_edge) == "left", "a saved dock edge comes back")
	check(reopened.is_docked(), "a saved dock edge docks the capsule on open")
	check(reopened.size.x == Island.STRIP_THICKNESS, "the reopened capsule is a strip")
	reopened.free()

	# A broken file must not stop the island from appearing.
	var file := FileAccess.open(island_path, FileAccess.WRITE)
	file.store_string("{ not json")
	file.close()
	var broken := Island.new()
	broken.measure_text = fake_measure
	broken.config_path = island_path
	root.add_child(broken)
	await process_frame
	broken.open(work)
	check(broken.visible, "a broken config still shows the island")
	check(String(broken.dock_edge) == "none", "a broken config leaves the default dock")
	broken.free()
	DirAccess.remove_absolute(island_path)
	DirAccess.remove_absolute(directory)


# -- settings -------------------------------------------------------------


func _test_settings_group() -> void:
	var island := Island.new()
	island.measure_text = fake_measure
	island.now_clock = func(): return {"hour": 9, "minute": 5, "weekday": 1}
	root.add_child(island)
	await process_frame
	island.apply_settings({
		"show_info": true, "show_status": false, "info_mode": "custom",
		"custom_text": "专注中", "click_action": "toggle_pet", "hidden_chat": false,
		"edge_dock": false, "dock_edge": "bottom", "metrics": ["network"],
	})
	check(island.info_mode == "custom", "the info mode is applied")
	check(island.custom_text == "专注中", "the custom text is applied")
	check(not island.show_status, "the status dot can be switched off")
	check(island.click_action == "toggle_pet", "the click action is applied")
	check(not island.edge_dock, "edge docking can be switched off")
	check(String(island.dock_edge) == "bottom", "the dock edge is applied")
	check(island.metric_visible("network"), "the configured metrics are applied")
	check(not island.metric_visible("fps"), "a metric left out of the list is off")
	var primary: Dictionary = _find_segment(island, "primary")
	check(String(primary.get("text", "")) == "专注中",
		"the custom primary renders the configured text, got %s" % primary.get("text"))
	# The custom primary renders the configured text, got %s
	check(int(primary.get("elide_px", 0)) == Island.PRIMARY_ELIDE_PX,
		"only the custom primary text is elidable")

	# The clock only re-renders when the primary text actually changes: the row is
	# not rebuilt 1440 times a day for a tier line whose boundary is four hours out.
	island.apply_settings({"info_mode": "balance_tier"})
	island.now_clock = func(): return {"hour": 10, "minute": 0, "weekday": 1}
	island._last_clock_key = ""
	island._render_clock()
	var key_after_first := island._last_clock_key
	check(key_after_first == "高峰 → 12:00",
		"the clock key is the rendered tier line, got %s" % key_after_first)
	island.now_clock = func(): return {"hour": 10, "minute": 30, "weekday": 1}
	island._render_clock()
	check(island._last_clock_key == key_after_first,
		"a new minute inside the same window does not change the key")

	# In the plain clock mode the key is the time, so a minute does change it.
	island.apply_settings({"info_mode": "time"})
	island.now_clock = func(): return {"hour": 10, "minute": 0, "weekday": 1}
	island._last_clock_key = ""
	island._render_clock()
	check(island._last_clock_key == "10:00", "the clock key is the time itself")
	island.now_clock = func(): return {"hour": 10, "minute": 1, "weekday": 1}
	island._render_clock()
	check(island._last_clock_key == "10:01",
		"a new minute changes the key in clock mode")

	# A group missing keys falls back to defaults instead of crashing. The
	# effective metric set is what the capsule can show: network on, fps off.
	island.apply_settings({})
	check(island.info_mode == "time", "a missing info mode falls back to the clock")
	check(island.metric_visible("network") and not island.metric_visible("fps"),
		"a missing metric list falls back to the default")
	check(String(island.dock_edge) == "none", "a missing dock edge falls back to none")
	island.free()


func _test_main_wiring() -> void:
	# The main window must preload the island and own exactly one instance.
	check(MainWindow != null, "main.gd loads")
	var source := FileAccess.get_file_as_string("res://scripts/main.gd")
	check(source.contains("island.status"), "main asks the service for island status")
	check(source.contains("island.balance"), "main can ask for the balance")
	check(source.contains("island_window.apply_status"),
		"main feeds status documents to the capsule")
	check(source.contains("island_window.apply_settings"),
		"main feeds the island settings group to the capsule")
