//! Substrate physics only. No fitness function lives here.
//! A process stays allocated while its credits stay positive. Credits come from
//! beating persistence on a window it paid to read, and they drain every tick.
//! A treat is the same rule on a law the body distilled: it is paid only when
//! that law predicts samples it was not fit on.

const std = @import("std");
const genome = @import("genome.zig");
const organism = @import("organism.zig");
const Organism = organism.Organism;
const stream = @import("stream.zig");
const Stream = stream.Stream;
const Rng = @import("rng.zig").Rng;
const founders = @import("founders.zig");
const attend = @import("attend.zig");

pub const MAX_POP: usize = 180;
/// Living seats. The array stays 180 so a saved tank still loads.
/// One seat is the lab while a single tape is being tuned.
pub const CARRY: usize = 1;
pub const MAX_PACKETS: usize = 36;
pub const MAX_LINKS: usize = 40;
pub const MAX_EVENTS: usize = 28;
pub const HISTORY: usize = 160;
pub const MAX_LIVE_W: usize = 48;
pub const MAX_LIVE_T: usize = 192;
pub const LANG_CAP: usize = 32768;
pub const MAX_LIVE_ROWS: usize = 64;

const PARSE = [3]f32{ 1.5, 1.35, 1.65 };
const MEAL = [3]f32{ 7.4, 8.6, 8.2 };
const PEER_PARSE: f32 = 0.8;
const EMIT_COST: f32 = 2.6;
const ROYALTY: f32 = 0.2;
const UPKEEP: f32 = 0.7;
const FAIL_COST: f32 = 0.2;
const BAND = [3]u32{ 26, 16, 16 };
const REGIME_EVERY: u64 = 1400;
const STASH_EVERY: u64 = 10000;
const GOV_WINDOW: u64 = 500;
const RENT_MIN_AGE: u32 = 600;
const RENT_MIN_EARNED: f32 = 1;

/// Two-letter memory sits beside the tank, not inside it. The snapshot stays
/// version 7. A restart refills this from the book. Tests leave it off.
var pair_store: [MAX_POP]organism.PairMem = undefined;
var pairs_on: bool = false;

pub fn enablePairMemory() void {
    if (pairs_on) return;
    @memset(std.mem.asBytes(&pair_store), 0);
    pairs_on = true;
}

fn orgIndex(t: *const Tank, o: *const Organism) ?usize {
    const start = @intFromPtr(&t.orgs[0]);
    const at = @intFromPtr(o);
    if (at < start) return null;
    const delta = at - start;
    if (delta % @sizeOf(Organism) != 0) return null;
    const idx = delta / @sizeOf(Organism);
    if (idx >= t.orgs.len) return null;
    return idx;
}

fn copyPairSlot(dst: usize, src: usize) void {
    if (!pairs_on or dst >= pair_store.len or src >= pair_store.len) return;
    pair_store[dst] = pair_store[src];
    var a: usize = 0;
    while (a < 32) : (a += 1) {
        var b: usize = 0;
        while (b < 32) : (b += 1) pair_store[dst].n[a][b] /= 2;
    }
}

pub const HALL: usize = founders.KEPT;

/// A genome that minted credit by beating persistence. The hall is a record
/// for the next seed. It does not pay anyone or decide who eats.
pub const Champion = struct {
    used: u8 = 0,
    species: u32 = 0,
    score: f32 = 0,
    earned: f32 = 0,
    age: u32 = 0,
    births: u16 = 0,
    generation: u16 = 0,
    credits: f32 = 0,
    gain: f32 = 0,
    tick: u64 = 0,
    id: u32 = 0,
    glen: u16 = 0,
    bases: [genome.MAX_GENOME]u8 = .{0} ** genome.MAX_GENOME,
    head_ready: u8 = 0,
    head: [80]i8 = .{0} ** 80,
};

pub const Packet = struct {
    alive: bool = false,
    emitter: u32 = 0,
    niche: u8 = 0,
    age: u16 = 0,
    /// Operator the publisher is offering. The reader is paid only for the leftover.
    pred_mode: u8 = 0,
    template: [8]f32 = .{0} ** 8,
    hist: [16]f32 = .{0} ** 16,
    hist_n: u8 = 0,
    top_token: u8 = 0,
    lms: [3]f32 = .{ 0, 0, 0 },
    x: f32 = 0,
    y: f32 = 0,
    /// Spoken forecast, up to eight symbols. Empty when the body has not listened.
    said: [8]u8 = .{0} ** 8,
    said_n: u8 = 0,
};

pub const Link = struct {
    alive: bool = false,
    a: u32 = 0,
    b: u32 = 0,
    kind: u8 = 0,
    age: u16 = 0,
    said: [8]u8 = .{0} ** 8,
    said_n: u8 = 0,
};

pub const Event = struct {
    tick: u64 = 0,
    len: u8 = 0,
    text: [96]u8 = .{0} ** 96,
};

pub const Sample = struct {
    tick: u64 = 0,
    pop: u16 = 0,
    species: u16 = 0,
    gain: f32 = 0,
    dormant: u16 = 0,
};

