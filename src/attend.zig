//! One attention head over the last 16 tokenized samples.
//! Weights are not an external model. A second predict codon turns the head
//! on. Offspring inherit the weights, the mutation slider kicks a few of them,
//! and each paid window nudges them by the prediction error. The head earns
//! a meal only when its forecast beats persistence.

const std = @import("std");
const Rng = @import("rng.zig").Rng;

pub const LAGS: usize = 16;
pub const VOCAB: usize = 32;

pub const Head = struct {
    q: [LAGS]f32 = .{0} ** LAGS,
    u: [VOCAB]f32 = .{0} ** VOCAB,
    uq: [VOCAB]f32 = .{0} ** VOCAB,
    hist_v: [3][LAGS]f32 = .{.{0} ** LAGS} ** 3,
    hist_t: [3][LAGS]u8 = .{.{0} ** LAGS} ** 3,
    hist_n: [3]u8 = .{ 0, 0, 0 },
    ema: [3]f32 = .{ -0.05, -0.05, -0.05 },
    ready: u8 = 0,
    last: u8 = 0,
};

const LR: f32 = 0.12;
const CLAMP: f32 = 2.2;

fn quantize(w: f32) i8 {
    const s = std.math.clamp(w / CLAMP, -1.0, 1.0);
    const q: i16 = @intFromFloat(@round(s * 127.0));
    return @intCast(std.math.clamp(q, -127, 127));
}

fn dequant(q: i8) f32 {
    return @as(f32, @floatFromInt(q)) / 127.0 * CLAMP;
}

/// Pack the kernels into 80 signed bytes. History is not part of the prior.
pub fn exportPrior(h: *const Head, out: *[80]i8) void {
    var i: usize = 0;
    while (i < LAGS) : (i += 1) out[i] = quantize(h.q[i]);
    var u: usize = 0;
    while (u < VOCAB) : (u += 1) out[LAGS + u] = quantize(h.u[u]);
    u = 0;
    while (u < VOCAB) : (u += 1) out[LAGS + VOCAB + u] = quantize(h.uq[u]);
}

/// Install a saved prior and mark the head awake, so wake() will not wipe it.
pub fn importPrior(h: *Head, prior: *const [80]i8) void {
    var i: usize = 0;
    while (i < LAGS) : (i += 1) h.q[i] = dequant(prior[i]);
    var u: usize = 0;
    while (u < VOCAB) : (u += 1) h.u[u] = dequant(prior[LAGS + u]);
    u = 0;
    while (u < VOCAB) : (u += 1) h.uq[u] = dequant(prior[LAGS + VOCAB + u]);
    h.ready = 1;
}

pub fn wake(h: *Head) void {
    if (h.ready != 0) return;
    var i: usize = 0;
    while (i < VOCAB) : (i += 1) {
        h.u[i] = 0.02 * (@as(f32, @floatFromInt(i % 5)) - 2.0);
        h.uq[i] = 0.02 * (@as(f32, @floatFromInt(i % 7)) - 3.0);
    }
    h.ready = 1;
}

pub fn mutate(h: *Head, rng: *Rng, slider: f32) void {
    if (h.ready == 0 or slider <= 0.001) return;
    const draws: usize = 6;
    var n: usize = 0;
    while (n < draws) : (n += 1) {
        if (!rng.chance(0.4 * slider)) continue;
        const kick = (rng.unit() - 0.5) * 0.55;
        const which = rng.int(LAGS + VOCAB + VOCAB);
        if (which < LAGS) {
            h.q[which] = clip(h.q[which] + kick);
        } else if (which < LAGS + VOCAB) {
            const at = which - LAGS;
            h.u[at] = clip(h.u[at] + kick);
        } else {
            const at = which - LAGS - VOCAB;
            h.uq[at] = clip(h.uq[at] + kick);
        }
    }
}

pub fn binOf(x: f32) u8 {
    const z = std.math.clamp(x, -2.0, 2.0);
    const t = (z + 2.0) / 4.0;
    const b: u8 = @intFromFloat(@floor(t * 31.0));
    return @min(b, 31);
}

pub fn tokenScale(tok: u8) f32 {
    return (@as(f32, @floatFromInt(tok & 31)) - 15.5) / 15.5;
}

/// Forecast each new sample from the tokenized history, then learn.
/// `values` and `tokens` are the window just paid for. History is per niche.
pub fn read(h: *Head, niche: u8, values: []const f32, tokens: []const u8) f32 {
    wake(h);
    const ni: usize = @min(niche, 2);
    const n = @min(values.len, tokens.len);
    var ctx_v: [32]f32 = undefined;
    var ctx_t: [32]u8 = undefined;
    const hn: usize = h.hist_n[ni];
    var c: usize = 0;
    while (c < hn and c < LAGS) : (c += 1) {
        ctx_v[c] = h.hist_v[ni][c];
        ctx_t[c] = h.hist_t[ni][c];
    }
    var sse_base: f32 = 0;
    var sse_model: f32 = 0;
    var t: usize = 0;
    while (t < n) : (t += 1) {
        if (c > 0) {
            const yhat = step(h, ctx_v[0..c], ctx_t[0..c], values[t]);
            const be = values[t] - ctx_v[c - 1];
            const me = values[t] - yhat;
            sse_base += be * be;
            sse_model += me * me;
        }
        if (c < 32) {
            ctx_v[c] = values[t];
            ctx_t[c] = tokens[t] & 31;
            c += 1;
        }
    }
    const keep = @min(c, LAGS);
    const start = c - keep;
    var i: usize = 0;
    while (i < keep) : (i += 1) {
        h.hist_v[ni][i] = ctx_v[start + i];
        h.hist_t[ni][i] = ctx_t[start + i];
    }
    h.hist_n[ni] = @intCast(keep);
    if (sse_base < 1e-8) return 0;
    const gain = std.math.clamp((sse_base - sse_model) / (sse_base + 1e-4), -1.0, 1.0);
    h.ema[ni] = h.ema[ni] * 0.7 + gain * 0.3;
    return gain;
}

