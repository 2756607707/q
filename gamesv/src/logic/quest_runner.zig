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
const PlayerMailComponent = @import("component/player/PlayerMailComponent.zig");
const PlayerPhoneComponent = @import("component/player/PlayerPhoneComponent.zig");
const MailInfo = @import("../fs/MailInfo.zig");
const PhoneInfo = @import("../fs/PhoneInfo.zig");
const comp_util = @import("component/comp_util.zig");
const file_util = @import("../fs/file_util.zig");
const QuestInfo = @import("../fs/QuestInfo.zig");
const DungeonInfo = @import("../fs/DungeonInfo.zig");
const InventoryInfo = @import("../fs/InventoryInfo.zig");
const quest_spawn = @import("helpers/quest_spawn.zig");
const quest_flow = @import("helpers/quest_flow.zig");
const quest_vars = @import("helpers/quest_vars.zig");
const quest_conditions = @import("helpers/quest_conditions.zig");
const foundation_core = @import("helpers/foundation_core.zig");
const gameplay_tags = @import("helpers/gameplay_tags.zig");
const reward = @import("helpers/reward.zig");
const teleport_unlock = @import("helpers/teleport_unlock.zig");
const achievement = @import("helpers/achievement.zig");
const daily_progress = @import("helpers/daily_progress.zig");
const AchievementInfo = @import("../fs/AchievementInfo.zig");
const BuildingInfo = @import("../fs/BuildingInfo.zig");
const moon_building = @import("helpers/moon_building.zig");
const moon_chasing = @import("helpers/moon_chasing.zig");

const FileSystem = common.FileSystem;
const log = std.log.scoped(.quest);
const route_log = std.log.scoped(.route_trace);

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
    mail_comp: ?*PlayerMailComponent = null,
    phone_comp: ?*PlayerPhoneComponent = null,
    echo_comp: ?*const @import("component/player/PlayerEchoComponent.zig") = null,
    // Area percent / exploration progress for ExploreProgressCompleted and the
    // Check( Mul)ExploreProgress gates.
    map_comp: ?*const @import("component/player/PlayerMapComponent.zig") = null,
    // Side quests run through the same state machine on a second component.
    // Only an explicit route transition may move the player.
    side: bool = false,
    sibling: ?*PlayerQuestComponent = null,
    // The full side component (sibling points at its inner `quest`); MoonChasing
    // team ownership needs both halves at once.
    side_quest_comp: ?*const @import("component/player/PlayerSideQuestComponent.zig") = null,
    // LevelPlay / QuestNode tree whose nodes are being evaluated; 0 when the
    // work belongs to the story step machine itself.
    tree_id: i64 = 0,

    pub fn withTree(ctx: Ctx, tree_id: i64) Ctx {
        var copy = ctx;
        copy.tree_id = tree_id;
        return copy;
    }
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
    comp.plot_cue = null;
    comp.plot_faded = false;
    comp.jump_fade_ms = 0;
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

fn saveMapTimeAnchor(fs: *FileSystem, alloc: mem.Alloc, comp: *PlayerQuestComponent) void {
    const anchor_path = std.fmt.allocPrint(alloc.arena, "player/{}/{s}_map_time", .{ comp.player_id, comp.data_path }) catch return;
    comp_util.saveStruct(fs, .{
        .min = comp.map_time_anchor_min,
        .days = comp.map_time_anchor_days,
    }, anchor_path, alloc.arena) catch {};
}

