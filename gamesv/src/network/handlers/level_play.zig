const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const Transaction = @import("../handlers.zig").Transaction;
const Connection = @import("../Connection.zig");
const mem = @import("../../mem.zig");
const Assets = @import("../../data/Assets.zig");
const Scene = @import("../../logic/Scene.zig");
const quest_conditions = @import("../../logic/helpers/quest_conditions.zig");
const moon_building = @import("../../logic/helpers/moon_building.zig");
const BuildingInfo = @import("../../fs/BuildingInfo.zig");
const PlayerQuestComponent = @import("../../logic/component/player/PlayerQuestComponent.zig");
const PlayerSideQuestComponent = @import("../../logic/component/player/PlayerSideQuestComponent.zig");
const PlayerBasicComponent = @import("../../logic/component/player/PlayerBasicComponent.zig");
const PlayerDungeonComponent = @import("../../logic/component/player/PlayerDungeonComponent.zig");
const PlayerWorldComponent = @import("../../logic/component/player/PlayerWorldComponent.zig");
const PlayerInventoryComponent = @import("../../logic/component/player/PlayerInventoryComponent.zig");
const PlayerEchoComponent = @import("../../logic/component/player/PlayerEchoComponent.zig");
const FileSystem = common.FileSystem;
const world_reward = @import("../../logic/helpers/world_reward.zig");
const world_spawn = @import("../../logic/helpers/world_spawn.zig");
const log = std.log.scoped(.level_play);

fn nowSeconds(io: std.Io) i64 {
    return (std.Io.Clock.real).now(io).toSeconds();
}

fn bestPlayerPosition(scene: *Scene, player_id: i32) ?[3]f32 {
    for (scene.instance.players) |player| {
        if (player.id == player_id) return player.location;
    }
    return null;
}

fn gateCtx(
    assets: *const Assets,
    quest_comp: *const PlayerQuestComponent,
    side: *const PlayerSideQuestComponent,
    basic_comp: *const PlayerBasicComponent,
    world_comp: *const PlayerWorldComponent,
    dungeon_comp: *const PlayerDungeonComponent,
    inventory_comp: *const PlayerInventoryComponent,
    scene: ?*Scene,
    player_pos: ?[3]f32,
    building_info: ?*const BuildingInfo,
    fs: *common.FileSystem,
    arena: std.mem.Allocator,
) quest_conditions.Ctx {
    return .{
        .assets = assets,
        .qc = quest_comp,
        .sibling = &side.quest,
        .basic_comp = basic_comp,
        .world_comp = world_comp,
        .dungeon_comp = dungeon_comp,
        .inventory_comp = inventory_comp,
        .scene = scene,
        .scene_id = if (scene) |active| active.instance_id else 0,
        .player_pos = player_pos,
        .building_info = building_info,
        .fs = fs,
        .alloc_arena = arena,
    };
}

pub fn onLevelPlayStateListRequest(
    txn: *Transaction(pb.LevelPlayStateListRequest),
    assets: *const Assets,
    world_comp: *const PlayerWorldComponent,
    quest_comp: *const PlayerQuestComponent,
    side: *const PlayerSideQuestComponent,
    basic_comp: *const PlayerBasicComponent,
    dungeon_comp: *const PlayerDungeonComponent,
    inventory_comp: *const PlayerInventoryComponent,
    scene: *?Scene,
    fs: *common.FileSystem,
    alloc: mem.Alloc,
) !void {
    var active_scene: ?*Scene = null;
    var pos: ?[3]f32 = null;
    if (scene.*) |*s| {
        active_scene = s;
        pos = bestPlayerPosition(s, quest_comp.player_id);
    }
    const building_info = moon_building.readInfo(alloc.arena, fs, quest_comp.player_id);
    const building_slot: ?*BuildingInfo = if (building_info) |info|
        blk: {
            const slot = alloc.arena.create(BuildingInfo) catch break :blk null;
            slot.* = info;
            break :blk slot;
        }
    else
        null;
    const gate = gateCtx(assets, quest_comp, side, basic_comp, world_comp, dungeon_comp, inventory_comp, active_scene, pos, building_slot, fs, alloc.arena);

    var responses: std.ArrayList(pb.InstLevelPlayStateRsp) = .empty;
    for (txn.message.InstLevelPlayStateReqs.items) |req| {
        var rsp: pb.InstLevelPlayStateRsp = .{ .InstId = req.InstId };
        for (req.LevelPlayIds.items) |level_play_id| {
            const row = assets.tables.level_play_data.getDataById(level_play_id) orelse continue;
            const condition = row.Data.LevelPlayOpenCondition;
            const needs_check = condition != null and condition.?.Conditions != null;

            var settled = false;
            var state: i32 = 0;
            var complete: i32 = 0;
            var is_unlock = false;
            const hidden = false;
            if (world_comp.findLevelPlayClaim(level_play_id)) |claim| {
                if (claim.claim_count > 0) {
                    settled = true;
                    state = 3;
                    complete = claim.claim_count;
                }
            }
            if (!settled) {
                if (!needs_check) {
                    is_unlock = true;
                    state = 1;
                } else {
                    const verdict = quest_conditions.levelPlayGate(gate, row);
                    if (verdict.satisfied) {
                        is_unlock = true;
                        state = 1;
                    }
                }
            }

            try rsp.LevelPlayStateDict.append(alloc.arena, .{ .key = level_play_id, .value = state });
            try rsp.CompleteNumberDict.append(alloc.arena, .{ .key = level_play_id, .value = complete });
            try rsp.HideDict.append(alloc.arena, .{ .key = level_play_id, .value = hidden });
            // The client stores IsUnlockDict (LevelPlayReportModel.WSd,
            // GetLevelPlayIsUnlock); the field used to go out empty because it
            // was never appended here.
            try rsp.IsUnlockDict.append(alloc.arena, .{ .key = level_play_id, .value = is_unlock });
        }
        try responses.append(alloc.arena, rsp);
    }
    txn.respond(.{ .ErrorCode = .Success, .InstLevelPlayStateRsps = responses });
}

