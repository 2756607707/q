const FlowInfo = @This();
const std = @import("std");

const Allocator = std.mem.Allocator;

pub const default: FlowInfo = .{};
pub const data_path = "flow_info";
pub const max_entries: usize = 64;

pub const Entry = struct {
    inc_id: i64 = 0,
    flow_list_name: []const u8 = "",
    flow_id: i32 = 0,
    state_id: i32 = 0,
    started_ms: i64 = 0,
    ended_ms: i64 = 0,
    ended: bool = false,
    is_skip: bool = false,
    client_error: bool = false,
    option_count: i32 = 0,
    action_count: i32 = 0,
    restart_count: i32 = 0,
    safe_teleport_count: i32 = 0,
    has_end_pos: bool = false,
    end_pos_x: f32 = 0,
    end_pos_y: f32 = 0,
    end_pos_z: f32 = 0,
    end_yaw: f32 = 0,
    talk_id: i32 = 0,
    talk_action_id: i32 = 0,
};

entries: []Entry = &.{},
active_inc: i64 = 0,
last_end_inc: i64 = 0,

pub fn findIndex(info: *const FlowInfo, inc_id: i64) ?usize {
    for (info.entries, 0..) |entry, i| {
        if (entry.inc_id == inc_id) return i;
    }
    return null;
}

fn trimEntries(info: *FlowInfo, gpa: Allocator) void {
    if (info.entries.len <= max_entries) return;
    const drop = info.entries.len - max_entries;
    const next = gpa.alloc(Entry, max_entries) catch return;
    @memcpy(next, info.entries[drop..]);
    for (info.entries[0..drop]) |entry| {
        if (entry.flow_list_name.len != 0) gpa.free(entry.flow_list_name);
    }
    gpa.free(info.entries);
    info.entries = next;
}

pub fn ensureEntry(info: *FlowInfo, gpa: Allocator, inc_id: i64) !usize {
    if (findIndex(info, inc_id)) |idx| return idx;
    const next = try gpa.alloc(Entry, info.entries.len + 1);
    @memcpy(next[0..info.entries.len], info.entries);
    next[info.entries.len] = .{ .inc_id = inc_id };
    if (info.entries.len != 0) gpa.free(info.entries);
    info.entries = next;
    trimEntries(info, gpa);
    return findIndex(info, inc_id) orelse info.entries.len - 1;
}

pub fn setFlowName(entry: *Entry, gpa: Allocator, name: []const u8) void {
    if (name.len == 0) return;
    if (std.mem.eql(u8, entry.flow_list_name, name)) return;
    const copy = gpa.dupe(u8, name) catch return;
    if (entry.flow_list_name.len != 0) gpa.free(entry.flow_list_name);
    entry.flow_list_name = copy;
}

pub fn deinit(info: FlowInfo, gpa: Allocator) void {
    std.zon.parse.free(gpa, info);
}
