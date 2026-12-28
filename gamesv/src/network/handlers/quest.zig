const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const Transaction = @import("../handlers.zig").Transaction;
const Scene = @import("../../logic/Scene.zig");
const EventQueue = @import("../../logic/EventQueue.zig");
const Connection = @import("../../network/Connection.zig");
const Assets = @import("../../data/Assets.zig");
const mem = @import("../../mem.zig");
const quest_runner = @import("../../logic/quest_runner.zig");
const PlayerQuestComponent = @import("../../logic/component/player/PlayerQuestComponent.zig");
const PlayerSideQuestComponent = @import("../../logic/component/player/PlayerSideQuestComponent.zig");
const PlayerSceneComponent = @import("../../logic/component/player/PlayerSceneComponent.zig");
const PlayerBasicComponent = @import("../../logic/component/player/PlayerBasicComponent.zig");
const PlayerInventoryComponent = @import("../../logic/component/player/PlayerInventoryComponent.zig");
const PlayerWorldComponent = @import("../../logic/component/player/PlayerWorldComponent.zig");
const PlayerDungeonComponent = @import("../../logic/component/player/PlayerDungeonComponent.zig");
const PlayerEchoComponent = @import("../../logic/component/player/PlayerEchoComponent.zig");
const PlayerShopComponent = @import("../../logic/component/player/PlayerShopComponent.zig");
const QuestUiInfo = @import("../../fs/QuestUiInfo.zig");
const quest_flow = @import("../../logic/helpers/quest_flow.zig");
const world_spawn = @import("../../logic/helpers/world_spawn.zig");
const PlayerID = @import("../../logic/PlayerID.zig");
const TutorialState = @import("../../fs/TutorialState.zig");
const file_util = @import("../../fs/file_util.zig");
const comp_util = @import("../../logic/component/comp_util.zig");
const reward = @import("../../logic/helpers/reward.zig");
const teleport_unlock = @import("../../logic/helpers/teleport_unlock.zig");

const FileSystem = common.FileSystem;
const quest_log = std.log.scoped(.quest);

fn buildCtx(
    scene: *Scene,
    quest_comp: *PlayerQuestComponent,
    scene_comp: *PlayerSceneComponent,
    basic_comp: *const PlayerBasicComponent,
    conn: *Connection,
    fs: *FileSystem,
    assets: *const Assets,
    events: *EventQueue,
    alloc: mem.Alloc,
    io: std.Io,
    inventory_comp: ?*PlayerInventoryComponent,
    world_comp: ?*PlayerWorldComponent,
    dungeon_comp: ?*const PlayerDungeonComponent,
) quest_runner.Ctx {
    return .{
        .qc = quest_comp,
        .scene = scene,
        .scene_comp = scene_comp,
        .basic_comp = basic_comp,
        .conn = conn,
        .fs = fs,
        .assets = assets,
        .events = events,
        .alloc = alloc,
        .io = io,
        .inventory_comp = inventory_comp,
        .world_comp = world_comp,
        .dungeon_comp = dungeon_comp,
    };
}

