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
    _ = h2.abyssSelfPass(ctx, txn.message.Id, current_instance) catch |err| blk: {
        log.err("abyss self pass failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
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
    // Quitting a challenge is purely client-side cleanup; the run's result
    // never advanced anything server-side (AbyssSelfPass is the only writer).
    txn.respond(.{ .ErrorCode = .Success });
}
