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
const h3 = @import("../../logic/helpers/activity_heavy_h3.zig");

const FileSystem = common.FileSystem;
const log = std.log.scoped(.activity_heavy_h3);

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
// Kurotato: 16881 normal(res) / 19700 limit / 25395 score
// =====================================================================

// 16881 {10 B6n[] award ids} -> 21172 {Q4n}
pub fn onAct16881Request(
    txn: *Transaction(pb.Act16881Request),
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
    const code = h3.kurotatoClaimAward(ctx, 0, .res, txn.message.F10.items) catch |err| blk: {
        log.err("kurotato res award claim failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}

// 19700 {9 B6n[] limit award ids} -> 20933 {Q4n}
pub fn onAct19700Request(
    txn: *Transaction(pb.Act19700Request),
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
    const code = h3.kurotatoClaimAward(ctx, 0, .limit, txn.message.F9.items) catch |err| blk: {
        log.err("kurotato limit award claim failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}

// 25395 {15 B6n[] score award ids} -> 21140 {Q4n}
pub fn onAct25395Request(
    txn: *Transaction(pb.Act25395Request),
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
    const code = h3.kurotatoClaimAward(ctx, 0, .score, txn.message.F15.items) catch |err| blk: {
        log.err("kurotato score award claim failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}

// =====================================================================
// Survivors: 25147 task / 19499 score / 24431 talent
// =====================================================================

// 25147 {8 Pb_[] task ids} -> 24955 {Q4n}
pub fn onAct25147Request(
    txn: *Transaction(pb.Act25147Request),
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
    const code = h3.survivorsClaimTask(ctx, 0, txn.message.F8.items) catch |err| blk: {
        log.err("survivors task claim failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}

// 19499 {14 Pb_[] score ids} -> 24955 {Q4n}
pub fn onAct19499Request(
    txn: *Transaction(pb.Act19499Request),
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
    const code = h3.survivorsClaimScore(ctx, 0, txn.message.F14.items) catch |err| blk: {
        log.err("survivors score claim failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}

// 24431 {13 r5n talent node id} -> {Q4n, 12 level}
pub fn onAct24431Request(
    txn: *Transaction(pb.Act24431Request),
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
    const code = h3.survivorsTalentLevelUp(ctx, 0, txn.message.F13) catch |err| blk: {
        log.err("survivors talent level up failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    var level: i32 = 0;
    const info = simple2.loadInfo(fs, alloc.arena, basic_comp.player_id);
    const aid = h3.resolveActivityId(assets, 0, .Survivors);
    if (aid != 0) level = @intCast(@max(simple2.getValue(info, aid, 5263, txn.message.F13), 0));
    txn.respond(.{ .ErrorCode = code, .F12 = level });
}

// =====================================================================
// Rhythm: 27736 task claim / 18268 settle
// =====================================================================

// 27736 {5 gps task type, 8 clu[] ids} -> {}
pub fn onAct27736Request(
    txn: *Transaction(pb.Act27736Request),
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
    _ = txn.message.F5;
    const code = h3.rhythmClaimTask(ctx, 0, txn.message.F8.items) catch |err| blk: {
        log.err("rhythm task claim failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}

// 18268 {3 sub level id, ...} -> {10 G9n}
pub fn onAct18268Request(
    txn: *Transaction(pb.Act18268Request),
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
    const code = h3.rhythmSettle(ctx, 0, txn.message.F3) catch |err| blk: {
        log.err("rhythm settle failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .F10 = @intFromEnum(code), .F7 = code == .Success, .F15 = txn.message.F15 });
}

// =====================================================================
// Pinball: 17084 task / 20427 role level
// =====================================================================

// 17084 {3 B6n[] task ids} -> {Q4n}
pub fn onAct17084Request(
    txn: *Transaction(pb.Act17084Request),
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
    const code = h3.pinballClaimTask(ctx, 0, txn.message.F3.items) catch |err| blk: {
        log.err("pinball task claim failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}

// 20427 {1 Q6n role config id, 15 dPC level delta} -> {Q4n}
pub fn onAct20427Request(
    txn: *Transaction(pb.Act20427Request),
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
    const code = h3.pinballRoleLevelUp(ctx, 0, txn.message.F1, txn.message.F15) catch |err| blk: {
        log.err("pinball role level up failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}
