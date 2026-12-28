const PlayerPhotoMemoryComponent = @This();
const std = @import("std");
const common = @import("common");
const file_util = @import("../../../fs/file_util.zig");

const PhotoMemoryInfo = @import("../../../fs/PhotoMemoryInfo.zig");
const Allocator = std.mem.Allocator;
const FileSystem = common.FileSystem;

player_id: i32,
info: PhotoMemoryInfo,

pub fn init(gpa: Allocator, fs: *FileSystem, player_id: i32) !PlayerPhotoMemoryComponent {
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    return .{
        .player_id = player_id,
        .info = try file_util.loadOrCreateZon(
            PhotoMemoryInfo,
            gpa,
            arena,
            fs,
            "player/{}/{s}",
            .{ player_id, PhotoMemoryInfo.data_path },
        ),
    };
}

pub fn deinit(comp: *PlayerPhotoMemoryComponent, gpa: Allocator) void {
    comp.info.deinit(gpa);
}

pub fn save(comp: *PlayerPhotoMemoryComponent, fs: *FileSystem, arena: Allocator) !void {
    const path = try std.fmt.allocPrint(arena, "player/{}/{s}", .{ comp.player_id, PhotoMemoryInfo.data_path });
    const serialized = try file_util.serializeZon(arena, comp.info);
    try fs.writeFile(path, serialized);
}
