const TutorialState = @This();
const std = @import("std");

pub const data_path = "tutorial_info";

pub const Entry = struct {
    Id: i32 = 0,
    CreateTime: u32 = 0,
    RewardClaimed: bool = false,
};

unlocked: []const Entry = &.{},

pub const default: TutorialState = .{};

pub fn deinit(info: TutorialState, gpa: std.mem.Allocator) void {
    std.zon.parse.free(gpa, info);
}

pub fn find(info: *TutorialState, id: i32) ?*Entry {
    for (info.unlocked, 0..) |entry, i| {
        if (entry.Id == id) return @constCast(&info.unlocked[i]);
    }
    return null;
}

pub fn unlock(info: *TutorialState, gpa: std.mem.Allocator, id: i32, create_time: u32) !*Entry {
    if (info.find(id)) |entry| return entry;
    var list: std.ArrayList(Entry) = .empty;
    errdefer list.deinit(gpa);
    try list.appendSlice(gpa, info.unlocked);
    try list.append(gpa, .{
        .Id = id,
        .CreateTime = create_time,
        .RewardClaimed = false,
    });
    const owned = try list.toOwnedSlice(gpa);
    if (info.unlocked.len != 0) gpa.free(info.unlocked);
    info.unlocked = owned;
    return info.find(id).?;
}
