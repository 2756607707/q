const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const Assets = @import("../../data/Assets.zig");
const Scene = @import("../Scene.zig");
const Connection = @import("../../network/Connection.zig");
const EventQueue = @import("../EventQueue.zig");
const mem = @import("../../mem.zig");
const PlayerQuestComponent = @import("../component/player/PlayerQuestComponent.zig");
const PlayerBasicComponent = @import("../component/player/PlayerBasicComponent.zig");
const PlayerDungeonComponent = @import("../component/player/PlayerDungeonComponent.zig");
const PlayerInventoryComponent = @import("../component/player/PlayerInventoryComponent.zig");
const PlayerWorldComponent = @import("../component/player/PlayerWorldComponent.zig");
const quest_conditions = @import("quest_conditions.zig");
const quest_vars = @import("quest_vars.zig");
const log = std.log.scoped(.level_play_nodes);

// Child-quest types whose completion the 4.0 client never reports on its own.
// Derived from analysis/js38 ChildQuestNode/*.js: a subclass that implements
// OnUpdateProgress only (no SubmitNode call, no
// RequestSubmitAwakeAndLoadEntityNode) leaves its node NotActive forever unless
// the server pushes UpdateChildQuestNodeStatusNotify 27182. Types that DO call
// SubmitNode (ReachArea, CheckClientConditionGroup, CheckPlayerInput, Guide,
// ReadMail, ReadPhoneMessage, ShowUi, TakePhoto/2, Parkour, ParallaxAlign,
// WalkingPattern, AtomicProcess, DetectCombatState, CompareActorVar, ...) are
// answered through SubmitNodeRequest 18135 and must not be advanced here.
pub const server_decided_types = [_][]const u8{
    "CheckEntityState",
    "Kill",
    "DoInteract",
    "GetItem",
    "UseItem",
    "CheckLevelPlay",
};

pub fn isServerDecided(cond_type: []const u8) bool {
    for (server_decided_types) |t| if (std.mem.eql(u8, t, cond_type)) return true;
    return false;
}

pub const Ctx = struct {
    assets: *const Assets,
    scene: *Scene,
    qc: *PlayerQuestComponent,
    basic_comp: *const PlayerBasicComponent,
    world_comp: *PlayerWorldComponent,
    dungeon_comp: *const PlayerDungeonComponent,
    inventory_comp: *PlayerInventoryComponent,
    conn: *Connection,
    alloc: mem.Alloc,
    io: std.Io,
};

pub const NodeRef = PlayerWorldComponent.NodeAnswer;

fn alreadyAnswered(comp: *const PlayerWorldComponent, tree_id: i32, node_id: i32) bool {
    for (comp.level_play_nodes_answered.items) |ref| {
        if (ref.tree_id == tree_id and ref.node_id == node_id) return true;
    }
    return false;
}

fn recordAnswer(comp: *PlayerWorldComponent, gpa: std.mem.Allocator, tree_id: i32, node_id: i32) void {
    comp.level_play_nodes_answered.append(gpa, .{ .tree_id = tree_id, .node_id = node_id }) catch {};
}

/// Entry used by the handler at the 2 s gate. The driver needs no
/// quest_runner.Ctx: conditions are evaluated through quest_conditions.Ctx and
/// the only local actions are variable writes, so nothing here touches the
/// story step machine. The answered ledger lives on the world component, so a
/// replayed tick does not re-push a node it already finished.
pub fn tickInScene(c: Ctx, entered: []const i32) !void {
    var ctx = c;
    try tick(&ctx, entered);
}

fn pushStatus(ctx: *const Ctx, tree_id: i32, node_id: i32, status: pb.ChildQuestNodeStatus) !void {
    try ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.UpdateChildQuestNodeStatusNotify{
        .TreeOwnerId = ctx.qc.player_id,
        .TreeIncId = tree_id,
        .NodeId = node_id,
        .Status = status,
    });
}

// EndIndex is inclusive on the client (ExecuteActionsByServerNotify loops
// `for (e = StartIndex; e <= EndIndex; e++)`), so the last action is count-1.
fn pushActions(ctx: *const Ctx, tree_id: i32, node_id: i32, count: usize, enter: bool) !void {
    if (count == 0) return;
    const behavior_ctx: pb.BehaviorTreeCtxPb = .{
        .IncId = tree_id,
        .BtType = .BtTypeLevelPlay,
        .BtId = tree_id,
        .NodeId = node_id,
    };
    const CtxInfo = @FieldType(pb.GameCtxPb, "CtxInfo");
    const ctx_info: CtxInfo = if (enter)
        .{ .ChildQuestNodeEnterAction = .{ .BehaviorTreeCtx = behavior_ctx } }
    else
        .{ .ChildQuestNodeFinishAction = .{ .BehaviorTreeCtx = behavior_ctx } };
    try ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.LevelEventNotify{
        .PlayerId = ctx.qc.player_id,
        .IncId = tree_id,
        .GameCtx = .{
            .CtxType = if (enter) .ChildQuestNodeEnterAction else .ChildQuestNodeFinishAction,
            .CtxInfo = ctx_info,
        },
        .TotalCount = @intCast(count),
        .StartIndex = 0,
        .EndIndex = @intCast(count - 1),
    });
}

