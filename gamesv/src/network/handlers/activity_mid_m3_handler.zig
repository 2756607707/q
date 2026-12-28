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
const Scene = @import("../../logic/Scene.zig");
const PlayerSceneComponent = @import("../../logic/component/player/PlayerSceneComponent.zig");
const PlayerDungeonComponent = @import("../../logic/component/player/PlayerDungeonComponent.zig");
const dungeon_handler = @import("dungeon.zig");
const simple2 = @import("../../logic/helpers/simple_activity2.zig");
const m3 = @import("../../logic/helpers/activity_mid_m3_logic.zig");

const FileSystem = common.FileSystem;
const log = std.log.scoped(.activity_mid_m3);

// InstanceDungeon.InstSubType 19 is what the client's
// ActivityMowingController.IsMowingInstanceDungeon tests, so 22854 only leaves
// a mowing instance and cannot drop the player out of an unrelated dungeon.
const mowing_inst_sub_type: i32 = 19;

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
    return makeCtx(txn, a.alloc, a.io, a.fs, a.assets, a.events, a.basic_comp, a.inventory_comp, a.role_comp, a.weapon_comp, a.echo_comp, a.quest_comp, a.side_quest_comp);
}

// 15260 D$n {6 s5n rewardId, 9 w6n activityId} -> 26658 {2 map, 14 Q4n} (Mowing point reward)
pub fn onAct15260Request(
    txn: *Transaction(pb.Act15260Request),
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
    const a: Args = .{ .alloc = alloc, .io = io, .fs = fs, .assets = assets, .events = events, .basic_comp = basic_comp, .inventory_comp = inventory_comp, .role_comp = role_comp, .weapon_comp = weapon_comp, .echo_comp = echo_comp, .quest_comp = quest_comp, .side_quest_comp = side_quest_comp };
    const ctx = ctxFromArgs(txn, a);
    const res = m3.claimHarvestPoint(ctx, txn.message.F9, txn.message.F6) catch |err| blk: {
        log.err("harvest point claim failed {d}/{d}: {t}", .{ txn.message.F9, txn.message.F6, err });
        break :blk m3.RewardClaimResult{ .code = .InternalError };
    };
    txn.respond(.{ .F2 = res.reward_map, .ErrorCode = res.code });
}

