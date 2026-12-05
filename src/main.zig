//! Fish bowl. The Zig core is the substrate. The browser is only a window.

const std = @import("std");
const bowl = @import("tank.zig");
const Tank = bowl.Tank;
const snapshot = @import("snapshot.zig");
const live = @import("live.zig");

const index_html = @embedFile("web/index.html");
const snap_path = "snapshots/tank.bin";
const founders_path = "genomes/founders.json";

const World = struct {
    mutex: std.Thread.Mutex = .{},
    tank: Tank = undefined,
    stop: bool = false,
    json: [180000]u8 = undefined,
    json_len: usize = 0,
    gpa: std.mem.Allocator,
    loops: u32 = 0,
};

pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    defer _ = gpa_state.deinit();
    const gpa = gpa_state.allocator();

    var headless = false;
    var no_browser = false;
    var fresh = false;
    var ticks: u64 = 2500;
    var seed: u64 = 0xF15B_0001;
    var port: u16 = 8742;

    var args = try std.process.argsWithAllocator(gpa);
    defer args.deinit();
    _ = args.next();
    while (args.next()) |arg| {
        if (std.mem.eql(u8, arg, "--headless")) headless = true;
        if (std.mem.eql(u8, arg, "--no-browser")) no_browser = true;
        if (std.mem.eql(u8, arg, "--fresh")) fresh = true;
        if (std.mem.eql(u8, arg, "--ticks")) {
            if (args.next()) |v| ticks = std.fmt.parseInt(u64, v, 10) catch ticks;
        }
        if (std.mem.eql(u8, arg, "--seed")) {
            if (args.next()) |v| seed = std.fmt.parseInt(u64, v, 10) catch seed;
        }
        if (std.mem.eql(u8, arg, "--port")) {
            if (args.next()) |v| port = std.fmt.parseInt(u16, v, 10) catch port;
        }
    }

    bowl.enablePairMemory();
    if (headless) {
        var tank = if (fresh) Tank.init(seed) else Tank.open(seed, founders_path);
        if (fresh) tank.setStashPath(founders_path);
        var n: u64 = 0;
        while (n < ticks) : (n += 1) tank.step();
        const saved = tank.writeFounders(true);
        printSummary(&tank);
        std.debug.print("stasis wrote {d}\n", .{saved});
        return;
    }

    const world = try gpa.create(World);
    defer gpa.destroy(world);
    world.* = .{ .gpa = gpa };
    world.tank = if (fresh) Tank.init(seed) else Tank.open(seed, founders_path);
    if (fresh) world.tank.setStashPath(founders_path);
    world.json_len = world.tank.writeState(&world.json);

    const sim = try std.Thread.spawn(.{}, simLoop, .{world});
    sim.detach();

    const address = std.net.Address.parseIp("127.0.0.1", port) catch unreachable;
    var http_server = try address.listen(.{ .reuse_address = true });
    defer http_server.deinit();
    const bound = http_server.listen_address.in.getPort();
    const url = try std.fmt.allocPrint(gpa, "http://127.0.0.1:{d}/\n", .{bound});
    defer gpa.free(url);
    std.debug.print("Fish bowl  {s}", .{url});
    if (!no_browser) openBrowser(gpa, url[0 .. url.len - 1]);

    while (true) {
        const connection = http_server.accept() catch |err| {
            std.debug.print("accept failed: {s}\n", .{@errorName(err)});
            continue;
        };
        _ = std.Thread.spawn(.{}, serveConnection, .{ world, connection }) catch {
            connection.stream.close();
            continue;
        };
    }
}

fn simLoop(world: *World) void {
    while (true) {
        world.mutex.lock();
        if (world.stop) {
            world.mutex.unlock();
            break;
        }
        const paused = world.tank.paused != 0;
        const speed = if (world.tank.speed == 0) 1 else world.tank.speed;
        if (!paused) {
            var i: u32 = 0;
            while (i < speed) : (i += 1) world.tank.step();
        }
        const fetch_weather = world.tank.live_weather_on != 0 and world.loops >= world.tank.next_weather_loop;
        const fetch_arxiv = world.tank.live_arxiv_on != 0 and world.loops >= world.tank.next_arxiv_loop;
        const which = world.tank.live_fetches;
        world.json_len = world.tank.writeState(&world.json);
        world.loops += 1;
        world.mutex.unlock();

        if (fetch_weather or fetch_arxiv) pullLive(world, fetch_weather, fetch_arxiv, which);

        std.Thread.sleep(40 * std.time.ns_per_ms);
    }
}

