//! The clocks every side reads: monotonic ms for deadlines and intervals,
//! wall ms for timestamps that are stored or shown. Both come from venom-std's
//! `sys.clock`; this file only adds the test seam's wall-clock offset.

const sys = @import("sys");

/// Milliseconds on the monotonic clock. Only differences mean anything.
pub const monotonicMs = sys.clock.monotonicMs;

/// Added to the wall clock. Only the test seam sets it, to make the clock
/// jump (`VENOMX_TEST_CLOCK_OFFSET_MS`); 0 otherwise.
pub var wall_offset_ms: i64 = 0;

/// Milliseconds since the Unix epoch, plus `wall_offset_ms`.
pub fn wallMs() i64 {
    return sys.clock.realtimeMs() + wall_offset_ms;
}
