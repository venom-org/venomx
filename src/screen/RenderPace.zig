//! When the attach screen may draw. Two rules, in microseconds on the
//! monotonic clock:
//!
//! - **The gate.** Draws are at least `gate_us` apart while output keeps
//!   arriving, so a flood is not redrawn faster than a host can show it.
//! - **Quiet socket.** Once the socket has given nothing for `quiet_us`, the
//!   output has paused: the screen draws then instead of waiting out the gate,
//!   so the last screen of a burst is not late. Such an early draw takes the
//!   next gate's turn, and only the next one: the gate after it moves one
//!   `gate_us` later, so a steady trickle of small frames draws no more often
//!   than the gate allows.
//!
//! Waiting until `quiet_us` has passed, not drawing as soon as a read would
//! block, matters: mid-burst the server's frames come a little apart, and
//! drawing in those gaps leaves the screen behind the stream.
//!
//! Only the decision lives here. The attach loop tells it when bytes came and
//! when it drew, draws when `wait` is 0 and something is damaged, and otherwise
//! sleeps for `wait`; it never wakes for this while nothing is damaged.

const std = @import("std");

const RenderPace = @This();

/// The shortest time between two draws while output keeps coming.
gate_us: i64 = 8 * std.time.us_per_ms,
/// How long the socket stays silent before a burst counts as over.
quiet_us: i64 = std.time.us_per_ms,
/// The gate is open from here on. A draw moves it one gate past the later of
/// now and its old place.
open_at: i64 = 0,
/// When the socket last gave bytes; null before it ever did.
received_at: ?i64 = null,

/// The socket gave bytes at `now`: the end of a read, not its start, so the
/// time spent taking a burst in does not count as quiet.
pub fn received(pace: *RenderPace, now: i64) void {
    pace.received_at = now;
}

/// A draw happened at `now`.
pub fn drew(pace: *RenderPace, now: i64) void {
    pace.open_at = @max(now, pace.open_at) + pace.gate_us;
}

/// Microseconds until a damaged screen may draw; 0 means draw now.
pub fn wait(pace: RenderPace, now: i64) i64 {
    if (now >= pace.open_at) return 0;
    const received_at = pace.received_at orelse return pace.open_at - now;
    // Early only into the next gate's turn, never the one after it.
    const early = @max(received_at + pace.quiet_us, pace.open_at - pace.gate_us);
    return @max(0, @min(early, pace.open_at) - now);
}

/// What `simulate` feeds: one frame every `period_us` from 0 until `stop_us`,
/// none from `pause_from_us` until `pause_to_us`.
const Feed = struct {
    period_us: i64,
    stop_us: i64,
    pause_from_us: i64 = 0,
    pause_to_us: i64 = 0,

    fn lastFrame(feed: Feed) i64 {
        return @divTrunc(feed.stop_us, feed.period_us) * feed.period_us;
    }
};

/// Steps the clock in 50 us, feeds `pace` the frames of `feed`, and draws
/// whenever the screen is damaged and `wait` allows. Returns the number of
/// draws and when the last one happened.
fn simulate(feed: Feed) struct { draws: usize, last: i64 } {
    const step_us = 50;
    var pace: RenderPace = .{};
    var damaged = false;
    var draws: usize = 0;
    var last: i64 = 0;
    var now: i64 = 0;
    while (now < feed.stop_us + 20 * std.time.us_per_ms) : (now += step_us) {
        const paused = now >= feed.pause_from_us and now < feed.pause_to_us;
        if (now <= feed.stop_us and !paused and @mod(now, feed.period_us) == 0) {
            pace.received(now);
            damaged = true;
        }
        if (damaged and pace.wait(now) == 0) {
            pace.drew(now);
            damaged = false;
            draws += 1;
            last = now;
        }
    }
    return .{ .draws = draws, .last = last };
}

test "RenderPace: a frame with the gate open draws at once; the gate bounds the next" {
    var pace: RenderPace = .{};
    pace.received(1_000);
    try std.testing.expectEqual(@as(i64, 0), pace.wait(1_000));
    pace.drew(1_000);

    // More output 100 us later: the socket must stay quiet for 1 ms first.
    pace.received(1_100);
    try std.testing.expectEqual(@as(i64, 1_000), pace.wait(1_100));
    try std.testing.expectEqual(@as(i64, 0), pace.wait(2_100));

    // That early draw took the gate's turn at 9 ms: the next opens at 17 ms,
    // and a quiet socket may not bring it before 9 ms.
    pace.drew(2_100);
    try std.testing.expectEqual(@as(i64, 17_000), pace.open_at);
    pace.received(2_200);
    try std.testing.expectEqual(@as(i64, 9_000 - 3_200), pace.wait(3_200));
    try std.testing.expectEqual(@as(i64, 0), pace.wait(9_000));
}

test "RenderPace: draws through bursts, trickles and pauses stay within the gate" {
    const ms = std.time.us_per_ms;
    const cases = [_]struct {
        name: []const u8,
        feed: Feed,
        /// No more draws than the gate allows over the run, plus the one
        /// after the end.
        max_draws: usize,
        /// The last draw comes at most this long after the last frame.
        max_tail_us: i64,
    }{
        // A flood: frames 100 us apart for a second, then nothing.
        .{
            .name = "flood",
            .feed = .{ .period_us = 100, .stop_us = 1000 * ms + 500 },
            .max_draws = 127,
            .max_tail_us = ms,
        },
        // A flood that pauses for 2 ms halfway: the early draw in the pause
        // does not delay the one after the end.
        .{
            .name = "flood with a pause",
            .feed = .{
                .period_us = 100,
                .stop_us = 1000 * ms + 500,
                .pause_from_us = 500 * ms + 100,
                .pause_to_us = 502 * ms,
            },
            .max_draws = 128,
            .max_tail_us = ms,
        },
        // A short burst: one draw at its start, one right after it.
        .{
            .name = "short burst",
            .feed = .{ .period_us = 100, .stop_us = 5 * ms },
            .max_draws = 2,
            .max_tail_us = ms,
        },
        // Small frames 2 ms and 4 ms apart: every gap is quiet, yet the
        // trickle draws no more often than the gate, and so its end may wait
        // for the gate as it does without the quiet rule.
        .{
            .name = "trickle",
            .feed = .{ .period_us = 2 * ms, .stop_us = 1000 * ms },
            .max_draws = 127,
            .max_tail_us = 8 * ms,
        },
        .{
            .name = "slow trickle",
            .feed = .{ .period_us = 4 * ms, .stop_us = 1000 * ms },
            .max_draws = 127,
            .max_tail_us = 8 * ms,
        },
    };
    for (cases) |c| {
        const got = simulate(c.feed);
        const tail = got.last - c.feed.lastFrame();
        if (got.draws > c.max_draws or tail > c.max_tail_us) {
            std.debug.print("{s}: {d} draws, the last {d} us after the last frame\n", .{
                c.name,
                got.draws,
                tail,
            });
            return error.TestUnexpectedResult;
        }
    }
}
