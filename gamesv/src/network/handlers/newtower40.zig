const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const mem = @import("../../mem.zig");
const Transaction = @import("../handlers.zig").Transaction;
const Assets = @import("../../data/Assets.zig");
const FileSystem = common.FileSystem;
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
const activity_heavy_h2 = @import("../../logic/helpers/activity_heavy_h2.zig");
const tower_flow_helper = @import("../../logic/helpers/tower_flow.zig");

const log = std.log.scoped(.newtower40);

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

fn activeContext(
    assets: *const Assets,
) struct { activity_id: i32, param: ?Assets.DataTables.NewTowerParam } {
    const activity_id = activity_heavy_h2.activeNewTowerActivityId(assets);
    return .{ .activity_id = activity_id, .param = activity_heavy_h2.newTowerParamForActivity(assets, activity_id) };
}

pub fn onNewTowerUpdateRecordRequest(
    txn: *Transaction(pb.NewTowerUpdateRecordRequest),
    alloc: mem.Alloc,
    fs: *FileSystem,
    assets: *const Assets,
    basic_comp: *const PlayerBasicComponent,
) !void {
    const active = activeContext(assets);
    const param = active.param orelse {
        txn.respond(.{ .ErrorCode = .ErrorNewTowerCurCycleNoConf });
        return;
    };
    const level = activity_heavy_h2.newTowerLevelById(assets, txn.message.LevelId) orelse {
        txn.respond(.{ .ErrorCode = .ErrorNewTowerLevelNoConf });
        return;
    };
    if (param.CycleId != 0 and level.Param != param.CycleId) {
        txn.respond(.{ .ErrorCode = .ErrorNewTowerLevelIdNotMatch });
        return;
    }
    const info = simple_activity2.loadInfo(fs, alloc.arena, basic_comp.player_id);
    const record = activity_heavy_h2.newTowerRecordForLevel(
        alloc.arena,
        assets,
        info,
        active.activity_id,
        level,
        param,
    ) catch |err| {
        log.err("build new tower record failed for level {d}: {t}", .{ txn.message.LevelId, err });
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };
    txn.respond(.{ .ErrorCode = .Success, .Record = record });
}

