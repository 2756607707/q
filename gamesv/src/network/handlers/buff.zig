const std = @import("std");
const pb = @import("proto").pb;
const mem = @import("../../mem.zig");
const dispatch = @import("combat.zig");
const Scene = @import("../../logic/Scene.zig");
const Connection = @import("../../network/Connection.zig");
const Entity = @import("../../logic/Scene.zig").Entity;
const Assets = @import("../../data/Assets.zig");
const FileSystem = @import("common").FileSystem;
const Transaction = @import("../handlers.zig").Transaction;
const buff_helper = @import("../../logic/helpers/buff.zig");
const gameplay_tags = @import("../../logic/helpers/gameplay_tags.zig");
const EventQueue = @import("../../logic/EventQueue.zig");
const Events = @import("../../logic/events.zig");

const max_duration_seconds: f64 =
    @as(f64, @floatFromInt(std.math.maxInt(i64))) / 1000.0;

pub fn OrderApplyBuffRequest(
    txn: *dispatch.CombatRequestTxn(.OrderApplyBuffRequest),
    events: *EventQueue,
    assets: *const Assets,
    scene: *Scene,
    fs: *FileSystem,
    query: Scene.Query(&.{
        Entity,
        *Entity.FightBuffComponent,
        ?*Entity.AttributeComponent,
    }),
    io: std.Io,
    alloc: mem.Alloc,
) !void {
    const request: pb.OrderApplyBuffRequest = txn.payload;
    const buff_data = assets.tables.buff.getDataById(request.Id) orelse {
        txn.respond(.{ .ErrorCode = .ErrOrderApplyBuffFailed });
        return;
    };
    const duration_seconds = requestDuration(request.Time) catch {
        txn.respond(.{ .ErrorCode = .ErrOrderApplyBuffFailed });
        return;
    };

    var combat_receive_pack: std.ArrayList(pb.CombatReceiveData) = .empty;

    switch (buff_data.DurationPolicy) {
        .Instant => {
            try combat_receive_pack.append(alloc.arena, .{ .Message = .{
                .CombatNotifyData = .{
                    .CombatCommon = .{ .EntityId = txn.common.?.EntityId },
                    .Message = .{
                        .ApplyGameplayEffectNotify = .{
                            .Handle = -2,
                            .Id = buff_data.Id,
                            .EntityId = txn.common.?.EntityId,
                            .InstigatorId = request.InstigatorId,
                            .IsActive = true,
                        },
                    },
                },
            } });
            try buff_helper.execute_buff_effects(
                &combat_receive_pack,
                txn.common.?.EntityId,
                request.InstigatorId,
                &buff_data,
                scene,
                fs,
                io,
                query,
                alloc,
            );
        },
        else => {
            const target, _, _ = query.byNetId(txn.common.?.EntityId) orelse {
                txn.respond(.{ .ErrorCode = .ErrOrderApplyBuffFailed });
                return;
            };
            const instigator = if (request.InstigatorId != 0)
                if (query.byNetId(request.InstigatorId)) |item| item[0] else target
            else
                target;

            const buff_entries = try alloc.arena.alloc(Events.BuffAdditionEntry, 1);
            buff_entries[0] = .{
                .id = request.Id,
                .stack_count = request.StackCount,
                .is_active = true,
                .duration_seconds = duration_seconds,
            };
            try events.enqueue(.buff_addition, .{
                .target = target,
                .instigator = instigator,
                .buffs = buff_entries,
            });
        },
    }

    try txn.receive_data_pack.appendSlice(alloc.arena, combat_receive_pack.items);

    txn.respond(.{
        .ErrorCode = .Success,
    });
}

fn requestDuration(time: @FieldType(pb.OrderApplyBuffRequest, "Time")) !?f32 {
    const duration = if (time) |value| switch (value) {
        .Duration => |duration| duration,
    } else return null;

    if (!std.math.isFinite(duration) or
        (duration > 0 and @as(f64, duration) > max_duration_seconds))
    {
        return error.InvalidBuffDuration;
    }
    return duration;
}

/// The client orders a tag-scoped buff purge (e.g. leaving a fight state) and
/// waits for this reply. Tags are FNV-hashed gameplay tag ids; a buff opts in
/// through its RemoveBuffWithTags names, which are hashed the same way.
pub fn OrderRemoveBuffByTagsRequest(
    txn: *dispatch.CombatRequestTxn(.OrderRemoveBuffByTagsRequest),
    events: *EventQueue,
    assets: *const Assets,
    query: Scene.Query(&.{ Entity, *Entity.FightBuffComponent }),
    alloc: mem.Alloc,
) !void {
    const entity_id = if (txn.common) |common| common.EntityId else 0;
    if (entity_id != 0 and txn.payload.TagIds.items.len != 0) {
        if (query.byNetId(entity_id)) |comps| {
            const entity: Entity = comps[0];
            const buff_comp = comps[1];

            var handles: std.ArrayList(i32) = .empty;
            for (buff_comp.fight_buff_infos) |buff_info| {
                const buff_data = assets.tables.buff.getDataById(buff_info.BuffId) orelse continue;
                var hit = false;
                for (buff_data.RemoveBuffWithTags) |name| {
                    const tag_id = gameplay_tags.idFromName(&assets.tables.gameplay_tag_remap, name) catch continue;
                    for (txn.payload.TagIds.items) |requested| {
                        if (tag_id == requested) {
                            hit = true;
                            break;
                        }
                    }
                    if (hit) break;
                }
                if (!hit) continue;
                handles.append(alloc.arena, buff_info.HandleId) catch continue;
            }

            if (handles.items.len != 0) {
                try events.enqueue(.buff_removal, .{
                    .entity = entity,
                    .handle_ids = handles.items,
                });
            }
        }
    }

    txn.respond(.{ .ErrorCode = .Success });
}

