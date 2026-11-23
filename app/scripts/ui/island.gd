extends Window

const IslandTheme = preload("res://scripts/ui/island_theme.gd")
const StatusDot = preload("res://scripts/ui/island_status_dot.gd")
## Top-of-desktop capsule that shows the clock and machine load.
##
## It is a native subwindow like `reply_bar.gd`, and it stays clickable: an
## ambient panel that cannot be interacted with cannot be dragged, docked or
## clicked either. Nothing in it accepts typing, so being focusable costs nothing.
##
## Only machine counters reach this window: CPU, memory, network throughput and
## GPU engine utilisation, plus the provider's own balance endpoint when the user
## asks for it. Window titles, process names, screen contents and input are never
## read.
##
## ## Width discipline
##
## Every segment declares the widest text it will ever show (`max_text`). The
## value box is sized from that sample, never from the current reading, so a
## reading growing inside its slot (`9%` → `100%`) cannot push a neighbour
## sideways. A reading wider than the sample is elided inside the box.
##
## ## State discipline
##
## Only `ok` carries a number. `sampling`, `unknown` and `error` all render the
## same `--`; `unsupported` takes no space. `--` is never a stand-in for a zero.

## Emitted when a drag settles on a new position, so the owner can persist it.
signal position_settled(position: Vector2i)
## Emitted when the set of visible metric segments changes, so the owner can
## persist it. Carries the ordered list of enabled ids.
signal metrics_changed(metrics: Array)
## Emitted when a release lands near a screen edge, so the owner can persist it.
signal dock_edge_changed(edge: String)
## Emitted for a single click that was not a drag. The owner routes it: open the
## card, or toggle the pet, depending on the user's `click_action`.
signal clicked()
## Emitted when a press becomes a drag, before the window starts moving. The
## owner uses it to dismiss the card: a card floating over a moving capsule would
## be left behind and would cover the drop target.
signal drag_started()

# -- geometry ---------------------------------------------------------------

const MIN_WIDTH := 120
## Visible capsule height. The window is taller by `CAPSULE_INSET` on each side
## so a hover scale and a drop shadow have room to grow without being clipped.
const CAPSULE_HEIGHT := 44
const CAPSULE_INSET := 6
const EDGE_MARGIN := 16
const CONTENT_PAD_H := 19
const SEGMENT_SLOT := 19
const DIVIDER_WIDTH := 1
const DIVIDER_HEIGHT := 14
const CHIP_HEIGHT := 18
const CHIP_PAD_H := 6
const CHIP_MIN_WIDTH := 26
const CHIP_RADIUS := 9
const CORNER_RADIUS := 16
const STATUS_DOT := 8

# -- dock -------------------------------------------------------------------

## A release within this many pixels of a screen edge docks the capsule.
const DOCK_THRESHOLD := 40
## Thickness of the strip the capsule collapses into when docked.
const STRIP_THICKNESS := 16
## Length of the strip along a left/right edge.
const STRIP_LENGTH := 64
## How long the strip stays lit before it hands the window over to the capsule.
## The hand-over hides the strip's artwork in the same call, so without this
## pause the hover brightness and the wider line would be set and hidden inside
## one frame — visible in the node tree, never on screen.
const STRIP_LIT_MS := 140
## The strip's artwork: an accent line along the inner edge (the one facing the
## desktop), plus one hairline per segment folded into the `+N` chip. Both are
## derived from `_strip_rect`, so the same rules hold on all four edges.
const STRIP_LINE_PX := 1
const STRIP_LINE_HOVER_PX := 2
## Alpha of the accent line at rest; the pointer takes it to full strength.
const STRIP_LINE_REST_ALPHA := 0.72
## Inset along the strip's long axis, so the line clears the 16 px pill's caps.
const STRIP_LINE_INSET := 8
const STRIP_DIVIDER_PX := 1
const STRIP_DIVIDER_INSET := 3
## The closest two fold hairlines may sit, so a very narrow strip never turns
## its ticks into a solid block.
const STRIP_TICK_MIN_SPACING := 6

## Structural fade: a segment added, removed or folded/unfolded fades the new
## row in from transparent. A value-only update does not, or a 1 Hz sample would
## blink the capsule every second.
const STRUCTURE_FADE_SECONDS := 0.13

## Event pulse: a reply arriving or the pricing tier flipping scales the panel up
## once and eases it back. The tween's duration is the whole effect.
const EVENT_PULSE_SECONDS := 0.14
const EVENT_PULSE_SCALE := 1.03

const DOCK_EDGES := ["none", "top", "bottom", "left", "right"]

# -- interaction ------------------------------------------------------------

## The mouse must move this far before a press becomes a drag. Below it, a
## press-and-release is a click. Matches Qt's default start distance, which is
## what the reference implementation used.
const DRAG_THRESHOLD := 10
## How far the hovered slab is lifted towards its text colour. Small on purpose:
## the acknowledgement should be noticed only if the pointer is already there.
const HOVER_LIGHTEN := 0.12
## Kept for the event pulse, which is a deliberate animation rather than ambient
## feedback and may still scale briefly.
const HOVER_SECONDS := 0.12
## How long a slid-out strip stays open after the pointer leaves before it folds
## back. The reference implementation used 800 ms, and the value matters: too short
## and a pointer dipping into the gap between strip and capsule closes it mid-reach.
const DOCK_BACK_MS := 800

# -- palette ----------------------------------------------------------------
#
# Every colour below is a *fallback* for the dark style. The live palette comes
# from `IslandTheme.palette(style, opacity)` and is re-read whenever the style
# changes, so `theme_palette()` is the single source the render path uses.
# The constants stay because tests and the dock strip need a colour before a
# settings document has arrived.

const BACKGROUND := Color(0.11, 0.12, 0.15, 0.92)
const BORDER := Color(1, 1, 1, 0.20)
const CLOCK_COLOR := Color(0.97, 0.98, 1.0, 1.0)
const METRIC_COLOR := Color(0.78, 0.82, 0.89, 1.0)
const MUTED_COLOR := Color(0.62, 0.66, 0.74, 1.0)
const UNIT_COLOR := Color(0.62, 0.66, 0.74, 1.0)
const DIVIDER_COLOR := Color(1, 1, 1, 0.14)
const WARN_COLOR := Color(0.94, 0.71, 0.30, 1.0)
const CRIT_COLOR := Color(0.95, 0.47, 0.48, 1.0)
const ALERT_DOT := Color(0.95, 0.47, 0.48, 1.0)
const CHIP_BORDER := Color(1, 1, 1, 0.30)
const STATUS_OK := Color(0.30, 0.86, 0.52, 1.0)
const STATUS_BUSY := Color(0.94, 0.71, 0.30, 1.0)


## The live palette for the current style and opacity.
func theme_palette() -> Dictionary:
	return IslandTheme.palette(style, opacity)


## The colour for one alert level in the current style. An empty level means no
## alert, which renders in the metric tone.
func alert_color(level: String) -> Color:
	var resolved := IslandTheme.alert_color(style, level)
	if resolved.a == 0.0:
		return theme_palette()["text"]
	return resolved


## The current accent swatch: the dock strip's edge line and the working dot.
func accent_color() -> Color:
	return IslandTheme.accent(accent)


## Repaints the capsule's slab for the current style and opacity.
##
## Kept separate from `_ensure_nodes` so changing the style in the settings page
## does not rebuild the nodes: only the style box changes.
##
## `StyleBoxFlat` has no vertical gradient in Godot 4, so the glass style is built
## from what it does support: a translucent pale fill, a full-strength white
## keyline, and a `_glass_sheen` strip pinned to the top edge. That reproduces the
## two things the eye actually reads as glass — a bright top surface and a
## refraction edge — without a gradient API that does not exist.
func restyle() -> void:
	if not _built or _panel_style == null:
		return
	var palette := theme_palette()
	_panel_style.border_color = palette["keyline"]
	_panel_style.bg_color = palette["background"]
	_panel_style.set_border_width_all(2 if style == "glass" else 1)
	if _glass_sheen != null:
		_glass_sheen.visible = style == "glass"
		_glass_sheen.color = Color(1, 1, 1, 0.55 * IslandTheme.clamp_opacity(opacity))
	# The children were built with the previous palette's text tones, so the row
	# is rebuilt by the caller; only the slab is repainted here.
	_last_clock_key = ""


## Whether this style's text tones need a light-on-dark palette.
func uses_light_text() -> bool:
	return style != "light"

const PRIMARY_FONT_SIZE := 15
const METRIC_FONT_SIZE := 13
const LABEL_FONT_SIZE := 10
const UNIT_FONT_SIZE := 10
const CHIP_FONT_SIZE := 10

const UNKNOWN_TEXT := "--"
const ELLIPSIS := "…"

## Width samples, mirroring `service/island/segments.py`. Duplicated here because
## the capsule measures before the first status arrives: an empty capsule must
## already be as wide as one with a full reading, or the first sample resizes it.
##
## CPU, GPU and memory are gone: the capsule keeps the clock, network throughput,
## the balance and the status dot. The `fps` entry stays as a declared-but-unfed
## placeholder — its reason is the privacy red line, not a missing reading.
const MAX_TEXT := {
	"fps": "9999+",
	"network": "↓1023M ↑1023M 999ms",
}
const LABELS := {
	"fps": "FPS",
	"network": "",
}
## Segments whose reading is a percentage with its own unit box. Network is a
## text slot and fps never carries a number, so this is empty by design now.
const PERCENT_SEGMENTS := []
const METRIC_ORDER := ["network", "fps"]
## Worst-case primary text per mode, used to keep the clock column fixed.
const PRIMARY_SAMPLES := {
	"time": "88:88",
	"balance": "余额 ¥88888.88",
	"balance_tier": "空闲 → 88:88",
}
## The primary segment's elide budget in custom mode. Time, balance and the
## pricing tier are fixed-width anchors and are never elided.
const PRIMARY_ELIDE_PX := 96

# -- state ------------------------------------------------------------------

## The metric segments the user wants, in display order. Mirrors
## `island.metrics` in the settings document.
var metric_ids: Array = ["network"]
var show_info := true
var show_status := true
var info_mode := "time"
var custom_text := ""
var click_action := "expand"
var edge_dock := true
var dock_edge := "none"
var hidden_chat := true
## Whether the capsule grows slightly under the pointer.
var hover_feedback := true
## Whether a click may open the detail card. Off leaves `click_action` as the
## only thing a click does.
var card_enabled := true
## Appearance. `style` picks the palette, `accent` tints the dock strip and the
## working dot, and `opacity` scales the background only.
var style := "dark"
var accent := "blue"
var opacity := 1.0
## A short bounce when a reply arrives or the price tier flips.
var event_effects := true
## Whether the pet is on screen. The status dot's hollow ring is the only signal
## that says "the pet is gone", so the capsule has to know.
var pet_visible := true