fn pullLive(world: *World, weather: bool, arxiv: bool, which: u32) void {
    var note: [100]u8 = .{0} ** 100;
    var note_len: usize = 0;
    var wbuf: [48]f32 = undefined;
    var wn: u8 = 0;
    var tbuf: [192]u8 = undefined;
    var tn: u8 = 0;
    if (weather) {
        wn = live.fetchWeather(world.gpa, &wbuf) catch |err| blk: {
            const msg = std.fmt.bufPrint(note[note_len..], "weather {s}", .{feedErr(err)}) catch "";
            note_len += msg.len;
            break :blk 0;
        };
    }
    if (arxiv) {
        if (note_len > 0 and note_len < note.len) {
            note[note_len] = ' ';
            note_len += 1;
        }
        tn = live.fetchArxiv(world.gpa, &tbuf, which) catch |err| blk: {
            const msg = std.fmt.bufPrint(note[note_len..], "arxiv {s}", .{feedErr(err)}) catch "";
            note_len += msg.len;
            break :blk 0;
        };
    }
    world.mutex.lock();
    defer world.mutex.unlock();
    if (wn > 0) {
        @memcpy(world.tank.live_weather[0..wn], wbuf[0..wn]);
        world.tank.live_weather_n = wn;
    }
    if (tn > 0) {
        const n = @min(@as(usize, tn), world.tank.live_tokens.len);
        @memcpy(world.tank.live_tokens[0..n], tbuf[0..n]);
        world.tank.live_tokens_n = @intCast(n);
    }
    world.tank.live_fetches += 1;
    // Hourly weather does not need a pull every few seconds. A refusal waits two minutes.
    if (weather) {
        const wait: u32 = if (wn > 0) 15_000 else 3_000;
        world.tank.next_weather_loop = world.loops +| wait;
    }
    if (arxiv) {
        const wait: u32 = if (tn > 0) 1_500 else 3_000;
        world.tank.next_arxiv_loop = world.loops +| wait;
    }
    if (note_len == 0) {
        world.tank.setNote("live feed latched");
    } else world.tank.setNote(note[0..note_len]);
}

fn serveConnection(world: *World, connection: std.net.Server.Connection) void {
    defer connection.stream.close();
    var recv_buffer: [8192]u8 = undefined;
    var send_buffer: [8192]u8 = undefined;
    var conn_reader = connection.stream.reader(&recv_buffer);
    var conn_writer = connection.stream.writer(&send_buffer);
    var server = std.http.Server.init(conn_reader.interface(), &conn_writer.interface);
    while (server.reader.state == .ready) {
        var request = server.receiveHead() catch |err| switch (err) {
            error.HttpConnectionClosing => return,
            else => return,
        };
        serve(&request, world) catch return;
    }
}

