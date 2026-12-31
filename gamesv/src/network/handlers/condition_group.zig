const std = @import("std");
const pb = @import("proto").pb;
const mem = @import("../../mem.zig");
const common = @import("common");
const Assets = @import("../../data/Assets.zig");
const Transaction = @import("../handlers.zig").Transaction;
const EventQueue = @import("../../logic/EventQueue.zig");
const PlayerBasicComponent = @import("../../logic/component/player/PlayerBasicComponent.zig");
const PlayerInventoryComponent = @import("../../logic/component/player/PlayerInventoryComponent.zig");
const PlayerQuestComponent = @import("../../logic/component/player/PlayerQuestComponent.zig");
const PlayerSideQuestComponent = @import("../../logic/component/player/PlayerSideQuestComponent.zig");
const PlayerEchoComponent = @import("../../logic/component/player/PlayerEchoComponent.zig");
const PlayerDungeonComponent = @import("../../logic/component/player/PlayerDungeonComponent.zig");
const condition_eval = @import("../../logic/helpers/condition_eval.zig");
const simple_activity2 = @import("../../logic/helpers/simple_activity2.zig");

/// Evaluate each requested ConditionGroup and report the sub-conditions that
/// hold right now. The client asks this for its generic condition widgets
/// (unlock tips, reward gates, shop availability); the answer is a snapshot,
/// so the reply is only as fresh as this turn's components.
pub fn onConditionGroupStateRequest(
    txn: *Transaction(pb.ConditionGroupStateRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *common.FileSystem,
    assets: *const Assets,
    events: *EventQueue,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
    echo_comp: *PlayerEchoComponent,
    dungeon_comp: *const PlayerDungeonComponent,
) !void {
    const ctx = simple_activity2.buildConditionCtxWithDungeon(
        assets,
        basic_comp,
        inventory_comp,
        quest_comp,
        side_quest_comp,
        echo_comp,
        dungeon_comp,
    );
    var infos: std.ArrayList(pb.ConditionGroupFinishInfo) = .empty;
    for (txn.message.ConditionGroupIds.items) |group_id| {
        const group = assets.tables.condition_group.getDataById(group_id) orelse continue;
        var finished: std.ArrayList(i32) = .empty;
        for (group.GroupId) |condition_id| {
            if (condition_eval.evaluateCondition(ctx, condition_id, 0)) {
                finished.append(alloc.arena, condition_id) catch break;
            }
        }
        infos.append(alloc.arena, .{
            .ConditionGroupId = group_id,
            .FinishConditions = finished,
        }) catch break;
    }
    txn.respond(.{ .ErrorCode = pb.ErrorCode.Success, .ConditionGroupFinishInfos = infos });
    _ = .{ io, fs, events };
}

comptime {
    if (!@hasDecl(pb, "ConditionGroupStateRequest")) @compileError("ConditionGroupStateRequest missing from pb");
    if (!@hasDecl(pb, "ConditionGroupStateResponse")) @compileError("ConditionGroupStateResponse missing from pb");
}