## Last applied status document (`island.status` payload). Kept so a settings
## change can re-render without asking the service again.
var status := {}
## Last applied balance document (`island.balance` payload), or {} when none.
var balance := {}
## Where position is persisted. Empty keeps everything in memory (tests and a
## first run without a data directory).
var config_path := ""

## Injectable clock: `{"hour": int, "minute": int, "weekday": int}` where weekday
## counts 0 = Sunday. Invalid uses the system clock.
var now_clock: Callable = Callable()
## Injectable text measurement. Invalid uses the theme's fallback font.
var measure_text: Callable = Callable()
## Injectable pointer position as a `Vector2i`. Invalid reads the real mouse: a
## headless run has none, so the hover zone would always read as "outside" and a
## test could not tell a working hand-over from a broken one.
var hover_cursor: Callable = Callable()

var panel: PanelContainer
var row: HBoxContainer
## The capsule's style box, kept so a style or opacity change can repaint it
## without rebuilding the node tree.
var _panel_style: StyleBoxFlat
## The bright band pinned to the top edge in the glass style.
var _glass_sheen: ColorRect
var _built := false
var _visible_segments: Array = []
## Metric ids folded into the `+N` chip by the last render.
var _folded_ids: Array = []
var _label_nodes: Dictionary = {}
var _divider_nodes: Array = []
var _chip_node: Control

## The work area the capsule is pinned to, as set by `open`.
var work_area := Rect2i()
var _dragging := false
var _drag_offset := Vector2i.ZERO
var _press_at := Vector2i.ZERO
var _drag_origin := Vector2i.ZERO
var _last_clock_key := ""
var _last_tier_key := ""
var _save_due := 0
var _config := {}
var _scale_tween: Tween
var _mode := "normal"
var _hover_peek := false
## Whether the pointer is over the capsule in normal mode, so an event pulse
## returns the slab to the hover scale instead of snapping it back to 1.
var _panel_hovered := false
## Deadline at which a slid-out strip folds back, or 0 when no fold is pending.
var _dock_back_due := 0
## Where the docked strip sits while the capsule is slid out. Kept so the hover
## zone can cover both rects: the pointer must be able to travel from the strip
## to the capsule without falling into a gap that closes the peek under it.
var _strip_rect := Rect2i()
## The strip's own artwork, drawn from `_strip_rect` on every dock transition.
## A `Control` holding plain `ColorRect`s rather than a texture: the geometry is
## a line plus one hairline per folded segment, which is arithmetic, not an asset.
var _strip_art: Control
var _strip_line: ColorRect
var _strip_ticks: Array = []
## Whether the pointer is over the docked strip, which brightens its accent line.
var _strip_hover := false
## When this fires, the lit strip finishes handing over to the capsule. Zero
## means no hand-over is pending.
var _strip_lit_due := 0
## Signature of the tick marks last built, so a hover or an unchanged sample
## only repaints colours instead of freeing and rebuilding nodes.
var _strip_tick_key := ""
## Signature of the last rendered structure (segment set and fold split). A
## render whose signature matches only changed values, so it must not fade; a
## mismatch is a segment added/removed or a different fold level.
var _structure_key := ""
## Tween behind the 130 ms structural fade, and the event pulse.
var _fade_tween: Tween
var _pulse_tween: Tween
## How many fades and pulses were started. Kept so a test can tell "did not run"
## from "ran and was already over" without timing a tween.
var _fade_count := 0
var _pulse_count := 0


func _init() -> void:
	title = "Pet3D 灵动岛"
	borderless = true
	always_on_top = true
	transparent_bg = true
	# `unfocusable = true` is NOT used here, despite the capsule being ambient
	# information. Godot documents it as "can't be focused nor *interacted with*",
	# and its Windows implementation sets WS_EX_NOACTIVATE — a capsule that cannot
	# be interacted with cannot be clicked, dragged or docked at all. The capsule
	# contains no input control, so focusing it never takes a keyboard away from
	# anything; `_ready` gives it no initial focus instead.
	unfocusable = false
	size = Vector2i(MIN_WIDTH, CAPSULE_HEIGHT + CAPSULE_INSET * 2)
	visible = false


func _ready() -> void:
	_ensure_nodes()
	_render()


func _process(_delta: float) -> void:
	_render_clock()
	if _save_due > 0 and Time.get_ticks_msec() >= _save_due:
		_save_due = 0
		write_config()
	# The lit strip hands over to the capsule once its beat has passed. Cancelled
	# if the pointer left during the beat, so a fast pass does not open the peek.
	if _strip_lit_due > 0 and Time.get_ticks_msec() >= _strip_lit_due:
		_strip_lit_due = 0
		if _mode == "docked" and not _hover_peek and _cursor_in_hover_zone():
			_hover_peek = true
			_slide_out()
			return
		# The pointer is gone: drop the lit state so the strip rests again.
		if _mode == "docked" and _strip_hover:
			_strip_hover = false
			_update_strip_art()
	# A strip that slid out for a hover folds itself back once the pointer leaves
	# and stays away for `DOCK_BACK_MS`. Without this the peek would stay open
	# forever: `_on_mouse_exited` fires on the *capsule*, and the capsule has moved
	# away from where the pointer is, so no second event ever arrives.
	if _hover_peek and not _dragging:
		var inside := _cursor_in_hover_zone()
		if inside:
			_dock_back_due = 0
		elif _dock_back_due == 0:
			_dock_back_due = Time.get_ticks_msec() + DOCK_BACK_MS
		elif Time.get_ticks_msec() >= _dock_back_due:
			_dock_back_due = 0
			_dock_back()


# -- construction -----------------------------------------------------------


func _ensure_nodes() -> void:
	if _built:
		return
	_built = true
	var style_box := StyleBoxFlat.new()
	var palette := theme_palette()
	style_box.bg_color = palette["background"]
	style_box.set_corner_radius_all(CORNER_RADIUS)
	style_box.border_color = palette["keyline"]
	style_box.set_border_width_all(1)
	style_box.content_margin_left = CONTENT_PAD_H
	style_box.content_margin_right = CONTENT_PAD_H
	style_box.content_margin_top = 0
	style_box.content_margin_bottom = 0
	panel = PanelContainer.new()
	panel.add_theme_stylebox_override("panel", style_box)
	_panel_style = style_box
	panel.set_anchors_preset(Control.PRESET_FULL_RECT)
	# The panel is inset vertically so a hover scale has room to grow.
	panel.offset_top = CAPSULE_INSET
	panel.offset_bottom = -CAPSULE_INSET
	panel.offset_left = 0
	panel.offset_right = 0
	# The panel covers the whole capsule and is the drag surface.
	panel.mouse_filter = Control.MOUSE_FILTER_STOP
	panel.gui_input.connect(_on_gui_input)
	panel.mouse_entered.connect(_on_mouse_entered)
	panel.mouse_exited.connect(_on_mouse_exited)
	add_child(panel)
	# The glass style's bright top surface. It sits under the row and is hidden in
	# the other two styles; `restyle` flips its visibility and colour.
	_glass_sheen = ColorRect.new()
	_glass_sheen.color = Color(1, 1, 1, 0.55)
	_glass_sheen.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_glass_sheen.visible = false
	panel.add_child(_glass_sheen)
	row = HBoxContainer.new()
	# A segment gap is `SEGMENT_SLOT` wide and the divider sits in the middle of
	# it, so each side of the divider takes half the slot: 9 + 1 + 9 = 19. Using
	# `SEGMENT_SLOT` as the separation made every gap 19 + 1 + 19 = 39 px while
	# `row_width` still counted 19 — 20 px per gap the window had to grow to
	# cover, and that grow moved the capsule on every sample (see `_fit_width`).
	row.add_theme_constant_override("separation", (SEGMENT_SLOT - DIVIDER_WIDTH) / 2)
	row.alignment = BoxContainer.ALIGNMENT_CENTER
	row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	panel.add_child(row)
	# The docked strip's artwork. It sits above the panel because the strip is
	# the window itself once docked, not a row a container lays out: the accent
	# line and the fold hairlines are placed from `_strip_rect` in
	# `_update_strip_art`. `mouse_filter` stays IGNORE so the panel underneath
	# still receives the drag and hover events.
	_strip_art = Control.new()
	_strip_art.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_strip_art.set_anchors_preset(Control.PRESET_FULL_RECT)
	_strip_art.visible = false
	add_child(_strip_art)
	_strip_line = ColorRect.new()
	_strip_line.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_strip_line.visible = false
	_strip_art.add_child(_strip_line)


func _clear_row() -> void:
	for child in row.get_children():
		child.queue_free()
		row.remove_child(child)
	# `_visible_segments` is deliberately left alone: it is what the capsule
	# intends to show, not which nodes exist. Clearing it here meant every render
	# left the member empty, so a capsule sliding out of a dock measured an empty
	# row and came out at `MIN_WIDTH` with none of its readings.
	_label_nodes = {}
	_divider_nodes = []
	_chip_node = null


# -- rendering --------------------------------------------------------------

## Rebuilds the visible row from the current settings and status.
##
## A docked strip draws no row at all, so there is nothing to rebuild: the nodes
## stay hidden and the sample is still recorded for the card. Skipping the rebuild
## also keeps the folded set stable while docked, which is what the card reads.
func _render() -> void:
	_ensure_nodes()
	var segments := compose_segments()
	_visible_segments = segments
	if _mode == "docked" and not _hover_peek:
		# The strip is showing; the row will be rebuilt when it slides out.
		# The fold split still has to be *computed*, not just read: the strip draws
		# one hairline per folded segment, and the set depends on the current
		# readings and the available width. Planning without building keeps that
		# cheap — no nodes are created for a row nobody will see.
		_folded_ids = plan_row(segments, available_width(), _measure).get("folded", [])
		_update_strip_art()
		return
	_render_row()


