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

const FileSystem = common.FileSystem;
const log = std.log.scoped(.bt_extra);

// The client's GeneralLogicTree controller issues these RPCs on paths this
// server otherwise never sees. None of the ids is in the client timeout
// whitelist (LoginController.InitCanTimerOutMessage), so a missing reply never
// times out: the callback simply never runs and the behaviour node stays stuck.
// Responses carry a single int32 error code on the wire.
//
// Two of them are real node-submit barriers and go through the same quest
// runner path as SubmitNodeRequest / SubmitAwakeAndLoadEntityRequest:
//   17328 SubmitWalkingPatternNodeRequest  (child-quest WalkingPattern node)
//   29936 SubmitFailedNodeRequest          (QuestFailed node after stalk fail)
//
// The rest key off behaviour-tree features this server does not model: no
// sneaking system, no tree timers, no rollback snapshots, no occupation
// resources, no ActionOpenSystemBoardNotify push (21125 is never sent, so
// 24936 can never be raised). Their client callbacks only read the error code,
// so answering ErrPreCondition is honest -- it does not claim success for
// work that did not happen -- while still releasing the RPC.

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

fn errorCode(outcome: quest_runner.SubmitOutcome) pb.ErrorCode {
    return switch (outcome) {
        .success, .already_done => .Success,
        .not_found => .ErrTreeNodeNotFind,
        .not_active => .ErrTreeNodeNotActive,
        .precondition_failed => .ErrPreCondition,
    };
}

fn currentStepMatches(assets: *const Assets, info: *const @import("../../fs/QuestInfo.zig"), node_id: i32) bool {
    const quest = assets.story.get(info.current) orelse return false;
    if (info.step < 0 or info.step >= quest.steps.len) return false;
    return quest.steps[@intCast(info.step)].node == node_id;
}

// Same shape as onSubmitNodeRequest: run the submit on whichever quest
// component owns the tree, else fall back to the history answers.
fn submitTree(
    tree_inc: i64,
    node_id: i32,
    owner: i32,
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
) quest_runner.SubmitOutcome {
    const owner_ok = owner == 0 or owner == scene.player_id or owner == quest_comp.player_id;
    const qid_opt = std.math.cast(i32, tree_inc);
    if (!owner_ok or qid_opt == null or assets.story.get(qid_opt.?) == null) {
        return .not_found;
    }
    const qid = qid_opt.?;

    if (quest_comp.info.current == qid) {
        var ctx = buildCtx(scene, quest_comp, scene_comp, basic_comp, conn, fs, assets, events, alloc, io, inventory_comp, world_comp, dungeon_comp);
        ctx.sibling = &side_quest.quest;
        return quest_runner.submitNode(ctx, tree_inc, node_id) catch |err| blk: {
            log.err("submit node {d} of quest {d}: {t}", .{ node_id, qid, err });
            break :blk quest_runner.SubmitOutcome.precondition_failed;
        };
    }
    if (side_quest.quest.info.current == qid) {
        var ctx = buildCtx(scene, &side_quest.quest, scene_comp, basic_comp, conn, fs, assets, events, alloc, io, inventory_comp, world_comp, dungeon_comp);
        ctx.side = true;
        ctx.sibling = quest_comp;
        return quest_runner.submitNode(ctx, tree_inc, node_id) catch |err| blk: {
            log.err("submit side node {d} of quest {d}: {t}", .{ node_id, qid, err });
            break :blk quest_runner.SubmitOutcome.precondition_failed;
        };
    }
    if (quest_comp.info.hasNodeHistory(qid, node_id) or side_quest.quest.info.hasNodeHistory(qid, node_id)) {
        return .already_done;
    }
    if (quest_runner.findNodeInQuest(assets, qid, node_id)) return .not_active;
    return .not_found;
}

