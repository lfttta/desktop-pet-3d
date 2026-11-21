extends SceneTree
## Island card contracts: geometry, the four regions, row data, the three
## actions and the 15 s auto-collapse.
##
## Text measurement and the clock are injected, so the geometry assertions are
## exact and the collapse can be driven without waiting.

const Card = preload("res://scripts/ui/island_card.gd")

var checks := 0
var failures := 0


func check(value: bool, label: String) -> void:
	checks += 1
	if not value:
		failures += 1
		push_error(label)


func fake_measure(text: String, font_size: int) -> float:
	return float(text.length()) * float(font_size) * 0.62


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	await _test_window_flags()
	_test_card_rect()
	_test_width_rules()
	await _test_regions()
	await _test_spacing()
	await _test_actions()
	await _test_auto_collapse()
	print("ISLAND_CARD_TESTS checks=", checks, " failures=", failures)
	quit(0 if failures == 0 else 1)


func _make_card(clock_value := 0) -> Object:
	var card = Card.new()
	card.measure_text = fake_measure
	var box := [clock_value]
	card.now_ms = func(): return box[0]
	card.set_meta("clock_box", box)
	root.add_child(card)
	return card


func _advance(card: Object, milliseconds: int) -> void:
	var box: Array = card.get_meta("clock_box")
	box[0] = int(box[0]) + milliseconds


func _test_window_flags() -> void:
	var card := _make_card()
	await process_frame
	check(card.borderless, "the card is borderless")
	check(card.always_on_top, "the card stays on top")
	check(card.transparent_bg, "the card has a transparent background")
	# The card's three buttons need real clicks; `unfocusable` would block them.
	check(not card.unfocusable,
		"the card stays clickable, so it is not unfocusable")
	check(card.title == "Pet3D 灵动岛卡片", "the card has its own title")
	check(card.panel != null, "the card builds its panel")
	check(not card.visible, "the card starts hidden")
	card.free()


# -- geometry -------------------------------------------------------------


func _test_card_rect() -> void:
	var work := Rect2i(0, 0, 1920, 1040)
	var capsule := Rect2i(1600, 16, 240, 56)
	var card := Vector2i(340, 200)
	var rect := Card.card_rect_for(capsule, card, work)
	check(rect.position.y == capsule.position.y + capsule.size.y + 6,
		"the card sits just below the capsule, got %d" % rect.position.y)
	check(rect.position.x == capsule.position.x + int(capsule.size.x / 2.0) - 170,
		"the card is centred on the capsule")
	check(rect.size == card, "the card keeps its size")

	# A capsule near the bottom flips the card above it.
	var low := Rect2i(1600, 1040 - 56 - 16, 240, 56)
	var flipped := Card.card_rect_for(low, card, work)
	check(flipped.position.y + flipped.size.y <= low.position.y,
		"a capsule without room below gets the card above it")
	check(flipped.position.y >= 0, "the flipped card stays on screen")

	# A capsule at the right edge clamps the card inside the work area.
	var edge := Rect2i(1920 - 240, 16, 240, 56)
	var clamped := Card.card_rect_for(edge, card, work)
	check(clamped.position.x + clamped.size.x <= 1920,
		"the card never hangs off the right edge, got %d"
		% (clamped.position.x + clamped.size.x))
	check(clamped.position.x >= 0, "the card never hangs off the left edge")


