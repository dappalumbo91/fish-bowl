//! Archive of genomes that paid rent. The latest run in the file is the next seed.
//! Lines are JSON. One line is one genome. The tank does not read this while it eats.

const std = @import("std");
const genome = @import("genome.zig");

pub const KEPT: usize = 10;

pub const Record = struct {
    species: u32 = 0,
    score: f32 = 0,
    earned: f32 = 0,
    age: u32 = 0,
    births: u16 = 0,
    generation: u16 = 0,
    credits: f32 = 0,
    gain: f32 = 0,
    tick: u64 = 0,
    seed: u64 = 0,
    glen: u16 = 0,
    bases: [genome.MAX_GENOME]u8 = .{0} ** genome.MAX_GENOME,
    /// Quantized attention kernels. Empty when the archived body had no head.
    head_ready: u8 = 0,
    head: [80]i8 = .{0} ** 80,
};

pub const Meta = struct {
    seed: u64 = 0,
    tick: u64 = 0,
    pop: u32 = 0,
    born: u32 = 0,
    died: u32 = 0,
    gain: f32 = 0,
};

pub fn append(dir: std.fs.Dir, path: []const u8, meta: Meta, recs: []const Record) !u32 {
    if (recs.len == 0) return error.Empty;
    if (std.fs.path.dirname(path)) |folder| dir.makePath(folder) catch {};
    compactIfLarge(dir, path);
    const run = (scanMaxRun(dir, path) orelse 0) + 1;
    var file = dir.openFile(path, .{ .mode = .read_write }) catch |err| switch (err) {
        error.FileNotFound => blk: {
            var created = try dir.createFile(path, .{});
            try created.writeAll("{\"version\":1,\"kind\":\"fishbowl-genomes\",\"kept\":10}\n");
            break :blk created;
        },
        else => return err,
    };
    defer file.close();
    try file.seekFromEnd(0);
    for (recs, 0..) |rec, rank| {
        var line: [4096]u8 = undefined;
        const text = formatLine(&line, run, rank + 1, meta, rec);
        try file.writeAll(text);
        try file.writeAll("\n");
    }
    return run;
}

pub fn loadLatest(dir: std.fs.Dir, path: []const u8, out: []Record) !usize {
    var file = try dir.openFile(path, .{});
    defer file.close();
    var buf: [480000]u8 = undefined;
    const n = try file.readAll(&buf);
    return parseLatest(buf[0..n], out);
}

fn formatLine(buf: []u8, run: u32, rank: usize, meta: Meta, rec: Record) []const u8 {
    var i: usize = 0;
    const ph = genome.decode(rec.bases[0..rec.glen]);
    appendSlice(buf, &i, "{\"run\":");
    appendInt(buf, &i, run);
    appendSlice(buf, &i, ",\"rank\":");
    appendInt(buf, &i, rank);
    appendSlice(buf, &i, ",\"seed\":");
    appendInt(buf, &i, meta.seed);
    appendSlice(buf, &i, ",\"tick\":");
    appendInt(buf, &i, meta.tick);
    appendSlice(buf, &i, ",\"pop\":");
    appendInt(buf, &i, meta.pop);
    appendSlice(buf, &i, ",\"born\":");
    appendInt(buf, &i, meta.born);
    appendSlice(buf, &i, ",\"died\":");
    appendInt(buf, &i, meta.died);
    appendSlice(buf, &i, ",\"mean_gain\":");
    appendFloat(buf, &i, meta.gain);
    appendSlice(buf, &i, ",\"species\":");
    appendInt(buf, &i, rec.species);
    appendSlice(buf, &i, ",\"score\":");
    appendFloat(buf, &i, rec.score);
    appendSlice(buf, &i, ",\"earned\":");
    appendFloat(buf, &i, rec.earned);
    appendSlice(buf, &i, ",\"age\":");
    appendInt(buf, &i, rec.age);
    appendSlice(buf, &i, ",\"births\":");
    appendInt(buf, &i, rec.births);
    appendSlice(buf, &i, ",\"generation\":");
    appendInt(buf, &i, rec.generation);
    appendSlice(buf, &i, ",\"credits\":");
    appendFloat(buf, &i, rec.credits);
    appendSlice(buf, &i, ",\"gain\":");
    appendFloat(buf, &i, rec.gain);
    appendSlice(buf, &i, ",\"feeds\":[");
    appendList(buf, &i, ph.feeds[0..ph.nfeeds]);
    appendSlice(buf, &i, "],\"predicts\":[");
    appendList(buf, &i, ph.predicts[0..ph.npredicts]);
    appendSlice(buf, &i, "],\"burn\":");
    appendInt(buf, &i, ph.burn);
    appendSlice(buf, &i, ",\"dormancy\":");
    appendInt(buf, &i, ph.dormancy);
    appendSlice(buf, &i, ",\"division\":");
    appendInt(buf, &i, ph.division);
    appendSlice(buf, &i, ",\"gates\":[");
    appendList(buf, &i, ph.gates[0..ph.ngates]);
    appendSlice(buf, &i, "],\"structure\":\"");
    appendStructure(buf, &i, ph);
    appendSlice(buf, &i, "\",\"tape\":\"");
    var b: usize = 0;
    while (b < rec.glen and b < rec.bases.len and i + 1 < buf.len) : (b += 1) {
        buf[i] = '0' + (rec.bases[b] & 3);
        i += 1;
    }
    appendSlice(buf, &i, "\"");
    if (rec.head_ready != 0) {
        appendSlice(buf, &i, ",\"head\":[");
        var h: usize = 0;
        while (h < rec.head.len) : (h += 1) {
            if (h != 0) appendSlice(buf, &i, ",");
            appendInt(buf, &i, rec.head[h]);
        }
        appendSlice(buf, &i, "]");
    }
    appendSlice(buf, &i, "}");
    return buf[0..i];
}

