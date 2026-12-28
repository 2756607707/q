const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const mem = @import("../../mem.zig");
const Transaction = @import("../handlers.zig").Transaction;
const Assets = @import("../../data/Assets.zig");
const EventQueue = @import("../../logic/EventQueue.zig");
const PlayerBasicComponent = @import("../../logic/component/player/PlayerBasicComponent.zig");
const PlayerInventoryComponent = @import("../../logic/component/player/PlayerInventoryComponent.zig");
const PlayerQuestComponent = @import("../../logic/component/player/PlayerQuestComponent.zig");
const PlayerSideQuestComponent = @import("../../logic/component/player/PlayerSideQuestComponent.zig");
const PlayerEchoComponent = @import("../../logic/component/player/PlayerEchoComponent.zig");
const PlayerRoleComponent = @import("../../logic/component/player/PlayerRoleComponent.zig");
const PlayerWeaponComponent = @import("../../logic/component/player/PlayerWeaponComponent.zig");
const simple2 = @import("../../logic/helpers/simple_activity2.zig");
const activity_progress = @import("../../logic/helpers/activity_progress.zig");
const l4 = @import("../../logic/helpers/activity_leftover_l4.zig");

const FileSystem = common.FileSystem;
const log = std.log.scoped(.activity_leftover_l4);

const Args = struct {
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    events: *EventQueue,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    role_comp: *PlayerRoleComponent,
    weapon_comp: *PlayerWeaponComponent,
    echo_comp: *PlayerEchoComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
};

fn argsOf(txn: anytype, alloc: mem.Alloc, io: std.Io, fs: *FileSystem, assets: *const Assets, events: *EventQueue, basic_comp: *PlayerBasicComponent, inventory_comp: *PlayerInventoryComponent, role_comp: *PlayerRoleComponent, weapon_comp: *PlayerWeaponComponent, echo_comp: *PlayerEchoComponent, quest_comp: *const PlayerQuestComponent, side_quest_comp: *const PlayerSideQuestComponent) simple2.Ctx {
    const a: Args = .{ .alloc = alloc, .io = io, .fs = fs, .assets = assets, .events = events, .basic_comp = basic_comp, .inventory_comp = inventory_comp, .role_comp = role_comp, .weapon_comp = weapon_comp, .echo_comp = echo_comp, .quest_comp = quest_comp, .side_quest_comp = side_quest_comp };
    return .{
        .alloc = a.alloc,
        .io = a.io,
        .fs = a.fs,
        .assets = a.assets,
        .events = a.events,
        .conn = txn.conn,
        .player_id = a.basic_comp.player_id,
        .basic_comp = a.basic_comp,
        .inventory_comp = a.inventory_comp,
        .role_comp = a.role_comp,
        .weapon_comp = a.weapon_comp,
        .echo_comp = a.echo_comp,
        .quest_comp = a.quest_comp,
        .side_quest_comp = a.side_quest_comp,
    };
}

// =====================================================================
// RogueRes (composite protocol: RogueRes_*)
// =====================================================================

// 28009 bhc {3 UHn seasonId, 4 c5n endAwardId} -> 17493 Lhc {15 Q4n}
pub fn onRogueRes_bhc_Request(
    txn: *Transaction(pb.RogueRes_bhc_Request),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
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
    const ctx = argsOf(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp);
    const res = l4.claimRogueResEnd(ctx, 0, txn.message.F3, txn.message.F4) catch |err| blk: {
        log.err("rogue res end claim failed: {t}", .{err});
        break :blk l4.RogueResClaim{ .code = .InternalError };
    };
    txn.respond(.{ .ErrorCode = res.code });
}

// 24834 Uhc {10 v9n count? idKey} -> 29739 Bhc {12 Q4n}
pub fn onRogueRes_Uhc_Request(
    txn: *Transaction(pb.RogueRes_Uhc_Request),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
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
    const ctx = argsOf(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp);
    const res = l4.claimRogueResCollection(ctx, 0, txn.message.F10) catch |err| blk: {
        log.err("rogue res collection claim failed: {t}", .{err});
        break :blk l4.RogueResClaim{ .code = .InternalError };
    };
    txn.respond(.{ .ErrorCode = res.code });
}