// 16220 w$n {4 w6n activityId, 7 z6n difficulty} -> 28299 Q4n@11 (Mowing difficulty)
pub fn onAct16220Request(
    txn: *Transaction(pb.Act16220Request),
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
    const a: Args = .{ .alloc = alloc, .io = io, .fs = fs, .assets = assets, .events = events, .basic_comp = basic_comp, .inventory_comp = inventory_comp, .role_comp = role_comp, .weapon_comp = weapon_comp, .echo_comp = echo_comp, .quest_comp = quest_comp, .side_quest_comp = side_quest_comp };
    const ctx = ctxFromArgs(txn, a);
    // Client sets difficulty for every mowing level at once (no level id in the
    // request), so apply it activity-wide (instId = 0).
    const code = m3.setHarvestDifficulty(ctx, txn.message.F4, 0, txn.message.F7) catch |err| blk: {
        log.err("harvest difficulty set failed {d}: {t}", .{ txn.message.F4, err });
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}

// 22854 q$n {} -> 19031 {} (Mowing exit dungeon)
// The client only falls back to InstLeaveRequest (21028) when this response
// arrives as `undefined`, which never happens on a successful reply, so the
// exit has to be done here. Delegate to the same body 21028 uses.
pub fn onAct22854Request(
    txn: *Transaction(pb.Act22854Request),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    events: *EventQueue,
    cur_scene: *?Scene,
    scene_comp: *PlayerSceneComponent,
    dungeon_comp: *PlayerDungeonComponent,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
) !void {
    _ = dungeon_handler.leaveInstance(
        txn,
        events,
        fs,
        alloc,
        assets,
        io,
        cur_scene,
        scene_comp,
        dungeon_comp,
        basic_comp,
        inventory_comp,
        mowing_inst_sub_type,
    ) catch |err| {
        log.err("mowing exit failed: {t}", .{err});
    };
    txn.respond(.{});
}

// 27602 P$n {6 w6n activityId, 14 r6n levelId} -> 23959 {4 map, 2 Q4n} (Mowing level reward)
pub fn onAct27602Request(
    txn: *Transaction(pb.Act27602Request),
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
    const a: Args = .{ .alloc = alloc, .io = io, .fs = fs, .assets = assets, .events = events, .basic_comp = basic_comp, .inventory_comp = inventory_comp, .role_comp = role_comp, .weapon_comp = weapon_comp, .echo_comp = echo_comp, .quest_comp = quest_comp, .side_quest_comp = side_quest_comp };
    const ctx = ctxFromArgs(txn, a);
    const res = m3.claimHarvestLevel(ctx, txn.message.F6, txn.message.F14) catch |err| blk: {
        log.err("harvest level claim failed {d}/{d}: {t}", .{ txn.message.F6, txn.message.F14, err });
        break :blk m3.RewardClaimResult{ .code = .InternalError };
    };
    txn.respond(.{ .F4 = res.reward_map, .ErrorCode = res.code });
}

// 19651 e0_ {1 w6n activityId, 12 z6n difficulty, 15 r6n instId} -> 18835 Cvs@15 (FarmGold difficulty)
pub fn onAct19651Request(
    txn: *Transaction(pb.Act19651Request),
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
    const a: Args = .{ .alloc = alloc, .io = io, .fs = fs, .assets = assets, .events = events, .basic_comp = basic_comp, .inventory_comp = inventory_comp, .role_comp = role_comp, .weapon_comp = weapon_comp, .echo_comp = echo_comp, .quest_comp = quest_comp, .side_quest_comp = side_quest_comp };
    const ctx = ctxFromArgs(txn, a);
    const code = m3.setFarmGoldDifficulty(ctx, txn.message.F1, txn.message.F15, txn.message.F12) catch |err| blk: {
        log.err("farmgold difficulty set failed {d}/{d}: {t}", .{ txn.message.F1, txn.message.F15, err });
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .F15 = @intFromEnum(code) });
}

// 20486 u0_ {} -> 24579 Q4n@10 (FarmGold exit dungeon)
pub fn onAct20486Request(txn: *Transaction(pb.Act20486Request)) !void {
    txn.respond(.{ .ErrorCode = .Success });
}