fn appendStructure(buf: []u8, i: *usize, ph: genome.Phenotype) void {
    var k: usize = 0;
    while (k < ph.nfeeds) : (k += 1) {
        if (k != 0) appendSlice(buf, i, ", ");
        appendSlice(buf, i, genome.FEED_NAME[ph.feeds[k] & 7]);
    }
    appendSlice(buf, i, " | ");
    k = 0;
    while (k < ph.npredicts) : (k += 1) {
        if (k != 0) appendSlice(buf, i, ", ");
        appendSlice(buf, i, genome.predictName(ph.predicts[k]));
    }
    var tmp: [96]u8 = undefined;
    const tail = std.fmt.bufPrint(&tmp, " | burn {d:.2} | sleep {d:.0} | divide {d:.0}", .{
        genome.burnRate(ph.burn),
        genome.waterline(ph.dormancy),
        genome.divideAt(ph.division),
    }) catch "";
    appendSlice(buf, i, tail);
    if (ph.ngates > 0) {
        appendSlice(buf, i, " | ");
        k = 0;
        while (k < ph.ngates) : (k += 1) {
            if (k != 0) appendSlice(buf, i, "; ");
            appendSlice(buf, i, genome.GATE_NAME[ph.gates[k] & 7]);
        }
    }
}

fn appendList(buf: []u8, i: *usize, items: []const u8) void {
    for (items, 0..) |item, k| {
        if (k != 0) appendSlice(buf, i, ",");
        appendInt(buf, i, item);
    }
}

fn appendSlice(buf: []u8, i: *usize, s: []const u8) void {
    if (i.* + s.len > buf.len) return;
    @memcpy(buf[i.*..][0..s.len], s);
    i.* += s.len;
}

fn appendInt(buf: []u8, i: *usize, v: anytype) void {
    var tmp: [32]u8 = undefined;
    const s = std.fmt.bufPrint(&tmp, "{d}", .{v}) catch return;
    appendSlice(buf, i, s);
}

fn appendFloat(buf: []u8, i: *usize, v: f32) void {
    var tmp: [32]u8 = undefined;
    const shown: f32 = if (std.math.isFinite(v)) v else 0;
    const s = std.fmt.bufPrint(&tmp, "{d:.4}", .{shown}) catch return;
    appendSlice(buf, i, s);
}

fn parseLatest(text: []const u8, out: []Record) usize {
    var max_run: u32 = 0;
    var count: usize = 0;
    var line_start: usize = 0;
    var i: usize = 0;
    while (i <= text.len) : (i += 1) {
        if (i != text.len and text[i] != '\n') continue;
        const line = strip(text[line_start..i]);
        line_start = i + 1;
        if (std.mem.indexOf(u8, line, "\"tape\"") == null) continue;
        const run = number(line, "run", u32) orelse 0;
        if (run > max_run) {
            max_run = run;
            count = 0;
        }
        if (run != max_run or count >= out.len) continue;
        if (parseRecord(line)) |rec| {
            out[count] = rec;
            count += 1;
        }
    }
    return count;
}

