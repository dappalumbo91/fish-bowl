//! Genotype is the tape. Phenotype is the decoder plus a small learned model.
//! Credits are minted only when that model beats persistence on a window the
//! organism paid to read. Nothing in here is an external fitness score.

const std = @import("std");
const attend = @import("attend.zig");
const genome = @import("genome.zig");
const Rng = @import("rng.zig").Rng;

pub const Organism = struct {
    alive: bool = false,
    id: u32 = 0,
    parent: u32 = 0,
    root: u32 = 0,
    generation: u16 = 0,
    birth: u64 = 0,
    species: u32 = 0,
    credits: f32 = 0,
    x: f32 = 0,
    y: f32 = 0,
    vx: f32 = 0,
    vy: f32 = 0,
    genome_buf: [genome.MAX_GENOME]u8 = undefined,
    glen: u16 = 0,
    ph: genome.Phenotype = .{},
    active_feed: u8 = 0,
    active_predict: u8 = 0,
    feed_ema: [genome.MAX_FEED]f32 = [_]f32{0} ** genome.MAX_FEED,
    // One score per niche so a duplicated predictor can specialize
    // without a bad meal on another feed wiping it out.
    predict_ema: [3][genome.MAX_PREDICT]f32 = [_][genome.MAX_PREDICT]f32{[_]f32{0} ** genome.MAX_PREDICT} ** 3,
    ring: [16]f32 = .{0} ** 16,
    ring_i: u8 = 0,
    seen: u16 = 0,
    ewma: f32 = 0,
    slope: f32 = 0,
    counts: [32]u16 = .{0} ** 32,
    lms: [3]f32 = .{ 0, 0, 0 },
    lms_seen: u16 = 0,
    /// Linear fit on the change in y. Used by the second linear gene.
    dms: [3]f32 = .{ 0, 0, 0 },
    prev_x: [3]f32 = .{ 0, 0, 0 },
    /// Last token that followed each symbol. The token-pair gene reads this.
    follow: [32]u8 = .{0} ** 32,
    /// Up to four next letters kept per symbol, with how often each was seen.
    /// The third symbol gene reads the strongest. The pair gene still reads `follow`.
    lex_s: [32][4]u8 = [_][4]u8{[_]u8{0} ** 4} ** 32,
    lex_n: [32][4]u8 = [_][4]u8{[_]u8{0} ** 4} ** 32,
    /// Leftover after the slow operator. The residual mixer reads this.
    resid: [16]f32 = .{0} ** 16,
    resid_i: u8 = 0,
    resid_seen: u16 = 0,
    /// Actual samples heard while correcting a peer. Seeds the publisher's lag.
    heard: [16]f32 = .{0} ** 16,
    heard_i: u8 = 0,
    heard_seen: u16 = 0,
    /// One weight on x0*x1. Trained only by the linear residual mixer.
    inter: f32 = 0,
    /// Slow meal gain. The archive reads it. It is not a credit.
    gain_ema: f32 = 0,
    /// Regime flips this body lived through.
    regimes: u16 = 0,
    last_gain: f32 = 0,
    /// Credits minted by beating persistence. Spent seed and upkeep do not add.
    earned: f32 = 0,
    births: u16 = 0,
    last_niche: u8 = 0,
    dormant: bool = false,
    throttle: bool = false,
    boost: bool = false,
    want_emit: bool = false,
    peer_bias: u8 = 0,
    meals: [8]Meal = .{Meal{}} ** 8,
    nmeals: u8 = 0,
    /// One distilled law per niche. A treat is paid only when a law predicts
    /// samples it was not fit on. The law is not a fitness score.
    laws: [3]Law = .{ .{}, .{}, .{} },
    attn: attend.Head = .{},
    uses: u16 = 0,
    /// Meals that paid a treat, or that used the attention head and beat persistence.
    /// Not copied to children. This is what paces gene growth.
    learned: u16 = 0,
    elaborations: u8 = 0,
    treats: f32 = 0,

    pub fn bases(self: *const Organism) []const u8 {
        return self.genome_buf[0..self.glen];
    }

    pub fn basesMut(self: *Organism) []u8 {
        return self.genome_buf[0..self.glen];
    }

    pub fn refresh(self: *Organism) void {
        self.ph = genome.decode(self.bases());
        self.species = genome.speciesHash(self.ph);
        if (self.active_feed >= self.ph.nfeeds) self.active_feed = 0;
        if (self.active_predict >= self.ph.npredicts) self.active_predict = 0;
    }

    pub fn noteMeal(self: *Organism, niche: u8, gain: f32, treat: f32, law: u8, detail: u8) void {
        var i: usize = 7;
        while (i > 0) : (i -= 1) self.meals[i] = self.meals[i - 1];
        self.meals[0] = .{ .niche = niche, .gain = gain, .treat = treat, .law = law, .detail = detail };
        if (self.nmeals < 8) self.nmeals += 1;
    }
};

pub const Meal = struct {
    niche: u8 = 0,
    gain: f32 = 0,
    treat: f32 = 0,
    law: u8 = 0,
    detail: u8 = 0,
};

/// A compact law read out of a window. kind 1 is a seasonal lag, 2 a language
/// law, 3 a 3-weight linear fit. A language token below 32 is the common
/// letter. 32 means the last-letter table beat that letter. 33 means the
/// four remembered letters beat the last-letter table. 34 means the two-letter
/// reader beat those four letters. 34 is still read by the symbol-mix gene.

pub const Law = struct {
    kind: u8 = 0,
    lag: u8 = 0,
    token: u8 = 0,
    w0: f32 = 0,
    w1: f32 = 0,
    w2: f32 = 0,
    gain: f32 = 0,

    pub fn detail(self: Law) u8 {
        return switch (self.kind) {
            1 => self.lag,
            2 => self.token,
            else => 0,
        };
    }
};

pub const Read = struct {
    gain: f32 = 0,
    treat: f32 = 0,
    law: Law = .{},
};

fn predictNumeric(o: *const Organism, mode: u8, last: f32) f32 {
    const lag = genome.lagOf(mode);
    return switch (mode) {
        0 => last,
        1 => o.ewma,
        2 => last + o.slope,
        3, 4, 5 => if (lag > 0 and o.seen >= lag)
            o.ring[(o.ring_i + 16 - lag) % 16]
        else
            last,
        8 => if (o.seen >= 2) blk: {
            const prev = o.ring[(o.ring_i + 14) % 16];
            break :blk last + (last - prev);
        } else last,
        9 => varianceGate(o, last),
        10 => if (o.seen >= 8) blk: {
            const older = o.ring[(o.ring_i + 16 - 8) % 16];
            break :blk last + (last - older) / 8.0;
        } else last,
        11 => crossLag(o, 4, 8, last),
        12 => crossLag(o, 8, 16, last),
        13 => lagAgree(o, last),
        else => last,
    };
}

