//! Codon tape. Four bases, triplet codons, start/stop frame, junk outside the frame.
//! Feed and predict genes accumulate (duplication can keep the old copy).
//! Burn, dormancy, and division are set-points: the last codon wins.

const std = @import("std");

pub const MAX_GENOME: usize = 96;
pub const MAX_FEED: usize = 4;
pub const MAX_PREDICT: usize = 10;
pub const MAX_GATES: usize = 4;
pub const MAX_CODING: usize = 6;

pub const Trait = enum(u8) {
    feed = 0,
    predict = 1,
    burn = 2,
    dormancy = 3,
    division = 4,
    regulate = 5,
};

pub const Phenotype = struct {
    feeds: [MAX_FEED]u8 = [_]u8{0} ** MAX_FEED,
    nfeeds: u8 = 1,
    predicts: [MAX_PREDICT]u8 = [_]u8{0} ** MAX_PREDICT,
    npredicts: u8 = 1,
    burn: u8 = 5,
    dormancy: u8 = 0,
    division: u8 = 7,
    gates: [MAX_GATES]u8 = .{ 0, 0, 0, 0 },
    ngates: u8 = 0,
    coding: [MAX_CODING][2]u16 = .{ .{ 0, 0 }, .{ 0, 0 }, .{ 0, 0 }, .{ 0, 0 }, .{ 0, 0 }, .{ 0, 0 } },
    ncoding: u8 = 0,
    /// A second predict codon expresses the attention head. The weights live
    /// in the cytoplasm, not in this flag.
    attn: bool = false,

    pub fn baseline() Phenotype {
        return .{};
    }
};

pub fn isStop(codon: u8) bool {
    return codon < 4;
}

pub fn isStart(codon: u8) bool {
    return codon >= 4 and codon < 8;
}

pub fn traitCodon(kind: Trait, param: u8) u8 {
    return 8 + @intFromEnum(kind) * 8 + (param & 7);
}

pub fn codonOf(bases: []const u8, i: usize) u8 {
    return bases[i] * 16 + bases[i + 1] * 4 + bases[i + 2];
}

pub fn appendBase(genome: []u8, len: *u16, base: u8) void {
    if (len.* >= genome.len) return;
    genome[len.*] = base & 3;
    len.* += 1;
}

pub fn appendCodon(genome: []u8, len: *u16, codon: u8) void {
    appendBase(genome, len, codon / 16);
    appendBase(genome, len, (codon / 4) % 4);
    appendBase(genome, len, codon % 4);
}

/// Minimal viable kernel: one operon, weather diet, period-8 seasonal predictor.
pub fn writeKernel(genome: []u8, len: *u16) void {
    len.* = 0;
    appendBase(genome, len, 3);
    appendBase(genome, len, 1);
    appendBase(genome, len, 2);
    appendBase(genome, len, 3);
    appendCodon(genome, len, 4); // start
    appendCodon(genome, len, traitCodon(.feed, 0)); // weather
    appendCodon(genome, len, traitCodon(.predict, 4)); // seasonal lag 8
    appendCodon(genome, len, traitCodon(.burn, 2));
    appendCodon(genome, len, traitCodon(.dormancy, 3));
    appendCodon(genome, len, traitCodon(.division, 2));
    appendCodon(genome, len, traitCodon(.regulate, 0)); // low credit, quiet feed -> sleep
    appendCodon(genome, len, 0); // stop
    appendBase(genome, len, 1);
    appendBase(genome, len, 2);
    appendBase(genome, len, 0);
    appendBase(genome, len, 2);
    appendBase(genome, len, 3);
    appendBase(genome, len, 1);
}