## Builds the row nodes and sizes the capsule to them.
##
## Separate from `_render` because `_slide_out` needs it without the dock gate:
## while the strip is showing nothing is built, so the first slide-out has to
## construct the row before it can know how big the capsule will be.
##
## A build whose segment set and fold split match the previous one only changed
## readings, so it replaces the text without a fade. A mismatch means a segment
## appeared, disappeared or crossed the fold line, and that one fades the new row
## in from transparent (`STRUCTURE_FADE_SECONDS`).
func _render_row(apply_size := true) -> void:
	var available := available_width()
	var plan := plan_row(_visible_segments, available, _measure)
	_folded_ids = plan.get("folded", [])
	_render_plan(_visible_segments, plan)
	if apply_size:
		_fit_width(plan)
		# The nodes were created a statement ago, so the container has not
		# computed its minimum size yet: `_fit_width` reads a number that is still
		# zero for the new children and sizes the window from the estimate alone.
		# Correcting after the layout settles is what keeps the row inside it.
		_fit_settle_rounds = 0
		_fit_width_deferred()
	_track_structure(plan)


## Re-checks the window against the layout once the tree has laid itself out.
##
## Guarded by a flag rather than a plain `call_deferred`: samples arrive once a
## second and each render would otherwise queue another correction on top of the
## last one, which is the same work done several frames late.
var _fit_deferred := false

func _fit_width_deferred() -> void:
	if _fit_deferred:
		return
	_fit_deferred = true
	_settle_minimum_width.call_deferred()


func _settle_minimum_width() -> void:
	_fit_deferred = false
	if not _built or _mode == "docked" or panel == null:
		return
	var needed := int(panel.get_combined_minimum_size().x)
	var height := CAPSULE_HEIGHT + CAPSULE_INSET * 2
	if needed <= size.x:
		return
	var previous := size.x
	size = Vector2i(needed, height)
	if work_area.size.x > 0:
		position.x = anchored_x(position.x, previous, needed,
			work_area.position.x, work_area.size.x)
		_clamp_to_work(work_area)
	# Growing the window re-lays the row out, and a row that was previously
	# squeezed may now want its full width — so the correction has to be able to
	# run again. Bounded by the cap so a pair of measurements that disagree by a
	# pixel cannot ping-pong for the life of the process.
	if _fit_settle_rounds < FIT_SETTLE_MAX_ROUNDS:
		_fit_settle_rounds += 1
		_fit_width_deferred()
	else:
		_fit_settle_rounds = 0


## How many deferred corrections have run since the row was last rebuilt.
var _fit_settle_rounds := 0
const FIT_SETTLE_MAX_ROUNDS := 3


## Fades the freshly built row in when the plan's structure changed.
##
## The first build has no earlier row to succeed, so it appears at full strength:
## a startup fade would be a flash of an empty capsule on every launch.
func _track_structure(plan: Dictionary) -> void:
	var key := plan_structure_key(plan)
	if key == _structure_key:
		return
	var first := _structure_key.is_empty()
	_structure_key = key
	if first or not _built:
		return
	_fade_count += 1
	row.modulate.a = 0.0
	if _fade_tween != null and _fade_tween.is_valid():
		_fade_tween.kill()
	_fade_tween = create_tween()
	_fade_tween.tween_property(row, "modulate:a", 1.0, STRUCTURE_FADE_SECONDS)


## The structural identity of one row plan: the segment ids shown and the ids
## folded into the chip. Readings and severities are deliberately absent — they
## change every second and must not be mistaken for a new structure.
##
## Static so the rule can be asserted without a window.
static func plan_structure_key(plan: Dictionary) -> String:
	return "%s|%s" % [",".join(PackedStringArray(plan.get("visible", []))),
		",".join(PackedStringArray(plan.get("folded", [])))]


## The metric ids the current plan folded into the `+N` chip.
##
## Exposed because the chip is a promise ("还有 N 段在卡片里") and the card is
## where that promise is kept: it lists the folded rows and marks them as folded,
## so a user who sees `+2` can find out which two without resizing the capsule.
func folded_ids() -> Array:
	return _folded_ids.duplicate()


## Assembles the primary segment and the configured metric segments.
##
## A metric the service reported as `unsupported` is dropped here rather than
## shown as `--`: "this machine has no such capability" must not occupy space on
## a capsule whose whole job is to stay narrow. A metric the user turned off is
## dropped for the same reason, but it stays visible in the card.
func compose_segments() -> Array:
	var segments: Array = []
	if show_info:
		segments.append(primary_segment())
	var entries: Variant = status.get("segments")
	if not entries is Dictionary:
		entries = {}
	var order := _configured_metrics()
	for id in order:
		var entry: Variant = entries.get(id)
		if not entry is Dictionary:
			# No status yet: show the shape with `--` so the capsule's width is
			# already final before the first sample arrives.
			entry = {"id": id, "state": "sampling", "text": UNKNOWN_TEXT,
				"max_text": MAX_TEXT.get(id, UNKNOWN_TEXT),
				"label": LABELS.get(id, ""), "severity": ""}
		if String(entry.get("state", "")) == "unsupported":
			continue
		segments.append(metric_segment(id, entry))
	if show_status:
		segments.append(status_segment())
	return segments


func _configured_metrics() -> Array:
	var result: Array = []
	for id in metric_ids:
		var key := String(id)
		if not METRIC_ORDER.has(key) or result.has(key):
			continue
		result.append(key)
	return result


## The primary segment: clock, balance, pricing tier or custom text.
##
## The width sample is the mode's worst case, never the current text, so the
## clock column cannot breathe with the digits. Only `custom` may be elided:
## time, balance and the tier are the capsule's anchors.
func primary_segment() -> Dictionary:
	var sample: String = String(PRIMARY_SAMPLES.get(info_mode, PRIMARY_SAMPLES["time"]))
	var elide_px := 0
	var text := ""
	var severity := ""
	match info_mode:
		"custom":
			text = custom_text.strip_edges()
			if text.is_empty():
				text = "自定义"
			sample = text
			elide_px = PRIMARY_ELIDE_PX
		"balance":
			text = balance_primary_text(balance)
			if not bool(balance.get("ok", false)):
				severity = "warn"
		"balance_tier":
			text = pricing_tier_text(_now())
		_:
			var now := _now()
			text = format_clock(int(now.get("hour", 0)), int(now.get("minute", 0)))
	return {
		"id": "primary",
		"kind": "primary",
		"label": "",
		"text": text,
		"max_text": sample,
		"unit": "",
		"state": "ok",
		"severity": severity,
		"elide_px": elide_px,
	}


## One metric segment from its service entry.
func metric_segment(id: String, entry: Dictionary) -> Dictionary:
	var state := String(entry.get("state", "unknown"))
	var text := String(entry.get("text", UNKNOWN_TEXT))
	if state != "ok":
		text = UNKNOWN_TEXT
	var unit := ""
	var box_text := String(entry.get("max_text", MAX_TEXT.get(id, UNKNOWN_TEXT)))
	if PERCENT_SEGMENTS.has(id) and state == "ok" and text.ends_with("%"):
		# Values and units live in separate boxes so a unit never shifts the
		# number, mirroring the reference layout.
		text = text.substr(0, text.length() - 1)
		unit = "%"
	return {
		"id": id,
		"kind": "metric",
		"label": String(entry.get("label", LABELS.get(id, ""))),
		"text": text,
		"max_text": box_text,
		"unit": unit,
		"state": state,
		"severity": String(entry.get("severity", "")),
		"elide_px": 0,
	}


func status_segment() -> Dictionary:
	var state := dot_state()
	return {
		"id": "status",
		"kind": "status",
		"label": "",
		"text": "",
		"max_text": "",
		"unit": "",
		"state": "ok",
		"severity": "",
		"elide_px": 0,
		"dot_state": state,
	}


## The dot's four-state answer for the current reading.
##
## Priority is error > hidden > done > idle, so an alarm is never hidden by a
## transient state and a "just finished" green never covers the hollow ring that
## is the only signal saying the pet is gone.
##
## The reading it judges is the network segment — the one metric that is still
## sampled. It used to judge the CPU percentage, which is gone; "the machine is
## busy" is a claim this capsule can no longer make.
func dot_state() -> String:
	var entries: Variant = status.get("segments")
	var net: Variant = null
	if entries is Dictionary:
		net = (entries as Dictionary).get("network")
	var net_state := "unknown"
	if net is Dictionary:
		net_state = String((net as Dictionary).get("state", "unknown"))
	return StatusDot.resolve(net_state, pet_visible, since_sample_ms())


## Milliseconds since the last readable sample arrived, or -1 when none has.
##
## Reads the status document's own `sampled_at`, not the moment this window
## received it: the service stamps the reading, so a slow transport cannot make an
## old sample look fresh.
func since_sample_ms() -> int:
	var sampled_at := float(status.get("sampled_at", 0.0))
	if sampled_at <= 0.0:
		return -1
	var now_ms := Time.get_unix_time_from_system() * 1000.0
	var elapsed := now_ms - sampled_at * 1000.0
	if elapsed < 0.0:
		return -1
	return int(elapsed)


## The primary segment as it currently reads. Exposed so the card shows the exact
## same line the capsule does, instead of formatting it a second time.
func find_primary() -> Dictionary:
	return primary_segment()


## The pricing line for the card, or "" when the primary is not the tier mode.
##
## The card always shows the tier as context even when the primary is the clock:
## it is the one piece of information that explains a balance reading.
func tier_line() -> String:
	if info_mode == "balance_tier":
		return ""
	return pricing_tier_text(_now())


## Builds the row nodes for one plan.
func _render_plan(segments: Array, plan: Dictionary) -> void:
	_clear_row()
	var visible: Array = plan.get("visible", [])
	var folded: Array = plan.get("folded", [])
	var by_id := {}
	for segment in segments:
		by_id[String(segment.get("id", ""))] = segment
	var first := true
	for id in visible:
		var segment: Variant = by_id.get(id)
		if not segment is Dictionary:
			continue
		if not first:
			_add_divider()
		_add_segment(segment, plan)
		first = false
	if not folded.is_empty():
		if not first:
			_add_divider()
		_add_chip(folded.size(), plan.get("chip_alert", ""))


func _add_divider() -> void:
	var divider := ColorRect.new()
	divider.color = theme_palette()["divider"]
	divider.custom_minimum_size = Vector2i(DIVIDER_WIDTH, DIVIDER_HEIGHT)
	divider.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	divider.mouse_filter = Control.MOUSE_FILTER_IGNORE
	row.add_child(divider)
	_divider_nodes.append(divider)


