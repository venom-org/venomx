//! What the host terminal can draw: heavy box lines and the fang `◤`, from
//! `TERM` and the locale. The screen draws by it, and `doctor` reports the
//! same answer for the server's own environment.

const std = @import("std");

/// What the host terminal can draw (heavy lines are
/// optional, the fang `◤` has a fallback). `doctor` reports the same answer.
pub const Support = struct {
    heavy: bool = true,
    fang: bool = true,

    pub const heavy_fallback = "ASCII frames (+ - |), the focus in the signal colour";
    pub const fang_fallback = "/";

    /// A Linux console, a dumb terminal or an explicit non-UTF-8 locale
    /// cannot draw box lines beyond ASCII or the triangle. An unset locale
    /// is assumed to be fine.
    pub fn detect(
        term_name: ?[]const u8,
        lc_all: ?[]const u8,
        lc_ctype: ?[]const u8,
        lang: ?[]const u8,
    ) Support {
        var ok = true;
        if (term_name) |t| {
            const vt_digit = t.len > 2 and
                std.mem.startsWith(u8, t, "vt") and
                std.ascii.isDigit(t[2]);
            if (std.mem.eql(u8, t, "linux") or std.mem.eql(u8, t, "dumb") or vt_digit) ok = false;
        }
        const locale = for ([_]?[]const u8{ lc_all, lc_ctype, lang }) |v| {
            if (v) |s| if (s.len > 0) break s;
        } else null;
        if (locale) |l| if (!utf8Locale(l)) {
            ok = false;
        };
        return .{ .heavy = ok, .fang = ok };
    }

    pub fn fangCut(self: Support) []const u8 {
        return if (self.fang) "◤" else fang_fallback;
    }
};

fn utf8Locale(l: []const u8) bool {
    var buf: [64]u8 = undefined;
    const n = @min(l.len, buf.len);
    const lower = std.ascii.lowerString(buf[0..n], l[0..n]);
    return std.mem.indexOf(u8, lower, "utf-8") != null or
        std.mem.indexOf(u8, lower, "utf8") != null;
}

/// What the host terminal can draw, from `TERM` and the locale.
pub fn hostSupport(environ: std.process.Environ) Support {
    return Support.detect(
        environ.getPosix("TERM"),
        environ.getPosix("LC_ALL"),
        environ.getPosix("LC_CTYPE"),
        environ.getPosix("LANG"),
    );
}

test "support detection" {
    const t = std.testing;
    try t.expect(Support.detect("xterm-256color", null, null, "en_US.UTF-8").heavy);
    try t.expect(Support.detect("xterm", null, null, null).heavy);
    try t.expect(!Support.detect("linux", null, null, "en_US.UTF-8").heavy);
    try t.expect(!Support.detect("xterm", null, null, "C").fang);
    try t.expect(!Support.detect("xterm", "POSIX", null, "en_US.UTF-8").heavy);
    try t.expect(Support.detect("xterm", "", null, "en_US.utf8").heavy);
}
