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

const log = std.log.scoped(.activity_signs);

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
    dungeon_comp: ?*const PlayerDungeonComponent,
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
        .dungeon_comp = dungeon_comp,
    };
}

pub fn onPreheatSignSurveyInfoRequest(
    txn: *Transaction(pb.PreheatSignSurveyInfoRequest),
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
    const ctx = makeCtx(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp, null);
    const r = simple_activity2.queryPreheatSign(ctx, txn.message.PreheatNodeId) catch |err| blk: {
        log.err("preheat survey query failed: {t}", .{err});
        break :blk simple_activity2.PreSignResult{ .code = pb.ErrorCode.InternalError };
    };
    txn.respond(.{ .Error = r.code, .PreheatSignSurveyInfo = r.survey });
}

pub fn onPreheatSignRewardRequest(
    txn: *Transaction(pb.PreheatSignRewardRequest),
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
    const ctx = makeCtx(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp, null);
    const r = simple_activity2.claimPreheatSign(ctx, txn.message.PreheatNodeId, txn.message.AnswerStatus) catch |err| blk: {
        log.err("preheat reward failed: {t}", .{err});
        break :blk simple_activity2.PreSignResult{ .code = pb.ErrorCode.InternalError };
    };
    txn.respond(.{ .Error = r.code, .PreheatSignSurveyInfo = r.survey });
}

pub fn onLifePointChallengeStartRequest(
    txn: *Transaction(pb.LifePointChallengeStartRequest),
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
    const ctx = makeCtx(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp, null);
    // The request carries the challenge to record as current; start means the
    // server stores it so CompleteLifePoint can find it.
    const code = simple_activity2.startLifePointChallenge(ctx, txn.message.Id) catch |err| blk: {
        log.err("life point start failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}

pub fn onFunPlayChallengeAwardRequest(
    txn: *Transaction(pb.FunPlayChallengeAwardRequest),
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
    const ctx = makeCtx(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp, dungeon_comp);
    const code = simple_activity2.claimFunPlayReward(ctx, txn.message.ChallengeId) catch |err| blk: {
        log.err("funplay award failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}

pub fn onWuWuKujiGachaRequest(
    txn: *Transaction(pb.WuWuKujiGachaRequest),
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
    const ctx = makeCtx(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp, null);
    const r = simple_activity2.drawKuji(ctx, txn.message.ActivityId) catch |err| blk: {
        log.err("kuji gacha failed: {t}", .{err});
        break :blk simple_activity2.KujiDrawResult{ .code = pb.ErrorCode.InternalError };
    };
    var awards: std.ArrayList(pb.SingleGachaAwardPb) = .empty;
    for (r.awards.items) |group| {
        awards.append(alloc.arena, .{
            .GroupId = group.Id,
            .Times = group.GroupRank,
            .ItemMap = group.PreItemMap,
        }) catch break;
    }
    txn.respond(.{ .ErrorCode = r.code, .Awards = awards });
}

comptime {
    if (!@hasDecl(pb, "PreheatSignSurveyInfoRequest")) @compileError("PreheatSignSurveyInfoRequest missing from pb");
    if (!@hasDecl(pb, "FunPlayChallengeAwardRequest")) @compileError("FunPlayChallengeAwardRequest missing from pb");
    if (!@hasDecl(pb, "WuWuKujiGachaRequest")) @compileError("WuWuKujiGachaRequest missing from pb");
}
