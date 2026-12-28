const PlayerSettingsComponent = @This();
const std = @import("std");
const common = @import("common");
const file_util = @import("../../../fs/file_util.zig");
const CameraSettings = @import("../../../fs/CameraSettings.zig");
const PlayerSettingsInfo = @import("../../../fs/PlayerSettingsInfo.zig");

const Allocator = std.mem.Allocator;
const FileSystem = common.FileSystem;
const log = std.log.scoped(.settings);

player_id: i32,
camera: CameraSettings,
info: PlayerSettingsInfo = .{},

pub fn init(gpa: Allocator, fs: *FileSystem, player_id: i32) !PlayerSettingsComponent {
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const camera = try file_util.loadOrCreateZon(
        CameraSettings,
        gpa,
        arena,
        fs,
        "player/{}/settings/camera",
        .{player_id},
    );

    const loaded_info = file_util.loadZon(
        PlayerSettingsInfo,
        gpa,
        arena,
        fs,
        PlayerSettingsInfo.data_path,
        .{player_id},
    ) catch |err| blk: {
        log.err("failed to load player settings for {d}: {t}", .{ player_id, err });
        break :blk null;
    };

    return .{
        .player_id = player_id,
        .camera = camera,
        .info = loaded_info orelse .{},
    };
}

pub fn deinit(comp: *PlayerSettingsComponent, gpa: Allocator) void {
    comp.camera.deinit(gpa);
    comp.info.deinit(gpa);
}

pub fn save(comp: *PlayerSettingsComponent, fs: *FileSystem, arena: Allocator) !void {
    const path = try std.fmt.allocPrint(arena, "player/{}/settings/camera", .{comp.player_id});
    const serialized = try file_util.serializeZon(arena, comp.camera);
    try fs.writeFile(path, serialized);
}

// Serializes `next` (which may borrow arena memory), writes it, then swaps in
// an owned copy parsed with gpa. On failure the old in-memory info is kept.
pub fn applyInfo(
    comp: *PlayerSettingsComponent,
    fs: *FileSystem,
    gpa: Allocator,
    arena: Allocator,
    next: PlayerSettingsInfo,
) !void {
    const path = try std.fmt.allocPrint(arena, "player/{}/settings/general", .{comp.player_id});
    const serialized = try file_util.serializeZon(arena, next);
    try fs.writeFile(path, serialized);
    const owned = try file_util.parseZon(PlayerSettingsInfo, gpa, serialized, null);
    const old = comp.info;
    comp.info = owned;
    old.deinit(gpa);
}