func _test_width_rules() -> void:
	var card := _make_card()
	# No rows: the minimum width, but never narrower than the capsule.
	check(card.card_width([]) == Card.CARD_WIDTH, "an empty card is its minimum width")
	card.capsule_width = 500
	check(card.card_width([]) == 500, "a wide capsule widens the card")
	card.capsule_width = 120

	var rows := [
		{"id": "cpu", "name": "CPU", "value": "12%", "value_sample": "888",
			"detail": "百分比 · 本机采样 · 3 秒前",
			"detail_sample": "百分比 · 本机采样 · 00 秒前"},
		{"id": "network", "name": "网络", "value": "↓   1K ↑ 342K  23ms",
			"value_sample": "↓1023M ↑1023M 999ms",
			"detail": "速率 KB/s · 本机采样 · 5 秒前",
			"detail_sample": "速率 KB/s · 本机采样 · 00 秒前"},
	]
	var width: int = card.card_width(rows)
	check(width >= Card.CARD_WIDTH, "a card with rows is at least 340 wide")
	check(width <= Card.CARD_WIDTH_MAX or width >= card.capsule_width,
		"the card is clamped into its range, got %d" % width)

	# A reading changing inside its sample cannot resize the card.
	var changed := rows.duplicate(true)
	changed[0]["value"] = "9%"
	check(card.card_width(changed) == width,
		"a reading change does not resize the card")

	# The three columns plus the two gaps between them fill the content width.
	var widths: Array = card.column_widths(rows)
	check(int(widths[0]) <= Card.CARD_NAME_COL_MAX,
		"the name column is capped, got %d" % widths[0])
	var content: int = int(card.card_width(rows)) - Card.CARD_MARGIN_X * 2
	check(int(widths[0]) + int(widths[1]) + int(widths[2]) + Card.CARD_COL_GAP * 2 == content,
		"the columns and their gaps fill the content width exactly (%d vs %d)"
		% [int(widths[0]) + int(widths[1]) + int(widths[2]) + Card.CARD_COL_GAP * 2, content])
	card.free()


# -- regions --------------------------------------------------------------


