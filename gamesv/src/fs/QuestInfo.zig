const QuestInfo = @This();
const std = @import("std");

const Allocator = std.mem.Allocator;

pub const default: QuestInfo = .{};
pub const data_path = "quest_info";

pub const VarEntry = struct {
    scope: u8 = 0, // 0 self, 1 global, 2 other/entity
    key: []const u8 = "",
    kind: u8 = 0, // 0 int, 1 bool, 2 string
    int_value: i64 = 0,
    bool_value: bool = false,
    str_value: []const u8 = "",
    ref_id: i64 = 0,
};

pub const EntityStateEntry = struct {
    entity_id: i64 = 0,
    state: []const u8 = "",
};

pub const NodeHistoryEntry = struct {
    quest_id: i32 = 0,
    node_id: i32 = 0,
};

pub const ActionMark = struct {
    quest_id: i32 = 0,
    node_id: i32 = 0,
    phase: u8 = 0,
    key: i64 = 0,
};

finished: []i32 = &.{},
region_badge_ids: []i32 = &.{},
rewarded: []i32 = &.{},
reward_ledger_version: i32 = 0,
current: i32 = 0,
step: i32 = 0,
// The elemental core this player carried out of a 底座 and has not put back.
// A take-out is a real inventory-like transfer, so it must survive a reconnect
// or the next CheckIsTargetHoldElementalBox would wrongly read "empty-handed".
held_elemental_box_id: i32 = 0,
held_elemental_source_id: i32 = 0,
held_elemental_type: []const u8 = "",
held_elemental_state: []const u8 = "",
held_elemental_priority: i32 = 1,
// Deferred per-step outcome that must survive a reconnect: 0 none,
// 1 flow ended (completion packets pending), 2 step completed (finish flow
// pending/not started), 3 finish flow ended (advance pending). Only the side
// engine writes this; the story engine leaves it at 0.
step_action: i32 = 0,
// Next entry of the step's finish_flows list to play; steps may chain several
// finish cutscenes and all but the first used to be skipped.
finish_flow_index: i32 = 0,
flow_inc: i64 = 1000,
vars: []VarEntry = &.{},
entity_states: []EntityStateEntry = &.{},
node_history: []NodeHistoryEntry = &.{},
completed_level_plays: []i32 = &.{},
action_marks: []ActionMark = &.{},

pub fn hasFinished(info: QuestInfo, quest_id: i32) bool {
    for (info.finished) |id| {
        if (id == quest_id) return true;
    }
    return false;
}

pub fn addFinished(info: *QuestInfo, gpa: Allocator, quest_id: i32) !void {
    if (hasFinished(info.*, quest_id)) return;

    const new_finished = try gpa.alloc(i32, info.finished.len + 1);
    @memcpy(new_finished[0..info.finished.len], info.finished);
    new_finished[info.finished.len] = quest_id;

    if (info.finished.len != 0) gpa.free(info.finished);
    info.finished = new_finished;
}

pub fn clearFinished(info: *QuestInfo, gpa: Allocator) void {
    if (info.finished.len != 0) gpa.free(info.finished);
    info.finished = &.{};
}

pub fn hasRewarded(info: QuestInfo, quest_id: i32) bool {
    for (info.rewarded) |id| {
        if (id == quest_id) return true;
    }
    return false;
}

pub fn addRewarded(info: *QuestInfo, gpa: Allocator, quest_id: i32) !void {
    if (hasRewarded(info.*, quest_id)) return;

    const new_rewarded = try gpa.alloc(i32, info.rewarded.len + 1);
    @memcpy(new_rewarded[0..info.rewarded.len], info.rewarded);
    new_rewarded[info.rewarded.len] = quest_id;

    if (info.rewarded.len != 0) gpa.free(info.rewarded);
    info.rewarded = new_rewarded;
}

pub fn removeRewarded(info: *QuestInfo, gpa: Allocator, quest_id: i32) void {
    var found: ?usize = null;
    for (info.rewarded, 0..) |id, i| {
        if (id == quest_id) {
            found = i;
            break;
        }
    }
    const index = found orelse return;

    const new_len = info.rewarded.len - 1;
    const new_rewarded = gpa.alloc(i32, new_len) catch return;
    @memcpy(new_rewarded[0..index], info.rewarded[0..index]);
    @memcpy(new_rewarded[index..], info.rewarded[index + 1 ..]);

    if (info.rewarded.len != 0) gpa.free(info.rewarded);
    info.rewarded = new_rewarded;
}

pub fn clearRewarded(info: *QuestInfo, gpa: Allocator) void {
    if (info.rewarded.len != 0) gpa.free(info.rewarded);
    info.rewarded = &.{};
}

pub fn findVar(info: *const QuestInfo, scope: u8, key: []const u8, ref_id: i64) ?VarEntry {
    for (info.vars) |entry| {
        if (entry.scope != scope) continue;
        if (entry.ref_id != ref_id) continue;
        if (!std.mem.eql(u8, entry.key, key)) continue;
        return entry;
    }
    return null;
}

