extends Window
## The island's expand card: metric detail plus the app's three shortcuts.
##
## It is a separate window rather than a control inside the capsule, because the
## capsule is deliberately as small as its row needs and resizing it would move
## the strip it docks into. A card below the capsule keeps both geometries
## independent: the capsule can be resized by a new reading without dragging the
## card along.
##
## Four regions, top to bottom (the reference implementation's layout):
##
## 1. overview   primary reading, the pricing tier, a status dot and its word
## 2. metrics    one row per metric: name, value, then unit · source · age
## 3. message    the most recent chat line, clipped to two lines
## 4. actions    显隐桌宠 / 聊天 / 设置
##
## Width is `max(capsule width, widest declared row + margins)` clamped into
## [340, 420], and the row width is measured from the segments' declared samples,
## never from a current reading — the same discipline as the capsule, so a value
## changing never resizes the card either.

## Emitted when the user picks one of the three actions.
signal action_requested(action: String)

const CARD_WIDTH := 340
const CARD_WIDTH_MAX := 420
const CARD_MARGIN_X := 16
const CARD_MARGIN_TOP := 10
const CARD_MARGIN_BOTTOM := 12
## Gap between one of the card's four groups and the divider on either side of
## it, matching the reference card's section rhythm.
const SECTION_GAP := 10
## Gap between two lines inside the same group.
const LINE_GAP := 3
const CARD_COL_GAP := 8
const CARD_NAME_COL_MAX := 44
const CARD_DETAIL_MIN_PX := 96
const CARD_ROW_PAD_Y := 2
const CARD_MESSAGE_LINES := 2
const BUTTON_HEIGHT := 28
const BUTTON_RADIUS := 14
## The card folds itself away after this long without the cursor on it.
const AUTO_COLLAPSE_MS := 15000
## How long the card takes to slide out from the capsule.
const SLIDE_SECONDS := 0.18

const BACKGROUND := Color(0.11, 0.12, 0.15, 0.96)
const BORDER := Color(1, 1, 1, 0.18)
const TITLE_COLOR := Color(0.97, 0.98, 1.0, 1.0)
const BODY_COLOR := Color(0.78, 0.82, 0.89, 1.0)
const MUTED_COLOR := Color(0.62, 0.66, 0.74, 1.0)
const DIVIDER_COLOR := Color(1, 1, 1, 0.12)
const STATUS_OK := Color(0.30, 0.86, 0.52, 1.0)
const STATUS_BUSY := Color(0.94, 0.71, 0.30, 1.0)
const ALERT_COLOR := Color(0.95, 0.47, 0.48, 1.0)

const TITLE_FONT_SIZE := 14
const VALUE_FONT_SIZE := 13
const BODY_FONT_SIZE := 11
const NAME_FONT_SIZE := 12
const ACTION_FONT_SIZE := 12

## Human-readable name per metric, for the card's first column. The capsule has
## no label for the network segment (its arrows carry the meaning), so the card
## is the one place that spells it out.
##
## CPU, GPU and memory are gone with their sampler: the card lists what the
## capsule actually reads, and a row for a segment nothing samples would be a
## row that always says `--`.
const NAMES := {
	"network": "网络",
	"fps": "FPS",
}
const UNIT_FULL := {
	"network": "速率 KB/s",
	"fps": "帧每秒",
}
const SOURCE_TEXT := "本机采样"
## The worst-case age text, used for the detail column's width sample so the
## card does not resize as the ages tick up.
const AGE_SAMPLE := "00 秒前"
const UNAVAILABLE_NOTE := "该指标不可用"

var panel: PanelContainer
var _built := false
var status := {}
var capsule_width := 120
var pet_visible := true
var status_word := "空闲"
var primary_text := "09:05"
var tier_text := ""
var last_message := ""
## Metric ids the capsule folded into its `+N` chip. Their rows are still listed
## (the chip promises they are in here) and are marked as folded.
var folded_ids: Array = []
var measure_text: Callable = Callable()
var now_ms: Callable = Callable()