func _test_regions() -> void:
	var card := _make_card()
	await process_frame
	card.status = {
		"sampled_at": 0.0,
		"metrics": ["cpu", "mem", "network", "gpu", "fps"],
		"segments": {
			"cpu": {"id": "cpu", "state": "ok", "text": "12%", "max_text": "888",
				"label": "CPU", "reason": "", "sampled_at": 0.0},
			"mem": {"id": "mem", "state": "ok", "text": "61%", "max_text": "888",
				"label": "内存", "reason": "", "sampled_at": 0.0},
			"network": {"id": "network", "state": "ok", "text": "↓   1K ↑ 342K  23ms",
				"max_text": "↓1023M ↑1023M 999ms", "label": "", "reason": "",
				"sampled_at": 0.0},
			"gpu": {"id": "gpu", "state": "ok", "text": "42%", "max_text": "100",
				"label": "GPU", "reason": "", "sampled_at": 0.0},
			"fps": {"id": "fps", "state": "unsupported", "text": "--", "max_text": "9999+",
				"label": "FPS", "reason": "隐私红线不允许读取前台程序", "sampled_at": 0.0},
		},
	}
	card.primary_text = "09:05"
	card.tier_text = "空闲 → 09:00"
	card.pet_visible = true
	card.status_word = "空闲"
	card.last_message = ""
	card.refresh()
	check(card.panel.get_child_count() == 1, "the card builds one column")
	var rows: Array = card.metric_rows()
	check(rows.size() == 5, "the card lists every configured metric, got %d" % rows.size())
	check(String(rows[0].get("name", "")) == "CPU", "the first row names its metric")
	check(String(rows[2].get("name", "")) == "网络",
		"the network row spells out the name the capsule only shows as arrows")
	check(String(rows[2].get("detail", "")).contains("速率 KB/s"),
		"the network row states its unit in full")
	check(String(rows[2].get("detail", "")).contains("本机采样"),
		"the row states where the number came from")
	# The unsupported segment is the one place its reason appears.
	check(String(rows[4].get("note", "")).contains("隐私"),
		"an unsupported segment carries its reason, got %s" % rows[4].get("note"))
	check(String(rows[4].get("value", "")) == "--",
		"an unsupported segment shows the placeholder, not a number")

	# The chip on the capsule is a promise that the folded segments are in here.
	card.folded_ids = ["gpu"]
	rows = card.metric_rows()
	check(String(rows[3].get("detail", "")).begins_with("已折叠"),
		"a folded segment is marked as folded, got %s" % rows[3].get("detail"))
	check(String(rows[0].get("detail", "")).contains("本机采样"),
		"an unfolded segment keeps its full detail")
	card.folded_ids = []

	# The message region falls back to its placeholder.
	check(card.last_message.is_empty(), "an empty message field is the default")

	# Every visible region exists in the built tree.
	var built: Node = card.panel.get_child(0)
	check(built.get_child_count() >= 5,
		"the card has overview, metrics, message and actions, got %d children"
		% built.get_child_count())

	# A status with no metrics still renders, saying so instead of crashing.
	card.status = {"segments": {}}
	card.refresh()
	check(card.panel.get_child_count() == 1, "an empty status still builds the card")
	check(card.metric_rows().size() == 4,
		"with no metric list the card falls back to the default four")

	# The declared height has to cover what the tree really needs, or the panel
	# clips its bottom — and the bottom is the action row.
	await _assert_height_fits(card)
	card.status = {
		"sampled_at": 0.0,
		"metrics": ["cpu", "mem", "network", "gpu"],
		"segments": {
			"cpu": {"id": "cpu", "state": "ok", "text": "12%", "max_text": "888",
				"label": "CPU", "reason": "", "sampled_at": 0.0},
			"mem": {"id": "mem", "state": "ok", "text": "61%", "max_text": "888",
				"label": "内存", "reason": "", "sampled_at": 0.0},
			"network": {"id": "network", "state": "ok", "text": "↓   1K ↑ 342K  23ms",
				"max_text": "↓1023M ↑1023M 999ms", "label": "", "reason": "",
				"sampled_at": 0.0},
			"gpu": {"id": "gpu", "state": "ok", "text": "42%", "max_text": "100",
				"label": "GPU", "reason": "", "sampled_at": 0.0},
		},
	}
	card.last_message = "一条较长的最近回复，用来确认消息区占住了它声明的那几行"
	card.refresh()
	await _assert_height_fits(card)

	# Re-opening with unchanged content must not rebuild the tree: `main` calls
	# `open_at` once a second, and a rebuild destroys an in-flight button press.
	#
	# The card has to be visible for that: `open_at` rebuilds unconditionally on a
	# first open, which is correct — there is nothing on screen to preserve yet.
	card.status = {"segments": {"cpu": {"id": "cpu", "state": "ok", "text": "12%",
		"max_text": "888", "label": "CPU", "reason": "", "sampled_at": 0.0}}}
	card.primary_text = "09:05"
	card.refresh()
	card.visible = true
	var tree_before: Node = card.panel.get_child(0)
	card.open_at(Rect2i(0, 0, 240, 56), Rect2i(0, 0, 1920, 1040))
	check(card.panel.get_child(0) == tree_before,
		"an unchanged open_at keeps the same node tree (before=%d after=%d)"
		% [tree_before.get_instance_id(), card.panel.get_child(0).get_instance_id()])
	# A changed value does rebuild it.
	card.status = {"segments": {"cpu": {"id": "cpu", "state": "ok", "text": "99%",
		"max_text": "888", "label": "CPU", "reason": "", "sampled_at": 0.0}}}
	card.open_at(Rect2i(0, 0, 240, 56), Rect2i(0, 0, 1920, 1040))
	check(card.panel.get_child(0) != tree_before,
		"a changed reading rebuilds the tree")
	# Closing clears the signature, so a reopen always rebuilds even if the
	# contents happen to match what was on screen before.
	card.close()
	var tree_after_close: Node = card.panel.get_child(0)
	card.open_at(Rect2i(0, 0, 240, 56), Rect2i(0, 0, 1920, 1040))
	check(card.panel.get_child(0) != tree_after_close,
		"a reopen after close rebuilds the tree")
	card.free()


## The declared height must cover the content the card really built.
##
## `card_height` predicts a height from font metrics; Godot then lays the tree
## out. If the prediction is short the panel clips its bottom, and the bottom is
## the action row — the whole point of the card.
func _assert_height_fits(card: Object) -> void:
	await process_frame
	var declared: int = card.size.y
	var needed: int = card.panel.get_combined_minimum_size().y
	check(needed <= declared,
		"the declared height covers the built content (declared %d, needs %d)"
		% [declared, needed])


# -- spacing --------------------------------------------------------------


