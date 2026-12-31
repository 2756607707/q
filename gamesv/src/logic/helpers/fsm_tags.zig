const std = @import("std");
const pb = @import("proto").pb;
const mem = @import("../../mem.zig");
const Scene = @import("../Scene.zig");
const Entity = Scene.Entity;
const Connection = @import("../../network/Connection.zig");

/// Mirrors FSM bind/action tag transitions into the entity's TagComponent and
/// pushes one EntityCommonTagNotify for every presence transition.
pub fn flushBindTagNotifies(
    entity_id: i64,
    fsm: *Entity.FsmComponent,
    tags: ?*Entity.TagComponent,
    conn: *Connection,
    alloc: mem.Alloc,
    io: std.Io,
) !void {
    if (fsm.tag_deltas.items.len == 0) return;
    defer fsm.clearTagDeltas();
    var notify: pb.EntityCommonTagNotify = .{ .Id = entity_id };
    for (fsm.tag_deltas.items) |delta| {
        const tag_id = std.math.cast(i32, delta.id) orelse continue;
        if (delta.new_count != delta.old_count) {
            if (tags) |tag_comp| {
                _ = try tag_comp.adjustGameplayTagCount(alloc.gpa, tag_id, delta.new_count - delta.old_count);
            }
        }
        std.log.scoped(.route_trace).info("tag_change source=fsm_bind entity={d} tag={d} old={d} new={d}", .{
            entity_id,
            tag_id,
            delta.old_count,
            delta.new_count,
        });
        const was_present = delta.old_count > 0;
        const is_present = delta.new_count > 0;
        if (was_present == is_present) continue;
        try notify.Tags.append(alloc.arena, .{ .TagId = tag_id, .IsAdd = is_present });
    }
    if (notify.Tags.items.len != 0) try conn.push(alloc.gpa, io, notify);
}