fn serve(request: *std.http.Server.Request, world: *World) !void {
    const target = request.head.target;
    if (std.mem.eql(u8, target, "/") or std.mem.eql(u8, target, "/index.html")) {
        try request.respond(index_html, .{
            .extra_headers = &.{
                .{ .name = "content-type", .value = "text/html; charset=utf-8" },
                .{ .name = "cache-control", .value = "no-store" },
            },
        });
        return;
    }
    if (std.mem.eql(u8, target, "/api/state")) {
        world.mutex.lock();
        const n = world.json_len;
        world.mutex.unlock();
        // Re-copy under the lock so the slice we send cannot tear.
        world.mutex.lock();
        var local: [180000]u8 = undefined;
        const len = @min(world.json_len, local.len);
        @memcpy(local[0..len], world.json[0..len]);
        world.mutex.unlock();
        _ = n;
        try request.respond(local[0..len], .{
            .extra_headers = &.{
                .{ .name = "content-type", .value = "application/json" },
                .{ .name = "cache-control", .value = "no-store" },
            },
        });
        return;
    }
    if (request.head.method != .POST) {
        try request.respond("not found", .{ .status = .not_found });
        return;
    }
    var body_buf: [4096]u8 = undefined;
    const body_len = readBody(request, &body_buf);
    const body = body_buf[0..body_len];

    world.mutex.lock();
    defer world.mutex.unlock();
    if (std.mem.eql(u8, target, "/api/control")) {
        applyControl(&world.tank, body);
    } else if (std.mem.eql(u8, target, "/api/select")) {
        const id = jsonNumber(body, "id") orelse 0;
        world.tank.selected = @intFromFloat(@max(id, 0));
    } else if (std.mem.eql(u8, target, "/api/ask")) {
        const id_f = jsonNumber(body, "id") orelse 0;
        const id_u: u32 = @intFromFloat(@max(id_f, 0));
        const pay = jsonNumber(body, "pay") orelse 0;
        var text_buf: [180]u8 = undefined;
        const text_n = jsonString(body, "text", &text_buf);
        world.tank.selected = id_u;
        const q = bowl.askBody(&world.tank, id_u, text_buf[0..text_n], pay > 0.5);
        world.json_len = world.tank.writeState(&world.json);
        var reply: [4096]u8 = undefined;
        const rn = bowl.writeQuery(&reply, q);
        world.mutex.unlock();
        try request.respond(reply[0..rn], .{
            .extra_headers = &.{.{ .name = "content-type", .value = "application/json" }},
        });
        world.mutex.lock();
        return;
    } else if (std.mem.eql(u8, target, "/api/lang")) {
        var op_buf: [16]u8 = undefined;
        const op_n = jsonString(body, "op", &op_buf);
        const op = if (op_n == 0) "report" else op_buf[0..op_n];
        var text_buf: [180]u8 = undefined;
        const text_n = jsonString(body, "text", &text_buf);
        const n_f = jsonNumber(body, "n") orelse 4;
        const at_f = jsonNumber(body, "at") orelse 800;
        const n_req: u8 = @intFromFloat(std.math.clamp(n_f, 0, 8));
        const at: u32 = @intFromFloat(@max(at_f, 0));
        var reply: [24576]u8 = undefined;
        const rn = bowl.writeLang(&world.tank, op, text_buf[0..text_n], n_req, at, &reply);
        world.json_len = world.tank.writeState(&world.json);
        world.mutex.unlock();
        try request.respond(reply[0..rn], .{
            .extra_headers = &.{.{ .name = "content-type", .value = "application/json" }},
        });
        world.mutex.lock();
        return;
    } else if (std.mem.eql(u8, target, "/api/step")) {
        world.tank.step();
    } else if (std.mem.eql(u8, target, "/api/reset")) {
        const seed_f = jsonNumber(body, "seed");
        const seed: u64 = if (seed_f) |s| @intFromFloat(@max(s, 1)) else world.tank.rng.next();
        const saved = world.tank.writeFounders(true);
        world.tank.reseed(seed);
        noteStash(&world.tank, saved, "seeded from stasis");
    } else if (std.mem.eql(u8, target, "/api/stash")) {
        const saved = world.tank.writeFounders(true);
        noteStash(&world.tank, saved, "stasis saved");
    } else if (std.mem.eql(u8, target, "/api/kernel")) {
        const seed_f = jsonNumber(body, "seed");
        const seed: u64 = if (seed_f) |s| @intFromFloat(@max(s, 1)) else world.tank.rng.next();
        const saved = world.tank.writeFounders(true);
        world.tank.reseedKernel(seed);
        if (saved > 0) world.tank.setNote("kernel seed, stasis file kept");
    } else if (std.mem.eql(u8, target, "/api/save")) {
        if (snapshot.save(&world.tank, snap_path)) |_| {
            world.tank.setNote("checkpoint saved");
        } else |_| world.tank.setNote("snapshot failed");
    } else if (std.mem.eql(u8, target, "/api/load")) {
        if (snapshot.load(&world.tank, snap_path)) |_| {
            world.tank.setNote("checkpoint restored");
        } else |_| world.tank.setNote("no checkpoint");
    } else {
        world.mutex.unlock();
        try request.respond("not found", .{ .status = .not_found });
        world.mutex.lock();
        return;
    }
    world.json_len = world.tank.writeState(&world.json);
    try request.respond("{\"ok\":true}", .{
        .extra_headers = &.{.{ .name = "content-type", .value = "application/json" }},
    });
}