## The reference card's rhythm: 10 px between one group and the next, 3 px
## between two lines of the same group.
##
## The two constants are checked by value, and then the tree Godot actually
## laid out is measured — a constant that nothing honours would still pass the
## value check, so the gaps below are read from `position`/`size`.
func _test_spacing() -> void:
	check(Card.SECTION_GAP == 10,
		"the gap between groups is 10 px, got %d" % Card.SECTION_GAP)
	check(Card.LINE_GAP == 3,
		"the gap between lines of one group is 3 px, got %d" % Card.LINE_GAP)

	# A group with more than one row: its rows are one group, not one group each.
	var many := _make_card()
	await process_frame
	_seed_metrics(many, 5)
	many.visible = true
	many.refresh()
	await process_frame
	await process_frame
	_assert_group_gaps(many, "a five-row card")
	_assert_line_gaps(many, "a five-row card")
	_assert_measured_height(many, "a five-row card")
	var row_height: int = many.panel.get_child(0).get_child(2).get_child(0).size.y

	# A group with exactly one row: the same rhythm around it, and no extra or
	# missing level because the group has fewer children.
	var one := _make_card()
	await process_frame
	_seed_metrics(one, 1)
	one.visible = true
	one.refresh()
	await process_frame
	await process_frame
	_assert_group_gaps(one, "a one-row card")
	_assert_line_gaps(one, "a one-row card")
	_assert_measured_height(one, "a one-row card")

	# Four more metric rows must add exactly four line-height-plus-gap steps:
	# if a row were its own group, the difference would carry section gaps.
	var extra: int = many.size.y - one.size.y
	check(extra == 4 * (row_height + Card.LINE_GAP),
		"four more rows add %d px (%d+%d each), got %d"
		% [4 * (row_height + Card.LINE_GAP), row_height, Card.LINE_GAP, extra])

	# The no-metrics placeholder is still a group, so it keeps one section gap
	# on each side of its divider instead of collapsing them. An empty declared
	# metric list is what reaches that branch; a status without a list falls back
	# to the default four rows.
	var empty := _make_card()
	await process_frame
	empty.status = {"metrics": [], "segments": {}}
	empty.primary_text = "09:05"
	empty.tier_text = ""
	empty.status_word = "空闲"
	empty.last_message = ""
	empty.visible = true
	empty.refresh()
	await process_frame
	await process_frame
	_assert_group_gaps(empty, "a no-metrics card")
	_assert_line_gaps(empty, "a no-metrics card")
	_assert_measured_height(empty, "a no-metrics card")
	check(empty.panel.get_child(0).get_child(2).get_child_count() == 1,
		"a no-metrics card puts the placeholder inside the metrics group")
	many.free()
	one.free()
	empty.free()


## Fills the card with `count` healthy metric rows.
func _seed_metrics(card: Object, count: int) -> void:
	var ids := ["cpu", "mem", "network", "gpu", "fps"]
	var chosen: Array = ids.slice(0, count)
	var segments := {}
	for id in chosen:
		segments[id] = {"id": id, "state": "ok", "text": "12%", "max_text": "888",
			"label": id, "reason": "", "sampled_at": 0.0}
	card.status = {"sampled_at": 0.0, "metrics": chosen, "segments": segments}
	card.primary_text = "09:05"
	card.tier_text = "空闲 → 09:00"
	card.status_word = "空闲"
	card.last_message = ""


## The column lays out overview / divider / metrics / divider / message /
## divider / actions. Every pair of neighbours must be a full section gap, and
## the groups must stay groups: the count is part of the contract, because a
## per-row child would turn a five-row metrics block into five sections.
func _assert_group_gaps(card: Object, label: String) -> void:
	var column: Control = card.panel.get_child(0)
	var children := column.get_children()
	check(children.size() == 7,
		"%s has overview, divider, metrics, divider, message, divider, actions (got %d)"
		% [label, children.size()])
	for index in range(children.size() - 1):
		var above: Control = children[index]
		var below: Control = children[index + 1]
		var gap := int(below.position.y) - int(above.position.y + above.size.y)
		check(gap == Card.SECTION_GAP,
			"%s: %s to %s is a section gap (got %d, want %d)"
			% [label, above.get_class(), below.get_class(), gap, Card.SECTION_GAP])


