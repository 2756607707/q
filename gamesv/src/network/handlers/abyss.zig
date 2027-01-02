const std = @import("std");
const pb = @import("proto").pb;
const mem = @import("../../mem.zig");
const common = @import("common");
const Assets = @import("../../data/Assets.zig");
const Transaction = @import("../handlers.zig").Transaction;
const EventQueue = @import("../../logic/EventQueue.zig");
const PlayerBasicComponent = @import("../../logic/component/player/PlayerBasicComponent.zig");
const PlayerInventoryComponent = @import("../../logic/component/player/PlayerInventoryComponent.zig");
const PlayerRoleComponent = @import("../../logic/component/player/PlayerRoleComponent.zig");
const PlayerWeaponComponent = @import("../../logic/component/player/PlayerWeaponComponent.zig");
const PlayerEchoComponent = @import("../../logic/component/player/PlayerEchoComponent.zig");
const PlayerQuestComponent = @import("../../logic/component/player/PlayerQuestComponent.zig");
const PlayerSideQuestComponent = @import("../../logic/component/player/PlayerSideQuestComponent.zig");
const PlayerDungeonComponent = @import("../../logic/component/player/PlayerDungeonComponent.zig");
const simple_activity2 = @import("../../logic/helpers/simple_activity2.zig");
const activity_progress = @import("../../logic/helpers/activity_progress.zig");
const h2 = @import("../../logic/helpers/activity_heavy_h2.zig");

const log = std.log.scoped(.abyss);

fn makeCtx(
    txn: anytype,
    alloc: mem.Alloc,
    io: std.Io,
    fs: *common.FileSystem,
    assets: *const Assets,
    events: *EventQueue,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    role_comp: *PlayerRoleComponent,
    weapon_comp: *PlayerWeaponComponent,
    echo_comp: *PlayerEchoComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
) simple_activity2.Ctx {
    return .{
        .alloc = alloc,
        .io = io,
        .fs = fs,
        .assets = assets,
        .events = events,
        .conn = txn.conn,
        .player_id = basic_comp.player_id,
        .basic_comp = basic_comp,
        .inventory_comp = inventory_comp,
        .role_comp = role_comp,
        .weapon_comp = weapon_comp,
        .echo_comp = echo_comp,
        .quest_comp = quest_comp,
        .side_quest_comp = side_quest_comp,
    };
}

// AbyssSelfPassRequest reports one challenge the player cleared. The response
// carries the player's cumulative self-pass list; the challenge-id passes are
// the only values worth reporting (pass time / wave are unknown server-side).
fn selfPassList(ctx: simple_activity2.Ctx, alloc: std.mem.Allocator) !std.ArrayList(pb.AbyssChallengeInfo) {
    var out: std.ArrayList(pb.AbyssChallengeInfo) = .empty;
    const activity_id = h2.resolveActivityId(ctx.assets, 0, .Abyss);
    if (activity_id == 0) return out;
    const info = simple_activity2.loadInfo(ctx.fs, alloc, ctx.player_id);
    for (ctx.assets.tables.abyss_inst.items) |row| {
        if (row.ActivityId != activity_id) continue;
        if (simple_activity2.getValue(info, activity_id, 5121, row.Id) <= 0) continue;
        try out.append(alloc, .{
            .ChallengeId = row.Id,
            .IsSingle = true,
            .OwnerId = ctx.player_id,
            .PassWave = 0,
            .PassTime = 0,
        });
    }
    return out;
}

