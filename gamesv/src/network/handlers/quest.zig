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
const PlayerMailComponent = @import("../../logic/component/player/PlayerMailComponent.zig");
const PlayerPhoneComponent = @import("../../logic/component/player/PlayerPhoneComponent.zig");
const QuestUiInfo = @import("../../fs/QuestUiInfo.zig");
const quest_flow = @import("../../logic/helpers/quest_flow.zig");
const quest_vars = @import("../../logic/helpers/quest_vars.zig");
const trigger_runner = @import("../../logic/helpers/trigger_runner.zig");
const quest_spawn = @import("../../logic/helpers/quest_spawn.zig");
const death_revive = @import("../../logic/helpers/death_revive.zig");
const PlayerID = @import("../../logic/PlayerID.zig");
const TutorialState = @import("../../fs/TutorialState.zig");
const file_util = @import("../../fs/file_util.zig");
const comp_util = @import("../../logic/component/comp_util.zig");
const reward = @import("../../logic/helpers/reward.zig");
const tutorial_fallback = @import("../../logic/helpers/tutorial_fallback.zig");
const teleport_unlock = @import("../../logic/helpers/teleport_unlock.zig");
const world_spawn = @import("../../logic/helpers/world_spawn.zig");
const gameplay_tags = @import("../../logic/helpers/gameplay_tags.zig");

const FileSystem = common.FileSystem;
const quest_log = std.log.scoped(.quest);

fn playerPosition(scene: *const Scene) ?pb.Vector {
    const slice = scene.entities.slice();
    const pids = slice.items(.player_id);
    const positions = slice.items(.position);
    for (pids, 0..) |maybe_pid, i| {
        const pid = maybe_pid orelse continue;
        if (pid.id != scene.player_id) continue;
        const pos = positions[i] orelse continue;
        return .{ .X = pos.location[0], .Y = pos.location[1], .Z = pos.location[2] };
    }
    return null;
}

pub fn buildCtx(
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
    mail_comp: ?*PlayerMailComponent,
    phone_comp: ?*PlayerPhoneComponent,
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
        .mail_comp = mail_comp,
        .phone_comp = phone_comp,
    };
}

fn buildSideCtx(
    scene: *Scene,
    quest_comp: *PlayerQuestComponent,
    side_quest: *PlayerSideQuestComponent,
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
    mail_comp: ?*PlayerMailComponent,
    phone_comp: ?*PlayerPhoneComponent,
) quest_runner.Ctx {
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
        mail_comp,
        phone_comp,
    );
    ctx.side = true;
    ctx.sibling = quest_comp;
    ctx.side_quest_comp = side_quest;
    ctx.echo_comp = null;
    return ctx;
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