fn parseRecord(line: []const u8) ?Record {
    const tape = stringField(line, "tape") orelse return null;
    if (tape.len == 0) return null;
    var rec = Record{};
    var n: usize = 0;
    for (tape) |c| {
        if (n >= rec.bases.len) break;
        if (c < '0' or c > '3') continue;
        rec.bases[n] = c - '0';
        n += 1;
    }
    if (n == 0) return null;
    rec.glen = @intCast(n);
    rec.species = number(line, "species", u32) orelse genome.speciesHash(genome.decode(rec.bases[0..n]));
    rec.score = number(line, "score", f32) orelse 0;
    rec.earned = number(line, "earned", f32) orelse 0;
    rec.age = number(line, "age", u32) orelse 0;
    rec.births = number(line, "births", u16) orelse 0;
    rec.generation = number(line, "generation", u16) orelse 0;
    rec.credits = number(line, "credits", f32) orelse 0;
    rec.gain = number(line, "gain", f32) orelse 0;
    rec.tick = number(line, "tick", u64) orelse 0;
    rec.seed = number(line, "seed", u64) orelse 0;
    if (parseHead(line, &rec.head)) rec.head_ready = 1;
    return rec;
}

fn parseHead(line: []const u8, out: *[80]i8) bool {
    const raw = rawField(line, "head") orelse return false;
    if (raw.len < 2 or raw[0] != '[') return false;
    var k: usize = 0;
    var i: usize = 1;
    while (i < raw.len and raw[i] != ']' and k < out.len) {
        while (i < raw.len and (raw[i] == ' ' or raw[i] == ',')) i += 1;
        if (i >= raw.len or raw[i] == ']') break;
        var end = i;
        if (raw[end] == '-') end += 1;
        while (end < raw.len and raw[end] >= '0' and raw[end] <= '9') end += 1;
        if (end == i or (raw[i] == '-' and end == i + 1)) break;
        const v = std.fmt.parseInt(i16, raw[i..end], 10) catch break;
        out[k] = @intCast(std.math.clamp(v, -127, 127));
        k += 1;
        i = end;
    }
    return k == out.len;
}

fn number(line: []const u8, key: []const u8, comptime T: type) ?T {
    const raw = rawField(line, key) orelse return null;
    var end: usize = 0;
    while (end < raw.len and raw[end] != ',' and raw[end] != '}') : (end += 1) {}
    const token = strip(raw[0..end]);
    if (token.len == 0) return null;
    return switch (@typeInfo(T)) {
        .float => std.fmt.parseFloat(T, token) catch null,
        .int => std.fmt.parseInt(T, token, 10) catch null,
        else => @compileError("number() wants an int or float"),
    };
}

fn stringField(line: []const u8, key: []const u8) ?[]const u8 {
    const raw = rawField(line, key) orelse return null;
    if (raw.len < 2 or raw[0] != '"') return null;
    const close = std.mem.indexOfScalar(u8, raw[1..], '"') orelse return null;
    return raw[1 .. 1 + close];
}

fn rawField(line: []const u8, key: []const u8) ?[]const u8 {
    var pat: [40]u8 = undefined;
    const p = std.fmt.bufPrint(&pat, "\"{s}\":", .{key}) catch return null;
    const at = std.mem.indexOf(u8, line, p) orelse return null;
    return line[at + p.len ..];
}

fn strip(s: []const u8) []const u8 {
    var a: usize = 0;
    var b = s.len;
    while (a < b and (s[a] == ' ' or s[a] == '\r' or s[a] == '\t')) a += 1;
    while (b > a and (s[b - 1] == ' ' or s[b - 1] == '\r' or s[b - 1] == '\t')) b -= 1;
    return s[a..b];
}

fn scanMaxRun(dir: std.fs.Dir, path: []const u8) ?u32 {
    var file = dir.openFile(path, .{}) catch return null;
    defer file.close();
    var buf: [480000]u8 = undefined;
    const n = file.readAll(&buf) catch return null;
    var max_run: u32 = 0;
    var line_start: usize = 0;
    var i: usize = 0;
    while (i <= n) : (i += 1) {
        if (i != n and buf[i] != '\n') continue;
        const line = strip(buf[line_start..i]);
        line_start = i + 1;
        const run = number(line, "run", u32) orelse continue;
        if (run > max_run) max_run = run;
    }
    return max_run;
}

