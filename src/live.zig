//! Optional real nutrients. Failure leaves the lab stream running.

const std = @import("std");
const stream = @import("stream.zig");

const weather_url = "https://api.open-meteo.com/v1/forecast?latitude=40.71&longitude=-74.01&hourly=temperature_2m&forecast_days=2&timezone=UTC";

const topics = [_][]const u8{
    "cat:q-bio.NC",
    "cat:physics.ao-ph",
    "cat:cs.AI",
    "cat:q-bio.GN",
    "cat:cond-mat.mtrl-sci",
};

pub fn fetchWeather(allocator: std.mem.Allocator, dest: []f32) !u8 {
    var raw: [48 * 1024]u8 = undefined;
    const body = try httpGet(allocator, weather_url, &raw);
    const key = "\"temperature_2m\":";
    const at = std.mem.indexOf(u8, body, key) orelse return error.NoField;
    var i = at + key.len;
    while (i < body.len and body[i] != '[') i += 1;
    if (i >= body.len) return error.NoField;
    i += 1;
    var n: usize = 0;
    while (i < body.len and n < dest.len) {
        while (i < body.len and (body[i] == ' ' or body[i] == ',' or body[i] == '\n' or body[i] == '\r')) i += 1;
        if (i >= body.len or body[i] == ']') break;
        const start = i;
        while (i < body.len and body[i] != ',' and body[i] != ']' and body[i] != '\n') i += 1;
        const token = std.mem.trim(u8, body[start..i], " \r\t");
        if (std.mem.eql(u8, token, "null")) continue;
        dest[n] = std.fmt.parseFloat(f32, token) catch break;
        n += 1;
    }
    if (n < 8) return error.ShortFeed;
    stream.zscore(dest[0..n]);
    return @intCast(n);
}

pub fn fetchArxiv(allocator: std.mem.Allocator, dest: []u8, which: u32) !u8 {
    var url_buf: [180]u8 = undefined;
    const topic = topics[which % topics.len];
    const url = std.fmt.bufPrint(&url_buf, "https://export.arxiv.org/api/query?search_query={s}&start={d}&max_results=2", .{
        topic, (which % 20) * 2,
    }) catch return error.BadUrl;
    var raw: [96 * 1024]u8 = undefined;
    const body = try httpGet(allocator, url, &raw);
    var n: usize = 0;
    var cursor: usize = 0;
    while (cursor < body.len and n < dest.len) {
        const open = std.mem.indexOfPos(u8, body, cursor, "<summary>") orelse break;
        const text_at = open + "<summary>".len;
        const close = std.mem.indexOfPos(u8, body, text_at, "</summary>") orelse break;
        n = pushWords(body[text_at..close], dest, n);
        cursor = close + "</summary>".len;
    }
    if (n < 8) return error.ShortFeed;
    return @intCast(@min(n, 255));
}

fn pushWords(text: []const u8, dest: []u8, start_n: usize) usize {
    var n = start_n;
    var i: usize = 0;
    while (i < text.len and n < dest.len) {
        while (i < text.len and !std.ascii.isAlphabetic(text[i])) i += 1;
        const w0 = i;
        while (i < text.len and std.ascii.isAlphabetic(text[i])) i += 1;
        if (i - w0 >= 4 and n < dest.len) {
            dest[n] = hashWord(text[w0..i]);
            n += 1;
        }
    }
    return n;
}

fn hashWord(word: []const u8) u8 {
    var h: u32 = 2166136261;
    for (word) |c| {
        h ^= std.ascii.toLower(c);
        h *%= 16777619;
    }
    return @intCast(h % 32);
}

/// curl, not std.http.Client. Zig 0.15 panics while inflating a gzip body,
/// and that panic would tear down the tank.
fn httpGet(allocator: std.mem.Allocator, url: []const u8, raw: []u8) ![]u8 {
    var child = std.process.Child.init(&.{
        "curl.exe",
        "-fsSL",
        "--max-time",
        "20",
        "-H",
        "Accept-Encoding: identity",
        "-A",
        "fishbowl/0.1",
        url,
    }, allocator);
    child.stdin_behavior = .Ignore;
    child.stdout_behavior = .Pipe;
    child.stderr_behavior = .Pipe;
    child.create_no_window = true;
    try child.spawn();
    const stdout = child.stdout orelse return error.NoPipe;
    const stderr = child.stderr orelse return error.NoPipe;
    const n = stdout.readAll(raw) catch |err| {
        _ = child.kill() catch {};
        _ = child.wait() catch {};
        return err;
    };
    var junk: [2048]u8 = undefined;
    while (true) {
        const extra = stdout.read(&junk) catch break;
        if (extra == 0) break;
    }
    var err_buf: [512]u8 = undefined;
    const err_n = stderr.readAll(&err_buf) catch 0;
    const term = child.wait() catch return error.BadStatus;
    switch (term) {
        .Exited => |code| if (code != 0) {
            if (std.mem.indexOf(u8, err_buf[0..err_n], "429") != null) return error.RateLimited;
            return error.BadStatus;
        },
        else => return error.BadStatus,
    }
    return raw[0..n];
}
