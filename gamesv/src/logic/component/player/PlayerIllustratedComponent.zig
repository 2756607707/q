const PlayerIllustratedComponent = @This();
const std = @import("std");
const common = @import("common");
const file_util = @import("../../../fs/file_util.zig");
const IllustratedInfo = @import("../../../fs/IllustratedInfo.zig");

const Allocator = std.mem.Allocator;
const FileSystem = common.FileSystem;

player_id: i32,
info: IllustratedInfo,

pub fn init(gpa: Allocator, fs: *FileSystem, player_id: i32) !PlayerIllustratedComponent {
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    return .{
        .player_id = player_id,
        .info = try file_util.loadOrCreateZon(
            IllustratedInfo,
            gpa,
            arena,
            fs,
            "player/{}/{s}",
            .{ player_id, IllustratedInfo.data_path },
        ),
    };
}

pub fn deinit(comp: *PlayerIllustratedComponent, gpa: Allocator) void {
    comp.info.deinit(gpa);
}

// Serializes `next` (which may borrow arena memory), writes it, then swaps in
// an owned copy parsed with gpa. On failure the old in-memory info is kept.
pub fn applyInfo(
    comp: *PlayerIllustratedComponent,
    fs: *FileSystem,
    gpa: Allocator,
    arena: Allocator,
    next: IllustratedInfo,
) !void {
    const path = try std.fmt.allocPrint(arena, "player/{}/{s}", .{ comp.player_id, IllustratedInfo.data_path });
    const serialized = try file_util.serializeZon(arena, next);
    try fs.writeFile(path, serialized);
    const owned = try file_util.parseZon(IllustratedInfo, gpa, serialized, null);
    const old = comp.info;
    comp.info = owned;
    old.deinit(gpa);
}