// 21472 i_g {12 Z1g repeated levelIds, 15 w6n activityId} -> 16947 Q4n@1 (FarmGold level rewards)
pub fn onAct21472Request(
    txn: *Transaction(pb.Act21472Request),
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
    const a: Args = .{ .alloc = alloc, .io = io, .fs = fs, .assets = assets, .events = events, .basic_comp = basic_comp, .inventory_comp = inventory_comp, .role_comp = role_comp, .weapon_comp = weapon_comp, .echo_comp = echo_comp, .quest_comp = quest_comp, .side_quest_comp = side_quest_comp };
    const ctx = ctxFromArgs(txn, a);
    const code = m3.claimFarmGoldLevelRewards(ctx, txn.message.F15, txn.message.F12.items) catch |err| blk: {
        log.err("farmgold level reward claim failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}

// 29763 o_g {10 BVn repeated scoreRewardIds, 8 w6n activityId} -> 18879 Q4n@8 (FarmGold point rewards)
pub fn onAct29763Request(
    txn: *Transaction(pb.Act29763Request),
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
    const a: Args = .{ .alloc = alloc, .io = io, .fs = fs, .assets = assets, .events = events, .basic_comp = basic_comp, .inventory_comp = inventory_comp, .role_comp = role_comp, .weapon_comp = weapon_comp, .echo_comp = echo_comp, .quest_comp = quest_comp, .side_quest_comp = side_quest_comp };
    const ctx = ctxFromArgs(txn, a);
    const code = m3.claimFarmGoldPointRewards(ctx, txn.message.F8, txn.message.F10.items) catch |err| blk: {
        log.err("farmgold point reward claim failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}

// 26230 JeC {14 KIf repeated indices, 4 otC gameplayId} -> 27201 fMs@1 (DropCatch claim)
pub fn onAct26230Request(
    txn: *Transaction(pb.Act26230Request),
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
    const a: Args = .{ .alloc = alloc, .io = io, .fs = fs, .assets = assets, .events = events, .basic_comp = basic_comp, .inventory_comp = inventory_comp, .role_comp = role_comp, .weapon_comp = weapon_comp, .echo_comp = echo_comp, .quest_comp = quest_comp, .side_quest_comp = side_quest_comp };
    const ctx = ctxFromArgs(txn, a);
    const code = m3.claimDropCatchRewards(ctx, txn.message.F4, txn.message.F14.items) catch |err| blk: {
        log.err("dropcatch claim failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}

// 23994 etC {9 otC gameplayId, 13 SMs score} -> 24353 Q4n@2 (DropCatch record score)
pub fn onAct23994Request(
    txn: *Transaction(pb.Act23994Request),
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
    const a: Args = .{ .alloc = alloc, .io = io, .fs = fs, .assets = assets, .events = events, .basic_comp = basic_comp, .inventory_comp = inventory_comp, .role_comp = role_comp, .weapon_comp = weapon_comp, .echo_comp = echo_comp, .quest_comp = quest_comp, .side_quest_comp = side_quest_comp };
    const ctx = ctxFromArgs(txn, a);
    const code = m3.recordDropCatchScore(ctx, txn.message.F9, txn.message.F13) catch |err| blk: {
        log.err("dropcatch score record failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}

// 21673 dCC {} -> 26513 {12 OUs repeated, 2 Q4n} (DropCatch history)
pub fn onAct21673Request(
    txn: *Transaction(pb.Act21673Request),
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
    const a: Args = .{ .alloc = alloc, .io = io, .fs = fs, .assets = assets, .events = events, .basic_comp = basic_comp, .inventory_comp = inventory_comp, .role_comp = role_comp, .weapon_comp = weapon_comp, .echo_comp = echo_comp, .quest_comp = quest_comp, .side_quest_comp = side_quest_comp };
    const ctx = ctxFromArgs(txn, a);
    const res = m3.queryDropCatchHistory(ctx) catch |err| blk: {
        log.err("dropcatch history failed: {t}", .{err});
        break :blk m3.DropCatchHistoryResult{ .code = .InternalError };
    };
    txn.respond(.{ .F12 = res.items, .ErrorCode = res.code });
}

// 25007 xlC {3 w6n activityId, 9 FlC level info} -> 21709 {2 map, 12 G9n} (Tetris complete)
pub fn onAct25007Request(
    txn: *Transaction(pb.Act25007Request),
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
    const a: Args = .{ .alloc = alloc, .io = io, .fs = fs, .assets = assets, .events = events, .basic_comp = basic_comp, .inventory_comp = inventory_comp, .role_comp = role_comp, .weapon_comp = weapon_comp, .echo_comp = echo_comp, .quest_comp = quest_comp, .side_quest_comp = side_quest_comp };
    const ctx = ctxFromArgs(txn, a);
    const res = m3.completeTetrisLevel(ctx, txn.message.F3, txn.message.F9) catch |err| blk: {
        log.err("tetris complete failed {d}: {t}", .{ txn.message.F3, err });
        break :blk m3.TetrisCompleteResult{ .code = .InternalError };
    };
    txn.respond(.{ .F2 = res.results, .F12 = @intFromEnum(res.code) });
}

// 15095 wIC {7 F4n entityId i64, 9 ORs, 10 SMs score} -> 16139 Q4n@3 (Tetris endless score)
pub fn onAct15095Request(
    txn: *Transaction(pb.Act15095Request),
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
    const a: Args = .{ .alloc = alloc, .io = io, .fs = fs, .assets = assets, .events = events, .basic_comp = basic_comp, .inventory_comp = inventory_comp, .role_comp = role_comp, .weapon_comp = weapon_comp, .echo_comp = echo_comp, .quest_comp = quest_comp, .side_quest_comp = side_quest_comp };
    const ctx = ctxFromArgs(txn, a);
    const code = m3.submitTetrisEndlessScore(ctx, txn.message.F7, txn.message.F9, txn.message.F10) catch |err| blk: {
        log.err("tetris endless score failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}

// 21613 RkC {13 kkC repeated taskIds, 14 w6n activityId} -> 26058 Q4n@3 (BossPiling tasks)
pub fn onAct21613Request(
    txn: *Transaction(pb.Act21613Request),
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
    const a: Args = .{ .alloc = alloc, .io = io, .fs = fs, .assets = assets, .events = events, .basic_comp = basic_comp, .inventory_comp = inventory_comp, .role_comp = role_comp, .weapon_comp = weapon_comp, .echo_comp = echo_comp, .quest_comp = quest_comp, .side_quest_comp = side_quest_comp };
    const ctx = ctxFromArgs(txn, a);
    const code = m3.claimBossPilingTasks(ctx, txn.message.F14, txn.message.F13.items) catch |err| blk: {
        log.err("boss piling task claim failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}

// 19863 GWC {} -> 17879 Q4n@3 (BossPiling settle)
pub fn onAct19863Request(
    txn: *Transaction(pb.Act19863Request),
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
    const a: Args = .{ .alloc = alloc, .io = io, .fs = fs, .assets = assets, .events = events, .basic_comp = basic_comp, .inventory_comp = inventory_comp, .role_comp = role_comp, .weapon_comp = weapon_comp, .echo_comp = echo_comp, .quest_comp = quest_comp, .side_quest_comp = side_quest_comp };
    const ctx = ctxFromArgs(txn, a);
    const code = m3.settleBossPiling(ctx) catch |err| blk: {
        log.err("boss piling settle failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}

// 18192 OIf {6 $If levelId, 7 KIf repeated indices} -> 21142 fMs@9 (MotorParkour claim)
pub fn onAct18192Request(
    txn: *Transaction(pb.Act18192Request),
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
    const a: Args = .{ .alloc = alloc, .io = io, .fs = fs, .assets = assets, .events = events, .basic_comp = basic_comp, .inventory_comp = inventory_comp, .role_comp = role_comp, .weapon_comp = weapon_comp, .echo_comp = echo_comp, .quest_comp = quest_comp, .side_quest_comp = side_quest_comp };
    const ctx = ctxFromArgs(txn, a);
    const code = m3.claimMotorParkourRewards(ctx, txn.message.F6, txn.message.F7.items) catch |err| blk: {
        log.err("motor parkour claim failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}

// 24796 XHp {3 k6n rewardType, 5 cOl repeated taskIds} -> 18856 Q4n@3 (OnlineMotor claim)
pub fn onAct24796Request(
    txn: *Transaction(pb.Act24796Request),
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
    const a: Args = .{ .alloc = alloc, .io = io, .fs = fs, .assets = assets, .events = events, .basic_comp = basic_comp, .inventory_comp = inventory_comp, .role_comp = role_comp, .weapon_comp = weapon_comp, .echo_comp = echo_comp, .quest_comp = quest_comp, .side_quest_comp = side_quest_comp };
    const ctx = ctxFromArgs(txn, a);
    const code = m3.claimOnlineMotorRewards(ctx, txn.message.F3, txn.message.F5.items) catch |err| blk: {
        log.err("online motor claim failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}