pub const Tank = struct {
    rng: Rng = .{ .s = 1 },
    tick: u64 = 0,
    seed: u64 = 1,
    next_id: u32 = 1,
    orgs: [MAX_POP]Organism = undefined,
    packets: [MAX_PACKETS]Packet = .{Packet{}} ** MAX_PACKETS,
    links: [MAX_LINKS]Link = .{Link{}} ** MAX_LINKS,
    events: [MAX_EVENTS]Event = .{Event{}} ** MAX_EVENTS,
    event_write: usize = 0,
    event_count: usize = 0,
    history: [HISTORY]Sample = .{Sample{}} ** HISTORY,
    hist_write: usize = 0,
    hist_count: usize = 0,
    stream: Stream = undefined,
    rate: [3]f32 = .{ 1, 1, 1 },
    noise: f32 = 0.04,
    entropy: f32 = 1,
    mutation: f32 = 1,
    barriers: f32 = 0,
    packets_on: f32 = 1,
    live_blend: f32 = 0,
    live_weather_on: u8 = 0,
    live_arxiv_on: u8 = 0,
    paused: u8 = 0,
    speed: u32 = 1,
    selected: u32 = 0,
    born: u32 = 0,
    died: u32 = 0,
    deaths_window: u32 = 0,
    mean_gain: f32 = 0,
    prev_mean: f32 = 0,
    last_foragers: [4]u16 = .{ 0, 0, 0, 0 },
    last_spec_log: u64 = 0,
    last_ext_log: u64 = 0,
    last_spike_log: u64 = 0,
    last_starve_log: u64 = 0,
    last_speech_log: u64 = 0,
    /// Tokenized language tape. The token niche walks it when live arXiv is off.
    lang: [LANG_CAP]u8 = .{0} ** LANG_CAP,
    lang_n: u32 = 0,
    live_weather: [MAX_LIVE_W]f32 = .{0} ** MAX_LIVE_W,
    live_weather_n: u8 = 0,
    live_tokens: [MAX_LIVE_T]u8 = .{0} ** MAX_LIVE_T,
    live_tokens_n: u8 = 0,
    live_rows: [MAX_LIVE_ROWS][4]f32 = .{.{ 0, 0, 0, 0 }} ** MAX_LIVE_ROWS,
    live_rows_n: u8 = 0,
    live_note: [100]u8 = .{0} ** 100,
    live_note_len: u8 = 0,
    live_fetches: u32 = 0,
    next_weather_loop: u32 = 0,
    next_arxiv_loop: u32 = 0,
    hall: [HALL]Champion = .{Champion{}} ** HALL,
    hall_n: u8 = 0,
    hall_serial: u32 = 0,
    last_stashed_serial: u32 = 0,
    stash_path: [80]u8 = .{0} ** 80,
    stash_path_len: u8 = 0,
    gov_on: u8 = 1,
    gov_entropy: f32 = 1,
    gov_mutation: f32 = 1,
    gov_rate: [3]f32 = .{ 1, 1, 1 },
    gov_evict: f32 = 0,
    gov_peer: u8 = 20,
    gov_born_mark: u32 = 0,
    gov_died_mark: u32 = 0,
    gov_regime: u32 = 0,
    gov_dampen: u8 = 0,
    gov_turnover: u32 = 0,
    gov_reason: [96]u8 = .{0} ** 96,
    gov_reason_len: u8 = 0,

    fn blank(seed: u64) Tank {
        var t = std.mem.zeroes(Tank);
        const s = if (seed == 0) 1 else seed;
        t.seed = s;
        t.rng = .{ .s = s };
        t.stream = Stream.init(s ^ 0xA5A5_1234_F00D);
        t.rate = .{ 1, 1, 1 };
        t.noise = 0.04;
        t.entropy = 1;
        t.mutation = 1;
        t.gov_on = 1;
        t.gov_entropy = 1;
        t.gov_mutation = 1;
        t.gov_rate = .{ 1, 1, 1 };
        t.gov_peer = 20;
        t.packets_on = 1;
        t.speed = 1;
        t.next_id = 1;
        loadCsv(&t);
        loadLanguage(&t);
        return t;
    }

    pub fn init(seed: u64) Tank {
        var t = blank(seed);
        var i: usize = 0;
        while (i < CARRY) : (i += 1) {
            var o = std.mem.zeroes(Organism);
            o.alive = true;
            genome.writeKernel(&o.genome_buf, &o.glen);
            if (i >= 24) {
                const flips = 1 + t.rng.int(2);
                var f: usize = 0;
                while (f < flips) : (f += 1) {
                    const at = t.rng.int(o.glen);
                    o.genome_buf[at] = @intCast(t.rng.int(4));
                }
            }
            o.refresh();
            o.id = t.next_id;
            t.next_id += 1;
            o.root = o.id;
            o.credits = 110;
            o.x = 0.06 + t.rng.unit() * 0.26;
            o.y = 0.16 + t.rng.unit() * 0.7;
            t.orgs[i] = o;
        }
        t.log("seeded {d} kernels in the weather zone", .{CARRY});
        t.setNote("lab streams");
        return t;
    }

    pub fn fromFounders(seed: u64, recs: []const founders.Record) Tank {
        var t = blank(seed);
        if (recs.len == 0) {
            t.setNote("lab streams");
            return t;
        }
        var slot: usize = 0;
        var extra: usize = CARRY % recs.len;
        for (recs) |rec| {
            if (slot >= CARRY) break;
            var copies: usize = CARRY / recs.len;
            if (extra > 0) {
                copies += 1;
                extra -= 1;
            }
            const exact = @max(copies / 3, 1);
            var c: usize = 0;
            while (c < copies and slot < MAX_POP) : (c += 1) {
                var o = std.mem.zeroes(Organism);
                const glen = @min(@as(usize, rec.glen), o.genome_buf.len);
                if (glen == 0) continue;
                o.alive = true;
                @memcpy(o.genome_buf[0..glen], rec.bases[0..glen]);
                o.glen = @intCast(glen);
                if (c >= exact) {
                    const flips = 1 + t.rng.int(2);
                    var f: usize = 0;
                    while (f < flips) : (f += 1) {
                        const at = t.rng.int(o.glen);
                        o.genome_buf[at] = @intCast(t.rng.int(4));
                    }
                }
                o.refresh();
                if (rec.head_ready != 0 and o.ph.attn) {
                    attend.importPrior(&o.attn, &rec.head);
                    if (c >= exact) attend.mutate(&o.attn, &t.rng, 1);
                }
                o.id = t.next_id;
                t.next_id += 1;
                o.root = o.id;
                o.generation = rec.generation;
                o.credits = 110;
                const niche = feedNiche(o.ph.feeds[0], &t.rng);
                const home: u8 = if (niche > 2) 0 else niche;
                o.x = std.math.clamp(zoneX(home) + (t.rng.unit() - 0.5) * 0.18, 0.03, 0.97);
                o.y = 0.16 + t.rng.unit() * 0.7;
                t.orgs[slot] = o;
                slot += 1;
            }
        }
        t.log("seeded {d} bodies from {d} stasis genomes", .{ slot, recs.len });
        t.setNote("seeded from stasis");
        return t;
    }

    pub fn open(seed: u64, path: []const u8) Tank {
        var recs: [founders.KEPT]founders.Record = undefined;
        const n = founders.loadLatest(std.fs.cwd(), path, &recs) catch 0;
        var t = if (n == 0) Tank.init(seed) else Tank.fromFounders(seed, recs[0..n]);
        t.setStashPath(path);
        return t;
    }

    pub fn setStashPath(t: *Tank, path: []const u8) void {
        const n = @min(path.len, t.stash_path.len);
        @memcpy(t.stash_path[0..n], path[0..n]);
        t.stash_path_len = @intCast(n);
    }

    pub fn reseed(t: *Tank, seed: u64) void {
        adopt(t, Tank.open(seed, t.stash_path[0..t.stash_path_len]));
    }

    pub fn reseedKernel(t: *Tank, seed: u64) void {
        var next = Tank.init(seed);
        next.setStashPath(t.stash_path[0..t.stash_path_len]);
        adopt(t, next);
        t.setNote("kernel seed, stasis file kept");
    }

    fn adopt(t: *Tank, next: Tank) void {
        const blend = t.live_blend;
        const ww = t.live_weather;
        const wn = t.live_weather_n;
        const tok = t.live_tokens;
        const tn = t.live_tokens_n;
        const rows = t.live_rows;
        const rn = t.live_rows_n;
        const won = t.live_weather_on;
        const aon = t.live_arxiv_on;
        const note = t.live_note;
        const nl = t.live_note_len;
        t.* = next;
        t.live_blend = blend;
        t.live_weather = ww;
        t.live_weather_n = wn;
        t.live_tokens = tok;
        t.live_tokens_n = tn;
        t.live_rows = rows;
        t.live_rows_n = rn;
        t.live_weather_on = won;
        t.live_arxiv_on = aon;
        if (t.live_note_len == 0) {
            t.live_note = note;
            t.live_note_len = nl;
        }
    }

    pub fn step(t: *Tank) void {
        enforceCarry(t);
        t.tick += 1;
        if (t.tick % REGIME_EVERY == 0) {
            t.stream.shiftRegime();
            for (&t.orgs) |*body| {
                if (body.alive and body.birth < t.tick) body.regimes +|= 1;
            }
            t.log("regime {d}: weather period {d}, topic {d}", .{
                t.stream.regime, t.stream.w_period, t.stream.topic,
            });
        }

        var pi: usize = 0;
        while (pi < MAX_PACKETS) : (pi += 1) {
            if (!t.packets[pi].alive) continue;
            t.packets[pi].age +|= 1;
            if (t.packets[pi].age > 70) t.packets[pi].alive = false;
        }
        var li: usize = 0;
        while (li < MAX_LINKS) : (li += 1) {
            if (!t.links[li].alive) continue;
            t.links[li].age +|= 1;
            if (t.links[li].age > 50) t.links[li].alive = false;
        }

        const clarity = t.stream.clarity(t.noise);
        var weather_w: [stream.CHUNK]f32 = undefined;
        var arxiv_w: [stream.CHUNK]u8 = undefined;
        var data_w: [stream.CHUNK][4]f32 = undefined;
        const live_w = t.live_weather[0..t.live_weather_n];
        const live_t = t.live_tokens[0..t.live_tokens_n];
        const live_r = t.live_rows[0..t.live_rows_n];
        const w_blend: f32 = if (t.live_weather_on == 0) 0 else t.live_blend;
        const a_blend: f32 = if (t.live_arxiv_on == 0) 0 else t.live_blend;
        const d_blend: f32 = if (t.live_rows_n == 0) 0 else t.live_blend;
        t.stream.weather(t.noise, live_w, w_blend, &weather_w);
        if (t.lang_n > 0 and t.live_arxiv_on == 0) {
            t.stream.playText(t.lang[0..t.lang_n], &arxiv_w);
        } else {
            t.stream.arxiv(t.noise, live_t, a_blend, &arxiv_w);
        }
        t.stream.dataset(t.noise, live_r, d_blend, &data_w);

        var want: [3][MAX_POP]u16 = undefined;
        var nw = [3]usize{ 0, 0, 0 };
        var peers: [MAX_POP]u16 = undefined;
        var np: usize = 0;

        var i: usize = 0;
        while (i < MAX_POP) : (i += 1) {
            const o = &t.orgs[i];
            if (!o.alive or o.birth == t.tick) continue;
            const here = clarity[@min(o.last_niche, 2)];
            o.throttle = false;
            o.boost = false;
            o.want_emit = false;
            applyGates(o, here);
            const cost = upkeepOf(o, livedEntropy(t));
            o.credits -= cost;
            o.credits -= holdingTax(o.credits, if (t.gov_on == 0) 0 else t.gov_evict, o.dormant);
            if (o.dormant) {
                swim(t, o);
                if (o.credits <= 0) kill(t, o);
                continue;
            }
            const meal = pickMeal(t, o);
            if (meal == 3) {
                if (np < peers.len) {
                    peers[np] = @intCast(i);
                    np += 1;
                }
            } else if (meal < 3) {
                if (t.barriers > 0.5 and !inZone(o, meal)) {
                    o.credits -= 0.35 * livedEntropy(t);
                } else if (nw[meal] < MAX_POP) {
                    want[meal][nw[meal]] = @intCast(i);
                    nw[meal] += 1;
                }
            }
        }

        var fcounts = [4]u16{ 0, 0, 0, 0 };
        var gain_acc: f32 = 0;
        var gain_n: u32 = 0;
        var niche_i: usize = 0;
        while (niche_i < 3) : (niche_i += 1) {
            const supply = supplyOf(t, niche_i);
            const budget = bandwidth(supply, BAND[niche_i]);
            shuffle(t, want[niche_i][0..nw[niche_i]]);
            const winners = @min(budget, nw[niche_i]);
            var w: usize = 0;
            while (w < nw[niche_i]) : (w += 1) {
                const idx = want[niche_i][w];
                if (w < winners and supply > 0.02) {
                    const g = forage(t, idx, @intCast(niche_i), &weather_w, &arxiv_w, &data_w);
                    gain_acc += g;
                    gain_n += 1;
                    fcounts[niche_i] += 1;
                } else {
                    t.orgs[idx].credits -= FAIL_COST * livedEntropy(t);
                }
            }
        }

        const peer_budget: usize = peerSlots(t);
        shuffle(t, peers[0..np]);
        var p: usize = 0;
        while (p < np) : (p += 1) {
            const idx = peers[p];
            if (p < peer_budget) {
                const g = foragePeer(t, idx, &weather_w, &arxiv_w, &data_w);
                gain_acc += g;
                gain_n += 1;
                fcounts[3] += 1;
            } else {
                t.orgs[idx].credits -= FAIL_COST * livedEntropy(t);
            }
        }
        t.last_foragers = fcounts;

        i = 0;
        while (i < MAX_POP) : (i += 1) {
            const o = &t.orgs[i];
            if (!o.alive or o.birth == t.tick or o.dormant) continue;
            if (o.want_emit) emit(t, o);
            tryDivide(t, o);
            swim(t, o);
            if (o.credits <= 0) kill(t, o);
        }

        const tick_gain = if (gain_n == 0) 0 else gain_acc / @as(f32, @floatFromInt(gain_n));
        t.prev_mean = t.mean_gain;
        t.mean_gain = t.mean_gain * 0.9 + tick_gain * 0.1;
        if (t.mean_gain > 0.5 and t.prev_mean < 0.22 and t.tick > 80 and t.tick - t.last_spike_log > 250) {
            t.log("compression spike {d:.2}", .{t.mean_gain});
            t.last_spike_log = t.tick;
        }
        if (t.tick % 40 == 0) {
            const pop = t.population();
            if (t.deaths_window >= 14 and pop > 0 and t.deaths_window * 3 > pop and t.tick - t.last_starve_log > 80) {
                t.log("mass starvation, {d} deaths", .{t.deaths_window});
                t.last_starve_log = t.tick;
            }
            t.deaths_window = 0;
        }
        if (t.tick % 5 == 0) t.recordHistory();
        if (t.tick % GOV_WINDOW == 0) governWindow(t);
        if (t.tick % 200 == 0) t.flushHall();
        if (t.tick % STASH_EVERY == 0 and t.stash_path_len != 0) _ = t.writeFounders(false);
    }

    pub fn population(t: *const Tank) u32 {
        var n: u32 = 0;
        for (&t.orgs) |*o| {
            if (o.alive) n += 1;
        }
        return n;
    }

    pub fn speciesCount(t: *const Tank) u32 {
        var hashes: [MAX_POP]u32 = undefined;
        var n: usize = 0;
        for (&t.orgs) |*o| {
            if (!o.alive) continue;
            var seen = false;
            var k: usize = 0;
            while (k < n) : (k += 1) {
                if (hashes[k] == o.species) {
                    seen = true;
                    break;
                }
            }
            if (!seen and n < hashes.len) {
                hashes[n] = o.species;
                n += 1;
            }
        }
        return @intCast(n);
    }

    pub fn find(t: *Tank, id: u32) ?*Organism {
        if (id == 0) return null;
        for (&t.orgs) |*o| if (o.alive and o.id == id) return o;
        return null;
    }

    pub fn flushHall(t: *Tank) void {
        for (&t.orgs) |*o| if (o.alive) remember(t, o);
    }

    /// Write the hall as the latest run in the stasis file.
    /// Returns the number of genomes written, 0 when there is nothing new, -1 on failure.
    pub fn writeFounders(t: *Tank, force: bool) i32 {
        t.flushHall();
        if (t.hall_n == 0) return 0;
        if (!force and t.hall_serial == t.last_stashed_serial) return 0;
        if (t.stash_path_len == 0) return -1;
        var recs: [HALL]founders.Record = undefined;
        var n: usize = 0;
        while (n < t.hall_n and n < recs.len) : (n += 1) {
            const c = &t.hall[n];
            recs[n] = .{
                .species = c.species,
                .score = c.score,
                .earned = c.earned,
                .age = c.age,
                .births = c.births,
                .generation = c.generation,
                .credits = c.credits,
                .gain = c.gain,
                .tick = c.tick,
                .seed = t.seed,
                .glen = c.glen,
                .bases = c.bases,
                .head_ready = c.head_ready,
                .head = c.head,
            };
        }
        const meta = founders.Meta{
            .seed = t.seed,
            .tick = t.tick,
            .pop = t.population(),
            .born = t.born,
            .died = t.died,
            .gain = t.mean_gain,
        };
        _ = founders.append(std.fs.cwd(), t.stash_path[0..t.stash_path_len], meta, recs[0..n]) catch return -1;
        t.last_stashed_serial = t.hall_serial;
        t.log("stasis kept {d} genomes", .{n});
        return @intCast(n);
    }

    pub fn writeState(t: *Tank, buf: []u8) usize {
        var w = Writer{ .buf = buf };
        const pop = t.population();
        const species = t.speciesCount();
        var dormant: u32 = 0;
        var credit_sum: f32 = 0;
        var diets = [4]u32{ 0, 0, 0, 0 };
        var pred_sum: u32 = 0;
        var grown_n: u32 = 0;
        for (&t.orgs) |*o| {
            if (!o.alive) continue;
            if (o.dormant) dormant += 1;
            credit_sum += o.credits;
            diets[@min(o.last_niche, 3)] += 1;
            pred_sum += o.ph.npredicts;
            if (o.elaborations > 0) grown_n += 1;
        }
        const clarity = t.stream.clarity(t.noise);
        w.app("{\"tick\":");
        w.fmt("{d}", .{t.tick});
        w.app(",\"seed\":");
        w.fmt("{d}", .{t.seed});
        w.app(",\"pop\":");
        w.fmt("{d}", .{pop});
        w.app(",\"species\":");
        w.fmt("{d}", .{species});
        w.app(",\"born\":");
        w.fmt("{d}", .{t.born});
        w.app(",\"died\":");
        w.fmt("{d}", .{t.died});
        w.app(",\"hall\":");
        w.fmt("{d}", .{t.hall_n});
        w.app(",\"genes\":");
        w.num(if (pop == 0) 0 else @as(f32, @floatFromInt(pred_sum)) / @as(f32, @floatFromInt(pop)));
        w.app(",\"grown\":");
        w.fmt("{d}", .{grown_n});
        w.app(",\"gain\":");
        w.num(t.mean_gain);
        w.app(",\"dormant\":");
        w.fmt("{d}", .{dormant});
        w.app(",\"credits\":");
        w.num(credit_sum);
        w.app(",\"paused\":");
        w.fmt("{d}", .{t.paused});
        w.app(",\"speed\":");
        w.fmt("{d}", .{t.speed});
        w.app(",\"period\":");
        w.fmt("{d}", .{t.stream.w_period});
        w.app(",\"topic\":");
        w.fmt("{d}", .{t.stream.topic});
        w.app(",\"regime\":");
        w.fmt("{d}", .{t.stream.regime});
        w.app(",\"controls\":{\"weather\":");
        w.num(t.rate[0]);
        w.app(",\"arxiv\":");
        w.num(t.rate[1]);
        w.app(",\"dataset\":");
        w.num(t.rate[2]);
        w.app(",\"noise\":");
        w.num(t.noise);
        w.app(",\"entropy\":");
        w.num(t.entropy);
        w.app(",\"mutation\":");
        w.num(t.mutation);
        w.app(",\"barriers\":");
        w.num(t.barriers);
        w.app(",\"packets\":");
        w.num(t.packets_on);
        w.app(",\"live\":");
        w.num(t.live_blend);
        w.app(",\"live_weather\":");
        w.fmt("{d}", .{t.live_weather_on});
        w.app(",\"live_arxiv\":");
        w.fmt("{d}", .{t.live_arxiv_on});
        w.app("},\"clarity\":[");
        w.num(clarity[0]);
        w.app(",");
        w.num(clarity[1]);
        w.app(",");
        w.num(clarity[2]);
        w.app("],\"foragers\":[");
        w.fmt("{d},{d},{d},{d}", .{ t.last_foragers[0], t.last_foragers[1], t.last_foragers[2], t.last_foragers[3] });
        w.app("],\"diets\":[");
        w.fmt("{d},{d},{d},{d}", .{ diets[0], diets[1], diets[2], diets[3] });
        w.app("],\"note\":");
        w.jsonStr(t.live_note[0..t.live_note_len]);
        w.app(",\"governor\":{\"on\":");
        w.fmt("{d}", .{t.gov_on});
        w.app(",\"evict\":");
        w.num(t.gov_evict);
        w.app(",\"entropy\":");
        w.num(t.gov_entropy);
        w.app(",\"mutation\":");
        w.num(t.gov_mutation);
        w.app(",\"turnover\":");
        w.fmt("{d}", .{t.gov_turnover});
        w.app(",\"rates\":[");
        w.num(t.gov_rate[0]);
        w.app(",");
        w.num(t.gov_rate[1]);
        w.app(",");
        w.num(t.gov_rate[2]);
        w.app("],\"why\":");
        w.jsonStr(t.gov_reason[0..t.gov_reason_len]);
        w.app("},\"history\":[");
        var h: usize = 0;
        while (h < t.hist_count) : (h += 1) {
            const s = t.histAt(h);
            if (h != 0) w.app(",");
            w.fmt("[{d},{d},{d},", .{ s.tick, s.pop, s.species });
            w.num(s.gain);
            w.fmt(",{d}]", .{s.dormant});
        }
        w.app("],\"events\":[");
        const show_e = @min(t.event_count, 14);
        const skip_e = t.event_count - show_e;
        var e: usize = 0;
        while (e < show_e) : (e += 1) {
            const ev = t.eventAt(skip_e + e);
            if (e != 0) w.app(",");
            w.fmt("{{\"t\":{d},\"m\":", .{ev.tick});
            w.jsonStr(ev.text[0..ev.len]);
            w.app("}");
        }
        w.app("],\"taxa\":[");
        writeSpecies(&w, t);
        w.app("],\"stasis\":[");
        writeHall(&w, t);
        w.app("],\"links\":[");
        var written_link = false;
        for (&t.links) |*link| {
            if (!link.alive) continue;
            if (written_link) w.app(",");
            written_link = true;
            w.fmt("[{d},{d},{d},{d},", .{ link.a, link.b, link.kind, link.age });
            var letters: [8]u8 = undefined;
            const ln = glyphs(link.said[0..link.said_n], &letters);
            w.jsonStr(letters[0..ln]);
            w.app("]");
        }
        w.app("],\"orgs\":[");
        var written = false;
        for (&t.orgs) |*o| {
            if (!o.alive) continue;
            if (written) w.app(",");
            written = true;
            const mode = o.ph.predicts[@min(o.active_predict, o.ph.npredicts - 1)];
            const hue: u32 = (o.root *% 47) % 360;
            w.app("[");
            w.fmt("{d},", .{o.id});
            w.num(o.x);
            w.app(",");
            w.num(o.y);
            w.app(",");
            w.num(o.credits);
            w.app(",");
            w.num(o.last_gain);
            const last_treat: f32 = if (o.nmeals > 0) o.meals[0].treat else 0;
            w.fmt(",{d},{d},{d},{d},{d},", .{
                o.last_niche,
                mode,
                hue,
                @as(u8, if (o.dormant) 1 else 0),
                o.generation,
            });
            w.num(last_treat);
            w.fmt(",{d}]", .{o.attn.last});
        }
        w.app("]");
        if (t.find(t.selected)) |sel| {
            w.app(",\"focus\":");
            writeFocus(&w, t, sel);
        } else w.app(",\"focus\":null");
        w.app("}");
        return w.i;
    }

    fn recordHistory(t: *Tank) void {
        var dormant: u16 = 0;
        for (&t.orgs) |*o| {
            if (o.alive and o.dormant) dormant += 1;
        }
        const s = Sample{
            .tick = t.tick,
            .pop = @intCast(@min(t.population(), 65535)),
            .species = @intCast(@min(t.speciesCount(), 65535)),
            .gain = t.mean_gain,
            .dormant = dormant,
        };
        t.history[t.hist_write % HISTORY] = s;
        t.hist_write += 1;
        if (t.hist_count < HISTORY) t.hist_count += 1;
    }

    fn histAt(t: *const Tank, chrono: usize) Sample {
        if (t.hist_count < HISTORY) return t.history[chrono];
        return t.history[(t.hist_write + chrono) % HISTORY];
    }

    fn eventAt(t: *const Tank, chrono: usize) *const Event {
        if (t.event_count < MAX_EVENTS) return &t.events[chrono];
        return &t.events[(t.event_write + chrono) % MAX_EVENTS];
    }

    fn log(t: *Tank, comptime fmt: []const u8, args: anytype) void {
        var e = &t.events[t.event_write % MAX_EVENTS];
        const s = std.fmt.bufPrint(&e.text, fmt, args) catch {
            e.len = 0;
            e.tick = t.tick;
            t.event_write += 1;
            if (t.event_count < MAX_EVENTS) t.event_count += 1;
            return;
        };
        e.len = @intCast(s.len);
        e.tick = t.tick;
        t.event_write += 1;
        if (t.event_count < MAX_EVENTS) t.event_count += 1;
    }

    pub fn setNote(t: *Tank, text: []const u8) void {
        const n = @min(text.len, t.live_note.len);
        @memcpy(t.live_note[0..n], text[0..n]);
        t.live_note_len = @intCast(n);
    }
};

