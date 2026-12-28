const PlayerRegionalActivityComponent = @This();
const std = @import("std");
const common = @import("common");
const file_util = @import("../../../fs/file_util.zig");
const RegionActivityInfo = @import("../../../fs/RegionActivityInfo.zig");

const Allocator = std.mem.Allocator;
const FileSystem = common.FileSystem;
const log = std.log.scoped(.region_activity);

player_id: i32,
info: RegionActivityInfo,

pub fn init(gpa: Allocator, fs: *FileSystem, player_id: i32) !PlayerRegionalActivityComponent {
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const loaded = file_util.loadZon(
        RegionActivityInfo,
        gpa,
        arena,
        fs,
        "player/{}/{s}",
        .{ player_id, RegionActivityInfo.data_path },
    ) catch |err| blk: {
        log.err("failed to load region activity state for {d}: {t}", .{ player_id, err });
        break :blk null;
    };

    return .{
        .player_id = player_id,
        .info = loaded orelse .{},
    };
}

pub fn deinit(comp: *PlayerRegionalActivityComponent, gpa: Allocator) void {
    comp.info.deinit(gpa);
}

pub fn save(comp: *PlayerRegionalActivityComponent, fs: *FileSystem, arena: Allocator) !void {
    const path = try std.fmt.allocPrint(arena, "player/{}/{s}", .{ comp.player_id, RegionActivityInfo.data_path });
    const serialized = try file_util.serializeZon(arena, comp.info);
    try fs.writeFile(path, serialized);
}

pub fn commit(
    comp: *PlayerRegionalActivityComponent,
    gpa: Allocator,
    fs: *FileSystem,
    arena: Allocator,
    next: RegionActivityInfo,
) !void {
    const path = try std.fmt.allocPrint(arena, "player/{}/{s}", .{ comp.player_id, RegionActivityInfo.data_path });
    const serialized = try file_util.serializeZon(arena, next);
    try fs.writeFile(path, serialized);
    comp.info.deinit(gpa);
    comp.info = next;
}
