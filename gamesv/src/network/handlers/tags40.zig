const std = @import("std");
const pb = @import("proto").pb;
const mem = @import("../../mem.zig");
const Scene = @import("../../logic/Scene.zig");
const Transaction = @import("../handlers.zig").Transaction;

// 4.0 GameplayTagRequest 16701 / GameplayTagResponse 24476: the client reports
// a role gameplay tag count (e.g. ControlledRole hit/hack tags) that the server
// cannot compute itself. Store it on the controlled role entity's TagComponent
// so server-side tag evaluators see the same snapshot the client has.
pub fn onGameplayTagRequest(
    txn: *Transaction(pb.GameplayTagRequest),
    scene: *Scene,
    alloc: mem.Alloc,
) !void {
    const tag_id = txn.message.TagId;
    if (tag_id == 0) {
        txn.respond(.{ .ErrorCode = .RequestParamError });
        return;
    }
    const count = @max(txn.message.TagCount, 0);
    const slice = scene.entities.slice();
    const pids = slice.items(.player_id);
    const tag_slots = slice.items(.tag);
    for (pids, 0..) |maybe_pid, index| {
        const pid = maybe_pid orelse continue;
        if (pid.id != scene.player_id) continue;
        const tags = if (tag_slots[index]) |*value| value else continue;
        try tags.setGameplayTagCount(alloc.gpa, tag_id, count);
        std.log.scoped(.route_trace).info("tag_change source=client_report scene={d} entity=player config={d} tag={d} count={d}", .{
            scene.instance_id,
            slice.items(.config)[index].config_id,
            tag_id,
            count,
        });
        txn.respond(.{ .ErrorCode = .Success });
        return;
    }
    txn.respond(.{ .ErrorCode = .ErrEntityNotFound });
}