// 17328: the WalkingPattern child node submits itself once the player has
// walked the spline segment. Progress is informational only; the submit path
// is the same barrier as SubmitNodeRequest.
pub fn onSubmitWalkingPatternNodeRequest(
    txn: *Transaction(pb.SubmitWalkingPatternNodeRequest),
    scene_opt: *?Scene,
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
    const scene = &(scene_opt.* orelse {
        log.debug("walking pattern submit without scene tree_inc={d} node={d}", .{ txn.message.TreeIncId, txn.message.NodeId });
        txn.respond(.{ .ErrorCode = .ErrTreeNodeNotActive });
        return;
    });
    const outcome = submitTree(
        txn.message.TreeIncId,
        txn.message.NodeId,
        txn.message.TreeOwnerId,
        scene,
        quest_comp,
        side_quest,
        scene_comp,
        basic_comp,
        inventory_comp,
        world_comp,
        dungeon_comp,
        conn,
        fs,
        assets,
        events,
        alloc,
        io,
    );
    log.debug("walking pattern node {s} tree_inc={d} node={d} progress={d}", .{
        @tagName(outcome), txn.message.TreeIncId, txn.message.NodeId, txn.message.Progress,
    });
    txn.respond(.{ .ErrorCode = errorCode(outcome) });
}

// 29936: raised by QuestFailedBehaviourNode after the entity-alert (stalk)
// condition fires. This is NOT a node submit: the client raised it because the
// node just failed, and later asks 18051 to give that node up so the tree can
// restart. Submit semantics would complete the failed node and march the step
// forward (the quest continues as if the failure succeeded), so it only
// records the failed node after checking it really is the current step.
pub fn onSubmitFailedNodeRequest(
    txn: *Transaction(pb.SubmitFailedNodeRequest),
    scene_opt: *?Scene,
    quest_comp: *PlayerQuestComponent,
    side_quest: *PlayerSideQuestComponent,
    assets: *const Assets,
) !void {
    const scene = &(scene_opt.* orelse {
        log.debug("failed-node submit without scene tree_inc={d} node={d}", .{ txn.message.TreeIncId, txn.message.NodeId });
        txn.respond(.{ .ErrorCode = .ErrTreeNodeNotActive });
        return;
    });
    const quest = activeQuestFor(&txn.message.TreeOwnerId, txn.message.TreeIncId, scene, quest_comp, side_quest, assets) orelse {
        txn.respond(.{ .ErrorCode = .ErrTreeNodeNotFind });
        return;
    };
    if (quest.info.hasNodeHistory(quest.info.current, txn.message.NodeId)) {
        txn.respond(.{ .ErrorCode = .Success });
        return;
    }
    if (!currentStepMatches(assets, &quest.info, txn.message.NodeId)) {
        txn.respond(.{ .ErrorCode = .ErrTreeNodeNotActive });
        return;
    }
    quest.failed_node = txn.message.NodeId;
    log.info("quest {d} node {d} reported failed", .{ quest.info.current, txn.message.NodeId });
    txn.respond(.{ .ErrorCode = .Success });
}

// Only the step the player is actually on can fail; a stale or forged node id
// must not produce a give-up point.
fn activeQuestFor(
    owner: *const i32,
    tree_inc: i64,
    scene: *Scene,
    quest_comp: *PlayerQuestComponent,
    side_quest: *PlayerSideQuestComponent,
    assets: *const Assets,
) ?*PlayerQuestComponent {
    const owner_ok = owner.* == 0 or owner.* == scene.player_id or owner.* == quest_comp.player_id;
    const qid = std.math.cast(i32, tree_inc) orelse return null;
    if (!owner_ok or assets.story.get(qid) == null) return null;
    if (quest_comp.info.current == qid and quest_comp.active) return quest_comp;
    if (side_quest.quest.info.current == qid and side_quest.quest.active) return &side_quest.quest;
    return null;
}