pub fn observeNumeric(o: *Organism, samples: []const f32, mode: u8) f32 {
    var sse_base: f32 = 0;
    var sse_model: f32 = 0;
    var n: f32 = 0;
    // Modes 16-23 run the base operator, then a period-3 lag on what it missed.
    const mixing = mode >= 16 and mode < 24;
    const base: u8 = if (mixing) mode - 16 else mode;
    for (samples) |x| {
        if (o.seen > 0) {
            const last = o.ring[(o.ring_i + 15) % 16];
            const base_err = x - last;
            sse_base += base_err * base_err;
            const slow = predictNumeric(o, if (mixing) base else mode, last);
            const pred = if (mixing) slow + residualAt(o, 3) else slow;
            const model_err = x - pred;
            sse_model += model_err * model_err;
            n += 1;
            if (mixing) pushResid(o, x - slow);
            o.slope = o.slope * 0.75 + (x - last) * 0.25;
        }
        o.ewma = if (o.seen == 0) x else o.ewma * 0.9 + x * 0.1;
        o.ring[o.ring_i] = x;
        o.ring_i = (o.ring_i + 1) % 16;
        o.seen +|= 1;
    }
    if (n == 0 or sse_base < 1e-8) return 0;
    const gain = (sse_base - sse_model) / (sse_base + 1e-4);
    return std.math.clamp(gain, -1.0, 1.0);
}

pub fn observeTokens(o: *Organism, tokens: []const u8, mode: u8) f32 {
    const start: ?u8 = if (o.seen > 0) ringByte(o) else null;
    return observeTokensFrom(o, tokens, mode, start);
}

fn observeTokensFrom(o: *Organism, tokens: []const u8, mode: u8, start: ?u8) f32 {
    var err_base: f32 = 0;
    var err_model: f32 = 0;
    var n: f32 = 0;
    var prev2: ?u8 = null;
    var prev: ?u8 = start;
    if (start != null and o.seen >= 2) {
        const older = o.ring[(o.ring_i + 14) % 16];
        if (older >= 0 and older <= 31) prev2 = @intFromFloat(older);
    }
    for (tokens) |tok| {
        const symbol = tok & 31;
        if (prev) |p| {
            err_base += if (symbol == p) 0 else 1;
            const pred: u8 = switch (mode) {
                6 => modeToken(&o.counts),
                14 => o.follow[p],
                22 => blk: {
                    if (o.laws[1].kind == 2 and o.laws[1].token >= 34) {
                        if (prev2) |p2| {
                            if (pairGuess(p2, p)) |g| break :blk g;
                        }
                    }
                    break :blk lexGuess(o, p);
                },
                else => p,
            };
            err_model += if (symbol == pred) 0 else 1;
            n += 1;
            notePair(prev2, p, symbol);
            o.follow[p] = symbol;
            noteLex(o, p, symbol);
            prev2 = p;
        }
        o.counts[symbol] +|= 1;
        if (totalCounts(&o.counts) > 240) {
            var c: usize = 0;
            while (c < 32) : (c += 1) o.counts[c] = o.counts[c] * 3 / 4;
        }
        o.ring[o.ring_i] = @floatFromInt(symbol);
        o.ring_i = (o.ring_i + 1) % 16;
        o.seen +|= 1;
        prev = symbol;
    }
    if (n == 0) return 0;
    const gain = (err_base - err_model) / (err_base + 0.25);
    return std.math.clamp(gain, -1.0, 1.0);
}

pub fn observeRows(o: *Organism, rows: []const [4]f32, mode: u8) f32 {
    var sse_base: f32 = 0;
    var sse_model: f32 = 0;
    var n: f32 = 0;
    var prev_y: ?f32 = if (o.lms_seen > 0) o.ewma else null;
    for (rows) |row| {
        const y = row[3];
        if (prev_y) |py| {
            const base_err = y - py;
            sse_base += base_err * base_err;
            const mixing = mode >= 16 and mode < 24 and mode - 16 == 7;
            const line = o.lms[0] * row[0] + o.lms[1] * row[1] + o.lms[2] * row[2];
            const pred: f32 = if (mixing)
                (if (o.lms_seen >= 4) line + o.inter * row[0] * row[1] else py)
            else switch (mode) {
                7 => if (o.lms_seen >= 4) line else py,
                15 => py + deltaDot(o.dms, row, o.prev_x),
                else => py,
            };
            const model_err = y - pred;
            sse_model += model_err * model_err;
            n += 1;
        }
        const mixing_row = mode >= 16 and mode < 24 and mode - 16 == 7;
        if (mixing_row) {
            const prod = row[0] * row[1];
            const full = o.lms[0] * row[0] + o.lms[1] * row[1] + o.lms[2] * row[2] + o.inter * prod;
            const err = y - full;
            const lr: f32 = 0.18;
            o.lms[0] += lr * err * row[0];
            o.lms[1] += lr * err * row[1];
            o.lms[2] += lr * err * row[2];
            o.inter = std.math.clamp(o.inter + lr * err * prod, -2.5, 2.5);
            o.lms_seen +|= 1;
        } else if (mode == 7) {
            const pred = o.lms[0] * row[0] + o.lms[1] * row[1] + o.lms[2] * row[2];
            const err = y - pred;
            const lr: f32 = 0.18;
            o.lms[0] += lr * err * row[0];
            o.lms[1] += lr * err * row[1];
            o.lms[2] += lr * err * row[2];
            o.lms_seen +|= 1;
        } else if (mode == 15) {
            if (prev_y) |py| {
                const guess = deltaDot(o.dms, row, o.prev_x);
                const err = (y - py) - guess;
                const lr: f32 = 0.18;
                o.dms[0] += lr * err * (row[0] - o.prev_x[0]);
                o.dms[1] += lr * err * (row[1] - o.prev_x[1]);
                o.dms[2] += lr * err * (row[2] - o.prev_x[2]);
            }
        }
        o.prev_x = .{ row[0], row[1], row[2] };
        o.ewma = if (o.lms_seen == 0 and prev_y == null) y else o.ewma * 0.9 + y * 0.1;
        prev_y = y;
    }
    if (n == 0 or sse_base < 1e-8) return 0;
    const gain = (sse_base - sse_model) / (sse_base + 1e-4);
    return std.math.clamp(gain, -1.0, 1.0);
}

/// Score a published template against a fresh numeric window. Does not train.
pub fn scoreTemplate(template: []const f32, samples: []const f32) f32 {
    if (template.len == 0 or samples.len < 2) return 0;
    var sse_base: f32 = 0;
    var sse_model: f32 = 0;
    var i: usize = 0;
    while (i < samples.len) : (i += 1) {
        const x = samples[i];
        const last = if (i == 0) samples[0] else samples[i - 1];
        if (i > 0) {
            const be = x - last;
            sse_base += be * be;
            const pred = template[i % template.len];
            const me = x - pred;
            sse_model += me * me;
        }
    }
    if (sse_base < 1e-8) return 0;
    return std.math.clamp((sse_base - sse_model) / (sse_base + 1e-4), -1.0, 1.0);
}

pub fn scoreTokenTool(top: u8, tokens: []const u8) f32 {
    if (tokens.len < 2) return 0;
    var err_base: f32 = 0;
    var err_model: f32 = 0;
    var i: usize = 1;
    while (i < tokens.len) : (i += 1) {
        err_base += if (tokens[i] == tokens[i - 1]) 0 else 1;
        err_model += if (tokens[i] == (top & 31)) 0 else 1;
    }
    return std.math.clamp((err_base - err_model) / (err_base + 0.25), -1.0, 1.0);
}

