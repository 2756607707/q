const TeleportState = @This();
const std = @import("std");

const Allocator = std.mem.Allocator;

pub const default: TeleportState = .{};
pub const data_path = "teleport_state";

unlocked: []i32 = &.{},

pub fn has(info: *const TeleportState, teleport_id: i32) bool {
    for (info.unlocked) |id| {
        if (id == teleport_id) return true;
    }
    return false;
}

pub fn unlock(info: *TeleportState, gpa: Allocator, teleport_id: i32) !bool {
    if (teleport_id <= 0) return false;
    if (info.has(teleport_id)) return false;

    const next = try gpa.alloc(i32, info.unlocked.len + 1);
    @memcpy(next[0..info.unlocked.len], info.unlocked);
    next[info.unlocked.len] = teleport_id;
    if (info.unlocked.len != 0) gpa.free(info.unlocked);
    info.unlocked = next;
    return true;
}

pub fn deinit(info: TeleportState, gpa: Allocator) void {
    std.zon.parse.free(gpa, info);
}