pub fn onAbyssSelfPassRequest(
    txn: *Transaction(pb.AbyssSelfPassRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *common.FileSystem,
    assets: *const Assets,
    events: *EventQueue,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    role_comp: *PlayerRoleComponent,
    weapon_comp: *PlayerWeaponComponent,
    echo_comp: *PlayerEchoComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
    dungeon_comp: *const PlayerDungeonComponent,
) !void {
    var ctx = makeCtx(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp);
    ctx.dungeon_comp = dungeon_comp;
    const current_instance: i32 = dungeon_comp.info.current_instance_id;
    // AbyssSelfPassResponse carries no ErrorCode, so a rejected pass can only
    // be expressed by not growing the list. Log the code and answer with the
    // unchanged list rather than pretending the write happened.
    if (h2.abyssSelfPass(ctx, txn.message.Id, current_instance)) |code| {
        if (code != .Success) {
            log.warn("abyss self pass rejected: {t} challenge={d} inst={d}", .{ code, txn.message.Id, current_instance });
        }
    } else |err| {
        log.err("abyss self pass failed: {t}", .{err});
    }
    const list = try selfPassList(ctx, alloc.arena);
    txn.respond(.{ .SelfPassData = list });
}

pub fn onAbyssLikeRequest(
    txn: *Transaction(pb.AbyssLikeRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *common.FileSystem,
    assets: *const Assets,
    events: *EventQueue,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    role_comp: *PlayerRoleComponent,
    weapon_comp: *PlayerWeaponComponent,
    echo_comp: *PlayerEchoComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
) !void {
    const ctx = makeCtx(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp);
    const code = h2.abyssLike(ctx, 0, txn.message.PlayerId) catch |err| blk: {
        log.err("abyss like failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}

pub fn onAbyssLittleRoleLevelUpRequest(
    txn: *Transaction(pb.AbyssLittleRoleLevelUpRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *common.FileSystem,
    assets: *const Assets,
    events: *EventQueue,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    role_comp: *PlayerRoleComponent,
    weapon_comp: *PlayerWeaponComponent,
    echo_comp: *PlayerEchoComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
) !void {
    const ctx = makeCtx(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp);
    // AbyssLittleRoleLevelUpRequest Level is the *target* level, not a delta.
    const target = @max(txn.message.Level, 1);
    const cur = h2.abyssRoleLevelOf(ctx, txn.message.Id);
    const delta = target - cur;
    const r = h2.abyssDangoLevelUp(ctx, 0, txn.message.Id, delta) catch |err| blk: {
        log.err("abyss little role level up failed: {t}", .{err});
        break :blk h2.LevelUpResult{ .code = pb.ErrorCode.InternalError, .level = 0 };
    };
    txn.respond(.{ .ErrorCode = r.code });
}

pub fn onAbyssRewardRequest(
    txn: *Transaction(pb.AbyssRewardRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *common.FileSystem,
    assets: *const Assets,
    events: *EventQueue,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    role_comp: *PlayerRoleComponent,
    weapon_comp: *PlayerWeaponComponent,
    echo_comp: *PlayerEchoComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
) !void {
    const ctx = makeCtx(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp);
    var ids: std.ArrayList(i32) = .empty;
    if (txn.message.Id > 0) try ids.append(alloc.arena, txn.message.Id);
    for (txn.message.Ids.items) |id| try ids.append(alloc.arena, id);
    const code = h2.abyssClaimReward(ctx, 0, ids.items) catch |err| blk: {
        log.err("abyss reward failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}

pub fn onAbyssPluginPutRequest(
    txn: *Transaction(pb.AbyssPluginPutRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *common.FileSystem,
    assets: *const Assets,
    events: *EventQueue,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    role_comp: *PlayerRoleComponent,
    weapon_comp: *PlayerWeaponComponent,
    echo_comp: *PlayerEchoComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
) !void {
    const ctx = makeCtx(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp);
    const code = h2.abyssPutPlugin(ctx, 0, txn.message.LittleRoleId, txn.message.EquipItems.items) catch |err| blk: {
        log.err("abyss plugin put failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}

pub fn onAbyssPluginSynthesisRequest(
    txn: *Transaction(pb.AbyssPluginSynthesisRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *common.FileSystem,
    assets: *const Assets,
    events: *EventQueue,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    role_comp: *PlayerRoleComponent,
    weapon_comp: *PlayerWeaponComponent,
    echo_comp: *PlayerEchoComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
) !void {
    const ctx = makeCtx(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp);
    const result = h2.abyssPluginSynthesis(ctx, 0, txn.message.PluginItemIncrId.items) catch |err| blk: {
        log.err("abyss plugin synthesis failed: {t}", .{err});
        break :blk h2.SynthesisResult{ .code = pb.ErrorCode.InternalError };
    };
    txn.respond(.{ .ErrorCode = result.code, .OutputItems = result.output });
}

pub fn onAbyssRankListRequest(
    txn: *Transaction(pb.AbyssRankListRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *common.FileSystem,
    assets: *const Assets,
    events: *EventQueue,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    role_comp: *PlayerRoleComponent,
    weapon_comp: *PlayerWeaponComponent,
    echo_comp: *PlayerEchoComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
) !void {
    const ctx = makeCtx(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp);
    // There is no cross-player pass ledger server-side (single-player shard),
    // so the friend board stays empty and the self board is the same list
    // AbyssSelfPassResponse carries. The IsSingle flag marks them as self rows.
    var self_list: std.ArrayList(pb.AbyssChallengeInfo) = .empty;
    if (txn.message.Id >= 0) {
        self_list = selfPassList(ctx, alloc.arena) catch .empty;
    }
    txn.respond(.{
        .ErrorCode = pb.ErrorCode.Success,
        .FriendPassData = .empty,
        .SelfPassData = self_list,
    });
}

pub fn onAbyssShowNameRequest(
    txn: *Transaction(pb.AbyssShowNameRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *common.FileSystem,
    assets: *const Assets,
    events: *EventQueue,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    role_comp: *PlayerRoleComponent,
    weapon_comp: *PlayerWeaponComponent,
    echo_comp: *PlayerEchoComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
) !void {
    const ctx = makeCtx(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp);
    // The setting only affects how a pass row is rendered for other players;
    // with a single-player board there is nothing to publish, so record the
    // choice per challenge in the ledger and report success. Reading it back
    // keeps the toggle stable across sessions.
    const activity_id = h2.resolveActivityId(assets, 0, .Abyss);
    if (activity_id != 0 and txn.message.ChallengeId > 0) {
        var info = simple_activity2.loadInfo(fs, alloc.arena, basic_comp.player_id);
        info = activity_progress.set(
            alloc.arena,
            info,
            activity_id,
            h2.grp_ab_show_name,
            txn.message.ChallengeId,
            if (txn.message.ShowName) 1 else 0,
        ) catch info;
        if (!simple_activity2.saveInfo(fs, alloc.arena, basic_comp.player_id, info)) {
            txn.respond(.{ .ErrorCode = .InternalError });
            return;
        }
    }
    _ = ctx;
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn onAbyssReviveCharacterRequest(
    txn: *Transaction(pb.AbyssReviveCharacterRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *common.FileSystem,
    assets: *const Assets,
    events: *EventQueue,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    role_comp: *PlayerRoleComponent,
    weapon_comp: *PlayerWeaponComponent,
    echo_comp: *PlayerEchoComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
) !void {
    // The per-layer revive budget is authenticated data (AbyssInst.ReviveTimes),
    // so the server is what counts the revives down: a client that keeps asking
    // past the budget has to be refused, not acknowledged.
    const ctx = makeCtx(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp);
    var cur_inst: i32 = 0;
    if (ctx.dungeon_comp) |d| cur_inst = d.info.current_instance_id;
    const code = h2.abyssReviveCharacter(
        ctx,
        0,
        0,
        cur_inst,
        txn.message.ReviveAll,
        txn.message.RoleId,
    ) catch |err| blk: {
        log.err("abyss revive failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}

pub fn onAbyssChallengeGotoNextRoomRequest(
    txn: *Transaction(pb.AbyssChallengeGotoNextRoomRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *common.FileSystem,
    assets: *const Assets,
    events: *EventQueue,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    role_comp: *PlayerRoleComponent,
    weapon_comp: *PlayerWeaponComponent,
    echo_comp: *PlayerEchoComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
) !void {
    const ctx = makeCtx(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp);
    // Room transitions are client-driven (the client loads the room sublevel
    // itself), so the server only proves the transition is reachable: the
    // request's RoomId must be an authored AbyssRoom, and the layer the player
    // is standing in must own a route (AbyssInst.RouteId -> AbyssRoute.Floor).
    // Anything else is a bad request rather than a no-op success.
    const activity_id = h2.resolveActivityId(assets, 0, .Abyss);
    if (activity_id == 0) {
        txn.respond(.{ .ErrorCode = pb.ErrorCode.ErrActivityNotOpenTip });
        return;
    }
    if (txn.message.RoomId <= 0 or assets.tables.abyss_room.getDataById(txn.message.RoomId) == null) {
        txn.respond(.{ .ErrorCode = pb.ErrorCode.RequestParamError });
        return;
    }
    // The layer the player stands in supplies its authored route; a layer with
    // no route has no authored floor plan, so the room claim fails closed.
    var route_id: i32 = 0;
    if (ctx.dungeon_comp) |d| {
        for (assets.tables.abyss_inst.items) |row| {
            if (row.ActivityId != activity_id) continue;
            if (row.InstId != d.info.current_instance_id) continue;
            route_id = row.RouteId;
            break;
        }
    }
    if (route_id <= 0) {
        txn.respond(.{ .ErrorCode = pb.ErrorCode.ErrMoonTargetNoFinish });
        return;
    }
    var floor_count: i32 = 0;
    for (assets.tables.abyss_route.items) |row| {
        if (row.RouteId != route_id) continue;
        if (row.Floor > floor_count) floor_count = row.Floor;
    }
    if (floor_count <= 0) {
        txn.respond(.{ .ErrorCode = pb.ErrorCode.ErrMoonTargetNoFinish });
        return;
    }
    txn.respond(.{ .ErrorCode = pb.ErrorCode.Success });
}

pub fn onAbyssChallengeUnlockRequest(
    txn: *Transaction(pb.AbyssChallengeUnlockRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *common.FileSystem,
    assets: *const Assets,
    events: *EventQueue,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    role_comp: *PlayerRoleComponent,
    weapon_comp: *PlayerWeaponComponent,
    echo_comp: *PlayerEchoComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
) !void {
    _ = alloc;
    _ = io;
    _ = fs;
    _ = assets;
    _ = events;
    _ = basic_comp;
    _ = inventory_comp;
    _ = role_comp;
    _ = weapon_comp;
    _ = echo_comp;
    _ = quest_comp;
    _ = side_quest_comp;
    // AbyssInst's opening gate (ConditionId) is evaluated by buildDangoAbyss,
    // which already lists every inst the client can see; there is no separate
    // unlock bit, so accept and let the data reflect it.
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn onAbyssChallengeQuitRequest(
    txn: *Transaction(pb.AbyssChallengeQuitRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *common.FileSystem,
    assets: *const Assets,
    events: *EventQueue,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    role_comp: *PlayerRoleComponent,
    weapon_comp: *PlayerWeaponComponent,
    echo_comp: *PlayerEchoComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
    dungeon_comp: *const PlayerDungeonComponent,
) !void {
    const ctx = makeCtx(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp);
    // A quit ends the layer just like a pass does, so it has to hand the
    // revive budget back; otherwise the revives spent in an abandoned run are
    // gone for good. The request names nothing, so the layer comes from the
    // instance the player stands in.
    const inst: i32 = dungeon_comp.info.current_instance_id;
    const code = h2.abyssQuitChallenge(ctx, 0, inst) catch pb.ErrorCode.InternalError;
    txn.respond(.{ .ErrorCode = code });
}