pub const PeerView = struct {
    /// Pair forecast against persistence on the stream.
    stream: f32 = 0,
    /// Pair forecast against the publisher. This is the leftover meal.
    resid: f32 = 0,
    /// Publisher alone against persistence.
    publisher: f32 = 0,
};

fn ratioGain(base: f32, model: f32) f32 {
    if (base < 1e-8) return 0;
    return std.math.clamp((base - model) / (base + 1e-4), -1.0, 1.0);
}

fn peerSplit(persist: f32, published: f32, both: f32) PeerView {
    return .{
        .stream = ratioGain(persist, both),
        .resid = ratioGain(published, both),
        .publisher = ratioGain(persist, published),
    };
}

/// Publisher lag on the heard series, plus the reader's period-3 correction
/// of whatever that lag missed. A reader without a mixer adds nothing, so
/// repeating the forecast pays nothing. Updates the heard series and the
/// residual ring. Does not touch the raw weather ring.
pub fn scorePeerWeather(o: *Organism, hist: []const f32, pub_mode: u8, samples: []const f32, reader_mode: u8) PeerView {
    if (samples.len < 2) return .{};
    if (o.heard_seen == 0 and hist.len > 0) {
        const n = @min(hist.len, o.heard.len);
        var i: usize = 0;
        while (i < n) : (i += 1) o.heard[i] = hist[i];
        o.heard_i = @intCast(n % 16);
        o.heard_seen = @intCast(n);
    }
    const fam: u8 = if (pub_mode >= 16 and pub_mode < 24) pub_mode - 16 else pub_mode;
    const lag = genome.lagOf(fam);
    var sse_persist: f32 = 0;
    var sse_pub: f32 = 0;
    var sse_both: f32 = 0;
    var n: f32 = 0;
    for (samples) |x| {
        if (o.heard_seen > 0) {
            const last = o.heard[(o.heard_i + 15) % 16];
            const pred_pub: f32 = if (lag > 0 and o.heard_seen >= lag)
                o.heard[(o.heard_i + 16 - lag) % 16]
            else
                last;
            const corr: f32 = if (reader_mode >= 16 and reader_mode < 24) residualAt(o, 3) else 0;
            const both = pred_pub + corr;
            const be = x - last;
            const pe = x - pred_pub;
            sse_persist += be * be;
            sse_pub += pe * pe;
            sse_both += (x - both) * (x - both);
            n += 1;
            pushResid(o, pe);
        }
        pushHeard(o, x);
    }
    if (n == 0) return .{};
    return peerSplit(sse_persist, sse_pub, sse_both);
}

pub fn scorePeerTokens(o: *const Organism, top: u8, said: []const u8, tokens: []const u8, reader_mode: u8) PeerView {
    if (tokens.len < 2) return .{};
    const published = top & 31;
    var err_persist: f32 = 0;
    var err_pub: f32 = 0;
    var err_both: f32 = 0;
    var i: usize = 1;
    while (i < tokens.len) : (i += 1) {
        const symbol = tokens[i] & 31;
        const prev = tokens[i - 1] & 31;
        const uttered: u8 = if (said.len > 0) said[i % said.len] else published;
        const guess = tokenGuess(o, prev, reader_mode, uttered);
        err_persist += if (symbol == prev) 0 else 1;
        err_pub += if (symbol == uttered) 0 else 1;
        err_both += if (symbol == guess) 0 else 1;
    }
    return peerSplit(err_persist, err_pub, err_both);
}

fn tokenGuess(o: *const Organism, prev: u8, mode: u8, uttered: u8) u8 {
    if (mode == 14) return o.follow[prev];
    if (mode == 22 or (mode >= 16 and mode < 24 and mode - 16 == 6)) return lexGuess(o, prev);
    if (mode == 6) return modeToken(&o.counts);
    return uttered;
}

/// Remember one more sighting of `symbol` after `prev`. A full row keeps its
/// four strongest letters. A new letter enters only when a weak one decays out.
pub fn noteLex(o: *Organism, prev: u8, symbol: u8) void {
    const p = prev & 31;
    const s = symbol & 31;
    var i: usize = 0;
    var empty: ?usize = null;
    while (i < 4) : (i += 1) {
        if (o.lex_n[p][i] > 0 and o.lex_s[p][i] == s) {
            o.lex_n[p][i] +|= 1;
            return;
        }
        if (o.lex_n[p][i] == 0 and empty == null) empty = i;
    }
    if (empty) |slot| {
        o.lex_s[p][slot] = s;
        o.lex_n[p][slot] = 1;
        return;
    }
    i = 0;
    while (i < 4) : (i += 1) {
        const n: u16 = o.lex_n[p][i];
        o.lex_n[p][i] = @intCast(n * 3 / 4);
    }
    i = 0;
    while (i < 4) : (i += 1) {
        if (o.lex_n[p][i] == 0) {
            o.lex_s[p][i] = s;
            o.lex_n[p][i] = 1;
            return;
        }
    }
}

/// Strongest remembered next letter, once it has been seen twice.
pub fn lexBest(o: *const Organism, prev: u8) ?u8 {
    const p = prev & 31;
    var best: u8 = 0;
    var best_n: u8 = 0;
    var i: usize = 0;
    while (i < 4) : (i += 1) {
        if (o.lex_n[p][i] > best_n) {
            best_n = o.lex_n[p][i];
            best = o.lex_s[p][i];
        }
    }
    if (best_n < 2) return null;
    return best;
}

pub fn lexGuess(o: *const Organism, prev: u8) u8 {
    return lexBest(o, prev) orelse o.follow[prev & 31];
}

pub fn tokenPredict(o: *const Organism, prev: u8, mode: u8) u8 {
    if (mode == 22) return lexGuess(o, prev);
    if (mode == 6) return modeToken(&o.counts);
    return o.follow[prev & 31];
}

/// One next letter for each ordered pair. This is not on the codon tape and
/// not in the snapshot. Mode 30 is the read, not a codon. The mix-symbol gene
/// uses it only after a holdout stores token 34.
pub const PairMem = struct {
    next: [32][32]u8 = .{.{0} ** 32} ** 32,
    n: [32][32]u8 = .{.{0} ** 32} ** 32,
};

threadlocal var active_pairs: ?*PairMem = null;

pub fn bindPairs(mem: ?*PairMem) void {
    active_pairs = mem;
}

pub fn currentPairs() ?*PairMem {
    return active_pairs;
}

fn notePair(prev2: ?u8, prev: u8, symbol: u8) void {
    const p2 = prev2 orelse return;
    const mem = active_pairs orelse return;
    const a = p2 & 31;
    const b = prev & 31;
    const s = symbol & 31;
    if (mem.n[a][b] == 0 or mem.next[a][b] == s) {
        mem.next[a][b] = s;
        mem.n[a][b] +|= 1;
        return;
    }
    const decay: u16 = mem.n[a][b];
    mem.n[a][b] = @intCast(decay * 3 / 4);
    if (mem.n[a][b] == 0) {
        mem.next[a][b] = s;
        mem.n[a][b] = 1;
    }
}

