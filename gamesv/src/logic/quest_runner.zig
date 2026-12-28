const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const Assets = @import("../data/Assets.zig");
const StoryPlan = Assets.StoryPlan;
const Scene = @import("Scene.zig");
const EventQueue = @import("EventQueue.zig");
const Connection = @import("../network/Connection.zig");
const mem = @import("../mem.zig");
const PlayerQuestComponent = @import("component/player/PlayerQuestComponent.zig");
const PlayerSceneComponent = @import("component/player/PlayerSceneComponent.zig");
const PlayerBasicComponent = @import("component/player/PlayerBasicComponent.zig");
const PlayerDungeonComponent = @import("component/player/PlayerDungeonComponent.zig");
const PlayerInventoryComponent = @import("component/player/PlayerInventoryComponent.zig");
const PlayerWorldComponent = @import("component/player/PlayerWorldComponent.zig");
const comp_util = @import("component/comp_util.zig");
const QuestInfo = @import("../fs/QuestInfo.zig");
const DungeonInfo = @import("../fs/DungeonInfo.zig");
const InventoryInfo = @import("../fs/InventoryInfo.zig");
const quest_spawn = @import("helpers/quest_spawn.zig");
const quest_flow = @import("helpers/quest_flow.zig");
const quest_vars = @import("helpers/quest_vars.zig");
const quest_conditions = @import("helpers/quest_conditions.zig");
const moon_chasing = @import("helpers/moon_chasing.zig");
const moon_building = @import("helpers/moon_building.zig");
const moon_team = @import("helpers/moon_team.zig");
const BuildingInfo = @import("../fs/BuildingInfo.zig");
const MoonTeamInfo = @import("../fs/MoonTeamInfo.zig");
const reward = @import("helpers/reward.zig");
const teleport_unlock = @import("helpers/teleport_unlock.zig");
const achievement = @import("helpers/achievement.zig");
const daily_progress = @import("helpers/daily_progress.zig");
const AchievementInfo = @import("../fs/AchievementInfo.zig");

const FileSystem = common.FileSystem;
const log = std.log.scoped(.quest);

const tick_interval_ms = 500;
const interact_timeout_ms = 30_000;
const resume_delay_ms = 3_000;
const quest_start_delay_ms = 3_000;

pub const Ctx = struct {
    qc: *PlayerQuestComponent,
    scene: *Scene,
    scene_comp: *PlayerSceneComponent,
    basic_comp: *const PlayerBasicComponent,
    conn: *Connection,
    fs: *FileSystem,
    assets: *const Assets,
    events: *EventQueue,
    alloc: mem.Alloc,
    io: std.Io,
    dungeon_comp: ?*const PlayerDungeonComponent = null,
    inventory_comp: ?*PlayerInventoryComponent = null,
    world_comp: ?*PlayerWorldComponent = null,
    echo_comp: ?*const @import("component/player/PlayerEchoComponent.zig") = null,
    // Side quests run through the same state machine on a second component.
    // Only an explicit route transition may move the player.
    side: bool = false,
    sibling: ?*PlayerQuestComponent = null,
    // The full side component (sibling points at its inner `quest`); MoonChasing
    // team ownership needs both halves at once.
    side_quest_comp: ?*const @import("component/player/PlayerSideQuestComponent.zig") = null,
};

pub const SubmitOutcome = enum {
    success,
    already_done,
    not_found,
    not_active,
    precondition_failed,
};

fn nowMs(io: std.Io) i64 {
    return (std.Io.Clock.awake).now(io).toMilliseconds();
}

fn skipPart(ctx: Ctx, name: []const u8) bool {
    const data = std.Io.Dir.readFileAlloc(std.Io.Dir.cwd(), ctx.fs.io, "quest_skip", ctx.alloc.arena, std.Io.Limit.unlimited) catch return false;
    return std.mem.indexOf(u8, data, name) != null;
}

fn siblingFlowPending(ctx: Ctx) bool {
    if (ctx.sibling) |sib| return sib.flowBusy();
    return false;
}

// A scene switch kills the client-side flow, but the server flags survive the
// pause. Keeping them would make resumeFlow take the "already started" branch
// and skip FlowStartNotify, so the step would idle until its 600 s timeout.
fn clearSideFlowState(comp: *PlayerQuestComponent) void {
    comp.waiting_flow = false;
    comp.pending_flow_inc = 0;
    comp.finish_flow_pending = false;
    comp.finish_flow_inc = 0;
    comp.finish_flow_deferred = false;
    comp.enter_flow_index = null;
    comp.selected_flow = null;
    comp.resume_at_ms = 0;
    comp.resume_scene_id = -1;
}

// QuestInfo.step_action: a deferred step outcome persisted so a reconnect
// cannot replay a flow whose end the client already reported.
const step_action_none: i32 = 0;
const step_action_flow_done: i32 = 1;
const step_action_completed: i32 = 2;
const step_action_finish_done: i32 = 3;

pub fn saveQuestInfo(fs: *FileSystem, alloc: mem.Alloc, comp: *PlayerQuestComponent) !void {
    const path = try std.fmt.allocPrint(alloc.arena, "player/{}/{s}", .{ comp.player_id, comp.data_path });
    try comp_util.saveStruct(fs, comp.info, path, alloc.arena);
}

fn saveInfo(ctx: Ctx) void {
    saveQuestInfo(ctx.fs, ctx.alloc, ctx.qc) catch |err| {
        log.err("failed to save quest info: {t}", .{err});
    };
}

fn planQuest(ctx: Ctx, quest_id: i32) ?*const StoryPlan.Quest {
    return ctx.assets.story.get(quest_id);
}

fn nextPlanQuest(ctx: Ctx, quest_id: i32) ?*const StoryPlan.Quest {
    if (ctx.side) return null;
    var cursor = quest_id;
    while (true) {
        const next = ctx.assets.story.nextQuest(cursor) orelse return null;
        if (!next.side) return next;
        cursor = next.id;
    }
}

fn firstUnfinishedQuest(ctx: Ctx) ?*const StoryPlan.Quest {
    for (ctx.assets.story.quests) |*quest| {
        if (quest.side) continue;
        if (!ctx.qc.info.hasFinished(quest.id)) return quest;
    }
    return null;
}

fn currentStep(quest: *const StoryPlan.Quest, step_index: i32) ?*const StoryPlan.Step {
    if (step_index < 0 or step_index >= quest.steps.len) return null;
    return &quest.steps[@intCast(step_index)];
}

fn enqueueQuestReward(ctx: Ctx, quest: *const StoryPlan.Quest) !void {
    if (quest.reward_id == 0) return;
    if (quest.side != ctx.side) return;
    if (ctx.qc.info.hasRewarded(quest.id)) return;
    try ctx.events.enqueue(.quest_reward, .{
        .quest_id = quest.id,
        .reward_id = quest.reward_id,
        .side = quest.side,
    });
}

fn enqueuePendingRewards(ctx: Ctx) !void {
    for (ctx.assets.story.quests) |*quest| {
        if (!ctx.qc.info.hasFinished(quest.id)) continue;
        try enqueueQuestReward(ctx, quest);
    }
}

const map_id_set_cap = 16;

const MapIdSet = struct {
    ids: [map_id_set_cap]i32 = undefined,
    len: usize = 0,

    fn contains(self: *const MapIdSet, id: i32) bool {
        for (self.ids[0..self.len]) |value| {
            if (value == id) return true;
        }
        return false;
    }

    fn add(self: *MapIdSet, id: i32) void {
        if (id <= 0 or self.contains(id) or self.len >= self.ids.len) return;
        self.ids[self.len] = id;
        self.len += 1;
    }
};

fn flowDungeonOf(ctx: Ctx, ref: StoryPlan.FlowRef) ?i32 {
    if (ref.ns.len == 0) return null;
    var key_buf: [512]u8 = undefined;
    const key = std.fmt.bufPrint(&key_buf, "{s}_{d}", .{ ref.ns, ref.id }) catch return null;
    const instance = ctx.assets.tables.flow.getDataById(key) orelse return null;
    if (instance.DungeonId == 0) return null;
    if (ctx.assets.tables.instance_dungeon.getDataById(instance.DungeonId) == null) return null;
    return instance.DungeonId;
}

fn collectEntityMaps(ctx: Ctx, entity_id: i64, set: *MapIdSet) void {
    for (ctx.assets.tables.level_entity_config.items) |cfg| {
        if (cfg.EntityId != entity_id) continue;
        set.add(cfg.MapId);
    }
}

// Where a step is expected to run, derived from its data: enter flows first,
// then the map variants of its interact targets, then a flow step's dungeon.
fn stepEntrySceneFor(ctx: Ctx, step: *const StoryPlan.Step, prev: i32) i32 {
    if (!ctx.side and step.scene_id > 0) return step.scene_id;
    if (questDevice(ctx, step)) |device| return device.map;
    if (step.enter_flows.len > 0) {
        if (flowDungeonOf(ctx, step.enter_flows[0])) |dungeon| return dungeon;
    }

    if (std.mem.eql(u8, step.kind, "interact") and step.interact.len > 0) {
        var maps: MapIdSet = .{};
        for (step.interact) |entity_id| collectEntityMaps(ctx, entity_id, &maps);
        if (maps.len > 0) {
            if (maps.contains(prev)) return prev;
            if (maps.len == 1) return maps.ids[0];
            if (step.flows.len > 0) {
                if (flowDungeonOf(ctx, step.flows[0])) |dungeon| {
                    if (maps.contains(dungeon)) return dungeon;
                }
            }
            if (step.finish_flows.len > 0) {
                for (step.finish_flows) |ref| {
                    if (flowDungeonOf(ctx, ref)) |dungeon| {
                        if (maps.contains(dungeon)) return dungeon;
                    }
                }
            }
        }
    }

    if (std.mem.eql(u8, step.kind, "flow") and step.flows.len > 0) {
        if (flowDungeonOf(ctx, step.flows[0])) |dungeon| return dungeon;
    }

    return prev;
}

// Where the player ends up after the step's flows ran, in runtime order:
// flow steps play flows then finish_flows; other steps run enter_flows,
// flows (on interact) and finish_flows last.
fn stepExitSceneFor(ctx: Ctx, step: *const StoryPlan.Step, prev: i32) i32 {
    var scene = prev;
    if (std.mem.eql(u8, step.kind, "flow")) {
        if (step.flows.len > 0) {
            if (flowDungeonOf(ctx, step.flows[0])) |dungeon| scene = dungeon;
        }
    } else {
        if (step.enter_flows.len > 0) {
            if (flowDungeonOf(ctx, step.enter_flows[0])) |dungeon| scene = dungeon;
        }
        if (step.flows.len > 0) {
            if (flowDungeonOf(ctx, step.flows[0])) |dungeon| scene = dungeon;
        }
    }
    if (!ctx.side) {
        for (questOptions(step)) |option| {
            for (optionActions(option)) |action| {
                const name = quest_vars.stringField(action, "Name") orelse continue;
                if (streq(name, "ExitDungeon")) scene = 8;
                if (streq(name, "TeleportDungeon")) {
                    const id = std.math.cast(i32, quest_vars.intField(quest_vars.field(action, "Params"), "DungeonId", 0)) orelse continue;
                    if (ctx.assets.tables.instance_dungeon.getDataById(id)) |inst| {
                        if (inst.InstType != 2) scene = id;
                    }
                }
            }
        }
    }
    // Finish flows are chained in order; the last playable one determines
    // where the player ends up.
    for (step.finish_flows) |ref| {
        if (flowDungeonOf(ctx, ref)) |dungeon| scene = dungeon;
    }
    return scene;
}

fn stepEntryScene(ctx: Ctx, quest: *const StoryPlan.Quest, step_index: i32) i32 {
    var scene = quest.dungeon;
    const end: usize = if (step_index < 0) 0 else @min(@as(usize, @intCast(step_index)), quest.steps.len);
    for (quest.steps[0..end]) |*step| {
        scene = stepEntrySceneFor(ctx, step, scene);
        scene = stepExitSceneFor(ctx, step, scene);
    }
    return scene;
}

fn playerLocation(ctx: Ctx) ?[3]f32 {
    for (ctx.scene.instance.players) |player| {
        if (player.id == ctx.qc.player_id) return player.location;
    }
    if (ctx.scene.instance.players.len > 0) return ctx.scene.instance.players[0].location;
    return null;
}

fn reachedArea(ctx: Ctx, area: StoryPlan.Area) bool {
    const location = playerLocation(ctx) orelse return false;
    const dx: f32 = location[0] - area.x;
    const dy: f32 = location[1] - area.y;
    const dz: f32 = location[2] - area.z;
    const r = @max(area.r, 1.0);

    // World coordinates are UE-style: X/Y are the ground plane, Z is height.
    const horizontal = dx * dx + dy * dy;
    if (horizontal <= (r * 1.5) * (r * 1.5)) return true;

    const full = horizontal + dz * dz;
    return full <= (r * 1.5) * (r * 1.5);
}

fn findSceneEntityByConfig(ctx: Ctx, config_id: i64) ?i64 {
    const wanted = std.math.cast(i32, config_id) orelse return null;
    const slice = ctx.scene.entities.slice();
    const configs = slice.items(.config);
    const ids = slice.items(.entity_id);
    for (configs, 0..) |config, i| {
        if (config.config_id == wanted) return ids[i].net_id;
    }
    return null;
}

fn ensureSpawned(ctx: Ctx, entity_id: i64) !void {
    if (findSceneEntityByConfig(ctx, entity_id)) |net_id| {
        for (ctx.qc.spawned.items) |*entry| {
            if (entry.config_id == entity_id) {
                entry.net_id = net_id;
                return;
            }
        } else {
            try ctx.qc.spawned.append(ctx.alloc.gpa, .{ .config_id = entity_id, .net_id = net_id });
        }
        return;
    }

    const spawned = try quest_spawn.spawnQuestEntity(
        ctx.scene,
        ctx.fs,
        ctx.assets,
        ctx.conn,
        ctx.basic_comp,
        ctx.alloc,
        ctx.io,
        entity_id,
    ) orelse return; // A missing spawn is not evidence of a kill.

    for (ctx.qc.spawned.items) |*entry| {
        if (entry.config_id == entity_id) {
            entry.net_id = spawned.entity.net_id;
            return;
        }
    }
    try ctx.qc.spawned.append(ctx.alloc.gpa, .{ .config_id = entity_id, .net_id = spawned.entity.net_id });
}

fn destroyEntity(ctx: Ctx, entity_id: i64) void {
    const net_id = findSceneEntityByConfig(ctx, entity_id) orelse return;
    ctx.scene.remove(ctx.alloc.gpa, ctx.fs, net_id) catch |err| {
        log.warn("failed to remove quest entity {d}: {t}", .{ entity_id, err });
        return;
    };

    var infos: std.ArrayList(pb.EntityRemoveInfo) = .empty;
    infos.append(ctx.alloc.arena, .{ .EntityId = net_id }) catch return;
    ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.EntityRemoveNotify{
        .IsRemove = true,
        .RemoveInfos = infos,
    }) catch {};
}

fn pushQuestList(ctx: Ctx) !void {
    var infos: std.ArrayList(pb.QuestInfo) = .empty;

    try appendQuestList(ctx, &infos, ctx.qc.info);
    if (ctx.sibling) |sib| {
        for (sib.info.finished) |id| {
            if (!ctx.qc.info.hasFinished(id)) {
                try infos.append(ctx.alloc.arena, .{ .QuestId = id, .Status = .Finish });
            }
        }
        if (sib.info.current != 0 and sib.info.current != ctx.qc.info.current) {
            try infos.append(ctx.alloc.arena, .{ .QuestId = sib.info.current, .Status = .InProgress });
        }
    }

    try ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.QuestListNotify{ .Quests = infos });
}

fn appendQuestList(ctx: Ctx, infos: *std.ArrayList(pb.QuestInfo), info: QuestInfo) !void {
    for (info.finished) |id| {
        try infos.append(ctx.alloc.arena, .{ .QuestId = id, .Status = .Finish });
    }
    if (info.current != 0) {
        try infos.append(ctx.alloc.arena, .{ .QuestId = info.current, .Status = .InProgress });
    }
}

fn pushFinishedList(ctx: Ctx, quest_id: i32) !void {
    var ids: std.ArrayList(i32) = .empty;
    try ids.append(ctx.alloc.arena, quest_id);
    try ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.QuestFinishListNotify{ .QuestId = ids });
}

fn pushQuestFocus(ctx: Ctx, quest_id: i32) !void {
    try ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.FocusQuestSetNotify{
        .FocusQuestId = quest_id,
        .Reason = .Request,
    });
    try ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.TraceQuestNotify{ .QuestId = quest_id });
}

fn pushBehaviorTree(ctx: Ctx, quest_id: i32) !void {
    var trees: std.ArrayList(pb.TreeInfo) = .empty;
    try trees.append(ctx.alloc.arena, .{
        .TreeOwnerId = ctx.qc.player_id,
        .TreeIncId = quest_id,
        .BtType = .BtTypeQuest,
        .BlackboardId = quest_id,
    });
    try ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.BehaviorTreeInfoNotify{ .TreeInfos = trees });
}

// A quest tree's root is always node 1. Child quest nodes only run on the
// client while their parent chain is active, so activate the root first.
fn pushTreeReady(ctx: Ctx, quest_id: i32) !void {
    try pushNodeStatus(ctx, quest_id, 1, .BeforeActivate);
    try pushNodeStatus(ctx, quest_id, 1, .Activate);
}

fn pushBehaviorTreeDelete(ctx: Ctx, quest_id: i32) !void {
    var ids: std.ArrayList(i64) = .empty;
    try ids.append(ctx.alloc.arena, quest_id);
    try ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.BehaviorTreeDeleteNotify{ .TreeIncIds = ids });
}

// MoonChasing edit-team unlock push (23338). The client's 20217 reply is
// authoritative but only re-requested when the activity panel opens, so a team
// that unlocks mid-session stays invisible until the panel is reopened. Push the
// delta at the moment a quest transition makes it owned. See
// helpers/moon_chasing.zig for the predicate and the wire format.
//
// An OOM snapshot must NOT become an empty `before`: every owned team would then
// look newly unlocked and the client would pop an unlock dialog per team. Skipping
// the push is the honest "do nothing" - 20217 still reports the real set the next
// time the panel opens, so nothing is lost but the in-session notification.
fn moonChasingTeamSnapshot(ctx: Ctx) ?std.ArrayList(i32) {
    const side = ctx.side_quest_comp orelse return null;
    const building_info: ?BuildingInfo = moon_building.loadInfo(ctx.alloc.gpa, ctx.alloc.arena, ctx.fs, ctx.qc.player_id) catch null;
    defer if (building_info) |info| info.deinit(ctx.alloc.gpa);
    return moon_chasing.collectOwnedIds(ctx.alloc.arena, ctx.assets, ctx.basic_comp, ctx.qc, side, if (building_info) |*info| info else null) catch |err| {
        log.warn("moon chasing: owned-team snapshot failed ({t}); skipping unlock push", .{err});
        return null;
    };
}

/// Pushes the delta between `before_opt` and now. Passing the snapshot itself
/// means one call site reads "took a snapshot, then changed state, then pushed";
/// a null snapshot (see above) makes this a no-op.
fn pushMoonChasingTeamUnlocks(ctx: Ctx, before_opt: ?[]const i32) void {
    const before = before_opt orelse return;
    const side = ctx.side_quest_comp orelse return;
    const building_info: ?BuildingInfo = moon_building.loadInfo(ctx.alloc.gpa, ctx.alloc.arena, ctx.fs, ctx.qc.player_id) catch null;
    defer if (building_info) |info| info.deinit(ctx.alloc.gpa);
    const team_info: ?MoonTeamInfo = moon_team.loadInfo(ctx.alloc.gpa, ctx.alloc.arena, ctx.fs, ctx.qc.player_id) catch null;
    defer if (team_info) |info| info.deinit(ctx.alloc.gpa);
    moon_chasing.pushUnlockedTeams(ctx.conn, ctx.alloc.gpa, ctx.io, ctx.assets, ctx.basic_comp, ctx.qc, side, if (building_info) |*info| info else null, if (team_info) |*info| info else null, before);
}