func _add_segment(segment: Dictionary, plan: Dictionary) -> void:
	var kind := String(segment.get("kind", "metric"))
	if kind == "status":
		_add_status_dot(String(segment.get("dot_state", StatusDot.STATE_IDLE)))
		return
	var holder := HBoxContainer.new()
	holder.add_theme_constant_override("separation", 1)
	holder.mouse_filter = Control.MOUSE_FILTER_IGNORE
	holder.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	row.add_child(holder)
	var palette := theme_palette()
	var label_text := String(segment.get("label", ""))
	if not label_text.is_empty():
		var label := _make_label(label_text, LABEL_FONT_SIZE, palette["secondary"])
		holder.add_child(label)
		var gap := Control.new()
		gap.custom_minimum_size = Vector2i(4, 0)
		gap.mouse_filter = Control.MOUSE_FILTER_IGNORE
		holder.add_child(gap)
	var text := String(segment.get("text", ""))
	var sample := String(segment.get("max_text", ""))
	var elide_px := int(segment.get("elide_px", 0))
	if elide_px > 0 and bool(plan.get("elide_primary", false)):
		text = elide_to_width(text, elide_px, _measure)
	var font_size := PRIMARY_FONT_SIZE if kind == "primary" else METRIC_FONT_SIZE
	var color: Color = palette["text"]
	var severity := String(segment.get("severity", ""))
	if severity == "warn" or severity == "crit":
		# Alert colours come from the style, not from one hard-coded pair: the
		# light style needs a darker amber to stay readable on white.
		color = alert_color(severity)
	var value := _make_label(text, font_size, color)
	value.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	# The box is sized by the declared sample: a reading shorter than it stays
	# inside, and the capsule never resizes as values change.
	var box := maxf(_measure(text, font_size), _measure(sample, font_size))
	value.custom_minimum_size = Vector2i(int(ceil(box)), 0)
	holder.add_child(value)
	_label_nodes[String(segment.get("id", ""))] = value
	var unit := String(segment.get("unit", ""))
	if not unit.is_empty():
		var unit_label := _make_label(unit, UNIT_FONT_SIZE, palette["secondary"])
		holder.add_child(unit_label)


## Draws the status dot: one shape and one colour, never text.
##
## Shape is a second channel because an 8 px dot's colour is the first thing a
## colour-blind eye loses: hollow means "nothing here" (hidden pet, waiting),
## solid means "a reading", and the error state adds a glyph so it cannot be
## mistaken for a busy accent dot.
func _add_status_dot(state: String) -> void:
	var dot := Panel.new()
	dot.custom_minimum_size = Vector2i(STATUS_DOT, STATUS_DOT)
	dot.mouse_filter = Control.MOUSE_FILTER_IGNORE
	dot.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	var shape := StatusDot.shape_for(state)
	var palette := theme_palette()
	var color := StatusDot.color_for(state, palette["secondary"], accent_color(),
		IslandTheme.DOT_DONE, IslandTheme.DOT_ERROR)
	var box := StyleBoxFlat.new()
	box.set_corner_radius_all(int(STATUS_DOT / 2.0))
	if shape == StatusDot.DOT_HOLLOW:
		# An hollow ring keeps its full 8 px footprint; the border is what shows.
		box.bg_color = Color(0, 0, 0, 0)
		box.border_color = color
		box.set_border_width_all(1)
	else:
		box.bg_color = color
		box.border_color = color
		box.set_border_width_all(0)
	dot.add_theme_stylebox_override("panel", box)
	dot.set_meta("dot_state", state)
	row.add_child(dot)
	# The error state's glyph: a white bar, which is what makes a red dot read as
	# "alarm" rather than as "the accent happens to be red".
	if shape == StatusDot.DOT_GLYPH:
		var glyph := ColorRect.new()
		glyph.color = IslandTheme.DOT_GLYPH
		glyph.custom_minimum_size = Vector2i(1, 3)
		glyph.mouse_filter = Control.MOUSE_FILTER_IGNORE
		glyph.set_anchors_preset(Control.PRESET_CENTER)
		glyph.position = Vector2(0, -1)
		dot.add_child(glyph)


func _add_chip(count: int, alert: String) -> void:
	var chip := PanelContainer.new()
	var style := StyleBoxFlat.new()
	style.bg_color = Color(0, 0, 0, 0)
	style.border_color = CHIP_BORDER
	style.set_border_width_all(1)
	style.set_corner_radius_all(CHIP_RADIUS)
	style.content_margin_left = CHIP_PAD_H
	style.content_margin_right = CHIP_PAD_H
	chip.add_theme_stylebox_override("panel", style)
	chip.mouse_filter = Control.MOUSE_FILTER_IGNORE
	chip.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	var text := "+%d" % count
	var width := maxi(CHIP_MIN_WIDTH, int(ceil(_measure(text, CHIP_FONT_SIZE))) + CHIP_PAD_H * 2)
	chip.custom_minimum_size = Vector2i(width, CHIP_HEIGHT)
	var label := _make_label(text, CHIP_FONT_SIZE, MUTED_COLOR)
	if alert == "crit":
		label.add_theme_color_override("color", CRIT_COLOR)
	elif alert == "warn":
		label.add_theme_color_override("color", WARN_COLOR)
	chip.add_child(label)
	row.add_child(chip)
	_chip_node = chip


func _make_label(text: String, font_size: int, color: Color) -> Label:
	var label := Label.new()
	label.text = text
	label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	label.add_theme_font_size_override("font_size", font_size)
	label.add_theme_color_override("color", color)
	label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return label


# -- measurement ------------------------------------------------------------


func _measure(text: String, font_size: int) -> float:
	if measure_text.is_valid():
		var value: Variant = measure_text.call(text, font_size)
		if value is int or value is float:
			return float(value)
		return 0.0
	var font := ThemeDB.fallback_font
	if font == null:
		# Headless without a theme font: characters are the honest fallback.
		return float(text.length()) * float(font_size) * 0.6
	return font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size).x


## Cuts text so that the result fits into `limit` pixels, ending with an ellipsis.
##
## Used only for the custom primary text, which is the one segment allowed to
## shrink; every other reading fits inside its declared sample by construction.
static func elide_to_width(text: String, limit: int, measure: Callable,
		font_size := PRIMARY_FONT_SIZE) -> String:
	if limit <= 0 or text.is_empty():
		return text
	if _call_measure(measure, text, font_size) <= float(limit):
		return text
	if _call_measure(measure, ELLIPSIS, font_size) > float(limit):
		# Not even the ellipsis fits: an empty cell is the honest answer.
		return ""
	var low := 0
	var high := text.length()
	while low < high:
		var middle := int((low + high + 1) / 2.0)
		var candidate := text.substr(0, middle) + ELLIPSIS
		if _call_measure(measure, candidate, font_size) <= float(limit):
			low = middle
		else:
			high = middle - 1
	return text.substr(0, low) + ELLIPSIS


static func _call_measure(measure: Callable, text: String, font_size: int) -> float:
	var value: Variant = measure.call(text, font_size)
	if value is int or value is float:
		return float(value)
	return 0.0


# -- shrink pipeline --------------------------------------------------------


## One row of segments, and how much of it survives a narrow screen.
##
## The sacrifice order is the reference implementation's: the primary text is
## elided (custom only), then metric segments are folded from the tail into a
## `+N` chip. Fold order is the reverse of the display order, because the tail
## is what the user ranked lowest.
##
## ``available`` ≤ 0 means the screen is unknown: nothing is folded, and the
## caller clamps instead. A plan that fits at the widest level is returned
## unchanged, so a wide screen never folds anything.
static func plan_row(segments: Array, available: int, measure: Callable) -> Dictionary:
	var width := row_width(segments, measure)
	var can_elide := false
	for segment in segments:
		if int(segment.get("elide_px", 0)) > 0:
			can_elide = true
			break
	if available <= 0 or width <= available:
		return {"visible": _ids(segments), "folded": [], "elide_primary": false,
			"chip_alert": "", "width": width}
	var metrics: Array = []
	for segment in segments:
		if String(segment.get("kind", "")) == "metric":
			metrics.append(segment)
	# Fold from the tail, one more segment at a time, until the row fits. The
	# fold list is reported in the order the segments were sacrificed, so the
	# first entry is always the tail.
	var folded: Array = []
	var kept := segments.duplicate()
	for index in range(metrics.size() - 1, -1, -1):
		var victim: Dictionary = metrics[index]
		kept.erase(victim)
		folded.append(victim)
		var candidate := row_width(kept, measure) + chip_width(folded.size(), measure) \
			+ (SEGMENT_SLOT if not kept.is_empty() else 0)
		if candidate <= available:
			return {"visible": _ids(kept), "folded": _ids(folded), "elide_primary": false,
				"chip_alert": highest_severity(folded), "width": candidate}
	var last := {"visible": _ids(kept), "folded": _ids(folded),
		"elide_primary": can_elide, "chip_alert": highest_severity(folded),
		"width": row_width(kept, measure) + chip_width(folded.size(), measure)}
	if can_elide:
		# The last resort: elide the custom primary text. Time, balance and the
		# pricing tier keep their full text because their mode sets elide_px to 0.
		last["width"] = available
		return last
	last["elide_primary"] = false
	return last


static func _ids(segments: Array) -> Array:
	var ids: Array = []
	for segment in segments:
		ids.append(String(segment.get("id", "")))
	return ids


## Width of one row of segments, dividers included.
static func row_width(segments: Array, measure: Callable) -> int:
	if segments.is_empty():
		return MIN_WIDTH
	var total := 0.0
	var first := true
	for segment in segments:
		var kind := String(segment.get("kind", "metric"))
		if kind == "status":
			if not first:
				total += SEGMENT_SLOT
			total += 8.0
			first = false
			continue
		if not first:
			total += SEGMENT_SLOT
		var label := String(segment.get("label", ""))
		if not label.is_empty():
			total += _measure_via(measure, label, LABEL_FONT_SIZE) + 4.0
		var sample := String(segment.get("max_text", ""))
		var text := String(segment.get("text", ""))
		var elide_px := int(segment.get("elide_px", 0))
		var font_size := PRIMARY_FONT_SIZE if kind == "primary" else METRIC_FONT_SIZE
		var box := maxf(_measure_via(measure, text, font_size),
			_measure_via(measure, sample, font_size))
		if elide_px > 0:
			box = minf(box, float(elide_px))
		total += box
		var unit := String(segment.get("unit", ""))
		if not unit.is_empty():
			total += 1.0 + _measure_via(measure, unit, UNIT_FONT_SIZE)
		first = false
	return maxi(MIN_WIDTH, int(ceil(total)) + CONTENT_PAD_H * 2)


