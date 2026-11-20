extends RefCounted
## Palette for the island's three styles, mirroring the reference implementation.
##
## Pure data and pure functions, so the colours can be asserted without a window.
## Three styles, each with its own background, text tones, keyline, divider and
## alert colours:
##
## - `dark`   a near-black slab with light text; the default
## - `light`  white with dark text
## - `glass`  a pale blue gradient with a refraction edge
##
## Every background alpha is multiplied by the user's opacity (0.4-1.0), which is
## what makes the capsule translucent on a bright wallpaper. The keyline and the
## alert colours deliberately do **not** scale with opacity: an outline that fades
## with the fill stops reading as an edge, and a warning that fades stops warning.

const STYLES := ["dark", "light", "glass"]
## Accent swatches, shared by the dock strip's edge line and the working pulse.
const ACCENTS := {
	"blue": Color("40b8ff"),
	"green": Color("34c77b"),
	"purple": Color("9b7bff"),
	"pink": Color("ff7ab8"),
	"orange": Color("ffa94d"),
}
const DEFAULT_ACCENT := "blue"
const OPACITY_MIN := 0.4
const OPACITY_MAX := 1.0

## Warning / critical value colours. The light style uses the same hue at a lower
## lightness, which is what keeps an amber readable on white instead of washing
## out.
const ALERT_WARN_DARK := Color("f0b44c")
const ALERT_CRIT_DARK := Color("f2777a")
const ALERT_WARN_LIGHT := Color("95702f")
const ALERT_CRIT_LIGHT := Color("964a4c")

## Status dot colours. The green is reserved for "just finished"; an idle pet is
## the neutral secondary tone, not green — a green dot on an idle machine reads as
## "all good" rather than "nothing happened yet".
const DOT_DONE := Color("50dc78")
const DOT_ERROR := Color("f2777a")
const DOT_GLYPH := Color(1, 1, 1, 1)


static func is_style(value: String) -> bool:
	return STYLES.has(value)


static func accent(name: String) -> Color:
	if ACCENTS.has(name):
		return ACCENTS[name]
	return ACCENTS[DEFAULT_ACCENT]


static func clamp_opacity(value: float) -> float:
	return clampf(value, OPACITY_MIN, OPACITY_MAX)


## The capsule's fill, text and secondary text for one style at one opacity.
##
## The glass style returns a plain colour here rather than a gradient: Godot's
## `StyleBoxFlat` can carry a gradient but its four stops are fixed at build time,
## so the gradient is applied by the caller with `set_bg_gradient`. What this
## function guarantees is the *top* stop, which is what the edge reads as.
static func palette(style: String, opacity: float) -> Dictionary:
	var alpha := clamp_opacity(opacity)
	if style == "light":
		return {
			"background": Color(1, 1, 1, 242.0 / 255.0 * alpha),
			"text": Color("1f2328"),
			"secondary": Color("6b7280"),
			"keyline": Color(0, 0, 0, 28.0 / 255.0),
			"divider": Color(31.0 / 255.0, 35.0 / 255.0, 40.0 / 255.0, 31.0 / 255.0),
		}
	if style == "glass":
		return {
			"background": Color(1, 1, 1, 214.0 / 255.0 * alpha),
			"text": Color("232d3c"),
			"secondary": Color("5a697d"),
			"keyline": Color(0, 0, 0, 28.0 / 255.0),
			"divider": Color(35.0 / 255.0, 45.0 / 255.0, 60.0 / 255.0, 36.0 / 255.0),
		}
	return {
		"background": Color(28.0 / 255.0, 30.0 / 255.0, 38.0 / 255.0, 235.0 / 255.0 * alpha),
		"text": Color("ebeef5"),
		"secondary": Color("a0aabe"),
		"keyline": Color(1, 1, 1, 52.0 / 255.0),
		"divider": Color(1, 1, 1, 36.0 / 255.0),
	}


## The glass gradient's four stops, top to bottom.
##
## The 0.48/0.52 pair is a light-dark flip only a few percent apart: that is the
## refraction edge that makes the slab read as glass rather than as pale plastic.
static func glass_stops(opacity: float) -> Array:
	var alpha := clamp_opacity(opacity)
	return [
		{"offset": 0.00, "color": Color(1, 1, 1, 214.0 / 255.0 * alpha)},
		{"offset": 0.48, "color": Color(234.0 / 255.0, 244.0 / 255.0, 1.0,
			168.0 / 255.0 * alpha)},
		{"offset": 0.52, "color": Color(220.0 / 255.0, 235.0 / 255.0, 1.0,
			146.0 / 255.0 * alpha)},
		{"offset": 1.00, "color": Color(244.0 / 255.0, 249.0 / 255.0, 1.0,
			196.0 / 255.0 * alpha)},
	]


## The colour for one alert level in one style. `""` means "no alert", which is
## also what an unknown level gets.
static func alert_color(style: String, level: String) -> Color:
	if level != "warn" and level != "crit":
		return Color(0, 0, 0, 0)
	var light := style == "light"
	if level == "crit":
		return ALERT_CRIT_LIGHT if light else ALERT_CRIT_DARK
	return ALERT_WARN_LIGHT if light else ALERT_WARN_DARK


## Whether this style needs a dark glyph on a light background. Used by the status
## dot's error glyph and by any overlay drawn on top of the capsule.
static func is_light_background(style: String) -> bool:
	return style == "light"