fn applyGates(o: *Organism, clarity_here: f32) void {
    const divide = genome.divideAt(o.ph.division);
    var g: usize = 0;
    while (g < o.ph.ngates) : (g += 1) {
        switch (o.ph.gates[g] & 7) {
            0 => if (o.credits < divide * 0.34 and clarity_here < 0.5) {
                o.dormant = true;
            },
            1 => if (clarity_here < 0.45) {
                o.throttle = true;
            },
            2 => if (o.last_gain < -0.05 and clarity_here < 0.5) {
                o.dormant = true;
            },
            3 => if (o.credits > divide * 0.8 and o.last_gain > 0.12) {
                o.want_emit = true;
            },
            4 => if (o.credits > divide * 0.75) {
                o.boost = true;
            },
            5 => if (o.credits < divide * 0.4) {
                o.throttle = true;
            },
            6 => if (clarity_here < 0.45 and o.last_gain > 0.05) {
                o.want_emit = true;
            },
            7 => if (o.last_gain < 0) {
                o.peer_bias = 12;
            },
            else => {},
        }
    }
    if (o.credits < genome.waterline(o.ph.dormancy) and clarity_here < 0.48) o.dormant = true;
    if (o.dormant and clarity_here >= 0.55 and o.credits > 1.5) o.dormant = false;
    if (o.peer_bias > 0) o.peer_bias -= 1;
}

fn livedEntropy(t: *const Tank) f32 {
    return if (t.gov_on == 0) t.entropy else t.gov_entropy;
}

fn supplyOf(t: *const Tank, niche: usize) f32 {
    if (t.rate[niche] <= 0.02) return 0;
    return if (t.gov_on == 0) t.rate[niche] else t.gov_rate[niche];
}

fn peerSlots(t: *const Tank) usize {
    if (t.packets_on < 0.5) return 0;
    if (t.gov_on == 0) return 20;
    return t.gov_peer;
}

fn holdingTax(credits: f32, evict: f32, dormant: bool) f32 {
    if (evict <= 0) return 0;
    if (dormant) return evict * 0.15;
    if (credits <= 40) return evict * 0.25;
    const surplus = credits - 40;
    const mult = @min(1.0 + surplus / 500.0, 3.0);
    return evict * mult;
}

fn pullToward(cur: f32, goal: f32, step: f32) f32 {
    if (cur > goal + step) return cur - step;
    if (cur + step < goal) return cur + step;
    return goal;
}

fn setGov(t: *Tank, text: []const u8) void {
    const n = @min(text.len, t.gov_reason.len);
    const same = n == t.gov_reason_len and std.mem.eql(u8, text[0..n], t.gov_reason[0..n]);
    @memcpy(t.gov_reason[0..n], text[0..n]);
    t.gov_reason_len = @intCast(n);
    if (!same and t.tick > 0) t.log("governor: {s}", .{text});
}

fn nudgeEntropy(t: *Tank, delta: f32) void {
    const lo = @max(@as(f32, 0.15), t.entropy - 0.8);
    const hi = @min(@as(f32, 3), t.entropy + 1.25);
    t.gov_entropy = std.math.clamp(t.gov_entropy + delta, lo, hi);
}

fn nudgeMutation(t: *Tank, delta: f32) void {
    const lo = @max(@as(f32, 0), t.mutation - 0.8);
    const hi = @min(@as(f32, 3), t.mutation + 1.25);
    t.gov_mutation = std.math.clamp(t.gov_mutation + delta, lo, hi);
}

fn nudgeRate(t: *Tank, idx: usize, delta: f32) void {
    if (t.rate[idx] <= 0.02) return;
    const lo = @max(@as(f32, 0.35), t.rate[idx] - 0.6);
    const hi = @min(@as(f32, 2), t.rate[idx] + 0.6);
    t.gov_rate[idx] = std.math.clamp(t.gov_rate[idx] + delta, lo, hi);
}

/// Reads aggregate sensors and nudges environmental pressure. No genome is edited.
pub fn governWindow(t: *Tank) void {
    const births = t.born -| t.gov_born_mark;
    const deaths = t.died -| t.gov_died_mark;
    t.gov_born_mark = t.born;
    t.gov_died_mark = t.died;
    t.gov_turnover = births + deaths;

    if (t.gov_on == 0) {
        t.gov_entropy = t.entropy;
        t.gov_mutation = t.mutation;
        t.gov_rate = t.rate;
        t.gov_evict = 0;
        t.gov_peer = 20;
        t.gov_regime = t.stream.regime;
        setGov(t, "governor off");
        return;
    }

    var diets = [4]u32{ 0, 0, 0, 0 };
    var pop: u32 = 0;
    for (&t.orgs) |*o| {
        if (!o.alive) continue;
        pop += 1;
        diets[@min(o.last_niche, 3)] += 1;
    }
    const full = pop >= 170;
    const sparse = pop < 90;
    const crash = pop < 50 or (t.mean_gain < 0.08 and pop < 140);
    const stagnant = full and t.gov_turnover < 6;
    const hot = t.gov_turnover > 48 or deaths > 36;
    const flipped = t.stream.regime != t.gov_regime;
    t.gov_regime = t.stream.regime;
    if (flipped) t.gov_dampen = 1;
    const damp = t.gov_dampen > 0;
    if (t.gov_dampen > 0) t.gov_dampen -= 1;

    var dom: usize = 0;
    var small: usize = 1;
    var i: usize = 0;
    while (i < 3) : (i += 1) {
        if (diets[i] > diets[dom]) dom = i;
        if (diets[i] < diets[small]) small = i;
    }
    const popf: f32 = @floatFromInt(@max(pop, 1));
    const dom_share: f32 = @as(f32, @floatFromInt(diets[dom])) / popf;
    const small_share: f32 = @as(f32, @floatFromInt(diets[small])) / popf;
    const peer_share: f32 = @as(f32, @floatFromInt(diets[3])) / popf;
    const crowded = dom_share > 0.68 and small_share < 0.08 and pop > 40;

    var why: []const u8 = "coast";
    if (damp) {
        t.gov_evict = @max(t.gov_evict - 0.25, 0);
        why = "regime shift: eviction eased";
    } else if (crash or (sparse and t.mean_gain < 0.15)) {
        t.gov_evict = @max(t.gov_evict - 0.35, 0);
        nudgeEntropy(t, -0.08);
        var n: usize = 0;
        while (n < 3) : (n += 1) {
            if (t.gov_rate[n] < t.rate[n]) nudgeRate(t, n, 0.06);
        }
        why = "starvation: easing tax and opening feed";
    } else if (stagnant) {
        nudgeEntropy(t, 0.06);
        t.gov_evict = @min(t.gov_evict + 0.18, 2.4);
        if (t.speciesCount() < 30) nudgeMutation(t, 0.08);
        why = "stagnation: hold and entropy up";
    } else if (hot) {
        t.gov_evict = @max(t.gov_evict - 0.2, 0);
        nudgeEntropy(t, -0.05);
        why = "turnover high: easing hold";
    } else {
        t.gov_evict = @max(t.gov_evict - 0.1, 0);
        t.gov_entropy = pullToward(t.gov_entropy, t.entropy, 0.04);
        t.gov_mutation = pullToward(t.gov_mutation, t.mutation, 0.04);
        var n: usize = 0;
        while (n < 3) : (n += 1) t.gov_rate[n] = pullToward(t.gov_rate[n], t.rate[n], 0.03);
    }

    if (!damp and !crash and crowded) {
        nudgeRate(t, dom, -0.04);
        nudgeRate(t, small, 0.04);
        if (t.speciesCount() < 30) nudgeMutation(t, 0.05);
        why = if (stagnant) "stagnation: hold up, crowded feed tightened" else "monoculture: shifting feed and mutation";
    }
    setGov(t, why);
    if (!damp and !crash) {
        if (peer_share < 0.04 and t.packets_on > 0.5 and t.gov_peer < 28) t.gov_peer += 2;
        if (peer_share > 0.42 and t.gov_peer > 8) t.gov_peer -= 2;
    }
}

fn upkeepOf(o: *const Organism, entropy: f32) f32 {
    const burn = genome.burnRate(o.ph.burn);
    var u = UPKEEP * burn * @max(entropy, 0.05);
    u *= 1.0 + @as(f32, @floatFromInt(o.glen)) / 140.0;
    u += 0.1 * @as(f32, @floatFromInt(o.ph.npredicts +| o.ph.nfeeds +| o.ph.ngates));
    u += @max(o.credits, 0) * 0.0022 * @max(entropy, 0.05);
    if (o.dormant) u *= 0.2;
    if (o.boost and !o.dormant) u *= 1.65;
    if (o.ph.attn) u += 0.12 * @max(entropy, 0.05);
    return u;
}

fn feedNiche(param: u8, rng: *Rng) u8 {
    return switch (param & 7) {
        0, 4 => 0,
        1, 5 => 1,
        2, 6 => 2,
        3 => 3,
        else => @intCast(rng.int(3)),
    };
}

fn feedAllowsPeer(param: u8) bool {
    return switch (param & 7) {
        3, 4, 5, 6, 7 => true,
        else => false,
    };
}

fn pickMeal(t: *Tank, o: *Organism) u8 {
    if (o.peer_bias > 0 and freshest(t, 255) != null) return 3;
    const fi = organism.chooseIndex(o.feed_ema[0..o.ph.nfeeds], o.ph.nfeeds, &t.rng);
    o.active_feed = fi;
    const param = o.ph.feeds[fi];
    const niche = feedNiche(param, &t.rng);
    const peer_ok = feedAllowsPeer(param) and t.packets_on > 0.5 and freshest(t, if (niche == 3) 255 else niche) != null;
    if (niche == 3) return if (peer_ok) 3 else 0;
    if (peer_ok and t.rng.chance(0.4)) return 3;
    return niche;
}

fn inZone(o: *const Organism, niche: u8) bool {
    const left = @as(f32, @floatFromInt(niche)) / 3.0;
    return o.x >= left and o.x < left + 0.34;
}

fn bandwidth(rate: f32, base: u32) usize {
    if (rate <= 0.02) return 0;
    const v = @as(u32, @intFromFloat(rate * @as(f32, @floatFromInt(base))));
    return if (v == 0) 1 else v;
}

fn shuffle(t: *Tank, items: []u16) void {
    if (items.len < 2) return;
    var i = items.len - 1;
    while (i > 0) : (i -= 1) {
        const j = t.rng.int(i + 1);
        const tmp = items[i];
        items[i] = items[j];
        items[j] = tmp;
    }
}

fn forage(
    t: *Tank,
    idx: usize,
    niche: u8,
    weather_w: []const f32,
    arxiv_w: []const u8,
    data_w: []const [4]f32,
) f32 {
    const o = &t.orgs[idx];
    const prev_pairs = organism.currentPairs();
    if (pairs_on) organism.bindPairs(&pair_store[idx]);
    defer organism.bindPairs(prev_pairs);
    const row = o.predict_ema[niche];
    const pi = if (niche == 1) lawGeneIndex(o) orelse organism.chooseIndex(row[0..o.ph.npredicts], o.ph.npredicts, &t.rng) else organism.chooseIndex(row[0..o.ph.npredicts], o.ph.npredicts, &t.rng);
    o.active_predict = pi;
    const mode = o.ph.predicts[pi];
    const take: usize = if (o.throttle) 4 else stream.CHUNK;
    const scale: f32 = if (o.throttle) 0.55 else 1.0;
    const parse = PARSE[niche] * scale;
    o.credits -= parse;
    const read: organism.Read = switch (niche) {
        0 => organism.readWeather(o, weather_w[0..take], mode),
        1 => organism.readTokens(o, arxiv_w[0..take], mode),
        else => organism.readRows(o, data_w[0..take], mode),
    };
    var gain = read.gain;
    o.attn.last = 0;
    if (o.ph.attn) {
        const ag = organism.attendMeal(o, niche, weather_w[0..take], arxiv_w[0..take], data_w[0..take]);
        const gene_ema = row[pi];
        if (o.attn.ema[niche] > gene_ema or t.rng.chance(0.10)) {
            gain = ag;
            o.attn.last = 1;
        }
    }
    const meal = MEAL[niche] * @max(t.rate[niche], 0.2);
    if (gain > 0) {
        const minted = gain * meal;
        o.credits += minted;
        o.earned += minted;
    } else o.credits += gain * meal * 0.35;
    if (read.treat > 0) {
        o.credits += read.treat;
        o.earned += read.treat;
        if (read.treat > EMIT_COST + 0.8 and o.credits > 18) {
            emitLaw(t, o, niche, read.law);
            o.want_emit = false;
        }
    }
    // A treat, or a head that beat persistence, is a meal the tape may grow from.
    if (read.treat > 0 or (o.attn.last == 1 and gain > 0.12)) {
        o.learned +|= 1;
        elaborate(t, o, niche, read.law);
    }
    o.last_gain = gain;
    o.gain_ema = o.gain_ema * 0.9 + gain * 0.1;
    o.last_niche = niche;
    const fi = @min(o.active_feed, genome.MAX_FEED - 1);
    o.feed_ema[fi] = o.feed_ema[fi] * 0.72 + gain * 0.28;
    o.predict_ema[niche][pi] = o.predict_ema[niche][pi] * 0.7 + read.gain * 0.3;
    return gain;
}