/// Top-level (non-combat) buff removal by buff id. The client fires this when a
/// buff ends outside the combat channel and waits for the ack before clearing
/// its own copy; without it the client keeps the buff and retries.
pub fn onOrderRemoveBuffRequest(
    txn: *Transaction(pb.OrderRemoveBuffRequest),
    events: *EventQueue,
    scene: *Scene,
    query: Scene.Query(&.{ Entity, *Entity.FightBuffComponent }),
) !void {
    if (txn.message.Id != 0) {
        const owner_id: i64 = @intCast(scene.player_id);
        if (query.byNetId(owner_id)) |comps| {
            if (comps[1].getByBuffId(txn.message.Id) != null) {
                try events.enqueue(.buff_removal_by_id, .{
                    .entity = comps[0],
                    .buff_id = txn.message.Id,
                });
            }
        }
    }

    txn.respond(.{ .ErrorCode = .Success });
}

/// Entity patrol / follow-track are client-side locomotion mirrors: the client
/// tells the server it stopped or started a scripted path and only needs the ack,
/// otherwise it re-sends the same request every frame while a scripted move runs.
pub fn onEntityPatrolStopRequest(txn: *Transaction(pb.EntityPatrolStopRequest)) !void {
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn onEntityFollowTrackRequest(txn: *Transaction(pb.EntityFollowTrackRequest)) !void {
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn onEntityAccessRangeRequest(
    txn: *Transaction(pb.EntityAccessRangeRequest),
    alloc: mem.Alloc,
) !void {
    var info: std.ArrayList(pb.EntityAccessInfo) = .empty;
    for (txn.message.EntitiesToCheck.items) |entity_id| {
        try info.append(alloc.arena, .{
            .EntityId = entity_id,
            .RangeType = txn.message.RangeType,
        });
    }

    txn.respond(.{
        .ErrorCode = .Success,
        .EntityId = txn.message.EntityId,
        .Info = info,
    });
}

/// Summon requests describe an entity the client wants the server to mirror.
/// This port spawns summons from the skill/FSM path instead, so an ack is the
/// correct answer; leaving it unanswered makes the client retry every summon.
pub fn onSummonRequest(txn: *Transaction(pb.SummonRequest)) !void {
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn onChangeSummonEntityStateRequest(txn: *Transaction(pb.ChangeSummonEntityStateRequest)) !void {
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn ApplyGameplayEffectPush(
    push: pb.ApplyGameplayEffectPush,
    common: ?pb.CombatCommon,
    conn: *Connection,
    assets: *const Assets,
    scene: *Scene,
    fs: *FileSystem,
    query: Scene.Query(&.{
        Entity,
        *Entity.FightBuffComponent,
        ?*Entity.AttributeComponent,
    }),
    io: std.Io,
    alloc: mem.Alloc,
) !void {
    const buff_data = assets.tables.buff.getDataById(push.Id) orelse {
        return;
    };

    var combat_receive_pack: std.ArrayList(pb.CombatReceiveData) = .empty;

    try buff_helper.execute_buff_effects(
        &combat_receive_pack,
        common.?.EntityId,
        push.InstigatorId,
        &buff_data,
        scene,
        fs,
        io,
        query,
        alloc,
    );
    try conn.push(alloc.gpa, io, pb.CombatReceivePackNotify{ .Data = combat_receive_pack });
}

test "requested buff duration validates explicit client values" {
    try std.testing.expectEqual(@as(?f32, null), try requestDuration(null));
    try std.testing.expectEqual(@as(?f32, 1.5), try requestDuration(.{ .Duration = 1.5 }));
    try std.testing.expectEqual(@as(?f32, 0), try requestDuration(.{ .Duration = 0 }));
    try std.testing.expectEqual(@as(?f32, -1), try requestDuration(.{ .Duration = -1 }));

    try std.testing.expectError(
        error.InvalidBuffDuration,
        requestDuration(.{ .Duration = std.math.nan(f32) }),
    );
    try std.testing.expectError(
        error.InvalidBuffDuration,
        requestDuration(.{ .Duration = std.math.inf(f32) }),
    );
    try std.testing.expectError(
        error.InvalidBuffDuration,
        requestDuration(.{ .Duration = -std.math.inf(f32) }),
    );
    try std.testing.expectError(
        error.InvalidBuffDuration,
        requestDuration(.{ .Duration = std.math.floatMax(f32) }),
    );
}