fn applyCodon(ph: *Phenotype, codon: u8) void {
    if (codon < 8 or codon >= 64) return;
    const folded: u8 = if (codon >= 56) codon - 48 else codon;
    if (folded < 8) return;
    const kind: u8 = (folded - 8) / 8;
    const param: u8 = (folded - 8) % 8;
    switch (kind) {
        0 => if (ph.nfeeds < MAX_FEED) {
            ph.feeds[ph.nfeeds] = param;
            ph.nfeeds += 1;
        },
        1 => if (ph.npredicts < MAX_PREDICT) {
            // The tape still stores the original codon. A second copy is a
            // different operator. A third copy mixes that operator with the
            // leftover it cannot finish. A further copy is a duplicate.
            var has_base = false;
            var has_hi = false;
            var has_mix = false;
            var seen: usize = 0;
            while (seen < ph.npredicts) : (seen += 1) {
                const have = ph.predicts[seen];
                if (have == param) has_base = true;
                if (have == param + 8) has_hi = true;
                if (have == param + 16) has_mix = true;
            }
            const stored: u8 = if (!has_base and !has_hi and !has_mix)
                param
            else if (!has_hi)
                param + 8
            else if (!has_mix)
                param + 16
            else
                param;
            ph.predicts[ph.npredicts] = stored;
            ph.npredicts += 1;
        },
        2 => ph.burn = param,
        3 => ph.dormancy = param,
        4 => ph.division = param,
        5 => if (ph.ngates < MAX_GATES) {
            ph.gates[ph.ngates] = param;
            ph.ngates += 1;
        },
        else => {},
    }
}

pub fn decode(bases: []const u8) Phenotype {
    var ph = Phenotype.baseline();
    ph.nfeeds = 0;
    ph.npredicts = 0;
    var i: usize = 0;
    while (i + 2 < bases.len) {
        const codon = codonOf(bases, i);
        if (isStart(codon)) {
            const start = i;
            var j = i + 3;
            while (j + 2 < bases.len) {
                const c = codonOf(bases, j);
                if (isStop(c)) break;
                applyCodon(&ph, c);
                j += 3;
            }
            const stop_end = @min(bases.len, j + 3);
            if (ph.ncoding < MAX_CODING) {
                ph.coding[ph.ncoding] = .{ @intCast(start), @intCast(stop_end) };
                ph.ncoding += 1;
            }
            i = stop_end;
        } else {
            i += 1;
        }
    }
    if (ph.nfeeds == 0) {
        ph.nfeeds = 1;
        ph.feeds[0] = 0;
    }
    if (ph.npredicts == 0) {
        ph.npredicts = 1;
        ph.predicts[0] = 0;
    }
    ph.attn = ph.npredicts >= 2;
    return ph;
}

pub fn speciesHash(ph: Phenotype) u32 {
    var h: u32 = 2166136261;
    const mix = struct {
        fn go(acc: u32, v: u8) u32 {
            return (acc ^ v) *% 16777619;
        }
    };
    h = mix.go(h, ph.burn);
    h = mix.go(h, ph.dormancy);
    h = mix.go(h, ph.division);
    h = mix.go(h, ph.nfeeds);
    h = mix.go(h, ph.npredicts);
    h = mix.go(h, ph.ngates);
    var k: usize = 0;
    while (k < ph.nfeeds) : (k += 1) h = mix.go(h, ph.feeds[k] +% 9);
    k = 0;
    while (k < ph.npredicts) : (k += 1) h = mix.go(h, ph.predicts[k] +% 19);
    k = 0;
    while (k < ph.ngates) : (k += 1) h = mix.go(h, ph.gates[k] +% 29);
    return h;
}

pub fn pointMutate(bases: []u8, rng_int: usize, new_base: u8) void {
    if (bases.len == 0) return;
    bases[rng_int % bases.len] = new_base & 3;
}

pub fn deleteCodon(bases: []u8, len: *u16, at: usize) void {
    if (len.* < 15 or at + 3 > len.*) return;
    var i = at;
    while (i + 3 < len.*) : (i += 1) bases[i] = bases[i + 3];
    len.* -= 3;
}

pub fn duplicateSpan(bases: []u8, len: *u16, from: usize, span: usize, at: usize) void {
    if (span < 3 or from + span > len.*) return;
    if (len.* + span > bases.len) return;
    if (at > len.*) return;
    var i = len.*;
    while (i > at) : (i -= 1) {
        bases[i + span - 1] = bases[i - 1];
    }
    var k: usize = 0;
    while (k < span) : (k += 1) bases[at + k] = bases[from + k];
    len.* = @intCast(len.* + span);
}

