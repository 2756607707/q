const ActivityProgressInfo = @This();
const std = @import("std");

pub const default: ActivityProgressInfo = .{};
pub const data_path = "activity_progress_info";

pub const Entry = struct {
    activity_id: i32 = 0,
    group: i32 = 0,
    key: i32 = 0,
    value: i64 = 0,
};

entries: []const Entry = &.{},

pub fn findIndex(info: ActivityProgressInfo, activity_id: i32, group: i32, key: i32) ?usize {
    for (info.entries, 0..) |entry, index| {
        if (entry.activity_id == activity_id and entry.group == group and entry.key == key) return index;
    }
    return null;
}

pub fn get(info: ActivityProgressInfo, activity_id: i32, group: i32, key: i32, fallback: i64) i64 {
    if (findIndex(info, activity_id, group, key)) |index| return info.entries[index].value;
    return fallback;
}
