extends SceneTree
## Visual acceptance probe for the island capsule, its card and its docked strip.
##
## The strip's artwork, the 130 ms fade and the hover beat are all things the
## headless assertions can only describe in numbers. This probe renders them and
## saves one PNG per state, so a strip that is "correct in the node tree" and
## invisible on screen shows up as an invisible strip.

const Island = preload("res://scripts/ui/island.gd")
const IslandCard = preload("res://scripts/ui/island_card.gd")
const OUT_DIR := "res://../build/reports/accept"

var checks := 0
var failures := 0

func check(value: bool, label: String) -> void:
	checks += 1
	if not value:
		failures += 1
		print("ACCEPT_FAIL ", label)

func _initialize() -> void:
	# Real renderer required: `Window.get_texture()` is null under `--headless`.
	if DisplayServer.get_name() == "headless":
		print("ACCEPT_ISLAND_SKIPPED headless has no drawable window texture")
		quit(2)
		return
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(OUT_DIR))
	# A probe that hits a script error would otherwise sit on a live window until
	# killed: the renderer keeps running with no `quit` scheduled.
	create_timer(60.0).timeout.connect(func():
		print("ISLAND_ACCEPT checks=", checks, " failures=", failures, " TIMEOUT")
		quit(3))
	call_deferred("_run")

func _sample(cpu: String, mem: String, net: String) -> Dictionary:
	return {
		"sampled_at": Time.get_unix_time_from_system(),
		"metrics": ["cpu", "mem", "network", "gpu", "fps"],
		"segments": {
			"cpu": {"state": "ok", "text": cpu, "max_text": "888"},
			"mem": {"state": "ok", "text": mem, "max_text": "888"},
			"network": {"state": "ok", "text": net,
				"max_text": "↓1023M ↑1023M 999ms"},
			"gpu": {"state": "ok", "text": "41", "max_text": "100"},
			"fps": {"state": "unsupported", "text": "--", "max_text": "9999+"},
		},
	}

func _run() -> void:
	var island := Island.new()
	island.measure_text = _measure
	island.now_clock = func(): return {"hour": 9, "minute": 41, "weekday": 3}
	root.add_child(island)
	await process_frame
	island.open(Rect2i(0, 0, 1920, 1040))
	island.apply_status(_sample("23", "61", "↓2.1M ↑0.4M 18ms"))
	await process_frame
	await process_frame
	await RenderingServer.frame_post_draw
	await _save(island, "island-01-capsule")

	# The docked strip: it used to be an empty panel, so this is the one frame
	# that proves the line and the hairlines exist on screen.
	island._enter_dock("top", Rect2i(0, 0, 1920, 1040))
	await process_frame
	await RenderingServer.frame_post_draw
	await _save(island, "island-02-strip-rest")
	check(island._strip_art.visible, "the strip's artwork is shown while docked")
	check(island._strip_line.visible, "the accent line is shown while docked")

	# Hover: the lit state must be on screen, not written and hidden in one frame.
	island.hover_cursor = func(): return island._strip_rect.position + Vector2i(4, 4)
	island._on_mouse_entered()
	await process_frame
	await RenderingServer.frame_post_draw
	await _save(island, "island-03-strip-lit")
	check(island._strip_art.visible, "the lit strip is still drawn after the pointer enters")
	check(island._strip_line.size.y == Island.STRIP_LINE_HOVER_PX,
		"the lit line is 2 px, got %d" % island._strip_line.size.y)

	# Fire it for real. `_strip_lit_due` is ticked by `_process`, so this is the
	# same path the application takes.
	island._strip_lit_due = 1
	island._process(0.0)
	await process_frame
	await RenderingServer.frame_post_draw
	await _save(island, "island-04-peeked")

	# The card: four regions, and the fold marks a row the capsule could not fit.
	var card := IslandCard.new()
	card.measure_text = _measure
	root.add_child(card)
	await process_frame
	card.now_ms = func(): return Time.get_ticks_msec()
	# The card reads its document from `status`, not from a method: `refresh`
	# rebuilds from the fields the host assigns, which is what main.gd does.
	card.status = _sample("23", "61", "↓2.1M ↑0.4M 18ms")
	card.primary_text = "09:41"
	card.tier_text = "空闲 → 09:00"
	card.status_word = "运行中"
	card.pet_visible = true
	card.folded_ids = ["gpu", "fps"]
	card.refresh()
	card.open_at(Rect2i(760, 4, island.size.x, island.size.y), Rect2i(0, 0, 1920, 1040))
	await process_frame
	await process_frame
	await RenderingServer.frame_post_draw
	await _save(card, "island-05-card")

	print("ISLAND_ACCEPT checks=", checks, " failures=", failures)
	quit(0 if failures == 0 else 1)

func _measure(text: String, font_size: int) -> float:
	var font := ThemeDB.fallback_font
	return font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size).x

func _save(window, name: String) -> void:
	var texture: Texture2D = window.get_texture()
	if texture == null:
		check(false, "no texture for " + name)
		return
	var image: Image = texture.get_image()
	if image == null:
		check(false, "no image for " + name)
		return
	var error: int = image.save_png(ProjectSettings.globalize_path(OUT_DIR + "/" + name + ".png"))
	check(error == OK, "saved " + name + " err=" + str(error))
