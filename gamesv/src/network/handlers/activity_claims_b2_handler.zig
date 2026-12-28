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
const h2 = @import("../../logic/helpers/activity_heavy_h2.zig");
const h3 = @import("../../logic/helpers/activity_heavy_h3.zig");

const FileSystem = common.FileSystem;
const log = std.log.scoped(.activity_claims_b2);

fn ctxOf(txn: anytype, alloc: mem.Alloc, io: std.Io, fs: *FileSystem, assets: *const Assets, events: *EventQueue, basic_comp: *PlayerBasicComponent, inventory_comp: *PlayerInventoryComponent, role_comp: *PlayerRoleComponent, weapon_comp: *PlayerWeaponComponent, echo_comp: *PlayerEchoComponent, quest_comp: *const PlayerQuestComponent, side_quest_comp: *const PlayerSideQuestComponent) simple2.Ctx {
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

// =====================================================================
// PhantomArena: 22908 task / 22983 all-task / 22984 badge / 24305 card / 29748 role / 18455 master level
// =====================================================================

// 22908 {5 gps task id} -> 27700 {11 Q4n}
pub fn onAct22908Request(
    txn: *Transaction(pb.Act22908Request),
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
    const ctx = ctxOf(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp);
    var ids = [_]i32{txn.message.F5};
    const code = h2.phantomBattleClaim(ctx, 0, .task, ids[0..]) catch |err| blk: {
        log.err("phantom arena task claim failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}

// 22983 {10 gps []task ids} -> 16815 {14 Q4n}
pub fn onAct22983Request(
    txn: *Transaction(pb.Act22983Request),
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
    const ctx = ctxOf(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp);
    const code = h2.phantomBattleClaim(ctx, 0, .task, txn.message.F10.items) catch |err| blk: {
        log.err("phantom arena all-task claim failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}

// 22984 {8 Lg1 []badge reward ids, 7 w6n activity} -> 24270 {13 Q4n}
pub fn onAct22984Request(
    txn: *Transaction(pb.Act22984Request),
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
    const ctx = ctxOf(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp);
    const code = h2.phantomBattleClaim(ctx, txn.message.F7, .badge, txn.message.F8.items) catch |err| blk: {
        log.err("phantom arena badge claim failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}

// 24305 {13 I51 []card reward ids, 7 w6n activity} -> 25254 {10 Q4n}
pub fn onAct24305Request(
    txn: *Transaction(pb.Act24305Request),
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
    const ctx = ctxOf(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp);
    const code = h2.phantomBattleClaim(ctx, txn.message.F7, .card, txn.message.F13.items) catch |err| blk: {
        log.err("phantom arena card claim failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}

// 18455 {1 Mg1 []master level ids, 7 w6n activity} -> 15639 {5 []i32, Q4n}
pub fn onAct18455Request(
    txn: *Transaction(pb.Act18455Request),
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
    const ctx = ctxOf(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp);
    const code = h2.phantomBattleClaimMasterLevel(ctx, txn.message.F7, txn.message.F1.items) catch |err| blk: {
        log.err("phantom arena master level claim failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    var claimed: std.ArrayList(i32) = .empty;
    if (code == .Success) {
        for (txn.message.F1.items) |level_id| claimed.append(ctx.alloc.arena, level_id) catch {};
    }
    txn.respond(.{ .ErrorCode = code, .F5 = claimed });
}

// =====================================================================
// TrapDefense: 24481 normal rewards / 18758 special rewards / 21102 tech unlock
// =====================================================================

// 24481 {14 BVn []reward ids} -> 26764 {Q4n}
pub fn onAct24481Request(
    txn: *Transaction(pb.Act24481Request),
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
    const ctx = ctxOf(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp);
    var code: pb.ErrorCode = .Success;
    for (txn.message.F14.items) |reward_id| {
        const one = h3.trapDefenseClaimReward(ctx, 0, reward_id) catch |err| blk: {
            log.err("trap defense reward claim failed {d}: {t}", .{ reward_id, err });
            break :blk pb.ErrorCode.InternalError;
        };
        if (one != .Success) code = one;
    }
    txn.respond(.{ .ErrorCode = code });
}

// 18758 {5 BVn []special reward ids} -> 27113 {Q4n}
pub fn onAct18758Request(
    txn: *Transaction(pb.Act18758Request),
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
    const ctx = ctxOf(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp);
    var code: pb.ErrorCode = .Success;
    for (txn.message.F5.items) |reward_id| {
        const one = h3.trapDefenseSpecialClaim(ctx, 0, reward_id) catch |err| blk: {
            log.err("trap defense special claim failed {d}: {t}", .{ reward_id, err });
            break :blk pb.ErrorCode.InternalError;
        };
        if (one != .Success) code = one;
    }
    txn.respond(.{ .ErrorCode = code });
}

// 21102 {9 s5n tech node id} -> 19615 {Q4n}
pub fn onAct21102Request(
    txn: *Transaction(pb.Act21102Request),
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
    const ctx = ctxOf(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp);
    const code = h3.trapDefenseUnlockTech(ctx, 0, txn.message.F9) catch |err| blk: {
        log.err("trap defense tech unlock failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}

// =====================================================================
// FloroRanch: 27434 task reward
// =====================================================================

// 27434 {2 scrape_id, 8 Eru []task ids} -> {Q4n}
pub fn onAct27434Request(
    txn: *Transaction(pb.Act27434Request),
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
    const ctx = ctxOf(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp);
    const code = h3.floroRanchClaimTask(ctx, 0, txn.message.F8.items) catch |err| blk: {
        log.err("floro ranch task claim failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}

// =====================================================================
// RoverRogue: 29942 task reward / 16548 unlock talent
// =====================================================================

// 29942 {7 w6n activity, 11 cOl []task ids} -> 15438 {Q4n, 10 []i32 claimed}
pub fn onAct29942Request(
    txn: *Transaction(pb.Act29942Request),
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
    const ctx = ctxOf(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp);
    const code = h3.roverRogueClaimTask(ctx, txn.message.F7, txn.message.F11.items) catch |err| blk: {
        log.err("rover rogue task claim failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    var claimed: std.ArrayList(i32) = .empty;
    if (code == .Success) {
        for (txn.message.F11.items) |id| claimed.append(ctx.alloc.arena, id) catch {};
    }
    txn.respond(.{ .ErrorCode = code, .F10 = claimed });
}

// 16548 {8 P4d talent node id, 11 w6n activity} -> 15025 {8 Q4n}
pub fn onAct16548Request(
    txn: *Transaction(pb.Act16548Request),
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
    const ctx = ctxOf(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp);
    const code = h3.roverRogueUnlockTalent(ctx, txn.message.F11, txn.message.F8) catch |err| blk: {
        log.err("rover rogue talent unlock failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}