pub fn pairGuess(prev2: u8, prev: u8) ?u8 {
    const mem = active_pairs orelse return null;
    if (mem.n[prev2 & 31][prev & 31] < 2) return null;
    return mem.next[prev2 & 31][prev & 31];
}

pub fn nextSymbol(o: *const Organism, prev2: ?u8, prev: u8, mode: u8) u8 {
    if (mode == 30) {
        if (prev2) |p2| {
            if (pairGuess(p2, prev)) |g| return g;
        }
        return lexGuess(o, prev);
    }
    return tokenPredict(o, prev, mode);
}

pub fn scorePeerRows(o: *const Organism, w: [3]f32, rows: []const [4]f32, reader_mode: u8) PeerView {
    if (rows.len < 2) return .{};
    const correct = reader_mode >= 16 and reader_mode < 24 and reader_mode - 16 == 7;
    var sse_persist: f32 = 0;
    var sse_pub: f32 = 0;
    var sse_both: f32 = 0;
    var i: usize = 1;
    while (i < rows.len) : (i += 1) {
        const y = rows[i][3];
        const persist = rows[i - 1][3];
        const pred_pub = w[0] * rows[i][0] + w[1] * rows[i][1] + w[2] * rows[i][2];
        const corr: f32 = if (correct) o.inter * rows[i][0] * rows[i][1] else 0;
        const both = pred_pub + corr;
        const be = y - persist;
        const pe = y - pred_pub;
        sse_persist += be * be;
        sse_pub += pe * pe;
        sse_both += (y - both) * (y - both);
    }
    return peerSplit(sse_persist, sse_pub, sse_both);
}

pub fn scoreLinearTool(w: [3]f32, rows: []const [4]f32) f32 {
    if (rows.len < 2) return 0;
    var sse_base: f32 = 0;
    var sse_model: f32 = 0;
    var i: usize = 1;
    while (i < rows.len) : (i += 1) {
        const y = rows[i][3];
        const be = y - rows[i - 1][3];
        sse_base += be * be;
        const pred = w[0] * rows[i][0] + w[1] * rows[i][1] + w[2] * rows[i][2];
        const me = y - pred;
        sse_model += me * me;
    }
    if (sse_base < 1e-8) return 0;
    return std.math.clamp((sse_base - sse_model) / (sse_base + 1e-4), -1.0, 1.0);
}

/// Treat size for a verified margin. arXiv pays more per point of real
/// forecast. A margin at or under the deadband pays nothing. Capped so one
/// window cannot mint an unbounded pile.
pub fn treatPay(niche: u8, margin: f32) f32 {
    if (margin <= 0.12) return 0;
    const table = [_]f32{ 3.4, 18.0, 3.8 };
    return @min(margin * table[@min(niche, 2)], 14.0);
}

fn atSeries(history: []const f32, samples: []const f32, i: usize) f32 {
    if (i < history.len) return history[i];
    return samples[i - history.len];
}

pub fn scoreLagOn(history: []const f32, samples: []const f32, lag: u8) f32 {
    if (lag < 2 or samples.len == 0) return 0;
    const lag_u: usize = lag;
    var sse_base: f32 = 0;
    var sse_model: f32 = 0;
    var i: usize = 0;
    while (i < samples.len) : (i += 1) {
        const abs_i = history.len + i;
        if (abs_i == 0) continue;
        const x = samples[i];
        const last = atSeries(history, samples, abs_i - 1);
        const be = x - last;
        sse_base += be * be;
        const pred = if (abs_i >= lag_u) atSeries(history, samples, abs_i - lag_u) else last;
        const me = x - pred;
        sse_model += me * me;
    }
    if (sse_base < 1e-8) return 0;
    return std.math.clamp((sse_base - sse_model) / (sse_base + 1e-4), -1.0, 1.0);
}

fn chrono(o: *const Organism, buf: *[16]f32) usize {
    const n: usize = @min(o.seen, 16);
    if (n == 0) return 0;
    var i: usize = 0;
    while (i < n) : (i += 1) {
        const idx = (o.ring_i + 16 - @as(u8, @intCast(n)) + @as(u8, @intCast(i))) % 16;
        buf[i] = o.ring[idx];
    }
    return n;
}

fn forecastWeather(o: *const Organism, samples: []const f32) Law {
    var hist: [16]f32 = undefined;
    const n = chrono(o, &hist);
    const lags = [_]u8{ 4, 8, 16 };
    var best = Law{};
    for (lags) |lag| {
        if (n < lag) continue;
        const g = scoreLagOn(hist[0..n], samples, lag);
        if (g > best.gain) best = .{ .kind = 1, .lag = lag, .gain = g };
    }
    if (best.gain <= 0.12) return .{};
    return best;
}

fn holdoutWeather(samples: []const f32) Law {
    if (samples.len < 6) return .{};
    const mid = samples.len / 2;
    const g = scoreLagOn(samples[0..mid], samples[mid..], 4);
    if (g <= 0.12) return .{};
    return .{ .kind = 1, .lag = 4, .gain = g };
}

fn modeOf(tokens: []const u8) u8 {
    var counts = [_]u16{0} ** 32;
    for (tokens) |tok| counts[tok & 31] +|= 1;
    return modeToken(&counts);
}

pub fn holdoutTokens(tokens: []const u8) Law {
    if (tokens.len < 6) return .{};
    const mid = tokens.len / 2;
    const mode = modeOf(tokens[0..mid]);
    const g = scoreTokenTool(mode, tokens[mid..]);
    if (g <= 0.12) return .{};
    return .{ .kind = 2, .token = mode, .gain = g };
}

fn scoreNext(o: *const Organism, tokens: []const u8, start: u8, before: ?u8, mode: u8, fixed: ?u8) f32 {
    if (tokens.len == 0) return 0;
    var prev = start & 31;
    var prev2 = before;
    var err_base: f32 = 0;
    var err_model: f32 = 0;
    for (tokens) |tok| {
        const symbol = tok & 31;
        err_base += if (symbol == prev) 0 else 1;
        const guess: u8 = if (fixed) |f| f & 31 else nextSymbol(o, prev2, prev, mode);
        err_model += if (symbol == guess) 0 else 1;
        prev2 = prev;
        prev = symbol;
    }
    return std.math.clamp((err_base - err_model) / (err_base + 0.25), -1.0, 1.0);
}

