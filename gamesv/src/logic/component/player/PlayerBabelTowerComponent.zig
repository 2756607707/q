const PlayerBabelTowerComponent = @This();
const std = @import("std");
const common = @import("common");
const file_util = @import("../../../fs/file_util.zig");

const BabelTowerInfo = @import("../../../fs/BabelTowerInfo.zig");
const Allocator = std.mem.Allocator;
const FileSystem = common.FileSystem;

player_id: i32,
info: BabelTowerInfo,

pub fn init(gpa: Allocator, fs: *FileSystem, player_id: i32) !PlayerBabelTowerComponent {
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const loaded = file_util.loadZon(
        BabelTowerInfo,
        gpa,
        arena,
        fs,
        "player/{d}/{s}",
        .{ player_id, BabelTowerInfo.data_path },
    ) catch |err| blk: {
        std.log.scoped(.babel_tower).err("failed to load babel tower info for {d}: {t}", .{ player_id, err });
        break :blk null;
    };

    return .{
        .player_id = player_id,
        .info = loaded orelse .{},
    };
}

pub fn deinit(comp: *PlayerBabelTowerComponent, gpa: Allocator) void {
    comp.info.deinit(gpa);
}

pub fn save(comp: *PlayerBabelTowerComponent, fs: *FileSystem, arena: Allocator) !void {
    const path = try std.fmt.allocPrint(arena, "player/{d}/{s}", .{ comp.player_id, BabelTowerInfo.data_path });
    const serialized = try file_util.serializeZon(arena, comp.info);
    try fs.writeFile(path, serialized);
}
