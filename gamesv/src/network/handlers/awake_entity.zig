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
const log = std.log.scoped(.awake_entity);

// The client raises this RPC once every entity of an AwakeAndLoadEntity child
// quest node has been awakened and loaded. It is the same node-submit barrier
// as SubmitNodeRequest, but a separate protocol pair. Completion is idempotent:
// if the quest runner already moved past the step (or the node belongs to an
// inactive tree), the report is still acknowledged so the client node stops
// retrying every second.
pub fn onSubmitAwakeAndLoadEntityRequest(
    txn: *Transaction(pb.SubmitAwakeAndLoadEntityRequest),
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
    const owner = txn.message.TreeOwnerId;
    const node_id = txn.message.NodeId;
    const qid_opt = std.math.cast(i32, txn.message.TreeIncId);

    const scene = &(scene_opt.* orelse {
        log.debug("awake entity report without scene owner={d} tree_inc={d} node={d}", .{
            owner,
            txn.message.TreeIncId,
            node_id,
        });
        txn.respond(.{ .ErrorCode = .Success });
        return;
    });

    const owner_ok = owner == 0 or owner == scene.player_id or owner == quest_comp.player_id;
    if (!owner_ok or qid_opt == null or assets.story.get(qid_opt.?) == null) {
        log.debug("awake entity report ignored owner={d} tree_inc={d} node={d}", .{
            owner,
            txn.message.TreeIncId,
            node_id,
        });
        txn.respond(.{ .ErrorCode = .Success });
        return;
    }

    const qid = qid_opt.?;
    if (quest_comp.info.current == qid and !quest_comp.info.hasNodeHistory(qid, node_id)) {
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
        const outcome = quest_runner.submitNode(ctx, txn.message.TreeIncId, node_id) catch |err| blk: {
            log.err("failed to submit awake entity node {d} of quest {d}: {t}", .{ node_id, qid, err });
            break :blk quest_runner.SubmitOutcome.precondition_failed;
        };
        log.debug("awake entity node {s} owner={d} tree_inc={d} node={d}", .{
            @tagName(outcome),
            owner,
            txn.message.TreeIncId,
            node_id,
        });
    } else if (side_quest.quest.info.current == qid and !side_quest.quest.info.hasNodeHistory(qid, node_id)) {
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
        const outcome = quest_runner.submitNode(ctx, txn.message.TreeIncId, node_id) catch |err| blk: {
            log.err("failed to submit side awake entity node {d} of quest {d}: {t}", .{ node_id, qid, err });
            break :blk quest_runner.SubmitOutcome.precondition_failed;
        };
        log.debug("side awake entity node {s} owner={d} tree_inc={d} node={d}", .{
            @tagName(outcome),
            owner,
            txn.message.TreeIncId,
            node_id,
        });
    } else {
        log.debug("awake entity node already done or inactive owner={d} tree_inc={d} node={d}", .{
            owner,
            txn.message.TreeIncId,
            node_id,
        });
    }

    txn.respond(.{ .ErrorCode = .Success });
}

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
