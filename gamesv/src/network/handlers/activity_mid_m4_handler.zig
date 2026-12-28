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
const PlayerDungeonComponent = @import("../../logic/component/player/PlayerDungeonComponent.zig");
const simple2 = @import("../../logic/helpers/simple_activity2.zig");
const m4 = @import("../../logic/helpers/activity_mid_m4_logic.zig");

const FileSystem = common.FileSystem;
const log = std.log.scoped(.activity_mid_m4);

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
    dungeon_comp: ?*const PlayerDungeonComponent = null,
};

fn makeCtx(txn: anytype, a: Args) simple2.Ctx {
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
        .dungeon_comp = a.dungeon_comp,
    };
}

// 26061 Wg_ {} -> 27490 Q4n@10 (MowTower settlement)
pub fn onAct26061Request(
    txn: *Transaction(pb.Act26061Request),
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
    const ctx = makeCtx(txn, .{ .alloc = alloc, .io = io, .fs = fs, .assets = assets, .events = events, .basic_comp = basic_comp, .inventory_comp = inventory_comp, .role_comp = role_comp, .weapon_comp = weapon_comp, .echo_comp = echo_comp, .quest_comp = quest_comp, .side_quest_comp = side_quest_comp });
    const code = m4.mowTowerSettle(ctx) catch |err| blk: {
        log.err("mowtower settle failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}

// 16582 Yg_ {7 N6n rewardId} -> 17233 Q4n@9 (MowTower level reward)
pub fn onAct16582Request(
    txn: *Transaction(pb.Act16582Request),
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
    const ctx = makeCtx(txn, .{ .alloc = alloc, .io = io, .fs = fs, .assets = assets, .events = events, .basic_comp = basic_comp, .inventory_comp = inventory_comp, .role_comp = role_comp, .weapon_comp = weapon_comp, .echo_comp = echo_comp, .quest_comp = quest_comp, .side_quest_comp = side_quest_comp });
    const code = m4.mowTowerClaim(ctx, txn.message.F7) catch |err| blk: {
        log.err("mowtower claim failed {d}: {t}", .{ txn.message.F7, err });
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}

// 27431 oym {6 w6n activityId, 9 Aym repeated taskIds} -> 26097 Q4n@12 (BossRush tasks)
pub fn onAct27431Request(
    txn: *Transaction(pb.Act27431Request),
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
    const ctx = makeCtx(txn, .{ .alloc = alloc, .io = io, .fs = fs, .assets = assets, .events = events, .basic_comp = basic_comp, .inventory_comp = inventory_comp, .role_comp = role_comp, .weapon_comp = weapon_comp, .echo_comp = echo_comp, .quest_comp = quest_comp, .side_quest_comp = side_quest_comp });
    const code = m4.bossRushClaimTasks(ctx, txn.message.F6, txn.message.F9.items) catch |err| blk: {
        log.err("bossrush task claim failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}

// 19575 ffs {} -> 25837 Q4n@15 (BossRush settlement)
pub fn onAct19575Request(
    txn: *Transaction(pb.Act19575Request),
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
    const ctx = makeCtx(txn, .{ .alloc = alloc, .io = io, .fs = fs, .assets = assets, .events = events, .basic_comp = basic_comp, .inventory_comp = inventory_comp, .role_comp = role_comp, .weapon_comp = weapon_comp, .echo_comp = echo_comp, .quest_comp = quest_comp, .side_quest_comp = side_quest_comp });
    const code = m4.bossRushSettle(ctx) catch |err| blk: {
        log.err("bossrush settle failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}

// 17500 Cfs {3 k6n rewardType, 13 w6n activityId, 14 N6n rewardId} -> 23469 Q4n@4 (BossRush score reward)
pub fn onAct17500Request(
    txn: *Transaction(pb.Act17500Request),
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
    const ctx = makeCtx(txn, .{ .alloc = alloc, .io = io, .fs = fs, .assets = assets, .events = events, .basic_comp = basic_comp, .inventory_comp = inventory_comp, .role_comp = role_comp, .weapon_comp = weapon_comp, .echo_comp = echo_comp, .quest_comp = quest_comp, .side_quest_comp = side_quest_comp });
    const code = m4.bossRushClaimScoreReward(ctx, txn.message.F13, txn.message.F14) catch |err| blk: {
        log.err("bossrush score claim failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}

// 24337 ZC_ {4 ell levelRowId, 10 c5n index} -> 17469 fMs@7 (BossRush level reward)
pub fn onAct24337Request(
    txn: *Transaction(pb.Act24337Request),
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
    const ctx = makeCtx(txn, .{ .alloc = alloc, .io = io, .fs = fs, .assets = assets, .events = events, .basic_comp = basic_comp, .inventory_comp = inventory_comp, .role_comp = role_comp, .weapon_comp = weapon_comp, .echo_comp = echo_comp, .quest_comp = quest_comp, .side_quest_comp = side_quest_comp });
    const code = m4.bossRushClaimLevelReward(ctx, txn.message.F4, txn.message.F10) catch |err| blk: {
        log.err("bossrush level claim failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}

// 29389 pC_ {} -> 19084 {6 $As repeated, 12 Q4n} (BossRush refresh in-game buffs)
pub fn onAct29389Request(
    txn: *Transaction(pb.Act29389Request),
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
    dungeon_comp: *const PlayerDungeonComponent,
) !void {
    const ctx = makeCtx(txn, .{ .alloc = alloc, .io = io, .fs = fs, .assets = assets, .events = events, .basic_comp = basic_comp, .inventory_comp = inventory_comp, .role_comp = role_comp, .weapon_comp = weapon_comp, .echo_comp = echo_comp, .quest_comp = quest_comp, .side_quest_comp = side_quest_comp, .dungeon_comp = dungeon_comp });
    const res = m4.bossRushRefreshBuffs(ctx) catch |err| blk: {
        log.err("bossrush buff refresh failed: {t}", .{err});
        break :blk m4.BossRushBuffResult{ .code = .InternalError };
    };
    txn.respond(.{ .F6 = res.indices, .ErrorCode = res.code });
}

// 23159 yC_ {5 c5n buffIndex} -> 24781 Q4n@4 (BossRush choose in-game buff)
pub fn onAct23159Request(
    txn: *Transaction(pb.Act23159Request),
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
    dungeon_comp: *const PlayerDungeonComponent,
) !void {
    const ctx = makeCtx(txn, .{ .alloc = alloc, .io = io, .fs = fs, .assets = assets, .events = events, .basic_comp = basic_comp, .inventory_comp = inventory_comp, .role_comp = role_comp, .weapon_comp = weapon_comp, .echo_comp = echo_comp, .quest_comp = quest_comp, .side_quest_comp = side_quest_comp, .dungeon_comp = dungeon_comp });
    const code = m4.bossRushChooseBuff(ctx, txn.message.F5) catch |err| blk: {
        log.err("bossrush choose buff failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}

// 28481 jUf {9 P4d talentId} -> 24183 Q4n@7 (MotorFight unlock talent)
pub fn onAct28481Request(
    txn: *Transaction(pb.Act28481Request),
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
    const ctx = makeCtx(txn, .{ .alloc = alloc, .io = io, .fs = fs, .assets = assets, .events = events, .basic_comp = basic_comp, .inventory_comp = inventory_comp, .role_comp = role_comp, .weapon_comp = weapon_comp, .echo_comp = echo_comp, .quest_comp = quest_comp, .side_quest_comp = side_quest_comp });
    const code = m4.motorFightUnlockTalent(ctx, txn.message.F9) catch |err| blk: {
        log.err("motorfight talent unlock failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}

// 27302 WUf {2 B6n repeated taskIds} -> 18713 Q4n@7 (MotorFight task rewards)
pub fn onAct27302Request(
    txn: *Transaction(pb.Act27302Request),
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
    const ctx = makeCtx(txn, .{ .alloc = alloc, .io = io, .fs = fs, .assets = assets, .events = events, .basic_comp = basic_comp, .inventory_comp = inventory_comp, .role_comp = role_comp, .weapon_comp = weapon_comp, .echo_comp = echo_comp, .quest_comp = quest_comp, .side_quest_comp = side_quest_comp });
    const code = m4.motorFightClaimTasks(ctx, txn.message.F2.items) catch |err| blk: {
        log.err("motorfight task claim failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}

// 28172 KFg {11 w6n activityId} -> 18113 {9 f91 Sxf, 7 Q4n} (MotorFight own rank)
pub fn onAct28172Request(
    txn: *Transaction(pb.Act28172Request),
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
    const ctx = makeCtx(txn, .{ .alloc = alloc, .io = io, .fs = fs, .assets = assets, .events = events, .basic_comp = basic_comp, .inventory_comp = inventory_comp, .role_comp = role_comp, .weapon_comp = weapon_comp, .echo_comp = echo_comp, .quest_comp = quest_comp, .side_quest_comp = side_quest_comp });
    const rank = m4.motorFightSelfRank(ctx) catch |err| blk: {
        log.err("motorfight rank failed: {t}", .{err});
        break :blk null;
    };
    txn.respond(.{ .F9 = rank, .ErrorCode = .Success });
}

// 15544 ixf {} -> 19184 {8 ulu bool, 10 j7n Ixf, 15 G9n} (MotorFight settlement)
pub fn onAct15544Request(
    txn: *Transaction(pb.Act15544Request),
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
    const ctx = makeCtx(txn, .{ .alloc = alloc, .io = io, .fs = fs, .assets = assets, .events = events, .basic_comp = basic_comp, .inventory_comp = inventory_comp, .role_comp = role_comp, .weapon_comp = weapon_comp, .echo_comp = echo_comp, .quest_comp = quest_comp, .side_quest_comp = side_quest_comp });
    const res = m4.motorFightSettle(ctx) catch |err| blk: {
        log.err("motorfight settle failed: {t}", .{err});
        break :blk m4.MotorFightSettleResult{ .code = .InternalError };
    };
    var info: pb.ActPb_Ixf = .{};
    info.F1 = res.xgg;
    var code: pb.ErrorCode = res.code;
    if (code == .Success) code = .Success;
    txn.respond(.{ .F8 = res.win, .F10 = info, .F15 = @intFromEnum(code) });
}

// 16858 oxf {} -> 19578 {4 fxf Exf, 6 Tgg bool, 9 G9n} (MotorFight last saved level)
pub fn onAct16858Request(
    txn: *Transaction(pb.Act16858Request),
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
    const ctx = makeCtx(txn, .{ .alloc = alloc, .io = io, .fs = fs, .assets = assets, .events = events, .basic_comp = basic_comp, .inventory_comp = inventory_comp, .role_comp = role_comp, .weapon_comp = weapon_comp, .echo_comp = echo_comp, .quest_comp = quest_comp, .side_quest_comp = side_quest_comp });
    const res = m4.motorFightLastSaved(ctx) catch |err| blk: {
        log.err("motorfight saved failed: {t}", .{err});
        break :blk m4.MotorFightSavedResult{ .code = .InternalError };
    };
    txn.respond(.{ .F4 = res.exf, .F6 = res.has, .F9 = @intFromEnum(res.code) });
}

// 28427 s8p {1 f8p rewardId} -> 20097 G9n@5 (EdgeRunner score reward)
pub fn onAct28427Request(
    txn: *Transaction(pb.Act28427Request),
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
    const ctx = makeCtx(txn, .{ .alloc = alloc, .io = io, .fs = fs, .assets = assets, .events = events, .basic_comp = basic_comp, .inventory_comp = inventory_comp, .role_comp = role_comp, .weapon_comp = weapon_comp, .echo_comp = echo_comp, .quest_comp = quest_comp, .side_quest_comp = side_quest_comp });
    const code = m4.edgeRunnerClaimScore(ctx, txn.message.F1) catch |err| blk: {
        log.err("edgerunner score claim failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .F5 = @intFromEnum(code) });
}

// 28256 l8p {6 B6n repeated taskIds, 8 w6n activityId} -> 17834 G9n@15 (EdgeRunner tasks)
pub fn onAct28256Request(
    txn: *Transaction(pb.Act28256Request),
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
    const ctx = makeCtx(txn, .{ .alloc = alloc, .io = io, .fs = fs, .assets = assets, .events = events, .basic_comp = basic_comp, .inventory_comp = inventory_comp, .role_comp = role_comp, .weapon_comp = weapon_comp, .echo_comp = echo_comp, .quest_comp = quest_comp, .side_quest_comp = side_quest_comp });
    const code = m4.edgeRunnerClaimTasks(ctx, txn.message.F8, txn.message.F6.items) catch |err| blk: {
        log.err("edgerunner task claim failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .F15 = @intFromEnum(code) });
}

// 21322 o8p {9 d6n functionId} -> 20110 G9n@7 (EdgeRunner pre-open function)
pub fn onAct21322Request(
    txn: *Transaction(pb.Act21322Request),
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
    const ctx = makeCtx(txn, .{ .alloc = alloc, .io = io, .fs = fs, .assets = assets, .events = events, .basic_comp = basic_comp, .inventory_comp = inventory_comp, .role_comp = role_comp, .weapon_comp = weapon_comp, .echo_comp = echo_comp, .quest_comp = quest_comp, .side_quest_comp = side_quest_comp });
    const code = m4.edgeRunnerPreOpenFunction(ctx, txn.message.F9) catch |err| blk: {
        log.err("edgerunner preopen failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .F7 = @intFromEnum(code) });
}

// 20090 $eS {4 cOl repeated claimIds} -> 27413 {9 JeS repeated, 3 Q4n} (Giant stable value)
pub fn onAct20090Request(
    txn: *Transaction(pb.Act20090Request),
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
    const ctx = makeCtx(txn, .{ .alloc = alloc, .io = io, .fs = fs, .assets = assets, .events = events, .basic_comp = basic_comp, .inventory_comp = inventory_comp, .role_comp = role_comp, .weapon_comp = weapon_comp, .echo_comp = echo_comp, .quest_comp = quest_comp, .side_quest_comp = side_quest_comp });
    const res = m4.giantStableValue(ctx, txn.message.F4.items) catch |err| blk: {
        log.err("giant stable failed: {t}", .{err});
        break :blk m4.GiantStableResult{ .code = .InternalError };
    };
    txn.respond(.{ .F9 = res.got_ids, .ErrorCode = res.code });
}

// 24629 Rky {1 uby ecoId, 9 MPs map items} -> 28669 {1 cby Rby, 5 Vqy, 7 Q4n, 14 v6c} (Giant max-level deliver)
pub fn onAct24629Request(
    txn: *Transaction(pb.Act24629Request),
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
    const ctx = makeCtx(txn, .{ .alloc = alloc, .io = io, .fs = fs, .assets = assets, .events = events, .basic_comp = basic_comp, .inventory_comp = inventory_comp, .role_comp = role_comp, .weapon_comp = weapon_comp, .echo_comp = echo_comp, .quest_comp = quest_comp, .side_quest_comp = side_quest_comp });
    const res = m4.giantDeliver(ctx, txn.message.F1, txn.message.F9.items, true) catch |err| blk: {
        log.err("giant deliver(max) failed: {t}", .{err});
        break :blk m4.GiantDeliverResult{ .code = .InternalError };
    };
    txn.respond(.{ .F1 = res.cby, .F5 = res.gained, .ErrorCode = res.code, .F14 = res.flag });
}

// 26525 nby {7 uby ecoId, 15 MPs map items} -> 18294 {3 v6c, 7 Q4n, 10 Vqy, 14 cby} (Giant deliver)
pub fn onAct26525Request(
    txn: *Transaction(pb.Act26525Request),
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
    const ctx = makeCtx(txn, .{ .alloc = alloc, .io = io, .fs = fs, .assets = assets, .events = events, .basic_comp = basic_comp, .inventory_comp = inventory_comp, .role_comp = role_comp, .weapon_comp = weapon_comp, .echo_comp = echo_comp, .quest_comp = quest_comp, .side_quest_comp = side_quest_comp });
    const res = m4.giantDeliver(ctx, txn.message.F7, txn.message.F15.items, false) catch |err| blk: {
        log.err("giant deliver failed: {t}", .{err});
        break :blk m4.GiantDeliverResult{ .code = .InternalError };
    };
    txn.respond(.{ .F3 = res.flag, .ErrorCode = res.code, .F10 = res.gained, .F14 = res.cby });
}

// 25810 hsy {7 _sy type, 11 Ghu repeated groupIds} -> 16252 {5 usy repeated csy, 8 Q4n} (Giant conditions)
pub fn onAct25810Request(
    txn: *Transaction(pb.Act25810Request),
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
    const ctx = makeCtx(txn, .{ .alloc = alloc, .io = io, .fs = fs, .assets = assets, .events = events, .basic_comp = basic_comp, .inventory_comp = inventory_comp, .role_comp = role_comp, .weapon_comp = weapon_comp, .echo_comp = echo_comp, .quest_comp = quest_comp, .side_quest_comp = side_quest_comp });
    const list = m4.giantQueryConditions(ctx, txn.message.F11.items) catch |err| blk: {
        log.err("giant conditions failed: {t}", .{err});
        break :blk std.ArrayList(pb.ActPb_csy).empty;
    };
    txn.respond(.{ .F5 = list, .ErrorCode = .Success });
}