fn foragePeer(
    t: *Tank,
    idx: usize,
    weather_w: []const f32,
    arxiv_w: []const u8,
    data_w: []const [4]f32,
) f32 {
    const o = &t.orgs[idx];
    const pkt = freshest(t, 255) orelse {
        o.credits -= FAIL_COST;
        return 0;
    };
    o.credits -= PEER_PARSE * @max(livedEntropy(t), 0.05);
    var best_score: [genome.MAX_PREDICT]f32 = .{0} ** genome.MAX_PREDICT;
    var si: usize = 0;
    while (si < o.ph.npredicts) : (si += 1) {
        best_score[si] = @max(o.predict_ema[0][si], @max(o.predict_ema[1][si], o.predict_ema[2][si]));
    }
    const pi = organism.chooseIndex(best_score[0..o.ph.npredicts], o.ph.npredicts, &t.rng);
    o.active_predict = pi;
    const reader_mode = o.ph.predicts[pi];
    const speech = pkt.niche == 1 and pkt.said_n > 0;
    const view: organism.PeerView = switch (pkt.niche) {
        0 => organism.scorePeerWeather(o, pkt.hist[0..pkt.hist_n], pkt.pred_mode, weather_w, reader_mode),
        1 => organism.scorePeerTokens(o, pkt.top_token, pkt.said[0..pkt.said_n], arxiv_w, reader_mode),
        else => organism.scorePeerRows(o, pkt.lms, data_w, reader_mode),
    };
    // Weather and rows pay the leftover only. A spoken line pays when the
    // words themselves beat persistence. The speaker's royalty is that part
    // alone. A correction on top of the words pays the listener and no extra royalty.
    const meal = MEAL[@min(pkt.niche, 2)] * 0.8;
    const paid = if (speech)
        (view.publisher > 0 and view.stream > 0)
    else
        (view.resid > 0 and view.stream > 0);
    const gain: f32 = if (!paid)
        @min(view.resid, 0)
    else if (speech)
        view.publisher + @max(view.resid, 0)
    else
        view.resid;
    if (paid) {
        const minted = gain * meal;
        const royalty: f32 = if (speech)
            view.publisher * meal * ROYALTY
        else if (view.publisher > 0)
            minted * ROYALTY
        else
            0;
        o.credits += minted - royalty;
        o.earned += minted - royalty;
        if (royalty > 0) {
            if (findMut(t, pkt.emitter)) |em| {
                em.credits += royalty;
                em.earned += royalty;
            }
        }
        if (speech) {
            addLink(t, o.id, pkt.emitter, 2, pkt.said[0..pkt.said_n]);
            if (view.publisher > 0.35 and t.tick - t.last_speech_log > 80) {
                var letters: [8]u8 = undefined;
                const n = glyphs(pkt.said[0..pkt.said_n], &letters);
                t.log("said {s}", .{letters[0..n]});
                t.last_speech_log = t.tick;
            }
        } else addLink(t, o.id, pkt.emitter, 1, &.{});
    } else if (gain < 0) o.credits += gain * meal * 0.2;
    o.last_gain = gain;
    o.gain_ema = o.gain_ema * 0.9 + gain * 0.1;
    o.last_niche = 3;
    o.noteMeal(3, gain, 0, 0, 0);
    const fi = @min(o.active_feed, genome.MAX_FEED - 1);
    o.feed_ema[fi] = o.feed_ema[fi] * 0.72 + gain * 0.28;
    return gain;
}

fn emit(t: *Tank, o: *Organism) void {
    if (t.packets_on < 0.5 or o.credits < 18) return;
    const niche = @min(o.last_niche, 2);
    if (o.last_niche <= 2 and o.laws[niche].kind != 0) {
        emitLaw(t, o, niche, o.laws[niche]);
        return;
    }
    o.credits -= EMIT_COST * @max(livedEntropy(t), 0.05);
    const slot = allocPacket(t);
    const mode = o.ph.predicts[@min(o.active_predict, o.ph.npredicts -| 1)];
    slot.* = .{
        .alive = true,
        .emitter = o.id,
        .niche = niche,
        .age = 0,
        .pred_mode = mode,
        .top_token = topToken(o),
        .lms = o.lms,
        .x = o.x,
        .y = o.y,
    };
    stampHist(slot, o);
    stampSpeech(slot, o);
}

/// Publish the law that just earned a treat. A later reader is paid only for
/// the leftover, and the royalty moves only when that correction is real.
fn emitLaw(t: *Tank, o: *Organism, niche: u8, law: organism.Law) void {
    if (t.packets_on < 0.5 or o.credits < 18 or law.kind == 0) return;
    o.credits -= EMIT_COST * @max(livedEntropy(t), 0.05);
    const slot = allocPacket(t);
    slot.* = .{
        .alive = true,
        .emitter = o.id,
        .niche = niche,
        .age = 0,
        .pred_mode = lawMode(law, o.ph.predicts[@min(o.active_predict, o.ph.npredicts -| 1)]),
        .top_token = if (law.kind == 2 and law.token < 32) law.token else topToken(o),
        .lms = if (law.kind == 3) .{ law.w0, law.w1, law.w2 } else o.lms,
        .x = o.x,
        .y = o.y,
    };
    stampHist(slot, o);
    stampSpeech(slot, o);
}

fn lawMode(law: organism.Law, fallback: u8) u8 {
    return switch (law.kind) {
        1 => switch (law.lag) {
            4 => 3,
            8 => 4,
            16 => 5,
            else => fallback,
        },
        2 => if (law.token >= 33) 22 else if (law.token >= 32) 14 else 6,
        3 => 7,
        else => fallback,
    };
}

fn stampHist(slot: *Packet, o: *const Organism) void {
    var hist: [16]f32 = .{0} ** 16;
    const n = weatherHist(o, &hist);
    slot.hist = hist;
    slot.hist_n = @intCast(n);
    var k: usize = 0;
    while (k < 8) : (k += 1) {
        if (n == 0) {
            slot.template[k] = 0;
        } else {
            const src = if (n >= 8) n - 8 + k else k % n;
            slot.template[k] = hist[src];
        }
    }
}

fn weatherHist(o: *const Organism, buf: *[16]f32) usize {
    const n: usize = @min(o.seen, 16);
    if (n == 0) return 0;
    var i: usize = 0;
    while (i < n) : (i += 1) {
        const idx = (o.ring_i + 16 - @as(u8, @intCast(n)) + @as(u8, @intCast(i))) % 16;
        buf[i] = o.ring[idx];
    }
    return n;
}

fn hasFeedNiche(o: *const Organism, niche: u8) bool {
    var i: usize = 0;
    while (i < o.ph.nfeeds) : (i += 1) {
        const p = o.ph.feeds[i] & 7;
        if (p == 7 or p == niche or p == niche + 4) return true;
    }
    return false;
}

fn symbolCopies(o: *const Organism) u8 {
    var n: u8 = 0;
    var i: usize = 0;
    while (i < o.ph.npredicts) : (i += 1) {
        const p = o.ph.predicts[i];
        if (p == 6 or p == 14 or p == 22) n += 1;
    }
    return n;
}

fn lawRung(law: organism.Law) u8 {
    if (law.kind != 2) return 0;
    if (law.token >= 33) return 3;
    if (law.token >= 32) return 2;
    return 1;
}

fn provenPredict(o: *const Organism, law: organism.Law) u8 {
    const active = o.ph.predicts[@min(o.active_predict, o.ph.npredicts -| 1)];
    return switch (law.kind) {
        1 => switch (law.lag) {
            4 => 3,
            8 => 4,
            16 => 5,
            else => active,
        },
        2 => 6,
        3 => 7,
        else => active,
    };
}

/// Spend credits to write a codon the body has already used. A tandem copy
/// is allowed: the child can point-mutate it later. Nothing is written once
/// the phenotype cap is full, so the extra bases stay expressed genes.
fn elaborate(t: *Tank, o: *Organism, niche: u8, law: organism.Law) void {
    if (o.elaborations >= 6) return;
    // The first copy is cheap. Later copies wait for many more verified meals,
    // or one life writes the whole cap and the tape stops changing.
    // A language law may write the next symbol rung as soon as that rung beat
    // the simpler one. A unigram law does not stack another unigram.
    const step: u16 = o.elaborations;
    const have = symbolCopies(o);
    const rung = lawRung(law);
    const language_step = law.kind == 2 and rung > have;
    const need: u16 = if (language_step) 4 + @as(u16, have) * 4 else 8 + step * step * 1500;
    if (o.learned < need or o.credits < 26) return;
    const predict = provenPredict(o, law);
    var grew = false;
    const write_predict = switch (law.kind) {
        0 => false,
        2 => language_step,
        else => true,
    };
    if (write_predict and o.ph.npredicts < genome.MAX_PREDICT) {
        const codon = genome.traitCodon(.predict, predict);
        if (genome.insertBeforeStop(&o.genome_buf, &o.glen, codon)) grew = true else if (genome.rewriteSilent(&o.genome_buf, o.glen, codon)) grew = true;
    }
    if (!hasFeedNiche(o, niche) and o.ph.nfeeds < genome.MAX_FEED) {
        const codon = genome.traitCodon(.feed, niche);
        if (genome.insertBeforeStop(&o.genome_buf, &o.glen, codon)) grew = true else if (genome.rewriteSilent(&o.genome_buf, o.glen, codon)) grew = true;
    }
    if (!grew) return;
    o.credits -= 16;
    o.elaborations += 1;
    o.refresh();
    if (t.tick - t.last_spec_log > 80) {
        t.log("elaboration {d} wrote a gene from a verified law", .{o.id});
        t.last_spec_log = t.tick;
    }
}

fn tryDivide(t: *Tank, o: *Organism) void {
    if (t.population() >= CARRY) return;
    if (t.tick - o.birth < 18) return;
    const threshold = genome.divideAt(o.ph.division);
    const seed = threshold * 0.4;
    const tax: f32 = 3.2;
    if (o.credits < threshold or o.credits < seed + tax + 6) return;
    const slot_i = freeIndex(t) orelse return;
    o.credits -= seed + tax;
    var child = std.mem.zeroes(Organism);
    child.alive = true;
    child.genome_buf = o.genome_buf;
    child.glen = o.glen;
    child.ph = o.ph;
    mutateChild(t, &child);
    child.refresh();
    organism.copyCytoplasm(&child, o);
    const slider = @max(if (t.gov_on == 0) t.mutation else t.gov_mutation, 0);
    organism.inheritAttn(&child, &t.rng, slider);
    child.id = t.next_id;
    t.next_id += 1;
    child.parent = o.id;
    child.root = o.root;
    child.generation = o.generation + 1;
    child.birth = t.tick;
    child.credits = seed;
    child.x = std.math.clamp(o.x + (t.rng.unit() - 0.5) * 0.05, 0.03, 0.97);
    child.y = std.math.clamp(o.y + (t.rng.unit() - 0.5) * 0.05, 0.08, 0.92);
    child.last_niche = o.last_niche;
    child.active_feed = 0;
    child.active_predict = 0;
    o.births +|= 1;
    const parent_species = o.species;
    const child_species = child.species;
    const child_id = child.id;
    t.orgs[slot_i] = child;
    if (orgIndex(t, o)) |pi| copyPairSlot(slot_i, pi);
    t.born += 1;
    addLink(t, o.id, child_id, 0, &.{});
    if (child_species != parent_species and countSpecies(t, parent_species) >= 4 and t.tick - t.last_spec_log > 50) {
        t.log("speciation {x} inside lineage {d}", .{ child_species, o.root });
        t.last_spec_log = t.tick;
    }
}

fn mutateChild(t: *Tank, o: *Organism) void {
    const bias = genome.mutationBias(o.ph.division);
    const slider = @max(if (t.gov_on == 0) t.mutation else t.gov_mutation, 0);
    if (slider <= 0.001 or o.glen == 0) return;
    // Duplication first, then point edits, so a new copy can diverge in the same birth.
    if (t.rng.chance(0.34 * slider)) {
        _ = genome.duplicateOneGene(&o.genome_buf, &o.glen, @intCast(t.rng.next()));
    }
    var n: usize = 0;
    while (n < 5) : (n += 1) {
        if (o.glen == 0) break;
        if (t.rng.chance(0.26 * slider * bias)) {
            const at = t.rng.int(o.glen);
            o.genome_buf[at] = @intCast(t.rng.int(4));
        }
    }
    if (t.rng.chance(0.05 * slider) and o.glen >= 12) {
        const room = (genome.MAX_GENOME - @as(usize, o.glen)) / 3;
        if (room >= 1) {
            const span = 3 * (1 + t.rng.int(@min(room, 2)));
            if (span < o.glen and o.glen + span <= genome.MAX_GENOME) {
                const from = t.rng.int(o.glen - span);
                genome.duplicateSpan(&o.genome_buf, &o.glen, from, span, t.rng.int(o.glen));
            }
        }
    }
    if (t.rng.chance(0.06 * slider) and o.glen > 24) {
        genome.deleteCodon(&o.genome_buf, &o.glen, t.rng.int(o.glen - 3));
    }
}

fn swim(t: *Tank, o: *Organism) void {
    const niche = o.last_niche;
    var zx = zoneX(if (niche > 2) 1 else niche);
    var zy: f32 = 0.56;
    if (niche == 3) {
        if (freshest(t, 255)) |pkt| {
            zx = pkt.x;
            zy = pkt.y;
        }
    }
    var pull: f32 = if (o.dormant) 0.01 else 0.018 + 0.012 * genome.burnRate(o.ph.burn);
    if (t.barriers > 0.5) {
        const home_param = o.ph.feeds[0];
        const home = feedNiche(home_param, &t.rng);
        const home_n: u8 = if (home > 2) 0 else home;
        if (niche <= 2 and @abs(zoneX(niche) - zoneX(home_n)) > 0.2) pull *= 0.07;
    }
    const nx = o.x + (zx - o.x) * pull + (t.rng.unit() - 0.5) * 0.007;
    const ny = o.y + (zy - o.y) * pull * 0.65 + (t.rng.unit() - 0.5) * 0.012;
    o.vx = nx - o.x;
    o.vy = ny - o.y;
    o.x = std.math.clamp(nx, 0.025, 0.975);
    o.y = std.math.clamp(ny, 0.07, 0.92);
}

fn zoneX(niche: u8) f32 {
    return switch (niche) {
        0 => 0.17,
        1 => 0.50,
        2 => 0.83,
        else => 0.5,
    };
}

/// Between-run record only. This does not mint credits.
/// A life under 600 ticks is still in its sprint, so it is not eligible.
/// The same species keeps its older life, even when credits/age has fallen.
fn archiveScore(o: *const Organism, age: u32) f32 {
    if (age < RENT_MIN_AGE or o.earned < RENT_MIN_EARNED or o.glen == 0) return 0;
    const rate = o.earned / @as(f32, @floatFromInt(age));
    const recent = std.math.clamp(o.gain_ema, -1.0, 1.0);
    const recent_w: f32 = 0.55 + 0.45 * @max(recent, 0.0);
    const births: f32 = @floatFromInt(@min(o.births, 6));
    const lineage: f32 = 1.0 + 0.35 * births;
    const flips: f32 = @floatFromInt(@min(o.regimes, 12));
    const regime_w: f32 = 1.0 + 0.12 * flips;
    const gate_w: f32 = 1.0 + 0.15 * @as(f32, @floatFromInt(o.ph.ngates));
    var breadth: f32 = if (o.ph.nfeeds >= 2) 1.15 else 1.0;
    var i: usize = 0;
    while (i < o.ph.nfeeds) : (i += 1) {
        const p = o.ph.feeds[i] & 7;
        if (p == 1 or p == 3 or p == 4 or p == 5 or p == 6) {
            breadth += 0.15;
            break;
        }
    }
    return rate * recent_w * lineage * regime_w * gate_w * breadth;
}

