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
const EventQueue = @import("../../logic/EventQueue.zig");
const Events = @import("../../logic/events.zig");
const gameplay_tags = @import("../../logic/helpers/gameplay_tags.zig");
const quest_handler = @import("quest.zig");
const quest_runner = @import("../../logic/quest_runner.zig");
const quest_spawn = @import("../../logic/helpers/quest_spawn.zig");
const trigger_runner = @import("../../logic/helpers/trigger_runner.zig");
const PlayerQuestComponent = @import("../../logic/component/player/PlayerQuestComponent.zig");
const PlayerSideQuestComponent = @import("../../logic/component/player/PlayerSideQuestComponent.zig");
const PlayerSceneComponent = @import("../../logic/component/player/PlayerSceneComponent.zig");
const PlayerBasicComponent = @import("../../logic/component/player/PlayerBasicComponent.zig");
const PlayerInventoryComponent = @import("../../logic/component/player/PlayerInventoryComponent.zig");
const PlayerWorldComponent = @import("../../logic/component/player/PlayerWorldComponent.zig");
const PlayerDungeonComponent = @import("../../logic/component/player/PlayerDungeonComponent.zig");

const max_duration_seconds: f64 =
    @as(f64, @floatFromInt(std.math.maxInt(i64))) / 1000.0;

/// A buff put on the player's OWN battle entity must also reach the quest-var
/// ledger under the same `player_buff:<id>` key `AddBuffToPlayer` writes, or a
/// story flow that gates on `HasBuff` (e.g. tree 153000000 in the Cantarella
/// dungeon, buff 621530016) can never see the buff: the fight channel adds it
/// to FightBuffComponent only, and the condition reads the quest vars.
fn setPlayerBuffFlag(
    quest_comp: *PlayerQuestComponent,
    gpa: std.mem.Allocator,
    key: []const u8,
    value: i64,
) void {
    quest_comp.info.setVar(gpa, 3, key, 0, 0, value, value != 0, "") catch {};
}

