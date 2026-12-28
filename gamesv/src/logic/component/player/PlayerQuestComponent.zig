const PlayerQuestComponent = @This();
const std = @import("std");
const common = @import("common");
const file_util = @import("../../../fs/file_util.zig");
const QuestInfo = @import("../../../fs/QuestInfo.zig");

const Allocator = std.mem.Allocator;
const FileSystem = common.FileSystem;

pub const SpawnedEntity = struct {
    config_id: i64,
    net_id: i64,
};

player_id: i32,
data_path: []const u8 = QuestInfo.data_path,
info: QuestInfo,

// Session runtime state, not persisted.
active: bool = false,
paused_for_side: bool = false,
step_index: i32 = 0,
step_entered_ms: i64 = 0,
step_deadline_ms: i64 = 0,
next_tick_ms: i64 = 0,
resume_at_ms: i64 = 0,
resume_scene_id: i32 = -1,
waiting_flow: bool = false,
pending_flow_inc: i64 = 0,
flow_started_ms: i64 = 0,
finish_flow_pending: bool = false,
finish_flow_inc: i64 = 0,
finish_flow_started_ms: i64 = 0,
step_completed: bool = false,
pending_complete: bool = false,
finish_flow_deferred: bool = false,
scene_loading: bool = false,
scene_flow: ?@import("proto").pb.FlowStartNotify = null,
plot_faded: bool = false,
plot_cue: ?*const @import("../../../data/PlotCues.zig").Cue = null,
jump_fade_ms: i64 = 0,
transition_deadline_ms: i64 = 0,
interacted: bool = false,
interaction_target: i64 = 0,
schedule_day: i64 = 0,
selected_flow: ?@import("../../../data/StoryPlan.zig").FlowRef = null,
enter_flow_index: ?usize = null,
auto_steps_done: u8 = 0,
last_scene_instance: i32 = -1,
start_delay_ms: i64 = 0,
spawned: std.ArrayListUnmanaged(SpawnedEntity) = .empty,
killed: std.ArrayListUnmanaged(i64) = .empty,
pending_remove: std.ArrayListUnmanaged(SpawnedEntity) = .empty,
// Failed step the client reported through SubmitFailedNodeRequest (29936).
// The client keeps this failure only in memory (InnerFailNodeId) and asks
// 18051 to give that node up; after a server restart the request arrives with
// no failure recorded, and this is what lets the give-up still be accepted.
failed_node: i32 = 0,

pub fn init(gpa: Allocator, fs: *FileSystem, player_id: i32) !PlayerQuestComponent {
    return initPath(gpa, fs, player_id, QuestInfo.data_path);
}

pub fn initPath(gpa: Allocator, fs: *FileSystem, player_id: i32, data_path: []const u8) !PlayerQuestComponent {
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    return .{
        .player_id = player_id,
        .data_path = data_path,
        .info = try file_util.loadOrCreateZon(
            QuestInfo,
            gpa,
            arena,
            fs,
            "player/{}/{s}",
            .{ player_id, data_path },
        ),
    };
}

pub fn deinit(comp: *PlayerQuestComponent, gpa: Allocator) void {
    comp.info.deinit(gpa);
    comp.spawned.deinit(gpa);
    comp.killed.deinit(gpa);
    comp.pending_remove.deinit(gpa);
}

pub fn allocFlowInc(comp: *PlayerQuestComponent) i64 {
    comp.info.flow_inc += 1;
    return comp.info.flow_inc;
}

pub fn flowBusy(comp: *const PlayerQuestComponent) bool {
    return comp.waiting_flow or comp.finish_flow_pending or comp.pending_complete or
        comp.finish_flow_deferred or comp.enter_flow_index != null or (comp.active and comp.step_completed);
}

pub fn resetStepRuntime(comp: *PlayerQuestComponent, gpa: Allocator) void {
    comp.scene_flow = null;
    comp.waiting_flow = false;
    comp.pending_flow_inc = 0;
    comp.finish_flow_pending = false;
    comp.finish_flow_inc = 0;
    comp.step_completed = false;
    comp.pending_complete = false;
    comp.finish_flow_deferred = false;
    comp.plot_faded = false;
    comp.plot_cue = null;
    comp.jump_fade_ms = 0;
    comp.transition_deadline_ms = 0;
    comp.interacted = false;
    comp.interaction_target = 0;
    comp.selected_flow = null;
    comp.enter_flow_index = null;
    comp.resume_at_ms = 0;
    comp.resume_scene_id = -1;
    comp.spawned.clearRetainingCapacity();
    comp.killed.clearRetainingCapacity();
    _ = gpa;
}

pub fn markKilled(comp: *PlayerQuestComponent, gpa: Allocator, config_id: i64) !void {
    for (comp.killed.items) |id| {
        if (id == config_id) return;
    }
    try comp.killed.append(gpa, config_id);
}

pub fn isKilled(comp: *const PlayerQuestComponent, config_id: i64) bool {    for (comp.killed.items) |id| {
        if (id == config_id) return true;
    }
    return false;
}

pub fn findSpawned(comp: *PlayerQuestComponent, config_id: i64) ?SpawnedEntity {
    for (comp.spawned.items) |spawned| {
        if (spawned.config_id == config_id) return spawned;
    }
    return null;
}