fn pushQuestAccept(ctx: Ctx, quest_id: i32) !void {
    try ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.LevelEventNotify{
        .PlayerId = ctx.qc.player_id,
        .IncId = quest_id,
        .GameCtx = .{
            .CtxType = .QuestAcceptAction,
            .CtxInfo = .{ .QuestAcceptAction = .{ .QuestId = quest_id } },
        },
        .TotalCount = 1,
    });
}

fn pushQuestFinish(ctx: Ctx, quest_id: i32) !void {
    try ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.LevelEventNotify{
        .PlayerId = ctx.qc.player_id,
        .IncId = quest_id,
        .GameCtx = .{
            .CtxType = .QuestFinishAction,
            .CtxInfo = .{ .QuestFinishAction = .{ .QuestId = quest_id } },
        },
        .TotalCount = 1,
    });
}

fn pushNodeStatus(ctx: Ctx, quest_id: i32, node_id: i32, status: pb.NodeStatus) !void {
    try ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.UpdateNodeStatusNotify{
        .TreeOwnerId = ctx.qc.player_id,
        .TreeIncId = quest_id,
        .NodeId = node_id,
        .Status = status,
    });
}

fn pushChildStatus(ctx: Ctx, quest_id: i32, node_id: i32, status: pb.ChildQuestNodeStatus) !void {
    try ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.UpdateChildQuestNodeStatusNotify{
        .TreeOwnerId = ctx.qc.player_id,
        .TreeIncId = quest_id,
        .NodeId = node_id,
        .Status = status,
    });
}

fn pushChildAction(ctx: Ctx, quest_id: i32, node_id: i32, comptime tag: []const u8) !void {
    try pushChildRange(ctx, quest_id, node_id, tag, 0, 0);
}

fn pushChildRange(ctx: Ctx, quest_id: i32, node_id: i32, comptime tag: []const u8, first: i32, last: i32) !void {
    const CtxInfo = @FieldType(pb.GameCtxPb, "CtxInfo");
    comptime std.debug.assert(std.mem.eql(u8, tag, "enter") or std.mem.eql(u8, tag, "finish"));
    const is_enter = comptime std.mem.eql(u8, tag, "enter");
    const behavior_ctx: pb.BehaviorTreeCtxPb = .{
        .IncId = quest_id,
        .BtType = .BtTypeQuest,
        .BtId = quest_id,
        .NodeId = node_id,
    };
    const ctx_info: CtxInfo = if (is_enter)
        .{ .ChildQuestNodeEnterAction = .{ .BehaviorTreeCtx = behavior_ctx } }
    else
        .{ .ChildQuestNodeFinishAction = .{ .BehaviorTreeCtx = behavior_ctx } };
    try ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.LevelEventNotify{
        .PlayerId = ctx.qc.player_id,
        .IncId = quest_id,
        .GameCtx = .{
            .CtxType = if (is_enter) .ChildQuestNodeEnterAction else .ChildQuestNodeFinishAction,
            .CtxInfo = ctx_info,
        },
        .TotalCount = last - first + 1,
        .StartIndex = first,
        .EndIndex = last,
    });
}

// The quest tree on the client owns the PlayFlow node and its flow reference.
// Signalling the specialised node context lets it start the flow from its own
// quest config; a bare FlowStartNotify is ignored for quest-driven flows.
fn pushPlayFlowNode(ctx: Ctx, quest_id: i32, node_id: i32) !void {
    const behavior_ctx: pb.BehaviorTreeCtxPb = .{
        .IncId = quest_id,
        .BtType = .BtTypeQuest,
        .BtId = quest_id,
        .NodeId = node_id,
    };
    try ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.LevelEventNotify{
        .PlayerId = ctx.qc.player_id,
        .IncId = quest_id,
        .GameCtx = .{
            .CtxType = .PlayFlowChildQuestNode,
            .CtxInfo = .{ .PlayFlowChildQuestNode = .{ .BehaviorTreeCtx = behavior_ctx } },
        },
        .TotalCount = 1,
    });
}

// The client's flow runner waits for the server to start the story after the
// PlayFlow node event; without FlowStartNotify it opens LevelLoading and
// stalls on the fade-in screen.
const PlotParty = @import("helpers/PlotParty.zig");
const PlotCues = @import("../data/PlotCues.zig");

fn sendStoryFlow(ctx: Ctx, msg: pb.FlowStartNotify) !void {
    if (!ctx.side) {
        ctx.qc.jump_fade_ms = 0;
        ctx.qc.plot_cue = null;
        // An open cover is the client's own state; ask it to lower the cover
        // before this clip starts if the clip itself never does. Clips whose
        // cover goes up mid-scene keep their own transition timing.
        if (ctx.qc.plot_faded) {
            ctx.qc.plot_faded = false;
            for (&PlotCues.cues) |*cue| {
                if (cue.id != msg.FlowId or cue.state != msg.StateId or !streq(cue.ns, msg.FlowListName)) continue;
                if (cue.talk_black) try liftPlotFade(ctx, .{ .ns = cue.ns, .id = cue.id, .state = cue.state });
                break;
            }
        }
        for (&PlotCues.cues) |*cue| {
            if (cue.id != msg.FlowId or cue.state != msg.StateId or !streq(cue.ns, msg.FlowListName)) continue;
            ctx.qc.plot_cue = cue;
            for (cue.leave) |id| destroyEntity(ctx, id);
            for (cue.enter) |id| try ensureSpawned(ctx, id);
            if (cue.hero) PlotParty.begin(ctx) catch |err| log.warn("plot lead unavailable: {t}", .{err});
            break;
        }
    }
    try ctx.conn.push(ctx.alloc.gpa, ctx.io, msg);
}

fn finishStoryFlow(ctx: Ctx) !bool {
    const cue = ctx.qc.plot_cue orelse return false;
    ctx.qc.plot_cue = null;
    ctx.qc.jump_fade_ms = 0;
    if (cue.close) try liftPlotFade(ctx, .{ .ns = cue.ns, .id = cue.id, .state = cue.state });
    if (cue.hero) try PlotParty.restore(ctx);
    for (cue.remove) |id| destroyEntity(ctx, id);
    for (cue.after) |id| try ensureSpawned(ctx, id);
    return cue.close;
}

fn pushFlowStartNotify(ctx: Ctx, flow: StoryPlan.FlowRef) !void {
    const inc = ctx.qc.allocFlowInc();
    try saveQuestInfo(ctx.fs, ctx.alloc, ctx.qc);
    ctx.qc.pending_flow_inc = inc;
    log.info("flow start notify: {s}_{d} state {d} inc {d}", .{ flow.ns, flow.id, flow.state, inc });
    try sendStoryFlow(ctx, pb.FlowStartNotify{
        .FlowIncId = inc,
        .FlowListName = flow.ns,
        .FlowId = flow.id,
        .StateId = flow.state,
    });
}

// A PlayFlow node can live in a different dungeon than the quest itself. The
// client can only start the node's flow inside the right scene, so switch
// first; resumeFlow re-sends the node once SceneLoadingFinishRequest arrives.
fn enterPlayFlowStep(ctx: Ctx, quest: *const StoryPlan.Quest, step: *const StoryPlan.Step) !void {
    const flow = step.flows[0];
    if (flow.ns.len == 0) {
        ctx.qc.waiting_flow = false;
        ctx.qc.step_deadline_ms = 0;
        return;
    }

    const key = try std.fmt.allocPrint(ctx.alloc.arena, "{s}_{d}", .{ flow.ns, flow.id });
    const instance = ctx.assets.tables.flow.getDataById(key) orelse {
        log.warn("quest flow {s} not found", .{key});
        ctx.qc.waiting_flow = false;
        ctx.qc.step_deadline_ms = 0;
        return;
    };

    if (instance.DungeonId != 0 and instance.DungeonId != ctx.scene.instance_id and !routeDialogue(ctx)) {
        if (ctx.assets.tables.instance_dungeon.getDataById(instance.DungeonId) != null) {
            // Side quests used to bail out here with "needs dungeon {d}, staying
            // in {d}" and clear waiting_flow, which stopped the quest outright:
            // no switch, no retry, no progress. travelTo explicitly supports the
            // side case (it re-enters the saved map at the scripted anchor), so
            // both kinds of quest take the same switch path now.
            log.info("quest play flow {s} state {d} switching scene {d} -> {d} (side={})", .{
                key, flow.state, ctx.scene.instance_id, instance.DungeonId, ctx.side,
            });
            try ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.LeaveSceneNotify{
                .PlayerId = ctx.qc.player_id,
                .SceneId = "",
                .TransitionOption = .{},
            });
            ctx.scene_comp.last_scene_info.instance_id = instance.DungeonId;
            try ctx.scene.saveLastScene(ctx.scene_comp, ctx.fs, ctx.alloc.gpa);
            try ctx.events.enqueue(.initial_scene_join, .{});
            return;
        }
        log.warn("quest flow {s} dungeon {d} not found, playing in current scene", .{
            key, instance.DungeonId,
        });
    }

    if (ctx.qc.plot_faded and flow.hud_dialogue) try liftPlotFade(ctx, flow);
    try pushPlayFlowNode(ctx, quest.id, step.node);
    try pushFlowStartNotify(ctx, flow);
    if (!skipPart(ctx, "child")) try pushChildStatus(ctx, quest.id, step.node, .Progress);
}

fn startFlow(ctx: Ctx, flow: StoryPlan.FlowRef) !bool {
    if (flow.ns.len == 0) return false;

    const key = try std.fmt.allocPrint(ctx.alloc.arena, "{s}_{d}", .{ flow.ns, flow.id });
    const instance = ctx.assets.tables.flow.getDataById(key) orelse {
        log.warn("quest flow {s} not found", .{key});
        return false;
    };

    if (instance.DungeonId != 0 and instance.DungeonId != ctx.scene.instance_id and !routeDialogue(ctx)) {
        if (ctx.assets.tables.instance_dungeon.getDataById(instance.DungeonId) != null) {
            // Side quests take the same switch path; see playFlowEntry.
            const inc = ctx.qc.allocFlowInc();
            ctx.qc.pending_flow_inc = inc;
            ctx.qc.flow_started_ms = nowMs(ctx.io);
            ctx.qc.waiting_flow = true;
            log.info("starting quest flow {s} state {d} inc {d} (scene {d} -> {d})", .{
                key, flow.state, inc, ctx.scene.instance_id, instance.DungeonId,
            });
            try ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.LeaveSceneNotify{
                .PlayerId = ctx.qc.player_id,
                .SceneId = "",
                .TransitionOption = .{},
            });
            ctx.scene_comp.last_scene_info.instance_id = instance.DungeonId;
            try ctx.scene.saveLastScene(ctx.scene_comp, ctx.fs, ctx.alloc.gpa);
            // Scene join precedes client readiness. Keep the same token until
            // SceneLoadingFinish instead of starting the sequence mid-load.
            try saveQuestInfo(ctx.fs, ctx.alloc, ctx.qc);
            try ctx.events.enqueue(.initial_scene_join, .{});
            ctx.qc.scene_flow = .{
                .FlowIncId = inc, .FlowListName = flow.ns, .FlowId = flow.id, .StateId = flow.state,
            };
            return true;
        }
        log.warn("quest flow {s} dungeon {d} not found, playing in current scene", .{
            key, instance.DungeonId,
        });
    }

    if (ctx.qc.plot_faded and flow.hud_dialogue) try liftPlotFade(ctx, flow);
    // State 18 waits for the sleeping scene aura created at the start of the prologue.
    if (ctx.qc.info.current == 139000025 and flow.id == 1 and flow.state == 18)
        try ensureSpawned(ctx, 139000432);

    const inc = ctx.qc.allocFlowInc();
    try saveQuestInfo(ctx.fs, ctx.alloc, ctx.qc);
    ctx.qc.pending_flow_inc = inc;
    ctx.qc.flow_started_ms = nowMs(ctx.io);
    ctx.qc.waiting_flow = true;
    log.info("starting quest flow {s} state {d} inc {d}", .{ key, flow.state, inc });
    try sendStoryFlow(ctx, pb.FlowStartNotify{
        .FlowIncId = inc,
        .FlowListName = flow.ns,
        .FlowId = flow.id,
        .StateId = flow.state,
    });
    return true;
}

pub fn resumeFlow(ctx: Ctx) !void {
    if (ctx.assets.story.quests.len == 0) return;
    if (!ctx.qc.active) return;
    if (ctx.qc.finish_flow_pending or ctx.qc.enter_flow_index != null) return;
    if (ctx.qc.pending_complete or ctx.qc.step_completed) {
        // The step's flow already ended on the client; replaying it here
        // would restart a cutscene the player has finished. tick will
        // complete or advance the step once the story flow channel is free.
        ctx.qc.resume_at_ms = 0;
        ctx.qc.resume_scene_id = -1;
        return;
    }
    if (ctx.side and siblingFlowPending(ctx)) {
        // The story engine owns the single client flow channel; retry the
        // resume once it frees instead of starting a second cutscene.
        if (ctx.qc.resume_at_ms == 0) {
            ctx.qc.resume_at_ms = nowMs(ctx.io) + tick_interval_ms;
            ctx.qc.resume_scene_id = ctx.scene.instance_id;
        }
        return;
    }
    const quest = planQuest(ctx, ctx.qc.info.current) orelse return;
    if (ctx.side and !sideScene(quest, ctx.qc.info.step, ctx.scene.instance_id)) return;
    const step = currentStep(quest, ctx.qc.step_index) orelse return;
    if (!std.mem.eql(u8, step.kind, "flow") or step.flows.len == 0) return;
    const flow = step.flows[0];
    if (flow.ns.len == 0) return;

    const key = try std.fmt.allocPrint(ctx.alloc.arena, "{s}_{d}", .{ flow.ns, flow.id });
    const instance = ctx.assets.tables.flow.getDataById(key) orelse return;

    if (instance.DungeonId != 0 and instance.DungeonId != ctx.scene.instance_id and !routeDialogue(ctx)) {
        if (ctx.assets.tables.instance_dungeon.getDataById(instance.DungeonId) != null) {
            // Side quests take the same resume/switch path; the old bail-out
            // left them stuck in the wrong map forever.
            if (ctx.scene_comp.last_scene_info.instance_id == instance.DungeonId) {
                log.info("quest resume waiting for scene {d} to load (quest {d}, node {d})", .{
                    instance.DungeonId, quest.id, step.node,
                });
                return;
            }
            // Story flows for later quests live in their own dungeons (e.g.
            // 68/2502). After a reconnect the player lands in the quest's
            // default scene, so switch to the flow's dungeon and keep waiting;
            // the next resumeFlow call after SceneLoadingFinish re-sends it.
            log.info("quest resume switching scene {d} -> {d} for flow {s} state {d} (quest {d}, node {d}, side={})", .{
                ctx.scene.instance_id, instance.DungeonId, key, flow.state, quest.id, step.node, ctx.side,
            });
            ctx.qc.resume_at_ms = 0;
            // The scene is torn down before the flow starts in the target
            // dungeon: an inc from a flow started in the old scene no longer
            // counts, and the flow timeout must not expire while the client
            // reloads.
            ctx.qc.pending_flow_inc = 0;
            ctx.qc.flow_started_ms = nowMs(ctx.io);
            try ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.LeaveSceneNotify{
                .PlayerId = ctx.qc.player_id,
                .SceneId = "",
                .TransitionOption = .{},
            });
            ctx.scene_comp.last_scene_info.instance_id = instance.DungeonId;
            try ctx.scene.saveLastScene(ctx.scene_comp, ctx.fs, ctx.alloc.gpa);
            try ctx.events.enqueue(.initial_scene_join, .{});
            return;
        } else {
            log.warn("quest flow {s} dungeon {d} not found, resuming in current scene", .{
                key, instance.DungeonId,
            });
        }
    }

    const now = nowMs(ctx.io);
    if (ctx.qc.resume_at_ms == 0) {
        ctx.qc.resume_at_ms = now + resume_delay_ms;
        ctx.qc.resume_scene_id = ctx.scene.instance_id;
        if (ctx.qc.next_tick_ms > now + tick_interval_ms) {
            ctx.qc.next_tick_ms = now + tick_interval_ms;
        }
        log.info("quest resume deferred {d}ms after scene load (quest {d} node {d} scene {d})", .{
            resume_delay_ms, quest.id, step.node, ctx.scene.instance_id,
        });
        return;
    }
    if (now < ctx.qc.resume_at_ms) return;
    ctx.qc.resume_at_ms = 0;
    const armed_scene = ctx.qc.resume_scene_id;
    ctx.qc.resume_scene_id = -1;
    if (armed_scene != -1 and armed_scene != ctx.scene.instance_id) {
        log.info("quest resume dropped: scene changed {d} -> {d} (quest {d}, node {d})", .{
            armed_scene, ctx.scene.instance_id, quest.id, step.node,
        });
        return;
    }

    ctx.qc.flow_started_ms = nowMs(ctx.io);
    ctx.qc.waiting_flow = true;
    ctx.qc.next_tick_ms = nowMs(ctx.io) + tick_interval_ms;

    if (std.mem.eql(u8, step.cond_type, "PlayFlow")) {
        // enterPlayFlowStep already sent FlowStartNotify when the step was
        // entered. Sending another notify with a fresh inc here makes the
        // client cache the same plot twice and replay the whole CG after the
        // player skips the first playthrough.
        const flow_already_started = ctx.qc.pending_flow_inc != 0;
        log.info("full replay after scene load: quest {d} step {d}/{d} node {d} flow {s} state {d} scene {d}", .{
            quest.id, ctx.qc.step_index + 1, quest.steps.len, step.node, key, flow.state, ctx.scene.instance_id,
        });
        try pushTreeReady(ctx, quest.id);
        if (!skipPart(ctx, "node")) {
            try pushNodeStatus(ctx, quest.id, step.node, .BeforeActivate);
            try pushNodeStatus(ctx, quest.id, step.node, .Activate);
        }
        if (!skipPart(ctx, "child")) {
            try pushChildStatus(ctx, quest.id, step.node, .Enter);
            try pushChildStatus(ctx, quest.id, step.node, .EnterAction);
        }
        if (step.enter_actions.len != 0 and !skipPart(ctx, "act")) try pushChildAction(ctx, quest.id, step.node, "enter");
        try pushPlayFlowNode(ctx, quest.id, step.node);
        if (flow_already_started) {
            log.info("flow inc {d} already started when the step was entered, not restarting it", .{ctx.qc.pending_flow_inc});
        } else {
            // A HUD dialogue resumes on top of the plot fade the previous
            // segment left; releasing it here keeps the screen from staying
            // black after the reconnect.
            if (ctx.qc.plot_faded and flow.hud_dialogue) try liftPlotFade(ctx, flow);
            try pushFlowStartNotify(ctx, flow);
        }
        log.info("replay packets sent: root BA+Activate, node {d} BA+Activate, child {d} Enter+EnterAction, enterAction, playFlow event, flowStart inc {d}", .{
            step.node, step.node, ctx.qc.pending_flow_inc,
        });
        return;
    }

    const inc = ctx.qc.allocFlowInc();
    try saveQuestInfo(ctx.fs, ctx.alloc, ctx.qc);
    ctx.qc.pending_flow_inc = inc;
    // Same fade release as enterPlayFlowStep: a HUD dialogue flow is safe to
    // play while the plot fade is up and is responsible for lifting it.
    if (ctx.qc.plot_faded and flow.hud_dialogue) try liftPlotFade(ctx, flow);
    log.info("resending quest flow {s} state {d} inc {d} after scene load", .{ key, flow.state, inc });
    try sendStoryFlow(ctx, pb.FlowStartNotify{
        .FlowIncId = inc,
        .FlowListName = flow.ns,
        .FlowId = flow.id,
        .StateId = flow.state,
    });
}

