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

pub const PendingStateActions = struct {
    due_ms: i64,
    scene_instance: i32,
    entity_id: i64,
    depth: u32,
    actions: []const std.json.Value,
    target_state: ?[]const u8 = null,
};

pub const AttributeTags = struct {
    scene: i32 = 0,
    entity: i64 = 0,
    tags: std.ArrayListUnmanaged(i32) = .empty,

    pub fn deinit(self: *AttributeTags, gpa: Allocator) void {
        self.tags.deinit(gpa);
        self.* = .{};
    }
};

/// One client-arbitrated holding-hands relation, mirrored from
/// HoldHandRequest so the server can answer `CheckIsCharacterHoldingHands`.
/// `entity` leads (like the 4.0 client's leader) and `target` is the follower.
pub const HoldHand = struct {
    scene: i32 = 0,
    entity: i64 = 0,
    target: i64 = 0,
    hand_type: i32 = 0,
    action_type: i32 = 0,
};

pub const EntityEvent = struct {
    scene: i32,
    entity: i64,
    key_hash: u64,
};

pub const ListenerFire = struct {
    scene: i32,
    entity: i64,
    listener: u32,
};

/// Server-side mirror of TriggerComponentPb{TriggerCount, ExitTriggerCount}.
/// A trigger with MaxTriggerTimes re-fires on every enter up to that count
/// (player-range triggers such as the AddBuffToPlayer towers fire 100 times),
/// while a trigger without it latches after one enter. Kept apart from
/// listener_fires because the condition-listener path already owns u32 keys
/// 0..N per entity and a shared list would let it clear a trigger's latch.
pub const TriggerFire = struct {
    scene: i32 = 0,
    entity: i64 = 0,
    count: i32 = 0,
    exit_fired: bool = false,
};

player_id: i32,
data_path: []const u8 = QuestInfo.data_path,
info: QuestInfo,
// Game-minute epoch this scene's map time was anchored at, and the whole
// game days already played when it was anchored. Persisted because a
// ScheduleTime step compares against the day the scene was entered, and 4.0's
// SceneInstance.MapTime carries no elapsed-days counter of its own.
map_time_anchor_min: i64 = 0,
map_time_anchor_days: i64 = 0,

// Session runtime state, not persisted.
active: bool = false,
step_index: i32 = 0,
step_entered_ms: i64 = 0,
step_deadline_ms: i64 = 0,
next_tick_ms: i64 = 0,
resume_at_ms: i64 = 0,
resume_scene_id: i32 = -1,
route_run: i64 = 0,
route_instance: i32 = 0,
route_index: usize = 0,
route_flow: bool = false,
route_deadline: i64 = 0,
route_targets: [8]i64 = @splat(0),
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
sent_clip: ?@import("../../../data/StoryPlan.zig").FlowRef = null,
scene_flow: ?@import("proto").pb.FlowStartNotify = null,
// The cue of the clip currently playing, resolved from the generated 4.0
// PlotCues table by (ns, flow id, state). Points into static table memory.
plot_cue: ?*const @import("../../../data/PlotCues.zig").Cue = null,
plot_faded: bool = false,
jump_fade_ms: i64 = 0,
transition_deadline_ms: i64 = 0,
interacted: bool = false,
interaction_target: i64 = 0,
// A flow picked at runtime (an enter-flow variant or an option-driven story
// branch) overrides step.flows[0] until the step ends.
selected_flow: ?@import("../../../data/StoryPlan.zig").FlowRef = null,
enter_flow_index: ?usize = null,
auto_steps_done: u8 = 0,
last_scene_instance: i32 = -1,
start_delay_ms: i64 = 0,
spawned: std.ArrayListUnmanaged(SpawnedEntity) = .empty,
killed: std.ArrayListUnmanaged(i64) = .empty,
route_kills: std.ArrayListUnmanaged(i64) = .empty,
pending_remove: std.ArrayListUnmanaged(SpawnedEntity) = .empty,
pending_state_actions: std.ArrayListUnmanaged(PendingStateActions) = .empty,
entity_events: std.ArrayListUnmanaged(EntityEvent) = .empty,
listener_fires: std.ArrayListUnmanaged(ListenerFire) = .empty,
trigger_fires: std.ArrayListUnmanaged(TriggerFire) = .empty,
// Scene-item attribute tags (AttributesIdsComponentPb) per entity, kept apart
// from the entity's TagComponent: CheckEntityHasSceneItemAttributeTag reads
// exactly this set, while FSM bind tags own the other one.
attribute_tags: std.ArrayListUnmanaged(AttributeTags) = .empty,
// Holding-hands relations granted through HoldHandRequest. The client owns
// the actual binding (component 339); this only records what the server has
// already allowed, so CheckIsCharacterHoldingHands can decide instead of
// stalling on a client-only truth.
hold_hands: std.ArrayListUnmanaged(HoldHand) = .empty,
// A step the 4.0 client gave up through a LevelEventNotify FailedNodeAction.
// The client keeps the failure only in memory, so after a server restart the
// give-up arrives with no failure recorded; this is what lets it be accepted.
failed_node: i32 = 0,
// The story is paused while a side visit owns the scene; the main engine keeps
// ticking only to notice the return.
paused_for_side: bool = false,
// Whole game day a ScheduleTime step waits for (see restoredGameMinutes).
schedule_day: i64 = 0,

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
    comp.route_kills.deinit(gpa);
    comp.pending_remove.deinit(gpa);
    comp.pending_state_actions.deinit(gpa);
    comp.entity_events.deinit(gpa);
    comp.listener_fires.deinit(gpa);
    comp.trigger_fires.deinit(gpa);
    for (comp.attribute_tags.items) |*entry| entry.deinit(gpa);
    comp.attribute_tags.deinit(gpa);
    comp.hold_hands.deinit(gpa);
}