pub fn onLevelPlayVarListRequest(
    txn: *Transaction(pb.LevelPlayVarListRequest),
    assets: *const Assets,
    quest_comp: *const PlayerQuestComponent,
    alloc: mem.Alloc,
) !void {
    var infos: std.ArrayList(pb.MapEntry(i32, pb.LevelPlayVarInfo)) = .empty;
    for (txn.message.LevelPlayVarQueries.items) |query| {
        var vars: std.ArrayList(pb.MapEntry([]const u8, pb.VarDefinePb)) = .empty;
        for (assets.tables.level_play_mapping.items) |row| {
            if (row.Data.LevelPlayId != query.LevelPlayId) continue;
            for (row.Data.Vars, 0..) |name, i| {
                var define: pb.VarDefinePb = .{};
                if (quest_comp.info.findVar(0, name, query.LevelPlayId)) |entry| {
                    switch (entry.kind) {
                        1 => {
                            define.Value = .{ .Boolean = entry.bool_value };
                            define.VarType = 0;
                        },
                        2 => {
                            define.Value = .{ .String = entry.str_value };
                            define.VarType = 2;
                        },
                        else => {
                            define.Value = .{ .Int = entry.int_value };
                            define.VarType = 1;
                        },
                    }
                } else {
                    const default_int: i64 = if (row.Data.DefaultValues) |defaults|
                        (if (i < defaults.len) @intCast(defaults[i]) else 0)
                    else
                        0;
                    define.Value = .{ .Int = default_int };
                    define.VarType = 1;
                }
                try vars.append(alloc.arena, .{ .key = name, .value = define });
            }
        }
        try infos.append(alloc.arena, .{ .key = query.LevelPlayId, .value = .{ .ErrorCode = .Success, .Vars = vars } });
    }
    txn.respond(.{ .LevelPlayVarInfos = infos });
}