fn switchToDungeon(ctx: Ctx, dungeon_id: i32) !bool {
    return travelTo(ctx, dungeon_id, 0);
}

fn travelTo(ctx: Ctx, dungeon_id: i32, anchor: i64) !bool {
    if (dungeon_id == 0 or dungeon_id == ctx.scene.instance_id) return false;
    const instance = ctx.assets.tables.instance_dungeon.getDataById(dungeon_id) orelse return false;
    var location: ?[3]f32 = null;
    var rotation: ?[3]f32 = null;
    if (ctx.side) {
        // Re-entering a saved map must still land at the scripted destination.
        location = .{ @floatFromInt(instance.BornPosition[0]), @floatFromInt(instance.BornPosition[1]), @floatFromInt(instance.BornPosition[2]) };
        if (anchor > 0) {
            for (ctx.assets.tables.level_entity_config.items) |cfg| {
                if (cfg.MapId != dungeon_id or cfg.EntityId != anchor or cfg.Transform.len < 3) continue;
                const pos = cfg.Transform[0];
                const rot = cfg.Transform[1];
                const scale = cfg.Transform[2];
                location = .{ pos.X / (if (scale.X != 0) scale.X else 100), pos.Y / (if (scale.Y != 0) scale.Y else 100), pos.Z / (if (scale.Z != 0) scale.Z else 100) };
                rotation = .{ rot.X / 100, rot.Y / 100, rot.Z / 100 };
                break;
            }
        }
    }

    log.info("quest switching scene {d} -> {d}", .{ ctx.scene.instance_id, dungeon_id });
    try ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.LeaveSceneNotify{
        .PlayerId = ctx.qc.player_id,
        .SceneId = "",
        .TransitionOption = .{},
    });
    ctx.scene_comp.last_scene_info.instance_id = dungeon_id;
    try ctx.scene.saveLastScene(ctx.scene_comp, ctx.fs, ctx.alloc.gpa);
    try ctx.events.enqueue(.initial_scene_join, .{ .location = location, .rotation = rotation });
    return true;
}

fn startQuest(ctx: Ctx, quest: *const StoryPlan.Quest) !void {
    if (!ctx.side) {
        if (try switchToDungeon(ctx, quest.dungeon)) return;
    }

    const unlocked_before = moonChasingTeamSnapshot(ctx);
    ctx.qc.info.current = quest.id;
    ctx.qc.info.step = quest.first_step;
    ctx.qc.info.step_action = step_action_none;
    ctx.qc.info.finish_flow_index = 0;
    ctx.qc.active = true;
    ctx.qc.step_index = quest.first_step;
    ctx.qc.last_scene_instance = ctx.scene.instance_id;
    saveInfo(ctx);
    pushMoonChasingTeamUnlocks(ctx, if (unlocked_before) |s| s.items else null);

    log.info("starting quest {d} (chapter {d}, {d} steps)", .{ quest.id, quest.chapter, quest.steps.len });
    log.info("startQuest pushes: list/focus/bt/root/accept for quest {d}", .{quest.id});

    try pushQuestList(ctx);
    if (!ctx.side) try pushQuestFocus(ctx, quest.id);
    try pushBehaviorTree(ctx, quest.id);
    try pushTreeReady(ctx, quest.id);
    try pushQuestAccept(ctx, quest.id);

    _ = try executeMarkedActions(ctx, quest.id, 0, 3, 0, quest.accept_actions);
    if (try executeMarkedActions(ctx, quest.id, 0, 3, 1, quest.active_actions)) return;
    if (try executeMarkedActions(ctx, quest.id, 0, 3, 2, quest.pre_step_actions)) return;

    try enterStep(ctx, quest);
}

fn enterStep(ctx: Ctx, quest: *const StoryPlan.Quest) !void {
    // A resume deadline armed while an older step was loading must not fire
    // against this one and replay its flow mid-cutscene. A stale step
    // deadline from a previous timer step must not skip this one either.
    ctx.qc.resume_at_ms = 0;
    ctx.qc.resume_scene_id = -1;
    ctx.qc.step_deadline_ms = 0;
    ctx.qc.finish_flow_deferred = false;
    const step = currentStep(quest, ctx.qc.step_index) orelse {
        try finishQuest(ctx, quest);
        return;
    };

    ctx.qc.step_entered_ms = nowMs(ctx.io);
    if (streq(step.cond_type, "ScheduleTime")) {
        const row = ctx.assets.tables.time_of_day.getDataById(1) orelse return;
        const minutes = ctx.scene.instance.map_time.gameMinutes(std.Io.Clock.real.now(ctx.io).toMilliseconds(), row.Rate);
        ctx.qc.schedule_day = @divTrunc(minutes, 1440) + quest_vars.intField(step.condition, "Day", 0);
    }
    ctx.qc.step_completed = false;
    ctx.qc.pending_complete = false;
    ctx.qc.interacted = false;
    ctx.qc.interaction_target = 0;
    ctx.qc.selected_flow = null;
    ctx.qc.enter_flow_index = null;
    ctx.qc.scene_flow = null;
    ctx.qc.waiting_flow = false;
    ctx.qc.pending_flow_inc = 0;
    ctx.qc.finish_flow_pending = false;
    ctx.qc.finish_flow_inc = 0;
    ctx.qc.auto_steps_done = 0;

    if (ctx.side and !sideScene(quest, ctx.qc.step_index, ctx.scene.instance_id)) {
        ctx.qc.active = false;
        return;
    }
    // Arrival is the condition, not a second entry into the origin map.
    if (ctx.side and step.arrival_id > 0 and ctx.scene.instance_id == step.arrival_id) {
        ctx.qc.next_tick_ms = nowMs(ctx.io) + tick_interval_ms;
        return;
    }

    // The entry condition can advance directly into the matching clear condition.
    // Wait for InstLeave before returning to the quest's parent scene.
    if (insideStoryDungeon(ctx, step)) return;

    // Non-flow steps live in the scene their data points at (interact target
    // variants, enter flows, or the previous step's exit scene). Switch there
    // before announcing the step so spawns and interactions happen in the
    // right scene instead of falling back to a variant from another map.
    const is_flow_step = std.mem.eql(u8, step.kind, "flow");
    if (!is_flow_step and !ctx.side) {
        const prev_scene = stepEntryScene(ctx, quest, ctx.qc.step_index);
        const target_scene = stepEntrySceneFor(ctx, step, prev_scene);
        if (target_scene != 0 and target_scene != ctx.scene.instance_id and
            ctx.assets.tables.instance_dungeon.getDataById(target_scene) != null)
        {
            log.info("quest {d} step {d}/{d} expects scene {d}, switching from {d}", .{
                quest.id, ctx.qc.step_index + 1, quest.steps.len, target_scene, ctx.scene.instance_id,
            });
            ctx.qc.last_scene_instance = -1;
            if (try switchToDungeon(ctx, target_scene)) return;
        }
    }

    log.info("quest {d} step {d}/{d}: node {d} kind {s} ({s})", .{
        quest.id,
        ctx.qc.step_index + 1,
        quest.steps.len,
        step.node,
        step.kind,
        step.cond_type,
    });

    const skip_notify = skipPart(ctx, "notify");
    const skip_spawn = skip_notify or skipPart(ctx, "spawn");
    const is_play_flow = std.mem.eql(u8, step.kind, "flow") and
        std.mem.eql(u8, step.cond_type, "PlayFlow");

    if (!skip_notify) {
        if (!skipPart(ctx, "node")) {
            try pushNodeStatus(ctx, quest.id, step.node, .BeforeActivate);
            try pushNodeStatus(ctx, quest.id, step.node, .Activate);
        }
        if (!skipPart(ctx, "child")) {
            try pushChildStatus(ctx, quest.id, step.node, .Enter);
            try pushChildStatus(ctx, quest.id, step.node, .EnterAction);
        }
        if (step.enter_actions.len != 0 and !skipPart(ctx, "act")) try pushChildAction(ctx, quest.id, step.node, "enter");
        // The client starts a PlayFlow node's flow from its own condition
        // while the node is in EnterAction; Progress must follow that event,
        // not precede it, or the client has already left the entering phase.
        if (!is_play_flow) {
            if (!skipPart(ctx, "child")) try pushChildStatus(ctx, quest.id, step.node, .Progress);
        }
    }

    if (!skip_spawn) {
        if (questLift(quest.id, step.node)) |lift| {
            try ensureSpawned(ctx, lift.id);
            if (lift.control != lift.id) {
                try ensureSpawned(ctx, lift.control);
                if (findSceneEntityByConfig(ctx, lift.id)) |net| {
                    // Prepare the switch's starting floor. This is not a player interaction.
                    try ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.ElevatorMoveNotify{ .EntityId = net, .TargetFloor = 3 - lift.target });
                }
            }
        }
        for (step.spawn) |entity_id| {
            try ensureSpawned(ctx, entity_id);
        }
        if (std.mem.eql(u8, step.kind, "kill")) {
            for (step.kill) |entity_id| {
                if (quest.id != 139000025 or step.node != 91 or !ctx.qc.isKilled(entity_id))
                    try ensureSpawned(ctx, entity_id);
            }
            for (step.awake) |entity_id| try ensureSpawned(ctx, entity_id);
        }
        if (std.mem.eql(u8, step.kind, "interact")) {
            for (step.interact) |entity_id| try ensureSpawned(ctx, entity_id);
        }
        if (streq(step.cond_type, "HandInItems")) {
            const option_entity = quest_conditions.conditionAddOptionEntity(step.condition);
            if (option_entity > 0) try ensureSpawned(ctx, option_entity);
        }
        if (streq(step.cond_type, "AwakeAndLoadEntity")) {
            for (jsonArrayField(step.condition, "EntityIds")) |value| {
                const entity_id = quest_vars.asInt(value) orelse continue;
                try ensureSpawned(ctx, entity_id);
            }
        }
    }

    if (!skip_spawn and quest.id == 139000025 and (step.node == 14 or step.node == 182)) {
        const id = quest_vars.intField(step.condition, "EntityId", 0);
        if (id == 310000014 and !ctx.qc.isKilled(id)) {
            try ensureSpawned(ctx, id);
            // Phase one is granted by the preceding cutscene before the boss exists.
            if (step.node == 14) try applyEntityBuff(ctx, id, 611390121, true, id);
            if (step.node == 182 and ctx.qc.info.hasActionMark(quest.id, step.node, 1, 0))
                try applyEntityBuff(ctx, id, 611390122, true, id);
        }
    }
    if (try executeStepStartEffects(ctx, quest, step)) return;
    if (!skip_spawn) {
        try publishOptions(ctx, step, true);
        if (questDevice(ctx, step)) |dev| {
            try ensureSpawned(ctx, dev.id);
            for (dev.controls) |control| try ensureSpawned(ctx, control);
            if (findSceneEntityByConfig(ctx, dev.id)) |net| {
                const done = ctx.qc.info.hasActionMark(quest.id, step.node, device_done, dev.id);
                try deviceTag(ctx, net, if (done) dev.state else dev.initial);
            }
        }
    }

    const now = nowMs(ctx.io);
    if (std.mem.eql(u8, step.kind, "flow")) {
        if (is_play_flow and (step.enter_flows.len != 0 or ctx.qc.scene_loading)) {
            ctx.qc.enter_flow_index = 0;
            try startEntrySegment(ctx, step);
        } else if (step.flows.len > 0) {
            if (std.mem.eql(u8, step.cond_type, "PlayFlow")) {
                ctx.qc.pending_flow_inc = 0;
                ctx.qc.flow_started_ms = now;
                ctx.qc.waiting_flow = true;
                try enterPlayFlowStep(ctx, quest, step);
            } else if (!try startFlow(ctx, step.flows[0])) {
                ctx.qc.waiting_flow = false;
                ctx.qc.pending_flow_inc = 0;
                ctx.qc.step_deadline_ms = 0;
            }
        } else {
            ctx.qc.step_deadline_ms = 0;
        }
    } else {
        if (step.enter_flows.len != 0) {
            ctx.qc.enter_flow_index = 0;
            try startEntrySegment(ctx, step);
        }

        if (std.mem.eql(u8, step.kind, "timer")) {
            ctx.qc.step_deadline_ms = now + @as(i64, @intFromFloat(@max(step.timer, 1.0) * 1000.0));
        } else if (std.mem.eql(u8, step.kind, "area")) {
            ctx.qc.step_deadline_ms = 0;
        } else if (std.mem.eql(u8, step.kind, "kill")) {
            ctx.qc.step_deadline_ms = 0;
        } else if (std.mem.eql(u8, step.kind, "interact")) {
            ctx.qc.step_deadline_ms = now + interact_timeout_ms;
        } else if (std.mem.eql(u8, step.cond_type, "FinishDungeon")) {
            ctx.qc.step_deadline_ms = 0;
        } else {
            ctx.qc.step_deadline_ms = 0;
        }
    }

    ctx.qc.next_tick_ms = now + tick_interval_ms;
}

fn startEntrySegment(ctx: Ctx, step: *const StoryPlan.Step) !void {
    const index = ctx.qc.enter_flow_index orelse return;
    // A flow pushed before SceneLoadingFinishRequest is refused by the client
    // ("the scene is still loading") and comes back as an early FlowEnd, which
    // strands the step. Keep the index armed; tick retries after the gate
    // clears.
    if (ctx.qc.scene_loading) return;
    if (index < step.enter_flows.len) {
        ctx.qc.selected_flow = step.enter_flows[index];
        if (try startFlow(ctx, step.enter_flows[index])) return;
    }
    ctx.qc.enter_flow_index = null;
    ctx.qc.selected_flow = null;
    if (streq(step.cond_type, "PlayFlow") and step.flows.len != 0) {
        const quest = planQuest(ctx, ctx.qc.info.current) orelse return;
        ctx.qc.waiting_flow = true;
        ctx.qc.flow_started_ms = nowMs(ctx.io);
        try enterPlayFlowStep(ctx, quest, step);
    }
}

fn finishDungeonReached(ctx: Ctx, step: *const StoryPlan.Step) bool {
    const dungeon_comp = ctx.dungeon_comp orelse return false;
    const required: i32 = if (step.dungeon_count > 0) step.dungeon_count else 1;
    var count: i32 = 0;
    if (step.dungeon_id > 0) {
        count = DungeonInfo.getCount(dungeon_comp.info.finish_counts, step.dungeon_id);
    } else if (step.dungeon_subtype > 0) {
        for (ctx.assets.tables.instance_dungeon.items) |inst| {
            if (inst.InstSubType != step.dungeon_subtype) continue;
            const value = DungeonInfo.getCount(dungeon_comp.info.finish_counts, inst.Id);
            const sum = @as(i64, count) + @as(i64, value);
            count = @intCast(@min(sum, @as(i64, std.math.maxInt(i32))));
        }
    }
    return count >= required;
}

fn allKillTargetsDead(ctx: Ctx, step: *const StoryPlan.Step) bool {
    if (step.kill.len == 0) {
        if (step.awake.len == 0) return true;
        for (step.awake) |id| {
            if (!ctx.qc.isKilled(id)) return false;
        }
        return true;
    }
    for (step.kill) |id| {
        if (!ctx.qc.isKilled(id)) return false;
    }
    return true;
}

fn entityUsedByMainline(ctx: Ctx, entity_id: i64) bool {
    for (ctx.assets.story.quests) |*quest| {
        if (quest.side) continue;
        for (quest.steps) |*step| {
            for (step.destroy) |id| if (id == entity_id) return true;
            for (step.spawn) |id| if (id == entity_id) return true;
            for (step.awake) |id| if (id == entity_id) return true;
            for (step.kill) |id| if (id == entity_id) return true;
            for (step.interact) |id| if (id == entity_id) return true;
        }
    }
    return false;
}

// Start the next entry in a step's finish_flows list, skipping entries this
// server cannot play (empty or wrong dungeon for the side engine). Returns
// true when a finish flow was started and we now wait for its FlowEnd.
// Node 159's two sequences leave a black screen for the next camera shot.
// The following HUD dialogue cannot lift it on its own.
fn moveAfterBoss(ctx: Ctx, in_plot: bool) !void {
    const location = [3]f32{ -105396, 75049, 6715 };
    try ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.TeleportNotify{
        .MapId = ctx.scene.instance_id,
        .Pos = .{ .X = location[0], .Y = location[1], .Z = location[2] },
        .Rot = .{ .Yaw = 55 },
        .Reason = .Action,
        .DisableAutoFade = in_plot,
    });
    for (ctx.scene.instance.players) |*player| {
        if (player.id != ctx.qc.player_id) continue;
        player.location = location;
        player.rotation = .{ 0, 0, 55 };
    }
    const slice = ctx.scene.entities.slice();
    for (slice.items(.direct_control), slice.items(.position)) |controlled, *position| {
        if (controlled == null) continue;
        if (position.*) |*pos| {
            pos.location = location;
            pos.rotation = .{ 0, 0, 55 };
        }
    }
    log.info("quest 139000025 node 159 positioned after boss, in plot={any}", .{in_plot});
}

fn liftPlotFade(ctx: Ctx, flow: StoryPlan.FlowRef) !void {
    try ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.FlowSkipBlackScreenNotify{
        .FlowListName = flow.ns, .FlowId = flow.id, .StateId = flow.state, .FadeOutScreen = true,
    });
    ctx.qc.plot_faded = false;
    log.info("released plot fade after {s}_{d} state {d}", .{ flow.ns, flow.id, flow.state });
}

// Only a configured FadeOutScreen between this segment and the next
// permits closing a sequence-owned fade. Adjacent sequences can share it.
fn endsFade(step: *const StoryPlan.Step, index: i32) bool {
    var segment: i32 = -1;
    for (step.finish_actions) |action| {
        const name = quest_vars.stringField(action, "Name") orelse continue;
        if (streq(name, "PlayFlow")) segment += 1;
        if (segment > index) break;
        if (segment == index and streq(name, "FadeOutScreen")) return true;
    }
    return false;
}

fn bossTransition(ctx: Ctx, step: *const StoryPlan.Step) !bool {
    const qc = ctx.qc;
    if (qc.info.hasActionMark(139000025, 159, 7, 0)) {
        if (qc.plot_faded) try liftPlotFade(ctx, step.finish_flows[1]);
        return false;
    }
    qc.finish_flow_deferred = true;
    if (qc.scene_loading) return true;
    const now = nowMs(ctx.io);
    if (qc.transition_deadline_ms == 0) {
        try moveAfterBoss(ctx, true);
        qc.transition_deadline_ms = now + 5000;
        return true;
    }
    if (now < qc.transition_deadline_ms) return true;
    // QuestNodeData indices 5 and 6 are CameraLookAt (async) and FadeOutScreen.
    // Do not replay the PlayFlow actions on either side of this range.
    try pushChildRange(ctx, 139000025, 159, "finish", 5, 6);
    qc.transition_deadline_ms = 0;
    try qc.info.addActionMark(ctx.alloc.gpa, 139000025, 159, 7, 0);
    saveInfo(ctx);
    qc.next_tick_ms = now + 2000;
    return true;
}