pub fn findAttributeTags(comp: *PlayerQuestComponent, scene: i32, entity: i64) ?*AttributeTags {
    for (comp.attribute_tags.items) |*entry| {
        if (entry.scene == scene and entry.entity == entity) return entry;
    }
    return null;
}

pub fn ensureAttributeTags(comp: *PlayerQuestComponent, gpa: Allocator, scene: i32, entity: i64) !*AttributeTags {
    if (comp.findAttributeTags(scene, entity)) |entry| return entry;
    try comp.attribute_tags.append(gpa, .{ .scene = scene, .entity = entity });
    return &comp.attribute_tags.items[comp.attribute_tags.items.len - 1];
}

pub fn hasAttributeTag(comp: *PlayerQuestComponent, scene: i32, entity: i64, tag: i32) bool {
    const entry = comp.findAttributeTags(scene, entity) orelse return false;
    return std.mem.indexOfScalar(i32, entry.tags.items, tag) != null;
}

pub fn clearAttributeTags(comp: *PlayerQuestComponent, gpa: Allocator) void {
    for (comp.attribute_tags.items) |*entry| entry.deinit(gpa);
    comp.attribute_tags.clearRetainingCapacity();
}

pub fn findHoldHand(comp: *PlayerQuestComponent, scene: i32, entity: i64) ?*HoldHand {
    for (comp.hold_hands.items) |*entry| {
        if (entry.scene == scene and (entry.entity == entity or entry.target == entity)) return entry;
    }
    return null;
}

pub fn setHoldHand(comp: *PlayerQuestComponent, gpa: Allocator, scene: i32, entity: i64, target: i64, hand_type: i32, action_type: i32) !void {
    comp.removeHoldHand(gpa, scene, entity);
    comp.removeHoldHand(gpa, scene, target);
    try comp.hold_hands.append(gpa, .{
        .scene = scene,
        .entity = entity,
        .target = target,
        .hand_type = hand_type,
        .action_type = action_type,
    });
}

pub fn removeHoldHand(comp: *PlayerQuestComponent, _: Allocator, scene: i32, entity: i64) void {
    var i: usize = 0;
    while (i < comp.hold_hands.items.len) {
        const entry = comp.hold_hands.items[i];
        if (entry.scene == scene and (entry.entity == entity or entry.target == entity)) {
            _ = comp.hold_hands.swapRemove(i);
            continue;
        }
        i += 1;
    }
}

pub fn clearHoldHands(comp: *PlayerQuestComponent, gpa: Allocator) void {
    comp.hold_hands.deinit(gpa);
    comp.hold_hands = .empty;
}

pub fn isHoldingHands(comp: *const PlayerQuestComponent, scene: i32, entity: i64) bool {
    for (comp.hold_hands.items) |entry| {
        if (entry.scene == scene and (entry.entity == entity or entry.target == entity)) return true;
    }
    return false;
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
    comp.route_instance = 0;
    comp.route_flow = false;
    comp.scene_flow = null;
    comp.sent_clip = null;
    comp.waiting_flow = false;
    comp.pending_flow_inc = 0;
    comp.finish_flow_pending = false;
    comp.finish_flow_inc = 0;
    comp.step_completed = false;
    comp.pending_complete = false;
    comp.finish_flow_deferred = false;
    comp.plot_cue = null;
    comp.plot_faded = false;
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
    comp.route_kills.clearRetainingCapacity();
    _ = gpa;
}

