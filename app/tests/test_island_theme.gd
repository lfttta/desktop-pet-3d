extends SceneTree
## Island appearance contracts: the three style palettes, the five accent swatches,
## the opacity clamp and the status dot's five states.
##
## All pure functions, so no window is needed. The point of these tests is that a
## colour decision cannot drift between the capsule, the card and the dock strip:
## they all read from `island_theme.gd` / `island_status_dot.gd`.

const Palette = preload("res://scripts/ui/island_theme.gd")
const Dot = preload("res://scripts/ui/island_status_dot.gd")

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
	_test_styles()
	_test_accents()
	_test_opacity()
	_test_palette_tones()
	_test_alert_colours()
	_test_dot_shapes()
	_test_dot_resolution()
	_test_dot_colours()
	print("ISLAND_THEME_TESTS checks=", checks, " failures=", failures)
	quit(0 if failures == 0 else 1)


func _test_styles() -> void:
	check(Palette.STYLES.size() == 3, "three styles ship")
	check(Palette.is_style("dark") and Palette.is_style("light") and Palette.is_style("glass"),
		"the three documented styles are recognised")
	check(not Palette.is_style("neon"), "an unknown style is not accepted")


func _test_accents() -> void:
	check(Palette.ACCENTS.size() == 5, "five accent swatches ship")
	for name in ["blue", "green", "purple", "pink", "orange"]:
		check(Palette.ACCENTS.has(name), "accent %s exists" % name)
	check(Palette.accent("blue") == Color("40b8ff"), "blue is the documented swatch")
	# An unknown accent falls back instead of returning black, which would make
	# the dock strip invisible.
	check(Palette.accent("nope") == Palette.ACCENTS[Palette.DEFAULT_ACCENT],
		"an unknown accent falls back to the default")


func _test_opacity() -> void:
	check(Palette.clamp_opacity(1.0) == 1.0, "full opacity is kept")
	check(Palette.clamp_opacity(0.4) == 0.4, "the floor is kept")
	check(Palette.clamp_opacity(0.1) == 0.4, "below the floor clamps up")
	check(Palette.clamp_opacity(2.0) == 1.0, "above the ceiling clamps down")
	check(Palette.clamp_opacity(-1.0) == 0.4, "a negative opacity clamps to the floor")


func _test_palette_tones() -> void:
	var dark := Palette.palette("dark", 1.0)
	var light := Palette.palette("light", 1.0)
	var glass := Palette.palette("glass", 1.0)
	# A dark style writes light text; a light style writes dark text.
	check(dark["text"].get_luminance() > 0.5, "the dark style's text is light")
	check(light["text"].get_luminance() < 0.3, "the light style's text is dark")
	check(glass["text"].get_luminance() < 0.3, "the glass style's text is dark")
	for palette in [dark, light, glass]:
		for key in ["background", "text", "secondary", "keyline", "divider"]:
			check(palette.has(key), "the palette carries %s" % key)
	# The keyline must not fade with the fill: an outline that fades stops reading
	# as an edge.
	check(Palette.palette("dark", 0.4)["keyline"].a == dark["keyline"].a,
		"the keyline does not scale with opacity")


func _test_alert_colours() -> void:
	var dark_warn := Palette.alert_color("dark", "warn")
	var light_warn := Palette.alert_color("light", "warn")
	check(dark_warn.a > 0.0, "a dark warn colour is opaque")
	check(light_warn.a > 0.0, "a light warn colour is opaque")
	# The light style's amber is darker, or it washes out on white.
	check(light_warn.get_luminance() < dark_warn.get_luminance(),
		"the light style's warn colour is darker than the dark style's")
	check(Palette.alert_color("dark", "") == Color(0, 0, 0, 0),
		"no alert means no colour")
	check(Palette.alert_color("dark", "bogus") == Color(0, 0, 0, 0),
		"an unknown alert level means no colour")
	check(Palette.alert_color("dark", "crit") == Palette.ALERT_CRIT_DARK,
		"crit uses the critical swatch")