pub fn onNewTowerClearRecordRequest(
    txn: *Transaction(pb.NewTowerClearRecordRequest),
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
    const code = activity_heavy_h2.newTowerClearRecord(ctx, 0, txn.message.LevelId) catch |err| blk: {
        log.err("new tower clear record failed {d}: {t}", .{ txn.message.LevelId, err });
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}

pub fn onNewTowerCycleStartRequest(
    txn: *Transaction(pb.NewTowerCycleStartRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    basic_comp: *const PlayerBasicComponent,
    dungeon_comp: *PlayerDungeonComponent,
) !void {
    const param_in = txn.message.Param orelse {
        // 4.0 end-challenge sends the same request with no Param; clear any
        // active run and reply Success (idempotent).
        dungeon_comp.clearWheelRun();
        txn.respond(.{ .ErrorCode = .Success });
        return;
    };
    const active = activeContext(assets);
    const param = active.param orelse {
        txn.respond(.{ .ErrorCode = .ErrorNewTowerCurCycleNoConf });
        return;
    };
    const level = activity_heavy_h2.newTowerLevelById(assets, param_in.LevelId) orelse {
        txn.respond(.{ .ErrorCode = .ErrorNewTowerLevelNoConf });
        return;
    };
    if (param.CycleId != 0 and level.Param != param.CycleId) {
        txn.respond(.{ .ErrorCode = .ErrorNewTowerLevelIdNotMatch });
        return;
    }
    const info = simple_activity2.loadInfo(fs, alloc.arena, basic_comp.player_id);
    if (!activity_heavy_h2.newTowerLevelUnlocked(assets, info, active.activity_id, level)) {
        txn.respond(.{ .ErrorCode = .ErrorNewTowerLevelNoData });
        return;
    }
    if (!activity_heavy_h2.newTowerTeamIndexAllowed(info, active.activity_id, level, param_in.Index)) {
        txn.respond(.{ .ErrorCode = .ErrorNewTowerTeamIndexErr });
        return;
    }
    const run_round = activity_heavy_h2.newTowerRunRound(assets, level, param_in.Index);
    if (activity_heavy_h2.newTowerWaveCountForRound(assets, level.Id, run_round) == 0) {
        txn.respond(.{ .ErrorCode = .ErrorNewTowerWaveNoInfo });
        return;
    }
    if (param.RoleCount > 0 and param_in.RoleSaveInfos.items.len > @as(usize, @intCast(param.RoleCount))) {
        txn.respond(.{ .ErrorCode = .ErrorNewTowerRoleMax });
        return;
    }
    const now = (std.Io.Clock.real).now(io).toSeconds();
    dungeon_comp.beginWheelRun(param_in.LevelId, param_in.Index, now);
    tower_flow_helper.applyWheelLoadout(dungeon_comp, param_in, &[_]i32{});
    log.info("new tower run start level={d} index={d} roles={d} buffs={d}", .{
        param_in.LevelId,
        param_in.Index,
        param_in.RoleSaveInfos.items.len,
        param_in.BuffIds.items.len,
    });
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn onNewTowerRoleEnergyRequest(
    txn: *Transaction(pb.NewTowerRoleEnergyRequest),
    alloc: mem.Alloc,
    fs: *FileSystem,
    assets: *const Assets,
    basic_comp: *const PlayerBasicComponent,
) !void {
    const cycle_id = txn.message.CycleId;
    if (cycle_id > 0 and activity_heavy_h2.newTowerParamForCycle(assets, cycle_id) == null) {
        txn.respond(.{ .ErrorCode = .ErrorNewTowerCycleNoConf, .RecordRoleEnergys = .empty });
        return;
    }
    const info = simple_activity2.loadInfo(fs, alloc.arena, basic_comp.player_id);
    const energys = activity_heavy_h2.newTowerRoleEnergys(alloc.arena, assets, info, cycle_id) catch |err| {
        log.err("build new tower role energy failed: {t}", .{err});
        txn.respond(.{ .ErrorCode = .InternalError, .RecordRoleEnergys = .empty });
        return;
    };
    txn.respond(.{ .ErrorCode = .Success, .RecordRoleEnergys = energys });
}

pub fn onNewTowerMedalInfoRequest(
    txn: *Transaction(pb.NewTowerMedalInfoRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    basic_comp: *const PlayerBasicComponent,
) !void {
    const now = (std.Io.Clock.real).now(io).toSeconds();
    const info = simple_activity2.loadInfo(fs, alloc.arena, basic_comp.player_id);
    const entries = activity_heavy_h2.buildNewTowerMedalEntries(alloc.arena, assets, info, now) catch |err| {
        log.err("build new tower medals failed: {t}", .{err});
        txn.respond(.{ .NewTowerMedalInfos = .empty });
        return;
    };
    var infos: std.ArrayList(pb.NewTowerMedalInfo) = .empty;
    for (entries.items) |entry| {
        try infos.append(alloc.arena, .{
            .MedalGroupId = entry.group_id,
            .SeasonId = entry.season_id,
            .CycleId = entry.cycle_id,
            .Progress = entry.progress,
            .CompleteTime = entry.complete_time,
        });
    }
    txn.respond(.{ .NewTowerMedalInfos = infos });
}

pub fn onNewTowerRecommendRequest(
    txn: *Transaction(pb.NewTowerRecommendRequest),
) !void {
    txn.respond(.{
        .ErrorCode = .Success,
        .NewTowerRecommendData = pb.NewTowerRecommendData{ .RecommendLevels = .empty },
    });
}

pub fn onNewTowerLastCycleInfoRequest(
    txn: *Transaction(pb.NewTowerLastCycleInfoRequest),
) !void {
    txn.respond(.{ .ErrorCode = .Success, .NewTowerCycleRecordPb = null });
}

pub fn onNewTowerSeasonTaskDataUpdateRequest(
    txn: *Transaction(pb.NewTowerSeasonTaskDataUpdateRequest),
    alloc: mem.Alloc,
    fs: *FileSystem,
    assets: *const Assets,
    basic_comp: *const PlayerBasicComponent,
) !void {
    const active = activeContext(assets);
    const param = active.param orelse {
        txn.respond(.{ .SeasonTasks = .empty });
        return;
    };
    const info = simple_activity2.loadInfo(fs, alloc.arena, basic_comp.player_id);
    const tasks = activity_heavy_h2.newTowerBuildSeasonTasks(alloc.arena, assets, info, active.activity_id, param) catch |err| {
        log.err("build new tower season tasks failed: {t}", .{err});
        txn.respond(.{ .SeasonTasks = .empty });
        return;
    };
    txn.respond(.{ .SeasonTasks = tasks });
}

pub fn onNewTowerRewardRequest(
    txn: *Transaction(pb.NewTowerRewardRequest),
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
    const code = activity_heavy_h2.newTowerClaimReward(ctx, 0, txn.message.Indexs.items) catch |err| blk: {
        log.err("new tower reward claim failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}

pub fn onNewTowerSeasonRewardRequest(
    txn: *Transaction(pb.NewTowerSeasonRewardRequest),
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
    const code = activity_heavy_h2.newTowerClaimSeasonReward(ctx, 0, txn.message.Indexs.items) catch |err| blk: {
        log.err("new tower season reward claim failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}

pub fn onNewTowerSeasonScoreRewardRequest(
    txn: *Transaction(pb.NewTowerSeasonScoreRewardRequest),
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
    const code = activity_heavy_h2.newTowerClaimSeasonScoreReward(ctx, 0, txn.message.Indexs.items) catch |err| blk: {
        log.err("new tower season score reward claim failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}