fn startFinishFlowFrom(ctx: Ctx, step: *const StoryPlan.Step, from: i32) !bool {
    // Any explicit start supersedes a pending deferred start; leaving the flag
    // set would start the same chain twice once tick runs again.
    ctx.qc.finish_flow_deferred = false;
    const count: i32 = @intCast(step.finish_flows.len);
    var index: i32 = from;
    if (index < 0) index = 0;
    if (index < count and ctx.qc.scene_loading) {
        ctx.qc.finish_flow_deferred = true;
        return true;
    }
    while (index < count) : (index += 1) {
        const flow = step.finish_flows[@intCast(index)];
        if (flow.ns.len == 0) continue;
        if (!ctx.side and ctx.qc.info.current == 139000025 and step.node == 159 and index == 2 and
            flow.id == 1 and flow.state == 22 and try bossTransition(ctx, step)) return true;
        ctx.qc.info.finish_flow_index = index;
        // Both story and side quests resume the interrupted finish segment.
        ctx.qc.info.step_action = step_action_completed;
        saveInfo(ctx);
        const started = startFlow(ctx, flow) catch |err| {
            ctx.qc.finish_flow_deferred = true;
            return err;
        };
        if (!started) continue;
        ctx.qc.finish_flow_pending = true;
        ctx.qc.finish_flow_inc = ctx.qc.pending_flow_inc;
        ctx.qc.finish_flow_started_ms = nowMs(ctx.io);
        ctx.qc.waiting_flow = false;
        return true;
    }
    return false;
}

fn completeStep(ctx: Ctx, quest: *const StoryPlan.Quest, step: *const StoryPlan.Step) !void {
    if (ctx.qc.step_completed) return;
    ctx.qc.step_completed = true;
    ctx.qc.info.step_action = step_action_completed;

    try pushChildStatus(ctx, quest.id, step.node, .Finished);
    try pushChildStatus(ctx, quest.id, step.node, .FinishAction);
    if (step.finish_actions.len != 0) try pushChildAction(ctx, quest.id, step.node, "finish");
    try pushNodeStatus(ctx, quest.id, step.node, .CompletedSuccess);

    try ctx.qc.info.addNodeHistory(ctx.alloc.gpa, quest.id, step.node);
    _ = try executeMarkedActionsOnce(ctx, quest.id, step.node, 2, 0, step.finish_actions);
    _ = try executeMarkedActionsOnce(ctx, quest.id, step.node, 2, 1, step.post_actions);
    saveInfo(ctx);

    for (step.destroy) |entity_id| {
        if (ctx.side and entityUsedByMainline(ctx, entity_id)) {
            log.info("side quest {d} leaves entity {d} for the main story", .{ quest.id, entity_id });
            continue;
        }
        destroyEntity(ctx, entity_id);
    }
    saveInfo(ctx);

    if (step.finish_flows.len > 0) {
        // Play every finish flow in order; starting only the first one used
        // to drop the remaining finish cutscenes (56 plan steps have 2-3).
        ctx.qc.info.finish_flow_index = 0;
        if (ctx.side) {
            ctx.qc.info.step_action = step_action_completed;
            // Persist the finished step before its finish cutscene starts so
            // a crash mid-flow resumes by replaying it, not by replaying the
            // whole step.
            saveInfo(ctx);
        }
        if (try startFinishFlowFrom(ctx, step, 0)) return;
        try advanceStep(ctx, quest);
        return;
    }

    try advanceStep(ctx, quest);
}

// Keep the original saved indices. This plan exports the kill before phase two.
fn nextStoryStep(quest: *const StoryPlan.Quest, info: *const QuestInfo) i32 {
    const index = info.step;
    if (currentStep(quest, index)) |step| {
        if (step.next_step) |next| return next;
    }
    if (quest.id == 139000025 and quest.steps.len >= 19 and
        quest.steps[15].node == 14 and quest.steps[16].node == 91 and quest.steps[17].node == 182)
    {
        return switch (index) {
            15 => 17,
            17 => if (info.hasNodeHistory(quest.id, 91)) 18 else 16,
            16 => 18,
            else => index + 1,
        };
    }
    return index + 1;
}

fn phaseReady(node: i32, state: ?i32) bool {
    // SM_MB1Wuguanzhe00601 holds these camera states until the next phase tag.
    return (node == 14 and state == 55) or (node == 182 and state == 51);
}

fn advanceStep(ctx: Ctx, quest: *const StoryPlan.Quest) !void {
    ctx.qc.info.step_action = step_action_none;
    ctx.qc.info.finish_flow_index = 0;
    const prior = currentStep(quest, ctx.qc.info.step);
    const intended = nextStoryStep(quest, &ctx.qc.info);
    ctx.qc.info.step = intended;
    // Old saves may have visited a reordered section already.
    if (ctx.side) {
        while (currentStep(quest, ctx.qc.info.step)) |next| {
            if (next.scene_id == 0 or !ctx.qc.info.hasNodeHistory(quest.id, next.node)) break;
            ctx.qc.info.step = nextStoryStep(quest, &ctx.qc.info);
        }
    }
    ctx.qc.step_index = ctx.qc.info.step;
    saveInfo(ctx);
    if (currentStep(quest, ctx.qc.info.step) == null) {
        try finishQuest(ctx, quest);
        return;
    }
    if (ctx.side and ctx.qc.info.step == intended and prior != null and prior.?.travel_anchor != null) {
        const target = quest.steps[@intCast(ctx.qc.info.step)].scene_id;
        if (target != ctx.scene.instance_id) {
            ctx.qc.step_completed = false;
            ctx.qc.active = false;
            _ = try travelTo(ctx, target, prior.?.travel_anchor.?);
            return;
        }
    }
    // A flow can run in another dungeon; the following steps are entered in
    // that scene. Do not force a return to quest.dungeon here: step data is
    // not guaranteed to live in the quest's home scene.
    try enterStep(ctx, quest);
}

fn reportQuestAchievement(ctx: Ctx, quest_id: i32) void {
    const inv = ctx.inventory_comp orelse return;
    var scratch_state = std.heap.ArenaAllocator.init(ctx.alloc.gpa);
    defer scratch_state.deinit();
    const scratch = scratch_state.allocator();
    var ach_info = achievement.loadInfo(scratch, ctx.fs, ctx.qc.player_id) catch |err| {
        log.warn("failed to load achievement info for quest {d}: {t}", .{ quest_id, err });
        return;
    };
    const ach_ctx: achievement.Context = .{
        .alloc = ctx.alloc,
        .fs = ctx.fs,
        .assets = ctx.assets,
        .conn = ctx.conn,
        .io = ctx.io,
        .inventory_comp = inv,
        .basic_comp = @constCast(ctx.basic_comp),
        .player_id = ctx.qc.player_id,
        .scratch = scratch,
    };
    achievement.reportQuestComplete(
        &ach_ctx,
        &ach_info,
        quest_id,
        achievement.nowSeconds(ctx.io),
    ) catch |err| {
        log.warn("failed to report quest {d} achievement progress: {t}", .{ quest_id, err });
    };
}

fn reportQuestDailyProgress(ctx: Ctx, quest_id: i32) void {
    const row = ctx.assets.tables.quest.getDataById(quest_id) orelse return;
    const kind: daily_progress.Kind = switch (row.QuestType) {
        1, 15 => .quest_tide,
        9 => .quest_hazard,
        2, 8 => .quest_story,
        else => return,
    };
    daily_progress.bump(.{
        .gpa = ctx.alloc.gpa,
        .arena = ctx.alloc.arena,
        .fs = ctx.fs,
        .player_id = ctx.qc.player_id,
    }, kind, 1);
}

fn finishQuest(ctx: Ctx, quest: *const StoryPlan.Quest) !void {
    log.info("quest {d} finished", .{quest.id});

    const unlocked_before = moonChasingTeamSnapshot(ctx);
    ctx.qc.resume_at_ms = 0;
    ctx.qc.resume_scene_id = -1;
    _ = try executeMarkedActions(ctx, quest.id, 0, 4, 0, quest.finish_actions);
    try ctx.qc.info.addFinished(ctx.alloc.gpa, quest.id);
    try enqueueQuestReward(ctx, quest);
    reportQuestAchievement(ctx, quest.id);
    reportQuestDailyProgress(ctx, quest.id);

    if (ctx.side) {
        ctx.qc.info.current = 0;
        ctx.qc.info.step = 0;
        ctx.qc.info.step_action = step_action_none;
        ctx.qc.info.finish_flow_index = 0;
        ctx.qc.active = false;
        saveInfo(ctx);
        try pushFinishedList(ctx, quest.id);
        try pushQuestFinish(ctx, quest.id);
        try pushBehaviorTreeDelete(ctx, quest.id);
        try pushQuestList(ctx);
        pushMoonChasingTeamUnlocks(ctx, if (unlocked_before) |s| s.items else null);
        return;
    }

    try pushFinishedList(ctx, quest.id);
    try pushQuestFinish(ctx, quest.id);
    try pushBehaviorTreeDelete(ctx, quest.id);

    const next = nextPlanQuest(ctx, quest.id);
    if (next) |nq| {
        ctx.qc.info.current = nq.id;
        ctx.qc.info.step = nq.first_step;
        ctx.qc.info.step_action = step_action_none;
        ctx.qc.info.finish_flow_index = 0;
        ctx.qc.active = false;
        ctx.qc.step_index = nq.first_step;
        ctx.qc.start_delay_ms = nowMs(ctx.io) + quest_start_delay_ms;
        ctx.qc.last_scene_instance = -1;
        ctx.qc.resetStepRuntime(ctx.alloc.gpa);
        saveInfo(ctx);
        try pushQuestList(ctx);
        pushMoonChasingTeamUnlocks(ctx, if (unlocked_before) |s| s.items else null);
    } else {
        ctx.qc.info.current = 0;
        ctx.qc.info.step = 0;
        ctx.qc.info.step_action = step_action_none;
        ctx.qc.info.finish_flow_index = 0;
        ctx.qc.active = false;
        saveInfo(ctx);
        try pushQuestList(ctx);
        pushMoonChasingTeamUnlocks(ctx, if (unlocked_before) |s| s.items else null);
        log.info("story complete, all {d} quests finished", .{ctx.assets.story.quests.len});
    }
}

fn questPrereqsDone(ctx: Ctx, quest: *const StoryPlan.Quest) bool {
    return quest_conditions.provideDone(condCtx(ctx), quest);
}

fn sideScene(quest: *const StoryPlan.Quest, index: i32, scene_id: i32) bool {
    const step = currentStep(quest, index) orelse return quest.dungeon == scene_id;
    if (step.scene_id == 0) return quest.dungeon == scene_id;
    return step.scene_id == scene_id or (step.arrival_id > 0 and step.arrival_id == scene_id);
}

fn sideVisit(ctx: Ctx) bool {
    const side = ctx.sibling orelse return false;
    const quest = planQuest(ctx, side.info.current) orelse return false;
    const step = currentStep(quest, side.info.step) orelse return false;
    if (!quest.side or step.scene_id == 0 or side.info.hasFinished(quest.id)) return false;
    return sideScene(quest, side.info.step, ctx.scene.instance_id) or
        (streq(step.cond_type, "FinishDungeon") and step.dungeon_id == ctx.scene.instance_id);
}

fn routeDialogue(ctx: Ctx) bool {
    if (!ctx.side) return false;
    const quest = planQuest(ctx, ctx.qc.info.current) orelse return false;
    const step = currentStep(quest, ctx.qc.step_index) orelse return false;
    // Some dialogue-only flow rows have a default map unrelated to the NPC.
    return step.scene_id != 0 and step.scene_id == ctx.scene.instance_id;
}

fn insideStoryDungeon(ctx: Ctx, step: *const StoryPlan.Step) bool {
    return !ctx.side and streq(step.cond_type, "FinishDungeon") and step.dungeon_id > 0 and
        ctx.scene.instance_id == step.dungeon_id and step.scene_id != step.dungeon_id;
}

pub fn promptStoryDungeon(ctx: Ctx, dungeon: *PlayerDungeonComponent) !void {
    if (ctx.qc.scene_loading or !ctx.qc.active or ctx.qc.flowBusy() or siblingFlowPending(ctx) or dungeon.pending_teleport_instance_id != 0) return;
    const quest = planQuest(ctx, ctx.qc.info.current) orelse return;
    const step = currentStep(quest, ctx.qc.step_index) orelse return;
    const entry = streq(step.cond_type, "EnterDungeon");
    const id = if (entry) step.arrival_id else if (streq(step.cond_type, "FinishDungeon") and !finishDungeonReached(ctx, step)) step.dungeon_id else return;
    if (id <= 0 or id == ctx.scene.instance_id) return;
    const target = ctx.assets.tables.instance_dungeon.getDataById(id) orelse return;
    if (!entry and target.InstType != 2) return;
    try @import("../network/handlers/dungeon.zig").pushInstTeleportNotify(ctx.conn, ctx.alloc, ctx.io, dungeon, target.Id, ctx.qc.player_id, true, false, false);
}

pub fn promptSideDungeon(ctx: Ctx, dungeon: *PlayerDungeonComponent) !void {
    if (!ctx.qc.active or ctx.qc.flowBusy() or siblingFlowPending(ctx) or dungeon.pending_teleport_instance_id != 0) return;
    const quest = planQuest(ctx, ctx.qc.info.current) orelse return;
    const step = currentStep(quest, ctx.qc.step_index) orelse return;
    if (step.scene_id == 0 or step.scene_id != ctx.scene.instance_id) return;
    const target = if (streq(step.cond_type, "FinishDungeon") and !finishDungeonReached(ctx, step))
        step.dungeon_id
    else if (streq(step.cond_type, "EnterDungeon")) step.arrival_id else return;
    if (target <= 0 or target == ctx.scene.instance_id or ctx.assets.tables.instance_dungeon.getDataById(target) == null) return;
    try @import("../network/handlers/dungeon.zig").pushInstTeleportNotify(ctx.conn, ctx.alloc, ctx.io, dungeon, target, ctx.qc.player_id, true, false, false);
}

fn tryStartSideQuest(ctx: Ctx) !void {
    if (ctx.qc.info.current != 0 or ctx.qc.active) return;
    if (ctx.sibling) |sib| {
        // Do not open a second quest tree while a story cutscene is running.
        if (sib.flowBusy()) return;
    }

    for (ctx.assets.story.quests) |*quest| {
        if (!quest.side) continue;
        if (ctx.qc.info.hasFinished(quest.id)) continue;
        // Only automatic side quests start on their own. NPC-distributed
        // (Interact) quests are accepted through the giver's interaction.
        if (!std.mem.eql(u8, quest.distribute, "System")) continue;
        if (quest.dungeon != ctx.scene.instance_id) continue;
        if (!questPrereqsDone(ctx, quest)) continue;

        const unlocked_before = moonChasingTeamSnapshot(ctx);
        ctx.qc.info.current = quest.id;
        ctx.qc.info.step = 0;
        ctx.qc.info.step_action = step_action_none;
        ctx.qc.info.finish_flow_index = 0;
        ctx.qc.active = false;
        ctx.qc.step_index = 0;
        ctx.qc.start_delay_ms = nowMs(ctx.io) + quest_start_delay_ms;
        ctx.qc.last_scene_instance = ctx.scene.instance_id;
        ctx.qc.resetStepRuntime(ctx.alloc.gpa);
        saveInfo(ctx);
        log.info("side quest {d} accepted in scene {d} (type {d})", .{ quest.id, ctx.scene.instance_id, quest.type });
        pushMoonChasingTeamUnlocks(ctx, if (unlocked_before) |s| s.items else null);
        return;
    }
}

// Resume a side quest after it was paused or its scene was reloaded. A step
// whose flow already ended (pending_complete) or whose completion packets were
// already sent (step_completed) must not be re-entered: the client has moved
// past it, and a replay would duplicate the node and the cutscene. The
// persisted step_action rehydrates a deferral that outlived the session.
fn resumeStep(ctx: Ctx, quest: *const StoryPlan.Quest) !void {
    ctx.qc.active = true;
    ctx.qc.last_scene_instance = ctx.scene.instance_id;
    ctx.qc.step_index = ctx.qc.info.step;
    if (ctx.qc.info.step_action == step_action_flow_done) ctx.qc.pending_complete = true;
    if (ctx.qc.info.step_action == step_action_completed or
        ctx.qc.info.step_action == step_action_finish_done) ctx.qc.step_completed = true;
    if (ctx.qc.pending_complete) {
        ctx.qc.pending_complete = false;
        const step = currentStep(quest, ctx.qc.step_index) orelse {
            try finishQuest(ctx, quest);
            return;
        };
        try completeStep(ctx, quest, step);
        return;
    }
    if (ctx.qc.step_completed) {
        const step = currentStep(quest, ctx.qc.step_index) orelse {
            try finishQuest(ctx, quest);
            return;
        };
        // A scene switch or disconnect aborted the finish cutscene chain
        // before it ended; resume it from the saved index instead of
        // silently skipping the remaining cutscenes.
        if (ctx.qc.info.step_action == step_action_completed and step.finish_flows.len > 0) {
            // Older saves recorded the counter before allocating the interrupted flow.
            if (!ctx.side) {
                var history = try quest_flow.loadFlow(ctx.alloc.gpa, ctx.alloc.arena, ctx.fs, ctx.qc.player_id);
                defer history.deinit(ctx.alloc.gpa);
                if (history.active_inc < 1_000_000)
                    ctx.qc.info.flow_inc = @max(ctx.qc.info.flow_inc, history.active_inc);
            }
            if (try startFinishFlowFrom(ctx, step, ctx.qc.info.finish_flow_index)) return;
        }
        try advanceStep(ctx, quest);
        return;
    }
    try enterStep(ctx, quest);
}

fn sideSceneJoin(ctx: Ctx) !void {
    if (ctx.qc.info.current != 0) {
        const quest = planQuest(ctx, ctx.qc.info.current);
        if (quest == null or ctx.qc.info.hasFinished(ctx.qc.info.current)) {
            ctx.qc.info.current = 0;
            ctx.qc.info.step = 0;
            ctx.qc.active = false;
            saveInfo(ctx);
        } else {
            if (!sideScene(quest.?, ctx.qc.info.step, ctx.scene.instance_id)) {
                if (ctx.qc.active) clearSideFlowState(ctx.qc);
                ctx.qc.active = false;
                return;
            }
            if (ctx.sibling) |sib| {
                if (sib.flowBusy()) {
                    // This join was consumed while the story owns the single
                    // flow channel; any side flow died with the scene. Mark
                    // it paused so the next tick re-enters the saved step.
                    if (ctx.qc.waiting_flow or ctx.qc.finish_flow_pending) {
                        clearSideFlowState(ctx.qc);
                        ctx.qc.active = false;
                        ctx.qc.last_scene_instance = -1;
                    }
                    return;
                }
            }
            if (ctx.qc.step_index != ctx.qc.info.step) ctx.qc.step_index = ctx.qc.info.step;
            const resuming_flow = ctx.qc.waiting_flow or ctx.qc.finish_flow_pending;
            if (!skipPart(ctx, "notify")) {
                if (!skipPart(ctx, "list")) try pushQuestList(ctx);
                if (!skipPart(ctx, "bt")) {
                    try pushBehaviorTree(ctx, quest.?.id);
                    try pushTreeReady(ctx, quest.?.id);
                }
                if (!skipPart(ctx, "accept")) try pushQuestAccept(ctx, quest.?.id);
            }
            if (!resuming_flow and (!ctx.qc.active or ctx.qc.last_scene_instance != ctx.scene.instance_id)) {
                try resumeStep(ctx, quest.?);
            } else {
                ctx.qc.active = true;
                ctx.qc.last_scene_instance = ctx.scene.instance_id;
            }
            return;
        }
    }
    try tryStartSideQuest(ctx);
}