static func chip_width(count: int, measure: Callable) -> int:
	var text := "+%d" % count
	return maxi(CHIP_MIN_WIDTH,
		int(ceil(_measure_via(measure, text, CHIP_FONT_SIZE))) + CHIP_PAD_H * 2)


static func _measure_via(measure: Callable, text: String, font_size: int) -> float:
	var value: Variant = measure.call(text, font_size)
	if value is int or value is float:
		return float(value)
	return 0.0


static func highest_severity(segments: Array) -> String:
	var level := ""
	for segment in segments:
		var severity := String(segment.get("severity", ""))
		if severity == "crit":
			return "crit"
		if severity == "warn":
			level = "warn"
	return level


## Widest row the capsule may occupy: the work area minus the margins both sides.
func available_width() -> int:
	if work_area.size.x <= 0:
		return 0
	return maxi(MIN_WIDTH, work_area.size.x - EDGE_MARGIN * 2)


## Growth anchor: keep the edge the capsule is closest to.
##
## A capsule pinned to the right edge must grow leftwards; anchoring the left
## edge instead pushed the right edge past the screen whenever the first sample
## arrived (observed: 197 px at x=2347 growing to 245 px on a 2560 px screen).
static func anchored_x(x: int, width: int, new_width: int,
		screen_left: int, screen_width: int) -> int:
	if screen_width <= 0:
		return int(x)
	var center := float(x) + float(width) / 2.0
	var offset := center - float(screen_left)
	var third := float(screen_width) / 3.0
	if offset < third:
		return int(x)
	if offset >= 2.0 * third:
		return int(round(float(x) + float(width) - float(new_width)))
	return int(round(center - float(new_width) / 2.0))


## Sizes the window to the row, unless the capsule is docked.
##
## A docked capsule is a 16 px strip: its window size belongs to the strip, not
## to the row it would like to show. Re-applying the capsule size here would undo
## the dock on the very next sample — and samples arrive once a second, so the
## strip would visibly pop back to a full capsule every second.
func _fit_width(plan: Dictionary) -> void:
	if not _built:
		return
	if _mode == "docked":
		# The strip's own geometry is owned by `_enter_dock` / `_slide_out`.
		return
	var height := CAPSULE_HEIGHT + CAPSULE_INSET * 2
	# The plan is arithmetic on the declared samples; the panel's minimum width is
	# what the real font and spacing need. They must be reconciled *before* the
	# window is touched, and the window must be set once.
	#
	# Setting the estimate first and correcting to the measurement afterwards is
	# what made a free capsule walk across the screen: each sample shrank the
	# window to the plan (re-anchored by +20 px per gap in the right third of the
	# screen), then grew it back to the measurement without undoing the anchor —
	# a net 40 px per status sample, one step a second, until the edge clamped it.
	var width := maxi(MIN_WIDTH, int(plan.get("width", MIN_WIDTH)))
	if panel != null:
		width = maxi(width, int(panel.get_combined_minimum_size().x))
	var old := size
	var anchor := position.x
	if work_area.size.x > 0:
		anchor = anchored_x(position.x, old.x, width,
			work_area.position.x, work_area.size.x)
	size = Vector2i(width, height)
	position.x = anchor
	if work_area.size.x > 0 and work_area.size.y > 0:
		_clamp_to_work(work_area)
	# A label's minimum size can settle a frame later than this call; that late
	# correction is `_settle_minimum_width`'s job, and it anchors the grow it
	# makes. Correcting twice inside this function is what used to drift.


# -- status ----------------------------------------------------------------


## Renders one `island.status` document. A missing or unreadable metric shows
## `--`, never a fabricated zero.
func apply_status(sample: Dictionary) -> void:
	status = sample.duplicate(true) if sample is Dictionary else {}
	_render()


## Renders one `island.balance` document. A failed query keeps the segment text
## at `余额 --` and colours it as a warning rather than hiding the problem.
func apply_balance(document: Dictionary) -> void:
	balance = document.duplicate(true) if document is Dictionary else {}
	if info_mode == "balance":
		_render()


## Re-renders the row when the primary segment's text would change.
##
## The key is the rendered text itself rather than the clock: the clock changes
## every minute, but the tier line only changes at a window boundary, and in every
## other mode the primary text does not depend on the time at all. Keying on the
## text means the row is rebuilt exactly when the capsule would look different.
func _render_clock() -> void:
	if not _built:
		return
	if info_mode == "balance" or info_mode == "custom":
		# Neither depends on the clock; a change arrives through `apply_*`.
		return
	var text := ""
	if info_mode == "balance_tier":
		text = pricing_tier_text(_now())
		# The tier is the one primary text that flips on its own schedule, so the
		# bounce hangs off this comparison rather than off the render: a sample
		# arriving with an unchanged tier must stay silent, and the very first
		# reading has no earlier tier to have switched from.
		if not _last_tier_key.is_empty() and text != _last_tier_key:
			notify_pricing_tier_changed()
		_last_tier_key = text
	else:
		var now := _now()
		text = format_clock(int(now.get("hour", 0)), int(now.get("minute", 0)))
	if text == _last_clock_key:
		return
	_last_clock_key = text
	_render()


func _now() -> Dictionary:
	if now_clock.is_valid():
		var value: Variant = now_clock.call()
		if value is Dictionary:
			return value
	var moment := Time.get_datetime_dict_from_system()
	# Godot's datetime dict uses 0 = Sunday, the same convention this window's
	# pricing helper expects.
	return {"hour": int(moment.hour), "minute": int(moment.minute),
		"weekday": int(moment.weekday)}


# -- formatting -------------------------------------------------------------


static func format_clock(hour: int, minute: int) -> String:
	return "%02d:%02d" % [clampi(hour, 0, 23), clampi(minute, 0, 59)]


## CPU/memory percentage: `0%`, `61%`, `999%`. Anything unreadable is `--`.
## Values are rounded, not clamped, so an impossible reading looks wrong instead
## of being silently pinned to 100.
static func format_percent(value: Variant) -> String:
	var number: Variant = _finite(value)
	if number == null:
		return UNKNOWN_TEXT
	return "%d%%" % int(round(float(number)))


## Bytes per second as a compact token, on the reference implementation's ladder.
static func format_rate(value: Variant) -> String:
	var number: Variant = _finite(value)
	if number == null:
		return UNKNOWN_TEXT
	var rate := maxf(0.0, float(number))
	var mib := 1024.0 * 1024.0
	var gib := mib * 1024.0
	if rate < 1024.0:
		return "%dB" % int(round(rate))
	if rate < mib:
		return "%dK" % int(round(rate / 1024.0))
	if rate < 100.0 * mib:
		return "%.1fM" % (rate / mib)
	if rate < gib:
		return "%dM" % int(round(rate / mib))
	if rate < 100.0 * gib:
		return "%.1fG" % (rate / gib)
	return "%dG" % int(round(rate / gib))


## ``23ms``; a lost or unmeasured probe is ``--``.
static func format_latency(value: Variant, lost := false) -> String:
	if lost:
		return UNKNOWN_TEXT
	var number: Variant = _finite(value)
	if number == null:
		return UNKNOWN_TEXT
	return "%dms" % int(round(maxf(0.0, float(number))))

## The network segment, fixed at three five-column slots so a changing rate
## cannot resize the capsule.
static func format_network_slot(down: Variant, up: Variant, latency: Variant = null) -> String:
	var d := format_rate(down).rpad(5)
	var u := format_rate(up).rpad(5)
	var l := format_latency(latency).rpad(5)
	return "↓%s ↑%s %s" % [d, u, l]


## Debit and credit only: the compact form kept for callers that predate latency.
static func format_network(down: Variant, up: Variant) -> String:
	return "↓%s ↑%s" % [format_rate(down), format_rate(up)]


static func format_fps(value: Variant) -> String:
	var number: Variant = _finite(value)
	if number == null:
		return UNKNOWN_TEXT
	var frames := float(number)
	if frames < 0.0:
		return UNKNOWN_TEXT
	var rounded := int(round(frames))
	if rounded > 9999:
		return "9999+"
	return "%d" % rounded


static func _finite(value: Variant) -> Variant:
	if value == null or value is bool or value is String:
		return null
	if not (value is int or value is float):
		return null
	var number := float(value)
	if is_nan(number) or is_inf(number):
		return null
	return number


# -- balance and pricing ----------------------------------------------------


## The capsule's balance line: one number, no split (the split belongs in the card).
static func balance_primary_text(document: Dictionary) -> String:
	if not bool(document.get("ok", false)):
		return "余额 --"
	var text := String(document.get("text", ""))
	if text.is_empty():
		return "余额 --"
	# `余额 ¥12.34（充值 ¥10.00 / 赠送 ¥2.34）` is the card's long form; the
	# capsule shows only the total so the anchor stays one width.
	var cut := text.find("（")
	if cut > 0:
		return text.substr(0, cut)
	return text


## DeepSeek's pricing window in Beijing time: peak is 09:00-12:00 and 14:00-18:00
## Monday to Friday, excluding weekends. Everything else is idle.
##
## No holiday calendar ships with the engine, so a public holiday is treated as
## an ordinary weekday and a make-up working Saturday as a weekend — the same
## documented degradation as the reference implementation.
static func pricing_tier(hour: int, weekday: int) -> String:
	if weekday == 0 or weekday == 6:
		return "idle"
	var minute_of_day := hour * 60
	if (minute_of_day >= 9 * 60 and minute_of_day < 12 * 60) \
			or (minute_of_day >= 14 * 60 and minute_of_day < 18 * 60):
		return "peak"
	return "idle"


## ``空闲 → 09:00``: the tier the capsule is in, and when it changes.
##
## Computed locally: the pricing window is a calendar rule, so asking a server
## once a minute would be both slow and pointless.
static func pricing_tier_text(now: Dictionary) -> String:
	var hour := int(now.get("hour", 0))
	var weekday := int(now.get("weekday", 0))
	var tier := pricing_tier(hour, weekday)
	var label := "高峰" if tier == "peak" else "空闲"
	var next := next_tier_switch(hour, weekday)
	if next.is_empty():
		return label
	return "%s → %s" % [label, next]


