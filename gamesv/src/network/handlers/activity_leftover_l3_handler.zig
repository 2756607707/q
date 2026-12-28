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
const l3 = @import("../../logic/helpers/activity_leftover_l3.zig");

const FileSystem = common.FileSystem;
const log = std.log.scoped(.activity_leftover_l3);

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

fn ctxFromArgs(txn: anytype, a: Args) simple2.Ctx {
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

fn argsOf(txn: anytype, alloc: mem.Alloc, io: std.Io, fs: *FileSystem, assets: *const Assets, events: *EventQueue, basic_comp: *PlayerBasicComponent, inventory_comp: *PlayerInventoryComponent, role_comp: *PlayerRoleComponent, weapon_comp: *PlayerWeaponComponent, echo_comp: *PlayerEchoComponent, quest_comp: *const PlayerQuestComponent, side_quest_comp: *const PlayerSideQuestComponent) simple2.Ctx {
    const a: Args = .{ .alloc = alloc, .io = io, .fs = fs, .assets = assets, .events = events, .basic_comp = basic_comp, .inventory_comp = inventory_comp, .role_comp = role_comp, .weapon_comp = weapon_comp, .echo_comp = echo_comp, .quest_comp = quest_comp, .side_quest_comp = side_quest_comp };
    return ctxFromArgs(txn, a);
}

// =====================================================================
// Ciaccona (composite protocol: Ciaccona_*)
// =====================================================================

// 28807 O3c {8 w6n, 10 g4c chapter, 11 u4c subEnding} -> 19681 q3c {12 Q4n}
pub fn onCiaccona_O3c_Request(
    txn: *Transaction(pb.Ciaccona_O3c_Request),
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
    const res = l3.finishCiacconaSubEnding(ctx, txn.message.F8, txn.message.F10, txn.message.F11) catch |err| blk: {
        log.err("ciaccona sub ending finish failed: {t}", .{err});
        break :blk l3.CiacconaClaim{ .code = .InternalError };
    };
    txn.respond(.{ .ErrorCode = res.code });
}

// 19608 N3c {2 l4c choice, 4 g4c chapter, 14 w6n} -> 23610 V3c {3 Q4n}
pub fn onCiaccona_N3c_Request(
    txn: *Transaction(pb.Ciaccona_N3c_Request),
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
    const res = l3.unlockCiacconaChoice(ctx, txn.message.F14, txn.message.F4, txn.message.F2) catch |err| blk: {
        log.err("ciaccona choice unlock failed: {t}", .{err});
        break :blk l3.CiacconaClaim{ .code = .InternalError };
    };
    txn.respond(.{ .ErrorCode = res.code });
}

// 24597 G3c {6 u4c subEnding, 11 w6n, 13 g4c} -> 15304 F3c {14 Q4n}
pub fn onCiaccona_G3c_Request(
    txn: *Transaction(pb.Ciaccona_G3c_Request),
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
    const res = l3.claimCiacconaSubEndingReward(ctx, txn.message.F11, txn.message.F13, txn.message.F6) catch |err| blk: {
        log.err("ciaccona sub ending reward failed: {t}", .{err});
        break :blk l3.CiacconaClaim{ .code = .InternalError };
    };
    txn.respond(.{ .ErrorCode = res.code });
}

// 19569 j3c {8 u4c ending, 10 w6n} -> 18003 H3c {10 C4c, 6 Q4n}
pub fn onCiaccona_j3c_Request(
    txn: *Transaction(pb.Ciaccona_j3c_Request),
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
    const res = l3.claimCiacconaEndingReward(ctx, txn.message.F10, txn.message.F8) catch |err| blk: {
        log.err("ciaccona ending reward failed: {t}", .{err});
        break :blk l3.CiacconaEndingClaim{ .code = .InternalError };
    };
    txn.respond(.{ .F10 = res.claimed_ids, .ErrorCode = res.code });
}

// 15291 $3c {9 N6n rewardId, 12 w6n} -> 24763 W3c {14 Q4n}
pub fn onCiaccona__3c_Request(
    txn: *Transaction(pb.Ciaccona__3c_Request),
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
    const res = l3.claimCiacconaProgressReward(ctx, txn.message.F12, txn.message.F9) catch |err| blk: {
        log.err("ciaccona progress reward failed: {t}", .{err});
        break :blk l3.CiacconaClaim{ .code = .InternalError };
    };
    txn.respond(.{ .ErrorCode = res.code });
}

// =====================================================================
// DreamLink (composite protocol: DreamLink_*)
// =====================================================================

// 23990 yg_ {3 w6n, 8 e5n progress} -> 27210 Sg_ {10 Q4n}
pub fn onDreamLink_yg__Request(
    txn: *Transaction(pb.DreamLink_yg__Request),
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
    const code = l3.setDreamLinkProgress(ctx, txn.message.F3, txn.message.F8) catch |err| blk: {
        log.err("dream link progress failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}

// 27659 xf_ {5 w6n, 7 c5n instId} -> 18259 Uf_ {10 Q4n}
pub fn onDreamLink_xf__Request(
    txn: *Transaction(pb.DreamLink_xf__Request),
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
    const code = l3.unlockDreamLinkInst(ctx, txn.message.F5, txn.message.F7) catch |err| blk: {
        log.err("dream link inst unlock failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}

// 25589 uC_ {3 c5n taskId, 6 w6n} -> 22369 dC_ {2 Q4n}
pub fn onDreamLink_uC__Request(
    txn: *Transaction(pb.DreamLink_uC__Request),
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
    const code = l3.completeDreamLinkTask(ctx, txn.message.F6, txn.message.F3) catch |err| blk: {
        log.err("dream link task done failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}

// 24493 l8u {1 c5n ids, 4 w6n} -> 19677 _8u {3 c5n, 11 Q4n}
pub fn onDreamLink_l8u_Request(
    txn: *Transaction(pb.DreamLink_l8u_Request),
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
    const res = l3.claimDreamLinkEnergy(ctx, txn.message.F4, txn.message.F1.items) catch |err| blk: {
        log.err("dream link energy claim failed: {t}", .{err});
        break :blk l3.DreamClaim{ .code = .InternalError };
    };
    txn.respond(.{ .F3 = res.claimed_ids, .ErrorCode = res.code });
}

// 29426 cg_ {9 c5n id} -> 25823 ug_ {7 Q4n}
pub fn onDreamLink_cg__Request(
    txn: *Transaction(pb.DreamLink_cg__Request),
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
    const res = l3.claimDreamLinkLimitTime(ctx, 0, txn.message.F9) catch |err| blk: {
        log.err("dream link limit claim failed: {t}", .{err});
        break :blk l3.DreamClaim{ .code = .InternalError };
    };
    txn.respond(.{ .ErrorCode = res.code });
}

// 19415 _C_ {7 w6n, 15 c5n id} -> 23662 cC_ {11 Q4n}
pub fn onDreamLink__C__Request(
    txn: *Transaction(pb.DreamLink__C__Request),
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
    const res = l3.claimDreamLinkBoss(ctx, txn.message.F7, txn.message.F15) catch |err| blk: {
        log.err("dream link boss claim failed: {t}", .{err});
        break :blk l3.DreamClaim{ .code = .InternalError };
    };
    txn.respond(.{ .ErrorCode = res.code });
}