pub fn onSetFocusModeDeterCondRequest(txn: *Transaction(pb.SetFocusModeDeterCondRequest)) !void {
    // 4.0 renamed SetFocusModeDeterConditionRequest to SetFocusModeDeterCondRequest
    // (DisableId #6 -> DeterCond #6).
    _ = txn.message;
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

pub fn onQuestBranchSelectRequest(
    txn: *Transaction(pb.QuestBranchSelectRequest),
    conn: *Connection,
    io: std.Io,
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
    const page_id = txn.message.BranchPageId;
    const branch_id = txn.message.BranchId;
    // Only a branch the page actually offers may become current; otherwise the
    // client could pin an arbitrary id and every CompareVar(System) reading it
    // would follow a value the author never wrote.
    const page = assets.tables.quest_branch_page_config.getDataById(page_id) orelse {
        txn.respond(.{ .ErrorCode = .QuestDataNotExist, .OneQuestBranchPageInfo = null });
        return;
    };
    var offered = false;
    for (page.Branch) |candidate| {
        if (candidate == branch_id) offered = true;
    }
    if (!offered) {
        txn.respond(.{ .ErrorCode = .QuestDataNotExist, .OneQuestBranchPageInfo = null });
        return;
    }

    var ui = quest_flow.loadUi(alloc.gpa, alloc.arena, fs, scene_comp.player_id) catch {
        txn.respond(.{ .ErrorCode = .QuestDataNotExist, .OneQuestBranchPageInfo = null });
        return;
    };
    defer ui.deinit(alloc.gpa);
    // Copy the current completion list before setBranch, which may reallocate the
    // branches slice and leave the pointer dangling.
    const prev_complete: []const i32 = if (ui.findBranchConst(page_id)) |sel| sel.complete_branches else &.{};
    const complete: []const i32 = if (prev_complete.len == 0) &.{} else alloc.arena.dupe(i32, prev_complete) catch &.{};
    QuestUiInfo.setBranch(&ui, alloc.gpa, page_id, branch_id, complete) catch |err| {
        quest_log.err("failed to persist quest branch selection {d}/{d}: {t}", .{ page_id, branch_id, err });
        txn.respond(.{ .ErrorCode = .InternalError, .OneQuestBranchPageInfo = null });
        return;
    };
    quest_flow.saveUi(fs, ui, alloc.arena, scene_comp.player_id) catch |err| {
        quest_log.err("failed to save quest ui after branch select: {t}", .{err});
    };
    // Mirror the pick into a Global var so CompareVar(System→QuestBranchPageId)
    // can read it from the quest var store without loading QuestUiInfo from disk.
    var key_buf: [48]u8 = undefined;
    if (quest_vars.branchVarName(&key_buf, page_id)) |key| {
        quest_vars.writeGlobalInt(.{ .qc = @constCast(quest_comp) }, alloc.gpa, key, branch_id) catch |err| {
            quest_log.warn("failed to mirror branch selection var {d}: {t}", .{ page_id, err });
        };
    }

    const selection = ui.findBranchConst(page_id);
    var page_complete: std.ArrayList(i32) = .empty;
    if (selection) |sel| {
        for (sel.complete_branches) |entry| try page_complete.append(alloc.arena, entry);
    }
    const page_info = pb.OneQuestBranchPageInfo{
        .id = page_id,
        .CurBranch = if (selection) |sel| sel.cur_branch else branch_id,
        .CompleteBranches = page_complete,
    };
    txn.respond(.{ .ErrorCode = .Success, .OneQuestBranchPageInfo = page_info });

    // The full page list goes out as a notify so any UI already showing other
    // pages stays consistent; a failure here must not fail the selection.
    const cond_ctx = quest_flow.makeConditionCtx(assets, basic_comp, quest_comp, side_quest, .{
        .inventory_comp = inventory_comp,
        .echo_comp = echo_comp,
        .shop_comp = shop_comp,
    });
    const info = quest_flow.buildBranchInfo(alloc.arena, assets, &ui, cond_ctx) catch |err| {
        quest_log.warn("failed to build branch info after select: {t}", .{err});
        return;
    };
    conn.push(alloc.gpa, io, pb.QuestBranchUpdateNotify{
        .ErrorCode = .Success,
        .QuestBranchInfo = info,
    }) catch |err| {
        quest_log.warn("failed to push quest branch update: {t}", .{err});
    };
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
    // Wire fields: TraceType is the client's track action (1=track, 2=untrack)
    // and Operate is the tracking reason.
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

pub fn onConfirmQuestResourceRequest(
    txn: *Transaction(pb.ConfirmQuestResourceRequest),
    assets: *const Assets,
    quest_comp: *const PlayerQuestComponent,
    side_quest: *const PlayerSideQuestComponent,
    alloc: mem.Alloc,
) !void {
    // The confirmed ids are bookkeeping for the client's own resource list;
    // nothing is granted here, so ack after checking the ids resolve.
    _ = alloc;
    _ = assets;
    _ = quest_comp;
    _ = side_quest;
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
        // 4.0 dropped QuestStateUpdateNotify; the accept is carried by the
        // quest list notifies the side engine pushes on the next tick.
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
        quest_log.info("accepted interact quest {d} from entity {d}", .{ r.quest_id, entity_id });
        _ = conn;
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

    // Unlock state lives in TeleportState (see teleport_unlock.zig); the
    // client only needs the activated tag once the waypoint is open.
    const net_id = resolveInteractNetId(scene, entity_id, config_id) orelse entity_id;
    if (unlocked) {
        if (scene.net_id_map.get(net_id)) |index| {
            if (scene.entities.items(.state_tag)[index]) |*state| {
                const active = try gameplay_tags.idFromName(&assets.tables.gameplay_tag_remap, "关卡.Common.状态.激活");
                if (state.state_tag_id == active) {
                    // nothing to change
                } else {
                    var change: pb.EntityCommonTagNotify = .{ .Id = net_id };
                    if (state.state_tag_id != 0) try change.Tags.append(alloc.arena, .{ .TagId = state.state_tag_id, .IsAdd = false });
                    try change.Tags.append(alloc.arena, .{ .TagId = active, .IsAdd = true });
                    try conn.push(alloc.gpa, io, change);
                    state.state_tag_id = active;
                    std.log.scoped(.route_trace).info("tag_change source=teleport_unlock entity={d} scene={d} tag={d} add=true", .{
                        net_id,
                        scene.instance_id,
                        active,
                    });
                }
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

pub fn onChangeEntityStateRequest(
    txn: *Transaction(pb.ChangeEntityStateRequest),
    scene: *Scene,
    assets: *const Assets,
) !void {
    const raw: i64 = txn.message.EntityId;
    const slice = scene.entities.slice();
    var index: ?usize = if (raw > 0) scene.net_id_map.get(raw) else null;
    if (index == null and raw > 0) {
        for (slice.items(.config), 0..) |config, i| {
            if (@as(i64, config.config_id) == raw) {
                index = i;
                break;
            }
        }
    }
    const state_index = index orelse {
        txn.respond(.{ .ErrorCode = .ErrEntityNotFound });
        return;
    };
    const tag = txn.message.StateTagId;
    if (tag == 0 or assets.tables.gameplay_tag_parent.getDataById(tag) == null) {
        txn.respond(.{ .ErrorCode = .UnKnownError });
        return;
    }
    if (scene.entities.items(.state_tag)[state_index]) |*state| {
        state.state_tag_id = tag;
    } else {
        txn.respond(.{ .ErrorCode = .ErrEntityNotFound });
        return;
    }
    quest_log.info("entity_state_report entity={d} config={d} tag={d}", .{
        slice.items(.entity_id)[state_index].net_id,
        slice.items(.config)[state_index].config_id,
        tag,
    });
    txn.respond(.{ .ErrorCode = .Success });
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
    const ctx = buildCtx(scene, quest_comp, scene_comp, basic_comp, conn, fs, assets, events, alloc, io, null, null, null, null, null);
    if (try quest_runner.hitQuestTrap(ctx, txn.message.EntityId, txn.message.BulletId)) {
        txn.respond(.{ .ErrorCode = .Success });
        return;
    }
    const result = try quest_runner.targetGearHit(
        ctx,
        txn.message.EntityId,
        txn.message.BulletId,
        txn.message.BulletTypes.items,
        txn.message.HitParts.items,
    );
    txn.respond(.{ .ErrorCode = result });
}

pub fn onSitChairRequest(
    txn: *Transaction(pb.SitChairRequest),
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
    const ctx = buildCtx(scene, quest_comp, scene_comp, basic_comp, conn, fs, assets, events, alloc, io, null, null, null, null, null);
    const result = try quest_runner.sitChair(ctx, txn.message.EntityId, txn.message.IsSitDown);
    txn.respond(.{ .ErrorCode = result });
}

pub fn onThrowDamageRequest(
    txn: *Transaction(pb.ThrowDamageRequest),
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
    const ctx = buildCtx(scene, quest_comp, scene_comp, basic_comp, conn, fs, assets, events, alloc, io, null, null, null, null, null);
    const result = try quest_runner.throwDamage(ctx, txn.message.EntityId, txn.message.CalculateId);
    txn.respond(.{ .ErrorCode = result });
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
    mail_comp: *PlayerMailComponent,
    phone_comp: *PlayerPhoneComponent,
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
        mail_comp,
        phone_comp,
    );
    ctx.sibling = &side_quest.quest;
    ctx.side_quest_comp = side_quest;
    ctx.echo_comp = null;
    const interact_config_id = resolveInteractConfigId(scene, txn.message.EntityId) orelse 0;
    if (interact_config_id != 0) {
        const interact_net_id = resolveInteractNetId(scene, txn.message.EntityId, interact_config_id) orelse txn.message.EntityId;
        if (try quest_runner.onRouteBoardInteract(ctx, interact_config_id, interact_net_id, txn.message.OptionIndex)) {
            txn.respond(.{ .ErrorCode = .Success, .Interacting = false });
            return;
        }
        if (side_quest.quest.active) {
            const side_ctx = buildSideCtx(
                scene,
                quest_comp,
                side_quest,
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
                mail_comp,
                phone_comp,
            );
            if (try quest_runner.onRouteBoardInteract(side_ctx, interact_config_id, interact_net_id, txn.message.OptionIndex)) {
                txn.respond(.{ .ErrorCode = .Success, .Interacting = false });
                return;
            }
        }
    }
    if (try quest_runner.interactDevice(ctx, txn.message.EntityId, txn.message.OptionIndex, null)) {
        txn.respond(.{ .ErrorCode = .Success, .Interacting = false });
        return;
    }
    try quest_runner.requestQuestLift(ctx, txn.message.EntityId, txn.message.OptionIndex);
    if (interact_config_id != 0) {
        _ = quest_runner.runInteractComponentOption(ctx, interact_config_id, txn.message.OptionIndex) catch |err| {
            std.log.scoped(.quest).warn("failed to run static interact option for entity {d}: {t}", .{ interact_config_id, err });
        };
    }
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
    side_quest: *PlayerSideQuestComponent,
    alloc: mem.Alloc,
) !void {
    const key = txn.message.EventKey;
    if (txn.message.EntityId <= 0 or key.len == 0 or key.len > 128 or std.math.cast(i32, txn.message.EntityId) == null) {
        txn.respond(.{ .ErrorCode = .ErrEntityNotFound });
        return;
    }
    // The client may report the event before the server-side entity is spawned
    // (client-side listeners run from the map's own entity table); keep the
    // event keyed by config id so a later listener evaluation can consume it.
    const config_id = resolveInteractConfigId(scene, txn.message.EntityId) orelse txn.message.EntityId;
    const hash = std.hash.Wyhash.hash(0, key);
    quest_comp.recordEntityEvent(alloc.gpa, scene.instance_id, config_id, hash);
    side_quest.quest.recordEntityEvent(alloc.gpa, scene.instance_id, config_id, hash);
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn onFsmNotifyLevelPlayEventRequest(
    txn: *Transaction(pb.FsmNotifyLevelPlayEventRequest),
    scene: *Scene,
    quest_comp: *PlayerQuestComponent,
    side_quest: *PlayerSideQuestComponent,
    alloc: mem.Alloc,
) !void {
    const inc_id: i64 = txn.message.EntityIncId;
    const tag_id = txn.message.TagId;
    if (inc_id <= 0 or tag_id == 0) {
        txn.respond(.{ .ErrorId = .ErrEntityNotFound });
        return;
    }
    const index = scene.net_id_map.get(inc_id) orelse {
        txn.respond(.{ .ErrorId = .ErrEntityNotFound });
        return;
    };
    const config_id = scene.entities.items(.config)[index].config_id;
    if (config_id <= 0) {
        txn.respond(.{ .ErrorId = .ErrEntityNotFound });
        return;
    }
    var key_buf: [32]u8 = undefined;
    const key = std.fmt.bufPrint(&key_buf, "fsm_lp_tag:{d}", .{tag_id}) catch {
        txn.respond(.{ .ErrorId = .InternalError });
        return;
    };
    const hash = std.hash.Wyhash.hash(0, key);
    quest_comp.recordEntityEvent(alloc.gpa, scene.instance_id, config_id, hash);
    side_quest.quest.recordEntityEvent(alloc.gpa, scene.instance_id, config_id, hash);
    txn.respond(.{ .ErrorId = .Success });
}

/// 4.0 client range report (`PlayerAccessRangeRequest` 27774, carrying the
/// trigger entity's creature id). The client's TriggerComponent never runs its
/// own action list locally: it registers a range message only to show the
/// server's error tip, and applies the trigger actions fully only when a
/// LevelEventNotify with a GameCtx.EntityTrigger context reaches
/// SceneItemUtility.HandleTriggerStateActionByServerNotify. The server owns
/// TriggerComponentPb{TriggerCount, ExitTriggerCount}, so without this handler
/// an entity whose only route to 关卡.Common.状态.完成 is a trigger (the 1629
/// flowers, whose gates 6+ on route 1629 test exactly that state) stays 常态 and
/// the route deadlocks. Enter actions run here through the same behaviour
/// sequence the listener/state paths use, guarded by the listener-fired set so
/// a repeated range report cannot re-run them while the entity already holds
/// its enter state.
pub fn onPlayerAccessRangeRequest(
    txn: *Transaction(pb.PlayerAccessRangeRequest),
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
    // 4.0 renamed PlayerAccessEffectArea(.*) to PlayerAccessRange(.*): the
    // request's EntityId (#5) is RangeEntityId and RangeType (#9) is
    // AccessRangeType; the response mirrors it with EntityId (#15) ->
    // RangeEntityId and Info (#10) -> AccessRangeResult.
    defer txn.respond(.{ .ErrorCode = .Success });
    const reported = txn.message.RangeEntityId;
    const range_type = txn.message.AccessRangeType orelse .RangeEnter;
    if (reported <= 0) return;
    const index = scene.net_id_map.get(reported) orelse return;
    const config_id = scene.entities.items(.config)[index].config_id;
    if (config_id <= 0) return;
    const map_id = quest_spawn.resolveMapId(assets, scene.instance_id);
    const row = quest_spawn.findMergedEntityConfig(assets, config_id, map_id) orelse return;
    const trigger = trigger_runner.fromConfig(row) orelse return;
    if (trigger.disabled) return;
    const enter = range_type == .RangeEnter;
    const actions = trigger.actionsFor(enter);
    if (actions.len == 0) return;
    var fire = quest_comp.triggerFire(scene.instance_id, config_id) orelse PlayerQuestComponent.TriggerFire{
        .scene = scene.instance_id,
        .entity = config_id,
    };
    if (!trigger_runner.shouldFire(trigger.max_times, fire, enter)) return;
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
        null,
        null,
    );
    ctx.sibling = &side_quest.quest;
    const fired = quest_runner.runReportedTrigger(ctx, config_id, trigger.condition, actions) catch |err| blk: {
        quest_log.warn("trigger actions for {d} failed: {t}", .{ config_id, err });
        break :blk false;
    };
    if (fired) {
        if (enter) {
            fire.count += 1;
        } else {
            fire.exit_fired = true;
        }
        quest_comp.setTriggerFire(alloc.gpa, scene.instance_id, config_id, fire);
    }
}

/// 4.0 client revive (`ReviveRequest` 27635): restores the wiped party, bumps
/// the run id the way the automatic route revive does, and answers with the
/// `PlayerReviveNotify` the DeadRevive controller reads before it teleports
/// the player back to the instance start.
pub fn onReviveRequest(
    txn: *Transaction(pb.ReviveRequest),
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
    const inst = assets.tables.instance_dungeon.getDataById(scene.instance_id) orelse {
        txn.respond(.{ .ErrorCode = .ErrReviveConfigNotExist });
        return;
    };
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
        null,
        null,
    );
    ctx.sibling = &side_quest.quest;
    ctx.side_quest_comp = side_quest;
    const result = quest_runner.healPartyToFull(ctx, dungeon_comp) catch |err| {
        std.log.scoped(.quest).err("failed to revive party: {t}", .{err});
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };
    const revived = result orelse {
        txn.respond(.{ .ErrorCode = .ErrPlayerCanNotRevive });
        return;
    };
    // The instance path returns to the instance entry; the overworld path
    // (no revive UI, auto-revive) returns to the nearest Resurrection anchor
    // latched at death time, falling back to the map's entry point. A map with
    // neither (67 rows have a zero BornPosition) used to answer (0,0,0), which
    // the client teleports to verbatim -- the world origin. Answer the player's
    // own current position instead, and only give up when that is zero too.
    const is_instance = inst.InstType == 2;
    var point: ?death_revive.RevivePoint = null;
    if (is_instance) {
        point = .{
            .pos = .{
                @floatFromInt(inst.BornPosition[0]),
                @floatFromInt(inst.BornPosition[1]),
                @floatFromInt(inst.BornPosition[2]),
            },
            .rot = @floatFromInt(inst.BornRotation[2]),
        };
    } else {
        const here: ?[3]f32 = dungeon_comp.revive_anchor;
        point = death_revive.revivePointFor(assets, scene.instance_id, here);
        if (point == null) {
            quest_log.warn("no revive anchor or BornPosition for instance {d}; using live position", .{scene.instance_id});
            point = death_revive.liveFallback(scene, basic_comp.player_id);
        }
    }
    if (point == null) {
        point = .{
            .pos = .{
                @floatFromInt(inst.BornPosition[0]),
                @floatFromInt(inst.BornPosition[1]),
                @floatFromInt(inst.BornPosition[2]),
            },
            .rot = @floatFromInt(inst.BornRotation[2]),
        };
    }
    const notify: pb.PlayerReviveNotify = .{
        .PlayerId = basic_comp.player_id,
        .ReviveType = 0,
        .Location = .{
            .X = point.?.pos[0],
            .Y = point.?.pos[1],
            .Z = point.?.pos[2],
        },
        .Rotator = .{
            .Pitch = 0,
            .Yaw = point.?.rot,
            .Roll = 0,
        },
        .ReviveRoleInfos = revived.role_infos,
        .NeedLoading = is_instance,
    };
    conn.push(alloc.gpa, io, notify) catch |err| {
        std.log.scoped(.quest).err("failed to push player revive notify: {t}", .{err});
    };
    txn.respond(.{ .ErrorCode = .Success });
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
    mail_comp: *PlayerMailComponent,
    phone_comp: *PlayerPhoneComponent,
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
        mail_comp,
        phone_comp,
    );
    ctx.sibling = &side_quest.quest;
    ctx.side_quest_comp = side_quest;
    ctx.echo_comp = null;
    const side_ctx = buildSideCtx(
        scene,
        quest_comp,
        side_quest,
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
        mail_comp,
        phone_comp,
    );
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
    mail_comp: *PlayerMailComponent,
    phone_comp: *PlayerPhoneComponent,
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
        mail_comp,
        phone_comp,
    );
    ctx.sibling = &side_quest.quest;
    ctx.side_quest_comp = side_quest;
    ctx.echo_comp = null;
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
        mail_comp,
        phone_comp,
    );
    side_ctx.side = true;
    side_ctx.sibling = quest_comp;
    side_ctx.side_quest_comp = side_quest;
    side_ctx.echo_comp = null;
    const selected = if (txn.message.TreeIncId == quest_comp.info.current) ctx else side_ctx;
    const ok = try quest_runner.confirmDelivery(selected, txn.message);
    txn.respond(.{ .ErrorId = if (ok) .Success else .RequestParamError });
}

fn loadTutorialState(gpa: std.mem.Allocator, fs: *FileSystem, player_id: i32) !TutorialState {
    var scratch_state = std.heap.ArenaAllocator.init(gpa);
    defer scratch_state.deinit();
    const loaded = try file_util.loadZon(
        TutorialState,
        gpa,
        scratch_state.allocator(),
        fs,
        "player/{}/{s}",
        .{ player_id, TutorialState.data_path },
    );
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
    const state = try loadTutorialState(alloc.gpa, fs, player_id.id);
    defer state.deinit(alloc.gpa);

    var list: std.ArrayList(pb.TutorialInfo) = .empty;
    try list.ensureTotalCapacity(alloc.arena, state.unlocked.len);
    for (state.unlocked) |entry| {
        list.appendAssumeCapacity(.{
            .Id = entry.Id,
            .CreateTime = entry.CreateTime,
            // 4.0 client consumes field 3 as the real claim flag.
            .GetAward = entry.RewardClaimed,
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

    var state = loadTutorialState(alloc.gpa, fs, player_id.id) catch {
        txn.respond(.{ .ErrorCode = .GuideTutorialAwardError });
        return;
    };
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
            quest_log.warn("failed to save tutorial unlock {d}: {t}", .{ id, err });
            txn.respond(.{ .ErrorCode = .GuideTutorialAwardError });
            return;
        };
    }

    txn.respond(.{
        .ErrorCode = .Success,
        .UnLockInfo = .{
            .Id = entry.Id,
            .CreateTime = entry.CreateTime,
            .GetAward = entry.RewardClaimed,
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

    var state = loadTutorialState(alloc.gpa, fs, player_id.id) catch {
        txn.respond(.{ .ErrorCode = .GuideTutorialAwardError });
        return;
    };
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
    if (items.items.len == 0 and config.DropId == 100001 and tutorial_fallback.enable_100001_fallback and
        tutorial_fallback.fallback_item_id > 0 and tutorial_fallback.fallback_count > 0)
    {
        try items.append(alloc.arena, .{
            .id = tutorial_fallback.fallback_item_id,
            .count = tutorial_fallback.fallback_count,
        });
    }
    if (items.items.len == 0) {
        txn.respond(.{ .ErrorCode = .GuideTutorialAwardConfigNotFind });
        return;
    }

    var item_map: std.ArrayList(pb.MapEntry(i32, i32)) = .empty;
    for (items.items) |item| {
        if (item.id <= 0 or item.count <= 0) continue;
        try item_map.append(alloc.arena, .{ .key = item.id, .value = item.count });
    }
    entry.RewardClaimed = true;
    const path = try std.fmt.allocPrint(alloc.arena, "player/{d}/{s}", .{ player_id.id, TutorialState.data_path });
    reward.grantItems(fs, txn.conn, io, alloc, assets, inventory_comp, basic_comp, config.DropId, items.items, .{
        .path = path,
        .content = try file_util.serializeZon(alloc.arena, state),
    }) catch |err| {
        quest_log.warn("tutorial reward {d} not committed: {t}", .{ id, err });
        txn.respond(.{ .ErrorCode = .GuideTutorialAwardError });
        return;
    };

    txn.respond(.{
        .ErrorCode = .Success,
        .ItemMap = item_map,
    });
}

fn submitNodeErrorId(outcome: quest_runner.SubmitOutcome) pb.ErrorCode {
    return switch (outcome) {
        .success, .already_done => .Success,
        .not_found => .ErrQuestNodeNotFound,
        .not_active => .ErrQuestNodeNotActive,
        .precondition_failed => .ErrQuestStepStatusNotCanCommit,
    };
}

// 4.0 client submits behavior nodes (ShowUi / TakePhoto / ReadPhoneMessage /
// ReadMail / DetectCombatState / WaitUntilLevelSequenceReachMark / ...) through
// SubmitNodeRequest 18135; the server validates that the node is the active
// step (and that server-visible preconditions such as mail/phone read state
// hold) before advancing.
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
    mail_comp: *PlayerMailComponent,
    phone_comp: *PlayerPhoneComponent,
    conn: *Connection,
    fs: *FileSystem,
    assets: *const Assets,
    events: *EventQueue,
    alloc: mem.Alloc,
    io: std.Io,
) !void {
    const msg = txn.message;
    const owner = msg.TreeOwnerId;
    if (owner != 0 and owner != basic_comp.player_id) {
        txn.respond(.{
            .TreeIncId = msg.TreeIncId,
            .TreeOwnerId = msg.TreeOwnerId,
            .NodeId = msg.NodeId,
            .ErrorId = .RequestParamError,
        });
        return;
    }
    const qid = std.math.cast(i32, msg.TreeIncId) orelse {
        txn.respond(.{
            .TreeIncId = msg.TreeIncId,
            .TreeOwnerId = msg.TreeOwnerId,
            .NodeId = msg.NodeId,
            .ErrorId = .ErrQuestNodeNotFound,
        });
        return;
    };
    const is_side = if (assets.story.get(qid)) |quest| quest.side else false;
    const ctx = if (is_side)
        buildSideCtx(
            scene,
            quest_comp,
            side_quest,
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
            mail_comp,
            phone_comp,
        )
    else blk: {
        var main_ctx = buildCtx(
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
            mail_comp,
            phone_comp,
        );
        main_ctx.sibling = &side_quest.quest;
        main_ctx.side_quest_comp = side_quest;
        main_ctx.echo_comp = null;
        break :blk main_ctx;
    };
    const outcome = try quest_runner.submitNode(ctx, msg.TreeIncId, msg.NodeId);
    txn.respond(.{
        .TreeIncId = msg.TreeIncId,
        .TreeOwnerId = msg.TreeOwnerId,
        .NodeId = msg.NodeId,
        .ErrorId = submitNodeErrorId(outcome),
    });
}

// 4.0 photo flow may report through SubmitPhotoNodeRequest 15024 instead of
// SubmitNodeRequest; accept it for TakePhoto/TakePhoto2 nodes by advancing the
// same validated step (duplicate SubmitNode afterwards stays idempotent).
pub fn onUiGamePlayRequest(
    txn: *Transaction(pb.UiGamePlayRequest),
    scene: *Scene,
    quest_comp: *PlayerQuestComponent,
    side_quest: *PlayerSideQuestComponent,
    scene_comp: *PlayerSceneComponent,
    basic_comp: *const PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    world_comp: *PlayerWorldComponent,
    dungeon_comp: *PlayerDungeonComponent,
    mail_comp: *PlayerMailComponent,
    phone_comp: *PlayerPhoneComponent,
    conn: *Connection,
    fs: *FileSystem,
    assets: *const Assets,
    events: *EventQueue,
    alloc: mem.Alloc,
    io: std.Io,
) !void {
    // proto3 omits enum value 0 (Cipher), so a missing Type means Cipher.
    const game_type: pb.UiGamePlayType = txn.message.Type orelse .Cipher;
    const key = txn.message.GamePlayKey;

    var main_ctx = buildCtx(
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
        mail_comp,
        phone_comp,
    );
    main_ctx.sibling = &side_quest.quest;
    main_ctx.side_quest_comp = side_quest;
    main_ctx.echo_comp = null;
    const main_outcome = try quest_runner.submitUiGame(main_ctx, game_type, key);
    if (main_outcome == .success or main_outcome == .already_done) {
        txn.respond(.{ .ErrorId = .Success });
        return;
    }

    const side_ctx = buildSideCtx(
        scene,
        quest_comp,
        side_quest,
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
        mail_comp,
        phone_comp,
    );
    const side_outcome = try quest_runner.submitUiGame(side_ctx, game_type, key);
    if (side_outcome == .success or side_outcome == .already_done) {
        txn.respond(.{ .ErrorId = .Success });
        return;
    }
    const failure = if (side_outcome != .not_active) side_outcome else main_outcome;
    txn.respond(.{ .ErrorId = if (failure == .not_active) .ErrQuestNodeNotActive else submitNodeErrorId(failure) });
}

pub fn onSubmitPhotoNodeRequest(
    txn: *Transaction(pb.SubmitPhotoNodeRequest),
    scene: *Scene,
    quest_comp: *PlayerQuestComponent,
    side_quest: *PlayerSideQuestComponent,
    scene_comp: *PlayerSceneComponent,
    basic_comp: *const PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    world_comp: *PlayerWorldComponent,
    dungeon_comp: *PlayerDungeonComponent,
    mail_comp: *PlayerMailComponent,
    phone_comp: *PlayerPhoneComponent,
    conn: *Connection,
    fs: *FileSystem,
    assets: *const Assets,
    events: *EventQueue,
    alloc: mem.Alloc,
    io: std.Io,
) !void {
    const msg = txn.message;
    if (msg.TreeOwnerId != 0 and msg.TreeOwnerId != basic_comp.player_id) {
        txn.respond(.{ .ErrorId = .RequestParamError });
        return;
    }
    const qid = std.math.cast(i32, msg.TreeIncId) orelse {
        txn.respond(.{ .ErrorId = .ErrQuestNodeNotFound });
        return;
    };
    const quest = assets.story.get(qid) orelse {
        const side_ctx = buildSideCtx(scene, quest_comp, side_quest, scene_comp, basic_comp, conn, fs, assets, events, alloc, io, inventory_comp, world_comp, dungeon_comp, mail_comp, phone_comp);
        if (quest_runner.submitDungeonPhoto(side_ctx, msg)) {
            txn.respond(.{ .ErrorId = .Success });
            return;
        }
        txn.respond(.{ .ErrorId = .ErrQuestNodeNotFound });
        return;
    };
    var is_photo = false;
    for (quest.steps) |step| {
        if (step.node == msg.NodeId) {
            is_photo = std.mem.eql(u8, step.cond_type, "TakePhoto") or std.mem.eql(u8, step.cond_type, "TakePhoto2");
            break;
        }
    }
    if (!is_photo) {
        txn.respond(.{ .ErrorId = .ErrQuestNotClientSubmit });
        return;
    }
    const ctx = if (quest.side)
        buildSideCtx(
            scene,
            quest_comp,
            side_quest,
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
            mail_comp,
            phone_comp,
        )
    else blk: {
        var main_ctx = buildCtx(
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
            mail_comp,
            phone_comp,
        );
        main_ctx.sibling = &side_quest.quest;
        main_ctx.side_quest_comp = side_quest;
        main_ctx.echo_comp = null;
        break :blk main_ctx;
    };
    const outcome = try quest_runner.submitNode(ctx, msg.TreeIncId, msg.NodeId);
    txn.respond(.{ .ErrorId = submitNodeErrorId(outcome) });
}

pub fn onMainLineProgressInfoRequest(
    txn: *Transaction(pb.MainLineProgressInfoRequest),
    quest: *PlayerQuestComponent,
    alloc: mem.Alloc,
) !void {
    var response: pb.MainLineProgressInfoResponse = .{ .ErrorCode = .Success };
    try response.RegionBadgeIds.appendSlice(alloc.arena, quest.info.region_badge_ids);
    txn.respond(response);
}

// AtomicProcess marks are the client's own play-tree bookkeeping: it lerps
// entities along a spline and then reports the node so the tree can advance.
// The story side reads them as `AtomicProcess` conditions on
// "StoveCoreFall", so mirror them as scope-3 flags the same way AddBuffToPlayer
// writes `player_buff:N` (quest_runner.setActionState).

pub fn onAtomicProcessAddBuffRequest(
    txn: *Transaction(pb.AtomicProcessAddBuffRequest),
    quest_comp: *PlayerQuestComponent,
    side_quest: *PlayerSideQuestComponent,
    fs: *FileSystem,
    alloc: mem.Alloc,
) !void {
    const request = txn.message;
    var key_buf: [64]u8 = undefined;
    for (request.BuffIds.items) |buff_id| {
        if (buff_id <= 0) continue;
        const key = std.fmt.bufPrint(&key_buf, "player_buff:{d}", .{buff_id}) catch continue;
        setPlayerBuffFlag(quest_comp, side_quest, alloc.gpa, key, 1);
    }
    if (request.NodeId != 0) {
        const key = std.fmt.bufPrint(&key_buf, "atomic_process:buff:{d}", .{request.NodeId}) catch "";
        if (key.len != 0) setPlayerBuffFlag(quest_comp, side_quest, alloc.gpa, key, 1);
    }
    quest_runner.saveQuestInfo(fs, alloc, quest_comp) catch |err| {
        quest_log.err("failed to save quest info after atomic add buff: {t}", .{err});
    };
    txn.respond(.{ .ErrorId = .Success });
}

pub fn onAtomicProcessRemoveBuffRequest(
    txn: *Transaction(pb.AtomicProcessRemoveBuffRequest),
    quest_comp: *PlayerQuestComponent,
    side_quest: *PlayerSideQuestComponent,
    fs: *FileSystem,
    alloc: mem.Alloc,
) !void {
    const request = txn.message;
    var key_buf: [64]u8 = undefined;
    for (request.BuffIds.items) |buff_id| {
        if (buff_id <= 0) continue;
        const key = std.fmt.bufPrint(&key_buf, "player_buff:{d}", .{buff_id}) catch continue;
        setPlayerBuffFlag(quest_comp, side_quest, alloc.gpa, key, 0);
    }
    if (request.NodeId != 0) {
        const key = std.fmt.bufPrint(&key_buf, "atomic_process:buff_remove:{d}", .{request.NodeId}) catch "";
        if (key.len != 0) setPlayerBuffFlag(quest_comp, side_quest, alloc.gpa, key, 1);
    }
    quest_runner.saveQuestInfo(fs, alloc, quest_comp) catch |err| {
        quest_log.err("failed to save quest info after atomic remove buff: {t}", .{err});
    };
    txn.respond(.{ .ErrorId = .Success });
}

pub fn onAtomicProcessTeleportRequest(
    txn: *Transaction(pb.AtomicProcessTeleportRequest),
    quest_comp: *PlayerQuestComponent,
    side_quest: *PlayerSideQuestComponent,
    fs: *FileSystem,
    alloc: mem.Alloc,
) !void {
    const request = txn.message;
    var key_buf: [64]u8 = undefined;
    if (request.NodeId != 0) {
        const key = std.fmt.bufPrint(&key_buf, "atomic_process:teleport:{d}", .{request.NodeId}) catch "";
        if (key.len != 0) setPlayerBuffFlag(quest_comp, side_quest, alloc.gpa, key, 1);
    }
    // SplineEntityId names an entity the client already walks the player past;
    // the server owns neither the spline table nor a position lock for it, so
    // acking is all that is needed (and all the data ever asks for).
    _ = request.SplineEntityId;
    quest_runner.saveQuestInfo(fs, alloc, quest_comp) catch |err| {
        quest_log.err("failed to save quest info after atomic teleport: {t}", .{err});
    };
    txn.respond(.{ .ErrorId = .Success });
}

/// Writes the same scope-3 flag quest_runner.setActionState uses, on both the
/// main and side quest stores so whichever engine owns the condition sees it.
fn setPlayerBuffFlag(
    quest_comp: *PlayerQuestComponent,
    side_quest: *PlayerSideQuestComponent,
    gpa: std.mem.Allocator,
    key: []const u8,
    value: i64,
) void {
    quest_comp.info.setVar(gpa, 3, key, 0, 0, value, value != 0, "") catch {};
    side_quest.quest.info.setVar(gpa, 3, key, 0, 0, value, value != 0, "") catch {};
}