var _auto_collapse_due := 0
var _card_width := CARD_WIDTH
var _card_height := 0
## Signature of the contents currently built, so a re-`open_at` with unchanged
## content does not tear the tree down.
var _last_signature := ""


func _init() -> void:
	title = "Pet3D 灵动岛卡片"
	borderless = true
	always_on_top = true
	transparent_bg = true
	# The card carries three buttons, so it has to be clickable. Godot documents
	# `unfocusable` as "can't be focused nor interacted with", which would make
	# every button dead; nothing in the card accepts typing, so focusing it never
	# costs the user their keyboard.
	unfocusable = false
	size = Vector2i(CARD_WIDTH, 120)
	visible = false


func _ready() -> void:
	_ensure_nodes()
	# Closing the window (its X, or Alt+F4) has to actually hide the card: a
	# borderless window that ignores `close_requested` would leave the app
	# believing a card is on screen that the user saw disappear.
	close_requested.connect(close)


## Escape dismisses an open card.
##
## The card can take focus (`unfocusable` is false so its buttons work), which is
## what lets it receive this key. Escape is the keyboard user's only way out
## besides waiting out the collapse clock.
func _input(event: InputEvent) -> void:
	if not visible:
		return
	if event.is_action_pressed("ui_cancel"):
		close()
		get_viewport().set_input_as_handled()


func _process(_delta: float) -> void:
	if not visible:
		return
	if _auto_collapse_due > 0 and _now() >= _auto_collapse_due:
		_auto_collapse_due = 0
		close()


# -- construction -----------------------------------------------------------


func _ensure_nodes() -> void:
	if _built:
		return
	_built = true
	var style := StyleBoxFlat.new()
	style.bg_color = BACKGROUND
	style.set_corner_radius_all(18)
	style.border_color = BORDER
	style.set_border_width_all(1)
	style.content_margin_left = CARD_MARGIN_X
	style.content_margin_right = CARD_MARGIN_X
	style.content_margin_top = CARD_MARGIN_TOP
	style.content_margin_bottom = CARD_MARGIN_BOTTOM
	panel = PanelContainer.new()
	panel.add_theme_stylebox_override("panel", style)
	panel.set_anchors_preset(Control.PRESET_FULL_RECT)
	add_child(panel)
	panel.mouse_entered.connect(_on_mouse_entered)
	panel.mouse_exited.connect(_on_mouse_exited)


func _clear() -> void:
	for child in panel.get_children():
		panel.remove_child(child)
		child.queue_free()


# -- rendering --------------------------------------------------------------


## Rebuilds the card from the current status, primary text and message.
##
## Called on open and whenever the status changes while it is open, so the
## numbers stay live: the card is where the user looks to understand a reading,
## and a frozen value there would be worse than no card.
func refresh() -> void:
	_ensure_nodes()
	_last_signature = _content_signature()
	_clear()
	var rows := metric_rows()
	_card_width = card_width(rows)
	var column := VBoxContainer.new()
	column.add_theme_constant_override("separation", SECTION_GAP)
	panel.add_child(column)
	_column_nodes(column, rows)
	# Ask the tree how tall it is instead of predicting it from font metrics. A
	# prediction is always slightly off somewhere (a separator, a button's own
	# minimum, a label's line spacing) and being short clips the bottom — which is
	# the action row. The width is still declared: that is what keeps a changing
	# reading from resizing the card.
	_card_height = maxi(1, int(ceil(panel.get_combined_minimum_size().y)))
	size = Vector2i(_card_width, _card_height)
	if visible:
		_arm_auto_collapse()