fn remember(t: *Tank, o: *const Organism) void {
    const age_u = t.tick -| o.birth;
    if (age_u > std.math.maxInt(u32)) return;
    const age: u32 = @intCast(age_u);
    const score = archiveScore(o, age);
    if (score <= 0) return;

    var same: ?usize = null;
    var i: usize = 0;
    while (i < t.hall_n) : (i += 1) {
        if (t.hall[i].species == o.species) {
            same = i;
            break;
        }
    }

    var dest: usize = 0;
    if (same) |s| {
        const old = &t.hall[s];
        const older = age > old.age;
        const proven = o.births >= old.births and score > old.score;
        if (!older and !proven) return;
        dest = s;
    } else if (t.hall_n < t.hall.len) {
        dest = t.hall_n;
        t.hall_n += 1;
    } else {
        const worst = t.hall_n - 1;
        const old = &t.hall[worst];
        if (!(score > old.score)) return;
        dest = worst;
    }

    const slot = &t.hall[dest];
    slot.used = 1;
    slot.species = o.species;
    slot.score = score;
    slot.earned = o.earned;
    slot.age = age;
    slot.births = o.births;
    slot.generation = o.generation;
    slot.credits = o.credits;
    slot.gain = o.last_gain;
    slot.tick = t.tick;
    slot.id = o.id;
    const n = @min(@as(usize, o.glen), slot.bases.len);
    @memset(slot.bases[0..], 0);
    @memcpy(slot.bases[0..n], o.genome_buf[0..n]);
    slot.glen = @intCast(n);
    if (o.ph.attn and o.attn.ready != 0) {
        attend.exportPrior(&o.attn, &slot.head);
        slot.head_ready = 1;
    } else {
        slot.head_ready = 0;
    }
    t.hall_serial +%= 1;
    sortHall(t);
}

fn sortHall(t: *Tank) void {
    var a: usize = 1;
    while (a < t.hall_n) : (a += 1) {
        const key = t.hall[a];
        var b = a;
        while (b > 0) {
            if (!hallWorse(&t.hall[b - 1], &key)) break;
            t.hall[b] = t.hall[b - 1];
            b -= 1;
        }
        t.hall[b] = key;
    }
}

fn hallWorse(left: *const Champion, right: *const Champion) bool {
    if (left.score < right.score) return true;
    if (left.score > right.score) return false;
    if (left.births < right.births) return true;
    if (left.births > right.births) return false;
    return left.earned < right.earned;
}

/// Drop bodies above the carrying capacity. The selected fish stays.
/// These exits are not rent deaths, so they do not enter the hall.
fn enforceCarry(t: *Tank) void {
    if (t.population() <= CARRY) return;
    var keep: u32 = 0;
    if (t.find(t.selected)) |sel| {
        if (sel.alive) keep = sel.id;
    }
    if (keep == 0) {
        var i: usize = 0;
        while (i < MAX_POP) : (i += 1) {
            if (!t.orgs[i].alive) continue;
            keep = t.orgs[i].id;
            t.selected = keep;
            break;
        }
    }
    var i: usize = 0;
    while (i < MAX_POP) : (i += 1) {
        if (!t.orgs[i].alive or t.orgs[i].id == keep) continue;
        t.orgs[i].alive = false;
        t.died += 1;
    }
    t.deaths_window = 0;
    t.gov_died_mark = t.died;
    t.setNote("one fish, so the tape can be tuned");
}

fn kill(t: *Tank, o: *Organism) void {
    if (!o.alive) return;
    remember(t, o);
    const sp = o.species;
    const n = countSpecies(t, sp);
    const gen = o.generation;
    o.alive = false;
    t.died += 1;
    t.deaths_window += 1;
    if (n == 1 and gen >= 2 and t.tick > 120 and t.tick - t.last_ext_log > 120) {
        t.log("lineage {x} lost", .{sp});
        t.last_ext_log = t.tick;
    }
}

fn countSpecies(t: *const Tank, hash: u32) u32 {
    var n: u32 = 0;
    for (&t.orgs) |*o| {
        if (o.alive and o.species == hash) n += 1;
    }
    return n;
}

fn freeIndex(t: *Tank) ?usize {
    var i: usize = 0;
    while (i < MAX_POP) : (i += 1) if (!t.orgs[i].alive) return i;
    return null;
}

fn findMut(t: *Tank, id: u32) ?*Organism {
    return t.find(id);
}

fn freshest(t: *Tank, niche: u8) ?*Packet {
    var best: ?*Packet = null;
    var best_age: u16 = 999;
    for (&t.packets) |*p| {
        if (!p.alive or p.age > 48) continue;
        if (niche != 255 and p.niche != niche) continue;
        if (p.age < best_age) {
            best = p;
            best_age = p.age;
        }
    }
    return best;
}

fn allocPacket(t: *Tank) *Packet {
    var oldest: *Packet = &t.packets[0];
    for (&t.packets) |*p| {
        if (!p.alive) return p;
        if (p.age >= oldest.age) oldest = p;
    }
    return oldest;
}

fn addLink(t: *Tank, a: u32, b: u32, kind: u8, said: []const u8) void {
    var slot: *Link = &t.links[0];
    for (&t.links) |*link| {
        if (!link.alive) {
            slot = link;
            break;
        }
        if (link.age >= slot.age) slot = link;
    }
    const n = @min(said.len, slot.said.len);
    slot.* = .{ .alive = true, .a = a, .b = b, .kind = kind, .age = 0, .said_n = @intCast(n) };
    if (n > 0) @memcpy(slot.said[0..n], said[0..n]);
}

fn stampSpeech(slot: *Packet, o: *const Organism) void {
    if (slot.niche != 1) return;
    slot.said_n = speak(o, &slot.said);
}

fn heardCount(o: *const Organism) u32 {
    var n: u32 = 0;
    for (o.counts) |c| n += c;
    return n;
}

/// Roll the follow table. A body that has barely listened says nothing.
/// `seed` is the symbol the line ended on. Null starts from the last meal.
fn rollFollow(o: *const Organism, seed: ?u8, said: []u8) u8 {
    if (said.len == 0 or heardCount(o) < 8 or o.seen == 0) return 0;
    var prev: u8 = if (seed) |s| s & 31 else blk: {
        const last = o.ring[(o.ring_i + 15) % 16];
        break :blk if (last >= 0 and last <= 31) @intFromFloat(last) else topToken(o);
    };
    const n: u8 = @intCast(@min(said.len, 8));
    var recent: [8][2]u8 = undefined;
    var rn: usize = 0;
    var i: u8 = 0;
    while (i < n) : (i += 1) {
        const next = o.follow[prev];
        var seen = false;
        var k: usize = 0;
        while (k < rn) : (k += 1) {
            if (recent[k][0] == prev and recent[k][1] == next) seen = true;
        }
        if (seen) break;
        said[i] = next;
        recent[rn] = .{ prev, next };
        rn += 1;
        prev = next;
    }
    return i;
}

fn speak(o: *const Organism, said: *[8]u8) u8 {
    if (o.ph.npredicts == 0) return rollFollow(o, null, said);
    const mode = if (lawGeneIndex(o)) |idx| o.ph.predicts[idx] else o.ph.predicts[languageGene(o)];
    if (tokenRank(mode) == 0) return rollFollow(o, null, said);
    const spoken: u8 = if (o.laws[1].kind == 2 and o.laws[1].token >= 34) 30 else mode;
    return rollGene(o, null, null, spoken, said);
}

fn glyphs(said: []const u8, out: []u8) usize {
    const n = @min(said.len, out.len);
    var i: usize = 0;
    while (i < n) : (i += 1) {
        const s = said[i] & 31;
        out[i] = if (s < 26)
            'a' + s
        else if (s == 26)
            ' '
        else if (s == 27)
            '#'
        else if (s == 28)
            '\''
        else if (s == 29)
            '.'
        else
            '?';
    }
    return n;
}

fn topToken(o: *const Organism) u8 {
    var best: u8 = 0;
    var best_n: u16 = 0;
    var i: u8 = 0;
    while (i < 32) : (i += 1) {
        if (o.counts[i] >= best_n) {
            best_n = o.counts[i];
            best = i;
        }
    }
    return best;
}

pub const Query = struct {
    found: u8 = 0,
    id: u32 = 0,
    heard: u32 = 0,
    said: [48]u8 = .{0} ** 48,
    said_n: u8 = 0,
    memory: [48]u8 = .{0} ** 48,
    memory_n: u8 = 0,
    links: [480]u8 = .{0} ** 480,
    links_n: u16 = 0,
    prompt: [32]u8 = .{0} ** 32,
    prompt_n: u8 = 0,
    hits: u16 = 0,
    lex_hits: u16 = 0,
    held_hits: u16 = 0,
    pair_hits: u16 = 0,
    pair_scored: u16 = 0,
    law_token: u8 = 0,
    scored: u16 = 0,
    paid: u8 = 0,
    gain: f32 = 0,
    treat: f32 = 0,
    credits: f32 = 0,
    grown: u8 = 0,
    mode: u8 = 0,
};

fn foldLine(text: []const u8, out: []u8) usize {
    var n: usize = 0;
    var prev_space = true;
    for (text) |c| {
        if (n >= out.len) break;
        const sym = Stream.foldByte(c) orelse continue;
        if (sym == 26) {
            if (prev_space) continue;
            prev_space = true;
        } else prev_space = false;
        out[n] = sym;
        n += 1;
    }
    return n;
}

fn followHits(o: *const Organism, tokens: []const u8) u16 {
    if (tokens.len < 2) return 0;
    var hits: u16 = 0;
    var i: usize = 1;
    while (i < tokens.len) : (i += 1) {
        if (o.follow[tokens[i - 1] & 31] == (tokens[i] & 31)) hits += 1;
    }
    return hits;
}

fn lexHits(o: *const Organism, tokens: []const u8) u16 {
    if (tokens.len < 2) return 0;
    var hits: u16 = 0;
    var i: usize = 1;
    while (i < tokens.len) : (i += 1) {
        const best = organism.lexBest(o, tokens[i - 1]) orelse continue;
        if (best == (tokens[i] & 31)) hits += 1;
    }
    return hits;
}

fn lexHoldHits(o: *const Organism, tokens: []const u8) u16 {
    if (tokens.len < 2) return 0;
    var hits: u16 = 0;
    var i: usize = 1;
    while (i < tokens.len) : (i += 1) {
        const p = tokens[i - 1] & 31;
        const symbol = tokens[i] & 31;
        var s: usize = 0;
        while (s < 4) : (s += 1) {
            if (o.lex_n[p][s] > 0 and o.lex_s[p][s] == symbol) {
                hits += 1;
                break;
            }
        }
    }
    return hits;
}

fn qLetter(s: u8) u8 {
    const x = s & 31;
    if (x < 26) return 'a' + x;
    if (x == 26) return '~';
    if (x == 27) return '#';
    if (x == 28) return '\'';
    if (x == 29) return '.';
    return '?';
}

/// Next letter that has not already been used after `prev` in this phrase.
fn freshNext(o: *const Organism, prev: u8, avoid: []const [2]u8, min_n: u8) ?u8 {
    const p = prev & 31;
    var best: ?u8 = null;
    var best_n: u8 = 0;
    var i: usize = 0;
    while (i < 4) : (i += 1) {
        const n = o.lex_n[p][i];
        if (n < min_n) continue;
        const s = o.lex_s[p][i];
        var used = false;
        for (avoid) |pair| {
            if (pair[0] == p and pair[1] == s) used = true;
        }
        if (used) continue;
        if (n > best_n) {
            best_n = n;
            best = s;
        }
    }
    return best;
}

/// Walk the four stored next letters. Stop when every continuation would repeat a word already said.
fn rollWords(o: *const Organism, seed: ?u8, said: []u8) u8 {
    if (said.len == 0 or heardCount(o) < 8 or o.seen == 0) return 0;
    var prev: u8 = if (seed) |s| s & 31 else blk: {
        const last = o.ring[(o.ring_i + 15) % 16];
        break :blk if (last >= 0 and last <= 31) @intFromFloat(last) else topToken(o);
    };
    var recent: [24][2]u8 = undefined;
    var rn: usize = 0;
    var i: usize = 0;
    while (i < said.len and i < recent.len) : (i += 1) {
        const next = freshNext(o, prev, recent[0..rn], 2) orelse {
            if (i == 0) {
                if (freshNext(o, prev, recent[0..rn], 1)) |once| {
                    said[i] = once;
                    i += 1;
                }
            }
            break;
        };
        said[i] = next;
        recent[rn] = .{ prev, next };
        rn += 1;
        prev = next;
    }
    return @intCast(i);
}

fn rollGene(o: *const Organism, seed: ?u8, before: ?u8, mode: u8, said: []u8) u8 {
    if (said.len == 0 or heardCount(o) < 8 or o.seen == 0) return 0;
    var prev: u8 = if (seed) |s| s & 31 else blk: {
        const last = o.ring[(o.ring_i + 15) % 16];
        break :blk if (last >= 0 and last <= 31) @intFromFloat(last) else topToken(o);
    };
    var prev2: ?u8 = before;
    if (seed == null and prev2 == null and o.seen >= 2) {
        const older = o.ring[(o.ring_i + 14) % 16];
        if (older >= 0 and older <= 31) prev2 = @intFromFloat(older);
    }
    if (mode == 6) {
        said[0] = organism.nextSymbol(o, prev2, prev, 6);
        return 1;
    }
    const n: u8 = @intCast(@min(said.len, 24));
    var recent: [24][2]u8 = undefined;
    var rn: usize = 0;
    var i: u8 = 0;
    while (i < n) : (i += 1) {
        const next = organism.nextSymbol(o, prev2, prev, mode);
        var seen = false;
        var k: usize = 0;
        while (k < rn) : (k += 1) {
            if (recent[k][0] == prev and recent[k][1] == next) seen = true;
        }
        if (seen) break;
        said[i] = next;
        recent[rn] = .{ prev, next };
        rn += 1;
        prev2 = prev;
        prev = next;
    }
    return i;
}

fn writePromptLinks(o: *const Organism, prompt: []const u8, out: []u8) usize {
    var seen = [_]bool{false} ** 32;
    var i: usize = 0;
    for (prompt) |raw| {
        const p = raw & 31;
        if (seen[p]) continue;
        seen[p] = true;
        if (i + 4 >= out.len) break;
        if (i != 0) {
            out[i] = ' ';
            i += 1;
        }
        out[i] = qLetter(p);
        i += 1;
        out[i] = '>';
        i += 1;
        var order: [4]u8 = .{ 0, 1, 2, 3 };
        var a: usize = 0;
        while (a < 4) : (a += 1) {
            var b: usize = a + 1;
            while (b < 4) : (b += 1) {
                if (o.lex_n[p][order[b]] > o.lex_n[p][order[a]]) {
                    const tmp = order[a];
                    order[a] = order[b];
                    order[b] = tmp;
                }
            }
        }
        var any = false;
        for (order) |slot| {
            const n = o.lex_n[p][slot];
            if (n == 0) continue;
            if (i + 6 >= out.len) break;
            if (any) {
                out[i] = ',';
                i += 1;
            }
            any = true;
            out[i] = qLetter(o.lex_s[p][slot]);
            i += 1;
            const wrote = std.fmt.bufPrint(out[i..], "{d}", .{n}) catch break;
            i += wrote.len;
        }
        if (!any) {
            out[i] = '-';
            i += 1;
        }
    }
    return i;
}

fn tokenRank(mode: u8) u8 {
    return switch (mode) {
        22 => 3,
        14 => 2,
        6 => 1,
        else => 0,
    };
}

/// The language gene with the best record. A tie prefers the token-pair table.
fn languageGene(o: *const Organism) u8 {
    var best: u8 = 0;
    var best_v: f32 = o.predict_ema[1][0];
    var i: u8 = 1;
    while (i < o.ph.npredicts) : (i += 1) {
        const v = o.predict_ema[1][i];
        const rank = tokenRank(o.ph.predicts[i]);
        const best_rank = tokenRank(o.ph.predicts[best]);
        if (v > best_v or (v == best_v and rank > best_rank)) {
            best_v = v;
            best = i;
        }
    }
    return best;
}