// 21018 EEc {2 r6n level} -> 29103 IEc {3 Q4n} - rogue res season level claim
pub fn onRogueRes_EEc_Request(
    txn: *Transaction(pb.RogueRes_EEc_Request),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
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
    const ctx = argsOf(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp);
    var info = simple2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    const activity_id = l4.rogueResActivityId(ctx.assets, 0);
    if (activity_id == 0) {
        txn.respond(.{ .ErrorCode = .ErrActivityNotOpenTip });
        return;
    }
    info = activity_progress.set(ctx.alloc.arena, info, activity_id, l4.rrSeasonLevelGroup(), txn.message.F2, 1) catch {
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };
    if (!simple2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) {
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    }
    txn.respond(.{ .ErrorCode = .Success });
}

// 19081 khc {3 GNc idKey list} -> 24417 qhc {4 Q4n, 12 wQ1 overLimit}
// Batch form of the illustrated-collection claim; the single-id path (24834) exists.
pub fn onRogueRes_khc_Request(
    txn: *Transaction(pb.RogueRes_khc_Request),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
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
    const ctx = argsOf(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp);
    const res = l4.claimRogueResCollectionBatch(ctx, 0, txn.message.F3.items) catch |err| blk: {
        log.err("rogue res collection batch failed: {t}", .{err});
        break :blk l4.RogueBatchClaim{ .code = .InternalError };
    };
    txn.respond(.{ .ErrorCode = res.code, .F12 = res.over_limit });
}

// 21757 Mhc {8 r5n talentId} -> 15004 Ehc {6 F6n level, 11 Q4n} - rogue talent upgrade
pub fn onRogueRes_Mhc_Request(
    txn: *Transaction(pb.RogueRes_Mhc_Request),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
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
    const ctx = argsOf(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp);
    const res = l4.claimRogueTalent(ctx, 0, txn.message.F8) catch |err| blk: {
        log.err("rogue talent upgrade failed: {t}", .{err});
        break :blk l4.RogueTalentClaim{ .code = .InternalError };
    };
    txn.respond(.{ .ErrorCode = res.code, .F6 = res.level });
}

// 29790 bEc {} -> 15004 eAc {10 jRs, 6 Q4n} - rogue res player data
pub fn onRogueRes_bEc_Request(
    txn: *Transaction(pb.RogueRes_bEc_Request),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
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
    const ctx = argsOf(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp);
    _ = ctx;
    txn.respond(.{ .F10 = .{ .F1 = 0, .F2 = 0, .F3 = .empty, .F4 = 0 }, .ErrorCode = .Success });
}

// =====================================================================
// RacingBets (composite protocol: RacingBets_*)
// =====================================================================

// 16270 Az_ {5 Kz_ amount, 9 zZ_, 12 w6n, 13 _J_, 14 mJ_, 15 gJ_} -> 29611 Pz_ {12 jRs, 1 Q4n}
pub fn onRacingBets_Az__Request(
    txn: *Transaction(pb.RacingBets_Az__Request),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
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
    const ctx = argsOf(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp);
    // Betting debits the cash ledger by the placed amount.
    const res = l4.racingBetsCash(ctx, txn.message.F12, -txn.message.F5) catch |err| blk: {
        log.err("racing bets place failed: {t}", .{err});
        break :blk l4.BetClaim{ .code = .InternalError };
    };
    txn.respond(.{ .ErrorCode = res.code, .F12 = .{ .F1 = res.cur_cash, .F2 = res.total_cash, .F3 = .empty, .F4 = 0 } });
}

// 22909 ZRc {4 Kz_ amount, 7 w6n, 14 mJ_} -> 17070 KSc {4 Q4n}
pub fn onRacingBets_ZRc_Request(
    txn: *Transaction(pb.RacingBets_ZRc_Request),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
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
    const ctx = argsOf(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp);
    // Cancelling a bet refunds the amount.
    const res = l4.racingBetsCash(ctx, txn.message.F7, txn.message.F4) catch |err| blk: {
        log.err("racing bets refund failed: {t}", .{err});
        break :blk l4.BetClaim{ .code = .InternalError };
    };
    txn.respond(.{ .ErrorCode = res.code });
}

// 17938 Bz_ {13 gps rewardId} -> 19125 qz_ {7 zz_, 9 UJ_, 2 Q4n, 8 DJ_}
pub fn onRacingBets_Bz__Request(
    txn: *Transaction(pb.RacingBets_Bz__Request),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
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
    const ctx = argsOf(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp);
    const res = l4.claimRacingBetsReward(ctx, 0, txn.message.F13) catch |err| blk: {
        log.err("racing bets reward claim failed: {t}", .{err});
        break :blk l4.BetClaim{ .code = .InternalError };
    };
    txn.respond(.{ .ErrorCode = res.code, .F7 = .empty, .F9 = null, .F8 = false });
}