// A TeleportNotify during map load blocks the client's entity creation at 75%.
// Only SceneLoadingFinishRequest releases this gate, never a timer or step reset.
pub fn onSceneLoaded(ctx: Ctx) !void {
    if (ctx.side or !ctx.qc.scene_loading) return;
    ctx.qc.scene_loading = false;
    if (ctx.qc.scene_flow) |flow| {
        ctx.qc.scene_flow = null;
        if ((ctx.qc.waiting_flow and flow.FlowIncId == ctx.qc.pending_flow_inc) or
            (ctx.qc.finish_flow_pending and flow.FlowIncId == ctx.qc.finish_flow_inc))
            try sendStoryFlow(ctx, flow);
    }
    if (!ctx.qc.active or ctx.qc.info.current != 139000026 or ctx.scene.instance_id != 8) return;
    const quest = planQuest(ctx, ctx.qc.info.current) orelse return;
    const step = currentStep(quest, ctx.qc.info.step) orelse return;
    if ((step.node == 82 or step.node == 137) and ctx.qc.info.hasFinished(139000025) and
        !ctx.qc.info.hasActionMark(139000025, 159, 7, 0))
    {
        if (reachedArea(ctx, .{ .x = -110030, .y = 73280, .r = 2500 })) try moveAfterBoss(ctx, false);
        try ctx.qc.info.addActionMark(ctx.alloc.gpa, 139000025, 159, 7, 0);
        saveInfo(ctx);
    }
}

pub fn onSceneJoin(ctx: Ctx) !void {
    if (ctx.assets.story.quests.len == 0) return;
    try enqueuePendingRewards(ctx);

    if (ctx.side) {
        try sideSceneJoin(ctx);
        return;
    }

    var quest = planQuest(ctx, ctx.qc.info.current);
    if (quest == null or ctx.qc.info.hasFinished(quest.?.id)) {
        quest = firstUnfinishedQuest(ctx);
        if (quest) |q| {
            ctx.qc.info.current = q.id;
            ctx.qc.info.step = q.first_step;
            ctx.qc.active = false;
            saveInfo(ctx);
        }
    }

    const active_quest = quest orelse {
        ctx.qc.active = false;
        try pushQuestList(ctx);
        return;
    };

    // The former prologue export started at the bridge, skipping the echo tutorial.
    if (active_quest.id == 139000026 and ctx.qc.info.step == 0 and ctx.qc.info.step_action == step_action_none and
        !ctx.qc.info.hasNodeHistory(active_quest.id, 137) and !ctx.qc.info.hasActionMark(139000025, 159, 7, 0) and
        ctx.scene.instance_id == 8 and reachedArea(ctx, .{ .x = -110030, .y = 73280, .r = 2500 }))
    {
        ctx.qc.info.step = active_quest.first_step;
        saveInfo(ctx);
    }

    // A scene join that belongs to an in-flight flow must keep the flow's
    // scene; bouncing back to quest.dungeon here would strand the flow.
    if (ctx.qc.step_index != ctx.qc.info.step) ctx.qc.step_index = ctx.qc.info.step;
    const resuming_flow = ctx.qc.waiting_flow or ctx.qc.finish_flow_pending;
    ctx.qc.paused_for_side = false;
    if (!resuming_flow) {
        var target_scene = active_quest.dungeon;
        if (currentStep(active_quest, ctx.qc.step_index)) |step| {
            if (insideStoryDungeon(ctx, step) or (step.arrival_id > 0 and ctx.scene.instance_id == step.arrival_id)) {
                ctx.qc.active = true;
                ctx.qc.last_scene_instance = ctx.scene.instance_id;
                return;
            }
            if (streq(step.kind, "flow") and step.flows.len > 0) {
                target_scene = flowDungeonOf(ctx, step.flows[0]) orelse target_scene;
            } else {
                const prev_scene = stepEntryScene(ctx, active_quest, ctx.qc.step_index);
                target_scene = stepEntrySceneFor(ctx, step, prev_scene);
            }
            if (ctx.qc.info.step_action == step_action_completed and ctx.qc.info.finish_flow_index >= 0 and
                ctx.qc.info.finish_flow_index < step.finish_flows.len)
                target_scene = flowDungeonOf(ctx, step.finish_flows[@intCast(ctx.qc.info.finish_flow_index)]) orelse target_scene;
        }
        if (target_scene != ctx.scene.instance_id and !ctx.qc.flowBusy() and sideVisit(ctx)) {
            ctx.qc.active = false;
            ctx.qc.paused_for_side = true;
            return;
        }
        if (ctx.assets.tables.instance_dungeon.getDataById(target_scene) != null) {
            if (try switchToDungeon(ctx, target_scene)) return;
        }
    }

    if (skipPart(ctx, "enter")) {
        ctx.qc.active = false;
        return;
    }

    if (!skipPart(ctx, "notify")) {
        if (!skipPart(ctx, "list")) try pushQuestList(ctx);
        if (!skipPart(ctx, "focus")) try pushQuestFocus(ctx, active_quest.id);
        if (!skipPart(ctx, "bt")) {
            try pushBehaviorTree(ctx, active_quest.id);
            try pushTreeReady(ctx, active_quest.id);
        }
        if (!skipPart(ctx, "accept")) try pushQuestAccept(ctx, active_quest.id);
    }

    if (!resuming_flow and (!ctx.qc.active or ctx.qc.last_scene_instance != ctx.scene.instance_id)) {
        ctx.qc.active = true;
        ctx.qc.last_scene_instance = ctx.scene.instance_id;
        ctx.qc.step_index = ctx.qc.info.step;
        if (ctx.qc.info.step_action != step_action_none) {
            try resumeStep(ctx, active_quest);
        } else {
            try enterStep(ctx, active_quest);
        }
    } else {
        ctx.qc.active = true;
        ctx.qc.last_scene_instance = ctx.scene.instance_id;
    }
}

fn ensureTutorialEcho(ctx: Ctx) !void {
    if (ctx.qc.scene_loading or ctx.scene.instance_id != 8 or !ctx.qc.info.hasNodeHistory(139000026, 175)) return;
    const world = ctx.world_comp orelse return;
    const inventory = ctx.inventory_comp orelse return;
    @import("helpers/world_spawn.zig").ensureRocksteadyEcho(.{
        .scene = ctx.scene, .world_comp = world, .basic_comp = @constCast(ctx.basic_comp),
        .inventory_comp = inventory, .conn = ctx.conn, .fs = ctx.fs,
        .assets = ctx.assets, .alloc = ctx.alloc, .io = ctx.io,
    });
}

pub fn tick(ctx: Ctx) !void {
    if (ctx.assets.story.quests.len == 0) return;
    drainPendingRemovals(ctx);

    const now = nowMs(ctx.io);
    if (now < ctx.qc.next_tick_ms) return;
    ctx.qc.next_tick_ms = now + tick_interval_ms;
    try enqueuePendingRewards(ctx);

    if (!ctx.side and ctx.qc.paused_for_side) {
        if (!sideVisit(ctx) and !siblingFlowPending(ctx)) try onSceneJoin(ctx);
        return;
    }

    if (ctx.qc.resume_at_ms != 0) {
        if (now >= ctx.qc.resume_at_ms) {
            if (ctx.side and siblingFlowPending(ctx)) {
                // The story owns the single client flow channel; keep retrying
                // instead of dropping the deadline in the cleanup below.
                ctx.qc.resume_at_ms = now + tick_interval_ms;
                return;
            }
            try resumeFlow(ctx);
            // resumeFlow can early-return without consuming the deadline when the
            // quest state changes during the delay; clear it so tick is not starved.
            if (ctx.qc.resume_at_ms != 0) {
                ctx.qc.resume_at_ms = 0;
                ctx.qc.resume_scene_id = -1;
            }
        }
        return;
    }

    if (!ctx.qc.active) {
        if (skipPart(ctx, "enter")) return;
        if (ctx.qc.info.current == 0) {
            if (ctx.side) try tryStartSideQuest(ctx);
            return;
        }
        if (now < ctx.qc.start_delay_ms) return;
        const quest = planQuest(ctx, ctx.qc.info.current) orelse return;
        if (!ctx.side and quest.side) {
            ctx.qc.info.current = 0;
            return;
        }
        if (ctx.side and !sideScene(quest, ctx.qc.info.step, ctx.scene.instance_id)) return;
        if (ctx.side) {
            if (ctx.sibling) |sib| {
                // Never start a side flow on top of a running story cutscene;
                // the scene join that paused us may have been swallowed and
                // the story engine must get the single flow channel first.
                if (sib.flowBusy()) return;
            }
            // Resume at the saved step: startQuest would reset step 0 and
            // replay every kill/interact step after a scene-related pause.
            if (!skipPart(ctx, "notify")) {
                if (!skipPart(ctx, "list")) try pushQuestList(ctx);
                if (!skipPart(ctx, "bt")) {
                    try pushBehaviorTree(ctx, quest.id);
                    try pushTreeReady(ctx, quest.id);
                }
                if (!skipPart(ctx, "accept")) try pushQuestAccept(ctx, quest.id);
            }
            try resumeStep(ctx, quest);
            return;
        }
        if (!ctx.side) {
            if (try switchToDungeon(ctx, quest.dungeon)) return;
        }
        try startQuest(ctx, quest);
        return;
    }

    const quest = planQuest(ctx, ctx.qc.info.current) orelse {
        ctx.qc.active = false;
        if (ctx.side) {
            ctx.qc.info.current = 0;
            ctx.qc.info.step = 0;
            saveInfo(ctx);
        }
        return;
    };
    if (!ctx.side and quest.side) {
        // A legacy save can point the story slot at a side quest; never run it
        // through the story engine (it would switch scenes and steal focus).
        ctx.qc.info.current = 0;
        ctx.qc.info.step = 0;
        ctx.qc.active = false;
        saveInfo(ctx);
        return;
    }

    if (ctx.side) {
        if (ctx.sibling) |sib| {
            // Yield the single client flow/cutscene channel to the story.
            if (sib.flowBusy()) return;
        }
    }
    const step = currentStep(quest, ctx.qc.step_index) orelse {
        try finishQuest(ctx, quest);
        return;
    };

    if (ctx.side and !sideScene(quest, ctx.qc.step_index, ctx.scene.instance_id)) {
        if (ctx.qc.active) clearSideFlowState(ctx.qc);
        ctx.qc.active = false;
        return;
    }

    if (insideStoryDungeon(ctx, step)) return;
    if (ctx.qc.enter_flow_index != null and !ctx.qc.waiting_flow) {
        try startEntrySegment(ctx, step);
        return;
    }

    // Retry the pending segment once the flow channel is free.
    if (ctx.qc.finish_flow_deferred) {
        ctx.qc.finish_flow_deferred = false;
        if (try startFinishFlowFrom(ctx, step, ctx.qc.info.finish_flow_index)) return;
        ctx.qc.info.step_action = step_action_finish_done;
        saveInfo(ctx);
        try advanceStep(ctx, quest);
        return;
    }

    // The client already reported the flow as ended, but the story engine
    // owns the flow channel: wait for it before pushing Finished/finish flows.
    if (ctx.qc.pending_complete) {
        ctx.qc.pending_complete = false;
        try completeStep(ctx, quest, step);
        return;
    }

    // A last-line camera fade can remain over a dialogue choice. Only lift
    // that layer, never finish a flow or advance an objective on a timer.
    if (ctx.qc.jump_fade_ms != 0 and now >= ctx.qc.jump_fade_ms and !ctx.qc.scene_loading) {
        ctx.qc.jump_fade_ms = 0;
        if (ctx.qc.plot_cue) |cue| {
            if (ctx.qc.waiting_flow or ctx.qc.finish_flow_pending)
                try liftPlotFade(ctx, .{ .ns = cue.ns, .id = cue.id, .state = cue.state });
        }
    }
    // Only the matching FlowEnd can release a cutscene. A slow client is not completion.
    if (ctx.qc.finish_flow_pending or ctx.qc.waiting_flow) return;

    if (ctx.qc.step_completed) {
        try advanceStep(ctx, quest);
        return;
    }

    if (quest.id == 139000025 and (step.node == 14 or step.node == 182)) {
        const id = quest_vars.intField(step.condition, "EntityId", 0);
        if (id == 310000014) {
            if (ctx.qc.isKilled(id) or ctx.qc.info.hasNodeHistory(quest.id, 91))
                return completeStep(ctx, quest, step);
            const net_id = findSceneEntityByConfig(ctx, id) orelse return;
            const index = ctx.scene.net_id_map.get(net_id) orelse return;
            const fsm = if (ctx.scene.entities.items(.fsm)[index]) |*value| value else return;
            if (phaseReady(step.node, fsm.currentState(35))) try completeStep(ctx, quest, step);
            return;
        }
    }

    if (!ctx.side and quest.id == 139000026 and step.node == 176) {
        if (ctx.qc.info.hasActionMark(139000026, 176, 8, 390077021)) {
            try completeStep(ctx, quest, step);
        } else try ensureTutorialEcho(ctx);
        return;
    }
    if (!ctx.side and quest.id == 139000026 and step.node == 159) {
        // An explicit UI submission or equipping the tutorial echo confirms the UI was used.
        if (ctx.echo_comp) |echoes| {
            for (echoes.echo_map.values()) |item| {
                if (item.role_id == null or item.equipped_pos < 0) continue;
                const row = ctx.assets.tables.phantom_item.getDataById(item.id) orelse continue;
                if (row.SkillId == 200001) return completeStep(ctx, quest, step);
            }
        }
        return;
    }
    // Older versions timed out the absorption objective. Restore its pickup without rewinding.
    if (!ctx.side and (quest.id == 139000026 or quest.id == 139000027) and
        ctx.qc.info.hasNodeHistory(139000026, 176) and !ctx.qc.info.hasActionMark(139000026, 176, 8, 390077021))
        try ensureTutorialEcho(ctx);

    // The landing and the lift platform share X/Y. A horizontal radius alone
    // would finish the arrival objective on the ground floor.
    if ((quest.id == 139000027 and step.node == 202) or (quest.id == 139000029 and step.node == 35)) {
        const position = playerLocation(ctx) orelse return;
        if (@abs(position[2] - step.area.?.z) > step.area.?.r) return;
    }

    if (quest.id == 139000030 and step.node == 58) {
        // The previous objective and this flower use the same world claim.
        // A level-play finish alone does not prove the reward was collected.
        const world = ctx.world_comp orelse return;
        if (!world.levelPlayClaimed(200000020) and !world.info.has(8, 200000130)) return;
        try ctx.qc.info.setEntityState(ctx.alloc.gpa, 145800029, "关卡.Common.状态.激活");
    }
    if (questDevice(ctx, step)) |device| {
        if (!ctx.qc.info.hasActionMark(quest.id, step.node, device_done, device.id)) return;
    }
    if (step.condition != .null) {
        if (quest_conditions.eval(condCtx(ctx), step.condition) == .satisfied) {
            try completeStep(ctx, quest, step);
            return;
        }
    }

    if (ctx.side and step.scene_id != 0 and
        (step.arrival_id > 0 or streq(step.cond_type, "CheckLevelPlay") or streq(step.cond_type, "FinishDungeon"))) return;
    if (!ctx.side and step.arrival_id > 0 and streq(step.cond_type, "EnterDungeon")) return;
    const kind = step.kind;
    if (std.mem.eql(u8, kind, "area")) {
        if (step.area) |area| {
            if (reachedArea(ctx, area)) try completeStep(ctx, quest, step);
        }
    } else if (std.mem.eql(u8, kind, "kill")) {
        for (step.kill) |entity_id| {
            if (findSceneEntityByConfig(ctx, entity_id) == null and !ctx.qc.isKilled(entity_id)) {
                try ensureSpawned(ctx, entity_id);
                try restoreKillBuffs(ctx, step, entity_id);
            }
        }
        if (allKillTargetsDead(ctx, step)) try completeStep(ctx, quest, step);
    } else if (std.mem.eql(u8, kind, "interact") or streq(step.cond_type, "HandInItems")) {
        if (ctx.qc.interacted) {
            try completeStep(ctx, quest, step);
        } else {
            if (now >= ctx.qc.step_deadline_ms) {
                ctx.qc.step_deadline_ms = now + interact_timeout_ms;
                try publishOptions(ctx, step, false);
            }
        }
    } else if (std.mem.eql(u8, step.cond_type, "FinishDungeon")) {
        if (finishDungeonReached(ctx, step)) try completeStep(ctx, quest, step);
    } else if (streq(kind, "timer") and step.timer > 0 and ctx.qc.step_deadline_ms != 0 and now >= ctx.qc.step_deadline_ms) {
        try completeStep(ctx, quest, step);
    }
}

fn matchesFlowEnd(side: bool, received: i64, expected: i64) bool {
    return received == expected or (!side and received == 0);
}

pub fn onFlowEnd(ctx: Ctx, flow_inc: i64) !void {
    if (ctx.qc.scene_flow != null) return;
    const quest = planQuest(ctx, ctx.qc.info.current) orelse return;
    if (ctx.side and (!ctx.qc.active or !sideScene(quest, ctx.qc.step_index, ctx.scene.instance_id))) return;
    const step = currentStep(quest, ctx.qc.step_index) orelse return;

    if (ctx.qc.finish_flow_pending) {
        if (!matchesFlowEnd(ctx.side, flow_inc, ctx.qc.finish_flow_inc)) return;
        log.info("quest {d} finish flow ended", .{quest.id});
        const fi = ctx.qc.info.finish_flow_index;
        const last = fi + 1 == step.finish_flows.len;
        const next_step = currentStep(quest, nextStoryStep(quest, &ctx.qc.info));
        const returning_control = last and (next_step == null or
            (!streq(next_step.?.kind, "flow") and next_step.?.enter_flows.len == 0));
        const released = try finishStoryFlow(ctx);
        if (!released and !(quest.id == 139000025 and step.node == 159 and fi == 1) and
            fi >= 0 and fi < step.finish_flows.len and (returning_control or endsFade(step, fi)))
        {
            try liftPlotFade(ctx, step.finish_flows[@intCast(fi)]);
        }
        ctx.qc.finish_flow_pending = false;
        ctx.qc.finish_flow_inc = 0;
        ctx.qc.waiting_flow = false;
        // Finish the current RPC before launching another sequence. The client
        // releases its plot context from the FlowEnd response callback.
        ctx.qc.next_tick_ms = nowMs(ctx.io) + tick_interval_ms;
        const next_index = ctx.qc.info.finish_flow_index + 1;
        if (next_index < step.finish_flows.len) {
            ctx.qc.info.finish_flow_index = next_index;
            ctx.qc.info.step_action = step_action_completed;
            ctx.qc.finish_flow_deferred = true;
        } else {
            ctx.qc.info.step_action = step_action_finish_done;
        }
        saveInfo(ctx);
        return;
    }

    if (ctx.qc.waiting_flow) {
        if (!matchesFlowEnd(ctx.side, flow_inc, ctx.qc.pending_flow_inc)) return;
        const released = try finishStoryFlow(ctx);
        // An entry sequence hands control back before a kill, interaction or
        // travel objective, even if another cutscene is scheduled on completion.
        // The client can keep Plot_LastFadeEnd without sending a state push.
        // Close the plot layer at the handoff, never between adjacent clips.
        if (ctx.qc.enter_flow_index) |index| {
            if (!released and index + 1 == step.enter_flows.len and !streq(step.kind, "flow")) {
                try liftPlotFade(ctx, step.enter_flows[index]);
            }
        } else if (!released and step.finish_flows.len == 0) {
            const next = currentStep(quest, nextStoryStep(quest, &ctx.qc.info));
            if (next == null or (!streq(next.?.kind, "flow") and next.?.enter_flows.len == 0)) {
                if (ctx.qc.selected_flow) |flow| {
                    try liftPlotFade(ctx, flow);
                } else if (step.flows.len > 0) try liftPlotFade(ctx, step.flows[0]);
            }
        }
        log.info("quest {d} flow step {d} ended", .{ quest.id, step.node });
        ctx.qc.waiting_flow = false;
        ctx.qc.pending_flow_inc = 0;
        if (ctx.qc.enter_flow_index) |index| {
            // Entry clips never satisfy the objective. The next tick starts
            // the next clip, the PlayFlow condition, or normal objective checks.
            ctx.qc.enter_flow_index = index + 1;
            ctx.qc.selected_flow = null;
            ctx.qc.next_tick_ms = nowMs(ctx.io) + tick_interval_ms;
            return;
        }
        if (quest.id == 139000030 and step.node == 84 and ctx.qc.interaction_target == 133000013) {
            const dev = questDevice(ctx, step) orelse return;
            _ = try finishDevice(ctx, step, dev, 0);
        } else if (ctx.qc.interaction_target != 0 and !try finishInteraction(ctx, step)) return;
        ctx.qc.info.step_action = step_action_flow_done;
        ctx.qc.pending_complete = true;
        ctx.qc.next_tick_ms = nowMs(ctx.io) + tick_interval_ms;
        saveInfo(ctx);
        return;
    }

    // A flow listed as a plain action (not a condition) ended; nothing to advance.
}