fn clip(x: f32) f32 {
    return std.math.clamp(x, -CLAMP, CLAMP);
}

fn step(h: *Head, ctx_v: []const f32, ctx_t: []const u8, target: f32) f32 {
    const full = ctx_v.len;
    const n = @min(full, LAGS);
    const base = full - n;
    const cur = ctx_t[full - 1] & 31;
    const uq = h.uq[cur];
    const tau: f32 = 0.22;
    var raw: [LAGS]f32 = undefined;
    var alpha: [LAGS]f32 = undefined;
    var max_l: f32 = -1e9;
    var i: usize = 0;
    while (i < n) : (i += 1) {
        const lag = n - i;
        const qv: f32 = if (lag < LAGS) h.q[lag] else 0;
        raw[i] = uq * h.u[ctx_t[base + i] & 31] + qv;
        const s = raw[i] / tau;
        alpha[i] = s;
        if (s > max_l) max_l = s;
    }
    var sum: f32 = 0;
    i = 0;
    while (i < n) : (i += 1) {
        const e = @exp(alpha[i] - max_l);
        alpha[i] = e;
        sum += e;
    }
    if (sum < 1e-8) sum = 1;
    var yhat: f32 = 0;
    i = 0;
    while (i < n) : (i += 1) {
        alpha[i] /= sum;
        yhat += alpha[i] * ctx_v[base + i];
    }
    const err = yhat - target;
    var dot: f32 = 0;
    i = 0;
    while (i < n) : (i += 1) dot += alpha[i] * err * ctx_v[base + i];
    var duq: f32 = 0;
    i = 0;
    while (i < n) : (i += 1) {
        const ds = alpha[i] * (err * ctx_v[base + i] - dot) / tau;
        const lag = n - i;
        if (lag > 0 and lag < LAGS) h.q[lag] = clip(h.q[lag] - LR * ds);
        const ti = ctx_t[base + i] & 31;
        const u_before = h.u[ti];
        h.u[ti] = clip(h.u[ti] - LR * ds * uq);
        duq += ds * u_before;
    }
    h.uq[cur] = clip(h.uq[cur] - LR * duq);
    return yhat;
}

test "attention learns a peaked token better than persistence" {
    var h = Head{};
    var rng = Rng{ .s = 11 };
    var last: f32 = 0;
    var n: usize = 0;
    while (n < 10) : (n += 1) {
        var values: [8]f32 = undefined;
        var tokens: [8]u8 = undefined;
        var i: usize = 0;
        while (i < 8) : (i += 1) {
            const tok: u8 = if (rng.unit() < 0.82) 4 else @intCast(rng.int(32));
            tokens[i] = tok;
            values[i] = tokenScale(tok);
        }
        last = read(&h, 1, &values, &tokens);
    }
    try std.testing.expect(last > 0.15);
}

test "attention learns a period-8 wave from earlier samples" {
    var h = Head{};
    var last: f32 = 0;
    var n: usize = 0;
    while (n < 10) : (n += 1) {
        var values: [8]f32 = undefined;
        var tokens: [8]u8 = undefined;
        var i: usize = 0;
        while (i < 8) : (i += 1) {
            const t = @as(f32, @floatFromInt(n * 8 + i));
            values[i] = @sin(6.28318530718 * t / 8.0);
            tokens[i] = binOf(values[i]);
        }
        last = read(&h, 0, &values, &tokens);
    }
    try std.testing.expect(last > 0.2);
}

test "the first weather window does not mint a free attention meal" {
    var h = Head{};
    var values: [8]f32 = undefined;
    var tokens: [8]u8 = undefined;
    var i: usize = 0;
    while (i < 8) : (i += 1) {
        values[i] = @sin(6.28318530718 * @as(f32, @floatFromInt(i)) / 8.0);
        tokens[i] = binOf(values[i]);
    }
    const gain = read(&h, 0, &values, &tokens);
    try std.testing.expect(gain < 0.2);
}

test "a quantized prior round-trips the kernels" {
    var h = Head{};
    wake(&h);
    h.q[3] = 1.1;
    h.u[4] = -0.8;
    h.uq[9] = 0.4;
    var prior: [80]i8 = .{0} ** 80;
    exportPrior(&h, &prior);
    var back = Head{};
    importPrior(&back, &prior);
    try std.testing.expect(back.ready == 1);
    try std.testing.expect(@abs(back.q[3] - 1.1) < 0.03);
    try std.testing.expect(@abs(back.u[4] + 0.8) < 0.03);
    try std.testing.expect(@abs(back.uq[9] - 0.4) < 0.03);
    wake(&back);
    try std.testing.expect(@abs(back.q[3] - 1.1) < 0.03);
}
