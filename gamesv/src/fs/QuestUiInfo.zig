const QuestUiInfo = @This();
const std = @import("std");

const Allocator = std.mem.Allocator;

pub const default: QuestUiInfo = .{};
pub const data_path = "quest_ui_info";

pub const BranchSelection = struct {
    page_id: i32 = 0,
    cur_branch: i32 = 0,
    complete_branches: []const i32 = &.{},
};

focus_quest_id: i32 = 0,
tracked_quest_id: i32 = 0,
red_dots: []const i32 = &.{},
abandoned_quests: []const i32 = &.{},
offered_quests: []const i32 = &.{},
branches: []BranchSelection = &.{},
tree_nodes_unlocked: []const i32 = &.{},
tree_chapters_unlocked: []const i32 = &.{},
branch_timepoints_unlocked: []const i32 = &.{},
branch_groups_unlocked: []const i32 = &.{},
review_last_finished_count: i32 = -1,
review_last_current: i32 = -1,
review_last_side_finished_count: i32 = -1,

pub fn contains(values: []const i32, needle: i32) bool {
    for (values) |value| {
        if (value == needle) return true;
    }
    return false;
}

pub fn addUnique(list: *[]const i32, gpa: Allocator, value: i32) !void {
    if (contains(list.*, value)) return;
    const next = try gpa.alloc(i32, list.len + 1);
    @memcpy(next[0..list.len], list.*);
    next[list.len] = value;
    if (list.len != 0) gpa.free(list.*);
    list.* = next;
}

pub fn removeValue(list: *[]const i32, gpa: Allocator, value: i32) void {
    var found: ?usize = null;
    for (list.*, 0..) |item, i| {
        if (item == value) {
            found = i;
            break;
        }
    }
    const index = found orelse return;
    const next_len = list.len - 1;
    if (next_len == 0) {
        if (list.len != 0) gpa.free(list.*);
        list.* = &.{};
        return;
    }
    const next = gpa.alloc(i32, next_len) catch return;
    @memcpy(next[0..index], list.*[0..index]);
    @memcpy(next[index..], list.*[index + 1 ..]);
    if (list.len != 0) gpa.free(list.*);
    list.* = next;
}

pub fn replaceIntList(list: *[]const i32, gpa: Allocator, values: []const i32) !bool {
    if (std.mem.eql(i32, list.*, values)) return false;
    const next = if (values.len == 0) &[_]i32{} else try gpa.dupe(i32, values);
    if (list.len != 0) gpa.free(list.*);
    list.* = next;
    return true;
}

pub fn findBranch(info: *QuestUiInfo, page_id: i32) ?*BranchSelection {
    for (info.branches) |*entry| {
        if (entry.page_id == page_id) return entry;
    }
    return null;
}

pub fn findBranchConst(info: *const QuestUiInfo, page_id: i32) ?*const BranchSelection {
    for (info.branches) |*entry| {
        if (entry.page_id == page_id) return entry;
    }
    return null;
}

pub fn setBranch(info: *QuestUiInfo, gpa: Allocator, page_id: i32, cur_branch: i32, complete: []const i32) !void {
    var idx: ?usize = null;
    for (info.branches, 0..) |entry, i| {
        if (entry.page_id == page_id) {
            idx = i;
            break;
        }
    }
    if (idx) |i| {
        const complete_copy = if (complete.len == 0) &[_]i32{} else try gpa.dupe(i32, complete);
        if (info.branches[i].complete_branches.len != 0) gpa.free(info.branches[i].complete_branches);
        info.branches[i].cur_branch = cur_branch;
        info.branches[i].complete_branches = complete_copy;
        return;
    }
    const next = try gpa.alloc(BranchSelection, info.branches.len + 1);
    @memcpy(next[0..info.branches.len], info.branches);
    const complete_copy = if (complete.len == 0) &[_]i32{} else try gpa.dupe(i32, complete);
    next[info.branches.len] = .{
        .page_id = page_id,
        .cur_branch = cur_branch,
        .complete_branches = complete_copy,
    };
    if (info.branches.len != 0) gpa.free(info.branches);
    info.branches = next;
}

pub fn deinit(info: QuestUiInfo, gpa: Allocator) void {
    std.zon.parse.free(gpa, info);
}
