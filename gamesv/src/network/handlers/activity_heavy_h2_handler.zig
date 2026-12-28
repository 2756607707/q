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

const FileSystem = common.FileSystem;
const log = std.log.scoped(.activity_heavy_h2);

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
// DangoMonopoly
// =====================================================================

// 28152 {7 B6n[] task ids, 14 w6n activityId} -> 20830 {4 Q4n}
pub fn onAct28152Request(
    txn: *Transaction(pb.Act28152Request),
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
    const code = h2.claimDangoMonopolyTask(ctx, txn.message.F14, txn.message.F7.items) catch |err| blk: {
        log.err("dango monopoly task claim failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}

// 29315 {5 pPc[] board ids, 7 w6n activityId} -> 26889 {11 Q4n}
pub fn onAct29315Request(
    txn: *Transaction(pb.Act29315Request),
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
    for (txn.message.F5.items) |board_id| {
        const one = h2.claimDangoMonopolyBoardReward(ctx, txn.message.F7, board_id) catch |err| blk: {
            log.err("dango monopoly board claim failed {d}: {t}", .{ board_id, err });
            break :blk pb.ErrorCode.InternalError;
        };
        if (one != .Success) code = one;
    }
    txn.respond(.{ .ErrorCode = code });
}

// 22355 {9 w6n activityId} -> 18776 {10 Q4n, 13 v6c bool}
pub fn onAct22355Request(
    txn: *Transaction(pb.Act22355Request),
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
    const code = h2.dangoMonopolyClaimGrid(ctx, txn.message.F9) catch |err| blk: {
        log.err("dango monopoly grid claim failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code, .F13 = code == .Success });
}

// 19414 {13 w6n activityId} -> 24491 {3 Q4n}
pub fn onAct19414Request(
    txn: *Transaction(pb.Act19414Request),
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
    const res = h2.dangoMonopolyDice(ctx, txn.message.F13) catch |err| blk: {
        log.err("dango monopoly dice failed: {t}", .{err});
        break :blk h2.DiceResult{ .code = pb.ErrorCode.InternalError, .rolls = 0 };
    };
    txn.respond(.{ .ErrorCode = res.code, .F8 = res.rolls });
}

// 19220 {14 w6n activityId} -> 18128 {2 Q4n, 11 cS_ boardId}
pub fn onAct19220Request(
    txn: *Transaction(pb.Act19220Request),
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
    const res = h2.dangoMonopolyNextBoard(ctx, txn.message.F14) catch |err| blk: {
        log.err("dango monopoly next board failed: {t}", .{err});
        break :blk h2.NextBoardResult{ .code = pb.ErrorCode.InternalError, .board_id = 0 };
    };
    txn.respond(.{ .ErrorCode = res.code, .F11 = res.board_id, .F7 = simple2.nowSeconds(io) });
}

// =====================================================================
// DangoAbyss
// =====================================================================

// 27914 {15 BVn[] reward ids, 14 s5n activityId} -> 26593 {13 Q4n}
pub fn onAct27914Request(
    txn: *Transaction(pb.Act27914Request),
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
    const code = h2.abyssClaimReward(ctx, txn.message.F14, txn.message.F15.items) catch |err| blk: {
        log.err("abyss reward claim failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}

// 21041 {3 F6n delta, 5 s5n dango id} -> 22337 {5 Q4n}
pub fn onAct21041Request(
    txn: *Transaction(pb.Act21041Request),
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
    const res = h2.abyssDangoLevelUp(ctx, 0, txn.message.F5, txn.message.F3) catch |err| blk: {
        log.err("abyss dango level up failed: {t}", .{err});
        break :blk h2.LevelUpResult{ .code = pb.ErrorCode.InternalError, .level = 0 };
    };
    txn.respond(.{ .ErrorCode = res.code });
}

// =====================================================================
// DangoBrawl
// =====================================================================

// 19998 {9 w6n activityId, 10 B6n[] reward ids} -> 20255 {15 G9n}
pub fn onAct19998Request(
    txn: *Transaction(pb.Act19998Request),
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
    const code = h2.dangoBrawlClaimTask(ctx, txn.message.F9, txn.message.F10.items) catch |err| blk: {
        log.err("dango brawl task claim failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .F15 = @intFromEnum(code) });
}

// 15066 {2 w6n activityId, 12 yfg[] score ids} -> 24133 {12 G9n}
pub fn onAct15066Request(
    txn: *Transaction(pb.Act15066Request),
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
    const code = h2.dangoBrawlClaimScore(ctx, txn.message.F2, txn.message.F12.items) catch |err| blk: {
        log.err("dango brawl score claim failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .F12 = @intFromEnum(code) });
}

// 28918 {5 b8v win} -> 16631 {4 Q4n} - fight over
pub fn onAct28918Request(
    txn: *Transaction(pb.Act28918Request),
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
    const code = h2.dangoBrawlFightOver(ctx, 0, txn.message.F5) catch |err| blk: {
        log.err("dango brawl fight over failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}

// =====================================================================
// Regress (RegressActivity)
// =====================================================================

// 25368 $Of {2 $Gf levels} -> 25492 WOf {11 Q4n, 13 jOf}
// Callback: `RequestBuyBattlePassLevel(n)` -> `Net.Call(25368, r, () =>
// Emit(RecallActivityInfoUpdate))`; the refresh re-reads ActivityRegressData,
// which derives the level from the score this handler credits.
pub fn onAct25368Request(
    txn: *Transaction(pb.Act25368Request),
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
    const res = h2.regressBuyBpLevel(ctx, 0, txn.message.F2) catch |err| blk: {
        log.err("regress buy battle pass level failed: {t}", .{err});
        break :blk h2.RegressBpBuyResult{ .code = pb.ErrorCode.InternalError };
    };
    txn.respond(.{ .ErrorCode = res.code, .F13 = res.level });
}

// 28636 aGm {8 mGm card ids} -> 22143 hGm {2 uGm target, 6 K6n, 8 mGm echo,
// 13 Q4n, 15 cGm current}.  Callback: `DeckInfo.SetFieldCardConditionProgress(
// e.cGm, e.uGm)` -> the deck's field-card progress pair.
//
// Neither `PhantomBattleCondition` (Id only) nor `PhantomBattleConditionGroup`
// (Id + condition ids) carries a target, a per-deck counter or a card->group
// key, and the fallback's code-only success leaves both fields at the ctor
// default 0 while claiming success.  (0,0) is the client's own "not started"
// reading (`DeckInfo.GetFieldCardCondition{Cur,Target}Num`), so answering with
// it explicitly is honest; inventing progress would not be.
pub fn onAct28636Request(
    txn: *Transaction(pb.Act28636Request),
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
    txn.respond(.{
        .ErrorCode = pb.ErrorCode.Success,
        .F2 = 0,
        .F6 = false,
        .F8 = txn.message.F7,
        .F15 = 0,
    });
}

// 16654 Ebf {5 _pf slot id} -> 29813 Ibf {15 Cvs, 12 Q6n, 11 l_g RoleInfo}
// Callback: `this.aNf(e.Q6n, e.l_g)` = SetGroupTrialRoleId + SetCurUseTrialRole,
// so both the slot id and the RoleInfo are mandatory.
pub fn onAct16654Request(
    txn: *Transaction(pb.Act16654Request),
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
    const res = h2.regressTrialRoleLvUp(ctx, txn.message.F5) catch |err| blk: {
        log.err("regress trial role level-up failed: {t}", .{err});
        break :blk h2.RegressTrialPick{ .code = pb.ErrorCode.InternalError };
    };
    txn.respond(.{
        .F15 = @intFromEnum(res.code),
        .F12 = res.role_id,
        .F11 = res.role_info,
    });
}

// 27245 HGf {14 _pf slot id} -> 26566 jGf {1 Cvs, 2 Awf, 8 Q6n, 11 Pwf, 10 J6n RoleInfo}
// The callback is `SetCurUseTrialRole(e.Q6n, e.l_g)`; RoleInfo must be present
// or the client keeps its previous pick.
pub fn onAct27245Request(
    txn: *Transaction(pb.Act27245Request),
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
    const res = h2.regressPickTrialRole(ctx, 0, txn.message.F14) catch |err| blk: {
        log.err("regress pick trial role failed: {t}", .{err});
        break :blk h2.RegressTrialPick{ .code = pb.ErrorCode.InternalError };
    };
    txn.respond(.{
        .F1 = @intFromEnum(res.code),
        .F2 = 0,
        .F8 = res.role_id,
        .F10 = res.role_info,
        .F11 = false,
    });
}

// 27943 Xh1 {8 BVn[] task ids, 5 w6n activityId} -> 23806 Yh1 {4 Q4n}
pub fn onAct27943Request(
    txn: *Transaction(pb.Act27943Request),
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
    const code = h2.regressClaim(ctx, txn.message.F5, txn.message.F8.items) catch |err| blk: {
        log.err("regress task claim failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code, .F4 = txn.message.F8, .F13 = .empty });
}

// 17178 zh1 {1 k6n kind, 7 gps task id, 8 w6n activityId} -> 29284 {Q4n}
pub fn onAct17178Request(
    txn: *Transaction(pb.Act17178Request),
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
    _ = txn.message.F1;
    var list = [_]i32{txn.message.F7};
    const code = h2.regressClaim(ctx, txn.message.F8, list[0..]) catch |err| blk: {
        log.err("regress task reward failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}

// 29911 ybf {} -> 23423 {Q4n} - disposable reward
pub fn onAct29911Request(
    txn: *Transaction(pb.Act29911Request),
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
    _ = ctx;
    txn.respond(.{ .ErrorCode = .Success });
}