/// Index of the symbol gene named by the stored language law.
/// A pair law or a four-letter law eats and speaks only after it beat the simpler law.
fn lawGeneIndex(o: *const Organism) ?u8 {
    const law = o.laws[1];
    if (law.kind != 2) return null;
    const want: u8 = if (law.token >= 33) 22 else if (law.token >= 32) 14 else return null;
    var i: u8 = 0;
    while (i < o.ph.npredicts) : (i += 1) {
        if (o.ph.predicts[i] == want) return i;
    }
    return null;
}

/// Read what `id` would say next. `pay` spends one language parse and mints
/// only when the expressed gene beats persistence on this line. The tape
/// changes only through the existing treat path.
pub fn askBody(t: *Tank, id: u32, text: []const u8, pay: bool) Query {
    var raw: [32]u8 = undefined;
    const pn = foldLine(text, &raw);
    return askSymbols(t, id, raw[0..pn], pay);
}

fn pairStepHits(tokens: []const u8) u16 {
    if (tokens.len < 3) return 0;
    var hits: u16 = 0;
    var i: usize = 2;
    while (i < tokens.len) : (i += 1) {
        const g = organism.pairGuess(tokens[i - 2], tokens[i - 1]) orelse continue;
        if (g == (tokens[i] & 31)) hits += 1;
    }
    return hits;
}

fn askSymbols(t: *Tank, id: u32, raw: []const u8, pay: bool) Query {
    var q = Query{};
    q.id = id;
    const o = t.find(id) orelse return q;
    const prev_pairs = organism.currentPairs();
    if (pairs_on) {
        if (orgIndex(t, o)) |idx| organism.bindPairs(&pair_store[idx]);
    }
    defer organism.bindPairs(prev_pairs);
    q.found = 1;
    q.credits = o.credits;
    q.heard = heardCount(o);
    const pn = @min(raw.len, q.prompt.len);
    q.prompt_n = @intCast(pn);
    if (pn > 0) @memcpy(q.prompt[0..pn], raw[0..pn]);
    const trained = q.heard >= 8 and o.seen > 0;
    if (pn >= 2) q.scored = @intCast(pn - 1);
    if (pn >= 3) q.pair_scored = @intCast(pn - 2);
    q.law_token = if (o.laws[1].kind == 2) o.laws[1].token else 0;
    if (trained and pn >= 2) {
        q.hits = followHits(o, raw[0..pn]);
        q.lex_hits = lexHits(o, raw[0..pn]);
        q.held_hits = lexHoldHits(o, raw[0..pn]);
        q.pair_hits = pairStepHits(raw[0..pn]);
    }
    if (lawGeneIndex(o)) |idx| {
        q.mode = o.ph.predicts[idx];
    } else if (o.ph.npredicts > 0) q.mode = o.ph.predicts[languageGene(o)];
    const seed: ?u8 = if (pn > 0) raw[pn - 1] else null;
    const before: ?u8 = if (pn >= 2) raw[pn - 2] else null;
    var say_mode: u8 = if (q.mode == 6 or q.mode == 14 or q.mode == 22) q.mode else 14;
    if (q.law_token >= 34 and say_mode == 22) say_mode = 30;
    q.said_n = rollGene(o, seed, before, say_mode, &q.said);
    q.memory_n = rollWords(o, seed, &q.memory);
    const ln = writePromptLinks(o, raw[0..pn], &q.links);
    q.links_n = @intCast(ln);
    if (!pay or pn < 2 or o.ph.npredicts == 0) return q;

    const before_elab = o.elaborations;
    const before_glen = o.glen;
    const pi = lawGeneIndex(o) orelse languageGene(o);
    o.active_predict = pi;
    const mode = o.ph.predicts[pi];
    q.mode = mode;
    const read = organism.readTokensFresh(o, raw[0..pn], mode);
    const gain = read.gain;
    o.attn.last = 0;
    if (o.ph.attn) _ = organism.attendMeal(o, 1, &.{}, raw[0..pn], &.{});
    o.credits -= PARSE[1];
    const meal = MEAL[1] * @max(t.rate[1], 0.2);
    if (gain > 0) {
        const minted = gain * meal;
        o.credits += minted;
        o.earned += minted;
    } else o.credits += gain * meal * 0.35;
    if (read.treat > 0) {
        o.credits += read.treat;
        o.earned += read.treat;
        if (read.treat > EMIT_COST + 0.8 and o.credits > 18) {
            emitLaw(t, o, 1, read.law);
            o.want_emit = false;
        }
    }
    if (read.treat > 0 or (o.attn.last == 1 and gain > 0.12)) {
        o.learned +|= 1;
        elaborate(t, o, 1, read.law);
    }
    o.last_gain = gain;
    o.gain_ema = o.gain_ema * 0.9 + gain * 0.1;
    o.last_niche = 1;
    const fi = @min(o.active_feed, genome.MAX_FEED - 1);
    o.feed_ema[fi] = o.feed_ema[fi] * 0.72 + gain * 0.28;
    o.predict_ema[1][pi] = o.predict_ema[1][pi] * 0.7 + read.gain * 0.3;
    q.paid = 1;
    q.gain = gain;
    q.treat = read.treat;
    q.credits = o.credits;
    q.grown = if (o.elaborations > before_elab or o.glen != before_glen) 1 else 0;
    q.law_token = if (o.laws[1].kind == 2) o.laws[1].token else 0;
    const spoken: u8 = if (q.law_token >= 34) 30 else mode;
    q.said_n = rollGene(o, seed, before, spoken, &q.said);
    if (read.treat > 0) t.log("query {d} paid a language treat", .{o.id});
    return q;
}

pub fn writeQuery(buf: []u8, q: Query) usize {
    var w = Writer{ .buf = buf };
    w.app("{\"ok\":true,\"found\":");
    w.fmt("{d}", .{q.found});
    w.app(",\"id\":");
    w.fmt("{d}", .{q.id});
    w.app(",\"heard\":");
    w.fmt("{d}", .{q.heard});
    w.app(",\"said\":");
    var letters: [48]u8 = undefined;
    const sn = glyphs(q.said[0..q.said_n], &letters);
    w.jsonStr(letters[0..sn]);
    w.app(",\"memory\":");
    var mem: [48]u8 = undefined;
    const mn = glyphs(q.memory[0..q.memory_n], &mem);
    w.jsonStr(mem[0..mn]);
    w.app(",\"links\":");
    w.jsonStr(q.links[0..q.links_n]);
    w.app(",\"prompt\":");
    var shown: [32]u8 = undefined;
    const pn = glyphs(q.prompt[0..q.prompt_n], &shown);
    w.jsonStr(shown[0..pn]);
    w.app(",\"prompt_n\":");
    w.fmt("{d}", .{q.prompt_n});
    w.app(",\"hits\":");
    w.fmt("{d}", .{q.hits});
    w.app(",\"lex\":");
    w.fmt("{d}", .{q.lex_hits});
    w.app(",\"held\":");
    w.fmt("{d}", .{q.held_hits});
    w.app(",\"pair\":");
    w.fmt("{d}", .{q.pair_hits});
    w.app(",\"pair_n\":");
    w.fmt("{d}", .{q.pair_scored});
    w.app(",\"law\":");
    w.fmt("{d}", .{q.law_token});
    w.app(",\"scored\":");
    w.fmt("{d}", .{q.scored});
    w.app(",\"paid\":");
    w.fmt("{d}", .{q.paid});
    w.app(",\"gain\":");
    w.num(q.gain);
    w.app(",\"treat\":");
    w.num(q.treat);
    w.app(",\"credits\":");
    w.num(q.credits);
    w.app(",\"grown\":");
    w.fmt("{d}", .{q.grown});
    w.app(",\"mode\":");
    w.fmt("{d}", .{q.mode});
    w.app("}");
    return w.i;
}

fn letterRank(o: *const Organism) u8 {
    var rank: u8 = 0;
    var i: u8 = 0;
    while (i < o.ph.npredicts) : (i += 1) {
        const r = tokenRank(o.ph.predicts[i]);
        if (r > rank) rank = r;
    }
    return rank;
}

fn pushHeard(ids: []u32, vals: []u32, kept: *usize, id: u32, value: u32) void {
    if (kept.* < ids.len) {
        ids[kept.*] = id;
        vals[kept.*] = value;
        kept.* += 1;
        return;
    }
    var weak: usize = 0;
    var i: usize = 1;
    while (i < ids.len) : (i += 1) {
        if (vals[i] < vals[weak]) weak = i;
    }
    if (value > vals[weak]) {
        ids[weak] = id;
        vals[weak] = value;
    }
}

/// Batch read. `ask` is free. `score` and `refine` charge a parse only for
/// bodies that express a symbol, pair, or symbol-mix gene. Refine reads the
/// book at `at` instead of the typed line. At most eight bodies.
pub fn writeLang(t: *Tank, op: []const u8, text: []const u8, n_req: u8, at: u32, buf: []u8) usize {
    const pay = std.mem.eql(u8, op, "score") or std.mem.eql(u8, op, "refine");
    var cap: usize = if (n_req == 0) 4 else n_req;
    if (cap > 8) cap = 8;
    var window: [24]u8 = undefined;
    var wn: usize = 0;
    if (text.len > 0 and !std.mem.eql(u8, op, "refine")) {
        wn = foldLine(text, &window);
    } else if (t.lang_n > 0) {
        wn = @min(window.len, @as(usize, t.lang_n));
        var i: usize = 0;
        while (i < wn) : (i += 1) {
            window[i] = t.lang[(@as(usize, at) + i) % @as(usize, t.lang_n)];
        }
    }
    var listeners: u32 = 0;
    var speakers: u32 = 0;
    var symbol: u32 = 0;
    var pair: u32 = 0;
    var mix: u32 = 0;
    var pop: u32 = 0;
    var ids: [8]u32 = .{0} ** 8;
    var vals: [8]u32 = .{0} ** 8;
    var kept: usize = 0;
    for (&t.orgs) |*o| {
        if (!o.alive) continue;
        pop += 1;
        const heard = heardCount(o);
        if (heard > 0) listeners += 1;
        if (heard >= 8 and o.seen > 0) speakers += 1;
        var g: u8 = 0;
        while (g < o.ph.npredicts) : (g += 1) {
            switch (o.ph.predicts[g]) {
                6 => symbol += 1,
                14 => pair += 1,
                22 => mix += 1,
                else => {},
            }
        }
        if (pay and letterRank(o) == 0) continue;
        pushHeard(ids[0..cap], vals[0..cap], &kept, o.id, heard);
    }
    var w = Writer{ .buf = buf };
    w.app("{\"ok\":true,\"op\":");
    w.jsonStr(op);
    w.app(",\"pop\":");
    w.fmt("{d}", .{pop});
    w.app(",\"listeners\":");
    w.fmt("{d}", .{listeners});
    w.app(",\"speakers\":");
    w.fmt("{d}", .{speakers});
    w.app(",\"symbol\":");
    w.fmt("{d}", .{symbol});
    w.app(",\"pair\":");
    w.fmt("{d}", .{pair});
    w.app(",\"mix\":");
    w.fmt("{d}", .{mix});
    w.app(",\"book\":");
    var book: [24]u8 = undefined;
    const bn = glyphs(window[0..wn], &book);
    w.jsonStr(book[0..bn]);
    w.app(",\"bodies\":[");
    var b: usize = 0;
    while (b < kept) : (b += 1) {
        if (b != 0) w.app(",");
        const q = askSymbols(t, ids[b], window[0..wn], pay);
        var one: [2048]u8 = undefined;
        const n = writeQuery(&one, q);
        w.app(one[0..n]);
    }
    w.app("]}");
    return w.i;
}

fn loadLanguage(t: *Tank) void {
    const file = std.fs.cwd().openFile("feeds/language.txt", .{}) catch return;
    defer file.close();
    var buf: [4096]u8 = undefined;
    var prev_space = true;
    var skip_line = false;
    var seen_byte = false;
    while (t.lang_n < LANG_CAP) {
        const n = file.read(&buf) catch return;
        if (n == 0) break;
        var i: usize = 0;
        while (i < n and t.lang_n < LANG_CAP) : (i += 1) {
            const c = buf[i];
            if (!seen_byte) {
                seen_byte = true;
                if (c == '#') skip_line = true;
            }
            if (skip_line) {
                if (c == '\n') skip_line = false;
                continue;
            }
            const sym = Stream.foldByte(c) orelse continue;
            if (sym == 26) {
                if (prev_space) continue;
                prev_space = true;
            } else prev_space = false;
            t.lang[t.lang_n] = sym;
            t.lang_n += 1;
        }
    }
}

fn loadCsv(t: *Tank) void {
    const file = std.fs.cwd().openFile("feeds/linear.csv", .{}) catch return;
    defer file.close();
    var buf: [6000]u8 = undefined;
    const n = file.readAll(&buf) catch return;
    var line_start: usize = 0;
    var i: usize = 0;
    while (i <= n and t.live_rows_n < MAX_LIVE_ROWS) : (i += 1) {
        if (i == n or buf[i] == '\n') {
            const line = buf[line_start..i];
            if (parseRow(line)) |row| {
                t.live_rows[t.live_rows_n] = row;
                t.live_rows_n += 1;
            }
            line_start = i + 1;
        }
    }
}

fn parseRow(line: []const u8) ?[4]f32 {
    var vals: [4]f32 = undefined;
    var n: usize = 0;
    var p: usize = 0;
    while (p < line.len and n < 4) {
        while (p < line.len and (line[p] == ' ' or line[p] == ',' or line[p] == '\r' or line[p] == '\t')) p += 1;
        if (p >= line.len) break;
        if (line[p] == '#') return null;
        const start = p;
        while (p < line.len and line[p] != ',' and line[p] != ' ' and line[p] != '\r' and line[p] != '\t') p += 1;
        const v = std.fmt.parseFloat(f32, line[start..p]) catch return null;
        vals[n] = v;
        n += 1;
    }
    if (n < 4) return null;
    return vals;
}

const SpAgg = struct {
    hash: u32,
    n: u16,
    hue: u16,
    feed: u8,
    pred: u8,
    credits: f32,
};

fn writeSpecies(w: *Writer, t: *const Tank) void {
    var ag: [10]SpAgg = undefined;
    var n: usize = 0;
    for (&t.orgs) |*o| {
        if (!o.alive) continue;
        var found = false;
        var k: usize = 0;
        while (k < n) : (k += 1) {
            if (ag[k].hash == o.species) {
                ag[k].n += 1;
                ag[k].credits += o.credits;
                found = true;
                break;
            }
        }
        if (!found and n < ag.len) {
            ag[n] = .{
                .hash = o.species,
                .n = 1,
                .hue = @intCast((o.root *% 47) % 360),
                .feed = o.last_niche,
                .pred = o.ph.predicts[@min(o.active_predict, o.ph.npredicts - 1)],
                .credits = o.credits,
            };
            n += 1;
        }
    }
    // Insertion sort by count.
    var a: usize = 1;
    while (a < n) : (a += 1) {
        const key = ag[a];
        var b = a;
        while (b > 0 and ag[b - 1].n < key.n) : (b -= 1) ag[b] = ag[b - 1];
        ag[b] = key;
    }
    var i: usize = 0;
    while (i < n) : (i += 1) {
        if (i != 0) w.app(",");
        w.fmt("{{\"hash\":{d},\"n\":{d},\"hue\":{d},\"feed\":{d},\"pred\":{d},\"credits\":", .{
            ag[i].hash, ag[i].n, ag[i].hue, ag[i].feed, ag[i].pred,
        });
        w.num(ag[i].credits / @as(f32, @floatFromInt(ag[i].n)));
        w.app("}");
    }
}

