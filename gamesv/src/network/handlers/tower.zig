const std = @import("std");
const pb = @import("proto").pb;
const Transaction = @import("../handlers.zig").Transaction;
const mem = @import("../../mem.zig");
const common = @import("common");
const Assets = @import("../../data/Assets.zig");
const PlayerBasicComponent = @import("../../logic/component/player/PlayerBasicComponent.zig");
const PlayerInventoryComponent = @import("../../logic/component/player/PlayerInventoryComponent.zig");
const PlayerDungeonComponent = @import("../../logic/component/player/PlayerDungeonComponent.zig");
const tower = @import("../../logic/helpers/tower.zig");
const TowerState = @import("../../fs/TowerState.zig");
const reward = @import("../../logic/helpers/reward.zig");

const FileSystem = common.FileSystem;
const log = std.log.scoped(.tower_handler);

fn nowSeconds(io: std.Io) i64 {
    const realtime_clock: std.Io.Clock = .real;
    return realtime_clock.now(io).toSeconds();
}

fn nowMs(io: std.Io) i64 {
    return (std.Io.Clock.awake).now(io).toMilliseconds();
}

fn roleCostUsed(
    state: *const TowerState,
    assets: *const Assets,
    difficulty: i32,
    season: i32,
    role_id: i32,
    exclude_tower_id: i32,
) i32 {
    const group = TowerState.findGroupConst(state, difficulty, season) orelse return 0;
    var used: i32 = 0;
    for (group.floors) |floor| {
        if (floor.tower_config_id == exclude_tower_id) continue;
        var includes = false;
        for (floor.roles) |role| {
            if (role.role_id == role_id) {
                includes = true;
                break;
            }
        }
        if (!includes) continue;
        if (assets.tables.tower_config.getDataById(floor.tower_config_id)) |config| {
            used += @max(config.Cost, 0);
        }
    }
    return used;
}