fn drainPendingRemovals(ctx: Ctx) void {
    if (ctx.qc.pending_remove.items.len == 0) return;
    for (ctx.qc.pending_remove.items) |entry| {
        if (findSceneEntityByConfig(ctx, entry.config_id)) |net_id| {
            if (net_id == entry.net_id) destroyEntity(ctx, entry.config_id);
        }
    }
    ctx.qc.pending_remove.clearRetainingCapacity();
}

pub fn onEntityDead(ctx: Ctx, config_id: i64, net_id: i64) !void {
    if (ctx.qc.findSpawned(config_id)) |spawned| {
        if (spawned.net_id == net_id) {
            var tracked = false;
            for (ctx.qc.pending_remove.items) |pending| {
                if (pending.net_id == net_id) {
                    tracked = true;
                    break;
                }
            }
            if (!tracked) {
                ctx.qc.pending_remove.append(ctx.alloc.gpa, .{
                    .config_id = config_id,
                    .net_id = net_id,
                }) catch {};
            }
        }
    }
    if (!ctx.qc.active) return;
    if (ctx.side) {
        const quest = planQuest(ctx, ctx.qc.info.current) orelse return;
        if (!sideScene(quest, ctx.qc.step_index, ctx.scene.instance_id)) return;
    }
    try ctx.qc.markKilled(ctx.alloc.gpa, config_id);
}

const QuestLift = struct {
    id: i64,
    control: i64,
    option: i32 = 0,
    target: i32 = 2,
    control_height: f32 = 0,
    range: f32 = 200,
    state: []const u8 = "关卡.电梯.上升",
};

// Two controls are separate from the platform. Their option indices and the
// moving switch's height come from the level's ChangeLiftTarget actions.
pub fn questLift(qid: i32, node: i32) ?QuestLift {
    if (qid == 139000027 and (node == 154 or node == 202)) return .{ .id = 109002461, .control = 109002461 };
    if (qid == 139000029 and (node == 33 or node == 35)) return .{ .id = 122005926, .control = 122005926 };
    if (qid == 125000125 and node == 89) return .{ .id = 133850148, .control = 133850148, .range = 300 };
    if (qid == 125000125 and node == 96) return .{ .id = 133850151, .control = 133850151, .range = 1000 };
    if (qid == 114000020 and node == 188) return .{ .id = 118004288, .control = 118003823, .option = 1, .state = "关卡.电梯.停靠" };
    if (qid == 140000004 and node == 60) return .{ .id = 143800000, .control = 143800001, .option = 1, .target = 1, .control_height = 3050, .state = "关卡.电梯.下降" };
    return null;
}

pub fn requestQuestLift(ctx: Ctx, entity_id: i64, option: i32) !void {
    if (ctx.side or !ctx.qc.active or ctx.qc.scene_loading or ctx.qc.flowBusy() or ctx.scene.instance_id != 8) return;
    const quest = planQuest(ctx, ctx.qc.info.current) orelse return;
    const step = currentStep(quest, ctx.qc.info.step) orelse return;
    const lift = questLift(quest.id, step.node) orelse return;
    if (option != lift.option) return;
    const net = findSceneEntityByConfig(ctx, lift.id) orelse return;
    const button = findSceneEntityByConfig(ctx, lift.control) orelse return;
    if (entity_id != button and entity_id != lift.control) return;
    const index = ctx.scene.net_id_map.get(button) orelse return;
    const control = ctx.scene.entities.items(.position)[index] orelse return;
    const pos = playerLocation(ctx) orelse return;
    if (@abs(pos[2] - control.location[2] - lift.control_height) > 400 or
        !reachedArea(ctx, .{ .x = control.location[0], .y = control.location[1], .r = lift.range })) return;
    if (ctx.qc.interacted and nowMs(ctx.io) < ctx.qc.step_deadline_ms) return;
    try ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.ElevatorMoveNotify{ .EntityId = net, .TargetFloor = lift.target });
    ctx.qc.interacted = true;
    ctx.qc.step_deadline_ms = nowMs(ctx.io) + interact_timeout_ms;
    log.info("quest {d} lift {d} requested floor {d}", .{ quest.id, lift.id, lift.target });
}

pub fn onQuestSkill(qc: *PlayerQuestComponent, scene: *Scene, assets: *const Assets, basic: *const PlayerBasicComponent, fs: *FileSystem, alloc: mem.Alloc, caster: i64, skill: i32) !bool {
    if (!qc.active or qc.scene_loading or qc.flowBusy()) return false;
    const quest = assets.story.get(qc.info.current) orelse return false;
    const step = currentStep(quest, qc.step_index) orelse return false;
    if (!streq(step.cond_type, "UseSkill") or (step.scene_id > 0 and scene.instance_id != step.scene_id)) return false;
    const check = quest_vars.field(step.condition, "Check");
    if (!streq(quest_vars.stringField(check, "Type") orelse "", "CheckBySkillId") or
        quest_vars.intField(check, "SkillId", 0) != skill) return false;
    const index = scene.net_id_map.get(caster) orelse return false;
    const owner = scene.entities.items(.player_id)[index] orelse return false;
    if (owner.id != qc.player_id) return false;
    const position = for (scene.instance.players) |player| {
        if (player.id == qc.player_id) break player.location;
    } else return false;
    if (quest_conditions.evalSlot(.{
        .assets = assets, .qc = qc, .basic_comp = basic, .scene = scene,
        .scene_id = scene.instance_id, .player_pos = position,
    }, quest_vars.field(step.condition, "PreConditions")) != .satisfied) return false;
    qc.pending_complete = true;
    qc.info.step_action = step_action_flow_done;
    try saveQuestInfo(fs, alloc, qc);
    return true;
}

const Device = struct {
    id: i64,
    map: i32,
    state: []const u8,
    initial: []const u8,
    option: i32 = 0,
    actions: i32 = 1,
    puzzle: bool = false,
    controls: []const i64 = &.{},
};

// Only options whose configured state change matches this objective are eligible.
// The signal devices and tuning stand report EventKeyA after the puzzle succeeds.
fn questDevice(ctx: Ctx, step: *const StoryPlan.Step) ?Device {
    if (ctx.side or !streq(step.cond_type, "CheckEntityState")) return null;
    const conditions = jsonArrayField(step.condition, "Conditions");
    if (conditions.len != 1) return null;
    const id = quest_vars.intField(conditions[0], "EntityId", 0);
    const normal = "关卡.Common.状态.常态";
    const active = "关卡.Common.状态.激活";
    var dev: Device = .{
        .id = id, .map = 8, .initial = normal,
        .state = quest_vars.stringField(conditions[0], "State") orelse return null,
    };
    switch (id) {
        139000081, 139000082 => dev.puzzle = true,
        139000086 => dev.actions = 0,
        133000013 => dev.controls = &.{139000355},
        180700444 => {
            dev.map = 905;
            dev.controls = &.{180700443};
        },
        170750009 => {
            dev.controls = &.{ 170750011, 170750032 };
            dev.actions = 5;
        },
        109750109 => {
            dev.map = 903;
            dev.controls = &.{161750603};
            dev.option = 1;
            dev.actions = 2;
        },
        147700062 => {
            dev.map = 905;
            dev.initial = active;
            dev.actions = 5;
            dev.puzzle = true;
        },
        109000000 => {
            if (ctx.qc.info.current != 145000005 or step.node != 418) return null;
            dev.map = 903;
        },
        131000205, 131000206 => {},
        143850489, 143850498 => dev.actions = 5,
        157750050, 157750051 => {
            const reset = streq(dev.state, normal);
            const late = ctx.qc.info.hasNodeHistory(311000002, 84);
            dev.initial = if (reset) active else normal;
            dev.option = @as(i32, if (reset) 2 else 0) + @as(i32, @intFromBool(late));
            dev.actions = if (late) 8 else 9;
        },
        192750044, 192750097 => {
            dev.initial = active;
        },
        232000021, 232000022, 232000023 => {
            dev.map = 911;
            dev.actions = 2;
        },
        else => return null,
    }
    return dev;
}

fn deviceTag(ctx: Ctx, net: i64, name: []const u8) !void {
    const index = ctx.scene.net_id_map.get(net) orelse return;
    const state = if (ctx.scene.entities.items(.state_tag)[index]) |*value| value else return;
    const tag = try @import("helpers/gameplay_tags.zig").idFromName(&ctx.assets.tables.gameplay_tag_remap, name);
    if (state.state_tag_id == tag) return;
    var change: pb.EntityCommonTagNotify = .{ .Id = net };
    if (state.state_tag_id != 0) try change.Tags.append(ctx.alloc.arena, .{ .TagId = state.state_tag_id, .RemoveTagIds = true });
    try change.Tags.append(ctx.alloc.arena, .{ .TagId = tag });
    try ctx.conn.push(ctx.alloc.gpa, ctx.io, change);
    state.state_tag_id = tag;
}

pub fn interactDevice(ctx: Ctx, net: i64, option: i32, event: ?[]const u8) !bool {
    if (!ctx.qc.active or ctx.qc.scene_loading or ctx.qc.flowBusy()) return false;
    const quest = planQuest(ctx, ctx.qc.info.current) orelse return false;
    const step = currentStep(quest, ctx.qc.step_index) orelse return false;
    const dev = questDevice(ctx, step) orelse return false;
    if (dev.actions == 0 or dev.map != ctx.scene.instance_id) return false;
    const index = ctx.scene.net_id_map.get(net) orelse return false;
    const control = ctx.scene.entities.items(.config)[index].config_id;
    if (dev.controls.len != 0) {
        if (std.mem.indexOfScalar(i64, dev.controls, control) == null) return false;
    } else if (control != dev.id) return false;
    if (findSceneEntityByConfig(ctx, control) != net) return false;
    if (ctx.qc.info.hasActionMark(quest.id, step.node, device_done, dev.id)) return false;
    if (event) |key| {
        if (!dev.puzzle or ctx.qc.interaction_target != dev.id or !streq(key, "EventKeyA")) return false;
    } else {
        if (option != dev.option) return false;
        const pos = ctx.scene.entities.items(.position)[index] orelse return false;
        const player = playerLocation(ctx) orelse return false;
        if (@abs(player[2] - pos.location[2]) > 400 or
            !reachedArea(ctx, .{ .x = pos.location[0], .y = pos.location[1], .r = 500 })) return false;
        if (control == 161750603) {
            try ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.ElevatorMoveNotify{ .EntityId = net, .TargetFloor = 2 });
            return finishDevice(ctx, step, dev, net);
        }
        if (control == 139000355) {
            const flow: StoryPlan.FlowRef = .{ .ns = "剧情_新主线_CE版_第一章_第四幕_奔策候残星", .id = 1, .state = 34 };
            if (!try startFlow(ctx, flow)) return false;
            ctx.qc.selected_flow = flow;
            ctx.qc.interaction_target = dev.id;
            return true;
        }
        try ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.LevelEventNotify{
            .PlayerId = ctx.qc.player_id,
            .GameCtx = .{ .CtxType = .NormalInteract, .CtxInfo = .{ .NormalInteract = .{
                .EntityCtx = .{ .ConfigId = @intCast(control), .IncId = net }, .OptionIndex = option,
            } } },
            .TotalCount = dev.actions, .EndIndex = dev.actions - 1,
        });
        if (dev.puzzle) {
            ctx.qc.interaction_target = dev.id;
            return true;
        }
    }
    return finishDevice(ctx, step, dev, net);
}

// Gameplay060 only accepts the two FixedBulletId values in TargetGearComponent.
pub fn hitQuestTrap(ctx: Ctx, net: i64, bullet: i32) !bool {
    if (!ctx.qc.active or ctx.qc.scene_loading or ctx.qc.flowBusy() or ctx.qc.info.current != 139000029) return false;
    if (bullet != 200300005 and bullet != 200200003) return false;
    const quest = planQuest(ctx, ctx.qc.info.current) orelse return false;
    const step = currentStep(quest, ctx.qc.step_index) orelse return false;
    if (step.node != 290) return false;
    const dev = questDevice(ctx, step) orelse return false;
    if (dev.id != 139000086 or ctx.scene.instance_id != dev.map or findSceneEntityByConfig(ctx, dev.id) != net) return false;
    if (ctx.qc.info.hasActionMark(quest.id, step.node, device_done, dev.id)) return false;
    return finishDevice(ctx, step, dev, net);
}

fn finishDevice(ctx: Ctx, step: *const StoryPlan.Step, dev: Device, net: i64) !bool {
    if (dev.controls.len == 0) {
        try deviceTag(ctx, net, dev.state);
    } else if (findSceneEntityByConfig(ctx, dev.id)) |target| {
        try deviceTag(ctx, target, dev.state);
    }
    try ctx.qc.info.setEntityState(ctx.alloc.gpa, dev.id, dev.state);
    try ctx.qc.info.addActionMark(ctx.alloc.gpa, ctx.qc.info.current, step.node, device_done, dev.id);
    ctx.qc.interaction_target = 0;
    saveInfo(ctx);
    return true;
}

const device_done: u8 = 10;

fn questOptions(step: *const StoryPlan.Step) []const std.json.Value {
    if (streq(step.cond_type, "HandInItems")) {
        if (step.condition == .object) {
            if (step.condition.object.getPtr("AddOption")) |option| return option[0..1];
        }
    }
    return jsonArrayField(step.condition, "AddOptions");
}

fn optionGuid(option: std.json.Value) []const u8 {
    return quest_vars.stringField(quest_vars.field(option, "Option"), "Guid") orelse "";
}

fn optionActions(option: std.json.Value) []const std.json.Value {
    return jsonArrayField(quest_vars.field(quest_vars.field(option, "Option"), "Type"), "Actions");
}

fn optionContext(qid: i32, step: *const StoryPlan.Step) pb.GameCtxPb {
    const tree: pb.BehaviorTreeCtxPb = .{ .IncId = qid, .BtType = .BtTypeQuest, .BtId = qid, .NodeId = step.node };
    if (streq(step.cond_type, "HandInItems")) return .{
        .CtxType = .HandInItemChildQuestNode,
        .CtxInfo = .{ .HandInItemChildQuestNode = .{ .BehaviorTreeCtx = tree } },
    };
    return .{
        .CtxType = .DoInteractChildQuestNode,
        .CtxInfo = .{ .DoInteractChildQuestNode = .{ .BehaviorTreeCtx = tree } },
    };
}

const option_done: u8 = 9;

fn publishOptions(ctx: Ctx, step: *const StoryPlan.Step, initial: bool) !void {
    const qid = ctx.qc.info.current;
    for (questOptions(step)) |option| {
        const target = quest_vars.intField(option, "EntityId", 0);
        if (ctx.qc.info.hasActionMark(qid, step.node, option_done, target)) continue;
        if (!initial) {
            if (ctx.qc.findSpawned(target)) |old| {
                if (findSceneEntityByConfig(ctx, target) == old.net_id) continue;
            }
            try ensureSpawned(ctx, target);
        }
        const net = findSceneEntityByConfig(ctx, target) orelse continue;
        try ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.EntityAddDynamicInteractNotify{
            .GameCtx = optionContext(qid, step), .EntityId = net, .OptionGuid = optionGuid(option),
        });
    }
}

fn removeOption(ctx: Ctx, net: i64, option: std.json.Value) !void {
    try ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.EntityRemoveDynamicInteractNotify{
        .EntityId = net, .OptionGuid = optionGuid(option),
    });
}

fn runOptionActions(ctx: Ctx, step: *const StoryPlan.Step, option: std.json.Value, net: i64, after_flow: bool) !void {
    const actions = optionActions(option);
    var dynamic: pb.DynamicInteractCtxPb = .{
        .OptionGuid = optionGuid(option),
        .EntityCtx = .{ .ConfigId = @intCast(ctx.qc.interaction_target), .IncId = net },
        .finalOptionCtx = optionContext(ctx.qc.info.current, step),
    };
    var past_flow = false;
    var first: usize = 0;
    for (0..actions.len + 1) |i| {
        const name = if (i < actions.len) quest_vars.stringField(actions[i], "Name") orelse "" else "";
        const flow = streq(name, "PlayFlow");
        // Route plot, fades and scene changes through the quest lifecycle only.
        if (i == actions.len or flow or streq(name, "FadeInScreen") or streq(name, "TeleportDungeon") or
            streq(name, "ExitDungeon") or streq(name, "EnterMovieMode") or streq(name, "SetPlayerOperationRestriction"))
        {
            if (past_flow == after_flow and first < i) {
                try ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.LevelEventNotify{
                    .PlayerId = ctx.qc.player_id, .IncId = ctx.qc.info.current,
                    .GameCtx = .{ .CtxType = .DynamicInteract, .CtxInfo = .{ .DynamicInteract = &dynamic } },
                    .TotalCount = @intCast(i - first), .StartIndex = @intCast(first), .EndIndex = @intCast(i - 1),
                });
                _ = try executeActionList(ctx, actions[first..i]);
            }
            if (flow) past_flow = true;
            first = i + 1;
        }
    }
}

fn finishInteraction(ctx: Ctx, step: *const StoryPlan.Step) !bool {
    const target = ctx.qc.interaction_target;
    const qid = ctx.qc.info.current;
    const options = questOptions(step);
    for (options) |option| {
        if (quest_vars.intField(option, "EntityId", 0) != target) continue;
        const net = findSceneEntityByConfig(ctx, target) orelse if (ctx.qc.findSpawned(target)) |prev| prev.net_id else 0;
        if (ctx.qc.selected_flow != null) try runOptionActions(ctx, step, option, net, true);
        if (net != 0) try removeOption(ctx, net, option);
        break;
    }
    ctx.qc.interaction_target = 0;
    if (options.len > 1) {
        try ctx.qc.info.addActionMark(ctx.alloc.gpa, qid, step.node, option_done, target);
        for (options) |entry| {
            if (!ctx.qc.info.hasActionMark(qid, step.node, option_done, quest_vars.intField(entry, "EntityId", 0))) {
                ctx.qc.selected_flow = null;
                saveInfo(ctx);
                return false;
            }
        }
    }
    ctx.qc.interacted = true;
    return true;
}