pub fn markKilled(comp: *PlayerQuestComponent, gpa: Allocator, config_id: i64) !void {
    for (comp.killed.items) |id| {
        if (id == config_id) return;
    }
    try comp.killed.append(gpa, config_id);
}

pub fn isKilled(comp: *const PlayerQuestComponent, config_id: i64) bool {
    for (comp.killed.items) |id| {
        if (id == config_id) return true;
    }
    return false;
}

pub fn markRouteKilled(comp: *PlayerQuestComponent, gpa: Allocator, config_id: i64) !void {
    for (comp.route_kills.items) |id| {
        if (id == config_id) return;
    }
    try comp.route_kills.append(gpa, config_id);
}

pub fn routeKilled(comp: *const PlayerQuestComponent, config_id: i64) bool {
    for (comp.route_kills.items) |id| {
        if (id == config_id) return true;
    }
    return false;
}

pub fn recordEntityEvent(comp: *PlayerQuestComponent, gpa: Allocator, scene: i32, config_id: i64, key_hash: u64) void {
    if (config_id <= 0) return;
    for (comp.entity_events.items) |ev| {
        if (ev.scene == scene and ev.entity == config_id and ev.key_hash == key_hash) return;
    }
    if (comp.entity_events.items.len >= 256) _ = comp.entity_events.orderedRemove(0);
    comp.entity_events.append(gpa, .{ .scene = scene, .entity = config_id, .key_hash = key_hash }) catch {};
}

pub fn hasEntityEvent(comp: *const PlayerQuestComponent, scene: i32, config_id: i64, key_hash: u64) bool {
    for (comp.entity_events.items) |ev| {
        if (ev.scene == scene and ev.entity == config_id and ev.key_hash == key_hash) return true;
    }
    return false;
}

pub fn consumeEntityEvent(comp: *PlayerQuestComponent, scene: i32, config_id: i64, key_hash: u64) bool {
    for (comp.entity_events.items, 0..) |ev, i| {
        if (ev.scene == scene and ev.entity == config_id and ev.key_hash == key_hash) {
            _ = comp.entity_events.orderedRemove(i);
            return true;
        }
    }
    return false;
}

pub fn listenerFired(comp: *const PlayerQuestComponent, scene: i32, config_id: i64, listener: u32) bool {
    for (comp.listener_fires.items) |ev| {
        if (ev.scene == scene and ev.entity == config_id and ev.listener == listener) return true;
    }
    return false;
}

pub fn markListenerFired(comp: *PlayerQuestComponent, gpa: Allocator, scene: i32, config_id: i64, listener: u32) void {
    if (comp.listenerFired(scene, config_id, listener)) return;
    if (comp.listener_fires.items.len >= 1024) _ = comp.listener_fires.orderedRemove(0);
    comp.listener_fires.append(gpa, .{ .scene = scene, .entity = config_id, .listener = listener }) catch {};
}

pub fn clearListenerFired(comp: *PlayerQuestComponent, scene: i32, config_id: i64, listener: u32) void {
    for (comp.listener_fires.items, 0..) |ev, i| {
        if (ev.scene == scene and ev.entity == config_id and ev.listener == listener) {
            _ = comp.listener_fires.orderedRemove(i);
            return;
        }
    }
}

pub fn triggerFire(comp: *const PlayerQuestComponent, scene: i32, config_id: i64) ?TriggerFire {
    for (comp.trigger_fires.items) |fire| {
        if (fire.scene == scene and fire.entity == config_id) return fire;
    }
    return null;
}

pub fn setTriggerFire(comp: *PlayerQuestComponent, gpa: Allocator, scene: i32, config_id: i64, fire: TriggerFire) void {
    for (comp.trigger_fires.items) |*slot| {
        if (slot.scene == scene and slot.entity == config_id) {
            slot.* = fire;
            return;
        }
    }
    if (comp.trigger_fires.items.len >= 512) _ = comp.trigger_fires.orderedRemove(0);
    var copy = fire;
    copy.scene = scene;
    copy.entity = config_id;
    comp.trigger_fires.append(gpa, copy) catch {};
}

pub fn findSpawned(comp: *PlayerQuestComponent, config_id: i64) ?SpawnedEntity {
    for (comp.spawned.items) |spawned| {
        if (spawned.config_id == config_id) return spawned;
    }
    return null;
}
