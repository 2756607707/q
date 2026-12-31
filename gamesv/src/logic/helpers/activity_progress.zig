const std = @import("std");
const common = @import("common");
const file_util = @import("../../fs/file_util.zig");
const comp_util = @import("../component/comp_util.zig");
const ActivityProgressInfo = @import("../../fs/ActivityProgressInfo.zig");

const FileSystem = common.FileSystem;

pub fn load(fs: *FileSystem, allocator: std.mem.Allocator, player_id: i32) !ActivityProgressInfo {
    return try file_util.loadZon(
        ActivityProgressInfo,
        allocator,
        allocator,
        fs,
        "player/{d}/{s}",
        .{ player_id, ActivityProgressInfo.data_path },
    ) orelse .{};
}

/// Read-only variant for hot paths (a quest tick re-runs this every 500ms):
/// a missing save is `.{}`, never a newly written file, and the parse is
/// owned entirely by the caller's arena so nothing needs freeing.
pub fn read(arena: std.mem.Allocator, fs: *FileSystem, player_id: i32) !ActivityProgressInfo {
    return try file_util.loadZon(
        ActivityProgressInfo,
        arena,
        arena,
        fs,
        "player/{d}/{s}",
        .{ player_id, ActivityProgressInfo.data_path },
    ) orelse .{};
}

pub fn save(fs: *FileSystem, allocator: std.mem.Allocator, player_id: i32, info: ActivityProgressInfo) !void {
    const path = try std.fmt.allocPrint(allocator, "player/{d}/{s}", .{ player_id, ActivityProgressInfo.data_path });
    try comp_util.saveStruct(fs, info, path, allocator);
}

pub fn prepareSave(
    arena: std.mem.Allocator,
    player_id: i32,
    info: ActivityProgressInfo,
) !FileSystem.Save {
    return .{
        .path = try std.fmt.allocPrint(arena, "player/{d}/{s}", .{ player_id, ActivityProgressInfo.data_path }),
        .content = try file_util.serializeZon(arena, info),
    };
}

pub fn get(info: ActivityProgressInfo, activity_id: i32, group: i32, key: i32, fallback: i64) i64 {
    return ActivityProgressInfo.get(info, activity_id, group, key, fallback);
}

pub fn set(
    arena: std.mem.Allocator,
    info: ActivityProgressInfo,
    activity_id: i32,
    group: i32,
    key: i32,
    value: i64,
) !ActivityProgressInfo {
    var next = info;
    if (ActivityProgressInfo.findIndex(info, activity_id, group, key)) |index| {
        const entries = try arena.dupe(ActivityProgressInfo.Entry, info.entries);
        entries[index].value = value;
        next.entries = entries;
        return next;
    }
    const entries = try arena.alloc(ActivityProgressInfo.Entry, info.entries.len + 1);
    if (info.entries.len != 0) @memcpy(entries[0..info.entries.len], info.entries);
    entries[info.entries.len] = .{
        .activity_id = activity_id,
        .group = group,
        .key = key,
        .value = value,
    };
    next.entries = entries;
    return next;
}

pub fn add(
    arena: std.mem.Allocator,
    info: ActivityProgressInfo,
    activity_id: i32,
    group: i32,
    key: i32,
    delta: i64,
) !ActivityProgressInfo {
    const current = ActivityProgressInfo.get(info, activity_id, group, key, 0);
    return try set(arena, info, activity_id, group, key, current + delta);
}

pub fn clearGroup(
    arena: std.mem.Allocator,
    info: ActivityProgressInfo,
    activity_id: i32,
    group: i32,
) !ActivityProgressInfo {
    var count: usize = 0;
    for (info.entries) |entry| {
        if (entry.activity_id == activity_id and entry.group == group) continue;
        count += 1;
    }
    if (count == info.entries.len) return info;
    const entries = try arena.alloc(ActivityProgressInfo.Entry, count);
    var out_index: usize = 0;
    for (info.entries) |entry| {
        if (entry.activity_id == activity_id and entry.group == group) continue;
        entries[out_index] = entry;
        out_index += 1;
    }
    var next = info;
    next.entries = entries;
    return next;
}