/// Fit language on the first half and score the second half. The pair law,
/// the four-letter law, and the two-letter law are paid only when they beat
/// the simpler law. The two-letter table is copied for the trial so the
/// body's own table is not taught the half it is about to be scored on.
pub fn holdoutLanguage(o: *const Organism, tokens: []const u8) Law {
    if (tokens.len < 6) return .{};
    const mid = tokens.len / 2;
    const uni_symbol = modeOf(tokens[0..mid]);
    const anchor = tokens[mid - 1];
    const before: ?u8 = if (mid >= 2) tokens[mid - 2] else null;
    const saved = active_pairs;
    var local: PairMem = .{};
    if (saved) |p| local = p.*;
    if (saved != null) active_pairs = &local;
    defer if (saved != null) {
        active_pairs = saved;
    };
    const uni = scoreNext(o, tokens[mid..], anchor, before, 6, uni_symbol);
    var student = o.*;
    _ = observeTokensFrom(&student, tokens[0..mid], 6, null);
    const pair = scoreNext(&student, tokens[mid..], anchor, before, 14, null);
    const lex = scoreNext(&student, tokens[mid..], anchor, before, 22, null);
    var best = Law{};
    if (uni > 0.12) best = .{ .kind = 2, .token = uni_symbol, .gain = uni };
    if (pair > best.gain + 0.12 and pair > 0.12) best = .{ .kind = 2, .token = 32, .gain = pair };
    if (lex > best.gain + 0.12 and lex > 0.12) best = .{ .kind = 2, .token = 33, .gain = lex };
    if (saved != null) {
        const ctx = scoreNext(&student, tokens[mid..], anchor, before, 30, null);
        if (ctx > best.gain + 0.12 and ctx > 0.12) best = .{ .kind = 2, .token = 34, .gain = ctx };
    }
    return best;
}

fn scoreStoredLanguage(o: *const Organism, law: Law, tokens: []const u8) f32 {
    if (law.kind != 2 or tokens.len < 2) return 0;
    if (law.token < 32) return scoreTokenTool(law.token, tokens);
    const mode: u8 = if (law.token >= 34) 30 else if (law.token >= 33) 22 else 14;
    return scoreNext(o, tokens[1..], tokens[0], null, mode, null);
}

fn fitLinear(rows: []const [4]f32) ?[3]f32 {
    if (rows.len < 3) return null;
    var a = [3][4]f32{
        .{ 0, 0, 0, 0 },
        .{ 0, 0, 0, 0 },
        .{ 0, 0, 0, 0 },
    };
    for (rows) |r| {
        const x = [3]f32{ r[0], r[1], r[2] };
        var i: usize = 0;
        while (i < 3) : (i += 1) {
            a[i][3] += x[i] * r[3];
            var j: usize = 0;
            while (j < 3) : (j += 1) a[i][j] += x[i] * x[j];
        }
    }
    a[0][0] += 0.05;
    a[1][1] += 0.05;
    a[2][2] += 0.05;
    var col: usize = 0;
    while (col < 3) : (col += 1) {
        var pivot = col;
        var prow = col + 1;
        while (prow < 3) : (prow += 1) {
            if (@abs(a[prow][col]) > @abs(a[pivot][col])) pivot = prow;
        }
        if (@abs(a[pivot][col]) < 1e-4) return null;
        if (pivot != col) {
            const tmp = a[col];
            a[col] = a[pivot];
            a[pivot] = tmp;
        }
        const div = a[col][col];
        var k: usize = col;
        while (k < 4) : (k += 1) a[col][k] /= div;
        var row_i: usize = 0;
        while (row_i < 3) : (row_i += 1) {
            if (row_i == col) continue;
            const f = a[row_i][col];
            var k2: usize = col;
            while (k2 < 4) : (k2 += 1) a[row_i][k2] -= f * a[col][k2];
        }
    }
    return .{ a[0][3], a[1][3], a[2][3] };
}

pub fn holdoutRows(rows: []const [4]f32) Law {
    if (rows.len < 6) return .{};
    const mid = rows.len / 2;
    const w = fitLinear(rows[0..mid]) orelse return .{};
    const g = scoreLinearTool(w, rows[mid..]);
    if (g <= 0.12) return .{};
    return .{ .kind = 3, .w0 = w[0], .w1 = w[1], .w2 = w[2], .gain = g };
}

fn scoreLinearLaw(law: Law, rows: []const [4]f32) f32 {
    if (law.kind != 3) return 0;
    return scoreLinearTool(.{ law.w0, law.w1, law.w2 }, rows);
}

fn payUse(o: *Organism, niche: u8, gain: f32, margin: f32, paid: Law) Read {
    const treat = treatPay(niche, margin);
    o.noteMeal(niche, gain, treat, paid.kind, paid.detail());
    if (treat > 0) {
        o.uses +|= 1;
        o.treats += treat;
    }
    return .{ .gain = gain, .treat = treat, .law = paid };
}

pub fn readWeather(o: *Organism, samples: []const f32, mode: u8) Read {
    const forecast = forecastWeather(o, samples);
    const within = holdoutWeather(samples);
    const gain = observeNumeric(o, samples, mode);
    var paid = Law{};
    var margin: f32 = 0;
    if (forecast.kind != 0 and forecast.gain >= within.gain) {
        paid = forecast;
        margin = forecast.gain;
    } else if (within.kind != 0) {
        paid = within;
        margin = within.gain;
    }
    o.laws[0] = paid;
    return payUse(o, 0, gain, margin, paid);
}

fn finishTokens(o: *Organism, gain: f32, within: Law, reuse: f32) Read {
    const remembered = o.laws[1];
    var paid = Law{};
    var margin: f32 = 0;
    if (within.kind != 0 and within.gain > reuse) {
        paid = within;
        margin = within.gain;
    } else if (reuse > 0.12) {
        paid = remembered;
        margin = reuse;
    }
    if (within.kind != 0 and within.gain >= o.laws[1].gain) o.laws[1] = within else if (reuse < 0) o.laws[1] = .{};
    return payUse(o, 1, gain, margin, paid);
}

pub fn readTokens(o: *Organism, tokens: []const u8, mode: u8) Read {
    const within = holdoutLanguage(o, tokens);
    const reuse = scoreStoredLanguage(o, o.laws[1], tokens);
    return finishTokens(o, observeTokens(o, tokens, mode), within, reuse);
}

/// Score a line as its own window. The first symbol is context only.
pub fn readTokensFresh(o: *Organism, tokens: []const u8, mode: u8) Read {
    const within = holdoutLanguage(o, tokens);
    const reuse = scoreStoredLanguage(o, o.laws[1], tokens);
    return finishTokens(o, observeTokensFrom(o, tokens, mode, null), within, reuse);
}

pub fn readRows(o: *Organism, rows: []const [4]f32, mode: u8) Read {
    const remembered = o.laws[2];
    const reuse = scoreLinearLaw(remembered, rows);
    const within = holdoutRows(rows);
    const gain = observeRows(o, rows, mode);
    var paid = Law{};
    var margin: f32 = 0;
    if (within.kind != 0 and within.gain > reuse) {
        paid = within;
        margin = within.gain;
    } else if (reuse > 0.12) {
        paid = remembered;
        margin = reuse;
    }
    if (within.kind != 0 and within.gain >= o.laws[2].gain) o.laws[2] = within else if (reuse < 0) o.laws[2] = .{};
    return payUse(o, 2, gain, margin, paid);
}

fn residualAt(o: *const Organism, lag: u8) f32 {
    if (lag == 0 or o.resid_seen < lag) return 0;
    return o.resid[(o.resid_i + 16 - lag) % 16];
}

fn pushResid(o: *Organism, value: f32) void {
    o.resid[o.resid_i] = value;
    o.resid_i = (o.resid_i + 1) % 16;
    o.resid_seen +|= 1;
}