pub fn onDynamicInteract(ctx: Ctx, net: i64, guid: []const u8) !bool {
    if (!ctx.qc.active or ctx.qc.flowBusy() or ctx.qc.interacted or guid.len == 0) return false;
    const quest = planQuest(ctx, ctx.qc.info.current) orelse return false;
    if (ctx.side and !sideScene(quest, ctx.qc.info.step, ctx.scene.instance_id)) return false;
    const step = currentStep(quest, ctx.qc.step_index) orelse return false;
    for (questOptions(step)) |option| {
        const target = quest_vars.intField(option, "EntityId", 0);
        if (!streq(guid, optionGuid(option)) or findSceneEntityByConfig(ctx, target) != net) continue;
        if (ctx.qc.info.hasActionMark(quest.id, step.node, option_done, target)) return false;
        if (streq(step.cond_type, "HandInItems")) {
            ctx.qc.interaction_target = target;
            return true;
        }
        const flow = interactionFlow(step, target);
        if (flow != null and ctx.side and siblingFlowPending(ctx)) return false;
        ctx.qc.interaction_target = target;
        try runOptionActions(ctx, step, option, net, false);
        if (flow) |ref| {
            if (!try startFlow(ctx, ref)) {
                ctx.qc.interaction_target = 0;
                return false;
            }
            ctx.qc.selected_flow = ref;
            ctx.qc.interacted = step.interact.len == 1;
        } else {
            if (try finishInteraction(ctx, step)) {
                ctx.qc.info.step_action = step_action_flow_done;
                ctx.qc.pending_complete = true;
                saveInfo(ctx);
            }
        }
        return true;
    }
    return false;
}

pub fn confirmDelivery(ctx: Ctx, req: pb.HandInItemRequest) !bool {
    if (!ctx.qc.active or ctx.qc.flowBusy() or ctx.qc.interacted or ctx.qc.interaction_target == 0) return false;
    if (req.TreeIncId != ctx.qc.info.current or (req.OwnerId != 0 and req.OwnerId != ctx.qc.player_id)) return false;
    const quest = planQuest(ctx, ctx.qc.info.current) orelse return false;
    if (ctx.side and !sideScene(quest, ctx.qc.info.step, ctx.scene.instance_id)) return false;
    const step = currentStep(quest, ctx.qc.step_index) orelse return false;
    if (step.node != req.NodeId or !streq(step.cond_type, "HandInItems")) return false;
    if (quest_conditions.conditionAddOptionEntity(step.condition) != ctx.qc.interaction_target or
        findSceneEntityByConfig(ctx, ctx.qc.interaction_target) == null) return false;
    const items = jsonArrayField(quest_vars.field(step.condition, "HandInItems"), "Items");
    if (items.len == 0 or items.len != req.Slots.items.len) return false;
    for (items, req.Slots.items) |item, slot| {
        const count = quest_vars.intField(item, "Count", 0);
        if (count <= 0 or slot.Need != count or slot.Items.items.len != 1 or slot.Items.items[0].Count != count) return false;
        for (jsonArrayField(item, "ItemIds")) |id| {
            if (quest_vars.asInt(id) == slot.Items.items[0].ItemId) break;
        } else return false;
    }
    if (!quest_conditions.consumeHandInItems(condCtx(ctx), ctx.alloc.gpa, step.condition)) return false;
    finalizeHandInMutation(ctx, step.condition);
    _ = try finishInteraction(ctx, step);
    try completeStep(ctx, quest, step);
    return true;
}

fn interactionFlow(step: *const StoryPlan.Step, entity_id: i64) ?StoryPlan.FlowRef {
    for (jsonArrayField(step.condition, "AddOptions")) |option| {
        if (quest_vars.intField(option, "EntityId", 0) != entity_id) continue;
        const kind = quest_vars.field(quest_vars.field(option, "Option"), "Type");
        var ref = quest_vars.field(kind, "Flow");
        for (jsonArrayField(kind, "Actions")) |action| {
            if (streq(quest_vars.stringField(action, "Name") orelse "", "PlayFlow")) {
                ref = quest_vars.field(action, "Params");
                break;
            }
        }
        return .{
            .ns = quest_vars.stringField(ref, "FlowListName") orelse return null,
            .id = @intCast(quest_vars.intField(ref, "FlowId", 0)),
            .state = @intCast(quest_vars.intField(ref, "StateId", 0)),
        };
    }
    return if (step.flows.len != 0) step.flows[0] else null;
}

fn streq(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

fn storeOf(ctx: Ctx) quest_vars.Store {
    return .{ .qc = ctx.qc, .sibling = ctx.sibling, .side = ctx.side };
}

fn condCtx(ctx: Ctx) quest_conditions.Ctx {
    const now = nowMs(ctx.io);
    const elapsed: i64 = if (ctx.qc.step_entered_ms > 0 and now > ctx.qc.step_entered_ms)
        now - ctx.qc.step_entered_ms
    else
        0;
    return .{
        .assets = ctx.assets,
        .basic_comp = ctx.basic_comp,
        .qc = ctx.qc,
        .sibling = ctx.sibling,
        .side = ctx.side,
        .scene = ctx.scene,
        .player_pos = playerLocation(ctx),
        .scene_id = ctx.scene.instance_id,
        .dungeon_comp = ctx.dungeon_comp,
        .world_comp = ctx.world_comp,
        .inventory_comp = ctx.inventory_comp,
        .now_ms = now,
        .real_ms = std.Io.Clock.real.now(ctx.io).toMilliseconds(),
        .step_elapsed_ms = elapsed,
        .step_interacted = ctx.qc.interacted,
    };
}

fn setActionState(ctx: Ctx, key: []const u8, value: i64) void {
    storeOf(ctx).shared().info.setVar(ctx.alloc.gpa, 3, key, 0, 0, value, value != 0, "") catch {};
}

fn setActionString(ctx: Ctx, key: []const u8, value: []const u8) void {
    storeOf(ctx).shared().info.setVar(ctx.alloc.gpa, 3, key, 0, 2, 0, false, value) catch {};
}

fn saveInventoryInfo(ctx: Ctx) void {
    const inv = ctx.inventory_comp orelse return;
    const path = std.fmt.allocPrint(ctx.alloc.arena, "player/{d}/{s}", .{ inv.player_id, InventoryInfo.data_path }) catch return;
    comp_util.saveStruct(ctx.fs, inv.info, path, ctx.alloc.arena) catch |err| {
        log.err("failed to save inventory after quest action: {t}", .{err});
    };
}

fn saveBasicInfo(ctx: Ctx) void {
    const basic_mut: *PlayerBasicComponent = @constCast(ctx.basic_comp);
    const path = std.fmt.allocPrint(ctx.alloc.arena, "player/{d}/basic_info", .{basic_mut.player_id}) catch return;
    comp_util.saveStruct(ctx.fs, basic_mut.info, path, ctx.alloc.arena) catch |err| {
        log.err("failed to save basic info after quest action: {t}", .{err});
    };
}

fn pushItemUpdate(ctx: Ctx, item_id: i32, count: i32) !void {
    if (item_id <= 0) return;
    var list: std.ArrayList(pb.NormalItem) = .empty;
    try list.append(ctx.alloc.arena, .{
        .Id = item_id,
        .Count = count,
        .ExpireTime = 0,
    });
    try ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.NormalItemUpdateNotify{
        .NormalItemList = list,
        .NoTips = false,
    });
}

fn questItemCount(ctx: Ctx, item_id: i32) i32 {
    const attrs = ctx.basic_comp.info.attributes;
    return switch (item_id) {
        1 => attrs.exp,
        2 => attrs.coin,
        3 => attrs.cash_coin,
        4 => attrs.rare_coin,
        else => if (ctx.inventory_comp) |inv| inv.info.normalItemCount(item_id) else 0,
    };
}

fn grantQuestItem(ctx: Ctx, item_id: i32, count: i32) void {
    if (item_id <= 0 or count <= 0) return;
    const inv = ctx.inventory_comp orelse return;
    const basic_mut: *PlayerBasicComponent = @constCast(ctx.basic_comp);
    reward.grantItem(ctx.fs, ctx.conn, ctx.io, ctx.alloc, ctx.assets, inv, basic_mut, item_id, count) catch |err| {
        log.warn("quest action grant item {d} x{d} failed: {t}", .{ item_id, count, err });
    };
}

fn consumeQuestItem(ctx: Ctx, item_id: i32, count: i32) !void {
    if (item_id <= 0 or count <= 0) return;
    const basic_mut: *PlayerBasicComponent = @constCast(ctx.basic_comp);
    if (item_id >= 1 and item_id <= 4) {
        const attrs = &basic_mut.info.attributes;
        const slot = switch (item_id) {
            1 => &attrs.exp,
            2 => &attrs.coin,
            3 => &attrs.cash_coin,
            else => &attrs.rare_coin,
        };
        const take: i32 = @intCast(@min(@as(i64, slot.*), @as(i64, count)));
        if (take > 0) {
            slot.* -= take;
            saveBasicInfo(ctx);
            pushItemUpdate(ctx, item_id, slot.*) catch {};
        }
        return;
    }
    const inv = ctx.inventory_comp orelse return;
    const have = inv.info.normalItemCount(item_id);
    const take: i32 = @intCast(@min(@as(i64, have), @as(i64, count)));
    if (take <= 0) return;
    if (try InventoryInfo.consumeNormalItem(&inv.info, ctx.alloc.gpa, item_id, take)) {
        saveInventoryInfo(ctx);
        pushItemUpdate(ctx, item_id, inv.info.normalItemCount(item_id)) catch {};
    }
}

fn jsonArrayField(value: std.json.Value, key: []const u8) []const std.json.Value {
    return quest_vars.asArray(quest_vars.field(value, key)) orelse &.{};
}

fn finalizeHandInMutation(ctx: Ctx, cond: std.json.Value) void {
    saveInventoryInfo(ctx);
    saveBasicInfo(ctx);
    const hand = quest_vars.field(cond, "HandInItems");
    const items = quest_vars.asArray(quest_vars.field(hand, "Items")) orelse return;
    for (items) |item| {
        const ids = quest_vars.asArray(quest_vars.field(item, "ItemIds")) orelse continue;
        for (ids) |value| {
            const item_id = std.math.cast(i32, quest_vars.asInt(value) orelse continue) orelse continue;
            pushItemUpdate(ctx, item_id, questItemCount(ctx, item_id)) catch {};
        }
    }
}

fn executeMarkedActionsOnce(
    ctx: Ctx,
    quest_id: i32,
    node_id: i32,
    phase: u8,
    key: i64,
    actions: []const std.json.Value,
) !bool {
    if (actions.len == 0) return false;
    if (ctx.qc.info.hasActionMark(quest_id, node_id, phase, key)) return false;
    try ctx.qc.info.addActionMark(ctx.alloc.gpa, quest_id, node_id, phase, key);
    const switched = try executeActionList(ctx, actions);
    return switched;
}

fn executeMarkedActions(
    ctx: Ctx,
    quest_id: i32,
    node_id: i32,
    phase: u8,
    key: i64,
    actions: []const std.json.Value,
) !bool {
    const ran = try executeMarkedActionsOnce(ctx, quest_id, node_id, phase, key, actions);
    if (ran or actions.len != 0) {
        saveInfo(ctx);
        if (ctx.side) {
            if (ctx.sibling) |shared| {
                saveQuestInfo(ctx.fs, ctx.alloc, shared) catch |err| {
                    log.err("failed to save shared quest info after side action: {t}", .{err});
                };
            }
        }
    }
    return ran;
}

fn executeActionList(ctx: Ctx, actions: []const std.json.Value) anyerror!bool {
    var switched = false;
    for (actions) |action| {
        if (try executeAction(ctx, action)) switched = true;
    }
    return switched;
}

fn findSaveConfig(quest: *const StoryPlan.Quest, node_id: i32) ?std.json.Value {
    for (quest.save_configs) |cfg| {
        if (cfg != .object) continue;
        if (quest_vars.intField(cfg, "node_id", 0) == node_id) return cfg;
    }
    return null;
}

fn runSaveConfigsForStep(ctx: Ctx, quest: *const StoryPlan.Quest, step: *const StoryPlan.Step) !bool {
    var switched = false;
    if (step.save_config == .object) {
        const enter_actions = jsonArrayField(step.save_config, "enter_actions");
        const init_actions = jsonArrayField(step.save_config, "init_condition_actions");
        if (try executeMarkedActions(ctx, quest.id, step.node, 5, step.node, enter_actions)) switched = true;
        if (try executeMarkedActions(ctx, quest.id, step.node, 6, step.node, init_actions)) switched = true;
    }
    for (step.save_config_nodes) |cfg_node| {
        const cfg = findSaveConfig(quest, cfg_node) orelse continue;
        const enter_actions = jsonArrayField(cfg, "enter_actions");
        const init_actions = jsonArrayField(cfg, "init_condition_actions");
        if (try executeMarkedActions(ctx, quest.id, cfg_node, 5, 0, enter_actions)) switched = true;
        if (try executeMarkedActions(ctx, quest.id, cfg_node, 6, 0, init_actions)) switched = true;
    }
    return switched;
}

fn applyEntityBuff(ctx: Ctx, id: i64, buff_id: i64, add: bool, restore_target: ?i64) !void {
    if (id <= 0 or (restore_target != null and restore_target.? != id)) return;
    var buf: [80]u8 = undefined;
    const key = try std.fmt.bufPrint(&buf, "entity_buff:{d}:{d}", .{ id, buff_id });
    if (restore_target != null) {
        const saved = storeOf(ctx).shared().info.findVar(3, key, 0) orelse return;
        if (!saved.bool_value) return;
        const cfg = ctx.assets.tables.buff.getDataById(buff_id) orelse return;
        if (cfg.DurationPolicy != .Infinite and
            !(cfg.DurationPolicy == .HasDuration and cfg.DurationMagnitude.len > 0 and cfg.DurationMagnitude[0] < 0)) return;
    } else {
        setActionState(ctx, key, if (add) 1 else 0);
    }

    const net_id = findSceneEntityByConfig(ctx, id) orelse return;
    const index = ctx.scene.net_id_map.get(net_id) orelse return;
    const entity: Scene.Entity = .{ .index = index, .net_id = net_id };
    const buffs = if (ctx.scene.entities.items(.buffs)[index]) |*component| component else return;
    if (!add) {
        try ctx.events.enqueue(.buff_removal_by_id, .{ .entity = entity, .buff_id = buff_id });
        return;
    }
    if (restore_target != null and buffs.getByBuffId(buff_id) != null) return;
    if (id == 310000014 and buff_id >= 611390121 and buff_id <= 611390123) {
        for ([_]i64{ 611390121, 611390122, 611390123 }) |other| {
            if (other != buff_id and buffs.getByBuffId(other) != null)
                try ctx.events.enqueue(.buff_removal_by_id, .{ .entity = entity, .buff_id = other });
        }
    }
    const entries = try ctx.alloc.arena.alloc(@import("events.zig").BuffAdditionEntry, 1);
    entries[0] = .{ .id = buff_id, .is_active = true };
    try ctx.events.enqueue(.buff_addition, .{ .target = entity, .instigator = entity, .buffs = entries });
}

fn entityBuffAction(ctx: Ctx, params: std.json.Value, add: bool, restore_target: ?i64) !void {
    for (jsonArrayField(params, "BuffIds")) |value| {
        const buff_id = quest_vars.asInt(value) orelse continue;
        try applyEntityBuff(ctx, quest_vars.intField(params, "EntityId", 0), buff_id, add, restore_target);
        for (jsonArrayField(params, "EntityIds")) |item| {
            try applyEntityBuff(ctx, quest_vars.asInt(item) orelse continue, buff_id, add, restore_target);
        }
    }
}

// A replacement monster loses its transient effects. Only restore persistent
// buffs belonging to this kill step, without replaying its other actions.
fn restoreKillBuffs(ctx: Ctx, step: *const StoryPlan.Step, id: i64) !void {
    for (step.enter_actions) |action| {
        if (!streq(quest_vars.stringField(action, "Name") orelse continue, "AddBuffToEntity")) continue;
        try entityBuffAction(ctx, quest_vars.field(action, "Params"), true, id);
    }
}

fn executeStepStartEffects(ctx: Ctx, quest: *const StoryPlan.Quest, step: *const StoryPlan.Step) !bool {
    var switched = false;
    if (try runSaveConfigsForStep(ctx, quest, step)) switched = true;
    if (ctx.qc.info.hasActionMark(quest.id, step.node, 1, 0)) {
        for (step.kill) |id| try restoreKillBuffs(ctx, step, id);
    } else if (try executeMarkedActions(ctx, quest.id, step.node, 1, 0, step.enter_actions)) switched = true;
    if (try executeMarkedActions(ctx, quest.id, step.node, 1, 1, step.actions)) switched = true;
    return switched;
}