fn restoredGameMinutes(ctx: Ctx) i64 {
    const Anchor = struct { min: i64 = 0, days: i64 = 0 };
    const row = ctx.assets.tables.time_of_day.getDataById(1) orelse return 0;
    const anchor = file_util.loadZon(Anchor, ctx.alloc.gpa, ctx.alloc.arena, ctx.fs, "player/{}/{s}_map_time", .{ ctx.qc.player_id, ctx.qc.data_path }) catch null;
    if (anchor) |a| {
        ctx.qc.map_time_anchor_min = a.min;
        ctx.qc.map_time_anchor_days = a.days;
        const since = (std.Io.Clock.awake).now(ctx.io).toMilliseconds() - a.min;
        const elapsed = if (since > 0) since else 0;
        return a.days * 1440 +
            @divTrunc(elapsed * @as(i64, row.Rate), 60_000 * 10_000);
    }
    const now_min: i64 = @divTrunc((std.Io.Clock.awake).now(ctx.io).toMilliseconds(), 60_000);
    ctx.qc.map_time_anchor_min = now_min;
    ctx.qc.map_time_anchor_days = 0;
    saveQuestInfo(ctx.fs, ctx.alloc, ctx.qc) catch {};
    return 0;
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

// DungeonId 8 is the generic presentation stage used by cutscene-only flows
// attached to quests that play on another map. Only an explicit step scene
// (from a DungeonId=8 ancestor) or a quest actually based on 8 stays there.
fn gameplayFlowScene(ctx: Ctx, ref: StoryPlan.FlowRef) ?i32 {
    const dungeon = flowDungeonOf(ctx, ref) orelse return null;
    return if (dungeon == 8) null else dungeon;
}

fn collectEntityMaps(ctx: Ctx, entity_id: i64, set: *MapIdSet) void {
    const maps = ctx.assets.lec_maps_by_entity.get(entity_id) orelse return;
    for (maps) |map_id| set.add(map_id);
}

// Where a step is expected to run, derived from its data: enter flows first,
// then the map variants of its interact targets, then a flow step's dungeon.
fn stepEntrySceneFor(ctx: Ctx, step: *const StoryPlan.Step, prev: i32) i32 {
    if (!ctx.side and step.scene_id > 0) return step.scene_id;
    if (questDevice(ctx, step)) |device| return device.map;
    if (step.enter_flows.len > 0) {
        if (gameplayFlowScene(ctx, step.enter_flows[0])) |dungeon| return dungeon;
    }

    if (std.mem.eql(u8, step.kind, "interact") and step.interact.len > 0) {
        var maps: MapIdSet = .{};
        for (step.interact) |entity_id| collectEntityMaps(ctx, entity_id, &maps);
        if (maps.len > 0) {
            if (maps.contains(prev)) return prev;
            if (maps.len == 1) return maps.ids[0];
            if (step.flows.len > 0) {
                if (gameplayFlowScene(ctx, step.flows[0])) |dungeon| {
                    if (maps.contains(dungeon)) return dungeon;
                }
            }
            if (step.finish_flows.len > 0) {
                for (step.finish_flows) |ref| {
                    if (gameplayFlowScene(ctx, ref)) |dungeon| {
                        if (maps.contains(dungeon)) return dungeon;
                    }
                }
            }
        }
    }

    if (std.mem.eql(u8, step.kind, "flow") and step.flows.len > 0) {
        if (gameplayFlowScene(ctx, step.flows[0])) |dungeon| return dungeon;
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
            if (gameplayFlowScene(ctx, step.flows[0])) |dungeon| scene = dungeon;
        }
    } else {
        if (step.enter_flows.len > 0) {
            if (gameplayFlowScene(ctx, step.enter_flows[0])) |dungeon| scene = dungeon;
        }
        if (step.flows.len > 0) {
            if (gameplayFlowScene(ctx, step.flows[0])) |dungeon| scene = dungeon;
        }
    }
    if (!ctx.side) {
        for (questOptions(step)) |option| {
            for (optionActions(option)) |action| {
                const name = actionName(action) orelse continue;
                if (streq(name, "TeleportDungeon")) {
                    const id = std.math.cast(i32, quest_vars.intField(actionParams(action), "DungeonId", 0)) orelse continue;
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
        if (gameplayFlowScene(ctx, ref)) |dungeon| scene = dungeon;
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

// A ChangeElementalBoxState {Type:"TargetBoxId"} names an ElementalBoxDefine
// id, not an entity. The current holder is either a live 底座 whose own
// elemental_box_id matches, or the authored base whose InitialActiveElementalBoxId
// names it (that is how those boxes are seeded at spawn).
pub fn boxHolderConfigId(assets: *const Assets, scene: *const Scene, box_id: i64) i64 {
    const wanted = std.math.cast(i32, box_id) orelse return 0;
    if (wanted <= 0) return 0;
    const slice = scene.entities.slice();
    const foundations = slice.items(.elemental_foundation);
    const configs = slice.items(.config);
    for (foundations, 0..) |foundation, i| {
        if (foundation) |comp| {
            if (comp.elemental_box_id == wanted) return configs[i].config_id;
        }
    }
    const map_id = quest_spawn.resolveMapId(assets, scene.instance_id);
    var it = assets.lec_by_map_entity.iterator();
    while (it.next()) |entry| {
        if (entry.key_ptr.*.map_id != map_id) continue;
        const row = assets.tables.level_entity_config.items[entry.value_ptr.*];
        const foundation = row.ComponentsData.ElementalBoxFoundationComponent orelse continue;
        if (foundation.InitialActiveElementalBoxId == wanted) return row.EntityId;
    }
    return 0;
}

fn ensureSpawned(ctx: Ctx, entity_id: i64) !void {
    try ensureSpawnedAt(ctx, entity_id, null);
}

fn ensureSpawnedAt(ctx: Ctx, entity_id: i64, spawn_pos: ?[3]f32) !void {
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

    const spawned = try quest_spawn.spawnQuestEntityAt(
        ctx.scene,
        ctx.fs,
        ctx.assets,
        ctx.conn,
        ctx.basic_comp,
        ctx.alloc,
        ctx.io,
        entity_id,
        spawn_pos,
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
// MoonChasing edit-team unlock. 4.0's protocol has no Act20217/Act23338 pair
// and the baseline never implemented the activity: the owned-team set can only
// be served once that activity returns. The snapshot below therefore reports
// "unavailable" and the push stays a no-op instead of inventing a message.
fn moonChasingTeamSnapshot(ctx: Ctx) ?std.ArrayList(i32) {
    const side = ctx.side_quest_comp orelse return null;
    const building = moon_building.readInfo(ctx.alloc.arena, ctx.fs, ctx.qc.player_id);
    return moon_chasing.collectOwnedIds(
        ctx.alloc.arena,
        ctx.assets,
        ctx.basic_comp,
        ctx.qc,
        side,
        if (building) |b| &b else null,
    ) catch null;
}

/// Pushes the delta between `before_opt` and now. Passing the snapshot itself
/// means one call site reads "took a snapshot, then changed state, then pushed";
/// a null snapshot (see above) makes this a no-op.
fn pushMoonChasingTeamUnlocks(ctx: Ctx, before_opt: ?[]const i32) void {
    const before = before_opt orelse return;
    const side = ctx.side_quest_comp orelse return;
    const building = moon_building.readInfo(ctx.alloc.arena, ctx.fs, ctx.qc.player_id);
    // 4.0 has no Act23338. The unlock still has to reach the client: the
    // `TrackMoonConditionNotify{TrackMoonConditionType.TrackMoonRole}` push is
    // the activity's own "role conditions changed, re-read the role list"
    // signal - TrackMoonRolePropChangeNotify carries the trained values, and
    // the role-data reply (27096/25752) is the only place ownership is spelled
    // out. Role-training already sends both (handlers/track_moon.zig:454-459)
    // after a train, so reusing them here keeps one wire shape for "the role
    // set moved". Nothing is sent when no team just unlocked, so a quest that
    // touches no gated row stays silent.
    moon_chasing.pushUnlockedTeams(
        ctx.conn,
        ctx.alloc.gpa,
        ctx.io,
        ctx.assets,
        ctx.basic_comp,
        ctx.qc,
        side,
        if (building) |b| &b else null,
        null,
        before,
    );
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
    ctx.qc.jump_fade_ms = 0;
    const covered = ctx.qc.plot_faded;
    ctx.qc.plot_faded = false;
    ctx.qc.plot_cue = PlotCues.find(msg.FlowListName, msg.FlowId, msg.StateId);
    if (ctx.qc.plot_cue) |cue| {
        if (covered and cue.talk_black) try liftPlotFade(ctx, .{ .ns = cue.ns, .id = cue.id, .state = cue.state });
        for (cue.leave) |id| {
            if (!ctx.side or !entityUsedByMainline(ctx, id)) destroyEntity(ctx, id);
        }
        for (cue.enter) |id| try ensureSpawned(ctx, id);
        if (cue.hero) PlotParty.begin(ctx) catch |err| log.warn("plot lead unavailable: {t}", .{err});
    }
    try ctx.conn.push(ctx.alloc.gpa, ctx.io, msg);
    ctx.qc.sent_clip = .{ .ns = msg.FlowListName, .id = msg.FlowId, .state = msg.StateId };
}

// Retry only the wire clip once. Never replay rewards, actors or quest actions.
pub fn retryFailedClip(qc: *PlayerQuestComponent, conn: *Connection, fs: *FileSystem, alloc: mem.Alloc, io: std.Io) !void {
    const pending = if (qc.finish_flow_pending) &qc.finish_flow_inc else &qc.pending_flow_inc;
    pending.* = 0;
    const clip = qc.sent_clip orelse return;
    const inc = qc.allocFlowInc();
    try saveQuestInfo(fs, alloc, qc);
    try conn.push(alloc.gpa, io, pb.FlowStartNotify{
        .FlowIncId = inc,
        .FlowListName = clip.ns,
        .FlowId = clip.id,
        .StateId = clip.state,
    });
    pending.* = inc;
    qc.sent_clip = null;
}

fn finishStoryFlow(ctx: Ctx) !bool {
    ctx.qc.sent_clip = null;
    const cue = ctx.qc.plot_cue orelse return false;
    ctx.qc.plot_cue = null;
    ctx.qc.jump_fade_ms = 0;
    if (cue.close) try liftPlotFade(ctx, .{ .ns = cue.ns, .id = cue.id, .state = cue.state });
    if (cue.hero) try PlotParty.restore(ctx);
    for (cue.remove) |id| {
        if (!ctx.side or !entityUsedByMainline(ctx, id)) destroyEntity(ctx, id);
    }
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
    if (ctx.side and !sideScene(ctx, quest, ctx.qc.info.step)) return;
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
    if (ctx.side or anchor > 0 or DungeonRoutes.get(dungeon_id) != null) {
        // Re-entering a saved map must still land at the scripted destination.
        location = .{ @floatFromInt(instance.BornPosition[0]), @floatFromInt(instance.BornPosition[1]), @floatFromInt(instance.BornPosition[2]) };
        if (anchor > 0) {
            const map_id = quest_spawn.resolveMapId(ctx.assets, dungeon_id);
            for (ctx.assets.tables.level_entity_config.items) |cfg| {
                if (cfg.MapId != map_id or cfg.EntityId != anchor or cfg.Transform.len < 3) continue;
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
        if (ctx.assets.tables.time_of_day.getDataById(1) != null)
            ctx.qc.schedule_day = @divTrunc(restoredGameMinutes(ctx), 1440) + quest_vars.intField(step.condition, "Day", 0);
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

    if (ctx.side and !sideScene(ctx, quest, ctx.qc.step_index)) {
        ctx.qc.active = false;
        return;
    }
    // Arrival is the condition, not a second entry into the origin map.
    if (ctx.side and streq(step.cond_type, "EnterDungeon") and dungeonDestination(ctx, step)) {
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
    ensureStepCommunications(ctx, step);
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
                // 4.0 dropped ElevatorMoveNotify/ElevatorStateChangeRequest
                // (no such type in its proto; upstream handles no lift at
                // all), so the switch's floor rides the entity's
                // LiftComponentPb.Location and the ride itself is
                // client-local. Only the authored stopped-tag is still sent,
                // through the tag notify 4.0 keeps.
                if (findSceneEntityByConfig(ctx, lift.id)) |net| {
                    var change: pb.EntityCommonTagNotify = .{ .Id = net };
                    const tag = try @import("helpers/gameplay_tags.zig").idFromName(&ctx.assets.tables.gameplay_tag_remap, lift.state);
                    try change.Tags.append(ctx.alloc.arena, .{ .TagId = tag, .IsAdd = true });
                    try ctx.conn.push(ctx.alloc.gpa, ctx.io, change);
                }
            }
        }
        for (step.spawn) |entity_id| {
            try ensureSpawned(ctx, entity_id);
        }
        if (std.mem.eql(u8, step.kind, "kill")) {
            for (step.kill) |entity_id| {
                if (!ctx.qc.isKilled(entity_id)) try ensureSpawned(ctx, entity_id);
            }
            for (step.awake) |entity_id| {
                if (!ctx.qc.isKilled(entity_id)) try ensureSpawned(ctx, entity_id);
            }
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
    if (step.kill.len == 0 and step.awake.len == 0) return false;
    for (step.kill) |id| if (!ctx.qc.isKilled(id)) return false;
    for (step.awake) |id| if (!ctx.qc.isKilled(id)) return false;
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
    try moveStoryPlayer(ctx, .{ -105396, 75049, 6715 }, 55, in_plot);
    log.info("quest 139000025 node 159 positioned after boss, in plot={any}", .{in_plot});
}

fn moveStoryPlayer(ctx: Ctx, location: [3]f32, yaw: f32, in_plot: bool) !void {
    try ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.TeleportNotify{
        .MapId = ctx.scene.instance_id,
        .Pos = .{ .X = location[0], .Y = location[1], .Z = location[2] },
        .Rot = .{ .Yaw = yaw },
        .Reason = .Action,
        .DisableAutoFade = in_plot,
    });
    for (ctx.scene.instance.players) |*player| {
        if (player.id != ctx.qc.player_id) continue;
        player.location = location;
        player.rotation = .{ 0, 0, yaw };
    }
    const slice = ctx.scene.entities.slice();
    for (slice.items(.direct_control), slice.items(.position)) |controlled, *position| {
        if (controlled == null) continue;
        if (position.*) |*pos| {
            pos.location = location;
            pos.rotation = .{ 0, 0, yaw };
        }
    }
}

fn liftPlotFade(ctx: Ctx, flow: StoryPlan.FlowRef) !void {
    // 4.0 has no server-side fade lift: the client owns its cover and only
    // raises/lowers it locally from the sequence's own FadeOutScreen nodes. The
    // flag still records that the story thinks a cover is up, so the cue logic
    // stays on one path; the actual lift happens on the client.
    ctx.qc.plot_faded = false;
    log.info("plot fade cleared after {s}_{d} state {d}", .{ flow.ns, flow.id, flow.state });
}

// Only a configured FadeOutScreen between this segment and the next
// permits closing a sequence-owned fade. Adjacent sequences can share it.
fn endsFade(step: *const StoryPlan.Step, index: i32) bool {
    var segment: i32 = -1;
    for (step.finish_actions) |action| {
        const name = actionName(action) orelse continue;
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

fn dungeonDestination(ctx: Ctx, step: *const StoryPlan.Step) bool {
    const scene_id = ctx.scene.instance_id;
    if (scene_id <= 0) return false;
    if (streq(step.cond_type, "FinishDungeon")) return physicalDungeon(step.dungeon_id, scene_id) == scene_id;
    if (!streq(step.cond_type, "EnterDungeon")) return false;
    if (step.arrival_id > 0) return step.arrival_id == scene_id;
    const inst = ctx.assets.tables.instance_dungeon.getDataById(scene_id) orelse return false;
    return step.dungeon_subtype > 0 and step.dungeon_subtype == inst.InstSubType;
}

fn sideScene(ctx: Ctx, quest: *const StoryPlan.Quest, index: i32) bool {
    const scene_id = ctx.scene.instance_id;
    const step = currentStep(quest, index) orelse return quest.dungeon == scene_id;
    if (dungeonDestination(ctx, step)) return true;
    if (step.scene_id == 0) return quest.dungeon == scene_id;
    return step.scene_id == scene_id or (step.arrival_id > 0 and step.arrival_id == scene_id);
}

fn sideVisit(ctx: Ctx) bool {
    const side = ctx.sibling orelse return false;
    const quest = planQuest(ctx, side.info.current) orelse return false;
    const step = currentStep(quest, side.info.step) orelse return false;
    if (!quest.side or side.info.hasFinished(quest.id)) return false;
    if (step.scene_id == 0) return dungeonDestination(ctx, step);
    return sideScene(ctx, quest, side.info.step);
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
        ctx.scene.instance_id == physicalDungeon(step.dungeon_id, ctx.scene.instance_id) and step.scene_id != step.dungeon_id;
}

// 4.0 has no InstTeleportRequest/Notify pair: its own teleport handler switches
// an inter-map transfer through LeaveSceneNotify + an initial_scene_join event,
// and the client finishes the move with TeleportFinishRequest. Quest steps
// reuse that path so a story instance entry works without the 3.8 messages.
fn pushInstTeleportNotify(ctx: Ctx, dungeon: *PlayerDungeonComponent, instance_id: i32) !void {
    dungeon.pending_teleport_instance_id = instance_id;
    dungeon.teleport_action_inc_id += 1;
    ctx.scene_comp.last_scene_info.instance_id = instance_id;
    try ctx.scene.saveLastScene(ctx.scene_comp, ctx.fs, ctx.alloc.gpa);
    try ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.LeaveSceneNotify{
        .PlayerId = ctx.qc.player_id,
        .SceneId = "",
        .TransitionOption = .{},
    });
    try ctx.events.enqueue(.initial_scene_join, .{ .location = null });
}

pub fn promptStoryDungeon(ctx: Ctx, dungeon: *PlayerDungeonComponent) !void {
    if (ctx.qc.scene_loading or !ctx.qc.active or ctx.qc.flowBusy() or siblingFlowPending(ctx) or dungeon.pending_teleport_instance_id != 0) return;
    const quest = planQuest(ctx, ctx.qc.info.current) orelse return;
    const step = currentStep(quest, ctx.qc.step_index) orelse return;
    if (!streq(step.cond_type, "EnterDungeon")) return;
    if (step.arrival_id <= 0 or step.arrival_id == ctx.scene.instance_id) return;
    const target = ctx.assets.tables.instance_dungeon.getDataById(step.arrival_id) orelse return;
    try pushInstTeleportNotify(ctx, dungeon, target.Id);
}

pub fn promptSideDungeon(ctx: Ctx, dungeon: *PlayerDungeonComponent) !void {
    if (ctx.qc.scene_loading or !ctx.qc.active or ctx.qc.flowBusy() or siblingFlowPending(ctx) or dungeon.pending_teleport_instance_id != 0) return;
    const quest = planQuest(ctx, ctx.qc.info.current) orelse return;
    const step = currentStep(quest, ctx.qc.step_index) orelse return;
    if (step.scene_id == 0 or step.scene_id != ctx.scene.instance_id) return;
    if (!streq(step.cond_type, "EnterDungeon")) return;
    const target = step.arrival_id;
    if (target <= 0 or target == ctx.scene.instance_id or ctx.assets.tables.instance_dungeon.getDataById(target) == null) return;
    try pushInstTeleportNotify(ctx, dungeon, target);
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
            if (!sideScene(ctx, quest.?, ctx.qc.info.step)) {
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
    // A reconnect keeps a carried core in QuestInfo; the client only learns it
    // from this push, so resend it after the scene finishes loading.
    if (ctx.qc.info.held_elemental_box_id != 0) {
        ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.PlayerHandFoundationCoreChangeNotify{
            .FromFoundationEntityId = ctx.qc.info.held_elemental_source_id,
            .FoundationCoreInfo = .{
                .SourceEntityId = ctx.qc.info.held_elemental_source_id,
                .ElementalBoxId = ctx.qc.info.held_elemental_box_id,
                .ElementalType = ctx.qc.info.held_elemental_type,
                .State = ctx.qc.info.held_elemental_state,
                .Priority = ctx.qc.info.held_elemental_priority,
            },
        }) catch |err| {
            log.warn("held elemental core resend failed: {t}", .{err});
        };
    }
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
                target_scene = gameplayFlowScene(ctx, step.flows[0]) orelse target_scene;
            } else {
                const prev_scene = stepEntryScene(ctx, active_quest, ctx.qc.step_index);
                target_scene = stepEntrySceneFor(ctx, step, prev_scene);
            }
            if (ctx.qc.info.step_action == step_action_completed and ctx.qc.info.finish_flow_index >= 0 and
                ctx.qc.info.finish_flow_index < step.finish_flows.len)
                target_scene = gameplayFlowScene(ctx, step.finish_flows[@intCast(ctx.qc.info.finish_flow_index)]) orelse target_scene;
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

fn releasePendingCover(ctx: Ctx, now: i64) !void {
    // A last-line camera fade can remain over a dialogue choice. Only lift
    // that layer, never finish a flow or advance an objective on a timer.
    if (ctx.qc.jump_fade_ms != 0 and now >= ctx.qc.jump_fade_ms and !ctx.qc.scene_loading) {
        ctx.qc.jump_fade_ms = 0;
        if (ctx.qc.plot_cue) |cue| {
            if (ctx.qc.waiting_flow or ctx.qc.finish_flow_pending)
                try liftPlotFade(ctx, .{ .ns = cue.ns, .id = cue.id, .state = cue.state });
        }
    }
}

const DungeonRoutes = @import("../data/DungeonRoutes.zig");

pub const ReviveResult = struct {
    revived: usize,
    role_infos: std.ArrayList(pb.ReviveRoleInformation) = .empty,
    messages: std.ArrayList(pb.CombatReceiveData) = .empty,
};

/// Restores every dead role of the current formation to full life, persists
/// each entity's attributes in one batch and returns the combat messages plus
/// the revive role infos the client expects on `PlayerReviveNotify`.
pub fn healPartyToFull(ctx: Ctx, dc: *PlayerDungeonComponent) !?ReviveResult {
    const scene = ctx.scene;
    const inst = ctx.assets.tables.instance_dungeon.getDataById(scene.instance_id) orelse return null;
    const formation = std.math.cast(usize, scene.formation_info.cur_formation) orelse return null;
    if (formation >= scene.formation_info.formations.len) return null;
    const life = @intFromEnum(pb.EAttributeType.Life);
    const max = @intFromEnum(pb.EAttributeType.LifeMax);
    const arena = ctx.alloc.arena;
    var result: ReviveResult = .{ .revived = 0 };
    var saves: std.ArrayList(FileSystem.Save) = .empty;
    var changes: std.ArrayList(pb.EAttributeType) = .empty;
    try changes.append(arena, .Life);
    for (scene.formation_info.formations[formation].roles) |slot| {
        const role = slot orelse continue;
        const index = scene.net_id_map.get(role.entity_id) orelse continue;
        const attr_opt = scene.entities.items(.attribute)[index] orelse continue;
        if (attr_opt.attributes[max].current <= 0) continue;
        var attr = attr_opt;
        attr.attributes[life].current = attr.attributes[max].current;
        try saves.append(arena, .{
            .path = try std.fmt.allocPrint(arena, "player/{d}/scene/{d}/entity/{d}/attribute", .{ dc.player_id, inst.Id, role.entity_id }),
            .content = try file_util.serializeZon(arena, attr),
        });
        try result.messages.append(arena, .{ .Message = .{ .CombatNotifyData = .{
            .CombatCommon = .{ .EntityId = role.entity_id },
            .Message = .{ .EntityLivingStatusNotify = .{ .Id = role.entity_id, .LivingStatus = .Alive } },
        } } });
        try @import("helpers/attributes.zig").generate_attr_messages(&result.messages, role.entity_id, &attr, &changes, ctx.alloc, ctx.io);
        try result.role_infos.append(arena, .{
            .EntityId = role.entity_id,
            .CurHpAttribute = @import("helpers/attributes.zig").gameplayAttributeData(.Life, attr.attributes[life]),
        });
        result.revived += 1;
    }
    if (result.revived == 0) return null;
    try ctx.fs.writeRewards(saves.items);
    for (scene.formation_info.formations[formation].roles) |slot| {
        const role = slot orelse continue;
        if (scene.net_id_map.get(role.entity_id)) |index| {
            if (scene.entities.items(.attribute)[index]) |*attr| {
                attr.attributes[life].current = attr.attributes[max].current;
            }
            _ = scene.dead_entities.remove(role.entity_id);
        }
    }
    scene.forceBattleState(false);
    return result;
}

// Revive 7 is unlimited, with no item cost or configured delay.
pub fn reviveWipedParty(ctx: Ctx, dc: *PlayerDungeonComponent) !bool {
    const scene = ctx.scene;
    const inst = ctx.assets.tables.instance_dungeon.getDataById(scene.instance_id) orelse return false;
    if (inst.ReviveId != 7 or inst.InstType != 2 or dc.info.current_instance_id != inst.Id or
        dc.info.run_id <= 0 or DungeonInfo.getCycle(dc.info.finish_runs, inst.Id) == dc.info.run_id) return false;
    const route = phaseRoute(inst.Id, dc) orelse return false;
    const formation = std.math.cast(usize, scene.formation_info.cur_formation) orelse return false;
    if (formation >= scene.formation_info.formations.len) return false;
    const life = @intFromEnum(pb.EAttributeType.Life);
    const max = @intFromEnum(pb.EAttributeType.LifeMax);
    var members: [3]i64 = undefined;
    var count: usize = 0;
    for (scene.formation_info.formations[formation].roles) |slot| {
        const role = slot orelse continue;
        const index = scene.net_id_map.get(role.entity_id) orelse return false;
        const attr = scene.entities.items(.attribute)[index] orelse return false;
        if (attr.attributes[life].current > 0 or attr.attributes[max].current <= 0) return false;
        members[count] = role.entity_id;
        count += 1;
    }
    if (count == 0) return false;
    const arena = ctx.alloc.arena;
    var saves: [4]FileSystem.Save = undefined;
    var messages: std.ArrayList(pb.CombatReceiveData) = .empty;
    var changes: std.ArrayList(pb.EAttributeType) = .empty;
    try changes.append(arena, .Life);
    for (members[0..count], 0..) |net, i| {
        const idx = scene.net_id_map.get(net).?;
        var attr = scene.entities.items(.attribute)[idx].?;
        attr.attributes[life].current = attr.attributes[max].current;
        saves[i] = .{
            .path = try std.fmt.allocPrint(arena, "player/{d}/scene/{d}/entity/{d}/attribute", .{ dc.player_id, inst.Id, net }),
            .content = try file_util.serializeZon(arena, attr),
        };
        try messages.append(arena, .{ .Message = .{ .CombatNotifyData = .{
            .CombatCommon = .{ .EntityId = net },
            .Message = .{ .EntityLivingStatusNotify = .{ .Id = net, .LivingStatus = .Alive } },
        } } });
        try @import("helpers/attributes.zig").generate_attr_messages(&messages, net, &attr, &changes, ctx.alloc, ctx.io);
    }
    var next = dc.info;
    next.run_id = try std.math.add(i64, next.run_id, 1);
    next.claimed_run_id = 0;
    saves[count] = .{
        .path = try std.fmt.allocPrint(arena, "player/{d}/{s}", .{ dc.player_id, DungeonInfo.data_path }),
        .content = try file_util.serializeZon(arena, next),
    };
    try ctx.fs.writeRewards(saves[0 .. count + 1]);
    const old_run = dc.info.run_id;
    dc.info = next;
    for (members[0..count]) |net| {
        const index = scene.net_id_map.get(net).?;
        const attr = &scene.entities.items(.attribute)[index].?;
        attr.attributes[life].current = attr.attributes[max].current;
        _ = scene.dead_entities.remove(net);
    }
    scene.forceBattleState(false);
    ctx.qc.route_instance = 0;
    ctx.qc.route_index = 0;
    ctx.qc.route_targets = @splat(0);
    ctx.qc.route_deadline = 0;
    if (ctx.qc.route_flow) {
        ctx.qc.route_flow = false;
        ctx.qc.pending_flow_inc = 0;
        ctx.qc.waiting_flow = false;
        ctx.qc.sent_clip = null;
        _ = try finishStoryFlow(ctx);
    }
    for (route.gates) |gate| switch (gate) {
        .kill => |ids| for (ids) |id| destroyEntity(ctx, id),
        .sector => |wave| for (wave.ids) |id| destroyEntity(ctx, id),
        .combat => |boss| destroyEntity(ctx, boss.entity),
        else => {},
    };
    _ = try scene.appendBattleStateNotify(arena, &messages);
    try ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.CombatReceivePackNotify{ .Data = messages });
    try moveStoryPlayer(ctx, .{ @floatFromInt(inst.BornPosition[0]), @floatFromInt(inst.BornPosition[1]), @floatFromInt(inst.BornPosition[2]) }, @floatFromInt(inst.BornRotation[2]), false);
    route_log.info("wipe_revive quest={d} node={d} dungeon={d} run_id={d}->{d} members={d} clear_count={d} route_index=reset", .{
        route.quest,
        route.node,
        inst.Id,
        old_run,
        next.run_id,
        count,
        DungeonInfo.getCount(dc.info.finish_counts, inst.Id),
    });
    return true;
}

fn pointInRegion(region: DungeonRoutes.Region, pos: [3]f32) bool {
    const dx = pos[0] - region.center[0];
    const dy = pos[1] - region.center[1];
    const dz = pos[2] - region.center[2];
    const extent = region.extent;
    if (region.axes) |axes| {
        for (axes, extent) |axis, limit| {
            if (!(@abs(dx * axis[0] + dy * axis[1] + dz * axis[2]) <= limit)) return false;
        }
        return true;
    }
    if (!(@abs(dz) <= extent[2])) return false;
    if (region.sphere) return dx * dx + dy * dy + dz * dz <= extent[0] * extent[0];
    if (region.cylinder) return dx * dx + dy * dy <= extent[0] * extent[0];
    const yaw = std.math.degreesToRadians(region.yaw);
    const x = dx * @cos(yaw) + dy * @sin(yaw);
    const y = dy * @cos(yaw) - dx * @sin(yaw);
    return @abs(x) <= extent[0] and @abs(y) <= extent[1];
}

fn pushRouteActionSlice(ctx: Ctx, seg: anytype) !void {
    const parsed = try std.json.parseFromSlice(std.json.Value, ctx.alloc.arena, seg.json, .{});
    const actions = quest_vars.asArray(parsed.value) orelse return error.InvalidRouteActions;
    if (seg.first >= seg.last or seg.last > actions.len) return error.InvalidRouteActions;
    const net = findSceneEntityByConfig(ctx, seg.entity) orelse 0;
    var dynamic: pb.DynamicInteractCtxPb = .{
        .OptionGuid = seg.guid,
        .EntityCtx = .{ .ConfigId = @intCast(seg.entity), .IncId = net },
        .finalOptionCtx = .{
            .CtxType = .DoInteractChildQuestNode,
            .CtxInfo = .{ .DoInteractChildQuestNode = .{ .BehaviorTreeCtx = .{
                .IncId = @as(i64, seg.tree),
                .BtType = .BtTypeLevelPlay,
                .BtId = seg.tree,
                .NodeId = seg.node,
            } } },
        },
    };
    try ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.LevelEventNotify{
        .PlayerId = ctx.qc.player_id,
        .IncId = ctx.qc.info.current,
        .GameCtx = .{ .CtxType = .DynamicInteract, .CtxInfo = .{ .DynamicInteract = &dynamic } },
        .TotalCount = @intCast(seg.last - seg.first),
        .StartIndex = @intCast(seg.first),
        .EndIndex = @intCast(seg.last - 1),
    });
    var enabled: std.ArrayList(std.json.Value) = .empty;
    defer enabled.deinit(ctx.alloc.arena);
    for (actions[seg.first..seg.last]) |action| {
        if (quest_vars.boolField(action, "Disabled", false)) continue;
        try enabled.append(ctx.alloc.arena, action);
    }
    _ = try executeActionList(ctx, enabled.items);
}

// Only run the reviewed branch while its exact parent objective owns the scene.
pub fn returningToVault(dc: *const PlayerDungeonComponent) bool {
    return DungeonInfo.getCycle(dc.info.finish_runs, 1533) > DungeonInfo.getCycle(dc.info.finish_runs, 1541);
}

fn phaseRoute(id: i32, dc: *const PlayerDungeonComponent) ?DungeonRoutes.Route {
    if (id == 1533) return DungeonRoutes.blackBox;
    if (id == 1541 and returningToVault(dc)) return DungeonRoutes.vaultReturn;
    return DungeonRoutes.get(id);
}

fn physicalDungeon(parent: i32, scene: i32) i32 {
    return if (parent == 1541 and scene == 1533) scene else parent;
}

pub fn applyVaultLayers(info: *pb.SceneInformation, arena: std.mem.Allocator, returning: bool, wings: bool) !?i32 {
    if (info.InstanceId != 1541) return null;
    var i: usize = 0;
    while (i < info.DataLayers.items.len) {
        const id = info.DataLayers.items[i];
        if ((returning and id >= 800016 and id <= 800018) or id == 800019 or id == 800023 or id == 800020) {
            _ = info.DataLayers.orderedRemove(i);
        } else i += 1;
    }
    try info.DataLayers.appendSlice(arena, &.{ 800020, if (wings) 800023 else 800019 });
    return 800020;
}

pub fn applyRouteLayers(info: *pb.SceneInformation, arena: std.mem.Allocator) !?i32 {
    const route = DungeonRoutes.get(info.InstanceId) orelse return null;
    if (route.gates.len == 0 or route.gates[0] != .layer) return null;
    const layer = route.gates[0].layer;
    while (std.mem.indexOfScalar(i32, info.DataLayers.items, layer.unload)) |idx| {
        _ = info.DataLayers.orderedRemove(idx);
    }
    if (std.mem.indexOfScalar(i32, info.DataLayers.items, layer.load) == null) try info.DataLayers.append(arena, layer.load);
    return layer.load;
}

fn routeStatesMatch(ctx: Ctx, objects: []const i64, name: []const u8) !bool {
    const tag = stateTagId(ctx.assets, name) orelse return false;
    var complete = true;
    for (objects) |object| {
        try ensureSpawned(ctx, object);
        const net = findSceneEntityByConfig(ctx, object) orelse return false;
        const idx = ctx.scene.net_id_map.get(net) orelse return false;
        if (ctx.scene.entities.items(.state_tag)[idx]) |state| {
            if (state.state_tag_id != tag) complete = false;
        } else complete = false;
    }
    return complete;
}

pub fn tickDungeon(ctx: Ctx, dc: *PlayerDungeonComponent) !bool {
    const qc = ctx.qc;
    runPendingStateActions(ctx);
    runConditionListeners(ctx);
    if (!qc.active or qc.step_completed or qc.finish_flow_pending or qc.pending_complete) return false;
    const quest = planQuest(ctx, qc.info.current) orelse return false;
    const step = currentStep(quest, qc.step_index) orelse return false;
    const id = physicalDungeon(step.dungeon_id, ctx.scene.instance_id);
    const route = phaseRoute(id, dc) orelse return false;
    if (quest.side != ctx.side or route.quest != quest.id or route.node != step.node or !streq(step.cond_type, "FinishDungeon")) return false;
    if (ctx.scene.instance_id != id) {
        if (qc.route_instance == id) {
            if (qc.route_flow) {
                qc.waiting_flow = false;
                qc.pending_flow_inc = 0;
                qc.route_flow = false;
            }
            qc.route_instance = 0;
        }
        if (dc.retreated_instance_id == id or !route.entry or finishDungeonReached(ctx, step) or qc.flowBusy()) return false;
        if (!qc.scene_loading and ctx.scene_comp.last_scene_info.instance_id == ctx.scene.instance_id)
            _ = try switchToDungeon(ctx, id);
        return true;
    }
    if (dc.info.current_instance_id != id or dc.info.run_id <= 0 or qc.scene_loading or
        ctx.scene_comp.last_scene_info.instance_id != id or siblingFlowPending(ctx)) return true;
    if (step.dungeon_id == 1541) {
        const entered = qc.info.hasActionMark(quest.id, step.node, 23, 1533);
        if (id == 1533 and !entered) return travelTo(ctx, 1541, 0);
        if (id == 1541 and entered and !returningToVault(dc) and !finishDungeonReached(ctx, step))
            return travelTo(ctx, 1533, route.anchor);
    }
    if (try reviveWipedParty(ctx, dc)) return true;
    drainPendingRemovals(ctx);
    try releasePendingCover(ctx, nowMs(ctx.io));
    if (qc.route_instance != id or qc.route_run != dc.info.run_id) {
        if (qc.route_flow) {
            qc.waiting_flow = false;
            qc.pending_flow_inc = 0;
            qc.route_flow = false;
        }
        qc.route_instance = id;
        qc.route_run = dc.info.run_id;
        qc.route_index = 0;
        qc.route_deadline = 0;
        qc.route_targets = @splat(0);
        qc.route_kills.clearRetainingCapacity();
        route_log.info("route_start quest={d} node={d} dungeon={d} run_id={d} gates={d}", .{
            quest.id,
            step.node,
            id,
            dc.info.run_id,
            route.gates.len,
        });
    }
    if (qc.waiting_flow) return true;
    if (DungeonInfo.getCycle(dc.info.finish_runs, id) == dc.info.run_id or qc.route_index == route.gates.len) {
        if (id == 1541 and route.dest == 1533) {
            try qc.info.addActionMark(ctx.alloc.gpa, quest.id, step.node, 23, 1533);
            try saveQuestInfo(ctx.fs, ctx.alloc, qc);
            return travelTo(ctx, route.dest, route.anchor);
        }
        const count_before = DungeonInfo.getCount(dc.info.finish_counts, id);
        const run_before = dc.info.run_id;
        const cleared = try dc.recordClear(ctx.fs, ctx.alloc.gpa, ctx.alloc.arena, id, qc.route_run);
        // The client closes the instance off InstResultNotify, not off the clear
        // itself: it only accepts the notify whose Id is the instance it stands in
        // and then emits OnDungeonFinish with this success flag.
        ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.InstResultNotify{
            .Id = id,
            .Succ = true,
        }) catch |err| route_log.warn("inst result notify failed for {d}: {t}", .{ id, err });
        const dest = if (route.dest > 0) route.dest else dc.info.origin_instance_id;
        route_log.info("route_finish quest={d} node={d} dungeon={d} run_id={d} newly_cleared={} clear_count={d}->{d} dest={d} index={d}/{d}", .{
            quest.id,
            step.node,
            id,
            run_before,
            cleared,
            count_before,
            DungeonInfo.getCount(dc.info.finish_counts, id),
            dest,
            qc.route_index,
            route.gates.len,
        });
        return travelTo(ctx, dest, route.anchor);
    }
    switch (route.gates[qc.route_index]) {
        .flow => |flow| {
            route_log.info("route_gate quest={d} node={d} dungeon={d} run_id={d} index={d} gate=flow flow_ns={s} flow_id={d} inc={d}", .{
                quest.id,
                step.node,
                id,
                dc.info.run_id,
                qc.route_index,
                flow.ns,
                flow.id,
                qc.pending_flow_inc,
            });
            try pushFlowStartNotify(ctx, flow);
            qc.waiting_flow = true;
            qc.route_flow = true;
            return true;
        },
        .move => |p| try moveStoryPlayer(ctx, p[0..3].*, p[3], false),
        .region => |region| {
            const pos = playerLocation(ctx) orelse return true;
            if (!pointInRegion(region, pos)) return true;
        },
        .any_region => |regions| {
            const pos = playerLocation(ctx) orelse return true;
            var inside = false;
            for (regions) |region| {
                if (pointInRegion(region, pos)) {
                    inside = true;
                    break;
                }
            }
            if (!inside) return true;
        },
        .actions => |seg| try pushRouteActionSlice(ctx, seg),
        .removed => |entity| {
            // A missing entity during scene load is not proof of removal.
            if (qc.route_targets[0] == 0) try ensureSpawned(ctx, entity);
            if (findSceneEntityByConfig(ctx, entity)) |net| {
                qc.route_targets[0] = net;
                return true;
            }
            if (qc.route_targets[0] <= 0) return true;
            qc.route_targets = @splat(0);
        },
        .spawn => |entity| {
            try ensureSpawned(ctx, entity);
            if (findSceneEntityByConfig(ctx, entity) == null) return true;
        },
        .interact => |opt| {
            try ensureSpawned(ctx, opt.entity);
            return true;
        },
        .board => |opt| {
            try ensureSpawned(ctx, opt.entity);
            return true;
        },
        .pattern => |items| {
            var matched = true;
            for (items) |item| {
                if (!try routeStatesMatch(ctx, &.{item.entity}, item.tag)) matched = false;
            }
            if (!matched) return true;
        },
        .layer => |layer| {
            if (ctx.scene.sent_route_layer != layer.load) return true;
        },
        .cipher => |puzzle| {
            for (puzzle.options) |opt| try ensureSpawned(ctx, opt.entity);
            return true;
        },
        .ground, .landing => return true,
        .hook => |points| {
            // One gate per authored CheckHookLockPoint group (1 to 6 points).
            // The client owns the lock-point interaction; the server only has
            // to make every point of the group exist.
            for (points) |point| try ensureSpawned(ctx, point);
            return true;
        },
        .photo => |photo| {
            try ensureSpawned(ctx, photo.entity);
            return true;
        },
        .all_complete => |objects| {
            if (!try routeStatesMatch(ctx, objects, "关卡.Common.状态.完成")) return true;
        },
        .vehicle => |vehicle_id| {
            try ensureSpawned(ctx, vehicle_id);
            const net = findSceneEntityByConfig(ctx, vehicle_id) orelse return true;
            const idx = ctx.scene.net_id_map.get(net) orelse return true;
            const vehicle = ctx.scene.entities.items(.vehicle)[idx] orelse return true;
            if (!vehicle.occupied or vehicle.seat != 0) return true;
        },
        .sector => |wave| {
            const origin = playerLocation(ctx) orelse return true;
            var yaw: f32 = 0;
            for (ctx.scene.instance.players) |player| {
                if (player.id == qc.player_id) yaw = player.rotation[2];
            }
            var killed: usize = 0;
            for (wave.ids, 0..) |config, i| {
                if (qc.route_targets[i] == -1) killed += 1;
                if (qc.route_targets[i] != 0) continue;
                // Evenly spaced across the configured 90 degree sector, alternating radii.
                const fraction = (@as(f32, @floatFromInt(i)) + 0.5) / @as(f32, @floatFromInt(wave.ids.len));
                const angle = std.math.degreesToRadians(yaw + 90 * fraction - 45);
                const radius: f32 = if (i % 2 == 0) 225 else 325;
                if (id == 1541) try ensureSpawned(ctx, config) else try ensureSpawnedAt(ctx, config, .{ origin[0] + radius * @cos(angle), origin[1] + radius * @sin(angle), origin[2] });
                qc.route_targets[i] = findSceneEntityByConfig(ctx, config) orelse 0;
            }
            if (killed < wave.quota) return true;
            qc.route_targets = @splat(0);
        },
        .puzzle_sides => |sides| {
            for (sides, 0..) |locks, side| {
                if (qc.route_targets[side] == -1) continue;
                if (try routeStatesMatch(ctx, &locks, "关卡.多层封锁.三层")) qc.route_targets[side] = -1;
            }
            if (qc.route_targets[0] != -1 or qc.route_targets[1] != -1) return true;
            qc.route_targets = @splat(0);
        },
        .state => |opt| {
            if (opt.region) |region| {
                const pos = playerLocation(ctx) orelse return true;
                if (!pointInRegion(region, pos)) return true;
            }
            try ensureSpawned(ctx, opt.entity);
            const tag = @import("helpers/gameplay_tags.zig").idFromName(&ctx.assets.tables.gameplay_tag_remap, opt.tag) catch return true;
            var matched = false;
            var has_scene_tag = false;
            if (findSceneEntityByConfig(ctx, opt.entity)) |net_id| {
                if (ctx.scene.net_id_map.get(net_id)) |index| {
                    if (ctx.scene.entities.slice().items(.state_tag)[index]) |state| {
                        if (state.state_tag_id != 0) has_scene_tag = true;
                        if (opt.skip_flow_on) |alternative| {
                            const other_tag = stateTagId(ctx.assets, alternative) orelse return true;
                            if (state.state_tag_id == other_tag) {
                                qc.route_index += 2;
                                return true;
                            }
                        }
                        if (state.state_tag_id == tag) matched = true;
                    }
                }
            }
            if (!matched and !has_scene_tag) {
                if (ctx.qc.info.getEntityState(opt.entity)) |actual| {
                    if (streq(actual, opt.tag)) matched = true;
                }
            }
            if (!matched and !has_scene_tag) {
                if (ctx.sibling) |sibling| {
                    if (sibling.info.getEntityState(opt.entity)) |actual| {
                        if (streq(actual, opt.tag)) matched = true;
                    }
                }
            }
            if (!matched) return true;
        },
        .set_state => |opt| {
            try ensureSpawned(ctx, opt.entity);
            try setEntityState(ctx, opt.entity, opt.tag);
        },
        .combat => |required| {
            var satisfied = false;
            if (required.or_kill and (qc.route_targets[0] == -1 or qc.routeKilled(required.entity))) {
                satisfied = true;
            } else {
                try ensureSpawned(ctx, required.entity);
                const net = findSceneEntityByConfig(ctx, required.entity) orelse return true;
                if (required.or_kill) qc.route_targets[0] = net;
                const tag = try @import("helpers/gameplay_tags.zig").idFromName(&ctx.assets.tables.gameplay_tag_remap, required.tag);
                if (quest_conditions.entityGameplayTag(condCtx(ctx), required.entity, tag) orelse false) satisfied = true;
            }
            if (!satisfied) return true;
            qc.route_targets = @splat(0);
            if (id == 1503 and required.entity == 610000000) destroyEntity(ctx, required.entity);
        },
        .health => |h| {
            const dead_ok = h.min <= 0 and 0 <= h.max;
            if (qc.isKilled(h.entity)) {
                if (!dead_ok) return true;
            } else {
                try ensureSpawned(ctx, h.entity);
                const net = findSceneEntityByConfig(ctx, h.entity) orelse return true;
                if (ctx.scene.dead_entities.contains(net)) {
                    if (!dead_ok) return true;
                } else {
                    const index = ctx.scene.net_id_map.get(net) orelse return true;
                    const attr = ctx.scene.entities.items(.attribute)[index] orelse return true;
                    const life = attr.attributes[@intFromEnum(pb.EAttributeType.Life)].current;
                    const max_life = attr.attributes[@intFromEnum(pb.EAttributeType.LifeMax)].current;
                    if (max_life <= 0) return true;
                    const pct = (@as(f32, @floatFromInt(life)) * 100.0) / @as(f32, @floatFromInt(max_life));
                    if (pct < h.min or pct > h.max) return true;
                }
            }
        },
        .area => |p| {
            const pos = playerLocation(ctx) orelse return true;
            var distance: f32 = 0;
            for (pos, 0..) |value, axis| distance += (value - p[axis]) * (value - p[axis]);
            if (!(distance <= p[3] * p[3])) return true;
        },
        .delay => |ms| {
            const now = nowMs(ctx.io);
            if (qc.route_deadline == 0) qc.route_deadline = now + ms;
            if (now < qc.route_deadline) return true;
            qc.route_deadline = 0;
        },
        .kill => |ids| {            var done = true;
            for (ids, 0..) |config, i| {
                // The three smaller dolls join at 85% life or on a lethal opening hit.
                if (id == 1004 and i == 1 and ids[0] == 899000003 and qc.route_targets[0] != -1 and qc.route_targets[1] == 0) {
                    const idx = ctx.scene.net_id_map.get(qc.route_targets[0]) orelse return true;
                    const attr = ctx.scene.entities.items(.attribute)[idx] orelse return true;
                    const life = attr.attributes[@intFromEnum(pb.EAttributeType.Life)].current;
                    const max_life = attr.attributes[@intFromEnum(pb.EAttributeType.LifeMax)].current;
                    if (max_life <= 0 or @as(i64, life) * 100 > @as(i64, max_life) * 85) return true;
                }
                if (qc.route_targets[i] == -1) continue;
                done = false;
                if (qc.route_targets[i] == 0) {
                    try ensureSpawned(ctx, config);
                    qc.route_targets[i] = findSceneEntityByConfig(ctx, config) orelse 0;
                }
            }
            if (!done) return true;
            qc.route_targets = @splat(0);
        },
        .quest_item => |item| {
            const inv = ctx.inventory_comp orelse return true;
            if (questItemCount(ctx, item) == 0)
                try reward.grantItem(ctx.fs, ctx.conn, ctx.io, ctx.alloc, ctx.assets, inv, @constCast(ctx.basic_comp), item, 1);
        },
        .skill_type => return true,
        .read_message => |msg_id| {
            // The tree delivers this message from a sibling node's
            // PhoneSystemInteract FinishAction, which route gates never execute;
            // reconcile delivery here and wait for CompleteMessage.
            _ = ensurePhoneMessage(ctx, msg_id, .ActionFinish) catch |err| {
                log.warn("failed to reconcile route phone message {d}: {t}", .{ msg_id, err });
            };
            if (!phoneMessageFinished(ctx, msg_id)) return true;
        },
        .condition => |spec| {
            // Same evaluator the step machine runs, so a route gate cannot
            // disagree with how the identical condition behaves as a step. A
            // locally parsed tree is kept in the arena for the process lifetime.
            const parsed = std.json.parseFromSlice(std.json.Value, ctx.alloc.arena, spec.json, .{}) catch |err| {
                route_log.warn("route condition parse failed: {t}", .{err});
                return true;
            };
            switch (quest_conditions.evalSlot(condCtx(ctx.withTree(spec.tree)), parsed.value)) {
                .satisfied => {},
                else => return true,
            }
        },
    }
    const gate_done_index = qc.route_index;
    route_log.info("route_gate quest={d} node={d} dungeon={d} run_id={d} index={d}->{d} gate={s}", .{
        quest.id,
        step.node,
        id,
        dc.info.run_id,
        gate_done_index,
        gate_done_index + 1,
        @tagName(route.gates[gate_done_index]),
    });
    qc.route_index += 1;
    return true;
}

pub fn tick(ctx: Ctx) !void {
    if (ctx.assets.story.quests.len == 0) return;
    drainPendingRemovals(ctx);
    runPendingStateActions(ctx);
    runConditionListeners(ctx);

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
        if (ctx.side and !sideScene(ctx, quest, ctx.qc.info.step)) return;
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

    if (ctx.side and !sideScene(ctx, quest, ctx.qc.step_index)) {
        if (ctx.qc.active) clearSideFlowState(ctx.qc);
        ctx.qc.active = false;
        return;
    }

    if (insideStoryDungeon(ctx, step) and !finishDungeonReached(ctx, step)) return;
    // Old saves accepted before SendNpcMail created real mail (or a failed disk
    // write) are healed here before the step condition is evaluated.
    if (ctx.qc.step_completed == false and !ctx.qc.waiting_flow and !ctx.qc.finish_flow_pending) {
        ensureStepCommunications(ctx, step);
    }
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

    try releasePendingCover(ctx, now);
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
    if (streq(step.cond_type, "FinishDungeon")) {
        if (!finishDungeonReached(ctx, step)) return;
        if (step.is_exit_dungeon and !quest_conditions.outsideDungeon(condCtx(ctx)) and
            (step.dungeon_id <= 0 or ctx.scene.instance_id == step.dungeon_id)) return;
        return completeStep(ctx, quest, step);
    }
    if (step.condition != .null and !streq(step.kind, "kill")) {
        // A step's own condition may be CheckIsTrackingCurrentQuest, which
        // compares the tracked id against the tree the step belongs to. Route
        // gates already pass their tree (route_gate -> withTree(spec.tree));
        // the step machine knows its tree too, so it must pass the same one or
        // the evaluator falls back to tree_id 0 and never matches.
        if (quest_conditions.eval(condCtx(ctx.withTree(quest.id)), step.condition) == .satisfied) {
            try completeStep(ctx, quest, step);
            return;
        }
    }

    if (ctx.side and step.scene_id != 0 and
        (step.arrival_id > 0 or streq(step.cond_type, "CheckLevelPlay") or streq(step.cond_type, "FinishDungeon"))) return;
    if (!ctx.side and step.arrival_id > 0 and streq(step.cond_type, "EnterDungeon")) return;
    const kind = step.kind;
    if (std.mem.eql(u8, kind, "area")) {
        if (step.condition == .null) {
            if (step.area) |area| {
                if (reachedArea(ctx, area)) try completeStep(ctx, quest, step);
            }
        }
    } else if (std.mem.eql(u8, kind, "kill")) {
        for ([_][]const i64{ step.kill, step.awake }) |targets| {
            for (targets) |entity_id| {
                if (!ctx.qc.isKilled(entity_id) and findSceneEntityByConfig(ctx, entity_id) == null) {
                    try ensureSpawned(ctx, entity_id);
                    try restoreKillBuffs(ctx, step, entity_id);
                }
            }
        }
        if (allKillTargetsDead(ctx, step)) try completeStep(ctx, quest, step);
    } else if (std.mem.eql(u8, kind, "interact") or streq(step.cond_type, "HandInItems")) {
        if (ctx.qc.interacted) {
            try completeStep(ctx, quest, step);
        } else {
            if (now >= ctx.qc.step_deadline_ms) {
                ctx.qc.step_deadline_ms = now + interact_timeout_ms;
                if (ctx.qc.interaction_target != 0 and streq(step.cond_type, "HandInItems") and step.condition == .object) {
                    const handin_ctx = condCtx(ctx);
                    if (quest_conditions.hasHandInItems(handin_ctx, step.condition)) {
                        if (quest_conditions.consumeHandInItems(handin_ctx, ctx.alloc.gpa, step.condition)) {
                            finalizeHandInMutation(ctx, step.condition);
                            _ = try finishInteraction(ctx, step);
                            try completeStep(ctx, quest, step);
                            return;
                        }
                    } else {
                        ctx.qc.interaction_target = 0;
                    }
                }
                try publishOptions(ctx, step, false);
            }
        }
    } else if (streq(kind, "timer") and step.timer > 0 and ctx.qc.step_deadline_ms != 0 and now >= ctx.qc.step_deadline_ms) {
        try completeStep(ctx, quest, step);
    }
}

fn matchesFlowEnd(received: i64, expected: i64) bool {
    return expected > 0 and received == expected;
}

pub fn onFlowEnd(ctx: Ctx, flow_inc: i64) !void {
    try onFlowEndRequest(ctx, .{ .FlowIncId = flow_inc });
}

pub fn onFlowEndRequest(ctx: Ctx, request: pb.FlowEndRequest) !void {
    const flow_inc = request.FlowIncId;
    if (ctx.qc.scene_flow != null) return;
    const quest = planQuest(ctx, ctx.qc.info.current) orelse return;
    if (ctx.side and (!ctx.qc.active or !sideScene(ctx, quest, ctx.qc.step_index))) return;
    const step = currentStep(quest, ctx.qc.step_index) orelse return;

    if (ctx.qc.finish_flow_pending) {
        if (!matchesFlowEnd(flow_inc, ctx.qc.finish_flow_inc)) return;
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
        if (!matchesFlowEnd(flow_inc, ctx.qc.pending_flow_inc)) return;
        if (ctx.qc.route_flow) {
            const dc = ctx.dungeon_comp orelse return;
            const id = ctx.qc.route_instance;
            if (id != physicalDungeon(step.dungeon_id, ctx.scene.instance_id) or id != ctx.scene.instance_id or id != dc.info.current_instance_id or
                dc.info.run_id != ctx.qc.route_run) return;
        }
        const released = try finishStoryFlow(ctx);
        if (ctx.qc.route_flow) {
            const route = phaseRoute(ctx.qc.route_instance, ctx.dungeon_comp orelse return) orelse return;
            const index = ctx.qc.route_index;
            if (index >= route.gates.len or route.gates[index] != .flow) return;
            var next = index + 1;
            if (index > 0 and route.gates[index - 1] == .interact) {
                if (route.gates[index - 1].interact.confirm) |choice| {
                    var confirmed = false;
                    for (request.OptionInfos.items) |entry| {
                        for (entry.value.OptionIndexList.items) |answer| {
                            if (answer.TalkId == choice.talk) confirmed = answer.OptionIndex == choice.option;
                        }
                    }
                    // An unanswered or declined prompt must leave the NPC available.
                    if (!confirmed) next = index - 1;
                }
            }
            route_log.info("route_flow_end quest={d} node={d} dungeon={d} run_id={d} flow_inc={d} index={d}->{d}", .{
                quest.id,
                step.node,
                ctx.qc.route_instance,
                ctx.qc.route_run,
                flow_inc,
                ctx.qc.route_index,
                next,
            });
            ctx.qc.route_flow = false;
            ctx.qc.waiting_flow = false;
            ctx.qc.pending_flow_inc = 0;
            ctx.qc.route_index = next;
            return;
        }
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
        if (!sideScene(ctx, quest, ctx.qc.step_index)) return;
    }
    if (ctx.qc.route_instance == ctx.scene.instance_id and net_id > 0) {
        if (phaseRoute(ctx.scene.instance_id, ctx.dungeon_comp orelse return)) |route| {
            const index = ctx.qc.route_index;
            var matched = false;
            for (route.gates) |gate| {
                switch (gate) {
                    .combat => |boss| {
                        if (boss.or_kill and boss.entity == config_id and findSceneEntityByConfig(ctx, config_id) == net_id)
                            try ctx.qc.markRouteKilled(ctx.alloc.gpa, config_id);
                    },
                    else => {},
                }
            }
            if (index < route.gates.len and route.gates[index] == .combat) {
                const boss = route.gates[index].combat;
                if (boss.or_kill and config_id == boss.entity and ctx.qc.route_targets[0] == net_id) {
                    ctx.qc.route_targets[0] = -1;
                    matched = true;
                }
            }
            if (index < route.gates.len and (route.gates[index] == .kill or route.gates[index] == .sector)) {
                const gate = route.gates[index];
                const targets = if (gate == .kill) gate.kill else gate.sector.ids;
                for (targets, 0..) |expected, i| {
                    if (config_id == expected and ctx.qc.route_targets[i] == net_id) {
                        ctx.qc.route_targets[i] = -1;
                        matched = true;
                    }
                }
            }
            if (matched) route_log.info("route_kill config={d} net_id={d} scene={d} index={d} run_id={d}", .{
                config_id,
                net_id,
                ctx.scene.instance_id,
                index,
                ctx.qc.route_run,
            });
        }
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
    const button = findSceneEntityByConfig(ctx, lift.control) orelse return;
    if (entity_id != button and entity_id != lift.control) return;
    const index = ctx.scene.net_id_map.get(button) orelse return;
    const control = ctx.scene.entities.items(.position)[index] orelse return;
    const pos = playerLocation(ctx) orelse return;
    if (@abs(pos[2] - control.location[2] - lift.control_height) > 400 or
        !reachedArea(ctx, .{ .x = control.location[0], .y = control.location[1], .r = lift.range })) return;
    if (ctx.qc.interacted and nowMs(ctx.io) < ctx.qc.step_deadline_ms) return;
    // 4.0 dropped ElevatorMoveNotify; the ride itself comes from the quest
    // node's own ChangeLiftTarget action, which the client runs. All the
    // server still owes is the stepped-on state tag that the following
    // CompareEntityState condition reads.
    try deviceTag(ctx, button, lift.state);
    try setEntityState(ctx, lift.id, lift.state);
    saveInfo(ctx);
    ctx.qc.interacted = true;
    ctx.qc.step_deadline_ms = nowMs(ctx.io) + interact_timeout_ms;
    log.info("quest {d} lift {d} reached ({s})", .{ quest.id, lift.id, lift.state });
}

pub fn runInteractComponentOption(ctx: Ctx, config_id: i64, option_index: i32) !bool {
    if (config_id <= 0 or option_index < 0) return false;
    const map_id = quest_spawn.resolveMapId(ctx.assets, ctx.scene.instance_id);
    const merged = quest_spawn.findMergedEntityConfig(ctx.assets, config_id, map_id) orelse return false;
    const interact = merged.ComponentsData.InteractComponent orelse return false;
    if (interact.Disabled orelse false) return false;
    const options = interact.Options orelse return false;
    const idx: usize = @intCast(option_index);
    if (idx >= options.len) return false;
    const option = options[idx];
    if (option != .object) return false;
    const condition = quest_vars.field(option, "Condition");
    if (condition != .null) {
        var cc = condCtx(ctx);
        cc.self_entity = config_id;
        if (quest_conditions.evalSlot(cc, condition) != .satisfied) return false;
    }
    const kind = quest_vars.field(option, "Type");
    const actions = quest_vars.asArray(quest_vars.field(kind, "Actions")) orelse return false;
    if (actions.len == 0) return false;
    try runStateBehaviorSequence(ctx, config_id, 0, actions);
    return true;
}

fn consumeListenerEvents(ctx: Ctx, self_entity: i64, cond: std.json.Value) void {
    if (cond != .object) return;
    if (streq(quest_vars.stringField(cond, "Type") orelse "", "ListenEntitySelfEvent")) {
        if (quest_vars.stringField(cond, "EventKey")) |key| {
            if (key.len != 0)
                _ = ctx.qc.consumeEntityEvent(ctx.scene.instance_id, self_entity, std.hash.Wyhash.hash(0, key));
        }
    }
    if (quest_vars.asArray(quest_vars.field(cond, "Conditions"))) |subs| {
        for (subs) |sub| consumeListenerEvents(ctx, self_entity, sub);
    }
}

fn runConditionListeners(ctx: Ctx) void {
    const scene_id = ctx.scene.instance_id;
    const slice = ctx.scene.entities.slice();
    const configs = slice.items(.config);
    if (configs.len == 0) return;
    const map_id = quest_spawn.resolveMapId(ctx.assets, scene_id);
    for (configs) |cfg| {
        if (!cfg.has_condition_listener) continue;
        const config = quest_spawn.findMergedEntityConfig(ctx.assets, cfg.config_id, map_id) orelse continue;
        const comp = config.ComponentsData.ConditionListenerComponent orelse continue;
        if (comp.Disabled orelse false) continue;
        const listeners = comp.Listeners orelse continue;
        for (listeners, 0..) |listener, listener_index| {
            if (listener != .object) continue;
            const condition = quest_vars.field(listener, "Condition");
            var cc = condCtx(ctx);
            cc.self_entity = cfg.config_id;
            const result = quest_conditions.evalSlot(cc, condition);
            const key: u32 = @intCast(listener_index);
            if (result != .satisfied) {
                ctx.qc.clearListenerFired(scene_id, cfg.config_id, key);
                continue;
            }
            const already_fired = ctx.qc.listenerFired(scene_id, cfg.config_id, key);
            ctx.qc.markListenerFired(ctx.alloc.gpa, scene_id, cfg.config_id, key);
            consumeListenerEvents(ctx, cfg.config_id, condition);
            if (already_fired) continue;
            const actions = quest_vars.asArray(quest_vars.field(listener, "Actions")) orelse continue;
            if (actions.len == 0) continue;
            runStateBehaviorSequence(ctx, cfg.config_id, 0, actions) catch |err| {
                log.warn("condition listener action for entity {d} failed: {t}", .{ cfg.config_id, err });
            };
        }
    }
}

pub fn onDungeonSkill(qc: *PlayerQuestComponent, scene: *Scene, dc: *const PlayerDungeonComponent, assets: *const Assets, caster: i64, skill: i32) void {
    if (!qc.active or qc.scene_loading or qc.flowBusy() or qc.step_completed or qc.pending_complete or
        qc.route_instance != scene.instance_id or dc.info.current_instance_id != scene.instance_id or
        qc.route_run != dc.info.run_id or dc.info.run_id <= 0 or caster <= 0) return;
    const route = phaseRoute(scene.instance_id, dc) orelse return;
    if (qc.info.current != route.quest or qc.route_index >= route.gates.len) return;
    const gate = route.gates[qc.route_index];
    if (gate != .skill_type or !isPlayerMotionActor(scene, caster)) return;
    const config = assets.tables.skill.getDataById(skill) orelse return;
    if (config.SkillType == gate.skill_type) qc.route_index += 1;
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
    if (state.state_tag_id != 0) try change.Tags.append(ctx.alloc.arena, .{ .TagId = state.state_tag_id, .IsAdd = false });
    try change.Tags.append(ctx.alloc.arena, .{ .TagId = tag, .IsAdd = true });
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
            // 4.0 dropped ElevatorMoveNotify; the client drives this elevator
            // itself, and the authored quest node carries the ChangeLiftTarget.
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
        // 4.0 dropped EntityAddDynamicInteractNotify: the option itself lives
        // on the entity's InteractComponentPb.DynamicInteractInfos and the
        // client is the one that runs the node's AddFlowInteractOption, so
        // there is nobody left to push to. The target entity still has to be
        // in the scene; the click comes back as EntityDynamicInteractRequest.
        _ = findSceneEntityByConfig(ctx, target) orelse continue;
    }
}

fn removeOption(ctx: Ctx, net: i64, option: std.json.Value) !void {
    // 4.0 dropped EntityRemoveDynamicInteractNotify; see publishOptions.
    _ = ctx;
    _ = net;
    _ = option;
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
        const name = if (i < actions.len) actionName(actions[i]) orelse "" else "";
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

pub fn onDungeonHook(scene: *Scene, qc: *PlayerQuestComponent, dc: *PlayerDungeonComponent, actor: i64, target: i64) void {
    advanceDungeonMotion(scene, qc, dc, actor, target);
}

/// Entry point for the two wire shapes a hook move can take. The client sends
/// TargetEntityId only for movable hook points; a FixedPointHook sends
/// TargetPos (a possibly-empty Vector) plus its own EntityId.
pub fn onDungeonHookTarget(
    scene: *Scene,
    qc: *PlayerQuestComponent,
    dc: *PlayerDungeonComponent,
    actor: i64,
    target_entity: i64,
    target_pos: ?[3]f32,
) void {
    if (target_entity > 0) {
        onDungeonHook(scene, qc, dc, actor, target_entity);
        return;
    }
    const point = target_pos orelse return;
    onDungeonHookAt(scene, qc, dc, actor, point);
}

pub fn onDungeonWalk(scene: *Scene, qc: *PlayerQuestComponent, dc: *PlayerDungeonComponent, actor: i64, sample: pb.MoveReplaySample, previous: [3]f32) void {
    const pos = sample.Location orelse return;
    if (scene.instance_id == 1541) {
        const route = phaseRoute(1541, dc) orelse return;
        if (qc.route_index >= route.gates.len) return;
        const gate = route.gates[qc.route_index];
        if (gate != .landing or sample.MovementMode != 1 or sample.RelativeMoveReplaySample != null or
            !pointInRegion(gate.landing, .{pos.X, pos.Y, pos.Z})) return;
        advanceDungeonMotion(scene, qc, dc, actor, null);
        return;
    }
    // UE walking mode with horizontal displacement, not a stationary seat update.
    if (sample.MovementMode != 1 or sample.RelativeMoveReplaySample != null or
        !std.math.isFinite(pos.X) or !std.math.isFinite(pos.Y) or !std.math.isFinite(pos.Z) or
        (pos.X == previous[0] and pos.Y == previous[1])) return;
    advanceDungeonMotion(scene, qc, dc, actor, null);
}

fn advanceDungeonMotion(scene: *Scene, qc: *PlayerQuestComponent, dc: *PlayerDungeonComponent, actor: i64, target: ?i64) void {
    const id = scene.instance_id;
    const route = phaseRoute(id, dc) orelse return;
    if (!qc.active or qc.flowBusy() or qc.scene_loading or qc.step_completed or qc.pending_complete or
        qc.info.current != route.quest or qc.route_instance != id or qc.route_index >= route.gates.len or
        dc.info.current_instance_id != id or qc.route_run != dc.info.run_id or actor <= 0) return;
    const gate = route.gates[qc.route_index];
    if (target) |net| {
        if (gate != .hook) return;
        const idx = scene.net_id_map.get(net) orelse return;
        if (!hookGroupHas(gate.hook, scene.entities.items(.config)[idx].config_id)) return;
    } else if (gate != .ground and gate != .landing) return;
    // The 3.8 client reports a hook move with TargetEntityId only when the hook
    // point IsMovable (it carries BaseMovementSyncComponent); every
    // FixedPointHook instead sends TargetPos plus EntityId, and the server
    // resolves TargetPos back to this scene's gate entity before calling here.
    // The actor is either the player's role or a player-owned follower (the
    // motorcycle), which formation roles never list.
    if (isPlayerMotionActor(scene, actor)) {
        qc.route_index += 1;
        return;
    }
}

fn isPlayerMotionActor(scene: *const Scene, actor: i64) bool {
    const formation = std.math.cast(usize, scene.formation_info.cur_formation) orelse return false;
    if (formation >= scene.formation_info.formations.len) return false;
    const roles = scene.formation_info.formations[formation].roles;
    var controlled: i64 = -1;
    for (roles) |slot| {
        const role = slot orelse continue;
        if (role.entity_id == actor) return true;
        if (role.role_id == scene.formation_info.formations[formation].cur_role) controlled = role.entity_id;
    }
    if (controlled <= 0) return false;
    const index = scene.net_id_map.get(controlled) orelse return false;
    const slice = scene.entities.slice();
    const follower = slice.items(.follower)[index] orelse return false;
    for (follower.list) |entry| {
        if (entry.EntityId == actor) return true;
    }
    return false;
}

pub fn onDungeonHookAt(
    scene: *Scene,
    qc: *PlayerQuestComponent,
    dc: *PlayerDungeonComponent,
    actor: i64,
    point: [3]f32,
) void {
    const id = scene.instance_id;
    const route = DungeonRoutes.get(id) orelse return;
    if (qc.route_index >= route.gates.len) return;
    const gate = route.gates[qc.route_index];
    if (gate != .hook) return;
    const net = findEntityNearGroup(scene, gate.hook, point) orelse return;
    advanceDungeonMotion(scene, qc, dc, actor, net);
}

fn hookGroupHas(group: []const i64, config_id: i64) bool {
    for (group) |point| {
        if (point == config_id) return true;
    }
    return false;
}

fn findEntityNearGroup(scene: *const Scene, group: []const i64, point: [3]f32) ?i64 {
    for (group) |config_id| {
        if (findEntityNear(scene, config_id, point)) |net| return net;
    }
    return null;
}

fn findEntityNear(scene: *const Scene, config_id: i64, point: [3]f32) ?i64 {
    const slice = scene.entities.slice();
    for (slice.items(.config), 0..) |config, i| {
        const target_config: i64 = config.config_id;
        if (target_config != config_id) continue;
        const position = slice.items(.position)[i] orelse continue;
        const hx = position.location[0] - point[0];
        const hy = position.location[1] - point[1];
        const hz = position.location[2] - point[2];
        if (hx * hx + hy * hy + hz * hz <= HOOK_POS_TOLERANCE_SQ) {
            return slice.items(.entity_id)[i].net_id;
        }
    }
    return null;
}

const HOOK_POS_TOLERANCE_SQ: f32 = 100 * 100;

pub fn submitDungeonPhoto(ctx: Ctx, msg: pb.SubmitPhotoNodeRequest) bool {
    const qc = ctx.qc;
    const id = ctx.scene.instance_id;
    const route = DungeonRoutes.get(id) orelse return false;
    const dc = ctx.dungeon_comp orelse return false;
    if (!qc.active or qc.flowBusy() or qc.step_completed or qc.pending_complete or qc.scene_loading or
        qc.info.current != route.quest or qc.route_instance != id or ctx.scene_comp.last_scene_info.instance_id != id or
        dc.info.current_instance_id != id or dc.info.run_id != qc.route_run or qc.route_index >= route.gates.len) return false;
    const quest = planQuest(ctx, qc.info.current) orelse return false;
    const step = currentStep(quest, qc.step_index) orelse return false;
    if (quest.side != ctx.side or step.node != route.node or step.dungeon_id != id) return false;
    const gate = route.gates[qc.route_index];
    if (gate != .photo) return false;
    const photo = gate.photo;
    if (msg.TreeIncId != photo.tree or msg.NodeId != photo.node or
        std.mem.indexOfScalar(i32, msg.EntityIds.items, photo.entity) == null or
        findSceneEntityByConfig(ctx, photo.entity) == null or
        !pointInRegion(photo.region, playerLocation(ctx) orelse return false)) return false;
    qc.route_index += 1;
    return true;
}

pub fn onDynamicInteract(ctx: Ctx, net: i64, guid: []const u8) !bool {
    if (!ctx.qc.active or ctx.qc.flowBusy() or ctx.qc.interacted or guid.len == 0) return false;
    const quest = planQuest(ctx, ctx.qc.info.current) orelse return false;
    if (ctx.side and !sideScene(ctx, quest, ctx.qc.info.step)) return false;
    const step = currentStep(quest, ctx.qc.step_index) orelse return false;
    if (streq(step.cond_type, "FinishDungeon")) {
        const dc = ctx.dungeon_comp orelse return false;
        const id = physicalDungeon(step.dungeon_id, ctx.scene.instance_id);
        if (phaseRoute(id, dc)) |route| {
            const qc = ctx.qc;
            if (route.quest != quest.id or quest.side != ctx.side or route.node != step.node or
                qc.scene_loading or qc.step_completed or qc.pending_complete or qc.finish_flow_pending or
                ctx.scene.instance_id != id or ctx.scene_comp.last_scene_info.instance_id != id or
                dc.info.current_instance_id != id or qc.route_instance != id or qc.route_run != dc.info.run_id or
                qc.route_index >= route.gates.len) return false;
            switch (route.gates[qc.route_index]) {
                .cipher => |puzzle| {
                    for (puzzle.options) |opt| {
                        if (!streq(guid, opt.guid) or findSceneEntityByConfig(ctx, opt.entity) != net) continue;
                        try pushRouteActionSlice(ctx, opt);
                        return true;
                    }
                    return false;
                },
                .interact => |opt| {
                    if (!streq(guid, opt.guid) or findSceneEntityByConfig(ctx, opt.entity) != net) return false;
                    if (id == 1526 and opt.entity == 165850039) {
                        const inv = ctx.inventory_comp orelse return false;
                        const card: i32 = if (ctx.basic_comp.info.attributes.sex == 1) 80500005 else 80500006;
                        for ([_]i32{ card, 80500004 }) |item| {
                            if (questItemCount(ctx, item) == 0)
                                try reward.grantItem(ctx.fs, ctx.conn, ctx.io, ctx.alloc, ctx.assets, inv, @constCast(ctx.basic_comp), item, 1);
                        }
                    }
                    route_log.info("route_interact quest={d} node={d} dungeon={d} run_id={d} entity={d} net_id={d} guid={s} index={d}->{d}", .{
                        quest.id,
                        step.node,
                        id,
                        dc.info.run_id,
                        opt.entity,
                        net,
                        guid,
                        qc.route_index,
                        qc.route_index + 1,
                    });
                    qc.route_index += 1;
                    return true;
                },
                else => return false,
            }
        }
    }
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

pub fn onRouteBoardInteract(ctx: Ctx, config_id: i64, net_id: i64, option_index: i32) !bool {
    if (!ctx.qc.active or ctx.qc.flowBusy() or ctx.qc.interacted) return false;
    const quest = planQuest(ctx, ctx.qc.info.current) orelse return false;
    if (ctx.side and !sideScene(ctx, quest, ctx.qc.info.step)) return false;
    const step = currentStep(quest, ctx.qc.step_index) orelse return false;
    if (!streq(step.cond_type, "FinishDungeon")) return false;
    const route = DungeonRoutes.get(step.dungeon_id) orelse return false;
    const dc = ctx.dungeon_comp orelse return false;
    const qc = ctx.qc;
    const id = step.dungeon_id;
    if (route.quest != quest.id or quest.side != ctx.side or route.node != step.node or
        qc.scene_loading or qc.step_completed or qc.pending_complete or qc.finish_flow_pending or
        ctx.scene.instance_id != id or ctx.scene_comp.last_scene_info.instance_id != id or
        dc.info.current_instance_id != id or qc.route_instance != id or qc.route_run != dc.info.run_id or
        qc.route_index >= route.gates.len) return false;
    switch (route.gates[qc.route_index]) {
        .board => |opt| {
            if (option_index != opt.option or config_id != opt.entity or
                findSceneEntityByConfig(ctx, opt.entity) != net_id) return false;
            // The clue entity's static InteractComponent option opens the
            // ShowUi InformationView board on the client; hand the option
            // slice back so the client runs its authored OpenSystemBoard action.
            try ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.LevelEventNotify{
                .PlayerId = ctx.qc.player_id,
                .IncId = 0,
                .GameCtx = .{
                    .CtxType = .NormalInteract,
                    .CtxInfo = .{ .NormalInteract = .{
                        .EntityCtx = .{ .ConfigId = @intCast(opt.entity), .IncId = net_id },
                        .OptionIndex = opt.option,
                    } },
                },
                .TotalCount = 1,
                .StartIndex = 0,
                .EndIndex = 0,
            });
            route_log.info("route_board quest={d} node={d} dungeon={d} run_id={d} entity={d} net_id={d} option={d} board={d} index={d}->{d}", .{
                quest.id,
                step.node,
                id,
                dc.info.run_id,
                opt.entity,
                net_id,
                opt.option,
                opt.board,
                qc.route_index,
                qc.route_index + 1,
            });
            qc.route_index += 1;
            return true;
        },
        else => return false,
    }
}

pub fn confirmDelivery(ctx: Ctx, req: pb.HandInItemRequest) !bool {
    if (!ctx.qc.active or ctx.qc.flowBusy() or ctx.qc.interacted or ctx.qc.interaction_target == 0) return false;
    if (req.TreeIncId != ctx.qc.info.current or (req.TreeOwnerId != 0 and req.TreeOwnerId != ctx.qc.player_id)) return false;
    const quest = planQuest(ctx, ctx.qc.info.current) orelse return false;
    if (ctx.side and !sideScene(ctx, quest, ctx.qc.info.step)) return false;
    const step = currentStep(quest, ctx.qc.step_index) orelse return false;
    if (step.node != req.NodeId or !streq(step.cond_type, "HandInItems")) return false;
    if (quest_conditions.conditionAddOptionEntity(step.condition) != ctx.qc.interaction_target or
        findSceneEntityByConfig(ctx, ctx.qc.interaction_target) == null) return false;
    const items = jsonArrayField(quest_vars.field(step.condition, "HandInItems"), "Items");
    if (items.len == 0 or items.len > 16 or items.len != req.HandInItem.items.len) return false;
    var used = [_]bool{false} ** 16;
    for (items) |item| {
        const want_count = quest_vars.intField(item, "Count", 0);
        if (want_count <= 0) return false;
        const want_type = quest_vars.stringField(item, "HandInType") orelse "ItemIds";
        const ids = jsonArrayField(item, "ItemIds");
        var matched = false;
        for (req.HandInItem.items, 0..) |entry, ei| {
            if (used[ei] or entry.Count != want_count) continue;
            const entry_type = if (entry.HandInType) |kind|
                (if (kind == .ItemType) "ItemType" else "ItemIds")
            else
                "ItemIds";
            if (!streq(entry_type, want_type)) continue;
            if (streq(want_type, "ItemIds")) {
                var selected_total: i64 = 0;
                for (entry.HandItemInfo.items) |info| {
                    if (info.Num <= 0 or info.ItemId == 0) return false;
                    var allowed = false;
                    for (ids) |id| {
                        if (quest_vars.asInt(id) == info.ItemId) {
                            allowed = true;
                            break;
                        }
                    }
                    if (!allowed) return false;
                    selected_total += info.Num;
                }
                if (entry.HandItemInfo.items.len != 0 and selected_total != want_count) continue;
            }
            used[ei] = true;
            matched = true;
            break;
        }
        if (!matched) return false;
    }
    for (req.HandInItem.items, 0..) |_, ei| {
        if (!used[ei]) return false;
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
            if (streq(actionName(action) orelse "", "PlayFlow")) {
                ref = actionParams(action);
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

// Generated step actions use lowercase "name"/"params"; authored option and
// component actions keep "Name"/"Params". Both flow through the executor.
fn actionName(action: std.json.Value) ?[]const u8 {
    return quest_vars.stringField(action, "Name") orelse quest_vars.stringField(action, "name");
}

fn actionParams(action: std.json.Value) std.json.Value {
    const params = quest_vars.field(action, "Params");
    if (params != .null) return params;
    return quest_vars.field(action, "params");
}

fn streq(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

fn storeOf(ctx: Ctx) quest_vars.Store {
    return .{ .qc = ctx.qc, .sibling = ctx.sibling, .side = ctx.side, .tree_id = ctx.tree_id };
}

fn condCtx(ctx: Ctx) quest_conditions.Ctx {
    const now = nowMs(ctx.io);
    const elapsed: i64 = if (ctx.qc.step_entered_ms > 0 and now > ctx.qc.step_entered_ms)
        now - ctx.qc.step_entered_ms
    else
        0;
    // BuildingInfo backs CheckSystemState{TrackMoonBuilding} only. Reading it
    // here would pay one file read + zon parse per condCtx (3,089 listener
    // evaluations every 500ms, of which 28 need it), so the read is deferred:
    // the context carries the route and quest_conditions reads on first use.
    const building_read: quest_conditions.BuildingRead = .{
        .arena = ctx.alloc.arena,
        .player_id = ctx.qc.player_id,
    };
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
        .mail_comp = ctx.mail_comp,
        .phone_comp = ctx.phone_comp,
        .building_info = null,
        .building_read = building_read,
        .fs = ctx.fs,
        .alloc_arena = ctx.alloc.arena,
        .now_ms = now,
        .real_ms = std.Io.Clock.real.now(ctx.io).toMilliseconds(),
        .step_elapsed_ms = elapsed,
        .step_interacted = ctx.qc.interacted,
        .self_is_player = !ctx.side,
        .tree_id = ctx.tree_id,
        .activity_read = building_read,
        .gacha_read = building_read,
        .map_comp = ctx.map_comp,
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

const TargetGear = @import("../data/tables/entity_components/TargetGear.zig");
const EntityState = @import("../data/tables/entity_components/EntityState.zig");

fn stateTagId(assets: *const Assets, state: []const u8) ?i32 {
    return gameplay_tags.idFromName(&assets.tables.gameplay_tag_remap, state) catch null;
}

fn notifyEntityStateChanged(ctx: Ctx, net: i64, new_tag: i32) !void {
    var related: pb.ActionRelatedEntityInfoNotify = .{};
    try related.EntityStateChangeResult.append(ctx.alloc.arena, .{ .EntityId = net, .StateTagId = new_tag });
    try ctx.conn.push(ctx.alloc.gpa, ctx.io, related);
    try ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.EntityStateReadyNotify{
        .EntityId = net,
        .TagId = new_tag,
        .Ready = true,
    });
}

// Client-side LevelPlay CheckEntityState reads LevelTagComponent while the
// state machine visuals listen on SceneItemStateComponent.StateTagId: both
// notifications are required for a server-driven state change to take effect.
pub fn setEntityState(ctx: Ctx, entity_id: i64, state: []const u8) anyerror!void {
    try applyEntityState(ctx, entity_id, state, 0);
}

fn applyEntityState(ctx: Ctx, entity_id: i64, state: []const u8, depth: u32) anyerror!void {
    if (depth > 8 or state.len == 0 or entity_id <= 0) return;
    const tag = stateTagId(ctx.assets, state) orelse return error.InvalidGameplayTag;
    const net_opt = findSceneEntityByConfig(ctx, entity_id);
    var scene_changed = false;
    if (net_opt) |net| {
        if (ctx.scene.net_id_map.get(net)) |index| {
            const slot = &ctx.scene.entities.items(.state_tag)[index];
            if (slot.*) |*comp| {
                if (comp.state_tag_id != tag) {
                    comp.state_tag_id = tag;
                    scene_changed = true;
                }
            } else {
                slot.* = .{ .state_tag_id = tag };
                scene_changed = true;
            }
            if (scene_changed) notifyEntityStateChanged(ctx, net, tag) catch |err| {
                log.warn("entity state notify {d}->{s} failed: {t}", .{ entity_id, state, err });
            };
        }
    }
        try storeOf(ctx).shared().info.setEntityState(ctx.alloc.gpa, entity_id, state);
        // A 底座's authored State is also the ElementalType-agnostic core state
        // (激活 = open / 常态 = normal); keep the persisted core pointing at the
        // same string so a later notify carries the step's new state.
        if (findSceneEntityByConfig(ctx, entity_id)) |net| {
            if (ctx.scene.net_id_map.get(net)) |index| {
                const foundations = ctx.scene.entities.slice().items(.elemental_foundation);
                if (foundations[index]) |*foundation| {
                    if (foundation.elemental_box_id != 0) {
                        foundation.state = ctx.alloc.arena.dupe(u8, state) catch foundation.state;
                    }
                }
            }
        }
        if (scene_changed) try runStateChangeBehaviors(ctx, entity_id, state, depth, net_opt);
}

/// Runs a trigger's enter/leave report the way the level data authored it:
/// the trigger's own `Condition` is evaluated first (the 1629 flowers gate on
/// `CompareEntitySelfState == 激活`, which the spawn path already seeds from
/// `EntityStateComponent.State`), and only a satisfied condition executes the
/// `Actions`. A trigger with no Condition behaves like the client's, which has
/// no gate either. `self_entity` is the config id.
pub fn runReportedTrigger(ctx: Ctx, self_entity: i64, condition: ?std.json.Value, actions: []const std.json.Value) !bool {
    if (condition) |cond| {
        if (cond != .null) {
            var cc = condCtx(ctx);
            cc.self_entity = self_entity;
            if (quest_conditions.evalSlot(cc, cond) != .satisfied) return false;
        }
    }
    try runStateBehaviorSequence(ctx, self_entity, 0, actions);
    return true;
}

// Applies one ModifySceneItemAttributeTag to a scene entity. The live component
// is authoritative when the entity is spawned; the story edits the set even
// while the actor is asleep, exactly as the authored LevelPlay expects, so a
// not-yet-spawned entity is left alone (its spawn seeds DefaultTags).
fn modifyAttributeTags(
    ctx: Ctx,
    entity_id: i64,
    tags: []const std.json.Value,
    add: bool,
    notify: *pb.EntityCommonTagNotify,
) !bool {
    const index = ctx.scene.net_id_map.get(entity_id) orelse return false;
    const attrs = ctx.scene.entities.slice().items(.attribute_ids);
    if (attrs[index] == null) attrs[index] = .{};
    const comp = &attrs[index].?;
    var changed = false;
    for (tags) |value| {
        const tag = std.math.cast(i32, quest_vars.asInt(value) orelse continue) orelse continue;
        if (tag == 0) continue;
        // EntityCommonTagNotify carries the authored attribute tag so the
        // client's own CheckEntityHasSceneItemAttributeTag listener wakes on it.
        if (add) {
            if (try comp.add(ctx.alloc.gpa, tag)) {
                try notify.Tags.append(ctx.alloc.arena, .{ .TagId = tag, .IsAdd = true });
                changed = true;
            }
        } else if (comp.remove(tag)) {
            try notify.Tags.append(ctx.alloc.arena, .{ .TagId = tag, .IsAdd = false });
            changed = true;
        }
    }
    return changed;
}

fn runFoundationNucleusActions(ctx: Ctx, box_id: i32, is_obtain: bool) !void {
    const map_id = quest_spawn.resolveMapId(ctx.assets, ctx.scene.instance_id);
    const entity_row = quest_spawn.findFoundationByBoxId(ctx.assets, map_id, box_id) orelse return;
    const cfg = (entity_row.ComponentsData.ElementalBoxFoundationComponent orelse return);
    const actions = if (is_obtain) cfg.OnObtainNucleusActions else cfg.OnReturnNucleusActions;
    const list = actions orelse return;
    if (list.len == 0) return;
    try runStateBehaviorSequence(ctx, entity_row.EntityId, 0, list);
}

fn runStateChangeBehaviors(ctx: Ctx, entity_id: i64, state: []const u8, depth: u32, net_opt: ?i64) anyerror!void {
    _ = net_opt;
    const map_id = quest_spawn.resolveMapId(ctx.assets, ctx.scene.instance_id);
    const config = quest_spawn.findMergedEntityConfig(ctx.assets, entity_id, map_id) orelse return;
    const state_comp = config.ComponentsData.EntityStateComponent orelse return;
    const behaviors = state_comp.StateChangeBehaviors orelse return;
    for (behaviors) |behavior| {
        const behavior_state = behavior.State orelse continue;
        if (!streq(behavior_state, state)) continue;
        if (behavior.Action) |actions| {
            if (actions.len != 0) try runStateBehaviorSequence(ctx, entity_id, depth + 1, actions);
        }
        if (behavior.DelayChangeState) |delay| {
            if (delay == .object) {
                const seconds = quest_vars.asFloat(quest_vars.field(delay, "Time")) orelse 0;
                const new_state = quest_vars.stringField(delay, "NewState") orelse "";
                if (new_state.len != 0) {
                    const delay_ms: i64 = @intFromFloat(@round(@max(seconds, 0) * 1000.0));
                    if (delay_ms <= 0) {
                        try applyEntityState(ctx, entity_id, new_state, depth + 1);
                    } else {
                        try ctx.qc.pending_state_actions.append(ctx.alloc.gpa, .{
                            .due_ms = nowMs(ctx.io) + delay_ms,
                            .scene_instance = ctx.scene.instance_id,
                            .entity_id = entity_id,
                            .depth = depth + 1,
                            .actions = &.{},
                            .target_state = new_state,
                        });
                    }
                }
            }
        }
        if (behavior.ConditionAction) |entries| {
            for (entries) |entry| {
                if (quest_conditions.evalSlot(condCtx(ctx), quest_vars.field(entry, "Condition")) != .satisfied) continue;
                const actions = quest_vars.asArray(quest_vars.field(entry, "Action")) orelse continue;
                if (actions.len != 0) try runStateBehaviorSequence(ctx, entity_id, depth + 1, actions);
            }
        }
    }
}

fn runStateBehaviorSequence(ctx: Ctx, self_entity: i64, depth: u32, actions: []const std.json.Value) anyerror!void {
    var i: usize = 0;
    while (i < actions.len) : (i += 1) {
        const action = actions[i];
        const name = actionName(action) orelse continue;
        if (streq(name, "Wait")) {
            const params = actionParams(action);
            const seconds = quest_vars.asFloat(quest_vars.field(params, "Time")) orelse 0;
            const delay_ms: i64 = @intFromFloat(@round(@as(f64, seconds) * 1000.0));
            if (delay_ms > 0 and i + 1 < actions.len) {
                try ctx.qc.pending_state_actions.append(ctx.alloc.gpa, .{
                    .due_ms = nowMs(ctx.io) + delay_ms,
                    .scene_instance = ctx.scene.instance_id,
                    .entity_id = self_entity,
                    .depth = depth,
                    .actions = actions[i + 1 ..],
                });
                return;
            }
            continue;
        }
        try executeStateBehaviorAction(ctx, action, self_entity, depth);
    }
}

fn runPendingStateActions(ctx: Ctx) void {
    const now = nowMs(ctx.io);
    var i: usize = 0;
    while (i < ctx.qc.pending_state_actions.items.len) {
        const pending = ctx.qc.pending_state_actions.items[i];
        if (pending.due_ms > now) {
            i += 1;
            continue;
        }
        _ = ctx.qc.pending_state_actions.orderedRemove(i);
        if (pending.scene_instance != ctx.scene.instance_id) continue;
        if (pending.target_state) |state| {
            applyEntityState(ctx, pending.entity_id, state, pending.depth) catch |err| {
                log.warn("pending state change for entity {d} failed: {t}", .{ pending.entity_id, err });
            };
        } else {
            runStateBehaviorSequence(ctx, pending.entity_id, pending.depth, pending.actions) catch |err| {
                log.warn("pending state action for entity {d} failed: {t}", .{ pending.entity_id, err });
            };
        }
    }
}

fn executeStateBehaviorAction(ctx: Ctx, action: std.json.Value, self_entity: i64, depth: u32) anyerror!void {
    const name = actionName(action) orelse return;
    const params = actionParams(action);
    if (streq(name, "ChangeEntityState")) {
        const state = quest_vars.stringField(params, "State") orelse return;
        const single = quest_vars.intField(params, "EntityId", 0);
        if (single > 0) try applyEntityState(ctx, single, state, depth);
        for (jsonArrayField(params, "EntityIds")) |value| {
            const id = quest_vars.asInt(value) orelse continue;
            if (id > 0) try applyEntityState(ctx, id, state, depth);
        }
        return;
    }
    if (streq(name, "ChangeSelfEntityState")) {
        const state = quest_vars.stringField(params, "EntityState") orelse return;
        try applyEntityState(ctx, self_entity, state, depth);
        return;
    }
    if (streq(name, "DestroySelf")) {
        destroyEntity(ctx, self_entity);
        return;
    }
    if (streq(name, "ChangeLiftTarget")) {
        var entity_id = quest_vars.intField(params, "EntityId", 0);
        if (quest_vars.boolField(params, "IsSelf", false) and self_entity > 0) entity_id = self_entity;
        const location = quest_vars.intField(params, "Location", 0);
        var key_buf: [64]u8 = undefined;
        if (std.fmt.bufPrint(&key_buf, "lift:{d}", .{entity_id})) |key| setActionState(ctx, key, location) else |_| {}
        return;
    }
    _ = try executeAction(ctx, action);
}

fn stateNameForTag(
    assets: *const Assets,
    tag_id: i32,
    gear: *const TargetGear,
    state_comp: ?EntityState,
) ?[]const u8 {
    if (tag_id == 0) return null;
    if (gear.CycleStates) |states| {
        for (states) |candidate| {
            const id = stateTagId(assets, candidate) orelse continue;
            if (id == tag_id) return candidate;
        }
    }
    if (gear.HitLogicType) |logic| {
        if (logic.TargetState) |candidate| {
            const id = stateTagId(assets, candidate) orelse 0;
            if (id == tag_id) return candidate;
        }
    }
    if (state_comp) |comp| {
        if (comp.State) |candidate| {
            const id = stateTagId(assets, candidate) orelse 0;
            if (id == tag_id) return candidate;
        }
    }
    const common_states = [_][]const u8{
        "关卡.Common.状态.常态",
        "关卡.Common.状态.激活",
        "关卡.Common.状态.完成",
        "关卡.Common.状态.封锁",
        "关卡.Common.状态.失败",
        "关卡.Common.状态.销毁",
    };
    for (common_states) |candidate| {
        const id = stateTagId(assets, candidate) orelse continue;
        if (id == tag_id) return candidate;
    }
    return null;
}

fn bulletEnumIndex(name: []const u8) ?i32 {
    if (streq(name, "OnlyDropAttack")) return 0;
    if (streq(name, "CrystalAttack")) return 1;
    if (streq(name, "PlayerAttack")) return 2;
    if (streq(name, "FixedBulletId")) return 3;
    if (streq(name, "AllCharacterAttack")) return 4;
    if (streq(name, "PlayerOrThrenodianAttack")) return 5;
    return null;
}

fn containsI32(values: []const i32, wanted: i32) bool {
    for (values) |value| {
        if (value == wanted) return true;
    }
    return false;
}

fn bulletIdMatches(id: i64, bullet_id: i32) bool {
    return id == @as(i64, bullet_id) or @as(i32, @truncate(id)) == bullet_id;
}

fn jsonBulletIdMatches(hit_bullets: std.json.Value, bullet_id: i32) bool {
    const ids = quest_vars.asArray(quest_vars.field(hit_bullets, "BulletId")) orelse return false;
    for (ids) |value| {
        const id = quest_vars.asInt(value) orelse continue;
        if (bulletIdMatches(id, bullet_id)) return true;
    }
    return false;
}

fn jsonBulletMatches(hit_bullets: std.json.Value, bullet_id: i32, bullet_types: []const i32) bool {
    if (hit_bullets == .null) return true;
    const bullet_type = quest_vars.stringField(hit_bullets, "Type") orelse return true;
    if (streq(bullet_type, "FixedBulletId")) return jsonBulletIdMatches(hit_bullets, bullet_id);
    const enum_index = bulletEnumIndex(bullet_type) orelse return true;
    if (bullet_types.len == 0) return true;
    return containsI32(bullet_types, enum_index);
}

fn conditionsMatchSelf(cond_value: std.json.Value, current_state: []const u8, assume_unknown: bool) bool {
    if (cond_value == .null) return true;
    const outer_type = quest_vars.intField(cond_value, "Type", 0);
    const items = quest_vars.asArray(quest_vars.field(cond_value, "Conditions")) orelse return assume_unknown;
    if (items.len == 0) return true;
    var any_true = false;
    var all_true = true;
    for (items) |item| {
        const cond_type = quest_vars.stringField(item, "Type") orelse return assume_unknown;
        var result = false;
        if (streq(cond_type, "CompareEntitySelfState")) {
            const state = quest_vars.stringField(item, "State") orelse return assume_unknown;
            const compare = quest_vars.stringField(item, "Compare") orelse "Eq";
            const equal = streq(current_state, state);
            result = if (streq(compare, "Ne")) !equal else equal;
        } else {
            return assume_unknown;
        }
        if (result) any_true = true else all_true = false;
    }
    return if (outer_type == 1) any_true else all_true;
}

fn selectTargetGearState(
    logic: TargetGear.HitLogicTypeConfig,
    current_state: []const u8,
    bullet_id: i32,
    bullet_types: []const i32,
) ?[]const u8 {
    const client_selected = bullet_types.len > 0;
    if (logic.TargetBulletHitConfigs) |configs| {
        for (configs) |config| {
            if (config != .object) continue;
            const hit_bullets = quest_vars.field(config, "HitBullets");
            if (!jsonBulletMatches(hit_bullets, bullet_id, bullet_types)) continue;
            const hit_type = quest_vars.stringField(hit_bullets, "Type") orelse "";
            if (client_selected) {
                const idx = bulletEnumIndex(hit_type) orelse continue;
                if (!containsI32(bullet_types, idx)) continue;
            } else if (!streq(hit_type, "FixedBulletId")) {
                continue;
            }
            if (!conditionsMatchSelf(quest_vars.field(config, "Conditions"), current_state, client_selected)) continue;
            if (quest_vars.stringField(config, "State")) |state| return state;
        }
    }
    if (logic.OtherBulletsHitConfig) |configs| {
        for (configs) |config| {
            if (config != .object) continue;
            if (!conditionsMatchSelf(quest_vars.field(config, "Conditions"), current_state, client_selected)) continue;
            if (quest_vars.stringField(config, "State")) |state| return state;
        }
    }
    return null;
}

fn executePartHitActions(
    ctx: Ctx,
    logic: TargetGear.HitLogicTypeConfig,
    self_entity: i64,
    self_net: ?i64,
    hit_parts: []const []const u8,
    bullet_id: i32,
    bullet_types: []const i32,
) !void {
    const configs = logic.PartHitConfig orelse return;
    _ = self_net;
    for (configs) |config| {
        if (config != .object) continue;
        const part_name = quest_vars.stringField(config, "PartName") orelse continue;
        if (hit_parts.len > 0) {
            var part_hit = false;
            for (hit_parts) |part| {
                if (streq(part, part_name)) {
                    part_hit = true;
                    break;
                }
            }
            if (!part_hit) continue;
        }
        if (!jsonBulletMatches(quest_vars.field(config, "HitBullets"), bullet_id, bullet_types)) continue;
        const actions = quest_vars.asArray(quest_vars.field(config, "Actions")) orelse continue;
        try runStateBehaviorSequence(ctx, self_entity, 0, actions);
        return;
    }
}

fn sceneIndexForRawEntity(scene: *Scene, raw: i64) ?usize {
    if (raw <= 0) return null;
    if (scene.net_id_map.get(raw)) |index| return index;
    const configs = scene.entities.slice().items(.config);
    for (configs, 0..) |config, i| {
        if (@as(i64, config.config_id) == raw) return i;
    }
    return null;
}

pub fn targetGearHit(
    ctx: Ctx,
    raw_entity: i64,
    bullet_id: i32,
    bullet_types: []const i32,
    hit_parts: []const []const u8,
) !pb.ErrorCode {
    const index = sceneIndexForRawEntity(ctx.scene, raw_entity) orelse return .ErrTargetGearEntityNotExist;
    const slice = ctx.scene.entities.slice();
    const config_id: i64 = slice.items(.config)[index].config_id;
    const net_id = slice.items(.entity_id)[index].net_id;
    if (config_id <= 0) return .ErrTargetGearEntityNotExist;
    const map_id = quest_spawn.resolveMapId(ctx.assets, ctx.scene.instance_id);
    const entity_config = quest_spawn.findMergedEntityConfig(ctx.assets, config_id, map_id) orelse return .ErrTargetGearEntityNotExist;
    const gear = entity_config.ComponentsData.TargetGearComponent orelse return .ErrTargetGearConfigNotExist;
    if (gear.Disabled orelse false) return .ErrTargetGearConfigNotExist;
    const logic = gear.HitLogicType orelse return .ErrTargetGearConfigNotExist;
    const logic_type = logic.Type orelse return .ErrTargetGearConfigNotExist;

    if (gear.HitBullet) |hit_bullet| {
        if (hit_bullet.Type) |hit_type| {
            if (streq(hit_type, "FixedBulletId")) {
                const ids = hit_bullet.BulletId orelse &.{};
                var matched = false;
                for (ids) |id| {
                    if (bulletIdMatches(id, bullet_id)) {
                        matched = true;
                        break;
                    }
                }
                if (!matched) return .ErrCheckGearType;
            }
        }
    }

    const state_comp = entity_config.ComponentsData.EntityStateComponent;
    const current_tag = if (slice.items(.state_tag)[index]) |comp| comp.state_tag_id else 0;
    const current_state = stateNameForTag(ctx.assets, current_tag, &gear, state_comp) orelse "";

    if (streq(logic_type, "ChangeNextAndLockTargetState")) {
        const target_state = logic.TargetState orelse return .ErrTargetGearConfigNotExist;
        if (streq(current_state, target_state)) return .ErrTargetGearFinished;
        try applyEntityState(ctx, config_id, target_state, 0);
        return .Success;
    }
    if (streq(logic_type, "ChangeNextState")) {
        const states = gear.CycleStates orelse &.{};
        var next_state: ?[]const u8 = null;
        if (states.len > 0) {
            var current_index: ?usize = null;
            for (states, 0..) |candidate, i| {
                if (streq(candidate, current_state)) {
                    current_index = i;
                    break;
                }
            }
            if (current_index) |i| {
                if (i + 1 < states.len) {
                    next_state = states[i + 1];
                } else if (gear.IsCycle orelse false) {
                    next_state = states[0];
                } else {
                    return .ErrTargetGearFinished;
                }
            } else {
                next_state = states[0];
            }
        } else if (logic.TargetState) |target_state| {
            if (streq(current_state, target_state)) return .ErrTargetGearFinished;
            next_state = target_state;
        } else if (state_comp) |comp| {
            if (comp.Type) |stype| {
                const fallback: ?[]const u8 = if (streq(stype, "激活态"))
                    "关卡.Common.状态.激活"
                else if (streq(stype, "完成态"))
                    "关卡.Common.状态.完成"
                else if (streq(stype, "失败态"))
                    "关卡.Common.状态.失败"
                else
                    null;
                if (fallback) |candidate| {
                    if (stateTagId(ctx.assets, candidate) != null and !streq(current_state, candidate)) {
                        next_state = candidate;
                    }
                }
            }
        }
        const target_state = next_state orelse return .ErrTargetGearFinished;
        if (!streq(current_state, target_state)) try applyEntityState(ctx, config_id, target_state, 0);
        return .Success;
    }
    if (streq(logic_type, "ChangeTargetState")) {
        const target_state = selectTargetGearState(logic, current_state, bullet_id, bullet_types) orelse return .Success;
        if (!streq(current_state, target_state)) try applyEntityState(ctx, config_id, target_state, 0);
        return .Success;
    }
    if (streq(logic_type, "ChangeByPartHit")) {
        try executePartHitActions(ctx, logic, config_id, net_id, hit_parts, bullet_id, bullet_types);
        return .Success;
    }
    return .ErrTargetGearConfigNotExist;
}

pub fn sitChair(ctx: Ctx, raw_entity: i64, is_sit_down: bool) !pb.ErrorCode {
    const index = sceneIndexForRawEntity(ctx.scene, raw_entity) orelse return .ErrChairEntityNoExist;
    const slice = ctx.scene.entities.slice();
    const config_id: i64 = slice.items(.config)[index].config_id;
    const net_id = slice.items(.entity_id)[index].net_id;
    const map_id = quest_spawn.resolveMapId(ctx.assets, ctx.scene.instance_id);
    const entity_config = quest_spawn.findMergedEntityConfig(ctx.assets, config_id, map_id) orelse return .ErrChairEntityNoExist;
    const state_comp = entity_config.ComponentsData.EntityStateComponent orelse return .ErrChairNotStateConfig;
    const state_type = state_comp.Type orelse return .ErrChairNotStateConfig;
    if (!streq(state_type, "场景交互")) return .ErrChairEntity;

    const normal_state = "关卡.Common.状态.常态";
    const occupied_state = "关卡.Common.状态.场景物件交互中";
    const normal_tag = stateTagId(ctx.assets, normal_state) orelse return .ErrChairNotStateConfig;
    const occupied_tag = stateTagId(ctx.assets, occupied_state) orelse return .ErrChairNotStateConfig;
    var current_tag: i32 = if (ctx.scene.entities.items(.state_tag)[index]) |comp| comp.state_tag_id else 0;
    if (current_tag == 0) {
        if (ctx.qc.info.getEntityState(config_id)) |stored| {
            current_tag = stateTagId(ctx.assets, stored) orelse 0;
        }
    }
    if (is_sit_down) {
        if (current_tag != normal_tag) return .ErrChairSitDownErr;
        try applyEntityState(ctx, config_id, occupied_state, 0);
    } else {
        if (current_tag != occupied_tag) return .ErrChairSitDownErr;
        try applyEntityState(ctx, config_id, normal_state, 0);
    }
    log.info("sit_chair net={d} config={d} sit={} state={s}", .{
        net_id,
        config_id,
        is_sit_down,
        if (is_sit_down) occupied_state else normal_state,
    });
    return .Success;
}

const DestructibleItem = @import("../data/tables/entity_components/DestructibleItem.zig");

fn destructibleDamageLoss(item: DestructibleItem, damage_type: i32) i32 {
    var loss: i32 = 0;
    if (damage_type == 0) {
        if (item.WeaponDamage) |weapon| loss = weapon.DefaultValue orelse 0;
        if (loss <= 0) {
            if (item.SkillDamage) |skill| loss = skill.NormalAttack orelse skill.DefaultValue orelse 0;
        }
    } else {
        if (item.SkillDamage) |skill| loss = skill.DefaultValue orelse 0;
        if (loss <= 0) {
            if (item.WeaponDamage) |weapon| loss = weapon.DefaultValue orelse 0;
        }
    }
    return if (loss > 0) loss else 1;
}

fn selectDurabilityState(states: []const DestructibleItem.DurabilityState, durability: i32) ?[]const u8 {
    var best: ?DestructibleItem.DurabilityState = null;
    for (states) |entry| {
        if (entry.State == null) continue;
        const threshold = entry.Durability orelse 0;
        if (threshold < durability) continue;
        if (best == null or threshold < (best.?.Durability orelse 0)) best = entry;
    }
    if (best) |entry| return entry.State;
    var highest: ?DestructibleItem.DurabilityState = null;
    for (states) |entry| {
        if (entry.State == null) continue;
        if (highest == null or (entry.Durability orelse 0) > (highest.?.Durability orelse 0)) highest = entry;
    }
    return if (highest) |entry| entry.State else null;
}

pub fn throwDamage(ctx: Ctx, raw_entity: i64, calculate_id: i64) !pb.ErrorCode {
    if (calculate_id <= 0) return .ErrThrowDamageCalculateId;
    const damage = ctx.assets.tables.damage.getDataById(calculate_id) orelse return .ErrThrowDamageIdNotExit;
    const index = sceneIndexForRawEntity(ctx.scene, raw_entity) orelse return .ErrThrowDamageEntityNotExit;
    const slice = ctx.scene.entities.slice();
    const config_id: i64 = slice.items(.config)[index].config_id;
    const net_id = slice.items(.entity_id)[index].net_id;
    const map_id = quest_spawn.resolveMapId(ctx.assets, ctx.scene.instance_id);
    const entity_config = quest_spawn.findMergedEntityConfig(ctx.assets, config_id, map_id) orelse return .ErrThrowDamageEntityNotExit;
    const item = entity_config.ComponentsData.DestructibleItem orelse return .ErrThrowDamageConfigNotExists;
    if (item.Disabled orelse false) return .ErrThrowDamageConfigNotExists;
    const loss = destructibleDamageLoss(item, damage.Type);
    const max_durability: i32 = @max(0, item.Durability orelse 0);
    const destructibles = ctx.scene.entities.items(.destructible);
    var durability: i32 = max_durability;
    if (destructibles[index]) |*comp| {
        if (comp.max_durability <= 0) comp.max_durability = max_durability;
        durability = comp.durability;
    } else {
        destructibles[index] = .{ .durability = max_durability, .max_durability = max_durability };
    }
    if (durability <= 0) return .ErrThrowDamageReqEntityIsAlreadyDead;
    const new_durability: i32 = @max(0, durability - loss);
    if (destructibles[index]) |*comp| comp.durability = new_durability;

    try ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.ThrowDamageNotify{ .EntityId = net_id, .Durability = new_durability });

    var state_name: []const u8 = "";
    if (item.DurabilityStateConfig) |state_cfg| {
        if (state_cfg.DurabilityStates) |states| {
            if (selectDurabilityState(states, new_durability)) |state| {
                state_name = state;
                const current_tag: i32 = if (ctx.scene.entities.items(.state_tag)[index]) |comp| comp.state_tag_id else 0;
                const target_tag = stateTagId(ctx.assets, state) orelse 0;
                if (target_tag != 0 and current_tag != target_tag) try applyEntityState(ctx, config_id, state, 0);
            }
        }
    }
    log.info("throw_damage net={d} config={d} calculate={d} durability={d}->{d} state={s}", .{
        net_id,
        config_id,
        calculate_id,
        durability,
        new_durability,
        state_name,
    });
    return .Success;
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
        if (!streq(actionName(action) orelse continue, "AddBuffToEntity")) continue;
        try entityBuffAction(ctx, actionParams(action), true, id);
    }
}

fn executeStepStartEffects(ctx: Ctx, quest: *const StoryPlan.Quest, step: *const StoryPlan.Step) !bool {
    var switched = false;
    if (try runSaveConfigsForStep(ctx, quest, step)) switched = true;
    if (ctx.qc.info.hasActionMark(quest.id, step.node, 1, 0)) {
        for (step.kill) |id| try restoreKillBuffs(ctx, step, id);
        if (streq(step.kind, "kill")) {
            for (step.awake) |id| {
                if (std.mem.indexOfScalar(i64, step.kill, id) == null) try restoreKillBuffs(ctx, step, id);
            }
        }
    } else if (try executeMarkedActions(ctx, quest.id, step.node, 1, 0, step.enter_actions)) switched = true;
    if (try executeMarkedActions(ctx, quest.id, step.node, 1, 1, step.actions)) switched = true;
    return switched;
}

fn executeAction(ctx: Ctx, action: std.json.Value) anyerror!bool {
    const name = actionName(action) orelse return false;
    const params = actionParams(action);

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
    if (streq(name, "ModifySceneItemAttributeTag")) {
        // {Type:"Target", IsAddTag, PerformanceTag:[...], EntityIds}. 3.8's
        // runtime wrapper is a data model only, so the server is the one that
        // owns this set on 4.0: it lives on the entity's AttributeIdsComponent
        // (AttributesIdsComponentPb #54) and every change is pushed as one
        // EntityCommonTagNotify, which is the 4.0 tag channel.
        const add = quest_vars.boolField(params, "IsAddTag", true);
        const target = quest_vars.stringField(params, "Type") orelse "Target";
        if (!streq(target, "Target") and !streq(target, "Self")) return false;
        const tags = quest_vars.asArray(quest_vars.field(params, "PerformanceTag")) orelse return false;
        if (tags.len == 0) return false;
        const ids = quest_vars.asArray(quest_vars.field(params, "EntityIds"));
        var single: [1]i64 = .{quest_vars.intField(params, "EntityId", 0)};
        const targets: []const i64 = if (ids) |list| blk: {
            var buf: std.ArrayList(i64) = .empty;
            for (list) |value| {
                const id = quest_vars.asInt(value) orelse continue;
                if (id > 0) buf.append(ctx.alloc.arena, id) catch {};
            }
            break :blk buf.items;
        } else single[0..1];
        for (targets) |entity| {
            if (entity <= 0) continue;
            var notify: pb.EntityCommonTagNotify = .{ .Id = entity };
            const changed = modifyAttributeTags(ctx, entity, tags, add, &notify) catch |err| {
                log.warn("ModifySceneItemAttributeTag {d} failed: {t}", .{ entity, err });
                continue;
            };
            if (changed and notify.Tags.items.len != 0) {
                ctx.conn.push(ctx.alloc.gpa, ctx.io, notify) catch |err| {
                    log.warn("scene item attribute notify {d} failed: {t}", .{ entity, err });
                };
            }
        }
        return false;
    }
    if (streq(name, "SetElementalBoxToTarget")) {
        // SetElementalBoxToTarget {Target:{Type:"Player"}, ElementalBoxId}:
        // the story hands the player an authored core straight from its row
        // (1596's 850113/850114/850115 and 272850000's 850094). The 底座 whose
        // InitialActiveElementalBoxId names this core, when it is already in
        // the scene, runs its authored OnObtainNucleusActions (it loses its
        // own core); an unspawned 底座 keeps its authored initial core.
        const box_id = std.math.cast(i32, quest_vars.intField(params, "ElementalBoxId", 0)) orelse 0;
        if (box_id > 0) {
            const outcome = foundation_core.giveToPlayer(.{
                .scene = ctx.scene,
                .assets = ctx.assets,
                .conn = ctx.conn,
                .io = ctx.io,
                .gpa = ctx.alloc.gpa,
                .arena = ctx.alloc.arena,
                .qc = @constCast(ctx.qc),
            }, box_id, quest_vars.field(params, "Target")) catch |err| {
                log.warn("quest action SetElementalBoxToTarget {d} failed: {t}", .{ box_id, err });
                return false;
            };
            if (outcome.error_code != .Success) {
                log.warn("quest action SetElementalBoxToTarget {d} refused: {t}", .{ box_id, outcome.error_code });
            } else if (outcome.changed) {
                // The 底座's authored OnObtainNucleusActions run as part of the
                // handover (it greys itself 封锁 and may tip/toggle neighbours).
                runFoundationNucleusActions(ctx, box_id, true) catch |err| {
                    log.warn("foundation OnObtain actions for {d} failed: {t}", .{ box_id, err });
                };
            }
        }
        return false;
    }
    if (streq(name, "ChangeElementalBoxState")) {
        // The player's carried core and a 底座's own core are two different
        // homes for the same state; mutating the wrong one leaves the client's
        // rendered state and the predicate's truth out of step.
        const new_state = quest_vars.stringField(params, "State") orelse "";
        if (new_state.len != 0) {
            const target = quest_vars.field(params, "Target");
            const target_type = quest_vars.stringField(target, "Type") orelse "Player";
            if (streq(target_type, "Player") and ctx.qc.info.held_elemental_box_id != 0) {
                ctx.qc.info.held_elemental_state = ctx.alloc.arena.dupe(u8, new_state) catch new_state;
                ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.PlayerHandFoundationCoreChangeNotify{
                    .FromFoundationEntityId = ctx.qc.info.held_elemental_source_id,
                    .FoundationCoreInfo = .{
                        .SourceEntityId = ctx.qc.info.held_elemental_source_id,
                        .ElementalBoxId = ctx.qc.info.held_elemental_box_id,
                        .ElementalType = ctx.qc.info.held_elemental_type,
                        .State = ctx.qc.info.held_elemental_state,
                        .Priority = ctx.qc.info.held_elemental_priority,
                    },
                }) catch |err| {
                    log.warn("player hand elemental state notify failed: {t}", .{err});
                };
            } else {
                // 4.0 data names the target as {Type:"TargetBoxId", TargetBoxId:
                // 850xxx} (16 of 17 rows); 850xxx is an ElementalBoxDefine id,
                // never a LevelEntityConfig EntityId, so the former
                // target.EntityId read matched nothing and the action was a
                // no-op. Resolve it through the 底座 that authored that box.
                const config_id = if (streq(target_type, "TargetBoxId"))
                    boxHolderConfigId(ctx.assets, ctx.scene, quest_vars.intField(target, "TargetBoxId", 0))
                else
                    quest_vars.intField(target, "EntityId", 0);
                if (config_id > 0) {
                    if (findSceneEntityByConfig(ctx, config_id)) |net| {
                        if (ctx.scene.net_id_map.get(net)) |index| {
                            const foundations = ctx.scene.entities.slice().items(.elemental_foundation);
                            if (foundations[index]) |*foundation| {
                                foundation.state = ctx.alloc.arena.dupe(u8, new_state) catch foundation.state;
                                const info: pb.FoundationCoreInfo = .{
                                    .SourceEntityId = foundation.source_entity_id,
                                    .ElementalBoxId = foundation.elemental_box_id,
                                    .ElementalType = foundation.elemental_type,
                                    .State = foundation.state,
                                    .Priority = foundation.priority,
                                };
                                ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.EntityFoundationCoreChangeNotify{
                                    .HasFoundationCore = foundation.elemental_box_id != 0,
                                    .FoundationEntityId = std.math.cast(i32, config_id) orelse 0,
                                    .FoundationCoreInfo = info,
                                }) catch |err| {
                                    log.warn("entity elemental state notify {d} failed: {t}", .{ config_id, err });
                                };
                            }
                        }
                    }
                }
            }
        }
        return false;
    }
    if (streq(name, "SetPlayerPos")) {
        // 4.0 data spells it {TelePortConfig:{Type, TargetPos|EntityIds}} in
        // hundreds of places; executing it as the same TeleportNotify the story
        // path uses keeps the server's own player position in step with the
        // client instead of silently moving nobody.
        const config = quest_vars.field(params, "TelePortConfig");
        const config_type = quest_vars.intField(config, "Type", 0);
        if (config_type == 1) {
            for (jsonArrayField(config, "EntityIds")) |value| {
                const id = quest_vars.asInt(value) orelse continue;
                const net = findSceneEntityByConfig(ctx, id) orelse continue;
                const index = ctx.scene.net_id_map.get(net) orelse continue;
                const positions = ctx.scene.entities.slice().items(.position);
                const pos = positions[index] orelse continue;
                moveStoryPlayer(ctx, pos.location, pos.rotation[2], false) catch |err| {
                    log.warn("SetPlayerPos to entity {d} failed: {t}", .{ id, err });
                };
                break;
            }
        } else {
            const target = quest_vars.field(config, "TargetPos");
            const x = quest_vars.asFloat(quest_vars.field(target, "X")) orelse 0;
            const y = quest_vars.asFloat(quest_vars.field(target, "Y")) orelse 0;
            const z = quest_vars.asFloat(quest_vars.field(target, "Z")) orelse 0;
            const yaw = quest_vars.asFloat(quest_vars.field(target, "A")) orelse 0;
            if (x != 0 or y != 0 or z != 0) {
                moveStoryPlayer(ctx, .{ x, y, z }, yaw, false) catch |err| {
                    log.warn("SetPlayerPos to ({d},{d},{d}) failed: {t}", .{ x, y, z, err });
                };
            }
        }
        return false;
    }
    if (streq(name, "ChangeEntityState")) {
        const state = quest_vars.stringField(params, "State") orelse "";
        if (state.len != 0) {
            const single = quest_vars.intField(params, "EntityId", 0);
            if (single > 0) try applyEntityState(ctx, single, state, 0);
            for (jsonArrayField(params, "EntityIds")) |value| {
                const id = quest_vars.asInt(value) orelse continue;
                if (id > 0) try applyEntityState(ctx, id, state, 0);
            }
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
    if (streq(name, "PhoneSystemInteract")) {
        const msg_id = phoneMessageIdFromParams(params);
        if (msg_id > 0) {
            _ = ensurePhoneMessage(ctx, msg_id, .ActionFinish) catch |err| {
                log.warn("failed to deliver phone message {d}: {t}", .{ msg_id, err });
            };
        }
        return false;
    }
    if (streq(name, "SendNpcMail")) {
        const mail_id = quest_vars.intField(params, "MailId", 0);
        var key_buf: [64]u8 = undefined;
        if (std.fmt.bufPrint(&key_buf, "mail:{d}", .{mail_id})) |key| setActionState(ctx, key, 1) else |_| {}
        if (std.math.cast(i32, mail_id)) |wanted| {
            if (wanted > 0) {
                _ = ensureNpcMail(ctx, wanted, true) catch |err| {
                    log.warn("failed to deliver npc mail {d}: {t}", .{ wanted, err });
                };
            }
        }
        return false;
    }
    // PlayFlow / Wait / camera / audio / UI / bubble / guide actions are either
    // driven by the step flow pipeline or client-only presentation.
    return false;
}

// Hard-data gap: official mail 3100002 title/body/sender are not in BinData.
// The client renders whatever text the server sends, so a neutral placeholder is used.
const npc_mail_title = "中曲台地来信";
const npc_mail_content = "中曲台地有新的委托，请前往查看。";
const npc_mail_sender = "中曲台地";

fn phoneMessageIdFromParams(params: std.json.Value) i32 {
    const interact = quest_vars.field(params, "InteractType");
    if (!streq(quest_vars.stringField(interact, "Type") orelse "", "SendPhoneMessage")) return 0;
    const record = quest_vars.field(interact, "PhoneRecordActionConfig");
    const id = quest_vars.intField(record, "PhoneMessageId", 0);
    if (id > 0) return std.math.cast(i32, id) orelse 0;
    const direct = quest_vars.intField(params, "PhoneMessageId", 0);
    return std.math.cast(i32, direct) orelse 0;
}

fn ensureNpcMail(ctx: Ctx, mail_id: i32, push_notify: bool) !bool {
    const mail_comp = ctx.mail_comp orelse return false;
    if (mail_id <= 0) return false;
    if (MailInfo.findByConfigId(&mail_comp.info, mail_id) != null) return false;

    const now = (std.Io.Clock.real).now(ctx.io).toSeconds();
    const path = try std.fmt.allocPrint(ctx.alloc.arena, "player/{d}/{s}", .{ mail_comp.player_id, MailInfo.data_path });
    var temp_mail = mail_comp.info;
    const old_mails = mail_comp.info.mails;
    if (old_mails.len != 0) {
        temp_mail.mails = try ctx.alloc.gpa.dupe(MailInfo.Mail, old_mails);
    } else {
        temp_mail.mails = &.{};
    }
    const added = MailInfo.add(&temp_mail, ctx.alloc.gpa, npc_mail_title, npc_mail_content, npc_mail_sender, &.{}, now, 0) catch |err| {
        if (old_mails.len != 0) ctx.alloc.gpa.free(temp_mail.mails);
        return err;
    };
    added.config_id = mail_id;
    added.level = 1;

    const serialized = file_util.serializeZon(ctx.alloc.arena, temp_mail) catch |err| {
        MailInfo.freeMail(ctx.alloc.gpa, temp_mail.mails[temp_mail.mails.len - 1]);
        ctx.alloc.gpa.free(temp_mail.mails);
        return err;
    };
    ctx.fs.writeFile(path, serialized) catch |err| {
        MailInfo.freeMail(ctx.alloc.gpa, temp_mail.mails[temp_mail.mails.len - 1]);
        ctx.alloc.gpa.free(temp_mail.mails);
        return err;
    };

    if (old_mails.len != 0) ctx.alloc.gpa.free(old_mails);
    mail_comp.info.mails = temp_mail.mails;
    mail_comp.info.next_mail_id = temp_mail.next_mail_id;

    if (push_notify) {
        const notify: pb.MailInfosNotify = .{ .MailInfos = try mail_comp.info.listPb(ctx.alloc.arena, now) };
        ctx.conn.push(ctx.alloc.gpa, ctx.io, notify) catch |err| {
            log.warn("failed to push MailInfosNotify for quest mail {d}: {t}", .{ mail_id, err });
        };
    }
    log.info("delivered quest npc mail config {d} to player {d}", .{ mail_id, mail_comp.player_id });
    return true;
}

fn ensurePhoneMessage(ctx: Ctx, config_id: i32, reason: pb.ChangeReason) !bool {
    const phone_comp = ctx.phone_comp orelse return false;
    if (config_id <= 0) return false;
    const now = (std.Io.Clock.real).now(ctx.io).toSeconds();
    const created = try phone_comp.ensureMessage(ctx.fs, ctx.alloc.arena, ctx.alloc.gpa, config_id, now);
    if (!created) return false;

    var adds: std.ArrayList(pb.ShortMessageInfo) = .empty;
    if (PhoneInfo.find(&phone_comp.info, config_id)) |message| {
        try adds.append(ctx.alloc.arena, PhoneInfo.toPb(message.*));
    }
    ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.ShortMessageUpdateNotify{ .Adds = adds, .Reason = reason }) catch |err| {
        log.warn("failed to push ShortMessageUpdateNotify for {d}: {t}", .{ config_id, err });
    };
    log.info("delivered phone message {d} to player {d}", .{ config_id, phone_comp.player_id });
    return true;
}

fn ensureStepCommunications(ctx: Ctx, step: *const StoryPlan.Step) void {
    if (streq(step.cond_type, "ReadMail") or streq(step.cond_type, "ReadPhoneMessage")) {
        if (streq(step.cond_type, "ReadMail")) {
            const mail_id = std.math.cast(i32, quest_vars.intField(step.condition, "MailId", 0)) orelse 0;
            if (mail_id > 0) {
                _ = ensureNpcMail(ctx, mail_id, true) catch |err| {
                    log.warn("failed to reconcile quest mail {d}: {t}", .{ mail_id, err });
                };
            }
        } else {
            const msg_id = std.math.cast(i32, quest_vars.intField(step.condition, "PhoneMessageId", 0)) orelse 0;
            if (msg_id > 0) {
                _ = ensurePhoneMessage(ctx, msg_id, .ActionFinish) catch |err| {
                    log.warn("failed to deliver quest phone message {d}: {t}", .{ msg_id, err });
                };
            }
        }
    }
    for (step.enter_actions) |action| {
        if (!streq(actionName(action) orelse "", "PhoneSystemInteract")) continue;
        const msg_id = phoneMessageIdFromParams(actionParams(action));
        if (msg_id > 0) {
            _ = ensurePhoneMessage(ctx, msg_id, .ActionFinish) catch |err| {
                log.warn("failed to deliver enter-action phone message {d}: {t}", .{ msg_id, err });
            };
        }
    }
    // N7: LevelPlayNodeData 109000062_457 / 109000063_81 issue quest items
    // 70140017 / 70140018, but the server does not execute LevelPlayNodeData
    // graphs. Reconcile them idempotently when the enclosing CheckLevelPlay or
    // HandInItems step is active in quest 145000005.
    if (!ctx.side and ctx.qc.info.current == 145000005) {
        if (ctx.inventory_comp) |inv| {
            if (streq(step.cond_type, "CheckLevelPlay")) {
                for (jsonArrayField(step.condition, "LevelPlayIds")) |lp_val| {
                    const lp_id = quest_vars.asInt(lp_val) orelse continue;
                    const item_id: i32 = if (lp_id == 109000062 or lp_id == 251700010)
                        70140017
                    else if (lp_id == 109000063 or lp_id == 251700011)
                        70140018
                    else
                        0;
                    if (item_id != 0 and inv.info.normalItemCount(item_id) == 0) {
                        grantQuestItem(ctx, item_id, 1);
                    }
                }
            } else if (streq(step.cond_type, "HandInItems")) {
                const handin = quest_vars.field(step.condition, "HandInItems");
                for (jsonArrayField(handin, "Items")) |entry| {
                    for (jsonArrayField(entry, "ItemIds")) |id_val| {
                        const raw = quest_vars.asInt(id_val) orelse continue;
                        if ((raw == 70140017 or raw == 70140018) and inv.info.normalItemCount(@intCast(raw)) == 0) {
                            grantQuestItem(ctx, @intCast(raw), 1);
                        }
                    }
                }
            }
        }
    }
}

fn mailConditionRead(ctx: Ctx, mail_id: i64) bool {
    const mail_comp = ctx.mail_comp orelse return false;
    const wanted = std.math.cast(i32, mail_id) orelse return false;
    const mail = MailInfo.findByConfigId(&mail_comp.info, wanted) orelse return false;
    return mail.isRead();
}

fn phoneMessageFinished(ctx: Ctx, msg_id: i64) bool {
    const phone_comp = ctx.phone_comp orelse return false;
    const wanted = std.math.cast(i32, msg_id) orelse return false;
    const message = PhoneInfo.find(&phone_comp.info, wanted) orelse return false;
    return message.is_finish;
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

fn uiGameTypeMatches(name: []const u8, game_type: pb.UiGamePlayType) bool {
    return switch (game_type) {
        .Cipher => streq(name, "Cipher"),
        .SignalBreak => streq(name, "SignalBreak"),
        .SundialPuzzle => streq(name, "SundialPuzzle"),
        .MorseCode => streq(name, "MorseCode"),
        .SignalDevice => streq(name, "SignalDevice"),
        .LifePoint => streq(name, "LifePoint"),
        .Reigns => streq(name, "Reigns"),
        .TraceTracing => streq(name, "TraceTracing"),
        .GolemCrack => streq(name, "GolemCrack"),
        .SheriffInference => streq(name, "SheriffInference") or streq(name, "SheriffReasoning"),
        .WriteLetter => streq(name, "WriteLetter"),
        .InstrumentQte => streq(name, "InstrumentQte"),
        .RideFlyingCar => streq(name, "RideFlyingCar"),
    };
}

fn uiGameExpectedKey(cfg: std.json.Value) ?[]const u8 {
    const keys = [_][]const u8{ "CipherId", "MorseCodeId", "SignalBreakId", "SignalDeviceId", "TraceTracingId", "GolemCrackId", "Key" };
    for (keys) |key| {
        if (quest_vars.stringField(cfg, key)) |value| {
            if (value.len != 0) return value;
        }
    }
    return null;
}

/// CheckUiGame nodes are ServerAchieve nodes: the client reports the finished
/// mini-game via UiGamePlayRequest 15059 and never sends SubmitNodeRequest.
pub fn submitUiGame(ctx: Ctx, game_type: pb.UiGamePlayType, key: []const u8) !SubmitOutcome {
    if (!ctx.qc.active) return .not_active;
    const quest = planQuest(ctx, ctx.qc.info.current) orelse return .not_active;
    const step = currentStep(quest, ctx.qc.step_index) orelse return .not_active;
    if (streq(step.cond_type, "FinishDungeon")) {
        const qc = ctx.qc;
        const dc = ctx.dungeon_comp orelse return .not_active;
        const id = step.dungeon_id;
        const route = DungeonRoutes.get(id) orelse return .not_active;
        if (route.quest != quest.id or route.node != step.node or quest.side != ctx.side or
            qc.flowBusy() or qc.scene_loading or qc.step_completed or qc.pending_complete or
            ctx.scene.instance_id != id or ctx.scene_comp.last_scene_info.instance_id != id or
            dc.info.current_instance_id != id or qc.route_instance != id or qc.route_run != dc.info.run_id or
            qc.route_index >= route.gates.len) return .not_active;
        const gate = route.gates[qc.route_index];
        if (gate != .cipher or game_type != .Cipher or !streq(key, gate.cipher.key) or
            findSceneEntityByConfig(ctx, gate.cipher.options[0].entity) == null) return .not_active;
        qc.route_index += 1;
        return .success;
    }
    if (!streq(step.cond_type, "CheckUiGame")) return .not_active;

    var matched = false;
    for (jsonArrayField(step.condition, "GameplayConfigs")) |cfg| {
        const type_name = quest_vars.stringField(cfg, "Type") orelse continue;
        if (!uiGameTypeMatches(type_name, game_type)) continue;
        if (uiGameExpectedKey(cfg)) |expected| {
            if (!streq(key, expected)) continue;
        }
        matched = true;
        break;
    }
    if (!matched) return .not_active;
    return submitNode(ctx, quest.id, step.node);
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
        if (!sideScene(ctx, quest, ctx.qc.step_index)) return .not_active;
        if (step.arrival_id != 0 or streq(step.cond_type, "FinishDungeon") or
            streq(step.cond_type, "CheckLevelPlay") or streq(step.kind, "kill") or
            streq(step.kind, "area") or streq(step.kind, "interact")) return .precondition_failed;
    }
    if (ctx.qc.step_completed) return .already_done;
    if (ctx.qc.waiting_flow or ctx.qc.finish_flow_pending) return .precondition_failed;
    if (streq(step.cond_type, "ReadMail")) {
        if (!mailConditionRead(ctx, quest_vars.intField(step.condition, "MailId", 0))) return .precondition_failed;
    }
    if (streq(step.cond_type, "ReadPhoneMessage")) {
        if (!phoneMessageFinished(ctx, quest_vars.intField(step.condition, "PhoneMessageId", 0))) return .precondition_failed;
    }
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