fn pushHeard(o: *Organism, value: f32) void {
    o.heard[o.heard_i] = value;
    o.heard_i = (o.heard_i + 1) % 16;
    o.heard_seen +|= 1;
}

fn ringBack(o: *const Organism, lag: u8) f32 {
    return o.ring[(o.ring_i + 16 - lag) % 16];
}

fn crossLag(o: *const Organism, a: u8, b: u8, last: f32) f32 {
    if (o.seen < b) return last;
    return (ringBack(o, a) + ringBack(o, b)) * 0.5;
}

fn lagAgree(o: *const Organism, last: f32) f32 {
    if (o.seen < 16) return last;
    const a = ringBack(o, 8);
    const b = ringBack(o, 16);
    if (@abs(a - b) < 0.35) return (a + b) * 0.5;
    return last;
}

fn varianceGate(o: *const Organism, last: f32) f32 {
    if (o.seen < 4) return last;
    const m: usize = @min(o.seen, 8);
    var sum: f32 = 0;
    var k: usize = 0;
    while (k < m) : (k += 1) {
        const back: u8 = @intCast(k + 1);
        sum += ringBack(o, back);
    }
    const mean = sum / @as(f32, @floatFromInt(m));
    var acc: f32 = 0;
    k = 0;
    while (k < m) : (k += 1) {
        const back: u8 = @intCast(k + 1);
        const d = ringBack(o, back) - mean;
        acc += d * d;
    }
    acc /= @as(f32, @floatFromInt(m));
    if (acc < 0.08) return o.ewma;
    return last + o.slope;
}

fn deltaDot(w: [3]f32, row: [4]f32, prev: [3]f32) f32 {
    return w[0] * (row[0] - prev[0]) + w[1] * (row[1] - prev[1]) + w[2] * (row[2] - prev[2]);
}

fn modeToken(counts: *const [32]u16) u8 {
    var best: u8 = 0;
    var best_n: u16 = 0;
    var i: u8 = 0;
    while (i < 32) : (i += 1) {
        if (counts[i] >= best_n) {
            best_n = counts[i];
            best = i;
        }
    }
    return best;
}

fn totalCounts(counts: *const [32]u16) u32 {
    var n: u32 = 0;
    for (counts) |c| n += c;
    return n;
}

fn ringByte(o: *const Organism) u8 {
    const v = o.ring[(o.ring_i + 15) % 16];
    if (v < 0) return 0;
    if (v > 31) return 31;
    return @intFromFloat(v);
}

pub fn attendMeal(o: *Organism, niche: u8, weather: []const f32, tokens: []const u8, rows: []const [4]f32) f32 {
    switch (niche) {
        0 => {
            var tok: [8]u8 = undefined;
            const n = @min(weather.len, tok.len);
            var i: usize = 0;
            while (i < n) : (i += 1) tok[i] = attend.binOf(weather[i]);
            return attend.read(&o.attn, 0, weather[0..n], tok[0..n]);
        },
        1 => {
            var val: [8]f32 = undefined;
            const n = @min(tokens.len, val.len);
            var i: usize = 0;
            while (i < n) : (i += 1) val[i] = attend.tokenScale(tokens[i]);
            return attend.read(&o.attn, 1, val[0..n], tokens[0..n]);
        },
        else => {
            var val: [8]f32 = undefined;
            var tok: [8]u8 = undefined;
            const n = @min(rows.len, val.len);
            var i: usize = 0;
            while (i < n) : (i += 1) {
                val[i] = rows[i][3];
                tok[i] = attend.binOf(rows[i][3]);
            }
            return attend.read(&o.attn, 2, val[0..n], tok[0..n]);
        },
    }
}

pub fn inheritAttn(o: *Organism, rng: *Rng, slider: f32) void {
    if (!o.ph.attn) return;
    attend.wake(&o.attn);
    attend.mutate(&o.attn, rng, slider);
}

pub fn chooseIndex(emas: []const f32, n: u8, rng: *Rng) u8 {
    if (n <= 1) return 0;
    if (rng.chance(0.18)) return @intCast(rng.int(n));
    var best: u8 = 0;
    var best_v: f32 = emas[0];
    var i: u8 = 1;
    while (i < n) : (i += 1) {
        if (emas[i] > best_v) {
            best_v = emas[i];
            best = i;
        }
    }
    return best;
}

pub fn copyCytoplasm(child: *Organism, parent: *const Organism) void {
    child.ring = parent.ring;
    child.ring_i = parent.ring_i;
    child.seen = parent.seen / 2;
    child.ewma = parent.ewma;
    child.slope = parent.slope;
    child.lms = parent.lms;
    child.lms_seen = parent.lms_seen / 2;
    child.dms = parent.dms;
    child.follow = parent.follow;
    child.lex_s = parent.lex_s;
    var row: usize = 0;
    while (row < 32) : (row += 1) {
        var slot: usize = 0;
        while (slot < 4) : (slot += 1) child.lex_n[row][slot] = parent.lex_n[row][slot] / 2;
    }
    child.resid = parent.resid;
    child.resid_i = parent.resid_i;
    child.resid_seen = parent.resid_seen / 2;
    child.heard = parent.heard;
    child.heard_i = parent.heard_i;
    child.heard_seen = parent.heard_seen / 2;
    child.inter = parent.inter;
    child.laws = parent.laws;
    child.attn = parent.attn;
    var i: usize = 0;
    while (i < 32) : (i += 1) child.counts[i] = parent.counts[i] / 2;
}

test "momentum beats persistence on a steady ramp" {
    var o = std.mem.zeroes(Organism);
    o.alive = true;
    var last: f32 = 0;
    var t: f32 = 0;
    while (t < 40) : (t += 8) {
        var w: [8]f32 = undefined;
        var i: usize = 0;
        while (i < 8) : (i += 1) w[i] = t + @as(f32, @floatFromInt(i));
        last = observeNumeric(&o, &w, 8);
    }
    try std.testing.expect(last > 0.8);
}

test "a token pair beats persistence on an alternation" {
    var o = std.mem.zeroes(Organism);
    o.alive = true;
    var last: f32 = 0;
    var n: usize = 0;
    while (n < 8) : (n += 1) {
        var w: [8]u8 = undefined;
        var i: usize = 0;
        while (i < 8) : (i += 1) w[i] = if ((n * 8 + i) % 2 == 0) 3 else 9;
        last = observeTokens(&o, &w, 14);
    }
    try std.testing.expect(last > 0.7);
}

test "seasonal-8 beats persistence on a period-8 wave" {
    var o = std.mem.zeroes(Organism);
    o.alive = true;
    var last: f32 = 0;
    var t: f32 = 0;
    while (t < 48) : (t += 8) {
        var w: [8]f32 = undefined;
        var i: usize = 0;
        while (i < 8) : (i += 1) {
            w[i] = @sin(6.28318530718 * (t + @as(f32, @floatFromInt(i))) / 8.0);
        }
        last = observeNumeric(&o, &w, 4);
    }
    try std.testing.expect(last > 0.55);
}

