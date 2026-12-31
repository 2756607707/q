const std = @import("std");
const pb = @import("proto").pb;
const EventQueue = @import("../EventQueue.zig");
const mem = @import("../../mem.zig");
const Connection = @import("../../network/Connection.zig");

pub fn updateGameplayTags(
    event: EventQueue.Dequeue(.gameplay_tag_change),
    conn: *Connection,
    alloc: mem.Alloc,
    io: std.Io,
) !void {
    const combat_common: pb.CombatCommon = .{ .EntityId = event.data.entity.net_id };
    var notify: pb.CombatReceivePackNotify = .{};

    try appendGameplayTagNotifies(
        &notify,
        alloc,
        combat_common,
        event.data.add_tag_ids,
        event.data.remove_tag_ids,
        event.data.remove_before_add,
    );

    if (notify.Data.items.len != 0) {
        try conn.push(alloc.gpa, io, notify);
    }
}

fn appendGameplayTagNotifies(
    notify: *pb.CombatReceivePackNotify,
    alloc: mem.Alloc,
    combat_common: pb.CombatCommon,
    add_tag_ids: []const i32,
    remove_tag_ids: []const i32,
    remove_before_add: bool,
) !void {
    if (remove_before_add) {
        for (remove_tag_ids) |tag_id| try appendTagNotify(notify, alloc, combat_common, tag_id, false);
        for (add_tag_ids) |tag_id| try appendTagNotify(notify, alloc, combat_common, tag_id, true);
    } else {
        for (add_tag_ids) |tag_id| try appendTagNotify(notify, alloc, combat_common, tag_id, true);
        for (remove_tag_ids) |tag_id| try appendTagNotify(notify, alloc, combat_common, tag_id, false);
    }
}

fn appendTagNotify(
    notify: *pb.CombatReceivePackNotify,
    alloc: mem.Alloc,
    combat_common: pb.CombatCommon,
    tag_id: i32,
    add: bool,
) !void {
    try notify.Data.append(alloc.arena, .{ .Message = .{
        .CombatNotifyData = .{
            .CombatCommon = combat_common,
            .Message = .{
                .AnimationGameplayTagNotify = .{
                    .ChangedTagId = tag_id,
                    .IsAdd = add,
                },
            },
        },
    } });
}