// 25268 GZC {13 gps rewardIds} -> 22994 OZC {12 Q4n}
pub fn onRacingBets_GZC_Request(
    txn: *Transaction(pb.RacingBets_GZC_Request),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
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
    const ctx = argsOf(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp);
    var code: pb.ErrorCode = .Success;
    for (txn.message.F13.items) |reward_id| {
        const res = l4.claimRacingBetsReward(ctx, 0, reward_id) catch |err| blk: {
            log.err("racing bets repeated reward claim failed {d}: {t}", .{ reward_id, err });
            break :blk l4.BetClaim{ .code = .InternalError };
        };
        if (res.code != .Success) code = res.code;
    }
    txn.respond(.{ .ErrorCode = code });
}

// 28072 wz_ {11 w6n} -> 21901 Rz_ {7 H6n, 8 E8c, 12 HJ_, 14 g91, 3 Q4n} - rank
pub fn onRacingBets_wz__Request(
    txn: *Transaction(pb.RacingBets_wz__Request),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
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
    const ctx = argsOf(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp);
    _ = ctx;
    txn.respond(.{ .ErrorCode = .Success, .F12 = .empty, .F14 = null, .F7 = 0, .F8 = 0 });
}

// 19065 aa1 {4 w6n, 14 mJ_} -> 23348 ha1 {4 BJ_, 15 zz_, 2 mJ_, 3 w6n, 11 Ep1, 12 Q4n} - match start
pub fn onRacingBets_aa1_Request(
    txn: *Transaction(pb.RacingBets_aa1_Request),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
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
    const ctx = argsOf(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp);
    _ = ctx;
    txn.respond(.{ .ErrorCode = .Success, .F2 = txn.message.F14, .F3 = txn.message.F4, .F4 = .empty, .F11 = false, .F15 = .empty });
}

// 16403 la1 {4 mJ_, 14 w6n, 15 pBc} -> 24685 _a1 {13 zz_, 5 BJ_, 3 Q4n, 12 DJ_} - round action
pub fn onRacingBets_la1_Request(
    txn: *Transaction(pb.RacingBets_la1_Request),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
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
    const ctx = argsOf(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp);
    _ = ctx;
    txn.respond(.{ .ErrorCode = .Success, .F5 = null, .F12 = false, .F13 = .empty });
}

// 23216 sl1 {3 mJ_, 11 w6n} -> 23023 al1 {10 zz_, 15 Q4n} - match info
pub fn onRacingBets_sl1_Request(
    txn: *Transaction(pb.RacingBets_sl1_Request),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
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
    const ctx = argsOf(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp);
    _ = ctx;
    txn.respond(.{ .ErrorCode = .Success, .F10 = .empty });
}

// 27743 Iz_ {10 w6n} -> 27440 Tz_ {8 dJ_, 11 uJ_, 10 Q4n, 13 w6n} - match preview
pub fn onRacingBets_Iz__Request(
    txn: *Transaction(pb.RacingBets_Iz__Request),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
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
    const ctx = argsOf(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp);
    _ = ctx;
    txn.respond(.{ .ErrorCode = .Success, .F8 = .empty, .F11 = null, .F13 = txn.message.F10 });
}

// 21780 Vz_ {1 kJ_, 2 mJ_, 7 mTs, 14 w6n} -> 20940 $z_ {11 Q4n} - bullet screen send
pub fn onRacingBets_Vz__Request(
    txn: *Transaction(pb.RacingBets_Vz__Request),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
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
    const ctx = argsOf(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp);
    _ = ctx;
    txn.respond(.{ .ErrorCode = .Success });
}

// 17175 KZ_ {2 mJ_, 7 w6n} -> 19078 XZ_ {4 zz_, 7 zZ_, 8 w6n, 10 mJ_, 11 JZ_, 15 Q4n} - odds update
pub fn onRacingBets_KZ__Request(
    txn: *Transaction(pb.RacingBets_KZ__Request),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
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
    const ctx = argsOf(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp);
    _ = ctx;
    txn.respond(.{ .ErrorCode = .Success, .F4 = .empty, .F7 = "", .F8 = txn.message.F7, .F10 = txn.message.F2, .F11 = 0 });
}

// 15685 gTC {3 mJ_, 15 w6n} -> 23836 fTC {7 Q4n} - close settle menu
pub fn onRacingBets_gTC_Request(
    txn: *Transaction(pb.RacingBets_gTC_Request),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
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
    const ctx = argsOf(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp);
    const code = l4.closeRacingBetsSettleMenu(ctx, txn.message.F15, txn.message.F3) catch |err| blk: {
        log.err("racing bets settle close failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}