fn executeAction(ctx: Ctx, action: std.json.Value) anyerror!bool {
    const name = quest_vars.stringField(action, "Name") orelse return false;
    const params = quest_vars.field(action, "Params");

    if (streq(name, "RunActions")) {
        const list = quest_vars.asArray(quest_vars.field(params, "ActionList")) orelse return false;
        return executeActionList(ctx, list);
    }
    if (streq(name, "__ConditionalActions")) {
        const slots = quest_vars.asArray(quest_vars.field(params, "Slots")) orelse return false;
        const cc = condCtx(ctx);
        for (slots) |slot| {
            if (quest_conditions.evalSlot(cc, quest_vars.field(slot, "Condition")) != .satisfied) continue;
            const branch_actions = quest_vars.asArray(quest_vars.field(slot, "Actions")) orelse &.{};
            return executeActionList(ctx, branch_actions);
        }
        return false;
    }
    if (streq(name, "SetVar")) {
        const left = quest_vars.field(params, "VarLeft");
        const right = quest_vars.field(params, "VarRight");
        const value = quest_vars.readVar(storeOf(ctx), right);
        try quest_vars.writeVar(storeOf(ctx), ctx.alloc.gpa, left, value);
        return false;
    }
    if (streq(name, "CalculateVar")) {
        try quest_vars.calculate(storeOf(ctx), ctx.alloc.gpa, params);
        return false;
    }
    if (streq(name, "GetItem")) {
        const items = quest_vars.asArray(quest_vars.field(params, "Items")) orelse return false;
        for (items) |item| {
            const item_id = std.math.cast(i32, quest_vars.intField(item, "ItemId", 0)) orelse continue;
            const count = std.math.cast(i32, quest_vars.intField(item, "Count", 1)) orelse continue;
            grantQuestItem(ctx, item_id, count);
        }
        return false;
    }
    if (streq(name, "DestroyQuestItem")) {
        const item_id = std.math.cast(i32, quest_vars.intField(params, "ItemId", 0)) orelse return false;
        const is_all = quest_vars.boolField(params, "IsAll", false);
        const count: i32 = if (is_all) std.math.maxInt(i32) else std.math.cast(i32, quest_vars.intField(params, "Count", 1)) orelse 1;
        consumeQuestItem(ctx, item_id, count) catch |err| {
            log.warn("quest action destroy item {d} failed: {t}", .{ item_id, err });
        };
        return false;
    }
    if (streq(name, "ChangeEntityState")) {
        const state = quest_vars.stringField(params, "State") orelse "";
        const target = storeOf(ctx).shared();
        const single = quest_vars.intField(params, "EntityId", 0);
        if (single > 0) {
            target.info.setEntityState(ctx.alloc.gpa, single, state) catch {};
        }
        for (jsonArrayField(params, "EntityIds")) |value| {
            const id = quest_vars.asInt(value) orelse continue;
            target.info.setEntityState(ctx.alloc.gpa, id, state) catch {};
        }
        return false;
    }
    if (streq(name, "AwakeEntity")) {
        for (jsonArrayField(params, "EntityIds")) |value| {
            const id = quest_vars.asInt(value) orelse continue;
            ensureSpawned(ctx, id) catch |err| {
                log.warn("quest action awake entity {d} failed: {t}", .{ id, err });
            };
        }
        return false;
    }
    if (streq(name, "DestroyEntity")) {
        for (jsonArrayField(params, "EntityIds")) |value| {
            const id = quest_vars.asInt(value) orelse continue;
            destroyEntity(ctx, id);
        }
        return false;
    }
    if (streq(name, "SetEntityVisible") or streq(name, "SetEntityClientVisibleSave")) {
        const visible = quest_vars.boolField(params, "Visible", true);
        for (jsonArrayField(params, "EntityIds")) |value| {
            const id = quest_vars.asInt(value) orelse continue;
            var key_buf: [64]u8 = undefined;
            if (std.fmt.bufPrint(&key_buf, "entity_visible:{d}", .{id})) |key| {
                setActionState(ctx, key, if (visible) 1 else 0);
            } else |_| {}
            if (visible) {
                ensureSpawned(ctx, id) catch {};
            } else {
                destroyEntity(ctx, id);
            }
        }
        return false;
    }
    if (streq(name, "UnlockEntity") or streq(name, "LockEntity")) {
        const unlocked: i64 = if (streq(name, "UnlockEntity")) 1 else 0;
        for (jsonArrayField(params, "EntityIds")) |value| {
            const id = quest_vars.asInt(value) orelse continue;
            var key_buf: [64]u8 = undefined;
            if (std.fmt.bufPrint(&key_buf, "entity_locked:{d}", .{id})) |key| {
                setActionState(ctx, key, 1 - unlocked);
            } else |_| {}
        }
        return false;
    }
    if (streq(name, "EnableLevelPlay")) {
        const configs = quest_vars.asArray(quest_vars.field(params, "Configs")) orelse return false;
        for (configs) |cfg| {
            const id = quest_vars.intField(cfg, "LevelPlayId", 0);
            const enable = quest_vars.boolField(cfg, "Enable", true);
            var key_buf: [64]u8 = undefined;
            if (std.fmt.bufPrint(&key_buf, "levelplay_enabled:{d}", .{id})) |key| {
                setActionState(ctx, key, if (enable) 1 else 0);
            } else |_| {}
        }
        return false;
    }
    if (streq(name, "TeleportDungeon")) {
        if (ctx.side) return false;
        const dungeon_id = std.math.cast(i32, quest_vars.intField(params, "DungeonId", 0)) orelse 0;
        if (dungeon_id <= 0) return false;
        // Challenge entry must record the origin and run ID through InstTeleportRequest.
        if (planQuest(ctx, ctx.qc.info.current)) |quest| {
            if (currentStep(quest, ctx.qc.step_index)) |step| {
                if (step.dungeon_id == dungeon_id and streq(step.cond_type, "FinishDungeon")) {
                    if (ctx.assets.tables.instance_dungeon.getDataById(dungeon_id)) |inst| {
                        if (inst.InstType == 2) return false;
                    }
                }
            }
        }
        return switchToDungeon(ctx, dungeon_id) catch false;
    }
    if (streq(name, "ExitDungeon")) {
        if (ctx.side) return false;
        var target: i32 = 8;
        if (ctx.dungeon_comp) |dungeon_comp| {
            if (dungeon_comp.info.origin_instance_id > 0) target = dungeon_comp.info.origin_instance_id;
        }
        return switchToDungeon(ctx, target) catch false;
    }
    if (streq(name, "AddBuffToPlayer") or streq(name, "RemoveBuffFromPlayer")) {
        const add = streq(name, "AddBuffToPlayer");
        for (jsonArrayField(params, "BuffIds")) |value| {
            const id = quest_vars.asInt(value) orelse continue;
            var key_buf: [64]u8 = undefined;
            if (std.fmt.bufPrint(&key_buf, "player_buff:{d}", .{id})) |key| {
                setActionState(ctx, key, if (add) 1 else 0);
            } else |_| {}
        }
        return false;
    }
    if (streq(name, "AddBuffToEntity") or streq(name, "RemoveBuffFromEntity")) {
        try entityBuffAction(ctx, params, streq(name, "AddBuffToEntity"), null);
        return false;
    }
    if (streq(name, "AddTrialCharacter") or streq(name, "RemoveTrialCharacter") or
        streq(name, "AddGuestCharacter") or streq(name, "RemoveGuestCharacter"))
    {
        const add = streq(name, "AddTrialCharacter") or streq(name, "AddGuestCharacter");
        const id = quest_vars.intField(params, "CharacterId", quest_vars.intField(params, "GuestCharacterId", 0));
        if (id > 0) {
            var key_buf: [64]u8 = undefined;
            const prefix: []const u8 = if (std.mem.indexOf(u8, name, "Guest") != null) "guest" else "trial";
            if (std.fmt.bufPrint(&key_buf, "{s}:{d}", .{ prefix, id })) |key| {
                setActionState(ctx, key, if (add) 1 else 0);
            } else |_| {}
        }
        return false;
    }
    if (streq(name, "EnableSystem")) {
        const enable = quest_vars.boolField(params, "IsEnable", true);
        const system_type = quest_vars.field(params, "SystemType");
        if (quest_vars.asInt(system_type)) |id| {
            var key_buf: [64]u8 = undefined;
            if (std.fmt.bufPrint(&key_buf, "system:{d}", .{id})) |key| setActionState(ctx, key, if (enable) 1 else 0) else |_| {}
        } else if (quest_vars.asString(system_type)) |text| {
            const key = try std.fmt.allocPrint(ctx.alloc.arena, "system:{s}", .{text});
            setActionState(ctx, key, if (enable) 1 else 0);
        }
        return false;
    }
    if (streq(name, "EnableFunction")) {
        const enable = quest_vars.boolField(params, "Enable", true);
        if (quest_vars.stringField(params, "Type")) |text| {
            const key = try std.fmt.allocPrint(ctx.alloc.arena, "function:{s}", .{text});
            setActionState(ctx, key, if (enable) 1 else 0);
        }
        return false;
    }
    if (streq(name, "UnlockSystemItem")) {
        const option = quest_vars.field(params, "SystemOption");
        const kind = quest_vars.stringField(option, "Type") orelse "Unknown";
        const inner = quest_vars.field(option, "UnlockOption");
        const inner_kind = quest_vars.stringField(inner, "Type") orelse "Unknown";
        const id = quest_vars.intField(inner, "Id", 0);
        const key = try std.fmt.allocPrint(ctx.alloc.arena, "system_item:{s}:{s}:{d}", .{ kind, inner_kind, id });
        setActionState(ctx, key, 1);
        return false;
    }
    if (streq(name, "UnlockTeleportTrigger")) {
        const teleport_id = quest_vars.intField(params, "TeleportId", 0);
        if (teleport_id > 0) {
            var key_buf: [64]u8 = undefined;
            if (std.fmt.bufPrint(&key_buf, "teleport_trigger:{d}", .{teleport_id})) |key| {
                setActionState(ctx, key, 1);
            } else |_| {}
            _ = teleport_unlock.unlock(
                ctx.fs,
                ctx.conn,
                ctx.io,
                ctx.alloc,
                ctx.assets,
                ctx.qc.player_id,
                @constCast(ctx.basic_comp),
                ctx.inventory_comp,
                @intCast(teleport_id),
            ) catch |err| blk: {
                log.warn("failed to unlock teleport {d} from quest action: {t}", .{ teleport_id, err });
                break :blk false;
            };
        }
        return false;
    }
    if (streq(name, "SetTimeLockState")) {
        if (quest_vars.stringField(params, "LockState")) |state| {
            setActionString(ctx, "time_lock_state", state);
        }
        return false;
    }
    if (streq(name, "SetTime")) {
        setActionState(ctx, "time_hour", quest_vars.intField(params, "Hour", 0));
        setActionState(ctx, "time_min", quest_vars.intField(params, "Min", 0));
        setActionState(ctx, "time_show_ui", if (quest_vars.boolField(params, "ShowUi", false)) 1 else 0);
        return false;
    }
    if (streq(name, "SetAreaTimeState")) {
        const config = quest_vars.field(params, "SetAreaTimeConfig");
        const kind = quest_vars.intField(config, "Type", 0);
        const lock = quest_vars.field(config, "LockTime");
        const encoded = quest_vars.intField(lock, "Hour", 0) * 100 + quest_vars.intField(lock, "Minutes", 0);
        for (jsonArrayField(config, "AreaIds")) |value| {
            const area_id = quest_vars.asInt(value) orelse continue;
            var key_buf: [64]u8 = undefined;
            if (std.fmt.bufPrint(&key_buf, "area_time:{d}", .{area_id})) |key| setActionState(ctx, key, encoded) else |_| {}
            if (std.fmt.bufPrint(&key_buf, "area_time_type:{d}", .{area_id})) |key| setActionState(ctx, key, kind) else |_| {}
        }
        return false;
    }
    if (streq(name, "SetWeather")) {
        setActionState(ctx, "weather_id", quest_vars.intField(params, "WeatherId", 0));
        return false;
    }
    if (streq(name, "AddFlowInteractOption")) {
        const entity_id = quest_vars.intField(params, "EntityId", 0);
        const option = quest_vars.field(params, "Option");
        const guid = quest_vars.stringField(option, "Guid") orelse "";
        const key = try std.fmt.allocPrint(ctx.alloc.arena, "flow_option:{d}:{s}", .{ entity_id, guid });
        setActionState(ctx, key, 1);
        return false;
    }
    if (streq(name, "RemoveFlowInteractOption")) {
        const entity_id = quest_vars.intField(params, "EntityId", 0);
        const flow = quest_vars.field(params, "Flow");
        const ns = quest_vars.stringField(flow, "FlowListName") orelse "";
        const flow_id = quest_vars.intField(flow, "FlowId", 0);
        const key = try std.fmt.allocPrint(ctx.alloc.arena, "flow_option_removed:{d}:{s}:{d}", .{ entity_id, ns, flow_id });
        setActionState(ctx, key, 1);
        return false;
    }
    if (streq(name, "ChangeEntityCamp")) {
        const entity_id = quest_vars.intField(params, "TargetEntity", 0);
        const camp = std.math.cast(i32, quest_vars.intField(params, "Camp", 0)) orelse 0;
        {
            const slice = ctx.scene.entities.slice();
            if (std.math.cast(i32, entity_id)) |wanted| {
                const configs = slice.items(.config);
                for (configs) |*cfg| {
                    if (cfg.config_id == wanted) {
                        cfg.camp = camp;
                        break;
                    }
                }
            }
        }
        return false;
    }
    if (streq(name, "SetEntityPos")) {
        const entity_id = quest_vars.intField(params, "EntityId", 0);
        const pos = quest_vars.field(params, "Pos");
        const x = quest_vars.asFloat(quest_vars.field(pos, "X")) orelse return false;
        const y = quest_vars.asFloat(quest_vars.field(pos, "Y")) orelse return false;
        const z = quest_vars.asFloat(quest_vars.field(pos, "Z")) orelse 0;
        if (entityIndexForAction(ctx, entity_id)) |index| {
            const slice = ctx.scene.entities.slice();
            const positions = slice.items(.position);
            if (positions[index]) |*position| {
                position.location = .{ x, y, z };
            }
        }
        return false;
    }
    if (streq(name, "SetAreaState")) {
        const area_id = quest_vars.intField(params, "AreaId", 0);
        const state = quest_vars.intField(params, "State", 0);
        var key_buf: [64]u8 = undefined;
        if (std.fmt.bufPrint(&key_buf, "area_state:{d}", .{area_id})) |key| setActionState(ctx, key, state) else |_| {}
        return false;
    }
    if (streq(name, "SwitchDataLayers")) {
        for (jsonArrayField(params, "LoadDataLayers")) |value| {
            const id = quest_vars.asInt(value) orelse continue;
            var key_buf: [64]u8 = undefined;
            if (std.fmt.bufPrint(&key_buf, "data_layer:{d}", .{id})) |key| setActionState(ctx, key, 1) else |_| {}
        }
        for (jsonArrayField(params, "UnloadDataLayers")) |value| {
            const id = quest_vars.asInt(value) orelse continue;
            var key_buf: [64]u8 = undefined;
            if (std.fmt.bufPrint(&key_buf, "data_layer:{d}", .{id})) |key| setActionState(ctx, key, 0) else |_| {}
        }
        return false;
    }
    if (streq(name, "ChangeLiftTarget")) {
        const entity_id = quest_vars.intField(params, "EntityId", 0);
        const location = quest_vars.intField(params, "Location", 0);
        var key_buf: [64]u8 = undefined;
        if (std.fmt.bufPrint(&key_buf, "lift:{d}", .{entity_id})) |key| setActionState(ctx, key, location) else |_| {}
        return false;
    }
    if (streq(name, "SendNpcMail")) {
        const mail_id = quest_vars.intField(params, "MailId", 0);
        var key_buf: [64]u8 = undefined;
        if (std.fmt.bufPrint(&key_buf, "mail:{d}", .{mail_id})) |key| setActionState(ctx, key, 1) else |_| {}
        return false;
    }
    // PlayFlow / Wait / camera / audio / UI / bubble / guide actions are either
    // driven by the step flow pipeline or client-only presentation.
    return false;
}

fn entityIndexForAction(ctx: Ctx, entity_id: i64) ?usize {
    const scene = ctx.scene;
    const slice = scene.entities.slice();
    const configs = slice.items(.config);
    const ids = slice.items(.entity_id);
    const wanted = std.math.cast(i32, entity_id);
    for (configs, 0..) |cfg, i| {
        if (ids[i].net_id == entity_id) return i;
        if (wanted) |value| {
            if (cfg.config_id == value) return i;
        }
    }
    return null;
}

pub fn submitNode(ctx: Ctx, tree_inc: i64, node_id: i32) !SubmitOutcome {
    const qid = std.math.cast(i32, tree_inc) orelse return .not_found;
    const quest = planQuest(ctx, qid) orelse return .not_found;
    var node_exists = false;
    for (quest.steps) |step| {
        if (step.node == node_id) {
            node_exists = true;
            break;
        }
    }
    if (!node_exists) return .not_found;
    if (ctx.qc.info.hasNodeHistory(qid, node_id)) return .already_done;
    if (ctx.qc.info.current != qid or !ctx.qc.active) return .not_active;
    const step = currentStep(quest, ctx.qc.step_index) orelse return .not_active;
    if (step.node != node_id) return .not_active;
    if (!ctx.side and (streq(step.cond_type, "UseSkill") or streq(step.cond_type, "ScheduleTime"))) return .precondition_failed;
    if (questOptions(step).len > 0 or questDevice(ctx, step) != null) return .precondition_failed;
    if (qid == 139000030 and (node_id == 58 or node_id == 70)) return .precondition_failed;
    if (questLift(qid, node_id) != null) return .precondition_failed;
    if (qid == 139000026 and node_id == 176) return .precondition_failed;
    if (streq(step.cond_type, "FinishDungeon") or streq(step.cond_type, "EnterDungeon")) return .precondition_failed;
    if (ctx.side and step.scene_id != 0) {
        if (!sideScene(quest, ctx.qc.step_index, ctx.scene.instance_id)) return .not_active;
        if (step.arrival_id != 0 or streq(step.cond_type, "FinishDungeon") or
            streq(step.cond_type, "CheckLevelPlay") or streq(step.kind, "kill") or
            streq(step.kind, "area") or streq(step.kind, "interact")) return .precondition_failed;
    }
    if (ctx.qc.step_completed) return .already_done;
    if (ctx.qc.waiting_flow or ctx.qc.finish_flow_pending) return .precondition_failed;
    if (streq(step.cond_type, "PlayFlow")) return .precondition_failed;
    try completeStep(ctx, quest, step);
    return .success;
}

pub fn findNodeInQuest(assets: *const Assets, quest_id: i32, node_id: i32) bool {
    const quest = assets.story.get(quest_id) orelse return false;
    for (quest.steps) |step| {
        if (step.node == node_id) return true;
    }
    return false;
}

// 18051: give up a QuestFailed node. The client has already decided (it only
// sends this for a failed node whose tree allows giving up), so the server
// must not answer "not a failed node" unconditionally: the failure lives in
// client memory only, and a restart would otherwise make the button dead.
// Restart the same step instead of completing it: the step is NOT written to
// node history, so its condition can still be met on the retried attempt. The
// per-step action marks stay, so entering the step again cannot pay twice.
pub fn giveUpFailedNode(ctx: Ctx, quest_id: i32, node_id: i32) !SubmitOutcome {
    const quest = planQuest(ctx, quest_id) orelse return .not_found;
    const step = currentStep(quest, ctx.qc.info.step) orelse return .not_active;
    if (step.node != node_id) {
        if (ctx.qc.info.hasNodeHistory(quest_id, node_id)) return .already_done;
        return .not_active;
    }
    if (!ctx.qc.active) return .not_active;
    // A finish cutscene already running would otherwise be replayed on top of
    // itself; the client retries once it reports the end.
    if (ctx.qc.waiting_flow or ctx.qc.finish_flow_pending) return .precondition_failed;
    log.info("quest {d} step {d} node {d} given up, restarting the step", .{
        quest_id, ctx.qc.info.step + 1, node_id,
    });
    ctx.qc.step_completed = false;
    ctx.qc.pending_complete = false;
    ctx.qc.failed_node = 0;
    try enterStep(ctx, quest);
    return .success;
}

pub fn currentQuestId(ctx: Ctx) i32 {
    return ctx.qc.info.current;
}

pub fn resetProgress(ctx: Ctx) !void {
    ctx.qc.info.clearFinished(ctx.alloc.gpa);
    ctx.qc.info.clearRewarded(ctx.alloc.gpa);
    ctx.qc.info.current = 0;
    ctx.qc.info.step = 0;
    ctx.qc.active = false;
    ctx.qc.step_index = 0;
    ctx.qc.last_scene_instance = -1;
    ctx.qc.resetStepRuntime(ctx.alloc.gpa);
    saveInfo(ctx);
}

pub fn jumpTo(ctx: Ctx, quest_id: i32) !bool {
    const quest = planQuest(ctx, quest_id) orelse return false;
    if (ctx.qc.info.current != 0 and ctx.qc.info.current != quest.id) {
        pushBehaviorTreeDelete(ctx, ctx.qc.info.current) catch {};
    }
    ctx.qc.info.current = quest.id;
    ctx.qc.info.step = 0;
    ctx.qc.active = false;
    ctx.qc.step_index = 0;
    ctx.qc.last_scene_instance = -1;
    ctx.qc.resetStepRuntime(ctx.alloc.gpa);
    saveInfo(ctx);
    try pushQuestList(ctx);
    return true;
}

pub fn skipQuest(ctx: Ctx) !void {
    const quest_id = ctx.qc.info.current;
    if (quest_id == 0) return;
    const quest = planQuest(ctx, quest_id) orelse return;
    try ctx.qc.info.addFinished(ctx.alloc.gpa, quest.id);
    try ctx.qc.info.addRewarded(ctx.alloc.gpa, quest.id);
    pushBehaviorTreeDelete(ctx, quest.id) catch {};
    const next = nextPlanQuest(ctx, quest.id);
    if (next) |nq| {
        ctx.qc.info.current = nq.id;
        ctx.qc.info.step = nq.first_step;
    } else {
        ctx.qc.info.current = 0;
        ctx.qc.info.step = 0;
    }
    ctx.qc.active = false;
    ctx.qc.step_index = 0;
    ctx.qc.last_scene_instance = -1;
    saveInfo(ctx);
    try pushQuestList(ctx);
}