fn writeHall(w: *Writer, t: *const Tank) void {
    var i: usize = 0;
    while (i < t.hall_n) : (i += 1) {
        const c = &t.hall[i];
        if (i != 0) w.app(",");
        const ph = genome.decode(c.bases[0..c.glen]);
        w.app("{\"species\":");
        w.fmt("{d}", .{c.species});
        w.app(",\"score\":");
        w.num(c.score);
        w.app(",\"earned\":");
        w.num(c.earned);
        w.app(",\"age\":");
        w.fmt("{d}", .{c.age});
        w.app(",\"births\":");
        w.fmt("{d}", .{c.births});
        w.app(",\"generation\":");
        w.fmt("{d}", .{c.generation});
        w.app(",\"feeds\":[");
        var k: usize = 0;
        while (k < ph.nfeeds) : (k += 1) {
            if (k != 0) w.app(",");
            w.fmt("{d}", .{ph.feeds[k]});
        }
        w.app("],\"predicts\":[");
        k = 0;
        while (k < ph.npredicts) : (k += 1) {
            if (k != 0) w.app(",");
            w.fmt("{d}", .{ph.predicts[k]});
        }
        w.app("]}");
    }
}

fn writeFocus(w: *Writer, t: *const Tank, o: *const Organism) void {
    w.app("{\"id\":");
    w.fmt("{d}", .{o.id});
    w.app(",\"gen\":");
    w.fmt("{d}", .{o.generation});
    w.app(",\"age\":");
    w.fmt("{d}", .{t.tick - o.birth});
    w.app(",\"parent\":");
    w.fmt("{d}", .{o.parent});
    w.app(",\"root\":");
    w.fmt("{d}", .{o.root});
    w.app(",\"credits\":");
    w.num(o.credits);
    w.app(",\"earned\":");
    w.num(o.earned);
    w.app(",\"births\":");
    w.fmt("{d}", .{o.births});
    w.app(",\"species\":");
    w.fmt("{d}", .{o.species});
    w.app(",\"dormant\":");
    w.fmt("{d}", .{@as(u8, if (o.dormant) 1 else 0)});
    w.app(",\"burn\":");
    w.num(genome.burnRate(o.ph.burn));
    w.app(",\"waterline\":");
    w.num(genome.waterline(o.ph.dormancy));
    w.app(",\"divide\":");
    w.num(genome.divideAt(o.ph.division));
    w.app(",\"gain\":");
    w.num(o.last_gain);
    w.app(",\"feeds\":[");
    var i: usize = 0;
    while (i < o.ph.nfeeds) : (i += 1) {
        if (i != 0) w.app(",");
        w.fmt("{d}", .{o.ph.feeds[i]});
    }
    w.app("],\"predicts\":[");
    i = 0;
    while (i < o.ph.npredicts) : (i += 1) {
        if (i != 0) w.app(",");
        w.fmt("{d}", .{o.ph.predicts[i]});
    }
    w.app("],\"active_predict\":");
    w.fmt("{d}", .{o.active_predict});
    w.app(",\"gates\":[");
    i = 0;
    while (i < o.ph.ngates) : (i += 1) {
        if (i != 0) w.app(",");
        w.fmt("{d}", .{o.ph.gates[i]});
    }
    w.app("],\"genome\":\"");
    i = 0;
    const bases = o.bases();
    while (i < bases.len) : (i += 1) w.fmt("{d}", .{bases[i]});
    w.app("\",\"coding\":[");
    i = 0;
    while (i < o.ph.ncoding) : (i += 1) {
        if (i != 0) w.app(",");
        w.fmt("[{d},{d}]", .{ o.ph.coding[i][0], o.ph.coding[i][1] });
    }
    w.app("],\"meals\":[");
    i = 0;
    while (i < o.nmeals) : (i += 1) {
        if (i != 0) w.app(",");
        w.app("[");
        w.fmt("{d},", .{o.meals[i].niche});
        w.num(o.meals[i].gain);
        w.app(",");
        w.num(o.meals[i].treat);
        w.fmt(",{d},{d}]", .{ o.meals[i].law, o.meals[i].detail });
    }
    w.app("],\"attn\":");
    w.fmt("{d}", .{@as(u8, if (o.ph.attn) 1 else 0)});
    w.app(",\"attn_last\":");
    w.fmt("{d}", .{o.attn.last});
    w.app(",\"attn_ema\":");
    w.num(o.attn.ema[@min(o.last_niche, 2)]);
    w.app(",\"uses\":");
    w.fmt("{d}", .{o.uses});
    w.app(",\"learned\":");
    w.fmt("{d}", .{o.learned});
    w.app(",\"grown\":");
    w.fmt("{d}", .{o.elaborations});
    w.app(",\"treats\":");
    w.num(o.treats);
    w.app(",\"laws\":[");
    i = 0;
    while (i < 3) : (i += 1) {
        if (i != 0) w.app(",");
        w.app("[");
        w.fmt("{d},{d},", .{ o.laws[i].kind, o.laws[i].detail() });
        w.num(o.laws[i].gain);
        w.app("]");
    }
    w.app("],\"heard\":");
    w.fmt("{d}", .{heardCount(o)});
    w.app(",\"voice\":");
    var said: [8]u8 = undefined;
    var letters: [8]u8 = undefined;
    const sn = speak(o, &said);
    const gn = glyphs(said[0..sn], &letters);
    w.jsonStr(letters[0..gn]);
    w.app("}");
}

const Writer = struct {
    buf: []u8,
    i: usize = 0,

    fn app(self: *Writer, s: []const u8) void {
        if (self.i + s.len > self.buf.len) return;
        @memcpy(self.buf[self.i..][0..s.len], s);
        self.i += s.len;
    }

    fn fmt(self: *Writer, comptime f: []const u8, args: anytype) void {
        var tmp: [192]u8 = undefined;
        const s = std.fmt.bufPrint(&tmp, f, args) catch return;
        self.app(s);
    }

    fn num(self: *Writer, v: f32) void {
        if (!std.math.isFinite(v)) {
            self.app("0");
            return;
        }
        self.fmt("{d:.3}", .{v});
    }

    fn jsonStr(self: *Writer, s: []const u8) void {
        self.app("\"");
        for (s) |c| {
            if (c == '"' or c == '\\') self.app(" ") else if (c >= 32 and c < 127) {
                self.app(&.{c});
            }
        }
        self.app("\"");
    }
};

fn writeDiet(o: *Organism, feed: u8, predict: u8) void {
    o.glen = 0;
    genome.appendBase(&o.genome_buf, &o.glen, 1);
    genome.appendCodon(&o.genome_buf, &o.glen, 4);
    genome.appendCodon(&o.genome_buf, &o.glen, genome.traitCodon(.feed, feed));
    genome.appendCodon(&o.genome_buf, &o.glen, genome.traitCodon(.predict, predict));
    genome.appendCodon(&o.genome_buf, &o.glen, 0);
    o.refresh();
}

test "the language tape is english and not one repeated symbol" {
    var tank = Tank.init(1);
    try std.testing.expect(tank.lang_n > 1000);
    var w: [8]u8 = undefined;
    tank.stream.playText(tank.lang[0..tank.lang_n], &w);
    var distinct = [_]bool{false} ** 32;
    var kinds: u8 = 0;
    for (w) |tok| {
        if (!distinct[tok]) {
            distinct[tok] = true;
            kinds += 1;
        }
    }
    try std.testing.expect(kinds >= 3);
    var again: [8]u8 = undefined;
    tank.stream.playText(tank.lang[0..tank.lang_n], &again);
    try std.testing.expect(w[0] != again[0] or w[1] != again[1]);
}

test "a body speaks the letter that followed" {
    var o = std.mem.zeroes(Organism);
    o.seen = 4;
    o.ring_i = 1;
    o.ring[0] = 19;
    o.counts[19] = 8;
    o.follow[19] = 7;
    o.follow[7] = 4;
    o.follow[4] = 26;
    var said: [8]u8 = undefined;
    const n = speak(&o, &said);
    try std.testing.expectEqual(@as(u8, 5), n);
    try std.testing.expectEqual(@as(u8, 7), said[0]);
    try std.testing.expectEqual(@as(u8, 4), said[1]);
    try std.testing.expectEqual(@as(u8, 26), said[2]);
    var quiet = std.mem.zeroes(Organism);
    try std.testing.expectEqual(@as(u8, 0), speak(&quiet, &said));
}

fn writeSymbolPair(o: *Organism) void {
    o.glen = 0;
    genome.appendBase(&o.genome_buf, &o.glen, 1);
    genome.appendCodon(&o.genome_buf, &o.glen, 4);
    genome.appendCodon(&o.genome_buf, &o.glen, genome.traitCodon(.feed, 1));
    genome.appendCodon(&o.genome_buf, &o.glen, genome.traitCodon(.predict, 6));
    genome.appendCodon(&o.genome_buf, &o.glen, genome.traitCodon(.predict, 6));
    genome.appendCodon(&o.genome_buf, &o.glen, 0);
    o.refresh();
}

fn writeSymbolTriple(o: *Organism) void {
    o.glen = 0;
    genome.appendBase(&o.genome_buf, &o.glen, 1);
    genome.appendCodon(&o.genome_buf, &o.glen, 4);
    genome.appendCodon(&o.genome_buf, &o.glen, genome.traitCodon(.feed, 1));
    genome.appendCodon(&o.genome_buf, &o.glen, genome.traitCodon(.predict, 6));
    genome.appendCodon(&o.genome_buf, &o.glen, genome.traitCodon(.predict, 6));
    genome.appendCodon(&o.genome_buf, &o.glen, genome.traitCodon(.predict, 6));
    genome.appendCodon(&o.genome_buf, &o.glen, 0);
    o.refresh();
}

test "stored next letters walk once and then stop" {
    var o = std.mem.zeroes(Organism);
    o.seen = 4;
    o.counts[26] = 8;
    o.lex_s[26] = .{ 19, 0, 0, 0 };
    o.lex_n[26] = .{ 9, 3, 0, 0 };
    o.lex_s[19] = .{ 7, 0, 0, 0 };
    o.lex_n[19] = .{ 8, 0, 0, 0 };
    o.lex_s[7] = .{ 4, 0, 0, 0 };
    o.lex_n[7] = .{ 8, 0, 0, 0 };
    o.lex_s[4] = .{ 26, 0, 0, 0 };
    o.lex_n[4] = .{ 8, 0, 0, 0 };
    o.lex_s[24] = .{ 4, 14, 0, 0 };
    o.lex_n[24] = .{ 3, 9, 0, 0 };
    var said: [48]u8 = undefined;
    const n = rollWords(&o, 26, &said);
    try std.testing.expectEqual(@as(u8, 5), n);
    try std.testing.expectEqual(@as(u8, 19), said[0]);
    try std.testing.expectEqual(@as(u8, 7), said[1]);
    try std.testing.expectEqual(@as(u8, 4), said[2]);
    try std.testing.expectEqual(@as(u8, 26), said[3]);
    try std.testing.expectEqual(@as(u8, 0), said[4]);
    var links: [64]u8 = undefined;
    const ln = writePromptLinks(&o, &.{ 7, 24 }, &links);
    try std.testing.expect(std.mem.indexOf(u8, links[0..ln], "h>e8") != null);
    try std.testing.expect(std.mem.indexOf(u8, links[0..ln], "y>o9,e3") != null);
    const weak = [_]u8{ 24, 4 };
    try std.testing.expectEqual(@as(u16, 0), lexHits(&o, &weak));
    try std.testing.expectEqual(@as(u16, 1), lexHoldHits(&o, &weak));
    var once_body = std.mem.zeroes(Organism);
    once_body.seen = 1;
    once_body.counts[26] = 8;
    once_body.lex_s[26] = .{ 19, 18, 0, 0 };
    once_body.lex_n[26] = .{ 1, 1, 0, 0 };
    var once: [48]u8 = undefined;
    try std.testing.expectEqual(@as(u8, 1), rollWords(&once_body, 26, &once));
    try std.testing.expectEqual(@as(u8, 19), once[0]);
}

test "a question reads the follow table and does not mint" {
    var tank = Tank.init(1);
    for (&tank.orgs) |*body| body.alive = false;
    tank.orgs[0] = std.mem.zeroes(Organism);
    var o = &tank.orgs[0];
    o.alive = true;
    o.id = 7;
    o.credits = 40;
    o.seen = 4;
    o.counts[19] = 8;
    o.follow[19] = 7;
    o.follow[7] = 4;
    const q = askBody(&tank, 7, "th", false);
    try std.testing.expectEqual(@as(u8, 1), q.found);
    try std.testing.expectEqual(@as(u8, 0), q.paid);
    try std.testing.expectEqual(@as(u16, 1), q.hits);
    try std.testing.expectEqual(@as(u16, 1), q.scored);
    try std.testing.expectEqual(@as(u8, 4), q.said[0]);
    try std.testing.expectEqual(@as(f32, 40), o.credits);
    try std.testing.expectEqual(@as(u8, 7), o.follow[19]);
    var mute = std.mem.zeroes(Organism);
    mute.alive = true;
    mute.id = 8;
    mute.follow[0] = 0;
    tank.orgs[1] = mute;
    const quiet = askBody(&tank, 8, "aa", false);
    try std.testing.expectEqual(@as(u8, 0), quiet.said_n);
    try std.testing.expectEqual(@as(u16, 0), quiet.hits);
    try std.testing.expectEqual(@as(u16, 1), quiet.scored);
}

test "scoring a known line pays rent and does not edit the tape" {
    var tank = Tank.init(3);
    for (&tank.orgs) |*body| body.alive = false;
    tank.orgs[0] = std.mem.zeroes(Organism);
    var o = &tank.orgs[0];
    o.alive = true;
    o.id = 4;
    o.credits = 40;
    o.seen = 4;
    o.counts[19] = 8;
    o.follow[19] = 7;
    o.follow[7] = 4;
    o.follow[4] = 26;
    writeSymbolPair(o);
    try std.testing.expectEqual(@as(u8, 14), o.ph.predicts[1]);
    const glen = o.glen;
    const q = askBody(&tank, 4, "the ", true);
    try std.testing.expectEqual(@as(u8, 1), q.paid);
    try std.testing.expectEqual(@as(u8, 14), q.mode);
    try std.testing.expect(q.gain > 0.5);
    try std.testing.expect(o.credits > 45);
    try std.testing.expectEqual(@as(u8, 0), q.grown);
    try std.testing.expectEqual(glen, o.glen);
    try std.testing.expectEqual(@as(u8, 0), o.elaborations);
}