fn isPlayerBattleEntity(scene: *Scene, entity_id: i64) bool {
    const pid: i64 = @intCast(scene.player_id);
    if (entity_id == pid) return true;
    const index = scene.net_id_map.get(entity_id) orelse return false;
    const owner = scene.entities.slice().items(.player_id)[index] orelse return false;
    return owner.id == scene.player_id;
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
/// tells the server it stopped or started a scripted path and only needs the
/// ack, otherwise it re-sends the same request every frame while a scripted
/// move runs.
pub fn onEntityPatrolStopRequest(txn: *Transaction(pb.EntityPatrolStopRequest)) !void {
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn onEntityFollowTrackRequest(txn: *Transaction(pb.EntityFollowTrackRequest)) !void {
    txn.respond(.{ .ErrorCode = .Success });
}

/// Non-player range report (`EntityAccessRangeRequest` 25863): the client
/// reports that one of its own entities (a summoned prop, a vehicle, an NPC)
/// entered or left the trigger's footprint. The trigger entity's actions are
/// still server-driven (see `onPlayerAccessRangeRequest` for the player variant
/// and the client evidence), so this runs them through the same behaviour
/// sequence instead of only acking. Ids here are creature ids, and each
/// AccessEntityId gets its own result entry in the 4.0 response.
pub fn onEntityAccessRangeRequest(
    txn: *Transaction(pb.EntityAccessRangeRequest),
    alloc: mem.Alloc,
    scene: *?Scene,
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
    io: std.Io,
) !void {
    var info: std.ArrayList(pb.EntityAccessInfo) = .empty;
    for (txn.message.EntitiesToCheck.items) |entity_id| {
        try info.append(alloc.arena, .{
            .EntityId = entity_id,
            .RangeType = txn.message.RangeType,
        });
    }
    if (scene.*) |*sc| runRangeTrigger(
        sc,
        txn.message.EntityId,
        txn.message.RangeType,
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
    txn.respond(.{
        .ErrorCode = .Success,
        .EntityId = txn.message.EntityId,
        .Info = info,
    });
}

/// Shared range-report trigger execution for both the player and non-player
/// entry points in this file's sibling handler. Returns silently for ids that
/// are not scene entities or whose map-scoped row has no TriggerComponent, so
/// the request is still acked.
fn runRangeTrigger(
    scene: *Scene,
    reported: i64,
    range_type: ?pb.RangeType,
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
) void {
    if (reported <= 0) return;
    const index = scene.net_id_map.get(reported) orelse return;
    const config_id = scene.entities.items(.config)[index].config_id;
    if (config_id <= 0) return;
    const map_id = quest_spawn.resolveMapId(assets, scene.instance_id);
    const row = quest_spawn.findMergedEntityConfig(assets, config_id, map_id) orelse return;
    const trigger = trigger_runner.fromConfig(row) orelse return;
    if (trigger.disabled) return;
    const enter = (range_type orelse .RangeEnter) == .RangeEnter;
    const actions = trigger.actionsFor(enter);
    if (actions.len == 0) return;
    var fire = quest_comp.triggerFire(scene.instance_id, config_id) orelse PlayerQuestComponent.TriggerFire{
        .scene = scene.instance_id,
        .entity = config_id,
    };
    if (!trigger_runner.shouldFire(trigger.max_times, fire, enter)) return;
    var ctx = quest_handler.buildCtx(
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
        std.log.scoped(.quest).warn("entity-range trigger {d} failed: {t}", .{ config_id, err });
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

/// Summon requests describe an entity the client wants the server to mirror.
/// The server spawns summons from the skill/FSM path instead, so an ack is the
/// correct answer; leaving it unanswered makes the client retry every summon.
pub fn onSummonRequest(txn: *Transaction(pb.SummonRequest)) !void {
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn onChangeSummonEntityStateRequest(txn: *Transaction(pb.ChangeSummonEntityStateRequest)) !void {
    txn.respond(.{ .ErrorCode = .Success });
}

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
    quest_comp: *PlayerQuestComponent,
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

    const common = txn.common orelse {
        txn.respond(.{ .ErrorCode = .ErrOrderApplyBuffFailed });
        return;
    };
    const target_entity_id = common.EntityId;
    switch (buff_data.DurationPolicy) {
        .Instant => {
            try txn.receive_data_pack.append(alloc.arena, .{ .Message = .{
                .CombatNotifyData = .{
                    .CombatCommon = .{ .EntityId = target_entity_id },
                    .Message = .{
                        .ApplyGameplayEffectNotify = .{
                            .Handle = -2,
                            .Id = buff_data.Id,
                            .EntityId = target_entity_id,
                            .InstigatorId = request.InstigatorId,
                            .IsActive = true,
                        },
                    },
                },
            } });
            try buff_helper.execute_buff_effects(
                txn.receive_data_pack,
                target_entity_id,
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
            const target, _, _ = query.byNetId(target_entity_id) orelse {
                txn.respond(.{ .ErrorCode = .ErrOrderApplyBuffFailed });
                return;
            };
            // Story gates read `player_buff:<id>` from the quest vars; the
            // fight channel only fills FightBuffComponent, so mirror it here.
            if (isPlayerBattleEntity(scene, target_entity_id)) {
                var key_buf: [64]u8 = undefined;
                if (std.fmt.bufPrint(&key_buf, "player_buff:{d}", .{request.Id})) |key| {
                    setPlayerBuffFlag(quest_comp, alloc.gpa, key, 1);
                } else |_| {}
            }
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

    txn.respond(.{
        .ErrorCode = .Success,
    });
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

pub fn OrderRemoveBuffRequest(
    txn: *dispatch.CombatRequestTxn(.OrderRemoveBuffRequest),
    events: *EventQueue,
    scene: *Scene,
    query: Scene.Query(&.{ Entity, *Entity.FightBuffComponent }),
    quest_comp: *PlayerQuestComponent,
    alloc: mem.Alloc,
) !void {
    const req = txn.payload;
    const entity_id: i64 = if (txn.common) |common|
        if (common.EntityId != 0) common.EntityId else @intCast(scene.player_id)
    else
        @intCast(scene.player_id);
    if (req.Id != 0) {
        if (query.byNetId(entity_id)) |comps| {
            if (comps[1].getByBuffId(req.Id) != null) {
                try events.enqueue(.buff_removal_by_id, .{
                    .entity = comps[0],
                    .buff_id = req.Id,
                });
                // Clear the story ledger flag along with the component, or a
                // `HasBuff` gate would keep seeing a buff that is gone.
                if (isPlayerBattleEntity(scene, entity_id)) {
                    var key_buf: [64]u8 = undefined;
                    if (std.fmt.bufPrint(&key_buf, "player_buff:{d}", .{req.Id})) |key| {
                        setPlayerBuffFlag(quest_comp, alloc.gpa, key, 0);
                    } else |_| {}
                }
            }
        }
    }
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn ApplyGameplayEffectRequest(
    txn: *dispatch.CombatRequestTxn(.ApplyGameplayEffectRequest),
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
    quest_comp: *PlayerQuestComponent,
) !void {
    const request: pb.ApplyGameplayEffectRequest = txn.payload;
    const buff_data = assets.tables.buff.getDataById(request.Id) orelse {
        txn.respond(.{ .ErrorCode = .ErrOrderApplyBuffFailed });
        return;
    };
    const duration_seconds = requestDuration(request.Time) catch {
        txn.respond(.{ .ErrorCode = .ErrOrderApplyBuffFailed });
        return;
    };
    const target_entity_id = if (txn.common) |common| common.EntityId else 0;

    switch (buff_data.DurationPolicy) {
        .Instant => {
            try txn.receive_data_pack.append(alloc.arena, .{ .Message = .{
                .CombatNotifyData = .{
                    .CombatCommon = .{ .EntityId = target_entity_id },
                    .Message = .{
                        .ApplyGameplayEffectNotify = .{
                            .Handle = -2,
                            .Id = buff_data.Id,
                            .EntityId = target_entity_id,
                            .InstigatorId = request.InstigatorId,
                            .IsActive = request.IsActive,
                            .SourceStackKey = request.SourceStackKey,
                        },
                    },
                },
            } });
            try buff_helper.execute_buff_effects(
                txn.receive_data_pack,
                target_entity_id,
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
            const target, _, _ = query.byNetId(target_entity_id) orelse {
                txn.respond(.{ .ErrorCode = .ErrOrderApplyBuffFailed });
                return;
            };
            // Same ledger mirror as OrderApplyBuffRequest: this is the other
            // client path that puts a lasting effect on a battle entity.
            if (isPlayerBattleEntity(scene, target_entity_id)) {
                var key_buf: [64]u8 = undefined;
                if (std.fmt.bufPrint(&key_buf, "player_buff:{d}", .{request.Id})) |key| {
                    setPlayerBuffFlag(quest_comp, alloc.gpa, key, if (request.IsActive) 1 else 0);
                } else |_| {}
            }
            const instigator = if (request.InstigatorId != 0)
                if (query.byNetId(request.InstigatorId)) |item| item[0] else target
            else
                target;

            const stack_count = if (request.StackCount > 0) request.StackCount else 1;
            const buff_entries = try alloc.arena.alloc(Events.BuffAdditionEntry, 1);
            buff_entries[0] = .{
                .id = request.Id,
                .stack_count = stack_count,
                .is_active = request.IsActive,
                .duration_seconds = duration_seconds,
            };
            try events.enqueue(.buff_addition, .{
                .target = target,
                .instigator = instigator,
                .buffs = buff_entries,
            });
        },
    }

    txn.respond(.{ .ErrorCode = .Success });
}

fn requestDuration(time: anytype) !?f32 {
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

pub fn ApplyGameplayEffectPush(
    push: pb.ApplyGameplayEffectPush,
    common: ?pb.CombatCommon,
    combat_receive_pack: *std.ArrayList(pb.CombatReceiveData),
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
    const common_info = common orelse return;

    try buff_helper.execute_buff_effects(
        combat_receive_pack,
        common_info.EntityId,
        push.InstigatorId,
        &buff_data,
        scene,
        fs,
        io,
        query,
        alloc,
    );
}

test "requested buff duration validates explicit client values" {
    const Time = @FieldType(pb.OrderApplyBuffRequest, "Time");
    try std.testing.expectEqual(@as(?f32, 2), try requestDuration((pb.ApplyGameplayEffectRequest{ .Time = .{ .Duration = 2 } }).Time));
    try std.testing.expectEqual(@as(?f32, null), try requestDuration(null));
    try std.testing.expectEqual(@as(?f32, 1.5), try requestDuration(@as(Time, .{ .Duration = 1.5 })));
    try std.testing.expectEqual(@as(?f32, 0), try requestDuration(@as(Time, .{ .Duration = 0 })));
    try std.testing.expectEqual(@as(?f32, -1), try requestDuration(@as(Time, .{ .Duration = -1 })));

    try std.testing.expectError(
        error.InvalidBuffDuration,
        requestDuration(@as(Time, .{ .Duration = std.math.nan(f32) })),
    );
    try std.testing.expectError(
        error.InvalidBuffDuration,
        requestDuration(@as(Time, .{ .Duration = std.math.inf(f32) })),
    );
    try std.testing.expectError(
        error.InvalidBuffDuration,
        requestDuration(@as(Time, .{ .Duration = -std.math.inf(f32) })),
    );
    try std.testing.expectError(
        error.InvalidBuffDuration,
        requestDuration(@as(Time, .{ .Duration = std.math.floatMax(f32) })),
    );
}