/// Applies the action family the server can run without duplicating client
/// work: variable writes (SetVar / CalculateVar). Every other authored action
/// (PlayFlow, LockEntity, ChangeEntityState, Wait, LeisureInteract, ...) stays
/// with the client's own execution of the FinishActions the LevelEvent starts,
/// so a server-side second run cannot pay an item twice.
pub fn applyServerActions(ctx: *const Ctx, tree_id: i32, actions: []const std.json.Value) void {
    const store = quest_vars.Store{ .qc = ctx.qc, .tree_id = tree_id };
    for (actions) |action| {
        const name = quest_vars.stringField(action, "Name") orelse continue;
        if (quest_vars.boolField(action, "Disabled", false)) continue;
        const params = quest_vars.field(action, "Params");
        if (std.mem.eql(u8, name, "SetVar")) {
            const value = quest_vars.readVar(store, quest_vars.field(params, "VarRight"));
            quest_vars.writeVar(store, ctx.alloc.gpa, quest_vars.field(params, "VarLeft"), value) catch |err| {
                log.warn("level play {d} SetVar failed: {t}", .{ tree_id, err });
            };
            continue;
        }
        if (std.mem.eql(u8, name, "CalculateVar")) {
            quest_vars.calculate(store, ctx.alloc.gpa, params) catch |err| {
                log.warn("level play {d} CalculateVar failed: {t}", .{ tree_id, err });
            };
        }
    }
}

/// Finishes the child nodes whose authored predicate the server can evaluate
/// but the client never reports. Only trees the client was told to enter are
/// driven - level_play_range.tick pushes those EnterLevelPlayNotify.
pub fn tick(ctx: *Ctx, entered: []const i32) !void {
    if (ctx.scene.instance_id == 0 or entered.len == 0) return;
    for (entered) |tree_id| {
        var key_buf: [48]u8 = undefined;
        const prefix = std.fmt.bufPrint(&key_buf, "{d}_", .{tree_id}) catch continue;
        const rows = ctx.assets.level_play_nodes_by_tree.get(prefix) orelse continue;
        driveTree(ctx, tree_id, rows.items) catch |err| {
            log.warn("level play tree {d} drive failed: {t}", .{ tree_id, err });
        };
    }
}

fn driveTree(ctx: *Ctx, tree_id: i32, rows: []const usize) !void {
    for (rows) |row_index| {
        const node = ctx.assets.tables.level_play_nodes.items[row_index].Data;
        if (!std.mem.eql(u8, node.Type, "ChildQuest")) continue;
        const cond = node.Condition orelse continue;
        const cond_type = quest_vars.stringField(cond, "Type") orelse continue;
        if (!isServerDecided(cond_type)) continue;
        // Every 2 s while the player stands inside the radius the same tick
        // replays; a node already answered must not push its status and
        // actions again.
        if (alreadyAnswered(ctx.world_comp, tree_id, node.Id)) continue;
        if (nodeUnderAlwaysFalse(ctx.assets, tree_id, node.Id)) continue;

        const cc = quest_conditions.Ctx{
            .assets = ctx.assets,
            .qc = ctx.qc,
            .basic_comp = ctx.basic_comp,
            .world_comp = ctx.world_comp,
            .dungeon_comp = ctx.dungeon_comp,
            .inventory_comp = ctx.inventory_comp,
            .scene = ctx.scene,
            .scene_id = ctx.scene.instance_id,
            .alloc_arena = ctx.alloc.arena,
        };
        if (quest_conditions.eval(cc, cond) != .satisfied) continue;

        if (node.EnterActions) |actions| {
            try pushActions(ctx, tree_id, node.Id, actions.len, true);
            applyServerActions(ctx, tree_id, actions);
        }
        try pushStatus(ctx, tree_id, node.Id, .Finished);
        if (node.FinishActions) |actions| {
            try pushActions(ctx, tree_id, node.Id, actions.len, false);
            applyServerActions(ctx, tree_id, actions);
        }
        recordAnswer(ctx.world_comp, ctx.alloc.gpa, tree_id, node.Id);
        log.info("level play {d} node {d} finished ({s})", .{ tree_id, node.Id, cond_type });
    }
}

/// An AlwaysFalse branch is authored dead on purpose (GeneralLogicTreeConfigUtil
/// .IsAlwaysFalseChildNode uses it only for a tracking hint); the client never
/// activates it, so neither may we.
fn nodeUnderAlwaysFalse(assets: *const Assets, tree_id: i32, node_id: i32) bool {
    var key_buf: [48]u8 = undefined;
    var current = node_id;
    var depth: u32 = 0;
    while (depth < 64) : (depth += 1) {
        const key = std.fmt.bufPrint(&key_buf, "{d}_{d}", .{ tree_id, current }) catch return false;
        const row = assets.tables.level_play_nodes.getDataById(key) orelse return false;
        if (std.mem.eql(u8, row.Data.Type, "AlwaysFalse")) return true;
        current = row.Data.ParentNodeId;
        if (current == 0) return false;
    }
    return false;
}
