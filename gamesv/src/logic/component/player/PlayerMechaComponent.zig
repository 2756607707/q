const PlayerMechaComponent = @This();
const std = @import("std");
const common = @import("common");
const file_util = @import("../../../fs/file_util.zig");

const MechaInfo = @import("../../../fs/MechaInfo.zig");
const Assets = @import("../../../data/Assets.zig");
const Allocator = std.mem.Allocator;
const FileSystem = common.FileSystem;

player_id: i32,
info: MechaInfo,

pub fn init(gpa: Allocator, fs: *FileSystem, assets: *const Assets, player_id: i32) !PlayerMechaComponent {
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const loaded = try file_util.loadZon(
        MechaInfo,
        gpa,
        arena,
        fs,
        "player/{}/{s}",
        .{ player_id, MechaInfo.data_path },
    );
    var info = loaded orelse MechaInfo{};
    errdefer info.deinit(gpa);

    const should_save = loaded == null;
    if (should_save) try info.addDefaults(gpa, assets);

    var comp: PlayerMechaComponent = .{
        .player_id = player_id,
        .info = info,
    };
    if (should_save) try comp.save(fs, arena);

    return comp;
}

pub fn deinit(comp: *PlayerMechaComponent, gpa: Allocator) void {
    comp.info.deinit(gpa);
}

pub fn save(comp: *PlayerMechaComponent, fs: *FileSystem, arena: Allocator) !void {
    const path = try std.fmt.allocPrint(arena, "player/{}/{s}", .{ comp.player_id, MechaInfo.data_path });
    const serialized = try file_util.serializeZon(arena, comp.info);
    try fs.writeFile(path, serialized);
}
