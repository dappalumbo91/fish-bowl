//! Three niches. Structure is the free-energy source. Noise is the famine.

const std = @import("std");
const Rng = @import("rng.zig").Rng;

pub const NICHE_WEATHER: u8 = 0;
pub const NICHE_ARXIV: u8 = 1;
pub const NICHE_DATA: u8 = 2;
pub const NICHE_PEER: u8 = 3;

pub const CHUNK: usize = 8;

pub const Stream = struct {
    rng: Rng,
    w_period: u8 = 8,
    w_phase: f32 = 0,
    w_amp: f32 = 1.0,
    w_trend: f32 = 0.15,
    w_offset: f32 = 0,
    w_noise: f32 = 0.04,
    /// Period-3 wave riding on the slow carrier. A lag of the carrier leaves this behind.
    w_fast: f32 = 0.34,
    topic: u8 = 0,
    /// Cursor into the language tape. The token niche walks this in order.
    lang_i: u32 = 0,
    weights: [3]f32 = .{ 0.65, -0.45, 0.85 },
    /// Product x0*x1. A 3-weight line cannot close it. Regime flips retire the old coefficient.
    interact: f32 = 0.95,
    regime: u32 = 0,

    pub fn init(seed: u64) Stream {
        return .{ .rng = .{ .s = if (seed == 0) 1 else seed } };
    }

    pub fn clarity(self: Stream, noise_slider: f32) [3]f32 {
        const extra = 1.0 + noise_slider * 8.0;
        const weather_clarity = self.w_amp / (self.w_amp + self.w_noise * extra * 3.0);
        const topic_peak: f32 = 0.82;
        const arxiv_clarity = topic_peak / (topic_peak + noise_slider * 1.4);
        const data_noise: f32 = 0.05 * extra;
        const data_clarity = 0.55 / (0.55 + data_noise);
        return .{ weather_clarity, arxiv_clarity, data_clarity };
    }

    pub fn shiftRegime(self: *Stream) void {
        self.regime += 1;
        self.w_period = switch (self.w_period) {
            8 => 4,
            4 => 16,
            else => 8,
        };
        self.topic = (self.topic + 1) % 4;
        // Rotate the linear law. Old weights stop paying.
        const w0 = self.weights[0];
        self.weights[0] = self.weights[1];
        self.weights[1] = self.weights[2];
        self.weights[2] = -w0;
        self.w_trend = if (self.regime % 2 == 0) 0.15 else -0.2;
        const product = [_]f32{ 0.95, -0.80, 1.10, -0.60 };
        self.interact = product[self.regime % 4];
    }

    pub fn weather(self: *Stream, noise_slider: f32, live: []const f32, blend: f32, out: []f32) void {
        const period = @as(f32, @floatFromInt(self.w_period));
        const extra = 1.0 + noise_slider * 8.0;
        for (out, 0..) |*y, i| {
            const tt = self.w_phase + @as(f32, @floatFromInt(i));
            const cycle = tt - @floor(tt / 64.0) * 64.0;
            const slow = self.w_amp * @sin(6.28318530718 * tt / period);
            const fast = self.w_fast * @sin(6.28318530718 * tt / 3.0);
            const syn = self.w_offset + slow + fast + self.w_trend * cycle / 64.0 + self.w_noise * extra * self.rng.gaussian();
            if (live.len > 0 and blend > 0) {
                const li = @as(usize, @intFromFloat(@max(tt, 0))) % live.len;
                y.* = syn * (1.0 - blend) + live[li] * blend;
            } else {
                y.* = syn;
            }
        }
        self.w_phase += @as(f32, @floatFromInt(out.len));
    }

    /// Fold one byte of text into the 32-symbol alphabet. Letters are 0-25,
    /// a space is 26, a digit is 27, an apostrophe or hyphen is 28, and
    /// sentence punctuation is 29. Anything else is skipped.
    pub fn foldByte(c: u8) ?u8 {
        if (c == ' ' or c == '\n' or c == '\r' or c == '\t') return 26;
        const lower: u8 = if (c >= 'A' and c <= 'Z') c + 32 else c;
        if (lower >= 'a' and lower <= 'z') return lower - 'a';
        if (c >= '0' and c <= '9') return 27;
        if (c == '\'' or c == '-') return 28;
        if (c == '.' or c == ',' or c == '!' or c == '?' or c == ';' or c == ':') return 29;
        return null;
    }

    /// Replay a tokenized text in order. This is the lab language stream.
    pub fn playText(self: *Stream, text: []const u8, out: []u8) void {
        if (text.len == 0) return;
        for (out) |*tok| {
            tok.* = text[self.lang_i % text.len];
            self.lang_i += 1;
        }
    }

    pub fn arxiv(self: *Stream, noise_slider: f32, live: []const u8, blend: f32, out: []u8) void {
        const peak: u8 = (self.topic * 5) % 32;
        for (out) |*tok| {
            const roll = self.rng.unit();
            const syn: u8 = if (roll < 0.80 - noise_slider * 0.45)
                peak
            else if (roll < 0.92)
                (peak + 1 + @as(u8, @intCast(self.rng.int(3)))) % 32
            else
                @intCast(self.rng.int(32));
            if (live.len > 0 and blend > 0 and self.rng.unit() < blend) {
                tok.* = live[self.rng.int(live.len)];
            } else {
                tok.* = syn;
            }
        }
    }

    pub fn dataset(self: *Stream, noise_slider: f32, live_rows: []const [4]f32, blend: f32, out: [][4]f32) void {
        const extra = 1.0 + noise_slider * 8.0;
        for (out, 0..) |*row, i| {
            if (live_rows.len > 0 and blend > 0.95) {
                row.* = live_rows[i % live_rows.len];
                continue;
            }
            const x0 = self.rng.unit() * 2.0 - 1.0;
            const x1 = self.rng.unit() * 2.0 - 1.0;
            const x2 = self.rng.unit() * 2.0 - 1.0;
            const y = self.weights[0] * x0 + self.weights[1] * x1 + self.weights[2] * x2 + self.interact * x0 * x1 + 0.05 * extra * self.rng.gaussian();
            var built = [4]f32{ x0, x1, x2, y };
            if (live_rows.len > 0 and blend > 0) {
                const live = live_rows[i % live_rows.len];
                built[0] = built[0] * (1 - blend) + live[0] * blend;
                built[1] = built[1] * (1 - blend) + live[1] * blend;
                built[2] = built[2] * (1 - blend) + live[2] * blend;
                built[3] = built[3] * (1 - blend) + live[3] * blend;
            }
            row.* = built;
        }
    }
};

