const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const Transaction = @import("../handlers.zig").Transaction;
const mem = @import("../../mem.zig");
const Assets = @import("../../data/Assets.zig");
const Connection = @import("../../network/Connection.zig");
const EventQueue = @import("../../logic/EventQueue.zig");
const PlayerBasicComponent = @import("../../logic/component/player/PlayerBasicComponent.zig");
const PlayerInventoryComponent = @import("../../logic/component/player/PlayerInventoryComponent.zig");
const PlayerRoleComponent = @import("../../logic/component/player/PlayerRoleComponent.zig");
const PlayerWeaponComponent = @import("../../logic/component/player/PlayerWeaponComponent.zig");
const PlayerEchoComponent = @import("../../logic/component/player/PlayerEchoComponent.zig");
const PlayerDungeonComponent = @import("../../logic/component/player/PlayerDungeonComponent.zig");
const DungeonInfo = @import("../../fs/DungeonInfo.zig");
const TowerState = @import("../../fs/TowerState.zig");
const file_util = @import("../../fs/file_util.zig");
const tower = @import("../../logic/helpers/tower.zig");
const daily_progress = @import("../../logic/helpers/daily_progress.zig");
const activity_reward = @import("../../logic/helpers/activity_reward.zig");

const FileSystem = common.FileSystem;
const log = std.log.scoped(.tower_handler);

fn nowSeconds(io: std.Io) i64 {
    const realtime_clock: std.Io.Clock = .real;
    return realtime_clock.now(io).toSeconds();
}

fn playerStatePath(arena: std.mem.Allocator, player_id: i32, name: []const u8) ![]const u8 {
    return try std.fmt.allocPrint(arena, "player/{d}/{s}", .{ player_id, name });
}

fn pushTowerStateUpdates(
    alloc: mem.Alloc,
    io: std.Io,
    assets: *const Assets,
    state: *const TowerState,
    difficulty: i32,
    season: i32,
    tower_config_id: i32,
    conn: *Connection,
) !void {
    if (assets.tables.tower_config.getDataById(tower_config_id)) |config| {
        const floor_pb = try tower.buildFloorInfo(alloc.arena, state, config);
        var floors: std.ArrayList(pb.TowerFloorPb) = .empty;
        try floors.append(alloc.arena, floor_pb);
        try conn.push(alloc.gpa, io, pb.TowerFloorUpdateNotify{ .TowerFloors = floors });
    }
    const info = try tower.buildTowerInfo(alloc.arena, assets, state);
    try conn.push(alloc.gpa, io, pb.TowerInfoUpdateNotify{ .TowerInfo = info });
    var diffs: std.ArrayList(pb.TowerDifficultyPb) = .empty;
    try diffs.append(alloc.arena, try tower.buildDifficultyInfo(alloc.arena, assets, state, difficulty, season));
    try conn.push(alloc.gpa, io, pb.TowerDifficultyUpdateNotify{ .TowerDifficulties = diffs });
}

