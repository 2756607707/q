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
) !void {
    const ctx = makeCtx(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp);
    // The request only carries ContinueAddition; the run's win state is
    // implied by reaching the settle at all, so settle as a win.
    const code = h2.dangoBrawlFightOver(ctx, 0, true) catch |err| blk: {
        log.err("dango brawl fight over failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
    _ = txn.message;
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