func _test_dot_shapes() -> void:
	check(Dot.shape_for(Dot.STATE_ERROR) == Dot.DOT_GLYPH,
		"the error state gets the glyph shape")
	check(Dot.shape_for(Dot.STATE_WAITING) == Dot.DOT_HOLLOW,
		"waiting is a hollow ring")
	check(Dot.shape_for(Dot.STATE_HIDDEN) == Dot.DOT_HOLLOW,
		"a hidden pet is a hollow ring")
	check(Dot.shape_for(Dot.STATE_WORKING) == Dot.DOT_SOLID, "working is solid")
	check(Dot.shape_for(Dot.STATE_DONE) == Dot.DOT_SOLID, "done is solid")
	check(Dot.shape_for(Dot.STATE_IDLE) == Dot.DOT_SOLID, "idle is solid")
	# Shape is the second channel, so every state must resolve to a known shape.
	for state in [Dot.STATE_IDLE, Dot.STATE_WORKING, Dot.STATE_DONE,
			Dot.STATE_WAITING, Dot.STATE_ERROR, Dot.STATE_HIDDEN]:
		var shape := Dot.shape_for(state)
		check(shape == Dot.DOT_SOLID or shape == Dot.DOT_HOLLOW or shape == Dot.DOT_GLYPH,
			"state %s uses a known shape" % state)


func _test_dot_resolution() -> void:
	# An unreadable machine is the one thing worth interrupting for.
	check(Dot.resolve("error", null, true, -1) == Dot.STATE_ERROR,
		"a failed reading wins over everything")
	# A busy machine is working, and that outranks "just finished".
	check(Dot.resolve("ok", 95, true, 100) == Dot.STATE_WORKING,
		"a busy reading is working")
	check(Dot.resolve("ok", Dot.WORKING_PERCENT, true, -1) == Dot.STATE_WORKING,
		"the working threshold is inclusive")
	check(Dot.resolve("ok", 79.9, true, -1) == Dot.STATE_IDLE,
		"just below the threshold is idle")
	# The done transient lasts a few seconds, then decays to idle.
	check(Dot.resolve("ok", 10, true, 1000) == Dot.STATE_DONE,
		"a fresh sample is done")
	check(Dot.resolve("ok", 10, true, Dot.DONE_MS - 1) == Dot.STATE_DONE,
		"done lasts until the deadline")
	check(Dot.resolve("ok", 10, true, Dot.DONE_MS) == Dot.STATE_IDLE,
		"done decays to idle at the deadline")
	# A hidden pet is a hollow ring, and it outranks the done transient: a green
	# dot must not cover the only signal saying the pet is gone.
	check(Dot.resolve("ok", 10, false, 1000) == Dot.STATE_HIDDEN,
		"hidden outranks done")
	# No reading at all is not a failure.
	check(Dot.resolve("sampling", null, true, -1) == Dot.STATE_IDLE,
		"a pending reading is idle, not an error")
	check(Dot.resolve("sampling", null, false, -1) == Dot.STATE_HIDDEN,
		"a pending reading on a hidden pet is hidden")
	# A non-numeric value must not be read as "busy".
	check(Dot.resolve("ok", "12", true, -1) == Dot.STATE_IDLE,
		"a string value is not a percentage")
	check(Dot.resolve("ok", null, true, -1) == Dot.STATE_IDLE,
		"a missing value is idle")


func _test_dot_colours() -> void:
	var secondary := Color(0.6, 0.6, 0.6)
	var accent := Palette.accent("blue")
	var done := Palette.DOT_DONE
	var error := Palette.DOT_ERROR
	check(Dot.color_for(Dot.STATE_ERROR, secondary, accent, done, error) == error,
		"error is the error swatch")
	check(Dot.color_for(Dot.STATE_WORKING, secondary, accent, done, error) == accent,
		"working is the accent")
	check(Dot.color_for(Dot.STATE_WAITING, secondary, accent, done, error) == accent,
		"waiting shares the accent, distinguished by its hollow shape")
	check(Dot.color_for(Dot.STATE_DONE, secondary, accent, done, error) == done,
		"done is the green")
	# Idle is neutral, not green: a green dot on an idle machine claims "all good".
	check(Dot.color_for(Dot.STATE_IDLE, secondary, accent, done, error) == secondary,
		"idle is the neutral tone, not green")
	check(Dot.color_for(Dot.STATE_HIDDEN, secondary, accent, done, error) == secondary,
		"hidden is the neutral tone")
	check(Palette.DOT_DONE != secondary, "the done green is distinct from the neutral tone")