func _column_nodes(column: VBoxContainer, rows: Array) -> void:
	# 1. Overview: the primary reading, the tier line, the status dot and word.
	var overview := VBoxContainer.new()
	overview.add_theme_constant_override("separation", LINE_GAP)
	column.add_child(overview)
	var primary := _label(primary_text, TITLE_FONT_SIZE, TITLE_COLOR)
	overview.add_child(primary)
	if not tier_text.is_empty():
		overview.add_child(_label(tier_text, BODY_FONT_SIZE, MUTED_COLOR))
	overview.add_child(_status_row())

	column.add_child(_divider())

	# 2. Metrics: name, value, then unit · source · age. They sit in their own
	# group: as direct children of the column they would be separated by the
	# section gap, so a four-row group would read as four groups.
	var metric_group := VBoxContainer.new()
	metric_group.add_theme_constant_override("separation", LINE_GAP)
	column.add_child(metric_group)
	if rows.is_empty():
		metric_group.add_child(_label("没有可显示的指标", BODY_FONT_SIZE, MUTED_COLOR))
	else:
		var widths := column_widths(rows)
		for row in rows:
			metric_group.add_child(_metric_row(row, widths))

	column.add_child(_divider())

	# 3. The most recent chat line, clipped.
	var message := last_message.strip_edges()
	if message.is_empty():
		message = "（暂无最近消息）"
	column.add_child(_label(message, BODY_FONT_SIZE, MUTED_COLOR))

	column.add_child(_divider())

	# 4. The three actions.
	column.add_child(_actions_row())


func _metric_row(row: Dictionary, widths: Array) -> Control:
	var line := HBoxContainer.new()
	line.add_theme_constant_override("separation", CARD_COL_GAP)
	var name_width := int(widths[0])
	var value_width := int(widths[1])
	var name := _label(String(row.get("name", "")), NAME_FONT_SIZE, BODY_COLOR)
	name.custom_minimum_size = Vector2i(name_width, 0)
	name.clip_text = true
	line.add_child(name)
	var value := _label(String(row.get("value", "")), VALUE_FONT_SIZE, TITLE_COLOR)
	value.custom_minimum_size = Vector2i(value_width, 0)
	value.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	line.add_child(value)
	var detail := _label(String(row.get("detail", "")), BODY_FONT_SIZE, MUTED_COLOR)
	detail.clip_text = true
	if String(row.get("note", "")) != "":
		detail.text = String(row.get("note", ""))
		detail.add_theme_color_override("font_color", ALERT_COLOR)
	line.add_child(detail)
	return line


func _status_row() -> Control:
	var line := HBoxContainer.new()
	line.add_theme_constant_override("separation", 6)
	var dot := ColorRect.new()
	dot.color = STATUS_BUSY if _busy() else STATUS_OK
	dot.custom_minimum_size = Vector2i(8, 8)
	dot.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	line.add_child(dot)
	line.add_child(_label(status_word, BODY_FONT_SIZE, BODY_COLOR))
	return line


func _actions_row() -> Control:
	var line := HBoxContainer.new()
	line.add_theme_constant_override("separation", 8)
	var labels := [
		["toggle_pet", "隐藏桌宠" if pet_visible else "显示桌宠"],
		["chat", "聊天"],
		["settings", "设置"],
	]
	for entry in labels:
		var button := Button.new()
		button.text = String(entry[1])
		button.custom_minimum_size = Vector2i(0, BUTTON_HEIGHT)
		button.add_theme_font_size_override("font_size", ACTION_FONT_SIZE)
		button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		var action := String(entry[0])
		button.pressed.connect(func(): _on_action(action))
		line.add_child(button)
	return line


func _label(text: String, font_size: int, color: Color) -> Label:
	var label := Label.new()
	label.text = text
	label.add_theme_font_size_override("font_size", font_size)
	label.add_theme_color_override("font_color", color)
	label.autowrap_mode = TextServer.AUTOWRAP_OFF
	return label


func _divider() -> ColorRect:
	var divider := ColorRect.new()
	divider.color = DIVIDER_COLOR
	divider.custom_minimum_size = Vector2i(0, 1)
	return divider


func _busy() -> bool:
	var entries: Variant = status.get("segments")
	if not entries is Dictionary:
		return false
	# The network segment is the one still sampled, so it is what "is there a
	# reading yet" means now. It used to be the CPU segment, which no longer
	# exists.
	var sample: Variant = (entries as Dictionary).get("network")
	if not sample is Dictionary:
		return false
	var state := String((sample as Dictionary).get("state", ""))
	return state != "ok" and state != ""