## Inside the overview and inside the metrics group, adjacent lines sit one
## line gap apart, whether the group holds one row or five.
func _assert_line_gaps(card: Object, label: String) -> void:
	var column: Control = card.panel.get_child(0)
	check(column.get_child(2).get_children().size() >= 1,
		"%s: the metrics group holds its rows" % label)
	for group_index in [0, 2]:
		var lines: Array = column.get_child(group_index).get_children()
		for index in range(lines.size() - 1):
			var above: Control = lines[index]
			var below: Control = lines[index + 1]
			var gap := int(below.position.y) - int(above.position.y + above.size.y)
			check(gap == Card.LINE_GAP,
				"%s: line %d to %d of group %d is a line gap (got %d, want %d)"
				% [label, index, index + 1, group_index, gap, Card.LINE_GAP])


## `refresh` sizes the window from the panel's measured minimum, not from a
## prediction; that is the path that keeps the action row from being clipped.
func _assert_measured_height(card: Object, label: String) -> void:
	var declared: int = card.size.y
	var needed: int = int(ceil(card.panel.get_combined_minimum_size().y))
	check(declared == needed,
		"%s: the window height is the measured minimum (declared %d, measured %d)"
		% [label, declared, needed])


# -- actions --------------------------------------------------------------


func _test_actions() -> void:
	var card := _make_card()
	await process_frame
	var actions: Array = []
	card.action_requested.connect(func(action: String): actions.append(action))
	card.status = {}
	card.refresh()
	card._on_action("toggle_pet")
	check(actions.size() == 1 and actions[0] == "toggle_pet",
		"the pet button announces its action, got %s" % [actions])
	check(card.visible == false, "the card is not visible in this test")
	card.visible = true
	card._on_action("toggle_pet")
	check(card.visible, "the pet toggle keeps the card open")
	card._on_action("chat")
	check(not card.visible, "the chat action closes the card")
	card.visible = true
	card._on_action("settings")
	check(not card.visible, "the settings action closes the card")
	# Two pet toggles (one per visibility state), one chat, one settings.
	check(actions.size() == 4, "every action was announced, got %d" % actions.size())
	check(actions[3] == "settings", "the last announced action is settings, got %s"
		% actions[3])
	card.free()


# -- auto collapse --------------------------------------------------------


func _test_auto_collapse() -> void:
	var card := _make_card(1000)
	await process_frame
	card.capsule_width = 240
	card.status = {}
	card.refresh()
	card.visible = true
	card._arm_auto_collapse()
	check(card.is_open(), "the card is open after arming")

	# Just before the deadline it stays.
	_advance(card, Card.AUTO_COLLAPSE_MS - 100)
	card._process(0.016)
	check(card.is_open(), "the card stays until the deadline")

	# At the deadline it closes.
	_advance(card, 200)
	card._process(0.016)
	check(not card.is_open(), "the card closes at its deadline")

	# Hovering pauses the clock.
	card.visible = true
	card._arm_auto_collapse()
	card._on_mouse_entered()
	_advance(card, Card.AUTO_COLLAPSE_MS + 1000)
	card._process(0.016)
	check(card.is_open(), "hovering pauses the auto collapse")

	# Leaving restarts a full interval.
	card._on_mouse_exited()
	_advance(card, Card.AUTO_COLLAPSE_MS - 100)
	card._process(0.016)
	check(card.is_open(), "leaving restarts the countdown, not inherits it")
	_advance(card, 200)
	card._process(0.016)
	check(not card.is_open(), "the restarted countdown still closes it")

	# A re-entrant `open_at` must not push the deadline forward: `main` calls it
	# once a second, so re-arming there would mean the card never folds away.
	card.open_at(Rect2i(0, 0, 240, 56), Rect2i(0, 0, 1920, 1040))
	check(card.is_open(), "open_at opens the card")
	var deadline: int = card._auto_collapse_due
	_advance(card, 2000)
	card.open_at(Rect2i(0, 0, 240, 56), Rect2i(0, 0, 1920, 1040))
	check(card._auto_collapse_due == deadline,
		"a re-entrant open_at keeps the original deadline (%d vs %d)"
		% [card._auto_collapse_due, deadline])
	_advance(card, Card.AUTO_COLLAPSE_MS)
	card._process(0.016)
	check(not card.is_open(), "the card still closes despite repeated open_at")
	card.free()
