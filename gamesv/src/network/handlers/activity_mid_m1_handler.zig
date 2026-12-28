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
const m1 = @import("../../logic/helpers/activity_mid_m1_logic.zig");

const FileSystem = common.FileSystem;
const log = std.log.scoped(.activity_mid_m1);

fn makeCtx(
    txn: anytype,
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
) simple2.Ctx {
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

// 23951 CorniceMeeting: enter/reset challenge (also grants score for the challenge).
pub fn onAct23951Request(
    txn: *Transaction(pb.Act23951Request),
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
    const ctx = makeCtx(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp);
    const code = m1.enterCorniceChallenge(ctx, txn.message.F13) catch |err| blk: {
        log.err("failed to enter cornice challenge {d}: {t}", .{ txn.message.F13, err });
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}

// 20556 CorniceMeeting: claim score rewards.
pub fn onAct20556Request(
    txn: *Transaction(pb.Act20556Request),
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
    const ctx = makeCtx(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp);
    const res: m1.CorniceClaimResult = m1.claimCorniceRewards(
        ctx,
        txn.message.F10,
        txn.message.F13.items,
    ) catch |err| blk: {
        log.err("failed to claim cornice rewards: {t}", .{err});
        break :blk .{ .code = pb.ErrorCode.InternalError };
    };
    txn.respond(.{ .F11 = res.granted, .ErrorCode = res.code });
}

// 16150 MotorDevelop: claim task rewards.
pub fn onAct16150Request(
    txn: *Transaction(pb.Act16150Request),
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
    const ctx = makeCtx(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp);
    const code = m1.claimMotorDevelopTasks(ctx, txn.message.F6.items) catch |err| blk: {
        log.err("failed to claim motor develop tasks: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}

// 23517 MotorcycleIpLink: claim all rewards for an IP.
pub fn onAct23517Request(
    txn: *Transaction(pb.Act23517Request),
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
    const ctx = makeCtx(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp);
    const res: m1.IdListResult = m1.claimMotorLinkageRewards(ctx, txn.message.F13) catch |err| blk: {
        log.err("failed to claim motor linkage rewards for ip {d}: {t}", .{ txn.message.F13, err });
        break :blk .{ .code = pb.ErrorCode.InternalError };
    };
    txn.respond(.{ .F7 = res.ids, .ErrorCode = res.code });
}

// 27551 MotorDecalActivity: request a random IP for the activity.
pub fn onAct27551Request(
    txn: *Transaction(pb.Act27551Request),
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
    const ctx = makeCtx(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp);
    const res = m1.requestMotorDecalIp(ctx, txn.message.F4);
    txn.respond(.{ .F15 = res.value, .ErrorCode = res.code });
}

// 17341 MotorDecalActivity: claim all rewards for an IP.
pub fn onAct17341Request(
    txn: *Transaction(pb.Act17341Request),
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
    const ctx = makeCtx(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp);
    const res: m1.IdListResult = m1.claimMotorDecalRewards(ctx, txn.message.F12) catch |err| blk: {
        log.err("failed to claim motor decal rewards for ip {d}: {t}", .{ txn.message.F12, err });
        break :blk .{ .code = pb.ErrorCode.InternalError };
    };
    txn.respond(.{ .F10 = res.ids, .ErrorCode = res.code });
}

// 26440 LineCross: start/complete challenge and claim its reward.
pub fn onAct26440Request(
    txn: *Transaction(pb.Act26440Request),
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
    const ctx = makeCtx(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp);
    const res: m1.LineCrossClaimResult = m1.claimLineCrossChallenge(ctx, txn.message.F12) catch |err| blk: {
        log.err("failed to claim line cross challenge {d}: {t}", .{ txn.message.F12, err });
        break :blk .{ .code = pb.ErrorCode.InternalError };
    };
    if (res.code == .Success and res.notify) {
        if (res.entry) |entry| {
            var updates: std.ArrayList(pb.ActPb_Eed) = .empty;
            try updates.append(alloc.arena, entry);
            txn.conn.push(alloc.gpa, io, pb.Act27261Notify{ .F6 = updates }) catch |err| {
                log.warn("failed to push line cross notify: {t}", .{err});
            };
        }
    }
    txn.respond(.{ .ErrorCode = res.code });
}

// 28751 Encircle: enter/reset challenge.
pub fn onAct28751Request(
    txn: *Transaction(pb.Act28751Request),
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
    const ctx = makeCtx(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp);
    const code = m1.enterEncircleChallenge(ctx, txn.message.F8) catch |err| blk: {
        log.err("failed to enter encircle challenge {d}: {t}", .{ txn.message.F8, err });
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}

// 23593 Encircle: report challenge result (0 fail / 1 win / 2 quit).
pub fn onAct23593Request(
    txn: *Transaction(pb.Act23593Request),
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
    const ctx = makeCtx(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp);
    const code = m1.completeEncircleChallenge(ctx, txn.message.F11, txn.message.F4, txn.message.F7) catch |err| blk: {
        log.err("failed to complete encircle challenge {d}: {t}", .{ txn.message.F11, err });
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}

// 18010 GolemCrackActivity: report level completion.
pub fn onAct18010Request(
    txn: *Transaction(pb.Act18010Request),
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
    const ctx = makeCtx(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp);
    const code = m1.reportGolemCrackLevel(ctx, txn.message.F7, txn.message.F11) catch |err| blk: {
        log.err("failed to report golem crack level: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .F13 = @intFromEnum(code) });
}

// 16650 Avignon: claim task reward.
pub fn onAct16650Request(
    txn: *Transaction(pb.Act16650Request),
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
    const ctx = makeCtx(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp);
    const code = m1.claimAvignonTask(ctx, txn.message.F12, txn.message.F7) catch |err| blk: {
        log.err("failed to claim avignon task {d}: {t}", .{ txn.message.F7, err });
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}