pub fn setVar(
    info: *QuestInfo,
    gpa: Allocator,
    scope: u8,
    key: []const u8,
    ref_id: i64,
    kind: u8,
    int_value: i64,
    bool_value: bool,
    str_value: []const u8,
) !void {
    if (key.len == 0) return;
    for (info.vars) |*entry| {
        if (entry.scope != scope or entry.ref_id != ref_id) continue;
        if (!std.mem.eql(u8, entry.key, key)) continue;
        entry.kind = kind;
        entry.int_value = int_value;
        entry.bool_value = bool_value;
        const new_str: []const u8 = if (kind == 2) try gpa.dupe(u8, str_value) else &[_]u8{};
        if (entry.str_value.len != 0) gpa.free(entry.str_value);
        entry.str_value = new_str;
        return;
    }

    const key_copy = try gpa.dupe(u8, key);
    errdefer gpa.free(key_copy);
    const str_copy: []const u8 = if (kind == 2) try gpa.dupe(u8, str_value) else &[_]u8{};
    errdefer if (str_copy.len != 0) gpa.free(str_copy);

    const next = try gpa.alloc(VarEntry, info.vars.len + 1);
    @memcpy(next[0..info.vars.len], info.vars);
    next[info.vars.len] = .{
        .scope = scope,
        .key = key_copy,
        .kind = kind,
        .int_value = int_value,
        .bool_value = bool_value,
        .str_value = str_copy,
        .ref_id = ref_id,
    };
    if (info.vars.len != 0) gpa.free(info.vars);
    info.vars = next;
}

pub fn getEntityState(info: *const QuestInfo, entity_id: i64) ?[]const u8 {
    for (info.entity_states) |entry| {
        if (entry.entity_id == entity_id) return entry.state;
    }
    return null;
}

pub fn setEntityState(info: *QuestInfo, gpa: Allocator, entity_id: i64, state: []const u8) !void {
    for (info.entity_states) |*entry| {
        if (entry.entity_id != entity_id) continue;
        if (std.mem.eql(u8, entry.state, state)) return;
        const copy = try gpa.dupe(u8, state);
        if (entry.state.len != 0) gpa.free(entry.state);
        entry.state = copy;
        return;
    }
    const copy = try gpa.dupe(u8, state);
    errdefer gpa.free(copy);
    const next = try gpa.alloc(EntityStateEntry, info.entity_states.len + 1);
    @memcpy(next[0..info.entity_states.len], info.entity_states);
    next[info.entity_states.len] = .{ .entity_id = entity_id, .state = copy };
    if (info.entity_states.len != 0) gpa.free(info.entity_states);
    info.entity_states = next;
}

pub fn hasNodeHistory(info: *const QuestInfo, quest_id: i32, node_id: i32) bool {
    for (info.node_history) |entry| {
        if (entry.quest_id == quest_id and entry.node_id == node_id) return true;
    }
    return false;
}

pub fn addNodeHistory(info: *QuestInfo, gpa: Allocator, quest_id: i32, node_id: i32) !void {
    if (hasNodeHistory(info, quest_id, node_id)) return;
    const next = try gpa.alloc(NodeHistoryEntry, info.node_history.len + 1);
    @memcpy(next[0..info.node_history.len], info.node_history);
    next[info.node_history.len] = .{ .quest_id = quest_id, .node_id = node_id };
    if (info.node_history.len != 0) gpa.free(info.node_history);
    info.node_history = next;
}

pub fn hasLevelPlay(info: *const QuestInfo, id: i32) bool {
    for (info.completed_level_plays) |entry| {
        if (entry == id) return true;
    }
    return false;
}

pub fn addLevelPlay(info: *QuestInfo, gpa: Allocator, id: i32) !void {
    if (id <= 0 or hasLevelPlay(info, id)) return;
    const next = try gpa.alloc(i32, info.completed_level_plays.len + 1);
    @memcpy(next[0..info.completed_level_plays.len], info.completed_level_plays);
    next[info.completed_level_plays.len] = id;
    if (info.completed_level_plays.len != 0) gpa.free(info.completed_level_plays);
    info.completed_level_plays = next;
}

pub fn hasActionMark(info: *const QuestInfo, quest_id: i32, node_id: i32, phase: u8, key: i64) bool {
    for (info.action_marks) |entry| {
        if (entry.quest_id == quest_id and entry.node_id == node_id and entry.phase == phase and entry.key == key) return true;
    }
    return false;
}

pub fn addActionMark(info: *QuestInfo, gpa: Allocator, quest_id: i32, node_id: i32, phase: u8, key: i64) !void {
    if (hasActionMark(info, quest_id, node_id, phase, key)) return;
    const next = try gpa.alloc(ActionMark, info.action_marks.len + 1);
    @memcpy(next[0..info.action_marks.len], info.action_marks);
    next[info.action_marks.len] = .{ .quest_id = quest_id, .node_id = node_id, .phase = phase, .key = key };
    if (info.action_marks.len != 0) gpa.free(info.action_marks);
    info.action_marks = next;
}

pub fn deinit(info: QuestInfo, gpa: Allocator) void {
    std.zon.parse.free(gpa, info);
}