pub fn onQuestReviewDataRequest(
    txn: *Transaction(pb.QuestReviewDataRequest),
    fs: *FileSystem,
    conn: *Connection,
    alloc: mem.Alloc,
    io: std.Io,
    scene_comp: *PlayerSceneComponent,
    quest_comp: *PlayerQuestComponent,
    side_quest: *PlayerSideQuestComponent,
    assets: *const Assets,
) !void {
    quest_flow.syncLogin(
        alloc.arena,
        alloc.gpa,
        fs,
        assets,
        conn,
        io,
        scene_comp.player_id,
        quest_comp,
        side_quest,
    );
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn onSetFocusModeDeterConditionRequest(txn: *Transaction(pb.SetFocusModeDeterConditionRequest)) !void {
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn onQuestBranchRequest(
    txn: *Transaction(pb.QuestBranchRequest),
    fs: *FileSystem,
    alloc: mem.Alloc,
    scene_comp: *PlayerSceneComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest: *const PlayerSideQuestComponent,
    basic_comp: *const PlayerBasicComponent,
    inventory_comp: *const PlayerInventoryComponent,
    echo_comp: *const PlayerEchoComponent,
    shop_comp: *const PlayerShopComponent,
    assets: *const Assets,
) !void {
    var ui = quest_flow.loadUi(alloc.gpa, alloc.arena, fs, scene_comp.player_id) catch {
        txn.respond(.{ .errorCode = .QuestDataNotExist, .QuestBranchInfo = null });
        return;
    };
    defer ui.deinit(alloc.gpa);
    const cond_ctx = quest_flow.makeConditionCtx(assets, basic_comp, quest_comp, side_quest, .{
        .inventory_comp = inventory_comp,
        .echo_comp = echo_comp,
        .shop_comp = shop_comp,
    });
    const info = quest_flow.buildBranchInfo(alloc.arena, assets, &ui, cond_ctx) catch |err| {
        quest_log.err("failed to build quest branch info: {t}", .{err});
        txn.respond(.{ .errorCode = .QuestDataNotExist, .QuestBranchInfo = .{} });
        return;
    };
    var changed = false;
    if (QuestUiInfo.replaceIntList(&ui.branch_timepoints_unlocked, alloc.gpa, info.UnlockTimePoints.items) catch false) changed = true;
    if (QuestUiInfo.replaceIntList(&ui.branch_groups_unlocked, alloc.gpa, info.UnlockBranchComponentsGroup.items) catch false) changed = true;
    if (changed) quest_flow.saveUi(fs, ui, alloc.arena, scene_comp.player_id) catch {};
    txn.respond(.{
        .errorCode = pb.ErrorCode.Success,
        .QuestBranchInfo = info,
    });
}

pub fn onTraceQuestRequest(
    txn: *Transaction(pb.TraceQuestRequest),
    fs: *FileSystem,
    alloc: mem.Alloc,
    io: std.Io,
    conn: *Connection,
    scene_comp: *PlayerSceneComponent,
    assets: *const Assets,
) !void {
    const quest_id = txn.message.QuestId;
    // Wire fields are renamed in the proto: TraceType(field13) is the
    // client's track action (1=track, 2=untrack) and Operate(field5) is the
    // tracking reason.
    const track_action = txn.message.TraceType;
    if (track_action != 1 and track_action != 2) {
        txn.respond(.{ .ErrorId = .ErrQuestTraceType });
        return;
    }
    if (track_action == 1 and (quest_id == 0 or assets.story.get(quest_id) == null)) {
        txn.respond(.{ .ErrorId = .QuestConfigNotExist });
        return;
    }
    var ui = quest_flow.loadUi(alloc.gpa, alloc.arena, fs, scene_comp.player_id) catch {
        txn.respond(.{ .ErrorId = .QuestDataNotExist });
        return;
    };
    defer ui.deinit(alloc.gpa);
    if (track_action == 1) {
        ui.tracked_quest_id = quest_id;
        quest_flow.saveUi(fs, ui, alloc.arena, scene_comp.player_id) catch |err| {
            quest_log.err("failed to save tracked quest: {t}", .{err});
            txn.respond(.{ .ErrorId = .QuestDataNotExist });
            return;
        };
        try conn.push(alloc.gpa, io, pb.TraceQuestNotify{ .QuestId = quest_id });
    } else {
        if (ui.tracked_quest_id == quest_id or quest_id == 0) {
            ui.tracked_quest_id = 0;
            quest_flow.saveUi(fs, ui, alloc.arena, scene_comp.player_id) catch {};
        }
    }
    txn.respond(.{ .ErrorId = .Success });
}

pub fn onQuestRedDotRequest(
    txn: *Transaction(pb.QuestRedDotRequest),
    fs: *FileSystem,
    alloc: mem.Alloc,
    io: std.Io,
    conn: *Connection,
    scene_comp: *PlayerSceneComponent,
) !void {
    const quest_id = txn.message.QuestId;
    if (quest_id == 0) {
        txn.respond(.{ .ErrorId = .ErrQuestErrTaskId });
        return;
    }
    var ui = quest_flow.loadUi(alloc.gpa, alloc.arena, fs, scene_comp.player_id) catch {
        txn.respond(.{ .ErrorId = .QuestDataNotExist });
        return;
    };
    defer ui.deinit(alloc.gpa);
    if (txn.message.Operate == 1) {
        QuestUiInfo.addUnique(&ui.red_dots, alloc.gpa, quest_id) catch {
            txn.respond(.{ .ErrorId = .QuestDataNotExist });
            return;
        };
    } else {
        QuestUiInfo.removeValue(&ui.red_dots, alloc.gpa, quest_id);
    }
    quest_flow.saveUi(fs, ui, alloc.arena, scene_comp.player_id) catch |err| {
        quest_log.err("failed to save red dot state: {t}", .{err});
        txn.respond(.{ .ErrorId = .QuestDataNotExist });
        return;
    };
    var list: std.ArrayList(i32) = .empty;
    try list.appendSlice(alloc.arena, ui.red_dots);
    try conn.push(alloc.gpa, io, pb.QuestRedDotNotify{ .QuestId = list });
    txn.respond(.{ .ErrorId = .Success });
}

pub fn onConfirmQuestResourceRequest(txn: *Transaction(pb.ConfirmQuestResourceRequest)) !void {
    txn.respond(.{ .ErrorId = .Success });
}

pub fn onSetQuestFocusModeRequest(
    txn: *Transaction(pb.SetQuestFocusModeRequest),
    fs: *FileSystem,
    alloc: mem.Alloc,
    io: std.Io,
    conn: *Connection,
    scene_comp: *PlayerSceneComponent,
    assets: *const Assets,
) !void {
    const quest_id = txn.message.QuestId;
    if (quest_id == 0 or assets.story.get(quest_id) == null) {
        txn.respond(.{ .ErrorCode = .QuestConfigNotExist });
        return;
    }
    var ui = quest_flow.loadUi(alloc.gpa, alloc.arena, fs, scene_comp.player_id) catch {
        txn.respond(.{ .ErrorCode = .QuestDataNotExist });
        return;
    };
    defer ui.deinit(alloc.gpa);
    ui.focus_quest_id = quest_id;
    quest_flow.saveUi(fs, ui, alloc.arena, scene_comp.player_id) catch |err| {
        quest_log.err("failed to save focus quest: {t}", .{err});
        txn.respond(.{ .ErrorCode = .QuestDataNotExist });
        return;
    };
    try conn.push(alloc.gpa, io, pb.FocusQuestSetNotify{
        .FocusQuestId = quest_id,
        .Reason = .Request,
    });
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn onCancelQuestFocusModeRequest(
    txn: *Transaction(pb.CancelQuestFocusModeRequest),
    fs: *FileSystem,
    alloc: mem.Alloc,
    io: std.Io,
    conn: *Connection,
    scene_comp: *PlayerSceneComponent,
) !void {
    var ui = quest_flow.loadUi(alloc.gpa, alloc.arena, fs, scene_comp.player_id) catch {
        txn.respond(.{ .ErrorCode = .Success });
        return;
    };
    defer ui.deinit(alloc.gpa);
    const quest_id = txn.message.QuestId;
    if (quest_id == 0 or ui.focus_quest_id == quest_id) {
        ui.focus_quest_id = 0;
        quest_flow.saveUi(fs, ui, alloc.arena, scene_comp.player_id) catch {};
        try conn.push(alloc.gpa, io, pb.FocusQuestChangeNotify{ .FocusQuestId = 0 });
    }
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn onAcceptFocusWaitQuestRequest(
    txn: *Transaction(pb.AcceptFocusWaitQuestRequest),
    quest_comp: *PlayerQuestComponent,
    side_quest: *PlayerSideQuestComponent,
    basic_comp: *PlayerBasicComponent,
    world_comp: *PlayerWorldComponent,
    fs: *FileSystem,
    alloc: mem.Alloc,
    io: std.Io,
    conn: *Connection,
    scene_comp: *PlayerSceneComponent,
    assets: *const Assets,
) !void {
    const quest_id = txn.message.QuestId;
    if (quest_id == 0 or assets.story.get(quest_id) == null) {
        txn.respond(.{ .ErrorCode = .QuestConfigNotExist });
        return;
    }
    var ui = quest_flow.loadUi(alloc.gpa, alloc.arena, fs, scene_comp.player_id) catch {
        txn.respond(.{ .ErrorCode = .QuestDataNotExist });
        return;
    };
    defer ui.deinit(alloc.gpa);
    const quest = assets.story.get(quest_id).?;
    if (quest.side and quest.steps.len != 0 and quest.steps[0].scene_id != 0 and
        std.mem.eql(u8, quest.distribute, "Hold") and side_quest.quest.info.current != quest.id)
    {
        if (QuestUiInfo.contains(ui.abandoned_quests, quest.id) or !quest_flow.canAcceptHeld(quest, assets, quest_comp, &side_quest.quest, basic_comp, world_comp, scene_comp.last_scene_info.instance_id)) {
            txn.respond(.{ .ErrorCode = .ErrQuestNotActiveId });
            return;
        }
        try quest_flow.acceptInteractQuest(alloc.gpa, fs, alloc.arena, side_quest, quest, scene_comp.last_scene_info.instance_id, io);
        QuestUiInfo.removeValue(&ui.offered_quests, alloc.gpa, quest_id);
        try conn.push(alloc.gpa, io, pb.QuestStateUpdateNotify{ .Reason = 2, .QuestId = quest_id });
    }
    ui.focus_quest_id = quest_id;
    quest_flow.saveUi(fs, ui, alloc.arena, scene_comp.player_id) catch {};
    try conn.push(alloc.gpa, io, pb.FocusQuestSetNotify{
        .FocusQuestId = quest_id,
        .Reason = .Request,
    });
    txn.respond(.{ .ErrorCode = .Success });
}

fn tryAcceptInteractFromEntity(
    scene: *Scene,
    quest_comp: *PlayerQuestComponent,
    side_quest: *PlayerSideQuestComponent,
    basic_comp: *const PlayerBasicComponent,
    conn: *Connection,
    fs: *FileSystem,
    assets: *const Assets,
    alloc: mem.Alloc,
    io: std.Io,
    entity_id: i64,
) bool {
    if (side_quest.quest.info.current != 0) return false;
    if (quest_comp.waiting_flow or quest_comp.finish_flow_pending) return false;
    var ui = quest_flow.loadUi(alloc.gpa, alloc.arena, fs, scene.player_id) catch return false;
    defer ui.deinit(alloc.gpa);
    const ready = quest_flow.findReadyInteractQuests(
        alloc.arena,
        assets,
        basic_comp,
        quest_comp,
        side_quest,
        &ui,
        scene.instance_id,
        null,
    ) catch return false;
    for (ready) |r| {
        if (!quest_flow.requestEntityMatches(scene, entity_id, r.giver_entity_id)) continue;
        quest_flow.acceptInteractQuest(
            alloc.gpa,
            fs,
            alloc.arena,
            side_quest,
            assets.story.get(r.quest_id).?,
            scene.instance_id,
            io,
        ) catch |err| {
            quest_log.err("failed to accept interact quest {d}: {t}", .{ r.quest_id, err });
            return false;
        };
        QuestUiInfo.removeValue(&ui.offered_quests, alloc.gpa, r.quest_id);
        quest_flow.saveUi(fs, ui, alloc.arena, scene.player_id) catch {};
        conn.push(alloc.gpa, io, pb.QuestStateUpdateNotify{
            .Reason = 2,
            .QuestId = r.quest_id,
        }) catch {};
        quest_log.info("accepted interact quest {d} from entity {d}", .{ r.quest_id, entity_id });
        return true;
    }
    return false;
}

fn resolveInteractConfigId(scene: *Scene, entity_id: i64) ?i64 {
    const slice = scene.entities.slice();
    if (scene.net_id_map.get(entity_id)) |index| {
        return @as(i64, slice.items(.config)[index].config_id);
    }
    for (slice.items(.config)) |config| {
        if (@as(i64, config.config_id) == entity_id) return entity_id;
    }
    return null;
}

fn resolveInteractNetId(scene: *Scene, entity_id: i64, config_id: i64) ?i64 {
    if (scene.net_id_map.get(entity_id) != null) return entity_id;
    const slice = scene.entities.slice();
    const configs = slice.items(.config);
    const ids = slice.items(.entity_id);
    for (configs, 0..) |config, i| {
        if (@as(i64, config.config_id) == config_id) return ids[i].net_id;
    }
    return null;
}

fn handleTeleporterInteraction(
    scene: *Scene,
    basic_comp: *const PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    conn: *Connection,
    fs: *FileSystem,
    assets: *const Assets,
    alloc: mem.Alloc,
    io: std.Io,
    entity_id: i64,
    option_index: i32,
) !bool {
    const config_id = resolveInteractConfigId(scene, entity_id) orelse return false;
    const teleporter = teleport_unlock.findTeleporterByConfig(assets, config_id, scene.instance_id) orelse return false;
    if (option_index != 0) return true;

    const unlocked = teleport_unlock.unlock(
        fs,
        conn,
        io,
        alloc,
        assets,
        scene.player_id,
        @constCast(basic_comp),
        inventory_comp,
        teleporter.Id,
    ) catch |err| {
        quest_log.warn("failed to activate teleport {d} from entity {d}: {t}", .{
            teleporter.Id,
            config_id,
            err,
        });
        return false;
    };

    const net_id = resolveInteractNetId(scene, entity_id, config_id) orelse entity_id;
    if (scene.net_id_map.get(net_id)) |index| {
        if (scene.entities.items(.state_tag)[index]) |*state| {
            if (state.beacon_tracking != null) {
                if (!unlocked and !state.beacon_tracking.?) return true;
                const active = try @import("../../logic/helpers/gameplay_tags.zig").idFromName(&assets.tables.gameplay_tag_remap, "关卡.Common.状态.激活");
                var change: pb.EntityCommonTagNotify = .{ .Id = net_id };
                try change.Tags.append(alloc.arena, .{ .TagId = state.state_tag_id, .RemoveTagIds = true });
                try change.Tags.append(alloc.arena, .{ .TagId = active });
                try conn.push(alloc.gpa, io, change);
                var tracking: pb.EnableNearbyTrackingNotify = .{};
                try tracking.EntityIds.append(alloc.arena, net_id);
                try conn.push(alloc.gpa, io, tracking);
                state.state_tag_id = active;
                state.beacon_tracking = false;
            }
        }
    }
    try conn.push(alloc.gpa, io, pb.LevelEventNotify{
        .PlayerId = basic_comp.player_id,
        .IncId = 0,
        .GameCtx = .{
            .CtxType = .NormalInteract,
            .CtxInfo = .{ .NormalInteract = .{
                .EntityCtx = .{
                    .ConfigId = @intCast(config_id),
                    .IncId = net_id,
                },
                .OptionIndex = option_index,
            } },
        },
        .TotalCount = 1,
        .StartIndex = 0,
        .EndIndex = 0,
        .NeedFinishReq = false,
    });
    return true;
}

pub fn onElevatorStateChangeRequest(
    txn: *Transaction(pb.ElevatorStateChangeRequest),
    scene: *Scene,
    quest_comp: *PlayerQuestComponent,
    assets: *const Assets,
    fs: *FileSystem,
    alloc: mem.Alloc,
) !void {
    const msg = txn.message;
    const id = resolveInteractConfigId(scene, msg.EntityId);
    if (id == null) {
        txn.respond(.{ .ErrorCode = .ErrElevatorEntityNotExit });
        return;
    }
    if (msg.Direction == 0 and scene.instance_id == 8 and quest_comp.active and
        quest_comp.interacted and !quest_comp.scene_loading)
    {
        try confirmQuestLift(scene, quest_comp, assets, fs, alloc, id.?, msg);
    }
    txn.respond(.{ .ErrorCode = .Success });
}

fn confirmQuestLift(scene: *Scene, quest_comp: *PlayerQuestComponent, assets: *const Assets, fs: *FileSystem, alloc: mem.Alloc, id: i64, msg: pb.ElevatorStateChangeRequest) !void {
    const qid = quest_comp.info.current;
    const quest = assets.story.get(qid) orelse return;
    const idx = quest_comp.info.step;
    if (idx < 0 or idx >= quest.steps.len) return;
    const step = quest.steps[@intCast(idx)];
    const lift = quest_runner.questLift(qid, step.node) orelse return;
    if (id != lift.id or msg.Floor != lift.target) return;
    if (scene.net_id_map.get(msg.EntityId)) |index| {
        if (scene.entities.items(.state_tag)[index]) |*state| state.lift_floor = msg.Floor;
    }
    if (std.mem.eql(u8, step.cond_type, "CheckEntityState")) {
        try quest_comp.info.setEntityState(alloc.gpa, lift.id, lift.state);
        try quest_runner.saveQuestInfo(fs, alloc, quest_comp);
    }
    quest_comp.interacted = false;
    quest_log.info("quest {d} lift {d} reached floor {d}", .{ qid, lift.id, msg.Floor });
}

pub fn onEntityInteractRequest(
    txn: *Transaction(pb.EntityInteractRequest),
    scene: *Scene,
    quest_comp: *PlayerQuestComponent,
    side_quest: *PlayerSideQuestComponent,
    scene_comp: *PlayerSceneComponent,
    basic_comp: *const PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    world_comp: *PlayerWorldComponent,
    dungeon_comp: *PlayerDungeonComponent,
    conn: *Connection,
    fs: *FileSystem,
    assets: *const Assets,
    events: *EventQueue,
    alloc: mem.Alloc,
    io: std.Io,
) !void {
    _ = tryAcceptInteractFromEntity(
        scene,
        quest_comp,
        side_quest,
        basic_comp,
        conn,
        fs,
        assets,
        alloc,
        io,
        txn.message.EntityId,
    );
    var ctx = buildCtx(
        scene,
        quest_comp,
        scene_comp,
        basic_comp,
        conn,
        fs,
        assets,
        events,
        alloc,
        io,
        inventory_comp,
        world_comp,
        dungeon_comp,
    );
    ctx.sibling = &side_quest.quest;
    if (try quest_runner.interactDevice(ctx, txn.message.EntityId, txn.message.OptionIndex, null)) {
        txn.respond(.{ .ErrorCode = .Success, .Interacting = false });
        return;
    }
    try quest_runner.requestQuestLift(ctx, txn.message.EntityId, txn.message.OptionIndex);
    const world_ctx: world_spawn.Ctx = .{
        .scene = scene,
        .world_comp = world_comp,
        .basic_comp = @constCast(basic_comp),
        .inventory_comp = inventory_comp,
        .conn = conn,
        .fs = fs,
        .assets = assets,
        .alloc = alloc,
        .io = io,
    };
    _ = world_spawn.onInteractOption(world_ctx, txn.message.EntityId, txn.message.OptionIndex);
    _ = handleTeleporterInteraction(
        scene,
        basic_comp,
        inventory_comp,
        conn,
        fs,
        assets,
        alloc,
        io,
        txn.message.EntityId,
        txn.message.OptionIndex,
    ) catch |err| blk: {
        std.log.scoped(.quest).warn("failed to handle teleporter interaction: {t}", .{err});
        break :blk false;
    };

    txn.respond(.{ .ErrorCode = .Success, .Interacting = false });
}

pub fn onEntitySendEventRequest(
    txn: *Transaction(pb.EntitySendEventRequest),
    scene: *Scene,
    quest_comp: *PlayerQuestComponent,
    scene_comp: *PlayerSceneComponent,
    basic_comp: *const PlayerBasicComponent,
    conn: *Connection,
    fs: *FileSystem,
    assets: *const Assets,
    events: *EventQueue,
    alloc: mem.Alloc,
    io: std.Io,
) !void {
    const ctx = buildCtx(scene, quest_comp, scene_comp, basic_comp, conn, fs, assets, events, alloc, io, null, null, null);
    const ok = try quest_runner.interactDevice(ctx, txn.message.EntityId, 0, txn.message.EventKey);
    txn.respond(.{ .ErrorCode = if (ok) .Success else .RequestParamError });
}

pub fn onTargetGearHitRequest(
    txn: *Transaction(pb.TargetGearHitRequest),
    scene: *Scene,
    quest_comp: *PlayerQuestComponent,
    scene_comp: *PlayerSceneComponent,
    basic_comp: *const PlayerBasicComponent,
    conn: *Connection,
    fs: *FileSystem,
    assets: *const Assets,
    events: *EventQueue,
    alloc: mem.Alloc,
    io: std.Io,
) !void {
    const ctx = buildCtx(scene, quest_comp, scene_comp, basic_comp, conn, fs, assets, events, alloc, io, null, null, null);
    const ok = try quest_runner.hitQuestTrap(ctx, txn.message.EntityId, txn.message.BulletId);
    txn.respond(.{ .ErrorCode = if (ok) .Success else .RequestParamError });
}

pub fn onEntityDynamicInteractRequest(
    txn: *Transaction(pb.EntityDynamicInteractRequest),
    scene: *Scene,
    quest_comp: *PlayerQuestComponent,
    side_quest: *PlayerSideQuestComponent,
    scene_comp: *PlayerSceneComponent,
    basic_comp: *const PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    world_comp: *PlayerWorldComponent,
    dungeon_comp: *PlayerDungeonComponent,
    conn: *Connection,
    fs: *FileSystem,
    assets: *const Assets,
    events: *EventQueue,
    alloc: mem.Alloc,
    io: std.Io,
) !void {
    var ctx = buildCtx(
        scene,
        quest_comp,
        scene_comp,
        basic_comp,
        conn,
        fs,
        assets,
        events,
        alloc,
        io,
        inventory_comp,
        world_comp,
        dungeon_comp,
    );
    ctx.sibling = &side_quest.quest;
    var side_ctx = buildCtx(
        scene,
        &side_quest.quest,
        scene_comp,
        basic_comp,
        conn,
        fs,
        assets,
        events,
        alloc,
        io,
        inventory_comp,
        world_comp,
        dungeon_comp,
    );
    side_ctx.side = true;
    side_ctx.sibling = quest_comp;
    const msg = txn.message;
    const ok = try quest_runner.onDynamicInteract(ctx, msg.EntityId, msg.OptionGuid) or
        try quest_runner.onDynamicInteract(side_ctx, msg.EntityId, msg.OptionGuid);
    txn.respond(.{ .ErrorCode = if (ok) .Success else .RequestParamError, .Interacting = false });
}

pub fn onHandInItemRequest(
    txn: *Transaction(pb.HandInItemRequest),
    scene: *Scene,
    quest_comp: *PlayerQuestComponent,
    side_quest: *PlayerSideQuestComponent,
    scene_comp: *PlayerSceneComponent,
    basic_comp: *const PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    world_comp: *PlayerWorldComponent,
    dungeon_comp: *PlayerDungeonComponent,
    conn: *Connection,
    fs: *FileSystem,
    assets: *const Assets,
    events: *EventQueue,
    alloc: mem.Alloc,
    io: std.Io,
) !void {
    var ctx = buildCtx(
        scene,
        quest_comp,
        scene_comp,
        basic_comp,
        conn,
        fs,
        assets,
        events,
        alloc,
        io,
        inventory_comp,
        world_comp,
        dungeon_comp,
    );
    ctx.sibling = &side_quest.quest;
    var side_ctx = buildCtx(
        scene,
        &side_quest.quest,
        scene_comp,
        basic_comp,
        conn,
        fs,
        assets,
        events,
        alloc,
        io,
        inventory_comp,
        world_comp,
        dungeon_comp,
    );
    side_ctx.side = true;
    side_ctx.sibling = quest_comp;
    const selected = if (txn.message.TreeIncId == quest_comp.info.current) ctx else side_ctx;
    const ok = try quest_runner.confirmDelivery(selected, txn.message);
    txn.respond(.{ .ErrorCode = if (ok) .Success else .RequestParamError });
}

fn loadTutorialState(gpa: std.mem.Allocator, fs: *FileSystem, player_id: i32) TutorialState {
    var scratch_state = std.heap.ArenaAllocator.init(gpa);
    defer scratch_state.deinit();
    const loaded = file_util.loadZon(
        TutorialState,
        gpa,
        scratch_state.allocator(),
        fs,
        "player/{}/{s}",
        .{ player_id, TutorialState.data_path },
    ) catch |err| blk: {
        quest_log.err("failed to load tutorial state: {t}", .{err});
        break :blk null;
    };
    return loaded orelse .{};
}

fn saveTutorialState(fs: *FileSystem, state: TutorialState, arena: std.mem.Allocator, player_id: i32) !void {
    const path = try std.fmt.allocPrint(arena, "player/{}/{s}", .{ player_id, TutorialState.data_path });
    try comp_util.saveStruct(fs, state, path, arena);
}

pub fn onTutorialInfoRequest(
    txn: *Transaction(pb.TutorialInfoRequest),
    player_id: PlayerID,
    fs: *FileSystem,
    alloc: mem.Alloc,
) !void {
    const state = loadTutorialState(alloc.gpa, fs, player_id.id);
    defer state.deinit(alloc.gpa);

    var list: std.ArrayList(pb.TutorialInfo) = .empty;
    try list.ensureTotalCapacity(alloc.arena, state.unlocked.len);
    for (state.unlocked) |entry| {
        list.appendAssumeCapacity(.{
            .Id = entry.Id,
            .CreateTime = entry.CreateTime,
            // Client reads wire field 3 as "suppress red dot" (nOs).
            .GetAward = true,
        });
    }
    txn.respond(.{ .UnlockList = list });
}

pub fn onTutorialUnlockRequest(
    txn: *Transaction(pb.TutorialUnlockRequest),
    player_id: PlayerID,
    fs: *FileSystem,
    assets: *const Assets,
    alloc: mem.Alloc,
    io: std.Io,
) !void {
    const id = txn.message.Id;
    if (assets.tables.guide_tutorial.getDataById(id) == null) {
        txn.respond(.{ .ErrorCode = .GuideTutorialConfigNotFind });
        return;
    }

    var state = loadTutorialState(alloc.gpa, fs, player_id.id);
    defer state.deinit(alloc.gpa);

    const already_unlocked = state.find(id) != null;
    const now_ms = (std.Io.Clock.real).now(io).toMilliseconds();
    const create_time: u32 = if (now_ms > 0) @intCast(@divTrunc(now_ms, 1000)) else 0;
    const entry = state.unlock(alloc.gpa, id, create_time) catch |err| {
        quest_log.err("failed to unlock tutorial {d}: {t}", .{ id, err });
        txn.respond(.{ .ErrorCode = .GuideTutorialAwardError });
        return;
    };

    if (!already_unlocked) {
        saveTutorialState(fs, state, alloc.arena, player_id.id) catch |err| {
            quest_log.err("failed to save tutorial unlock {d}: {t}", .{ id, err });
        };
    }

    txn.respond(.{
        .ErrorCode = .Success,
        .UnLockInfo = .{
            .Id = entry.Id,
            .CreateTime = entry.CreateTime,
            .GetAward = false,
        },
    });
}

pub fn onTutorialReceiveRequest(
    txn: *Transaction(pb.TutorialReceiveRequest),
    player_id: PlayerID,
    fs: *FileSystem,
    assets: *const Assets,
    inventory_comp: *PlayerInventoryComponent,
    basic_comp: *PlayerBasicComponent,
    alloc: mem.Alloc,
    io: std.Io,
) !void {
    const id = txn.message.Id;
    const config = assets.tables.guide_tutorial.getDataById(id) orelse {
        txn.respond(.{ .ErrorCode = .GuideTutorialConfigNotFind });
        return;
    };

    var state = loadTutorialState(alloc.gpa, fs, player_id.id);
    defer state.deinit(alloc.gpa);

    const entry = state.find(id) orelse {
        txn.respond(.{ .ErrorCode = .GuideTutorialNotUnlock });
        return;
    };
    if (entry.RewardClaimed) {
        txn.respond(.{ .ErrorCode = .GuideTutorialIsReceive });
        return;
    }
    if (config.DisableDropReward) {
        txn.respond(.{ .ErrorCode = .GuideTutorialAwardConfigNotFind });
        return;
    }

    var items: std.ArrayList(reward.Item) = .empty;
    try reward.resolveReward(assets, config.DropId, &items, alloc.arena);
    if (items.items.len == 0) {
        txn.respond(.{ .ErrorCode = .GuideTutorialAwardConfigNotFind });
        return;
    }

    entry.RewardClaimed = true;
    saveTutorialState(fs, state, alloc.arena, player_id.id) catch |err| {
        entry.RewardClaimed = false;
        quest_log.err("failed to save tutorial reward for {d}: {t}", .{ id, err });
        txn.respond(.{ .ErrorCode = .GuideTutorialAwardError });
        return;
    };

    var item_map: std.ArrayList(pb.MapEntry(i32, i32)) = .empty;
    for (items.items) |item| {
        if (item.id <= 0 or item.count <= 0) continue;
        try item_map.append(alloc.arena, .{ .key = item.id, .value = item.count });
        reward.grantItem(
            fs,
            txn.conn,
            io,
            alloc,
            assets,
            inventory_comp,
            basic_comp,
            item.id,
            item.count,
        ) catch |err| {
            quest_log.err("failed to grant tutorial {d} item {d}: {t}", .{ id, item.id, err });
        };
    }

    txn.respond(.{
        .ErrorCode = .Success,
        .ItemMap = item_map,
    });
}

pub fn onSubmitNodeRequest(
    txn: *Transaction(pb.SubmitNodeRequest),
    scene: *Scene,
    quest_comp: *PlayerQuestComponent,
    side_quest: *PlayerSideQuestComponent,
    scene_comp: *PlayerSceneComponent,
    basic_comp: *const PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    world_comp: *PlayerWorldComponent,
    dungeon_comp: *PlayerDungeonComponent,
    conn: *Connection,
    fs: *FileSystem,
    assets: *const Assets,
    events: *EventQueue,
    alloc: mem.Alloc,
    io: std.Io,
) !void {
    const owner = txn.message.TreeOwnerId;
    const owner_ok = owner == 0 or owner == scene.player_id or owner == quest_comp.player_id;
    const qid_opt = std.math.cast(i32, txn.message.TreeIncId);
    var error_code: pb.ErrorCode = .Success;

    if (!owner_ok or qid_opt == null or assets.story.get(qid_opt.?) == null) {
        error_code = .ErrTreeNodeNotFind;
    } else {
        const qid = qid_opt.?;
        const node_id = txn.message.NodeId;
        var outcome: quest_runner.SubmitOutcome = .not_active;

        if (quest_comp.info.current == qid) {
            var ctx = buildCtx(
                scene,
                quest_comp,
                scene_comp,
                basic_comp,
                conn,
                fs,
                assets,
                events,
                alloc,
                io,
                inventory_comp,
                world_comp,
                dungeon_comp,
            );
            ctx.sibling = &side_quest.quest;
            outcome = quest_runner.submitNode(ctx, txn.message.TreeIncId, node_id) catch |err| blk: {
                quest_log.err("failed to submit node {d} of quest {d}: {t}", .{ node_id, qid, err });
                break :blk .precondition_failed;
            };
        } else if (side_quest.quest.info.current == qid) {
            var ctx = buildCtx(
                scene,
                &side_quest.quest,
                scene_comp,
                basic_comp,
                conn,
                fs,
                assets,
                events,
                alloc,
                io,
                inventory_comp,
                world_comp,
                dungeon_comp,
            );
            ctx.side = true;
            ctx.sibling = quest_comp;
            outcome = quest_runner.submitNode(ctx, txn.message.TreeIncId, node_id) catch |err| blk: {
                quest_log.err("failed to submit side node {d} of quest {d}: {t}", .{ node_id, qid, err });
                break :blk .precondition_failed;
            };
        } else if (quest_comp.info.hasNodeHistory(qid, node_id) or side_quest.quest.info.hasNodeHistory(qid, node_id)) {
            outcome = .already_done;
        } else if (quest_runner.findNodeInQuest(assets, qid, node_id)) {
            outcome = .not_active;
        } else {
            outcome = .not_found;
        }

        error_code = switch (outcome) {
            .success, .already_done => .Success,
            .not_found => .ErrTreeNodeNotFind,
            .not_active => .ErrTreeNodeNotActive,
            .precondition_failed => .ErrPreCondition,
        };
    }

    txn.respond(.{
        .TreeIncId = txn.message.TreeIncId,
        .ErrorCode = error_code,
        .NodeId = txn.message.NodeId,
        .TreeOwnerId = owner,
    });
}
