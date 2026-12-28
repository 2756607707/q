const DungeonInfo = @This();
const std = @import("std");

const Allocator = std.mem.Allocator;

pub const default: DungeonInfo = .{};
pub const data_path = "dungeon_info";

pub const CountEntry = struct {
    key: i32,
    value: i32,
};

pub const CycleEntry = struct {
    key: i32,
    value: i64,
};

pub const NodeStateEntry = struct {
    instance_id: i32,
    node_id: i32,
    state: i32,
};

reward_counts: []CountEntry = &.{},
reward_cycles: []CycleEntry = &.{},
shared_counts: []CountEntry = &.{},
shared_cycles: []CycleEntry = &.{},
enter_counts: []CountEntry = &.{},
enter_cycles: []CycleEntry = &.{},
finish_counts: []CountEntry = &.{},
finish_runs: []CycleEntry = &.{},
// Highest reached play-node state per (instance, node). Feeds the
// CheckInstPlayNodeState condition, which otherwise fail-closes.
node_states: []NodeStateEntry = &.{},
current_instance_id: i32 = 0,
origin_instance_id: i32 = 8,
run_id: i64 = 0,
claimed_run_id: i64 = 0,

pub fn getCount(entries: []const CountEntry, key: i32) i32 {
    for (entries) |entry| {
        if (entry.key == key) return entry.value;
    }
    return 0;
}

pub fn getCycle(entries: []const CycleEntry, key: i32) i64 {
    for (entries) |entry| {
        if (entry.key == key) return entry.value;
    }
    return 0;
}

pub fn setCount(entries: *[]CountEntry, gpa: Allocator, key: i32, value: i32) !void {
    for (entries.*) |*entry| {
        if (entry.key == key) {
            entry.value = value;
            return;
        }
    }
    const next = try gpa.alloc(CountEntry, entries.len + 1);
    @memcpy(next[0..entries.len], entries.*);
    next[entries.len] = .{ .key = key, .value = value };
    if (entries.len != 0) gpa.free(entries.*);
    entries.* = next;
}

pub fn setCycle(entries: *[]CycleEntry, gpa: Allocator, key: i32, value: i64) !void {
    for (entries.*) |*entry| {
        if (entry.key == key) {
            entry.value = value;
            return;
        }
    }
    const next = try gpa.alloc(CycleEntry, entries.len + 1);
    @memcpy(next[0..entries.len], entries.*);
    next[entries.len] = .{ .key = key, .value = value };
    if (entries.len != 0) gpa.free(entries.*);
    entries.* = next;
}

pub fn recordFinish(info: *DungeonInfo, gpa: Allocator, instance_id: i32, run_id: i64) !bool {
    if (instance_id <= 0) return false;
    const last_run = getCycle(info.finish_runs, instance_id);
    if (run_id != 0 and last_run == run_id) return false;
    const base = getCount(info.finish_counts, instance_id);
    const next = if (base == std.math.maxInt(i32)) base else base + 1;
    try setCount(&info.finish_counts, gpa, instance_id, next);
    if (run_id != 0) try setCycle(&info.finish_runs, gpa, instance_id, run_id);
    return true;
}

pub fn getNodeState(info: *const DungeonInfo, instance_id: i32, node_id: i32) i32 {
    for (info.node_states) |entry| {
        if (entry.instance_id == instance_id and entry.node_id == node_id) return entry.state;
    }
    return 0;
}

/// Keeps the highest state reached, so re-entering an instance never lowers it.
pub fn setNodeState(
    info: *DungeonInfo,
    gpa: Allocator,
    instance_id: i32,
    node_id: i32,
    state: i32,
) !bool {
    if (instance_id <= 0 or node_id <= 0 or state <= 0) return false;
    for (info.node_states) |*entry| {
        if (entry.instance_id == instance_id and entry.node_id == node_id) {
            if (entry.state >= state) return false;
            entry.state = state;
            return true;
        }
    }
    const next = try gpa.alloc(NodeStateEntry, info.node_states.len + 1);
    @memcpy(next[0..info.node_states.len], info.node_states);
    next[info.node_states.len] = .{
        .instance_id = instance_id,
        .node_id = node_id,
        .state = state,
    };
    if (info.node_states.len != 0) gpa.free(info.node_states);
    info.node_states = next;
    return true;
}

pub fn deinit(info: DungeonInfo, gpa: Allocator) void {
    std.zon.parse.free(gpa, info);
}