fn readBody(request: *std.http.Server.Request, dest: []u8) usize {
    const len = request.head.content_length orelse return 0;
    if (len == 0) return 0;
    var scratch: [1024]u8 = undefined;
    const reader = request.readerExpectNone(&scratch);
    var n: usize = 0;
    const limit = @min(dest.len, @as(usize, @intCast(@min(len, dest.len))));
    while (n < limit) {
        const got = reader.readSliceShort(dest[n..limit]) catch break;
        if (got == 0) break;
        n += got;
    }
    return n;
}

fn noteStash(tank: *Tank, saved: i32, ok: []const u8) void {
    if (saved < 0) {
        tank.setNote("stasis file failed");
        return;
    }
    if (saved == 0) {
        if (std.mem.eql(u8, ok, "seeded from stasis")) return;
        tank.setNote("no genome has paid rent long enough");
        return;
    }
    var msg: [80]u8 = undefined;
    const text = std.fmt.bufPrint(&msg, "{s}, {d} genomes", .{ ok, saved }) catch ok;
    tank.setNote(text);
}

fn snapRate(tank: *Tank, idx: usize, v: f32) void {
    const c = std.math.clamp(v, 0, 2);
    if (@abs(c - tank.rate[idx]) <= 0.02) return;
    tank.rate[idx] = c;
    tank.gov_rate[idx] = c;
}

fn snapEntropy(tank: *Tank, v: f32) void {
    const c = std.math.clamp(v, 0.15, 3);
    if (@abs(c - tank.entropy) <= 0.02) return;
    tank.entropy = c;
    tank.gov_entropy = c;
}

fn snapMutation(tank: *Tank, v: f32) void {
    const c = std.math.clamp(v, 0, 3);
    if (@abs(c - tank.mutation) <= 0.02) return;
    tank.mutation = c;
    tank.gov_mutation = c;
}

fn applyControl(tank: *Tank, body: []const u8) void {
    if (jsonNumber(body, "weather")) |v| snapRate(tank, 0, v);
    if (jsonNumber(body, "arxiv")) |v| snapRate(tank, 1, v);
    if (jsonNumber(body, "dataset")) |v| snapRate(tank, 2, v);
    if (jsonNumber(body, "noise")) |v| tank.noise = std.math.clamp(v, 0, 1);
    if (jsonNumber(body, "entropy")) |v| snapEntropy(tank, v);
    if (jsonNumber(body, "mutation")) |v| snapMutation(tank, v);
    if (jsonNumber(body, "governor")) |v| {
        const on: u8 = if (v > 0.5) 1 else 0;
        tank.gov_on = on;
        if (on == 0) {
            tank.gov_entropy = tank.entropy;
            tank.gov_mutation = tank.mutation;
            tank.gov_rate = tank.rate;
            tank.gov_evict = 0;
            tank.gov_peer = 20;
        }
    }
    if (jsonNumber(body, "barriers")) |v| tank.barriers = if (v > 0.5) 1 else 0;
    if (jsonNumber(body, "packets")) |v| tank.packets_on = if (v > 0.5) 1 else 0;
    if (jsonNumber(body, "live")) |v| tank.live_blend = std.math.clamp(v, 0, 1);
    if (jsonNumber(body, "live_weather")) |v| {
        const on: u8 = if (v > 0.5) 1 else 0;
        if (on == 1 and tank.live_weather_on == 0) tank.next_weather_loop = 0;
        tank.live_weather_on = on;
    }
    if (jsonNumber(body, "live_arxiv")) |v| {
        const on: u8 = if (v > 0.5) 1 else 0;
        if (on == 1 and tank.live_arxiv_on == 0) tank.next_arxiv_loop = 0;
        tank.live_arxiv_on = on;
    }
    if (jsonNumber(body, "paused")) |v| tank.paused = if (v > 0.5) 1 else 0;
    if (jsonNumber(body, "speed")) |v| {
        const s: u32 = @intFromFloat(std.math.clamp(v, 1, 200));
        tank.speed = s;
    }
}