test "a probe scores a symbol mixer and leaves a linear body alone" {
    var tank = Tank.init(11);
    for (&tank.orgs) |*body| body.alive = false;
    tank.orgs[0] = std.mem.zeroes(Organism);
    var linear = &tank.orgs[0];
    linear.alive = true;
    linear.id = 3;
    linear.credits = 40;
    writeDiet(linear, 2, 7);
    var quiet: [2000]u8 = undefined;
    const qn = writeLang(&tank, "score", "the", 4, 0, &quiet);
    try std.testing.expect(std.mem.indexOf(u8, quiet[0..qn], "\"bodies\":[]") != null);
    try std.testing.expectEqual(@as(f32, 40), linear.credits);

    tank.orgs[1] = std.mem.zeroes(Organism);
    var o = &tank.orgs[1];
    o.alive = true;
    o.id = 9;
    o.credits = 40;
    o.seen = 4;
    o.counts[19] = 8;
    writeSymbolTriple(o);
    try std.testing.expectEqual(@as(u8, 22), o.ph.predicts[2]);
    var i: usize = 0;
    while (i < 12) : (i += 1) organism.noteLex(o, 19, 7);
    o.follow[19] = 14;
    const glen = o.glen;
    var buf: [4000]u8 = undefined;
    const n = writeLang(&tank, "score", "th", 4, 0, &buf);
    try std.testing.expect(std.mem.indexOf(u8, buf[0..n], "\"mode\":22") != null);
    try std.testing.expect(std.mem.indexOf(u8, buf[0..n], "\"paid\":1") != null);
    try std.testing.expect(o.credits > 45);
    try std.testing.expectEqual(glen, o.glen);
    try std.testing.expectEqual(@as(u8, 0), o.elaborations);
    try std.testing.expectEqual(@as(f32, 40), linear.credits);
}

test "a repeated letter the table misses costs rent" {
    var tank = Tank.init(5);
    for (&tank.orgs) |*body| body.alive = false;
    tank.orgs[0] = std.mem.zeroes(Organism);
    var o = &tank.orgs[0];
    o.alive = true;
    o.id = 5;
    o.credits = 40;
    o.seen = 4;
    o.counts[0] = 8;
    o.follow[0] = 1;
    writeSymbolPair(o);
    const q = askBody(&tank, 5, "aaa", true);
    try std.testing.expectEqual(@as(u8, 1), q.paid);
    try std.testing.expect(q.gain < 0);
    try std.testing.expect(o.credits < 40);
    try std.testing.expectEqual(@as(u8, 0), o.elaborations);
}

test "a verified lexicon law speaks even when the old letter gene has the better record" {
    var tank = Tank.init(1);
    var o = &tank.orgs[0];
    writeSymbolTriple(o);
    o.alive = true;
    o.id = 3;
    o.seen = 8;
    o.counts[26] = 8;
    o.predict_ema[1][0] = 0.9;
    o.laws[1] = .{ .kind = 2, .token = 33, .gain = 0.4 };
    o.lex_s[26] = .{ 19, 0, 0, 0 };
    o.lex_n[26] = .{ 6, 0, 0, 0 };
    o.lex_s[19] = .{ 7, 0, 0, 0 };
    o.lex_n[19] = .{ 6, 0, 0, 0 };
    o.lex_s[7] = .{ 4, 0, 0, 0 };
    o.lex_n[7] = .{ 6, 0, 0, 0 };
    const q = askBody(&tank, 3, "a ", false);
    try std.testing.expectEqual(@as(u8, 22), q.mode);
    try std.testing.expect(q.said_n >= 3);
    try std.testing.expectEqual(@as(u8, 19), q.said[0]);
    try std.testing.expectEqual(@as(u8, 7), q.said[1]);
    try std.testing.expectEqual(@as(u8, 4), q.said[2]);
}

test "a verified pair law writes the next symbol gene and a unigram law does not" {
    var tank = Tank.init(1);
    var o = &tank.orgs[0];
    writeDiet(o, 1, 6);
    o.credits = 80;
    o.learned = 8;
    o.alive = true;
    o.id = 1;
    const before = o.ph.npredicts;
    elaborate(&tank, o, 1, .{ .kind = 0 });
    try std.testing.expectEqual(before, o.ph.npredicts);
    elaborate(&tank, o, 1, .{ .kind = 2, .token = 7, .gain = 0.4 });
    try std.testing.expectEqual(before, o.ph.npredicts);
    elaborate(&tank, o, 1, .{ .kind = 2, .token = 32, .gain = 0.5 });
    try std.testing.expectEqual(@as(u8, 14), o.ph.predicts[1]);
    o.learned = 16;
    o.credits = 80;
    elaborate(&tank, o, 1, .{ .kind = 2, .token = 33, .gain = 0.6 });
    try std.testing.expectEqual(@as(u8, 22), o.ph.predicts[2]);
    const capped = o.ph.npredicts;
    o.learned = 40;
    o.credits = 80;
    elaborate(&tank, o, 1, .{ .kind = 2, .token = 34, .gain = 0.8 });
    try std.testing.expectEqual(capped, o.ph.npredicts);
}

test "a verified two-letter law speaks that pair" {
    var tank = Tank.init(1);
    var o = &tank.orgs[0];
    writeSymbolTriple(o);
    o.alive = true;
    o.id = 7;
    o.seen = 8;
    o.counts[26] = 8;
    o.laws[1] = .{ .kind = 2, .token = 34, .gain = 0.5 };
    o.lex_s[7] = .{ 14, 0, 0, 0 };
    o.lex_n[7] = .{ 9, 0, 0, 0 };
    var mem = organism.PairMem{};
    mem.next[19][7] = 4;
    mem.n[19][7] = 6;
    organism.bindPairs(&mem);
    defer organism.bindPairs(null);
    const q = askBody(&tank, 7, "th", false);
    try std.testing.expectEqual(@as(u8, 22), q.mode);
    try std.testing.expectEqual(@as(u8, 34), q.law_token);
    try std.testing.expect(q.said_n >= 1);
    try std.testing.expectEqual(@as(u8, 4), q.said[0]);
}

test "verified dataset use pays a treat and writes a linear gene" {
    var tank = Tank.init(9);
    for (&tank.orgs) |*body| body.alive = false;
    var o = &tank.orgs[0];
    o.alive = true;
    o.credits = 400;
    o.birth = 0;
    o.id = 1;
    o.root = 1;
    writeDiet(o, 2, 0);
    try std.testing.expectEqual(@as(u8, 1), o.ph.npredicts);
    try std.testing.expectEqual(@as(u8, 0), o.ph.predicts[0]);
    var n: usize = 0;
    while (n < 24) : (n += 1) tank.step();
    try std.testing.expect(tank.orgs[0].treats > 0.5);
    try std.testing.expect(tank.orgs[0].elaborations >= 1);
    var found = false;
    var p: usize = 0;
    while (p < tank.orgs[0].ph.npredicts) : (p += 1) {
        if (tank.orgs[0].ph.predicts[p] == 7) found = true;
    }
    try std.testing.expect(found);
}

test "a tape that already has the proven gene still grows a copy" {
    var tank = Tank.init(9);
    for (&tank.orgs) |*body| body.alive = false;
    var o = &tank.orgs[0];
    o.alive = true;
    o.credits = 400;
    o.birth = 0;
    o.id = 1;
    o.root = 1;
    writeDiet(o, 2, 7);
    try std.testing.expectEqual(@as(u8, 1), o.ph.npredicts);
    try std.testing.expectEqual(@as(u8, 7), o.ph.predicts[0]);
    var n: usize = 0;
    while (n < 40) : (n += 1) tank.step();
    try std.testing.expect(tank.orgs[0].elaborations >= 1);
    try std.testing.expect(tank.orgs[0].ph.npredicts >= 2);
}

test "one body eats and stays the only fish" {
    var tank = Tank.init(42);
    try std.testing.expectEqual(@as(u32, 1), tank.population());
    const id = tank.orgs[0].id;
    var n: usize = 0;
    while (n < 400) : (n += 1) tank.step();
    try std.testing.expectEqual(@as(u32, 1), tank.population());
    try std.testing.expect(tank.find(id) != null);
    try std.testing.expectEqual(@as(u32, 0), tank.born);
}

test "carrying capacity keeps the selected body and does not divide" {
    var tank = Tank.init(3);
    tank.orgs[1] = std.mem.zeroes(Organism);
    tank.orgs[1].alive = true;
    tank.orgs[1].id = 9;
    tank.orgs[1].credits = 400;
    tank.orgs[1].birth = 0;
    tank.orgs[0].id = 3;
    tank.orgs[0].credits = 400;
    tank.orgs[0].birth = 0;
    tank.selected = 9;
    tank.step();
    try std.testing.expectEqual(@as(u32, 1), tank.population());
    try std.testing.expect(tank.find(9) != null);
    try std.testing.expect(tank.find(3) == null);
    var n: usize = 0;
    while (n < 40) : (n += 1) tank.step();
    try std.testing.expectEqual(@as(u32, 1), tank.population());
    try std.testing.expectEqual(@as(u32, 0), tank.born);
}

test "governor raises hold when the tank is full and still" {
    var tank = Tank.init(1);
    for (&tank.orgs) |*o| {
        o.alive = true;
        o.credits = 400;
        o.birth = 0;
        o.last_niche = 2;
    }
    tank.tick = 500;
    tank.born = 4;
    tank.died = 4;
    tank.gov_born_mark = 4;
    tank.gov_died_mark = 4;
    tank.gov_entropy = 1;
    tank.gov_evict = 0;
    tank.mean_gain = 0.8;
    governWindow(&tank);
    try std.testing.expect(tank.gov_evict > 0.1);
    try std.testing.expect(tank.gov_entropy > 1);
    try std.testing.expect(tank.gov_rate[2] < 1);
    const before = tank.orgs[0].credits;
    const tax = holdingTax(before, tank.gov_evict, false);
    try std.testing.expect(tax > 0);
    try std.testing.expect(holdingTax(10, tank.gov_evict, false) < tax);
}

test "governor eases a crash and does not mint credit" {
    var tank = Tank.init(1);
    for (&tank.orgs) |*o| o.alive = false;
    tank.orgs[0].alive = true;
    tank.orgs[0].credits = 30;
    tank.tick = 500;
    tank.mean_gain = 0;
    tank.gov_evict = 1.6;
    tank.gov_entropy = 2;
    tank.born = 0;
    tank.died = 80;
    tank.gov_born_mark = 0;
    tank.gov_died_mark = 0;
    governWindow(&tank);
    try std.testing.expect(tank.gov_evict < 1.6);
    try std.testing.expect(tank.gov_entropy < 2);
    const taxed = holdingTax(30, 0, false);
    try std.testing.expectEqual(@as(f32, 0), taxed);
}

test "governor coasts inside the turnover band" {
    var tank = Tank.init(1);
    var i: usize = 0;
    while (i < 180) : (i += 1) {
        tank.orgs[i].alive = true;
        tank.orgs[i].credits = 80;
        tank.orgs[i].birth = 0;
        tank.orgs[i].last_niche = @intCast(i % 3);
    }
    tank.tick = 500;
    tank.born = 20;
    tank.died = 10;
    tank.gov_born_mark = 0;
    tank.gov_died_mark = 0;
    tank.gov_evict = 0.4;
    tank.mean_gain = 0.6;
    governWindow(&tank);
    try std.testing.expect(tank.gov_evict < 0.4);
    try std.testing.expect(std.mem.eql(u8, tank.gov_reason[0..tank.gov_reason_len], "coast"));
}

test "stasis seed hatches the saved tape" {
    var rec = founders.Record{};
    genome.writeKernel(&rec.bases, &rec.glen);
    rec.generation = 4;
    var tank = Tank.fromFounders(7, &.{rec});
    try std.testing.expectEqual(@as(u32, 1), tank.population());
    try std.testing.expectEqual(@as(u8, 4), tank.orgs[0].ph.predicts[0]);
    try std.testing.expectEqual(@as(u8, 0), tank.orgs[0].ph.feeds[0]);
    try std.testing.expectEqual(@as(u16, 4), tank.orgs[0].generation);
}

test "hall keeps the genome that minted more rent" {
    var tank = Tank.init(5);
    tank.tick = 800;
    tank.orgs[0].earned = 40;
    tank.orgs[0].birth = 0;
    tank.orgs[0].births = 1;
    tank.flushHall();
    try std.testing.expectEqual(@as(u8, 1), tank.hall_n);
    const species = tank.orgs[0].species;
    try std.testing.expectEqual(species, tank.hall[0].species);

    tank.orgs[1].alive = true;
    tank.orgs[1].earned = 80;
    tank.orgs[1].birth = 0;
    tank.orgs[1].births = 1;
    tank.orgs[1].species = species;
    tank.orgs[1].glen = tank.orgs[0].glen;
    tank.orgs[1].genome_buf = tank.orgs[0].genome_buf;
    tank.flushHall();
    try std.testing.expectEqual(@as(u8, 1), tank.hall_n);
    try std.testing.expect(tank.hall[0].earned >= 80);

    tank.orgs[2].alive = true;
    tank.orgs[2].species = 99;
    tank.orgs[2].earned = 100;
    tank.orgs[2].birth = tank.tick - 10;
    tank.orgs[2].glen = 4;
    tank.flushHall();
    try std.testing.expectEqual(@as(u8, 1), tank.hall_n);

    tank.orgs[3].alive = true;
    tank.orgs[3].species = 99;
    tank.orgs[3].earned = 50;
    tank.orgs[3].birth = 0;
    tank.orgs[3].glen = tank.orgs[0].glen;
    tank.orgs[3].genome_buf = tank.orgs[0].genome_buf;
    tank.flushHall();
    try std.testing.expectEqual(@as(u8, 2), tank.hall_n);
}

test "an older life replaces its youthful rent peak" {
    var tank = Tank.init(4);
    tank.tick = 600;
    tank.orgs[0].earned = 6000;
    tank.orgs[0].birth = 0;
    tank.orgs[0].births = 0;
    tank.flushHall();
    try std.testing.expectEqual(@as(u8, 1), tank.hall_n);
    try std.testing.expectEqual(@as(u32, 600), tank.hall[0].age);

    tank.tick = 3000;
    tank.orgs[0].earned = 6000;
    tank.orgs[0].births = 4;
    tank.flushHall();
    try std.testing.expectEqual(@as(u8, 1), tank.hall_n);
    try std.testing.expectEqual(@as(u32, 3000), tank.hall[0].age);
    try std.testing.expectEqual(@as(u16, 4), tank.hall[0].births);

    tank.orgs[1].alive = true;
    tank.orgs[1].species = 4242;
    tank.orgs[1].earned = 8000;
    tank.orgs[1].birth = tank.tick - 200;
    tank.orgs[1].glen = tank.orgs[0].glen;
    tank.orgs[1].genome_buf = tank.orgs[0].genome_buf;
    tank.flushHall();
    try std.testing.expectEqual(@as(u8, 1), tank.hall_n);
}

test "a wiped tape cannot grow a gene from a treat" {
    var tank = Tank.init(3);
    for (&tank.orgs) |*o| {
        if (!o.alive) continue;
        o.ph.npredicts = 1;
        o.ph.predicts[0] = 0;
        o.ph.ngates = 0;
        o.ph.dormancy = 0;
        o.glen = 0;
    }
    var n: usize = 0;
    while (n < 180) : (n += 1) tank.step();
    for (&tank.orgs) |*o| {
        try std.testing.expectEqual(@as(u16, 0), o.glen);
        try std.testing.expectEqual(@as(u8, 0), o.elaborations);
    }
}