/// Copy one aligned codon inside a reading frame and insert it just after itself.
/// The original keeps working. The copy is free to drift.
pub fn duplicateOneGene(bases: []u8, len: *u16, pick: usize) bool {
    if (len.* + 3 > bases.len) return false;
    const ph = decode(bases[0..len.*]);
    if (ph.ncoding == 0) return false;
    const range = ph.coding[pick % ph.ncoding];
    const start: usize = range[0];
    const stop_end: usize = range[1];
    if (stop_end < start + 9) return false;
    const ngenes = (stop_end - start - 6) / 3;
    if (ngenes == 0) return false;
    const from = start + 3 + (pick / 5) % ngenes * 3;
    duplicateSpan(bases, len, from, 3, from + 3);
    return true;
}

/// Insert one codon immediately before the first stop. The body pays for this.
/// Junk outside the frame stays junk. Returns false when the tape is full or
/// the frame has no stop.
pub fn insertBeforeStop(bases: []u8, len: *u16, codon: u8) bool {
    if (len.* < 6) return false;
    const ph = decode(bases[0..len.*]);
    if (ph.ncoding == 0) return false;
    const stop_end: usize = ph.coding[0][1];
    if (stop_end < 3 or stop_end > len.*) return false;
    const at = stop_end - 3;
    if (at + 2 >= len.* or !isStop(codonOf(bases[0..len.*], at))) return false;
    if (len.* + 3 <= bases.len) {
        var i = len.*;
        while (i > at) : (i -= 1) bases[i + 2] = bases[i - 1];
        bases[at] = codon / 16;
        bases[at + 1] = (codon / 4) % 4;
        bases[at + 2] = codon % 4;
        len.* += 3;
        return true;
    }
    // The tape is full. Three junk bases after this stop become the new stop,
    // and the codon takes the old stop's place. A later frame is left alone.
    if (stop_end + 3 > len.*) return false;
    if (ph.ncoding > 1 and ph.coding[1][0] < stop_end + 3) return false;
    bases[at] = codon / 16;
    bases[at + 1] = (codon / 4) % 4;
    bases[at + 2] = codon % 4;
    bases[stop_end] = 0;
    bases[stop_end + 1] = 0;
    bases[stop_end + 2] = 0;
    return true;
}

/// Overwrite one codon in the first frame that the decoder does not express.
/// A full tape can still gain a gene. The length does not change.
pub fn rewriteSilent(bases: []u8, len: u16, codon: u8) bool {
    if (len < 9) return false;
    const view = bases[0..len];
    const ph = decode(view);
    if (ph.ncoding == 0) return false;
    const start: usize = ph.coding[0][0];
    const stop_end: usize = ph.coding[0][1];
    if (stop_end < start + 9 or stop_end > len) return false;

    var feeds: usize = 0;
    var predicts: usize = 0;
    var gates: usize = 0;
    var burn_n: usize = 0;
    var dorm_n: usize = 0;
    var div_n: usize = 0;
    var silent: ?usize = null;
    var j: usize = start + 3;
    while (j + 2 < stop_end) : (j += 3) {
        const c = codonOf(view, j);
        if (isStop(c)) break;
        const folded: u8 = if (c >= 56 and c < 64) c - 48 else c;
        if (folded < 8 or folded >= 56) {
            if (silent == null) silent = j;
            continue;
        }
        const kind: u8 = (folded - 8) / 8;
        switch (kind) {
            0 => {
                if (feeds >= MAX_FEED and silent == null) silent = j;
                feeds += 1;
            },
            1 => {
                if (predicts >= MAX_PREDICT and silent == null) silent = j;
                predicts += 1;
            },
            2 => burn_n += 1,
            3 => dorm_n += 1,
            4 => div_n += 1,
            5 => {
                if (gates >= MAX_GATES and silent == null) silent = j;
                gates += 1;
            },
            else => {
                if (silent == null) silent = j;
            },
        }
    }
    const at: ?usize = silent orelse findEarlierSetpoint(view, start, stop_end, burn_n, dorm_n, div_n);
    const pos = at orelse return false;
    bases[pos] = codon / 16;
    bases[pos + 1] = (codon / 4) % 4;
    bases[pos + 2] = codon % 4;
    return true;
}