fn compactIfLarge(dir: std.fs.Dir, path: []const u8) void {
    const stat = dir.statFile(path) catch return;
    if (stat.size < 480_000) return;
    var file = dir.openFile(path, .{}) catch return;
    var buf: [480000]u8 = undefined;
    const n = file.readAll(&buf) catch {
        file.close();
        return;
    };
    file.close();
    var max_run: u32 = 0;
    var line_start: usize = 0;
    var i: usize = 0;
    while (i <= n) : (i += 1) {
        if (i != n and buf[i] != '\n') continue;
        const run = number(strip(buf[line_start..i]), "run", u32) orelse {
            line_start = i + 1;
            continue;
        };
        line_start = i + 1;
        if (run > max_run) max_run = run;
    }
    const keep_after: u32 = if (max_run > 12) max_run - 12 else 0;
    var out: [480000]u8 = undefined;
    var w: usize = 0;
    const header = "{\"version\":1,\"kind\":\"fishbowl-genomes\",\"kept\":10}\n";
    @memcpy(out[0..header.len], header);
    w = header.len;
    line_start = 0;
    i = 0;
    while (i <= n) : (i += 1) {
        if (i != n and buf[i] != '\n') continue;
        const line = strip(buf[line_start..i]);
        const next = i + 1;
        const run = number(line, "run", u32) orelse 0;
        if (run > keep_after and std.mem.indexOf(u8, line, "\"tape\"") != null) {
            if (w + line.len + 1 < out.len) {
                @memcpy(out[w..][0..line.len], line);
                w += line.len;
                out[w] = '\n';
                w += 1;
            }
        }
        line_start = next;
    }
    var rewritten = dir.createFile(path, .{}) catch return;
    defer rewritten.close();
    rewritten.writeAll(out[0..w]) catch return;
}

test "latest founder run replaces the previous seed set" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var first = Record{};
    first.species = 5;
    first.score = 0.2;
    first.glen = 4;
    first.bases[0] = 1;
    first.bases[1] = 2;
    first.bases[2] = 3;
    first.bases[3] = 0;
    var meta = Meta{ .seed = 42, .tick = 100, .pop = 10 };
    _ = try append(tmp.dir, "founders.json", meta, &.{first});

    var second_a = first;
    second_a.species = 9;
    second_a.score = 0.9;
    second_a.bases[0] = 2;
    var second_b = first;
    second_b.species = 11;
    second_b.score = 0.4;
    second_b.bases[0] = 3;
    second_b.glen = 4;
    meta.tick = 200;
    _ = try append(tmp.dir, "founders.json", meta, &.{ second_a, second_b });

    var out: [KEPT]Record = undefined;
    const n = try loadLatest(tmp.dir, "founders.json", &out);
    try std.testing.expectEqual(@as(usize, 2), n);
    try std.testing.expectEqual(@as(u32, 9), out[0].species);
    try std.testing.expectEqual(@as(u8, 2), out[0].bases[0]);
    try std.testing.expectEqual(@as(u32, 11), out[1].species);
    try std.testing.expect(out[0].glen == 4);
}

test "a founder line keeps the attention prior" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var rec = Record{};
    rec.species = 3;
    rec.glen = 4;
    rec.bases[0] = 1;
    rec.bases[1] = 0;
    rec.bases[2] = 2;
    rec.bases[3] = 3;
    rec.head_ready = 1;
    rec.head[0] = -12;
    rec.head[79] = 40;
    const meta = Meta{ .seed = 7, .tick = 50, .pop = 4 };
    _ = try append(tmp.dir, "founders.json", meta, &.{rec});
    var out: [KEPT]Record = undefined;
    const n = try loadLatest(tmp.dir, "founders.json", &out);
    try std.testing.expectEqual(@as(usize, 1), n);
    try std.testing.expectEqual(@as(u8, 1), out[0].head_ready);
    try std.testing.expectEqual(@as(i8, -12), out[0].head[0]);
    try std.testing.expectEqual(@as(i8, 40), out[0].head[79]);
}