pub fn onGetLevelPlayRewardsRequest(
    txn: *Transaction(pb.GetLevelPlayRewardsRequest),
    assets: *const Assets,
    world_comp: *PlayerWorldComponent,
) !void {
    const level_play_id = txn.message.LevelPlayId;
    _ = assets;
    // The reward for a level play is paid by the world entity / chest it is
    // bound to (world_spawn records the claim at that moment). A client asking
    // here for a play the server has never seen completed has no reward owed;
    // report param error so it does not treat a closed play as claimable.
    if (world_comp.findLevelPlayClaim(level_play_id) == null) {
        txn.respond(.{ .ErrorCode = .RequestParamError });
        return;
    }
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn onLevelPlayOpenRequest(
    txn: *Transaction(pb.LevelPlayOpenRequest),
    assets: *const Assets,
    world_comp: *const PlayerWorldComponent,
    quest_comp: *const PlayerQuestComponent,
    side: *const PlayerSideQuestComponent,
    basic_comp: *const PlayerBasicComponent,
    dungeon_comp: *const PlayerDungeonComponent,
    inventory_comp: *const PlayerInventoryComponent,
    scene: *?Scene,
    conn: *Connection,
    io: std.Io,
    fs: *common.FileSystem,
    alloc: mem.Alloc,
) !void {
    const level_play_id = txn.message.LevelPlayId;
    if (world_comp.findLevelPlayClaim(level_play_id)) |claim| {
        if (claim.claim_count > 0) {
            // A play already completed (its reward was recorded) is not reopened;
            // report state 3 so a retried open is treated as satisfied, not failed.
            txn.respond(.{ .ErrorCode = .Success, .LevelPlayId = level_play_id });
            return;
        }
    }
    const row = assets.tables.level_play_data.getDataById(level_play_id) orelse {
        txn.respond(.{ .ErrorCode = .Success, .LevelPlayId = level_play_id });
        return;
    };
    var active_scene: ?*Scene = null;
    var pos: ?[3]f32 = null;
    if (scene.*) |*s| {
        active_scene = s;
        pos = bestPlayerPosition(s, quest_comp.player_id);
    }
    const building_info = moon_building.readInfo(alloc.arena, fs, quest_comp.player_id);
    const building_slot: ?*BuildingInfo = if (building_info) |info|
        blk: {
            const slot = alloc.arena.create(BuildingInfo) catch break :blk null;
            slot.* = info;
            break :blk slot;
        }
    else
        null;
    const gate = gateCtx(assets, quest_comp, side, basic_comp, world_comp, dungeon_comp, inventory_comp, active_scene, pos, building_slot, fs, alloc.arena);
    const verdict = quest_conditions.levelPlayGate(gate, row);
    if (!verdict.satisfied) {
        log.info("level play {d} open refused ({s})", .{ level_play_id, verdict.type });
        txn.respond(.{ .ErrorCode = .InternalError, .LevelPlayId = level_play_id });
        return;
    }

    txn.respond(.{ .ErrorCode = .Success, .LevelPlayId = level_play_id });

    // The client runs LevelPlayOpenActions from the config itself, but only
    // reaches them when a LevelPlayOpenAction context arrives on the wire; the
    // open response alone does not execute them.
    conn.push(alloc.gpa, io, pb.LevelEventNotify{
        .PlayerId = quest_comp.player_id,
        .IncId = level_play_id,
        .GameCtx = .{
            .CtxType = .LevelPlayOpenAction,
            .CtxInfo = .{ .LevelPlayOpenAction = .{ .LevelPlayId = level_play_id } },
        },
        .TotalCount = 1,
    }) catch |err| {
        log.warn("failed to push level play open action: {t}", .{err});
    };

    var infos: std.ArrayList(pb.LevelPlayInfo) = .empty;
    infos.append(alloc.arena, .{
        .Id = level_play_id,
        .IsFirst = false,
        .State = 2,
        .UpdateTime = nowSeconds(io),
        .GetRewardCount = if (world_comp.findLevelPlayClaim(level_play_id)) |c| c.claim_count else 0,
    }) catch {};
    conn.push(alloc.gpa, io, pb.LevelPlayInfoNotify{ .LevelPlayInfo = infos }) catch |err| {
        log.warn("failed to push level play info after open: {t}", .{err});
    };
    conn.push(alloc.gpa, io, pb.LevelPlayStateNotify{
        .Id = level_play_id,
        .CompleteNumber = 0,
        .State = 2,
    }) catch |err| {
        log.warn("failed to push level play state after open: {t}", .{err});
    };
}

// The interactive reward entity (a "level play reward" chest on the map) is
// claimed when the player interacts with it; the client sends the entity id
// here. world_spawn owns the spawned-entity ledger and pays the bound reward
// exactly once, so we defer to its treasure-box entry instead of re-paying.
pub fn onLevelPlayRewardRequest(
    txn: *Transaction(pb.LevelPlayRewardRequest),
    scene: *Scene,
    world_comp: *PlayerWorldComponent,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    echo_comp: *PlayerEchoComponent,
    conn: *Connection,
    fs: *FileSystem,
    io: std.Io,
    assets: *const Assets,
    alloc: mem.Alloc,
) !void {
    const entity_id = txn.message.EntityId;
    if (entity_id <= 0) {
        txn.respond(.{ .ErrorCode = .RequestParamError });
        return;
    }
    const ctx: world_spawn.Ctx = .{
        .scene = scene,
        .world_comp = world_comp,
        .basic_comp = basic_comp,
        .inventory_comp = inventory_comp,
        .conn = conn,
        .fs = fs,
        .assets = assets,
        .alloc = alloc,
        .io = io,
        .echo_comp = echo_comp,
    };
    // A reward entity that is not (or is no longer) spawned has nothing to pay;
    // reporting param error keeps the client from treating it as claimable.
    if (world_spawn.onLevelPlayReward(ctx, entity_id)) {
        txn.respond(.{ .ErrorCode = .Success });
    } else {
        txn.respond(.{ .ErrorCode = .RequestParamError });
    }
}

// Loop teleport volumes run a per-volume teleport route entirely on the
// server; the client only asks which met-condition ids it should include in a
// subsequent scene transition. No persistent teleport state exists for them in
// the 4.0 world, so acknowledge with an empty met set (a legal response the
// controller treats as "no conditions gated this trigger").
pub fn onLoopTeleportVolumeActionRequest(
    txn: *Transaction(pb.LoopTeleportVolumeActionRequest),
) !void {
    txn.respond(.{ .ErrorCode = .Success });
}