fn feedErr(err: anyerror) []const u8 {
    return switch (err) {
        error.RateLimited => "rate-limited",
        else => @errorName(err),
    };
}

fn jsonString(body: []const u8, key: []const u8, dest: []u8) usize {
    var pat: [48]u8 = undefined;
    const p = std.fmt.bufPrint(&pat, "\"{s}\"", .{key}) catch return 0;
    const at = std.mem.indexOf(u8, body, p) orelse return 0;
    var i = at + p.len;
    while (i < body.len and (body[i] == ' ' or body[i] == ':' or body[i] == '\t')) i += 1;
    if (i >= body.len or body[i] != '"') return 0;
    i += 1;
    var n: usize = 0;
    while (i < body.len and body[i] != '"') {
        var c = body[i];
        if (c == '\\' and i + 1 < body.len) {
            i += 1;
            c = switch (body[i]) {
                'n' => '\n',
                't' => '\t',
                'r' => '\r',
                else => body[i],
            };
        }
        if (n < dest.len) {
            dest[n] = c;
            n += 1;
        }
        i += 1;
    }
    return n;
}

fn jsonNumber(body: []const u8, key: []const u8) ?f32 {
    var pat: [48]u8 = undefined;
    const p = std.fmt.bufPrint(&pat, "\"{s}\"", .{key}) catch return null;
    const at = std.mem.indexOf(u8, body, p) orelse return null;
    var i = at + p.len;
    while (i < body.len and (body[i] == ' ' or body[i] == ':' or body[i] == '\t')) i += 1;
    const start = i;
    while (i < body.len and (std.ascii.isDigit(body[i]) or body[i] == '-' or body[i] == '.' or body[i] == 'e' or body[i] == '+')) i += 1;
    if (i == start) return null;
    return std.fmt.parseFloat(f32, body[start..i]) catch null;
}

fn printSummary(tank: *Tank) void {
    var diets = [4]u32{ 0, 0, 0, 0 };
    var predicts = [8]u32{ 0, 0, 0, 0, 0, 0, 0, 0 };
    var dormant: u32 = 0;
    var multi_feed: u32 = 0;
    var multi_predict: u32 = 0;
    for (&tank.orgs) |*o| {
        if (!o.alive) continue;
        diets[@min(o.last_niche, 3)] += 1;
        const mode = o.ph.predicts[@min(o.active_predict, o.ph.npredicts - 1)];
        predicts[mode & 7] += 1;
        if (o.dormant) dormant += 1;
        if (o.ph.nfeeds > 1) multi_feed += 1;
        if (o.ph.npredicts > 1) multi_predict += 1;
    }
    std.debug.print(
        "tick {d}  pop {d}  species {d}  born {d}  died {d}  gain {d:.3}  dormant {d}\n",
        .{ tank.tick, tank.population(), tank.speciesCount(), tank.born, tank.died, tank.mean_gain, dormant },
    );
    std.debug.print(
        "diets weather {d}  arxiv {d}  dataset {d}  peer {d}\n",
        .{ diets[0], diets[1], diets[2], diets[3] },
    );
    std.debug.print(
        "predictors persist {d} mean {d} trend {d} s4 {d} s8 {d} s16 {d} symbol {d} linear {d}\n",
        .{ predicts[0], predicts[1], predicts[2], predicts[3], predicts[4], predicts[5], predicts[6], predicts[7] },
    );
    std.debug.print(
        "period {d}  regime {d}  seed {d}  multi-feed {d}  multi-predict {d}\n",
        .{ tank.stream.w_period, tank.stream.regime, tank.seed, multi_feed, multi_predict },
    );
}

fn openBrowser(gpa: std.mem.Allocator, url: []const u8) void {
    var child = std.process.Child.init(&.{ "cmd", "/c", "start", "", url }, gpa);
    child.stdin_behavior = .Ignore;
    child.stdout_behavior = .Ignore;
    child.stderr_behavior = .Ignore;
    child.spawn() catch return;
}

test {
    _ = @import("genome.zig");
    _ = @import("organism.zig");
    _ = @import("stream.zig");
    _ = @import("tank.zig");
    _ = @import("founders.zig");
}
