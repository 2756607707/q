const PlayerResetComponent = @This();
const std = @import("std");
const common = @import("common");
const file_util = @import("../../../fs/file_util.zig");

const ResetInfo = @import("../../../fs/ResetInfo.zig");
const Allocator = std.mem.Allocator;
const FileSystem = common.FileSystem;

player_id: i32,
info: ResetInfo,
// Session-only bookkeeping so periodic ticks do not resend unchanged state.
func_flags: std.ArrayList(i32) = .empty,
last_observed_origin_level: i32 = 0,
last_observed_cur_level: i32 = 0,

pub fn init(gpa: Allocator, fs: *FileSystem, player_id: i32) !PlayerResetComponent {
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const path = try std.fmt.allocPrint(arena, "player/{}/{s}", .{ player_id, ResetInfo.data_path });

    if (try fs.readFile(arena, path)) |data| {
        const info = file_util.parseZon(ResetInfo, gpa, data, path) catch {
            // A truncated save must not lock the player out of the game.
            return .{ .player_id = player_id, .info = try recreate(gpa, arena, fs, path) };
        };
        return .{ .player_id = player_id, .info = info };
    }

    return .{ .player_id = player_id, .info = try recreate(gpa, arena, fs, path) };
}

fn recreate(gpa: Allocator, arena: Allocator, fs: *FileSystem, path: []const u8) !ResetInfo {
    const defaults: ResetInfo = .default;
    const serialized = try file_util.serializeZon(arena, defaults);
    try fs.writeFile(path, serialized);
    return try file_util.parseZon(ResetInfo, gpa, serialized, null);
}

pub fn deinit(comp: *PlayerResetComponent, gpa: Allocator) void {
    comp.func_flags.deinit(gpa);
    comp.info.deinit(gpa);
}

pub fn save(comp: *PlayerResetComponent, fs: *FileSystem, arena: Allocator) !void {
    const path = try std.fmt.allocPrint(arena, "player/{}/{s}", .{ comp.player_id, ResetInfo.data_path });
    const serialized = try file_util.serializeZon(arena, comp.info);
    try fs.writeFile(path, serialized);
}