test "a mean tracker does not beat persistence on the same wave" {
    var o = std.mem.zeroes(Organism);
    var last: f32 = 0;
    var t: f32 = 0;
    while (t < 48) : (t += 8) {
        var w: [8]f32 = undefined;
        var i: usize = 0;
        while (i < 8) : (i += 1) {
            w[i] = @sin(6.28318530718 * (t + @as(f32, @floatFromInt(i))) / 8.0);
        }
        last = observeNumeric(&o, &w, 1);
    }
    try std.testing.expect(last < 0.15);
}

test "symbol mode beats persistence on a peaked token stream" {
    var o = std.mem.zeroes(Organism);
    var rng = Rng{ .s = 99 };
    var last: f32 = 0;
    var n: usize = 0;
    while (n < 12) : (n += 1) {
        var w: [8]u8 = undefined;
        for (&w) |*tok| tok.* = if (rng.unit() < 0.8) 4 else @intCast(rng.int(32));
        last = observeTokens(&o, &w, 6);
    }
    try std.testing.expect(last > 0.25);
}

test "linear fit beats persistence on a stable law" {
    var o = std.mem.zeroes(Organism);
    var rng = Rng{ .s = 5 };
    var last: f32 = 0;
    var n: usize = 0;
    while (n < 20) : (n += 1) {
        var rows: [8][4]f32 = undefined;
        for (&rows) |*row| {
            const x0 = rng.unit() * 2 - 1;
            const x1 = rng.unit() * 2 - 1;
            const x2 = rng.unit() * 2 - 1;
            row.* = .{ x0, x1, x2, 0.65 * x0 - 0.45 * x1 + 0.85 * x2 };
        }
        last = observeRows(&o, &rows, 7);
    }
    try std.testing.expect(last > 0.5);
}

test "reading a peaked packet pays an arxiv treat" {
    var o = std.mem.zeroes(Organism);
    const tokens = [_]u8{ 4, 4, 4, 4, 4, 1, 4, 4 };
    const read = readTokens(&o, &tokens, 6);
    try std.testing.expect(read.treat > 1.0);
    try std.testing.expectEqual(@as(u8, 2), read.law.kind);
    try std.testing.expectEqual(@as(u8, 4), read.law.token);
    try std.testing.expectEqual(@as(u16, 1), o.uses);
}

test "the symbol mixer keeps a word after the last letter changes" {
    var o = std.mem.zeroes(Organism);
    var i: usize = 0;
    while (i < 12) : (i += 1) noteLex(&o, 19, 7);
    i = 0;
    while (i < 4) : (i += 1) {
        noteLex(&o, 19, 14);
        noteLex(&o, 19, 4);
        noteLex(&o, 19, 0);
    }
    noteLex(&o, 19, 16);
    o.follow[19] = 14;
    try std.testing.expectEqual(@as(u8, 7), lexGuess(&o, 19));
    try std.testing.expectEqual(@as(u8, 14), o.follow[19]);
    var held_q = false;
    var s: usize = 0;
    while (s < 4) : (s += 1) {
        if (o.lex_n[19][s] > 0 and o.lex_s[19][s] == 16) held_q = true;
    }
    try std.testing.expect(!held_q);
    o.lex_n[19] = .{ 200, 180, 160, 140 };
    o.lex_s[19] = .{ 7, 14, 4, 0 };
    noteLex(&o, 19, 16);
    try std.testing.expectEqual(@as(u8, 150), o.lex_n[19][0]);
    const tokens = [_]u8{ 19, 7 };
    const mix = readTokensFresh(&o, &tokens, 22);
    try std.testing.expect(mix.gain > 0.5);
}

test "a fresh line is scored from its own letters" {
    var o = std.mem.zeroes(Organism);
    o.seen = 8;
    o.ring_i = 0;
    o.ring[15] = 0;
    o.follow[0] = 0;
    o.follow[19] = 7;
    o.counts[19] = 8;
    const tokens = [_]u8{ 19, 7 };
    const read = readTokensFresh(&o, &tokens, 14);
    try std.testing.expect(read.gain > 0.5);
    const persist = readTokensFresh(&o, &tokens, 0);
    try std.testing.expect(persist.gain <= 0);
}

test "a held-out pair that beats the common letter is the language law" {
    var o = std.mem.zeroes(Organism);
    const tokens = [_]u8{ 19, 7, 19, 7, 19, 7, 19, 7 };
    const read = readTokens(&o, &tokens, 6);
    try std.testing.expect(read.treat > 0);
    try std.testing.expectEqual(@as(u8, 2), read.law.kind);
    try std.testing.expectEqual(@as(u8, 32), read.law.token);
}

test "two letters beat the strongest letter when one letter is ambiguous" {
    var o = std.mem.zeroes(Organism);
    var mem = PairMem{};
    bindPairs(&mem);
    defer bindPairs(null);
    // a b X and c b Y. After b, the strongest single letter is a tie.
    // The letter before b decides X or Y.
    var tokens: [48]u8 = undefined;
    const cycle = [_]u8{ 0, 1, 23, 2, 1, 24 };
    var i: usize = 0;
    while (i < tokens.len) : (i += 1) tokens[i] = cycle[i % cycle.len];
    const law = holdoutLanguage(&o, &tokens);
    try std.testing.expectEqual(@as(u8, 2), law.kind);
    try std.testing.expectEqual(@as(u8, 34), law.token);
    try std.testing.expect(law.gain > 0.12);
}

test "remembered letters that beat the last letter become the language law" {
    var o = std.mem.zeroes(Organism);
    const tokens = [_]u8{ 19, 7, 19, 7, 19, 14, 19, 7, 19, 7, 19, 7 };
    const read = readTokens(&o, &tokens, 6);
    try std.testing.expect(read.treat > 0);
    try std.testing.expectEqual(@as(u8, 33), read.law.token);
}

test "a repeated letter does not promote a pair law" {
    var o = std.mem.zeroes(Organism);
    const tokens = [_]u8{ 0, 0, 0, 0, 0, 0, 0, 0 };
    const read = readTokens(&o, &tokens, 6);
    try std.testing.expect(read.law.token < 32);
    try std.testing.expectEqual(@as(f32, 0), read.treat);
}

test "a token mode that misses the held-out half pays nothing" {
    var o = std.mem.zeroes(Organism);
    const tokens = [_]u8{ 0, 0, 0, 0, 31, 31, 31, 31 };
    const read = readTokens(&o, &tokens, 6);
    try std.testing.expectEqual(@as(f32, 0), read.treat);
    try std.testing.expectEqual(@as(u16, 0), o.uses);
}

test "an arxiv treat is larger than the same margin on a dataset" {
    const arxiv = treatPay(1, 0.3);
    const data = treatPay(2, 0.3);
    try std.testing.expect(arxiv > data);
    try std.testing.expectEqual(@as(f32, 0), treatPay(1, 0));
    try std.testing.expect(treatPay(1, 5) <= 14.0);
}