## The next boundary where the tier flips, as `HH:MM`, `明天 09:00` or `下周一 09:00`.
##
## Boundaries are the four window edges plus midnight, which ends a Friday
## evening (or a weekend) into the weekend. The answer is the first boundary
## strictly after `hour` whose tier differs from the tier just before it, which
## is the definition of a switch — comparing against the current tier instead
## would skip a boundary that flips out and back inside one afternoon.
static func next_tier_switch(hour: int, weekday: int) -> String:
	for boundary in [9, 12, 14, 18]:
		if hour < boundary:
			var before := pricing_tier(boundary - 1, weekday)
			var after := pricing_tier(boundary, weekday)
			if before != after:
				return format_clock(boundary, 0)
	# Past the last window edge the next change is the following morning, except
	# that a Friday evening or a weekend waits for Monday.
	if weekday == 4 or weekday == 5 or weekday == 6:
		return "下周一 09:00"
	return "明天 09:00"


# -- placement --------------------------------------------------------------


## The default resting spot: 16 px inside the work area's top-right corner.
static func default_position(work: Rect2i, window_size: Vector2i) -> Vector2i:
	return Vector2i(
		work.position.x + maxi(0, work.size.x - window_size.x - EDGE_MARGIN),
		work.position.y + EDGE_MARGIN)


func open(work: Rect2i) -> void:
	_ensure_nodes()
	read_config()
	work_area = work
	# Measure first: `_render` sets the capsule's final width, and the strip
	# geometry depends on it. Docking before the first render would collapse a
	# 120 px placeholder into a strip of the wrong length.
	_render()
	var saved: Variant = _config.get("placement")
	if saved is Dictionary:
		position = placement_to_position(saved, work, size)
	else:
		position = default_position(work, size)
	if dock_edge != "none" and edge_dock:
		_enter_dock(dock_edge, work)
	else:
		_mode = "normal"
		_apply_normal_geometry()
	_clamp_to_work(work)
	visible = true


## Normalized top-left corner, the same resolution-independent form the pet's
## own placement uses, so a smaller screen keeps the capsule inside the work area.
func placement_from_position(work: Rect2i) -> Dictionary:
	return {
		"x": clampf(float(position.x - work.position.x) / maxf(1.0, float(work.size.x)), 0.0, 1.0),
		"y": clampf(float(position.y - work.position.y) / maxf(1.0, float(work.size.y)), 0.0, 1.0),
	}


static func placement_to_position(saved: Dictionary, work: Rect2i, window_size: Vector2i) -> Vector2i:
	var x := clampf(float(saved.get("x", 1.0)), 0.0, 1.0)
	var y := clampf(float(saved.get("y", 0.0)), 0.0, 1.0)
	return Vector2i(
		work.position.x + int(round(x * work.size.x)),
		work.position.y + int(round(y * work.size.y)))


func _clamp_to_work(work: Rect2i) -> void:
	position = Vector2i(
		clampi(position.x, work.position.x,
			maxi(work.position.x, work.position.x + work.size.x - size.x)),
		clampi(position.y, work.position.y,
			maxi(work.position.y, work.position.y + work.size.y - size.y)))


# -- dock -------------------------------------------------------------------


## The edge whose distance is within the threshold and smallest, or `none`.
##
## All four edges are equal-weighted and the nearest wins, so a user whose top
## edge is occupied by a system bar can still dock left, right or bottom.
static func dock_edge_for(rect: Rect2i, work: Rect2i, threshold := DOCK_THRESHOLD) -> String:
	if work.size.x <= 0 or work.size.y <= 0:
		return "none"
	var distances := {
		"top": absi(rect.position.y - work.position.y),
		"bottom": absi(work.position.y + work.size.y - (rect.position.y + rect.size.y)),
		"left": absi(rect.position.x - work.position.x),
		"right": absi(work.position.x + work.size.x - (rect.position.x + rect.size.x)),
	}
	var edge := "none"
	var best := threshold + 1
	for key in ["top", "bottom", "left", "right"]:
		if int(distances[key]) <= best:
			best = int(distances[key])
			edge = key
	return edge if best <= threshold else "none"


## The strip's rect once docked: squeezed on a horizontal edge, a short bar
## centred vertically on a vertical one.
##
## The vertical bar centres on the window's real middle (`position.y + height/2`),
## not on a rounded centre: the two differ by 1 px on an even height, and the
## slide-out animation would drift the strip by 1 px on every cycle.
static func strip_rect_for(rect: Rect2i, edge: String, work: Rect2i) -> Rect2i:
	if work.size.x <= 0 or work.size.y <= 0:
		return rect
	# All four edges collapse to the same short strip. A top/bottom dock used to
	# keep the capsule's full width, so dragging a wide capsule to the top edge
	# turned it into a 900 px bar across the desktop — the one direction that did
	# not look like a docked island at all. The long axis is `STRIP_LENGTH` on
	# every edge, and the short axis is `STRIP_THICKNESS`.
	if edge == "top" or edge == "bottom":
		var length_x := mini(STRIP_LENGTH, work.size.x)
		var center_x := rect.position.x + int(rect.size.x / 2.0)
		var x := clampi(center_x - int(length_x / 2.0), work.position.x,
			maxi(work.position.x, work.position.x + work.size.x - length_x))
		var strip_y := work.position.y if edge == "top" \
			else work.position.y + work.size.y - STRIP_THICKNESS
		return Rect2i(x, strip_y, length_x, STRIP_THICKNESS)
	if edge == "left" or edge == "right":
		var length := mini(STRIP_LENGTH, work.size.y)
		var center_y := rect.position.y + int(rect.size.y / 2.0)
		var y := clampi(center_y - int(length / 2.0), work.position.y,
			maxi(work.position.y, work.position.y + work.size.y - length))
		var x := work.position.x if edge == "left" \
			else work.position.x + work.size.x - STRIP_THICKNESS
		return Rect2i(x, y, STRIP_THICKNESS, length)
	return rect


## The strip's artwork, derived from the strip's rect.
##
## Two pieces, both sized from the rect and the edge:
##
## - `line`: the accent band along the *inner* edge, the one facing the desktop.
##   A top dock paints it at the bottom of the strip, a left dock at the right
##   side. It is `STRIP_LINE_PX` thick at rest and `STRIP_LINE_HOVER_PX` while
##   the pointer is on the strip, because "visible" and "noticed" are two weights.
## - `ticks`: one hairline per segment folded into the capsule's `+N` chip, spread
##   along the long axis. They say how much is waiting in the card, which is the
##   only thing a 16 px strip can honestly report.
##
## The rects are relative to the strip's own top-left corner, which is the space
## `_strip_art` covers (the window *is* the strip when docked). A strip too short
## for the insets returns empty rects rather than clamped slivers. Static so the
## geometry can be asserted without a window.
static func strip_art_rects(strip: Rect2i, edge: String, folded: int,
		hover := false) -> Dictionary:
	var empty := {"line": Rect2i(), "ticks": []}
	if strip.size.x <= 0 or strip.size.y <= 0:
		return empty
	var horizontal := edge == "top" or edge == "bottom"
	var thickness := STRIP_LINE_HOVER_PX if hover else STRIP_LINE_PX
	var length := strip.size.x if horizontal else strip.size.y
	var span := length - STRIP_LINE_INSET * 2
	if span <= 0:
		return empty
	var line: Rect2i
	if horizontal:
		var y := strip.size.y - thickness if edge == "top" else 0
		line = Rect2i(STRIP_LINE_INSET, y, span, thickness)
	else:
		var x := strip.size.x - thickness if edge == "left" else 0
		line = Rect2i(x, STRIP_LINE_INSET, thickness, span)
	# Fold counts are small (the chip only ever collects metrics), but a narrow
	# strip still must not turn its ticks into a solid block: above this capacity
	# the strip shows the first `capacity` and the chip's number carries the rest.
	var capacity := maxi(1, int(span / float(STRIP_TICK_MIN_SPACING)))
	var ticks: Array = []
	var visible := mini(maxi(0, folded), capacity)
	for index in visible:
		var centre := STRIP_LINE_INSET + span * (float(index) + 0.5) / float(visible)
		if horizontal:
			ticks.append(Rect2i(int(centre), STRIP_DIVIDER_INSET, STRIP_DIVIDER_PX,
				strip.size.y - STRIP_DIVIDER_INSET * 2))
		else:
			ticks.append(Rect2i(STRIP_DIVIDER_INSET, int(centre),
				strip.size.x - STRIP_DIVIDER_INSET * 2, STRIP_DIVIDER_PX))
	return {"line": line, "ticks": ticks}


## The capsule's rect when it slides out of a docked strip.
static func docked_capsule_rect_for(strip: Rect2i, edge: String, work: Rect2i,
		capsule_size: Vector2i) -> Rect2i:
	if edge == "top":
		return Rect2i(strip.position.x, work.position.y, capsule_size.x, capsule_size.y)
	if edge == "bottom":
		return Rect2i(strip.position.x,
			work.position.y + work.size.y - capsule_size.y, capsule_size.x, capsule_size.y)
	if edge == "left":
		var y := clampi(strip.position.y + int(strip.size.y / 2.0) - int(capsule_size.y / 2.0),
			work.position.y,
			maxi(work.position.y, work.position.y + work.size.y - capsule_size.y))
		return Rect2i(work.position.x, y, capsule_size.x, capsule_size.y)
	if edge == "right":
		var y := clampi(strip.position.y + int(strip.size.y / 2.0) - int(capsule_size.y / 2.0),
			work.position.y,
			maxi(work.position.y, work.position.y + work.size.y - capsule_size.y))
		return Rect2i(work.position.x + work.size.x - capsule_size.x, y,
			capsule_size.x, capsule_size.y)
	return Rect2i(strip.position, capsule_size)


## Leaves the docked state and puts the capsule back where it can be used.
##
## The strip's own rect tells the capsule where to return: sliding out from it
## keeps the capsule at the edge the user docked it to, which is where they last
## chose to have it. `dock_edge` is cleared too, so a later re-open does not
## silently re-dock.
func _release_dock() -> void:
	_hover_peek = false
	_dock_back_due = 0
	_strip_lit_due = 0
	_strip_hover = false
	if _strip_rect.size.x > 0:
		var work := _current_work_area()
		var capsule_size := Vector2i(maxi(MIN_WIDTH, row_width(compose_segments(), _measure)),
			CAPSULE_HEIGHT + CAPSULE_INSET * 2)
		var rect := docked_capsule_rect_for(_strip_rect, dock_edge, work, capsule_size)
		size = rect.size
		position = rect.position
	_strip_rect = Rect2i()
	_mode = "normal"
	dock_edge = "none"
	_apply_normal_geometry()
	_render()


func is_docked() -> bool:
	return _mode == "docked"