// 19327 / 28680: the client pushes its countdown display to the server. This
// server drives step deadlines from StoryPlan step.timer itself (step_deadline_ms
// in quest_runner), so the mirrored key is accepted and dropped.
pub fn onBehaviorTreeSetTimerRequest(
    txn: *Transaction(pb.BehaviorTreeSetTimerRequest),
    assets: *const Assets,
) !void {
    const owner_valid = txn.message.TreeIncId == 0 or
        std.math.cast(i32, txn.message.TreeIncId) != null and assets.story.get(@intCast(txn.message.TreeIncId)) != null;
    if (!owner_valid) {
        txn.respond(.{ .ErrorCode = .ErrTreeNodeNotFind });
        return;
    }
    log.debug("bt timer set key={s} mode={d} duration={d} tree_inc={d} node={d}", .{
        txn.message.TimerKey, txn.message.TimerMode, txn.message.TimerDuration,
        txn.message.TreeIncId, txn.message.NodeId,
    });
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn onBehaviorTreeTimerEndRequest(
    txn: *Transaction(pb.BehaviorTreeTimerEndRequest),
    assets: *const Assets,
) !void {
    const owner_valid = txn.message.TreeIncId == 0 or
        std.math.cast(i32, txn.message.TreeIncId) != null and assets.story.get(@intCast(txn.message.TreeIncId)) != null;
    if (!owner_valid) {
        txn.respond(.{ .ErrorCode = .ErrTreeNodeNotFind });
        return;
    }
    log.debug("bt timer end key={s} tree_inc={d}", .{ txn.message.TimerKey, txn.message.TreeIncId });
    txn.respond(.{ .ErrorCode = .Success });
}

// 15909 / 27089: sneaking. The server has no sneak system (no 20617 push, no
// sneak handler frame), so InSneak state cannot be corroborated. This is not
// a node submit (the client's callback only reads the code), and every code
// outside the client's accepted list pops an error tip, so it acknowledges the
// report after confirming the tree exists.
pub fn onBehaviorTreeSneakReportRequest(
    txn: *Transaction(pb.BehaviorTreeSneakReportRequest),
    assets: *const Assets,
) !void {
    const qid = std.math.cast(i32, txn.message.TreeIncId) orelse {
        txn.respond(.{ .ErrorCode = .ErrBehaviorTreeNotFound });
        return;
    };
    if (assets.story.get(qid) == null) {
        txn.respond(.{ .ErrorCode = .ErrBehaviorTreeNotFound });
        return;
    }
    log.debug("sneak report tree_inc={d} node={d} in_sneak={}", .{
        txn.message.TreeIncId, txn.message.NodeId, txn.message.InSneak,
    });
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn onBehaviorTreeSneakStartRequest(
    txn: *Transaction(pb.BehaviorTreeSneakStartRequest),
    assets: *const Assets,
) !void {
    const qid = std.math.cast(i32, txn.message.TreeIncId) orelse {
        txn.respond(.{ .ErrorCode = .ErrBehaviorTreeNotFound });
        return;
    };
    if (assets.story.get(qid) == null) {
        txn.respond(.{ .ErrorCode = .ErrBehaviorTreeNotFound });
        return;
    }
    log.debug("sneak start tree_inc={d}", .{txn.message.TreeIncId});
    txn.respond(.{ .ErrorCode = .Success });
}

// 18051: give up a failed node. The client only sends this for a failed node
// whose tree allows giving up, and expects the server to restart the tree at
// the failed node; answering ErrTreeNotFailedNode (as the previous version did
// unconditionally) made the give-up button dead on every fail-able node. The
// client keeps the failure in memory only, so after a restart the request can
// arrive without a recorded failure; the node the client names is still
// checked against the current step and the cure is a restart, not a payment.
pub fn onBehaviorTreeGiveUpRequest(
    txn: *Transaction(pb.BehaviorTreeGiveUpRequest),
    scene_opt: *?Scene,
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
    const scene = &(scene_opt.* orelse {
        txn.respond(.{ .ErrorCode = .ErrTreeNodeNotActive });
        return;
    });
    const quest = activeQuestFor(&txn.message.TreeOwnerId, txn.message.TreeIncId, scene, quest_comp, side_quest, assets) orelse {
        txn.respond(.{ .ErrorCode = .ErrTreeNodeNotFind });
        return;
    };
    var ctx = buildCtx(scene, quest, scene_comp, basic_comp, conn, fs, assets, events, alloc, io, inventory_comp, world_comp, dungeon_comp);
    ctx.side = quest == &side_quest.quest;
    ctx.sibling = if (ctx.side) quest_comp else &side_quest.quest;
    const outcome = quest_runner.giveUpFailedNode(ctx, @intCast(quest.info.current), txn.message.NodeId) catch |err| blk: {
        log.err("give-up node {d} of quest {d}: {t}", .{ txn.message.NodeId, quest.info.current, err });
        break :blk quest_runner.SubmitOutcome.precondition_failed;
    };
    log.info("give-up node outcome {s} tree_inc={d} node={d}", .{ @tagName(outcome), txn.message.TreeIncId, txn.message.NodeId });
    txn.respond(.{ .ErrorCode = errorCode(outcome) });
}

// 23225: rollback to a save point. This server has no behaviour-tree snapshot
// stack; ErrSaveNewNotRollback tells the client to leave the fade it opened.
pub fn onBehaviorTreeRollbackRequest(txn: *Transaction(pb.BehaviorTreeRollbackRequest)) !void {
    log.debug("bt rollback requested tree_inc={d} action={d}", .{ txn.message.TreeIncId, txn.message.RollbackAction });
    txn.respond(.{ .ErrorCode = .ErrSaveNewNotRollback });
}

// 23769 / 27495 / 26812: fast-return anchors. The server does not publish
// per-node fast-return positions or dungeon anchors.
pub fn onQuestFastReturnPosRequest(txn: *Transaction(pb.QuestFastReturnPosRequest)) !void {
    log.debug("fast return pos requested tree_inc={d} node={d}", .{ txn.message.TreeIncId, txn.message.NodeId });
    txn.respond(.{ .ErrorCode = .ErrPreCondition });
}

pub fn onLevelPlayFastReturnPosRequest(txn: *Transaction(pb.LevelPlayFastReturnPosRequest)) !void {
    log.debug("level-play fast return requested level_play={d} tree_inc={d}", .{
        txn.message.LevelPlayId, txn.message.TreeIncId,
    });
    txn.respond(.{ .ErrorCode = .ErrPreCondition });
}

pub fn onQuestFastReturnDungeonRequest(txn: *Transaction(pb.QuestFastReturnDungeonRequest)) !void {
    log.debug("fast return dungeon requested tree_inc={d} node={d}", .{ txn.message.TreeIncId, txn.message.NodeId });
    txn.respond(.{ .ErrorCode = .ErrPreCondition });
}

// 25189: forced occupation. No occupation resource model exists server-side.
pub fn onBehaviorTreeForcedOccupationRequest(txn: *Transaction(pb.BehaviorTreeForcedOccupationRequest)) !void {
    log.debug("forced occupation requested tree_inc={d}", .{txn.message.TreeIncId});
    txn.respond(.{ .ErrorCode = .ErrForcedOccupationResource });
}

// 24936: the answer to an ActionOpenSystemBoardNotify confirm box. This
// server never sends that push (21125 is undeclared and unreferenced), so the
// RPC is unreachable; acknowledge if it arrives anyway.
pub fn onOpenSystemBoardResultRequest(txn: *Transaction(pb.OpenSystemBoardResultRequest)) !void {
    log.debug("system board result node={d} player={d} result={d}", .{
        txn.message.NodeId, txn.message.PlayerId, txn.message.Result,
    });
    txn.respond(.{ .ErrorCode = .Success });
}