pub fn onTowerRequest(
    txn: *Transaction(pb.TowerRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    basic_comp: *PlayerBasicComponent,
) !void {
    const now = nowSeconds(io);
    var state = tower.loadState(alloc.gpa, fs, basic_comp.player_id);
    defer state.deinit(alloc.gpa);
    const changed = tower.ensureState(&state, alloc.gpa, assets, now);
    if (changed) {
        tower.saveState(fs, basic_comp.player_id, &state, alloc.arena) catch |err| {
            log.err("failed to save tower state for player {d}: {t}", .{ basic_comp.player_id, err });
        };
    }
    const info = tower.buildTowerInfo(alloc.arena, assets, &state) catch |err| {
        log.err("failed to build tower info for player {d}: {t}", .{ basic_comp.player_id, err });
        txn.respond(.{});
        return;
    };
    txn.respond(.{ .TowerInfo = info });
}

pub fn onTowerSeasonUpdateRequest(
    txn: *Transaction(pb.TowerSeasonUpdateRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    basic_comp: *PlayerBasicComponent,
) !void {
    const now = nowSeconds(io);
    var state = tower.loadState(alloc.gpa, fs, basic_comp.player_id);
    defer state.deinit(alloc.gpa);
    const changed = tower.ensureState(&state, alloc.gpa, assets, now);
    if (changed) {
        tower.saveState(fs, basic_comp.player_id, &state, alloc.arena) catch |err| {
            log.err("failed to save tower state for player {d}: {t}", .{ basic_comp.player_id, err });
        };
    }
    const info = tower.buildTowerInfo(alloc.arena, assets, &state) catch |err| {
        log.err("failed to build tower info for player {d}: {t}", .{ basic_comp.player_id, err });
        txn.respond(.{});
        return;
    };
    txn.respond(.{
        .Towers = .{ .TowerInfo = info },
        .MaxUnlockDifficulty = info.MaxUnlockDifficulty,
    });
}

pub fn onTowerStartRequest(
    txn: *Transaction(pb.TowerStartRequest),
    assets: *const Assets,
    dungeon_comp: *PlayerDungeonComponent,
) !void {
    const config = assets.tables.tower_config.getDataById(txn.message.TowerConfigId) orelse {
        txn.respond(.{ .ErrorCode = .ErrTowerConfigNotFound, .NeedUpdateSeason = false });
        return;
    };
    var role_ids: [8]i32 = [_]i32{0} ** 8;
    var skill_ids: [8]i32 = [_]i32{0} ** 8;
    var branch_ids: [8]i32 = [_]i32{0} ** 8;
    var count: usize = 0;
    for (txn.message.Formation.items) |slot| {
        if (slot.RoleId <= 0) continue;
        for (role_ids[0..count]) |existing| {
            if (existing == slot.RoleId) {
                txn.respond(.{ .ErrorCode = .ErrTowerFormationRoleDuplicate, .NeedUpdateSeason = false });
                return;
            }
        }
        if (count >= role_ids.len) {
            txn.respond(.{ .ErrorCode = .ErrTowerFormationCount, .NeedUpdateSeason = false });
            return;
        }
        role_ids[count] = slot.RoleId;
        skill_ids[count] = slot.LeaveSkillId;
        branch_ids[count] = slot.SkillBranchId;
        count += 1;
    }
    if (count == 0) {
        txn.respond(.{ .ErrorCode = .ErrTowerFormationCount, .NeedUpdateSeason = false });
        return;
    }
    dungeon_comp.prepareTowerRun(config.Id, role_ids[0..count], skill_ids[0..count], branch_ids[0..count]);
    log.info("tower start floor={d} inst={d} roles={d}", .{ config.Id, config.InstanceId, count });
    txn.respond(.{ .ErrorCode = .Success, .NeedUpdateSeason = false });
}

pub fn onTowerApplyFloorDataRequest(
    txn: *Transaction(pb.TowerApplyFloorDataRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    basic_comp: *const PlayerBasicComponent,
    dungeon_comp: *PlayerDungeonComponent,
    conn: *Connection,
) !void {
    const now_sec = nowSeconds(io);
    var state = tower.loadState(alloc.gpa, fs, basic_comp.player_id);
    defer state.deinit(alloc.gpa);
    _ = tower.ensureState(&state, alloc.gpa, assets, now_sec);
    const state_path = try playerStatePath(alloc.arena, basic_comp.player_id, TowerState.data_path);

    if (!txn.message.Apply) {
        if (state.pending != null) {
            state.clearPending(alloc.gpa);
            try fs.writeRewards(&.{.{ .path = state_path, .content = try file_util.serializeZon(alloc.arena, state) }});
        }
        txn.respond(.{ .ErrorCode = .Success, .NeedUpdateSeason = false });
        return;
    }

    const pending = state.pending orelse {
        txn.respond(.{ .ErrorCode = .Success, .NeedUpdateSeason = false });
        return;
    };
    const config = assets.tables.tower_config.getDataById(pending.tower_config_id) orelse {
        txn.respond(.{ .ErrorCode = .ErrTowerConfigNotFound, .NeedUpdateSeason = false });
        return;
    };
    const difficulty = if (pending.difficulty != 0) pending.difficulty else config.Difficulty;
    const season = if (pending.season != 0)
        pending.season
    else if (difficulty == 3)
        config.Season
    else
        state.season;
    _ = try state.upsertFloor(alloc.gpa, difficulty, season, pending);
    state.clearPending(alloc.gpa);
    tower.afterFloorCommitted(&state, assets, difficulty, season);
    _ = try tower.applyQuickPass(alloc.gpa, &state, assets, difficulty, season, now_sec);

    const staged_dungeon = try dungeon_comp.stageClear(
        alloc.gpa,
        alloc.arena,
        dungeon_comp.info.current_instance_id,
        dungeon_comp.info.run_id,
    );
    var dungeon_committed = false;
    defer if (!dungeon_committed) {
        if (staged_dungeon) |next_dungeon| next_dungeon.deinit(alloc.gpa);
    };

    var saves: [2]FileSystem.Save = undefined;
    var save_count: usize = 0;
    saves[save_count] = .{
        .path = state_path,
        .content = try file_util.serializeZon(alloc.arena, state),
    };
    save_count += 1;
    if (staged_dungeon) |next_dungeon| {
        saves[save_count] = .{
            .path = try playerStatePath(alloc.arena, dungeon_comp.player_id, DungeonInfo.data_path),
            .content = try file_util.serializeZon(alloc.arena, next_dungeon),
        };
        save_count += 1;
    }
    try fs.writeRewards(saves[0..save_count]);
    if (staged_dungeon) |next_dungeon| {
        dungeon_comp.commitStagedInfo(alloc.gpa, next_dungeon);
        dungeon_committed = true;
    }

    pushTowerStateUpdates(alloc, io, assets, &state, difficulty, season, config.Id, conn) catch |err| {
        log.warn("failed to push tower update after apply for player {d}: {t}", .{ basic_comp.player_id, err });
    };
    daily_progress.bump(.{
        .gpa = alloc.gpa,
        .arena = alloc.arena,
        .fs = fs,
        .player_id = basic_comp.player_id,
    }, .tower_floor, 1);
    log.info("tower floor {d} applied for player {d}: difficulty={d} season={d}", .{
        config.Id,
        basic_comp.player_id,
        difficulty,
        season,
    });
    txn.respond(.{ .ErrorCode = .Success, .NeedUpdateSeason = false });
}

pub fn onTowerRewardRequest(
    txn: *Transaction(pb.TowerRewardRequest),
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
    conn: *Connection,
) !void {
    const difficulty = txn.message.Difficulty;
    if (difficulty <= 0) {
        txn.respond(.{ .ErrorCode = .ErrTowerRewardNotFound, .NeedUpdateSeason = false });
        return;
    }
    const now_sec = nowSeconds(io);
    var state = tower.loadState(alloc.gpa, fs, basic_comp.player_id);
    defer state.deinit(alloc.gpa);
    _ = tower.ensureState(&state, alloc.gpa, assets, now_sec);
    const season = if (state.season > 0) state.season else tower.activeSeason(assets);
    const entries = try tower.collectRewardEntries(alloc.arena, assets, difficulty, season);
    if (entries.items.len == 0) {
        txn.respond(.{ .ErrorCode = .ErrTowerRewardNotFound, .NeedUpdateSeason = false });
        return;
    }

    var requested: std.ArrayList(i32) = .empty;
    for (txn.message.RewardIndexList.items) |index| {
        if (std.mem.indexOfScalar(i32, requested.items, index) == null) {
            try requested.append(alloc.arena, index);
        }
    }
    if (requested.items.len == 0) try requested.append(alloc.arena, txn.message.RewardIndex);

    const stars = TowerState.totalStars(&state, difficulty, season);
    for (requested.items) |index| {
        if (index < 0 or @as(usize, @intCast(index)) >= entries.items.len) {
            txn.respond(.{ .ErrorCode = .ErrTowerRewardNotFound, .NeedUpdateSeason = false });
            return;
        }
        if (stars < entries.items[@intCast(index)].target) {
            txn.respond(.{ .ErrorCode = .ErrTowerRewardTarget, .NeedUpdateSeason = false });
            return;
        }
    }

    const components: activity_reward.Components = .{
        .conn = conn,
        .alloc = alloc,
        .io = io,
        .fs = fs,
        .assets = assets,
        .events = events,
        .inventory_comp = inventory_comp,
        .basic_comp = basic_comp,
        .role_comp = role_comp,
        .weapon_comp = weapon_comp,
        .echo_comp = echo_comp,
    };
    var claimed: std.ArrayList(i32) = .empty;
    var drop_ids: std.ArrayList(i32) = .empty;
    for (requested.items) |index| {
        if (TowerState.hasRewardIndex(&state, difficulty, season, index)) continue;
        const entry = entries.items[@intCast(index)];
        if (try TowerState.addRewardIndex(&state, alloc.gpa, difficulty, season, index)) {
            try claimed.append(alloc.arena, index);
            if (entry.drop_id > 0) try drop_ids.append(alloc.arena, entry.drop_id);
        }
    }
    if (claimed.items.len == 0) {
        txn.respond(.{ .ErrorCode = .Success, .NeedUpdateSeason = false });
        return;
    }

    const state_path = try playerStatePath(alloc.arena, basic_comp.player_id, TowerState.data_path);
    const state_save: FileSystem.Save = .{
        .path = state_path,
        .content = try file_util.serializeZon(alloc.arena, state),
    };
    _ = activity_reward.grantDropsWithSaves(components, drop_ids.items, &.{state_save}) catch |err| {
        log.err("failed to commit tower rewards for player {d}: {t}", .{ basic_comp.player_id, err });
        txn.respond(.{ .ErrorCode = .InternalError, .NeedUpdateSeason = false });
        return;
    };
    const info = tower.buildTowerInfo(alloc.arena, assets, &state) catch null;
    if (info) |value| {
        conn.push(alloc.gpa, io, pb.TowerInfoUpdateNotify{ .TowerInfo = value }) catch |err| {
            log.warn("failed to push tower info after reward: {t}", .{err});
        };
    }
    if (tower.buildDifficultyInfo(alloc.arena, assets, &state, difficulty, season)) |diff| {
        var diffs: std.ArrayList(pb.TowerDifficultyPb) = .empty;
        try diffs.append(alloc.arena, diff);
        conn.push(alloc.gpa, io, pb.TowerDifficultyUpdateNotify{ .TowerDifficulties = diffs }) catch |err| {
            log.warn("failed to push tower difficulty after reward: {t}", .{err});
        };
    } else |_| {}
    log.info("tower reward claimed for player {d}: difficulty={d} indices={d}", .{
        basic_comp.player_id,
        difficulty,
        claimed.items.len,
    });
    txn.respond(.{ .ErrorCode = .Success, .NeedUpdateSeason = false, .RewardIndexList = claimed });
}

pub fn onTowerResetRequest(
    txn: *Transaction(pb.TowerResetRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    basic_comp: *const PlayerBasicComponent,
    conn: *Connection,
) !void {
    const config = assets.tables.tower_config.getDataById(txn.message.TowerConfigId) orelse {
        txn.respond(.{
            .ErrorCode = .ErrTowerConfigNotFound,
            .NeedUpdateSeason = false,
            .TowerConfigId = txn.message.TowerConfigId,
        });
        return;
    };
    const now_sec = nowSeconds(io);
    var state = tower.loadState(alloc.gpa, fs, basic_comp.player_id);
    defer state.deinit(alloc.gpa);
    _ = tower.ensureState(&state, alloc.gpa, assets, now_sec);
    const difficulty = config.Difficulty;
    const season = if (difficulty == 3) config.Season else state.season;
    const removed = try TowerState.removeFloor(&state, alloc.gpa, difficulty, season, config.Id);
    if (removed) {
        const state_path = try playerStatePath(alloc.arena, basic_comp.player_id, TowerState.data_path);
        try fs.writeRewards(&.{.{ .path = state_path, .content = try file_util.serializeZon(alloc.arena, state) }});
        pushTowerStateUpdates(alloc, io, assets, &state, difficulty, season, config.Id, conn) catch |err| {
            log.warn("failed to push tower update after reset for player {d}: {t}", .{ basic_comp.player_id, err });
        };
        log.info("tower floor {d} reset for player {d}", .{ config.Id, basic_comp.player_id });
    }
    txn.respond(.{
        .ErrorCode = .Success,
        .NeedUpdateSeason = false,
        .TowerConfigId = config.Id,
    });
}