func _enter_dock(edge: String, work: Rect2i) -> void:
	if not DOCK_EDGES.has(edge) or edge == "none":
		_mode = "normal"
		_apply_normal_geometry()
		return
	_mode = "docked"
	_hover_peek = false
	_dock_back_due = 0
	_strip_hover = false
	# A drag can end with the pointer still inside the old capsule; the hover
	# scale no longer applies once the capsule is a strip.
	_panel_hovered = false
	dock_edge = edge
	var strip := strip_rect_for(Rect2i(position, size), edge, work)
	_strip_rect = strip
	size = strip.size
	position = strip.position
	_apply_strip_visual(true)


func _apply_normal_geometry() -> void:
	_panel_hovered = false
	_apply_strip_visual(false)
	_hover_light(false)


func _apply_strip_visual(strip: bool) -> void:
	if not _built:
		return
	panel.visible = true
	# The strip is the window itself, so the slab fills it: a panel still inset
	# by `CAPSULE_INSET` on both sides would be a 4 px sliver inside a 16 px
	# strip, and the strip would read as empty no matter what is drawn on it.
	panel.offset_top = 0 if strip else CAPSULE_INSET
	panel.offset_bottom = 0 if strip else -CAPSULE_INSET
	for child in row.get_children():
		child.visible = not strip
	_strip_art.visible = strip
	if strip:
		_update_strip_art()


## Rebuilds the strip's line and fold hairlines from `_strip_rect`.
##
## The node tree is reused rather than recreated: only the counts change, and a
## sample arriving once a second must not churn nodes on a window that is 16 px
## tall. The hairlines are keyed by the strip's size, edge and fold count, so a
## hover or an unchanged sample repaints colours and touches no nodes.
func _update_strip_art() -> void:
	if not _built or _strip_art == null:
		return
	# `strip_art_rects` returns rects in the strip's local space (it reads the
	# rect's size, not its screen origin), which is exactly the space `_strip_art`
	# covers: when docked the window *is* the strip. No coordinate is written
	# down that did not come from `_strip_rect`.
	var rects := strip_art_rects(_strip_rect, dock_edge,
		_folded_ids.size(), _strip_hover)
	var line: Rect2i = rects["line"]
	_strip_line.color = _strip_line_color()
	_strip_line.position = Vector2(line.position)
	_strip_line.size = Vector2(line.size)
	_strip_line.visible = line.size.x > 0 and line.size.y > 0
	# The ticks depend only on the strip's size and the fold count, never on the
	# hover: keying on both means a sample that leaves the fold set alone costs
	# no node work, while a hover only repaints the line.
	var key := "%d:%d:%s:%d" % [_strip_rect.size.x, _strip_rect.size.y, dock_edge,
		_folded_ids.size()]
	if key == _strip_tick_key:
		for tick in _strip_ticks:
			(tick as ColorRect).color = _strip_tick_color()
		return
	_strip_tick_key = key
	for tick in _strip_ticks:
		_strip_art.remove_child(tick)
		tick.queue_free()
	_strip_ticks = []
	for raw in rects["ticks"]:
		var span: Rect2i = raw
		var tick := ColorRect.new()
		tick.color = _strip_tick_color()
		tick.position = Vector2(span.position)
		tick.size = Vector2(span.size)
		tick.mouse_filter = Control.MOUSE_FILTER_IGNORE
		_strip_art.add_child(tick)
		_strip_ticks.append(tick)


## The accent line's colour: the live accent swatch, dimmed at rest and at full
## strength while the pointer is over the strip.
##
## The lit state is what `_on_mouse_entered` paints before it hands the window
## over to the capsule, so it is visible for exactly the frames up to that
## hand-over. Keeping the rule here — rather than branching in the caller — means
## a future peek-less dock (a strip that stays put under the pointer) already
## lights up correctly.
func _strip_line_color() -> Color:
	var swatch := accent_color()
	swatch.a = 1.0 if _strip_hover else STRIP_LINE_REST_ALPHA
	return swatch


## The fold hairlines' colour: the style's divider tone, which is what the same
## rule already uses inside the capsule.
func _strip_tick_color() -> Color:
	return theme_palette()["divider"]


# -- hover ------------------------------------------------------------------

## The hover acknowledgement, as a colour change rather than a size change.
##
## This used to scale the panel to 1.02. A pointer crossing the capsule on its way
## somewhere else made the island visibly grow and shift, which reads as the
## island moving away from the mouse — and because the capsule is always-on-top at
## the top of the screen, that happened constantly, not on purpose. Scaling a
## `PRESET_FULL_RECT` panel also pushes its own content past the window edges, so
## the effect was never as clean as 2% suggests.
##
## Brightening the slab is the same "I see you" without touching geometry: the
## window keeps its rect, so nothing can appear to flee a moving pointer.
func _hover_light(on: bool) -> void:
	if not _built or not hover_feedback or _panel_style == null:
		return
	if _pulse_tween != null and _pulse_tween.is_valid():
		_pulse_tween.kill()
	if _scale_tween != null and _scale_tween.is_valid():
		_scale_tween.kill()
	var palette := theme_palette()
	var target: Color = palette["background"]
	if on:
		# Lifting the background a few percent towards its own text colour is
		# enough to register at a glance on both the dark and the light style.
		target = target.lightened(HOVER_LIGHTEN)
	_panel_style.bg_color = target
	if _glass_sheen != null:
		# The resting alpha is what `restyle` sets; the lit state lifts it. Both go
		# through the same clamp so the opacity setting keeps applying to whatever
		# the pointer is doing.
		var rest := 0.55 * IslandTheme.clamp_opacity(opacity)
		_glass_sheen.color = Color(1, 1, 1, minf(1.0, rest + 0.12) if on else rest)


func _on_mouse_entered() -> void:
	if _mode == "docked" and not _hover_peek and _strip_lit_due == 0:
		# The strip is only 16 px tall, so the pointer entering it is itself the
		# signal that the line should come to full strength. The payload lights the
		# strip now and schedules the hand-over a beat later: `_slide_out` hides
		# `_strip_art` in the same call, so doing both in one frame would paint a
		# colour that is never drawn.
		_strip_hover = true
		_update_strip_art()
		_strip_lit_due = Time.get_ticks_msec() + STRIP_LIT_MS
		return
	# Hover feedback is optional and off by default: an ambient capsule that keeps
	# perfectly still is what most users want, and growing under a resting pointer
	# is distracting on a large screen.
	if _mode != "docked" and hover_feedback:
		_panel_hovered = true
		_hover_light(true)


func _on_mouse_exited() -> void:
	if _mode != "docked":
		_panel_hovered = false
		if hover_feedback:
			_hover_light(false)
		return
	# Docked: clearing `_hover_peek` here would fold the capsule back while the
	# pointer is still over the slid-out body, which immediately re-opens the peek
	# and produces a 1 s oscillation. `_process` re-checks the real pointer
	# position instead, so the fold only happens once the pointer has left.
	_dock_back_due = 0
	_strip_hover = false
	# Only the line's colour changes, and only when the strip is still the visible
	# face: with the peek open the artwork is hidden and this is a no-op.
	if _strip_art != null and _strip_art.visible:
		_update_strip_art()


# -- events -----------------------------------------------------------------


## A chat reply has arrived: pulse the capsule once when event effects are on.
##
## `main.gd` owns the moment (it sees the assistant's reply before anything else
## does); this window owns how a pulse looks, so the rule cannot drift between
## the signal's source and the animation. With `event_effects` off this is a
## pure no-op: no tween, no scale change, not even a counter bump.
func notify_reply_arrived() -> void:
	_event_pulse()


## The pricing tier flipped between peak and idle: the same pulse as a reply.
## Kept as its own method so the caller reads as the event, not as the mechanism.
func notify_pricing_tier_changed() -> void:
	_event_pulse()


## One short scale-up and back on the capsule's slab.
##
## Scaling `panel` rather than the window because a native window has no scale
## property, and the panel is the slab the eye reads as "the island". The tween
## is replaced rather than stacked: two pulses arriving together must look like
## one pulse, not like a taller one.
func _event_pulse() -> void:
	if not event_effects or not _built:
		return
	_pulse_count += 1
	var base := _pulse_base_scale()
	panel.pivot_offset = Vector2(panel.size.x / 2.0, panel.size.y / 2.0)
	if _pulse_tween != null and _pulse_tween.is_valid():
		_pulse_tween.kill()
		panel.scale = Vector2.ONE * base
	_pulse_tween = create_tween()
	_pulse_tween.tween_property(panel, "scale",
		Vector2(EVENT_PULSE_SCALE, EVENT_PULSE_SCALE) * base,
		EVENT_PULSE_SECONDS * 0.4)
	_pulse_tween.tween_property(panel, "scale", Vector2.ONE * base,
		EVENT_PULSE_SECONDS * 0.6)


## The scale a pulse returns the panel to. Always one now: hover no longer scales
## the panel, so a pulse has no hovered base to preserve and cannot cancel one.
func _pulse_base_scale() -> float:
	return 1.0


## Whether the pointer is inside either part of a docked island.
##
## Membership is tested against the two real rects rather than their bounding box:
## a left/right strip is 64 px tall while the slid-out capsule is 56, so a box
## would leave a dead band the pointer could sit in forever, oscillating between
## "inside" and "outside".
func _cursor_in_hover_zone() -> bool:
	if _mode != "docked":
		return false
	var cursor: Variant = DisplayServer.mouse_get_position()
	if hover_cursor.is_valid():
		# Tests inject the pointer; a headless run has no real mouse and would
		# otherwise report "outside" no matter where the hover zone is.
		cursor = hover_cursor.call()
	if not (cursor is Vector2i):
		return false
	if Rect2i(position, size).has_point(cursor):
		return true
	if _strip_rect.size.x > 0 and _strip_rect.has_point(cursor):
		return true
	return false


## Puts the capsule back on screen beside its docked strip.
func _slide_out() -> void:
	var work := _current_work_area()
	# Remember the strip where it really is, not where the capsule is now: the
	# capsule has already moved away from the strip by the time this runs.
	var strip := _strip_rect if _strip_rect.size.x > 0 else Rect2i(position, size)
	# The row was never built while the strip was showing, so build it now — the
	# width has to be known before the capsule's place can be computed. Sizing is
	# skipped: `_fit_width` refuses while docked, and the rect below sets the
	# size from the strip's own geometry.
	_render_row(false)
	var capsule_size := Vector2i(maxi(MIN_WIDTH, row_width(_visible_segments, _measure)),
		CAPSULE_HEIGHT + CAPSULE_INSET * 2)
	var rect := docked_capsule_rect_for(strip, dock_edge, work, capsule_size)
	_strip_rect = strip
	size = rect.size
	position = rect.position
	_apply_strip_visual(false)


