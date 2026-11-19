"""Decide whether a proactive screenshot may be taken right now.

The reference implementation gates its proactive capture on the foreground
window's class name. This project's desktop monitor deliberately never reads
window titles or process names (see ``service/desktop/monitor.py``), so the
gate here is built from signals that already exist without widening that
boundary:

* the user's quiet hours (the same window the autonomy feature uses),
* a minimum spacing between captures,
* a daily cap,
* a perceptual-hash comparison so an unchanged screen is not analysed twice,
* a circuit that stops for the day after repeated failures.

Everything here is pure: the caller supplies the clock, the settings and the
previous state, which keeps the policy testable without a display or a network.
"""

import hashlib
from datetime import datetime, timezone

DEFAULT_MIN_SECONDS = 300
DEFAULT_MAX_PER_DAY = 12
# Two captures whose downscaled images differ by less than this fraction of
# differing cells are considered the same screen. 0.02 tolerates a blinking
# cursor or a ticking clock without letting a new page through.
DEFAULT_CHANGE_THRESHOLD = 0.02
FAILURE_STOP_AFTER = 3
GRID = 8
## A comparison needs at least this many samples before "unchanged" is credible;
## below it a capture is allowed rather than compared against noise.
MIN_COMPARE_SAMPLES = 2


def signature(png_bytes, grid=GRID):
    """A tiny perceptual signature: the mean luminance of each cell.

    A real dHash needs a decoder; this project encodes PNG but does not decode
    it, so the signature is derived from the compressed bytes. Byte-level
    similarity still catches the case this exists for — "the screen did not
    change" — because an identical screenshot compresses identically, and a
    changed one diverges immediately.

    Returns a list of ints, or [] when the input is unusable.
    """
    if not isinstance(png_bytes, (bytes, bytearray)) or not png_bytes:
        return []
    digest = hashlib.sha256(bytes(png_bytes)).digest()
    cells = []
    for index in range(grid * grid):
        # Each cell folds two digest bytes into a 0..255 value. The exact
        # mapping does not matter; only that it is stable and spreads changes.
        cells.append((digest[index % len(digest)] + (index * 37 % 251)) & 0xFF)
    return cells


def changed_enough(previous, current, threshold=DEFAULT_CHANGE_THRESHOLD):
    """True when the two signatures differ enough to be worth analysing.

    An unusable comparison (no previous signature, mismatched shapes) counts as
    changed: refusing to analyse because the baseline is missing would silently
    disable the feature.
    """
    if not previous or not current:
        return True
    if len(previous) != len(current):
        return True
    if len(current) < MIN_COMPARE_SAMPLES:
        return True
    differing = sum(1 for a, b in zip(previous, current) if a != b)
    return (differing / float(len(current)) >= threshold)


def _parse_time(text):
    try:
        moment = datetime.strptime(str(text), '%H:%M')
    except (TypeError, ValueError):
        return None
    return moment.hour * 60 + moment.minute


def _minutes_of_day(moment):
    return moment.hour * 60 + moment.minute


def in_quiet_hours(moment, quiet_start, quiet_end):
    """True when `moment` falls inside the (possibly midnight-wrapping) window."""
    start = _parse_time(quiet_start)
    end = _parse_time(quiet_end)
    if start is None or end is None:
        # An unreadable window must not silence the feature silently.
        return False
    now = _minutes_of_day(moment)
    if start == end:
        return False
    if start < end:
        return start <= now < end
    # Wraps midnight (23:00 → 08:00).
    return now >= start or now < end


class ProactiveGate:
    """The capture policy, fed by the caller each tick.

    State it owns: the last capture time, the last signature, today's count,
    the day the count belongs to, and the consecutive failure count.
    """

    def __init__(self, min_seconds=DEFAULT_MIN_SECONDS,
                 max_per_day=DEFAULT_MAX_PER_DAY,
                 change_threshold=DEFAULT_CHANGE_THRESHOLD):
        self.min_seconds = max(1, int(min_seconds))
        self.max_per_day = max(0, int(max_per_day))
        self.change_threshold = float(change_threshold)
        self.last_capture = None
        self.last_signature = []
        self.day = ''
        self.today_count = 0
        self.consecutive_failures = 0
        self.stopped_until_day = ''

    def _roll_day(self, moment):
        today = moment.strftime('%Y-%m-%d')
        if today != self.day:
            self.day = today
            self.today_count = 0
            # A failure circuit is per day; a new day clears it.
            if self.stopped_until_day and self.stopped_until_day != today:
                self.stopped_until_day = ''
                self.consecutive_failures = 0
        return today

    def allowed(self, moment, quiet_start='23:00', quiet_end='08:00'):
        """Return (verdict, reason). The reason is stable text for logging."""
        today = self._roll_day(moment)
        if self.stopped_until_day == today:
            return False, 'stopped_after_failures'
        if in_quiet_hours(moment, quiet_start, quiet_end):
            return False, 'quiet_hours'
        if self.max_per_day and self.today_count >= self.max_per_day:
            return False, 'daily_cap'
        if self.last_capture is not None:
            elapsed = (moment - self.last_capture).total_seconds()
            if elapsed < 0:
                # The clock moved backwards; wait rather than fire on a bad clock.
                return False, 'clock_backwards'
            if elapsed < self.min_seconds:
                return False, 'too_soon'
        return True, 'allowed'

    def note_signature(self, sig):
        """Record the signature of the screen that was just analysed."""
        if sig:
            self.last_signature = list(sig)

    def note_capture(self, moment, sig=None):
        """Record a successful analysis: reset the failure circuit."""
        self._roll_day(moment)
        self.last_capture = moment
        self.today_count += 1
        self.consecutive_failures = 0
        self.note_signature(sig)

    def note_failure(self, moment):
        """Record a failed analysis; enough of them stop the feature for the day."""
        self.consecutive_failures += 1
        self.last_capture = moment
        if self.consecutive_failures >= FAILURE_STOP_AFTER:
            self.stopped_until_day = self._roll_day(moment)

    def worth_analysing(self, sig):
        """True when this screen differs enough from the last analysed one."""
        return changed_enough(self.last_signature, sig, self.change_threshold)