# -- measurement ------------------------------------------------------------


## One row per metric, in the configured order, from the status document.
##
## A metric the capsule folded away still gets a row: the card is exactly where
## the folded ones become visible, which is what the `+N` chip promises.
func metric_rows() -> Array:
	var rows: Array = []
	var entries: Variant = status.get("segments")
	if not entries is Dictionary:
		entries = {}
	var order: Variant = status.get("metrics")
	var ids: Array = []
	if order is Array:
		for id in order:
			ids.append(String(id))
	else:
		for id in ["network", "fps"]:
			ids.append(id)
	for id in ids:
		var entry: Variant = entries.get(id)
		if not entry is Dictionary:
			entry = {"id": id, "state": "unknown", "text": "--",
				"max_text": "--", "reason": ""}
		var value_text := String(entry.get("text", "--"))
		var max_text := String(entry.get("max_text", "--"))
		var state := String(entry.get("state", "unknown"))
		var detail := ""
		var note := ""
		var folded := folded_ids.has(id)
		if state == "ok":
			var unit := String(UNIT_FULL.get(id, ""))
			var age := _age_text(float(entry.get("sampled_at", 0.0)))
			detail = "%s · %s · %s" % [unit, SOURCE_TEXT, age]
			if folded:
				# The value is live but the capsule cannot show it; saying so keeps
				# the row from looking identical to a row that is on the capsule.
				detail = "已折叠 · " + age
		elif state == "sampling":
			detail = "已折叠 · 采样中" if folded else "采样中"
		elif state == "unsupported":
			# An unsupported capability gets a row too, with its reason: it is
			# the one place the user can learn why a segment is missing.
			note = "%s：%s" % [UNAVAILABLE_NOTE, String(entry.get("reason", ""))]
			value_text = "--"
		else:
			note = "%s：%s" % [UNAVAILABLE_NOTE, String(entry.get("reason", "读取失败"))]
			value_text = "--"
		rows.append({
			"id": id,
			"name": String(NAMES.get(id, id)),
			"value": value_text,
			"value_sample": max_text,
			"detail": detail,
			"detail_sample": "%s · %s · %s" % [String(UNIT_FULL.get(id, "")),
				SOURCE_TEXT, AGE_SAMPLE],
			"note": note,
		})
	return rows


func _age_text(sampled_at: float) -> String:
	if sampled_at <= 0.0:
		return "尚未采样"
	var elapsed := maxf(0.0, float(_now()) - sampled_at * 1000.0) / 1000.0
	if elapsed < 60.0:
		return "%d 秒前" % int(elapsed)
	if elapsed < 3600.0:
		return "%d 分钟前" % int(elapsed / 60.0)
	return "%d 小时前" % int(elapsed / 3600.0)


## A plain string copy of an id list, for the content signature.
func _string_list(values: Array) -> Array:
	var result: Array = []
	for value in values:
		result.append(String(value))
	return result


func _measure(text: String, font_size: int) -> float:
	if measure_text.is_valid():
		var value: Variant = measure_text.call(text, font_size)
		if value is int or value is float:
			return float(value)
		return 0.0
	var font := ThemeDB.fallback_font
	if font == null:
		return float(text.length()) * float(font_size) * 0.6
	return font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size).x


## The card's width: wide enough for its widest row, never narrower than 340 and
## never wider than 420, and never narrower than the capsule it hangs from.
##
## Every number comes from a declared sample, so a reading changing never resizes
## the card. When the capsule itself is wider than 420 the card follows it,
## because a card hanging off a wider capsule would look detached.
func card_width(rows: Array) -> int:
	if rows.is_empty():
		return maxi(CARD_WIDTH, capsule_width)
	var name_w := name_col_width(rows)
	var value_w := _value_sample_width(rows)
	var detail_w := 0
	for row in rows:
		detail_w = maxi(detail_w, int(ceil(_measure(String(row.get("detail_sample", "")),
			BODY_FONT_SIZE))))
	var needed := CARD_MARGIN_X * 2 + name_w + CARD_COL_GAP + value_w + CARD_COL_GAP + detail_w
	var chosen := clampi(needed, CARD_WIDTH, CARD_WIDTH_MAX)
	return maxi(capsule_width, chosen)


