const std = @import("std");
const Tank = @import("tank.zig").Tank;

const magic = "FBWL";
const version: u32 = 7;

pub fn save(tank: *const Tank, path: []const u8) !void {
    if (std.fs.path.dirname(path)) |dir| {
        std.fs.cwd().makePath(dir) catch {};
    }
    var file = try std.fs.cwd().createFile(path, .{});
    defer file.close();
    try file.writeAll(magic);
    var ver: [4]u8 = undefined;
    std.mem.writeInt(u32, &ver, version, .little);
    try file.writeAll(&ver);
    try file.writeAll(std.mem.asBytes(tank));
}

pub fn load(tank: *Tank, path: []const u8) !void {
    var file = try std.fs.cwd().openFile(path, .{});
    defer file.close();
    var mag: [4]u8 = undefined;
    if (try file.readAll(&mag) != 4 or !std.mem.eql(u8, &mag, magic)) return error.BadSnapshot;
    var ver: [4]u8 = undefined;
    if (try file.readAll(&ver) != 4) return error.BadSnapshot;
    if (std.mem.readInt(u32, &ver, .little) != version) return error.BadSnapshot;
    var tmp = std.mem.zeroes(Tank);
    const body = std.mem.asBytes(&tmp);
    if (try file.readAll(body) != body.len) return error.BadSnapshot;
    tank.* = tmp;
}