pub fn onTowerRequest(
    txn: *Transaction(pb.TowerRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    basic_comp: *PlayerBasicComponent,
) !void {
    _ = txn.message;
    const now = nowSeconds(io);
    var state = tower.loadState(alloc.gpa, fs, basic_comp.player_id);
    defer state.deinit(alloc.gpa);
    const changed = tower.ensureState(&state, alloc.gpa, assets, now);
    if (changed) {
        tower.saveState(fs, basic_comp.player_id, &state, alloc.arena) catch |err| {
            log.err("failed to save tower state for player {d}: {t}", .{ basic_comp.player_id, err });
        };
    }
    const data = tower.buildTowerAllData(alloc.arena, assets, &state) catch |err| {
        log.err("failed to build tower data for player {d}: {t}", .{ basic_comp.player_id, err });
        txn.respond(.{ .TowerData = .{} });
        return;
    };
    txn.respond(.{ .TowerData = data });
}

pub fn onTowerSeasonUpdateRequest(
    txn: *Transaction(pb.TowerSeasonUpdateRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    basic_comp: *PlayerBasicComponent,
) !void {
    _ = txn.message;
    const now = nowSeconds(io);
    var state = tower.loadState(alloc.gpa, fs, basic_comp.player_id);
    defer state.deinit(alloc.gpa);
    const changed = tower.ensureState(&state, alloc.gpa, assets, now);
    if (changed) {
        tower.saveState(fs, basic_comp.player_id, &state, alloc.arena) catch |err| {
            log.err("failed to save tower state for player {d}: {t}", .{ basic_comp.player_id, err });
        };
    }
    const data = tower.buildTowerAllData(alloc.arena, assets, &state) catch |err| {
        log.err("failed to build tower data for player {d}: {t}", .{ basic_comp.player_id, err });
        txn.respond(.{ .Towers = .{ .TowerAllData = .{} }, .MaxUnlockDifficulty = 0 });
        return;
    };
    txn.respond(.{
        .Towers = .{ .TowerAllData = data },
        .MaxUnlockDifficulty = 0,
    });
}

pub fn onTowerStartRequest(
    txn: *Transaction(pb.TowerStartRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    basic_comp: *PlayerBasicComponent,
    dungeon_comp: *PlayerDungeonComponent,
) !void {
    const config = assets.tables.tower_config.getDataById(txn.message.TowerId) orelse {
        txn.respond(.{ .ErrorCode = .ErrTowerConfigNotFound, .Flag = false });
        return;
    };
    const now = nowSeconds(io);
    var state = tower.loadState(alloc.gpa, fs, basic_comp.player_id);
    defer state.deinit(alloc.gpa);
    const changed = tower.ensureState(&state, alloc.gpa, assets, now);
    _ = changed;
    if (!tower.configMatchesSeason(config, state.season)) {
        txn.respond(.{ .ErrorCode = .ErrTowerSeasonUpdate, .Flag = false });
        return;
    }
    if (config.Difficulty > state.max_unlock_difficulty) {
        txn.respond(.{ .ErrorCode = .ErrTowerDifficultyNotClear, .Flag = false });
        return;
    }

    const roles = txn.message.Roles.items;
    if (roles.len == 0 or roles.len > 3) {
        txn.respond(.{ .ErrorCode = .ErrTowerFormationCount, .Flag = false });
        return;
    }
    var role_ids: [8]i32 = [_]i32{0} ** 8;
    var skill_ids: [8]i32 = [_]i32{0} ** 8;
    var branch_ids: [8]i32 = [_]i32{0} ** 8;
    for (roles, 0..) |role, index| {
        if (role.Q6n <= 0) {
            txn.respond(.{ .ErrorCode = .ErrTowerFormationCount, .Flag = false });
            return;
        }
        for (role_ids[0..index]) |existing| {
            if (existing == role.Q6n) {
                txn.respond(.{ .ErrorCode = .ErrTowerFormationRoleDuplicate, .Flag = false });
                return;
            }
        }
        const used = roleCostUsed(&state, assets, config.Difficulty, state.season, role.Q6n, config.Id);
        if (used + @max(config.Cost, 0) > 10) {
            txn.respond(.{ .ErrorCode = .ErrTowerRoleCost, .Flag = false });
            return;
        }
        role_ids[index] = role.Q6n;
        skill_ids[index] = role.sjn;
        branch_ids[index] = role.ajC;
    }

    state.clearPending(alloc.gpa);
    tower.saveState(fs, basic_comp.player_id, &state, alloc.arena) catch |err| {
        log.err("failed to save tower state before start for player {d}: {t}", .{ basic_comp.player_id, err });
        txn.respond(.{ .ErrorCode = .InternalError, .Flag = false });
        return;
    };

    dungeon_comp.setTowerFormation(config.Id, role_ids[0..roles.len], skill_ids[0..roles.len], branch_ids[0..roles.len]);
    dungeon_comp.tower_run_kind = 3;
    dungeon_comp.tower_run_instance_id = config.InstanceId;
    dungeon_comp.tower_run_id = 0;
    dungeon_comp.tower_started_ms = 0;
    dungeon_comp.tower_result_sent = false;
    dungeon_comp.tower_expected_monsters = 0;

    log.info("tower start player={d} config={d} inst={d} difficulty={d} roles={d}", .{
        basic_comp.player_id,
        config.Id,
        config.InstanceId,
        config.Difficulty,
        roles.len,
    });
    txn.respond(.{ .ErrorCode = .Success, .Flag = true });
}

pub fn onTowerResetRequest(
    txn: *Transaction(pb.TowerResetRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    basic_comp: *PlayerBasicComponent,
) !void {
    const config = assets.tables.tower_config.getDataById(txn.message.TowerId) orelse {
        txn.respond(.{
            .ErrorCode = .ErrTowerConfigNotFound,
            .TowerId = txn.message.TowerId,
            .Flag = false,
        });
        return;
    };
    const now = nowSeconds(io);
    var state = tower.loadState(alloc.gpa, fs, basic_comp.player_id);
    defer state.deinit(alloc.gpa);
    const changed = tower.ensureState(&state, alloc.gpa, assets, now);
    _ = changed;
    if (!tower.configMatchesSeason(config, state.season)) {
        txn.respond(.{
            .ErrorCode = .ErrTowerSeasonUpdate,
            .TowerId = txn.message.TowerId,
            .Flag = false,
        });
        return;
    }

    _ = state.removeFloor(alloc.gpa, config.Difficulty, state.season, config.Id) catch |err| {
        log.err("failed to remove tower floor {d} for player {d}: {t}", .{ config.Id, basic_comp.player_id, err });
        txn.respond(.{ .ErrorCode = .InternalError, .TowerId = config.Id, .Flag = false });
        return;
    };
    if (state.pending) |pending| {
        if (pending.tower_config_id == config.Id) state.clearPending(alloc.gpa);
    }
    tower.saveState(fs, basic_comp.player_id, &state, alloc.arena) catch |err| {
        log.err("failed to save tower state after reset for player {d}: {t}", .{ basic_comp.player_id, err });
        txn.respond(.{ .ErrorCode = .InternalError, .TowerId = config.Id, .Flag = false });
        return;
    };

    if (tower.buildTowerAllData(alloc.arena, assets, &state)) |data| {
        txn.conn.push(alloc.gpa, io, pb.TowerAllDataNotify{ .TowerData = data }) catch |err| {
            log.err("failed to push tower all data notify after reset: {t}", .{err});
        };
    } else |err| {
        log.err("failed to build tower data after reset: {t}", .{err});
    }

    txn.respond(.{
        .ErrorCode = .Success,
        .TowerId = config.Id,
        .Flag = true,
    });
}

pub fn onTowerRewardRequest(
    txn: *Transaction(pb.TowerRewardRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
) !void {
    const difficulty = txn.message.DifficultyId;
    const now = nowSeconds(io);
    var state = tower.loadState(alloc.gpa, fs, basic_comp.player_id);
    defer state.deinit(alloc.gpa);
    _ = tower.ensureState(&state, alloc.gpa, assets, now);

    const entries = tower.collectRewardEntries(alloc.arena, assets, difficulty, state.season) catch |err| {
        log.err("failed to collect tower reward entries for difficulty {d}: {t}", .{ difficulty, err });
        txn.respond(.{ .ErrorCode = .InternalError, .RewardIds = .empty, .Flag = false });
        return;
    };
    if (entries.items.len == 0) {
        txn.respond(.{ .ErrorCode = .ErrTowerRewardNotFound, .RewardIds = .empty, .Flag = false });
        return;
    }
    const requested = txn.message.RewardIds.items;
    if (requested.len == 0) {
        txn.respond(.{ .ErrorCode = .ErrTowerNoReward, .RewardIds = .empty, .Flag = false });
        return;
    }

    const stars = TowerState.totalStars(&state, difficulty, state.season);
    var validated: std.ArrayList(tower.RewardEntryView) = .empty;
    var seen: std.ArrayList(i32) = .empty;
    for (requested) |raw_index| {
        if (raw_index < 0) {
            txn.respond(.{ .ErrorCode = .ErrTowerRewardNotFound, .RewardIds = .empty, .Flag = false });
            return;
        }
        for (seen.items) |existing| {
            if (existing == raw_index) {
                txn.respond(.{ .ErrorCode = .ErrTowerRewardNotFound, .RewardIds = .empty, .Flag = false });
                return;
            }
        }
        const index: usize = @intCast(raw_index);
        if (index >= entries.items.len) {
            txn.respond(.{ .ErrorCode = .ErrTowerRewardNotFound, .RewardIds = .empty, .Flag = false });
            return;
        }
        const entry = entries.items[index];
        if (TowerState.hasRewardIndex(&state, difficulty, state.season, raw_index)) {
            txn.respond(.{ .ErrorCode = .ErrTowerRewarded, .RewardIds = .empty, .Flag = false });
            return;
        }
        if (entry.target > stars) {
            txn.respond(.{ .ErrorCode = .ErrTowerRewardTarget, .RewardIds = .empty, .Flag = false });
            return;
        }
        if (entry.drop_id <= 0) {
            txn.respond(.{ .ErrorCode = .ErrTowerRewardNotFound, .RewardIds = .empty, .Flag = false });
            return;
        }
        validated.append(alloc.arena, entry) catch |err| {
            log.err("failed to append tower reward entry: {t}", .{err});
            txn.respond(.{ .ErrorCode = .InternalError, .RewardIds = .empty, .Flag = false });
            return;
        };
        seen.append(alloc.arena, raw_index) catch |err| {
            log.err("failed to append tower reward index: {t}", .{err});
            txn.respond(.{ .ErrorCode = .InternalError, .RewardIds = .empty, .Flag = false });
            return;
        };
    }

    for (validated.items) |entry| {
        reward.grantReward(fs, txn.conn, io, alloc, assets, inventory_comp, basic_comp, entry.drop_id) catch |err| {
            log.err("failed to grant tower reward drop {d} for player {d}: {t}", .{
                entry.drop_id,
                basic_comp.player_id,
                err,
            });
            txn.respond(.{ .ErrorCode = .InternalError, .RewardIds = .empty, .Flag = false });
            return;
        };
    }
    for (seen.items) |raw_index| {
        _ = state.addRewardIndex(alloc.gpa, difficulty, state.season, raw_index) catch |err| {
            log.err("failed to record tower reward index {d} for player {d}: {t}", .{
                raw_index,
                basic_comp.player_id,
                err,
            });
            txn.respond(.{ .ErrorCode = .InternalError, .RewardIds = .empty, .Flag = false });
            return;
        };
    }
    tower.saveState(fs, basic_comp.player_id, &state, alloc.arena) catch |err| {
        log.err("failed to save tower state after reward for player {d}: {t}", .{ basic_comp.player_id, err });
        txn.respond(.{ .ErrorCode = .InternalError, .RewardIds = .empty, .Flag = false });
        return;
    };

    if (tower.buildGroupInfo(alloc.arena, assets, &state, difficulty, state.season)) |group| {
        var groups: std.ArrayList(pb.TowerGroupInfo) = .empty;
        groups.append(alloc.arena, group) catch {};
        txn.conn.push(alloc.gpa, io, pb.TowerDataUpdateNotify{ .Groups = groups }) catch |err| {
            log.err("failed to push tower data update notify after reward: {t}", .{err});
        };
    } else |err| {
        log.err("failed to build tower group after reward: {t}", .{err});
    }

    var claimed_ids: std.ArrayList(i32) = .empty;
    claimed_ids.appendSlice(alloc.arena, seen.items) catch {};
    txn.respond(.{
        .ErrorCode = .Success,
        .RewardIds = claimed_ids,
        .Flag = true,
    });
}

pub fn onTowerApplyFloorDataRequest(
    txn: *Transaction(pb.TowerApplyFloorDataRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    basic_comp: *PlayerBasicComponent,
) !void {
    const now = nowSeconds(io);
    var state = tower.loadState(alloc.gpa, fs, basic_comp.player_id);
    defer state.deinit(alloc.gpa);
    _ = tower.ensureState(&state, alloc.gpa, assets, now);

    if (!txn.message.Flag) {
        state.clearPending(alloc.gpa);
        tower.saveState(fs, basic_comp.player_id, &state, alloc.arena) catch |err| {
            log.err("failed to save tower state while discarding pending floor: {t}", .{err});
        };
        txn.respond(.{ .ErrorCode = .Success, .Flag = false });
        return;
    }

    const pending = state.pending orelse {
        txn.respond(.{ .ErrorCode = .Success, .Flag = false });
        return;
    };
    if (pending.season != state.season) {
        state.clearPending(alloc.gpa);
        txn.respond(.{ .ErrorCode = .ErrTowerSeasonUpdate, .Flag = false });
        return;
    }
    _ = state.upsertFloor(alloc.gpa, pending.difficulty, pending.season, pending) catch |err| {
        log.err("failed to apply tower floor {d} for player {d}: {t}", .{ pending.tower_config_id, basic_comp.player_id, err });
        txn.respond(.{ .ErrorCode = .InternalError, .Flag = false });
        return;
    };
    state.clearPending(alloc.gpa);
    tower.afterFloorCommitted(&state, assets, pending.difficulty, pending.season);
    // Clearing a floor can push the season past a TowerQuickPass star
    // threshold; the pass was registered but never applied before.
    const now_ms = std.Io.Clock.awake.now(io).toMilliseconds();
    _ = tower.applyQuickPass(alloc.gpa, &state, assets, pending.difficulty, pending.season, now_ms) catch |err| blk: {
        log.err("failed to apply tower quick pass for player {d}: {t}", .{ basic_comp.player_id, err });
        break :blk false;
    };
    tower.saveState(fs, basic_comp.player_id, &state, alloc.arena) catch |err| {
        log.err("failed to save tower state after apply for player {d}: {t}", .{ basic_comp.player_id, err });
        txn.respond(.{ .ErrorCode = .InternalError, .Flag = false });
        return;
    };

    if (tower.buildTowerAllData(alloc.arena, assets, &state)) |data| {
        txn.conn.push(alloc.gpa, io, pb.TowerAllDataNotify{ .TowerData = data }) catch |err| {
            log.err("failed to push tower all data notify after apply: {t}", .{err});
        };
    } else |err| {
        log.err("failed to build tower data after apply: {t}", .{err});
    }

    log.info("tower floor committed player={d} config={d} star={d} maxUnlock={d}", .{
        basic_comp.player_id,
        pending.tower_config_id,
        pending.star,
        state.max_unlock_difficulty,
    });
    txn.respond(.{ .ErrorCode = .Success, .Flag = true });
}

pub fn onTowerFormationRecommendRequest(
    txn: *Transaction(pb.TowerFormationRecommendRequest),
    assets: *const Assets,
) !void {
    if (assets.tables.tower_config.getDataById(txn.message.TowerId) == null) {
        txn.respond(.{
            .ErrorCode = .ErrTowerConfigNotFound,
            .TowerId = txn.message.TowerId,
            .Formations = .empty,
            .Flag = false,
        });
        return;
    }
    txn.respond(.{
        .ErrorCode = .Success,
        .TowerId = txn.message.TowerId,
        .Formations = .empty,
        .Flag = false,
    });
}