## The widest declared value sample across the rows. Declared, not current: the
## column is sized once so a reading changing cannot resize the card.
func _value_sample_width(rows: Array) -> int:
	var widest := 0
	for row in rows:
		widest = maxi(widest, int(ceil(_measure(String(row.get("value_sample", "")),
			VALUE_FONT_SIZE))))
	return widest


func name_col_width(rows: Array) -> int:
	var widest := 0
	for row in rows:
		widest = maxi(widest, int(ceil(_measure(String(row.get("name", "")), NAME_FONT_SIZE))))
	return mini(CARD_NAME_COL_MAX, widest)


## The three visible column widths; their sum is exactly the content width.
##
## The value column gets its declared width first because a truncated reading is
## the worst thing that can happen here; the detail column takes the remainder
## and is elided when it does not fit.
func column_widths(rows: Array) -> Array:
	# Use the width the card would actually take for these rows, not a cached one:
	# a caller measuring a prospective layout must get that layout's columns.
	var card_w := card_width(rows)
	var content := maxi(1, card_w - CARD_MARGIN_X * 2)
	if rows.is_empty():
		return [0, 0, content]
	var name_w := name_col_width(rows)
	var head := name_w + CARD_COL_GAP * 2
	# The value column takes what it declares, but never so much that the detail
	# column drops below its floor; the detail column takes the exact remainder,
	# so the three columns always sum to the content width.
	var limit := maxi(1, content - head)
	var detail_floor := mini(CARD_DETAIL_MIN_PX, limit)
	var value_w := mini(_value_sample_width(rows), maxi(1, limit - detail_floor))
	return [name_w, value_w, maxi(0, limit - value_w)]


## The card's height: the sum of its measured parts plus the two margins.
## The height a card with these rows would need, without building it.
##
## `refresh` measures the real tree; this estimate exists for callers that only
## want to reserve space. It budgets the message at its two declared lines, so it
## comes out a few pixels taller than the tree measured at one line — reserving
## that space never clips, and nothing sizes the window from this.
func card_height(rows: Array) -> int:
	_ensure_nodes()
	var overview := _font_height(TITLE_FONT_SIZE) + LINE_GAP \
		+ (0 if tier_text.is_empty() else _font_height(BODY_FONT_SIZE) + LINE_GAP) \
		+ maxi(_font_height(BODY_FONT_SIZE), 8)
	# Every group after the overview opens with a divider one section gap above
	# and below it; the metric rows then sit LINE_GAP apart inside their group.
	var metrics := 2 * SECTION_GAP + 1
	if rows.is_empty():
		metrics += _font_height(BODY_FONT_SIZE)
	else:
		var row_height := maxi(_font_height(NAME_FONT_SIZE),
			maxi(_font_height(VALUE_FONT_SIZE), _font_height(BODY_FONT_SIZE))) + CARD_ROW_PAD_Y * 2
		metrics += row_height * rows.size() + LINE_GAP * (rows.size() - 1)
	var message := 2 * SECTION_GAP + 1 + _font_height(BODY_FONT_SIZE) * CARD_MESSAGE_LINES
	var actions := 2 * SECTION_GAP + 1 + BUTTON_HEIGHT
	return CARD_MARGIN_TOP + overview + metrics + message + actions + CARD_MARGIN_BOTTOM


func _font_height(font_size: int) -> int:
	var font := ThemeDB.fallback_font
	if font == null:
		return font_size + 4
	return int(ceil(font.get_height(font_size)))


# -- open and close ---------------------------------------------------------