fn findEarlierSetpoint(view: []const u8, start: usize, stop_end: usize, burn_n: usize, dorm_n: usize, div_n: usize) ?usize {
    var seen_b: usize = 0;
    var seen_d: usize = 0;
    var seen_v: usize = 0;
    var j: usize = start + 3;
    while (j + 2 < stop_end) : (j += 3) {
        const c = codonOf(view, j);
        if (isStop(c)) break;
        const folded: u8 = if (c >= 56 and c < 64) c - 48 else c;
        if (folded < 8 or folded >= 56) continue;
        switch ((folded - 8) / 8) {
            2 => {
                seen_b += 1;
                if (seen_b < burn_n) return j;
            },
            3 => {
                seen_d += 1;
                if (seen_d < dorm_n) return j;
            },
            4 => {
                seen_v += 1;
                if (seen_v < div_n) return j;
            },
            else => {},
        }
    }
    return null;
}

pub fn burnRate(param: u8) f32 {
    return 0.45 + @as(f32, @floatFromInt(param & 7)) * 0.22;
}

pub fn waterline(param: u8) f32 {
    return 10.0 + @as(f32, @floatFromInt(param & 7)) * 6.0;
}

pub fn divideAt(param: u8) f32 {
    return 70.0 + @as(f32, @floatFromInt(param & 7)) * 18.0;
}

pub fn mutationBias(param: u8) f32 {
    return 0.65 + @as(f32, @floatFromInt(param & 7)) * 0.2;
}

pub fn lagOf(predict: u8) u8 {
    return switch (predict & 7) {
        3 => 4,
        4 => 8,
        5 => 16,
        else => 0,
    };
}

pub const FEED_NAME = [_][]const u8{
    "weather",
    "arxiv",
    "dataset",
    "peer packets",
    "weather+peer",
    "arxiv+peer",
    "dataset+peer",
    "generalist",
};

pub const PREDICT_NAME = [_][]const u8{
    "persistence",
    "mean",
    "trend",
    "seasonal-4",
    "seasonal-8",
    "seasonal-16",
    "symbol mode",
    "linear fit",
    "momentum",
    "variance gate",
    "long trend",
    "cross-lag 4/8",
    "cross-lag 8/16",
    "lag agree",
    "token pair",
    "delta fit",
    "mix persistence",
    "mix mean",
    "mix trend",
    "mix seasonal-4",
    "mix seasonal-8",
    "mix seasonal-16",
    "mix symbol",
    "mix linear",
};

pub fn predictName(mode: u8) []const u8 {
    return PREDICT_NAME[@min(mode, PREDICT_NAME.len - 1)];
}

pub const GATE_NAME = [_][]const u8{
    "low reserve -> sleep",
    "noisy feed -> throttle",
    "bad meal -> sleep",
    "surplus -> emit tool",
    "surplus -> spend harder",
    "low reserve -> throttle",
    "noisy feed -> emit tool",
    "bad meal -> try peers",
};

test "insert before stop adds a predict gene and keeps the old one" {
    var g: [MAX_GENOME]u8 = undefined;
    var len: u16 = 0;
    writeKernel(&g, &len);
    try std.testing.expect(insertBeforeStop(&g, &len, traitCodon(.predict, 6)));
    const ph = decode(g[0..len]);
    try std.testing.expectEqual(@as(u8, 2), ph.npredicts);
    try std.testing.expectEqual(@as(u8, 4), ph.predicts[0]);
    try std.testing.expectEqual(@as(u8, 6), ph.predicts[1]);
    try std.testing.expectEqual(@as(u8, 1), ph.nfeeds);
}

test "a full tape rewrites a silent codon into a predict gene" {
    var g: [MAX_GENOME]u8 = undefined;
    var len: u16 = 0;
    writeKernel(&g, &len);
    const before = decode(g[0..len]).npredicts;
    // Fill the frame with start-like codons the decoder ignores, up to the cap.
    while (len + 3 <= MAX_GENOME) {
        if (!insertBeforeStop(&g, &len, 6)) break;
    }
    const full = len;
    try std.testing.expect(insertBeforeStop(&g, &len, traitCodon(.predict, 7)));
    try std.testing.expectEqual(full, len);
    const ph = decode(g[0..len]);
    try std.testing.expect(ph.npredicts > before);
    try std.testing.expectEqual(@as(u8, 7), ph.predicts[ph.npredicts - 1]);
}