func _dock_back() -> void:
	_hover_peek = false
	_dock_back_due = 0
	_strip_lit_due = 0
	# The fold only runs once the pointer has been outside the hover zone for
	# `DOCK_BACK_MS`, so the strip comes back unlit.
	_strip_hover = false
	var work := _current_work_area()
	var strip := _strip_rect if _strip_rect.size.x > 0 \
		else strip_rect_for(Rect2i(position, size), dock_edge, work)
	_strip_rect = strip
	size = strip.size
	position = strip.position
	_apply_strip_visual(true)


# -- dragging and clicking --------------------------------------------------

## Whether the left button is currently held on this capsule.
##
## Without it, `drag_to` compared every mouse-move against `_press_at`, which
## starts at (0,0) — so any pointer move anywhere near the capsule was "10 px
## from the origin" and turned into a drag. On screen that looked like the island
## running away from the pointer: crossing it moved it by the full distance the
## cursor travelled. A drag can only start from a press.
var _pressed := false
## Starts a press. A press that never travels `DRAG_THRESHOLD` is a click.
func begin_drag(cursor: Vector2i) -> void:
	_dragging = false
	_pressed = true
	_press_at = cursor
	_drag_origin = position
	_drag_offset = cursor - position


func drag_to(cursor: Vector2i) -> void:
	if _dragging:
		_move_to(cursor - _drag_offset)
		return
	# No press, no drag: this is the pointer passing over the capsule.
	if not _pressed:
		return
	if (cursor - _press_at).length() >= DRAG_THRESHOLD:
		_dragging = true
		# A drag cancels the docked strip: the user is choosing a new place.
		if _mode == "docked":
			_leave_dock_for_drag()
			# The grab was on a 16 px sliver; the capsule is now much larger, so
			# the old offset would put its top-left corner on the pointer and the
			# capsule would land half a screen away from where it was grabbed.
			_drag_offset = Vector2i(size.x / 2, size.y / 2)
		_move_to(cursor - _drag_offset)
		# Announced after the geometry is settled so a listener that closes the
		# card cannot observe a half-moved capsule.
		drag_started.emit()


## Moves the capsule so the pointer keeps its grab point, while staying inside
## the work area.
##
## Clamping *during* the drag, not just on release, is what makes the capsule
## show where it will land: without it the pointer reaches the screen edge with
## 150 px of capsule still off-screen, and the release then jumps the capsule
## back. A clamped drag stops at the edge instead — the same place the drop puts
## it — and follows again as soon as the pointer comes back, because the offset
## is never rewritten.
func _move_to(target: Vector2i) -> void:
	var work := work_area
	if work.size.x <= 0 or work.size.y <= 0:
		work = _current_work_area()
		work_area = work
	if work.size.x <= 0 or work.size.y <= 0:
		position = target
		return
	position = Vector2i(
		clampi(target.x, work.position.x,
			maxi(work.position.x, work.position.x + work.size.x - size.x)),
		clampi(target.y, work.position.y,
			maxi(work.position.y, work.position.y + work.size.y - size.y)))


## Turns a docked strip back into a draggable capsule.
##
## The strip is `STRIP_THICKNESS` wide, so a drag that started from it used to
## move a 16 px sliver until the release restored the capsule — the user dragged
## something that looked nothing like what they would drop.
func _leave_dock_for_drag() -> void:
	_mode = "normal"
	dock_edge = "none"
	_apply_strip_visual(false)
	var capsule := Vector2i(
		maxi(MIN_WIDTH, row_width(_visible_segments, _measure)),
		CAPSULE_HEIGHT + CAPSULE_INSET * 2)
	_strip_rect = Rect2i()
	size = capsule


## Ends a press. Returns `true` when it settled as a drag (and therefore not a
## click). A release near an edge docks the capsule when `edge_dock` is on.
func end_drag(work := Rect2i()) -> bool:
	var was_dragging := _dragging
	_dragging = false
	_pressed = false
	if work.size.x > 0 and work.size.y > 0:
		work_area = work
		if was_dragging:
			_clamp_to_work(work)
			var edge := "none"
			if edge_dock:
				edge = dock_edge_for(Rect2i(position, size), work)
			_config["placement"] = placement_from_position(work)
			_queue_save()
			position_settled.emit(position)
			if edge != "none":
				_enter_dock(edge, work)
			else:
				_mode = "normal"
				dock_edge = "none"
				_apply_normal_geometry()
			if edge != String(_config.get("dock_edge", "none")):
				_config["dock_edge"] = edge
				dock_edge_changed.emit(edge)
		else:
			_resolve_click()
	else:
		position_settled.emit(position)
		if not was_dragging:
			_resolve_click()
	return was_dragging


func _resolve_click() -> void:
	if _mode == "docked" and not _hover_peek:
		# A click on the resting strip slides the capsule out; the next click on
		# that capsule follows the configured action.
		_hover_peek = true
		_slide_out()
		return
	# Docked-but-peeked is a capsule on screen like any other, so a click on it
	# must act instead of sliding it out a second time. Treating it as "still
	# docked" swallowed every click made during a hover peek.
	clicked.emit()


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
	if motion != null:
		drag_to(DisplayServer.mouse_get_position())


func _current_work_area() -> Rect2i:
	var screen_id := maxi(0, DisplayServer.get_primary_screen())
	return DisplayServer.screen_get_usable_rect(screen_id)


# -- persistence ------------------------------------------------------------


## Reads a previously saved position and dock edge. A missing or broken file
## leaves every default in place: the island is ambient, so it must never fail
## to appear over a bad config.
func read_config() -> void:
	if config_path.is_empty() or not FileAccess.file_exists(config_path):
		return
	var raw := FileAccess.get_file_as_string(config_path)
	if raw.is_empty():
		return
	# `JSON.parse_string` prints an engine error for malformed input. The island
	# is ambient, so a hand-edited file must degrade to defaults silently rather
	# than spam the console on every launch — hence the instance API plus an
	# explicit error check instead of the convenience function.
	var json := JSON.new()
	if json.parse(raw) != OK:
		return
	var parsed: Variant = json.data
	if not parsed is Dictionary:
		return
	_config = parsed
	var saved_dock: Variant = _config.get("dock_edge")
	if saved_dock is String and DOCK_EDGES.has(saved_dock):
		dock_edge = saved_dock


## Writes the current placement and dock edge. Called 300 ms after the last
## change so a drag does not write the file on every mouse motion.
func write_config(work := Rect2i()) -> bool:
	if config_path.is_empty():
		return false
	if work.size.x > 0 and work.size.y > 0:
		_config["placement"] = placement_from_position(work)
	_config["dock_edge"] = dock_edge
	var file := FileAccess.open(config_path, FileAccess.WRITE)
	if file == null:
		return false
	file.store_string(JSON.stringify(_config))
	file.close()
	return true


func _queue_save() -> void:
	_save_due = Time.get_ticks_msec() + 300


# -- settings ---------------------------------------------------------------


## Applies the `island` settings group. Only the keys this window owns are read;
## `metrics` is re-rendered because its order is the display order.
func apply_settings(group: Dictionary) -> void:
	show_info = bool(group.get("show_info", true))
	show_status = bool(group.get("show_status", true))
	info_mode = String(group.get("info_mode", "time"))
	custom_text = String(group.get("custom_text", ""))
	click_action = String(group.get("click_action", "expand"))
	hidden_chat = bool(group.get("hidden_chat", true))
	edge_dock = bool(group.get("edge_dock", true))
	hover_feedback = bool(group.get("hover_feedback", true))
	card_enabled = bool(group.get("card_enabled", true))
	event_effects = bool(group.get("event_effects", true))
	var next_style := String(group.get("style", "dark"))
	if IslandTheme.is_style(next_style):
		style = next_style
	var next_accent := String(group.get("accent", "blue"))
	if IslandTheme.ACCENTS.has(next_accent):
		accent = next_accent
	opacity = IslandTheme.clamp_opacity(float(group.get("opacity", 1.0)))
	# Turning hover feedback off has to undo a lit slab that is already applied,
	# otherwise the capsule stays brightened until the pointer passes over it
	# again. Hover no longer scales the panel, so the panel's scale is left alone.
	if not hover_feedback and _built:
		_hover_light(false)
	var saved_dock := String(group.get("dock_edge", "none"))
	if DOCK_EDGES.has(saved_dock):
		dock_edge = saved_dock
	var next: Variant = group.get("metrics")
	if next is Array:
		metric_ids = _configured_from(next)
	else:
		# The same fallback as `metric_ids`' own initial value: a document with no
		# metrics key shows the one segment that is still sampled. It used to list
		# cpu/mem/gpu, which `_configured_from` would then filter out — correct in
		# effect but inconsistent with the field's declared default, and the sort
		# of drift that turns into a bug when someone reads one and copies it.
		metric_ids = ["network"]
	_last_clock_key = ""
	if _built:
		# Switching edge docking off has to release a capsule that is already
		# docked: leaving it as a strip while the switch reads "off" would look
		# like the setting did nothing.
		if not edge_dock and _mode == "docked":
			_release_dock()
		# Appearance changes repaint the slab and rebuild the row, because every
		# text node carries the palette tone it was created with.
		restyle()
		_render()


func _configured_from(value: Array) -> Array:
	var result: Array = []
	for item in value:
		var key := String(item)
		if not METRIC_ORDER.has(key) or result.has(key):
			continue
		result.append(key)
	return result


func metric_visible(id: String) -> bool:
	return _configured_metrics().has(id)


func set_metric_visible(id: String, value: bool) -> void:
	if not METRIC_ORDER.has(id):
		return
	var current := _configured_metrics()
	if value and not current.has(id):
		current.append(id)
	elif not value and current.has(id):
		current.erase(id)
	metric_ids = current
	if _built:
		_render()
	metrics_changed.emit(_configured_metrics())


func set_metrics(next: Array) -> void:
	metric_ids = _configured_from(next)
	if _built:
		_render()
	metrics_changed.emit(_configured_metrics())


## Backwards-compatible segment switch used by older callers and tests.
func set_segment_visible(name: String, value: bool) -> void:
	if name == "time":
		show_info = value
		if _built:
			_render()
		return
	set_metric_visible(name, value)


func segment_visible(name: String) -> bool:
	if name == "time":
		return show_info
	return metric_visible(name)