pub fn zscore(dest: []f32) void {
    if (dest.len == 0) return;
    var mean: f32 = 0;
    for (dest) |v| mean += v;
    mean /= @as(f32, @floatFromInt(dest.len));
    var variance: f32 = 0;
    for (dest) |v| {
        const d = v - mean;
        variance += d * d;
    }
    variance /= @as(f32, @floatFromInt(dest.len));
    const stdv = @sqrt(@max(variance, 1e-6));
    for (dest) |*v| v.* = (v.* - mean) / stdv;
}

test "weather period 8 repeats" {
    var s = Stream.init(7);
    s.w_noise = 0;
    s.w_trend = 0;
    s.w_offset = 0;
    s.w_fast = 0;
    var a: [8]f32 = undefined;
    var b: [8]f32 = undefined;
    s.weather(0, &.{}, 0, &a);
    s.weather(0, &.{}, 0, &b);
    var i: usize = 0;
    while (i < 8) : (i += 1) {
        try std.testing.expectApproxEqAbs(a[i], b[i], 1e-4);
    }
}

test "weather is a slow carrier plus a period-3 wave" {
    var s = Stream.init(3);
    s.w_noise = 0;
    s.w_trend = 0;
    s.w_offset = 0;
    s.w_period = 16;
    var w: [48]f32 = undefined;
    s.weather(0, &.{}, 0, &w);
    var carrier: f32 = 0;
    var closed: f32 = 0;
    for (w, 0..) |y, i| {
        const t = @as(f32, @floatFromInt(i));
        const slow = @sin(6.28318530718 * t / 16.0);
        const fast = s.w_fast * @sin(6.28318530718 * t / 3.0);
        const miss = y - slow;
        carrier += miss * miss;
        const left = y - slow - fast;
        closed += left * left;
    }
    try std.testing.expect(carrier > 1.0);
    try std.testing.expect(closed < 1e-4);
}

test "a dataset row keeps a product the three weights do not span" {
    var s = Stream.init(9);
    var rows: [32][4]f32 = undefined;
    s.dataset(0, &.{}, 0, &rows);
    var cov: f32 = 0;
    var var_p: f32 = 0;
    for (rows) |row| {
        const line = s.weights[0] * row[0] + s.weights[1] * row[1] + s.weights[2] * row[2];
        const prod = row[0] * row[1];
        cov += (row[3] - line) * prod;
        var_p += prod * prod;
    }
    try std.testing.expect(var_p > 0.2);
    const fitted = cov / var_p;
    try std.testing.expectApproxEqAbs(fitted, s.interact, 0.25);
}

test "letters fold into the 32 symbol alphabet" {
    try std.testing.expectEqual(@as(u8, 19), Stream.foldByte('t').?);
    try std.testing.expectEqual(@as(u8, 19), Stream.foldByte('T').?);
    try std.testing.expectEqual(@as(u8, 26), Stream.foldByte(' ').?);
    try std.testing.expectEqual(@as(u8, 29), Stream.foldByte('.').?);
    try std.testing.expect(Stream.foldByte('#') == null);
}

test "language replays the text in order" {
    var s = Stream.init(1);
    const text = [_]u8{ 19, 7, 4, 26, 2, 0, 19 };
    var a: [4]u8 = undefined;
    var b: [4]u8 = undefined;
    s.playText(&text, &a);
    s.playText(&text, &b);
    try std.testing.expectEqual(@as(u8, 19), a[0]);
    try std.testing.expectEqual(@as(u8, 7), a[1]);
    try std.testing.expectEqual(@as(u8, 4), a[2]);
    try std.testing.expectEqual(@as(u8, 26), a[3]);
    try std.testing.expectEqual(@as(u8, 2), b[0]);
    try std.testing.expectEqual(@as(u8, 0), b[1]);
    try std.testing.expectEqual(@as(u8, 19), b[2]);
    try std.testing.expectEqual(@as(u8, 19), b[3]);
}
