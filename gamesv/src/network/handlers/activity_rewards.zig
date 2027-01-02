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
const h3 = @import("../../logic/helpers/activity_heavy_h3.zig");
const m4 = @import("../../logic/helpers/activity_mid_m4_logic.zig");

const log = std.log.scoped(.activity_rewards);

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

pub fn onDangoBrawlFightOverRequest(
    txn: *Transaction(pb.DangoBrawlFightOverRequest),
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
    // ContinueAddition is the authored "this round goes to overtime", not the
    // match verdict. The verdict was already reported by the fight simulator on
    // 24940; this request only advances the round marker and carries the
    // overtime flag.
    const code = h2.dangoBrawlFightOverAdvance(
        ctx,
        0,
        txn.message.ContinueAddition,
        dungeon_comp.info.current_instance_id,
    ) catch |err| blk: {
        log.err("dango brawl fight over failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}

pub fn onDangoBrawlShopBuyRequest(
    txn: *Transaction(pb.DangoBrawlShopBuyRequest),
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
    const result = h2.dangoBrawlShopBuy(ctx, 0, txn.message.SlotUid, txn.message.ToBench, txn.message.Slot, txn.message.ToBenchUids.items) catch |err| blk: {
        log.err("dango brawl shop buy failed: {t}", .{err});
        break :blk h2.ShopBuyResult{ .code = pb.ErrorCode.InternalError };
    };
    // The shelf a slot came from is server-generated, so the client can only
    // render the new shelf if the server pushes it.
    if (result.code == .Success) {
        txn.conn.push(alloc.gpa, io, result.notify) catch |err| {
            log.warn("failed to push dango brawl board: {t}", .{err});
        };
        txn.conn.push(alloc.gpa, io, result.coin_notify) catch |err| {
            log.warn("failed to push dango brawl coin: {t}", .{err});
        };
    }
    txn.respond(.{ .ErrorCode = result.code, .UseServerBagUpdate = true });
}
pub fn onDangoBrawlShopSellRequest(
    txn: *Transaction(pb.DangoBrawlShopSellRequest),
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
    const code = h2.dangoBrawlShopSell(ctx, 0, txn.message.ItemUid, txn.message.FromBench, txn.message.ToBenchUids.items) catch |err| blk: {
        log.err("dango brawl shop sell failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}
pub fn onDangoBrawlShopComposeRequest(
    txn: *Transaction(pb.DangoBrawlShopComposeRequest),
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
    const code = h2.dangoBrawlShopCompose(ctx, 0, txn.message.ItemUids.items, txn.message.DangoBrawlItemComposeId, txn.message.ToBench, txn.message.Slot) catch |err| blk: {
        log.err("dango brawl shop compose failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}
pub fn onDangoBrawlShopRefreshRequest(
    txn: *Transaction(pb.DangoBrawlShopRefreshRequest),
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
    const result = h2.dangoBrawlShopRefresh(ctx, 0) catch |err| blk: {
        log.err("dango brawl shop refresh failed: {t}", .{err});
        break :blk h2.ShopRefreshResult{ .code = pb.ErrorCode.InternalError };
    };
    if (result.code == .Success) {
        txn.conn.push(alloc.gpa, io, result.notify) catch |err| {
            log.warn("failed to push dango brawl board: {t}", .{err});
        };
    }
    txn.respond(.{ .ErrorCode = result.code, .Shop = result.notify.Shop });
}

pub fn onDangoBrawlShopLockRequest(
    txn: *Transaction(pb.DangoBrawlShopLockRequest),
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
    const code = h2.dangoBrawlShopLock(ctx, 0, txn.message.SlotUid, txn.message.Locked) catch |err| blk: {
        log.err("dango brawl shop lock failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}

pub fn onDangoBrawlEventRefreshRequest(
    txn: *Transaction(pb.DangoBrawlEventRefreshRequest),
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
    // A slot refresh re-rolls which event that slot offers; it must not share
    // the selection path, which only marks a slot taken.
    const result = h2.dangoBrawlEventRefresh(ctx, 0, txn.message.SlotIndex) catch |err| blk: {
        log.err("dango brawl event refresh failed: {t}", .{err});
        break :blk h2.EventRefreshResult{ .code = pb.ErrorCode.InternalError };
    };
    txn.respond(.{ .ErrorCode = result.code, .SlotIndex = txn.message.SlotIndex, .Slot = result.slot });
}

pub fn onDangoBrawlEventSelectRequest(
    txn: *Transaction(pb.DangoBrawlEventSelectRequest),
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
    const code = h2.dangoBrawlEventSelect(ctx, 0, txn.message.SlotIndex) catch |err| blk: {
        log.err("dango brawl event select failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code, .ActiveEventIds = .empty });
}

pub fn onDangoBrawlBagOperateRequest(
    txn: *Transaction(pb.DangoBrawlBagOperateRequest),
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
    const code = h2.dangoBrawlBagOperate(ctx, 0, txn.message.Ops.items) catch |err| blk: {
        log.err("dango brawl bag operate failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    // The bag change itself is reported by DangoBrawlBagUpdateNotify; the
    // response only carries the verdict.
    txn.respond(.{ .ErrorCode = code });
}

pub fn onDangoBrawlStartFightRequest(
    txn: *Transaction(pb.DangoBrawlStartFightRequest),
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
    const code = h2.dangoBrawlStartFight(ctx, 0) catch |err| blk: {
        log.err("dango brawl start fight failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}

pub fn onDangoBrawlSettleRequest(
    txn: *Transaction(pb.DangoBrawlSettleRequest),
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
    const result = h2.dangoBrawlSettle(ctx, alloc.arena, 0) catch |err| blk: {
        log.err("dango brawl settle failed: {t}", .{err});
        break :blk h2.SettleResult{ .code = pb.ErrorCode.InternalError };
    };
    // The settle verdict is rendered from the notification, not the response.
    if (result.code == .Success) {
        txn.conn.push(alloc.gpa, io, result.notify) catch |err| {
            log.warn("failed to push dango brawl settle: {t}", .{err});
        };
    }
    txn.respond(.{ .ErrorCode = result.code });
}

pub fn onDangoBrawlTaskRewardRequest(
    txn: *Transaction(pb.DangoBrawlTaskRewardRequest),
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
    const code = h2.dangoBrawlClaimTask(ctx, txn.message.ActivityId, txn.message.TaskIds.items) catch |err| blk: {
        log.err("dango brawl task reward failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrCode = code });
}

pub fn onDangoBrawlScoreRewardRequest(
    txn: *Transaction(pb.DangoBrawlScoreRewardRequest),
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
    const code = h2.dangoBrawlClaimScore(ctx, txn.message.ActivityId, txn.message.ScoreIds.items) catch |err| blk: {
        log.err("dango brawl score reward failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrCode = code });
}

pub fn onDangoMonopolyBoardRewardRequest(
    txn: *Transaction(pb.DangoMonopolyBoardRewardRequest),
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
    var code: pb.ErrorCode = .Success;
    for (txn.message.BoardIds.items) |board_id| {
        const one = h2.claimDangoMonopolyBoardReward(ctx, txn.message.ActivityId, board_id) catch |err| blk: {
            log.err("dango monopoly board reward failed: {t}", .{err});
            break :blk pb.ErrorCode.InternalError;
        };
        if (one != .Success) {
            code = one;
            break;
        }
    }
    txn.respond(.{ .ErrorCode = code });
}

pub fn onDangoMonopolyNextBoardRequest(
    txn: *Transaction(pb.DangoMonopolyNextBoardRequest),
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
    const r = h2.dangoMonopolyNextBoard(ctx, txn.message.ActivityId) catch |err| blk: {
        log.err("dango monopoly next board failed: {t}", .{err});
        break :blk h2.NextBoardResult{ .code = pb.ErrorCode.InternalError, .board_id = 0 };
    };
    txn.respond(.{ .ErrorCode = r.code, .BoardId = r.board_id });
}

pub fn onDangoMonopolyGridRewardRequest(
    txn: *Transaction(pb.DangoMonopolyGridRewardRequest),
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
    const code = h2.dangoMonopolyClaimGrid(ctx, txn.message.ActivityId) catch |err| blk: {
        log.err("dango monopoly grid reward failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code, .HasReward = code == .Success });
}

pub fn onDangoMonopolyDiceRequest(
    txn: *Transaction(pb.DangoMonopolyDiceRequest),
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
    const r = h2.dangoMonopolyDice(ctx, txn.message.ActivityId) catch |err| blk: {
        log.err("dango monopoly dice failed: {t}", .{err});
        break :blk h2.DiceResult{ .code = pb.ErrorCode.InternalError, .dice_num = 0, .move_grid_num = 0 };
    };
    txn.respond(.{ .ErrorCode = r.code, .DiceNum = r.dice_num, .MoveGridNum = r.move_grid_num });
}

pub fn onDangoMonopolyTaskRewardRequest(
    txn: *Transaction(pb.DangoMonopolyTaskRewardRequest),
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
    const code = h2.claimDangoMonopolyTask(ctx, txn.message.ActivityId, txn.message.TaskIds.items) catch |err| blk: {
        log.err("dango monopoly task reward failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}

pub fn onPinballRoleLevelUpRequest(
    txn: *Transaction(pb.PinballRoleLevelUpRequest),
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
    const add: i32 = @max(txn.message.AddLv, 1);
    const code = h3.pinballRoleLevelUp(ctx, 0, txn.message.RoleId, add) catch |err| blk: {
        log.err("pinball role level up failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}

pub fn onSurvivorsTalentLevelUpRequest(
    txn: *Transaction(pb.SurvivorsTalentLevelUpRequest),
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
    const code = h3.survivorsTalentLevelUp(ctx, 0, txn.message.SkillId) catch |err| blk: {
        log.err("survivors talent level up failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    // Level is the node's new level, which the activity refresh carries; the
    // reply only needs the code and a non-zero marker on success.
    txn.respond(.{ .ErrorCode = code, .Level = if (code == .Success) 1 else 0 });
}

pub fn onMotorFightSettleRequest(
    txn: *Transaction(pb.MotorFightSettleRequest),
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
    const r = m4.motorFightSettle(ctx) catch |err| blk: {
        log.err("motor fight settle failed: {t}", .{err});
        break :blk m4.MotorFightSettleResult{ .code = pb.ErrorCode.InternalError };
    };
    txn.respond(.{ .ErrCode = r.code, .Win = r.win });
    _ = txn.message;
}

pub fn onTeamParkourRewardRequest(
    txn: *Transaction(pb.TeamParkourRewardRequest),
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
    const result = simple_activity2.claimTeamParkourReward(ctx, txn.message.ActivityId, txn.message.RewardId) catch |err| blk: {
        log.err("team parkour reward failed: {t}", .{err});
        break :blk simple_activity2.TeamParkourClaimResult{ .code = pb.ErrorCode.InternalError };
    };
    txn.respond(.{ .ErrorCode = result.code });
}

pub fn onCoopSpRewardRequest(
    txn: *Transaction(pb.CoopSpRewardRequest),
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
    const code = simple_activity2.claimCoopSpReward(ctx, txn.message.RewardIds.items) catch |err| blk: {
        log.err("coop sp reward failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}

pub fn onCoopRoleRewardRequest(
    txn: *Transaction(pb.CoopRoleRewardRequest),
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
    const code = simple_activity2.claimCoopRoleReward(ctx, txn.message.CoopId) catch |err| blk: {
        log.err("coop role reward failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}

pub fn onSkinRewardRequest(
    txn: *Transaction(pb.SkinRewardRequest),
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
    const row = assets.tables.skin_reward_activity_reward.getDataById(txn.message.RewardId);
    const activity_id: i32 = if (row) |r| r.ActivityId else 0;
    const code = simple_activity2.claimSkinReward(ctx, activity_id, txn.message.RewardId) catch |err| blk: {
        log.err("skin reward failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}

pub fn onRegressTrialRoleLvUpRequest(
    txn: *Transaction(pb.RegressTrialRoleLvUpRequest),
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
    const r = h2.regressTrialRoleLvUp(ctx, txn.message.TrialRoleId) catch |err| blk: {
        log.err("regress trial role level up failed: {t}", .{err});
        break :blk h2.RegressTrialPick{ .code = pb.ErrorCode.InternalError };
    };
    txn.respond(.{ .Code = r.code, .RoleId = r.role_id, .CurUseRoleInfo = r.role_info });
}

comptime {
    if (!@hasDecl(pb, "DangoBrawlFightOverRequest")) @compileError("DangoBrawlFightOverRequest missing from pb");
    if (!@hasDecl(pb, "MotorFightSettleRequest")) @compileError("MotorFightSettleRequest missing from pb");
}

// PhantomArena (Type 52) claim entries. Badge rewards carry a real authored
// ConditionGroup and are gated; card/task/master rows have no authored
// completion source yet (see activity_heavy_h2.phantomBattleRewardEarned), so
// they are claimed-once without a fabricated predicate.
pub fn onPhantomBattleBadgeRewardRequest(
    txn: *Transaction(pb.PhantomBattleBadgeRewardRequest),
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
    const code = h2.phantomBattleClaim(ctx, txn.message.ActivityId, .badge, txn.message.BadgeRewardId.items) catch |err| blk: {
        log.err("phantom battle badge reward failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}

pub fn onPhantomBattleCardRewardRequest(
    txn: *Transaction(pb.PhantomBattleCardRewardRequest),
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
    const code = h2.phantomBattleClaim(ctx, txn.message.ActivityId, .card, txn.message.CardRewardId.items) catch |err| blk: {
        log.err("phantom battle card reward failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}

pub fn onPhantomBattleTaskRewardRequest(
    txn: *Transaction(pb.PhantomBattleTaskRewardRequest),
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
    const code = h2.phantomBattleClaim(ctx, 0, .task, &[_]i32{txn.message.TaskId}) catch |err| blk: {
        log.err("phantom battle task reward failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}

pub fn onPhantomBattleMasterLevelRewardRequest(
    txn: *Transaction(pb.PhantomBattleMasterLevelRewardRequest),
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
    const code = h2.phantomBattleClaimMasterLevel(ctx, 0, &[_]i32{txn.message.PhantomBattleMasterLevelId}) catch |err| blk: {
        log.err("phantom battle master level reward failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}

pub fn onPhantomBattleCardUnlockRequest(
    txn: *Transaction(pb.PhantomBattleCardUnlockRequest),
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
    const code = h2.phantomBattleUnlockCard(ctx, txn.message.CardId) catch |err| blk: {
        log.err("phantom battle card unlock failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}