## Shows the card under the capsule. `capsule_rect` is the capsule's current
## screen rect; `work` is the work area, so the card can flip above the capsule
## when there is no room below.
##
## Re-entrant on purpose: `main` calls it once per second while the card is open
## so the numbers stay live. Only the geometry is re-applied every time; the
## contents are rebuilt only when the rendered content actually differs, because
## tearing the tree down and rebuilding it once a second destroys any in-flight
## button press and makes the whole card flicker.
func open_at(capsule_rect: Rect2i, work: Rect2i) -> void:
	_ensure_nodes()
	var was_visible := visible
	if not was_visible or _content_signature() != _last_signature:
		refresh()
	var rect := card_rect_for(capsule_rect, Vector2i(_card_width, _card_height), work)
	position = rect.position
	size = rect.size
	visible = true
	# The collapse clock is armed only when the card becomes visible, never on a
	# re-entrant `open_at`: `main` calls this once a second, so re-arming here
	# would push the deadline forward forever and the card would never fold itself
	# away. A pointer that stays on the card keeps it open through the pause path
	# instead.
	if not was_visible and _auto_collapse_due == 0:
		_arm_auto_collapse()


## Everything the card's contents depend on, as one comparable string. The clock
## and the ages are deliberately absent: they change every second and would make
## the signature useless, so an open card's ages simply hold until its next
## real update.
func _content_signature() -> String:
	var parts: Array = [primary_text, tier_text, status_word,
		"1" if pet_visible else "0", last_message,
		",".join(PackedStringArray(_string_list(folded_ids)))]
	var rows := metric_rows()
	for row in rows:
		parts.append("%s|%s|%s|%s" % [String(row.get("value", "")),
			String(row.get("detail", "")), String(row.get("note", "")),
			String(row.get("name", ""))])
	return "\u0001".join(parts)


## Hides the card. Safe to call when it is already hidden.
##
## The signature is cleared so the next `open_at` always rebuilds: the tree was
## left in place while hidden, and any state that changed meanwhile (a new reply,
## a new reading) must not be skipped because the signature happens to match.
func close() -> void:
	_auto_collapse_due = 0
	_last_signature = ""
	visible = false


func is_open() -> bool:
	return visible


## The card's resting rect: centred on the capsule, below it when there is room,
## above it otherwise, always inside the work area.
##
## Centring on the capsule keeps the card readable next to the docked strip; the
## clamp is what stops it hanging off a capsule pinned to a corner.
static func card_rect_for(capsule: Rect2i, card: Vector2i, work: Rect2i) -> Rect2i:
	var x := capsule.position.x + int(capsule.size.x / 2.0) - int(card.x / 2.0)
	var below := capsule.position.y + capsule.size.y + 6
	var above := capsule.position.y - card.y - 6
	var y := below
	if work.size.y > 0 and below + card.y > work.position.y + work.size.y:
		y = above
	if work.size.y > 0:
		x = clampi(x, work.position.x, maxi(work.position.x,
			work.position.x + work.size.x - card.x))
		y = clampi(y, work.position.y, maxi(work.position.y,
			work.position.y + work.size.y - card.y))
	return Rect2i(x, y, card.x, card.y)


# -- auto collapse ----------------------------------------------------------


## (Re)starts the 15 s auto-collapse clock.
##
## The clock pauses while the cursor is over the card: a user reading it or
## reaching for a button must not have it vanish mid-action.
func _arm_auto_collapse() -> void:
	_auto_collapse_due = _now() + AUTO_COLLAPSE_MS


func _now() -> int:
	if now_ms.is_valid():
		var value: Variant = now_ms.call()
		if value is int:
			return int(value)
		if value is float:
			return int(value)
	return Time.get_ticks_msec()


func _on_mouse_entered() -> void:
	_auto_collapse_due = 0


func _on_mouse_exited() -> void:
	if visible:
		_arm_auto_collapse()


func _on_action(action: String) -> void:
	action_requested.emit(action)
	if action == "toggle_pet":
		# The button's own label is the visible confirmation, so the state it
		# reads has to flip here: `main` calls back into `open_at`, which would
		# otherwise see an unchanged signature and skip the rebuild.
		pet_visible = not pet_visible
		status_word = "空闲" if pet_visible else "桌宠已隐藏"
		refresh()
		return
	# Opening chat or settings covers the card, so it closes.
	close()