test "a second copy of a predict mode becomes a different operator" {
    var g: [MAX_GENOME]u8 = undefined;
    var len: u16 = 0;
    writeKernel(&g, &len);
    try std.testing.expect(insertBeforeStop(&g, &len, traitCodon(.predict, 4)));
    const ph = decode(g[0..len]);
    try std.testing.expectEqual(@as(u8, 2), ph.npredicts);
    try std.testing.expectEqual(@as(u8, 4), ph.predicts[0]);
    try std.testing.expectEqual(@as(u8, 12), ph.predicts[1]);
}

test "a third copy of a predict mode mixes the residual" {
    var g: [MAX_GENOME]u8 = undefined;
    var len: u16 = 0;
    writeKernel(&g, &len);
    try std.testing.expect(insertBeforeStop(&g, &len, traitCodon(.predict, 4)));
    try std.testing.expect(insertBeforeStop(&g, &len, traitCodon(.predict, 4)));
    const ph = decode(g[0..len]);
    try std.testing.expectEqual(@as(u8, 3), ph.npredicts);
    try std.testing.expectEqual(@as(u8, 4), ph.predicts[0]);
    try std.testing.expectEqual(@as(u8, 12), ph.predicts[1]);
    try std.testing.expectEqual(@as(u8, 20), ph.predicts[2]);
    try std.testing.expectEqualStrings("mix seasonal-8", predictName(20));
    try std.testing.expect(insertBeforeStop(&g, &len, traitCodon(.predict, 4)));
    const again = decode(g[0..len]);
    try std.testing.expectEqual(@as(u8, 4), again.npredicts);
    try std.testing.expectEqual(@as(u8, 4), again.predicts[3]);
}

test "a second predict codon turns the attention head on" {
    var g: [MAX_GENOME]u8 = undefined;
    var len: u16 = 0;
    writeKernel(&g, &len);
    try std.testing.expect(!decode(g[0..len]).attn);
    try std.testing.expect(insertBeforeStop(&g, &len, traitCodon(.predict, 4)));
    const ph = decode(g[0..len]);
    try std.testing.expect(ph.attn);
    try std.testing.expectEqual(@as(u8, 2), ph.npredicts);
}

test "kernel decodes one weather seasonal operon" {
    var genome: [MAX_GENOME]u8 = undefined;
    var len: u16 = 0;
    writeKernel(&genome, &len);
    const ph = decode(genome[0..len]);
    try std.testing.expectEqual(@as(u8, 1), ph.nfeeds);
    try std.testing.expectEqual(@as(u8, 0), ph.feeds[0]);
    try std.testing.expectEqual(@as(u8, 1), ph.npredicts);
    try std.testing.expectEqual(@as(u8, 4), ph.predicts[0]);
    try std.testing.expect(ph.ncoding == 1);
    try std.testing.expect(ph.ngates == 1);
}

test "junk outside the frame does not change the phenotype" {
    var genome: [MAX_GENOME]u8 = undefined;
    var len: u16 = 0;
    writeKernel(&genome, &len);
    const before = speciesHash(decode(genome[0..len]));
    genome[0] = 2;
    genome[1] = 0;
    genome[len - 1] = 1;
    const after = speciesHash(decode(genome[0..len]));
    try std.testing.expectEqual(before, after);
}

test "a second predict codon is kept beside the first" {
    var genome: [MAX_GENOME]u8 = undefined;
    var len: u16 = 0;
    writeKernel(&genome, &len);
    // Insert another predict codon just before the stop codon.
    const stop_at: usize = len - 3 - 6;
    duplicateSpan(&genome, &len, stop_at - 3, 3, stop_at);
    genome[stop_at] = traitCodon(.predict, 7) / 16;
    genome[stop_at + 1] = (traitCodon(.predict, 7) / 4) % 4;
    genome[stop_at + 2] = traitCodon(.predict, 7) % 4;
    const ph = decode(genome[0..len]);
    try std.testing.expectEqual(@as(u8, 2), ph.npredicts);
    try std.testing.expectEqual(@as(u8, 4), ph.predicts[0]);
    try std.testing.expectEqual(@as(u8, 7), ph.predicts[1]);
}
