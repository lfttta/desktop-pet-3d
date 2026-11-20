extends RefCounted
## The capsule's status dot: five states, two channels (shape and colour).
##
## The reference implementation drives this from a richer state machine than this
## app has — it knows whether an agent is thinking, waiting for approval, offline.
## The states this app can honestly derive are the subset below; inventing the
## others would mean drawing a signal nothing produces.
##
## Shapes are a second channel on purpose: an 8 px dot's colour is the first thing
## a colour-blind eye loses, so "waiting" and "hidden" are hollow rings while
## "working" and "done" are solid.
##
## Priority is error > waiting > working > hidden > done > idle. A transient state
## must never hide an alarm, and "hidden" beats "done" because a hollow ring is the
## only thing that says "the pet is not there" — a 4 s green dot must not cover it.

const DOT_SOLID := "solid"
const DOT_HOLLOW := "hollow"
const DOT_GLYPH := "glyph"

const STATE_IDLE := "idle"
const STATE_WORKING := "working"
const STATE_DONE := "done"
const STATE_WAITING := "waiting"
const STATE_ERROR := "error"
const STATE_HIDDEN := "hidden"

## How long "just finished" stays on after a successful sample.
const DONE_MS := 4000

## A CPU reading at or above this means "working". The capsule already colours the
## value at 80, so the dot agrees with it instead of introducing a second threshold.
const WORKING_PERCENT := 80.0


## Resolve the dot from what this app actually knows.
##
## ``cpu_state`` and ``cpu_value`` come from the service's cpu segment;
## ``pet_visible`` is whether the pet is on screen; ``since_done_ms`` is how long
## ago the last readable sample arrived (negative when there was none).
static func resolve(cpu_state: String, cpu_value: Variant, pet_visible: bool,
		since_done_ms: int) -> String:
	# An unreadable machine is the one thing worth interrupting for.
	if cpu_state == "error":
		return STATE_ERROR
	if cpu_state != "ok":
		# No reading at all: not a failure, just nothing to say yet.
		if not pet_visible:
			return STATE_HIDDEN
		return STATE_IDLE
	var busy := false
	if cpu_value is int or cpu_value is float:
		busy = float(cpu_value) >= WORKING_PERCENT
	if busy:
		return STATE_WORKING
	# Nothing is happening, and the pet is gone: the hollow ring is the only signal
	# that explains an apparently dead capsule.
	if not pet_visible:
		return STATE_HIDDEN
	if since_done_ms >= 0 and since_done_ms < DONE_MS:
		return STATE_DONE
	return STATE_IDLE


## The dot's shape for one state.
static func shape_for(state: String) -> String:
	if state == STATE_ERROR:
		return DOT_GLYPH
	if state == STATE_WAITING or state == STATE_HIDDEN:
		return DOT_HOLLOW
	return DOT_SOLID


## The dot's colour for one state, given the style's secondary text colour and the
## user's accent.
##
## The green is reserved for "just finished" and the neutral tone for idle: a green
## dot on an idle machine reads as "all good", which is a claim this dot should not
## be making. Working is the accent, so the dot and the dock strip share one hue.
static func color_for(state: String, secondary: Color, accent: Color,
		done_color: Color, error_color: Color) -> Color:
	if state == STATE_ERROR:
		return error_color
	if state == STATE_WORKING or state == STATE_WAITING:
		return accent
	if state == STATE_DONE:
		return done_color
	return secondary
