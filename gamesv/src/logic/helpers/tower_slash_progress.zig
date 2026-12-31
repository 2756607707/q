const std = @import("std");
const common = @import("common");
const file_util = @import("../../fs/file_util.zig");
const TowerState = @import("../../fs/TowerState.zig");
const SlashAndTowerInfo = @import("../../fs/SlashAndTowerInfo.zig");

const FileSystem = common.FileSystem;

/// Tower/Slash progress live in optional save files created once the player
/// enters those modes. Absent or unreadable → schema default, which the
/// condition evaluator reads as "not passed yet" (fail closed, not unlocked).
pub fn loadTowerState(gpa: std.mem.Allocator, fs: *FileSystem, player_id: i32) ?TowerState {
    var scratch = std.heap.ArenaAllocator.init(gpa);
    defer scratch.deinit();
    return file_util.loadZon(
        TowerState,
        gpa,
        scratch.allocator(),
        fs,
        "player/{d}/{s}",
        .{ player_id, TowerState.data_path },
    ) catch |err| blk: {
        std.log.scoped(.tower_progress).err("load tower state for {d}: {t}", .{ player_id, err });
        break :blk null;
    };
}

pub fn loadSlashInfo(gpa: std.mem.Allocator, fs: *FileSystem, player_id: i32) ?SlashAndTowerInfo {
    var scratch = std.heap.ArenaAllocator.init(gpa);
    defer scratch.deinit();
    return file_util.loadZon(
        SlashAndTowerInfo,
        gpa,
        scratch.allocator(),
        fs,
        "player/{d}/{s}",
        .{ player_id, SlashAndTowerInfo.data_path },
    ) catch |err| blk: {
        std.log.scoped(.tower_progress).err("load slash tower info for {d}: {t}", .{ player_id, err });
        break :blk null;
    };
}