test "a linear law held out on the unread rows pays a treat" {
    var o = std.mem.zeroes(Organism);
    var rng = Rng{ .s = 5 };
    var rows: [8][4]f32 = undefined;
    for (&rows) |*row| {
        const x0 = rng.unit() * 2.0 - 1.0;
        const x1 = rng.unit() * 2.0 - 1.0;
        const x2 = rng.unit() * 2.0 - 1.0;
        row.* = .{ x0, x1, x2, 0.65 * x0 - 0.45 * x1 + 0.85 * x2 };
    }
    const read = readRows(&o, &rows, 7);
    try std.testing.expect(read.treat > 0.5);
    try std.testing.expectEqual(@as(u8, 3), o.laws[2].kind);
}

test "period 16 is forecast once the ring holds a full turn" {
    var o = std.mem.zeroes(Organism);
    var paid: f32 = 0;
    var lag: u8 = 0;
    var n: usize = 0;
    while (n < 5) : (n += 1) {
        var w: [8]f32 = undefined;
        var i: usize = 0;
        while (i < 8) : (i += 1) {
            const t = @as(f32, @floatFromInt(n * 8 + i));
            w[i] = @sin(6.28318530718 * t / 16.0);
        }
        const read = readWeather(&o, &w, 5);
        paid += read.treat;
        if (read.law.lag != 0) lag = read.law.lag;
    }
    try std.testing.expect(paid > 0.5);
    try std.testing.expectEqual(@as(u8, 16), lag);
}

test "a weather lag learned from earlier samples pays on a later window" {
    var o = std.mem.zeroes(Organism);
    var paid: f32 = 0;
    var n: usize = 0;
    while (n < 6) : (n += 1) {
        var w: [8]f32 = undefined;
        var i: usize = 0;
        while (i < 8) : (i += 1) {
            const t = @as(f32, @floatFromInt(n * 8 + i));
            w[i] = @sin(6.28318530718 * t / 8.0);
        }
        const read = readWeather(&o, &w, 4);
        paid += read.treat;
    }
    try std.testing.expect(paid > 0.5);
    try std.testing.expect(o.laws[0].lag == 8 or o.laws[0].lag == 4);
}

test "a lone seasonal gene leaves the fast wave and the mixer closes it" {
    const stream = @import("stream.zig");
    var s = stream.Stream.init(1);
    s.w_noise = 0;
    s.w_trend = 0;
    s.w_offset = 0;
    s.w_period = 16;
    var lone = std.mem.zeroes(Organism);
    var mix = std.mem.zeroes(Organism);
    var last_lone: f32 = 0;
    var last_mix: f32 = 0;
    var n: usize = 0;
    while (n < 10) : (n += 1) {
        var w: [8]f32 = undefined;
        s.weather(0, &.{}, 0, &w);
        last_lone = observeNumeric(&lone, &w, 5);
        last_mix = observeNumeric(&mix, &w, 21);
    }
    try std.testing.expect(last_lone > 0.05);
    try std.testing.expect(last_lone < 0.75);
    try std.testing.expect(last_mix > last_lone + 0.15);
    try std.testing.expect(last_mix > 0.7);
}

test "a linear gene leaves the product and the mixer closes it" {
    const stream = @import("stream.zig");
    var s = stream.Stream.init(5);
    var lone = std.mem.zeroes(Organism);
    var mix = std.mem.zeroes(Organism);
    var last_lone: f32 = 0;
    var last_mix: f32 = 0;
    var n: usize = 0;
    while (n < 24) : (n += 1) {
        var rows: [8][4]f32 = undefined;
        s.dataset(0, &.{}, 0, &rows);
        last_lone = observeRows(&lone, &rows, 7);
        last_mix = observeRows(&mix, &rows, 23);
    }
    try std.testing.expect(last_lone > 0.45);
    try std.testing.expect(last_mix > last_lone + 0.04);
}

test "a peer meal pays the leftover and a repeated forecast pays nothing" {
    const stream = @import("stream.zig");
    var s = stream.Stream.init(1);
    s.w_noise = 0;
    s.w_trend = 0;
    s.w_offset = 0;
    s.w_period = 16;
    var hist: [16]f32 = undefined;
    s.weather(0, &.{}, 0, hist[0..8]);
    s.weather(0, &.{}, 0, hist[8..16]);
    var reader = std.mem.zeroes(Organism);
    var plain = std.mem.zeroes(Organism);
    var last_mix = PeerView{};
    var last_plain = PeerView{};
    var n: usize = 0;
    while (n < 6) : (n += 1) {
        var w: [8]f32 = undefined;
        s.weather(0, &.{}, 0, &w);
        last_mix = scorePeerWeather(&reader, &hist, 5, &w, 21);
        last_plain = scorePeerWeather(&plain, &hist, 5, &w, 5);
    }
    try std.testing.expect(last_mix.publisher > 0.05);
    try std.testing.expect(last_mix.resid > 0.15);
    try std.testing.expect(last_mix.stream > last_mix.publisher);
    try std.testing.expect(last_plain.resid < 0.05);
    var spoof = std.mem.zeroes(Organism);
    var zeros = [_]f32{0} ** 16;
    var w: [8]f32 = undefined;
    s.weather(0, &.{}, 0, &w);
    const bad = scorePeerWeather(&spoof, &zeros, 5, &w, 21);
    try std.testing.expect(bad.publisher <= 0);
}

test "a spoken line pays when it matches the window" {
    const heard = [_]u8{ 19, 7, 4, 26, 2, 0, 19, 26 };
    var o = std.mem.zeroes(Organism);
    const good = scorePeerTokens(&o, 0, &heard, &heard, 0);
    try std.testing.expect(good.publisher > 0.4);
    try std.testing.expect(good.stream > 0.4);
    const junk = [_]u8{ 1, 1, 1, 1, 1, 1, 1, 1 };
    const bad = scorePeerTokens(&o, 0, &junk, &heard, 0);
    try std.testing.expect(bad.publisher <= 0);
}

test "an interaction correction beats the publisher's line" {
    var rows: [8][4]f32 = undefined;
    var i: usize = 0;
    while (i < 8) : (i += 1) {
        const x0: f32 = if (i % 2 == 0) 0.6 else -0.4;
        const x1: f32 = if (i % 3 == 0) 0.5 else -0.7;
        const prod = x0 * x1;
        rows[i] = .{ x0, x1, 0.2, 0.5 * x0 + 0.9 * prod };
    }
    var o = std.mem.zeroes(Organism);
    o.inter = 0.9;
    const paid = scorePeerRows(&o, .{ 0.5, 0, 0 }, &rows, 23);
    try std.testing.expect(paid.resid > 0.2);
    try std.testing.expect(paid.stream > 0);
    o.inter = 0;
    const repeat = scorePeerRows(&o, .{ 0.5, 0, 0 }, &rows, 23);
    try std.testing.expect(repeat.resid < 0.05);
}

test "a zero template does not mint credit on a sine wave" {
    var w: [8]f32 = undefined;
    var i: usize = 0;
    while (i < 8) : (i += 1) w[i] = @sin(6.28318530718 * @as(f32, @floatFromInt(i)) / 8.0);
    const gain = scoreTemplate(&.{ 0, 0, 0, 0, 0, 0, 0, 0 }, &w);
    try std.testing.expect(gain < 0.05);
}
