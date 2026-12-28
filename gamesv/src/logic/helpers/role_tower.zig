const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const mem = @import("../../mem.zig");
const Assets = @import("../../data/Assets.zig");
const Connection = @import("../../network/Connection.zig");
const comp_util = @import("../component/comp_util.zig");
const RoleTowerState = @import("../../fs/RoleTowerState.zig");
const PlayerInventoryComponent = @import("../component/player/PlayerInventoryComponent.zig");
const PlayerBasicComponent = @import("../component/player/PlayerBasicComponent.zig");
const Reward = @import("reward.zig");

const FileSystem = common.FileSystem;
const log = std.log.scoped(.role_tower);

pub fn loadState(fs: *common.FileSystem, allocator: std.mem.Allocator, player_id: i32) !RoleTowerState {
    const file_util = @import("../../fs/file_util.zig");
    return (try file_util.loadZon(
        RoleTowerState,
        allocator,
        allocator,
        fs,
        "player/{d}/{s}",
        .{ player_id, RoleTowerState.data_path },
    )) orelse .{};
}

pub fn saveState(fs: *common.FileSystem, allocator: std.mem.Allocator, player_id: i32, state: RoleTowerState) !void {
    const path = try std.fmt.allocPrint(allocator, "player/{d}/{s}", .{ player_id, RoleTowerState.data_path });
    try comp_util.saveStruct(fs, state, path, allocator);
}

pub fn buildActivityData(
    allocator: std.mem.Allocator,
    assets: *const Assets,
    activity_id: i32,
    now: i64,
) !pb.RoleTowerActivityData {
    var data: pb.RoleTowerActivityData = .{
        .RankRewardSettleTime = now + 7 * 24 * 60 * 60,
    };
    for (assets.tables.role_tower_level_group.items) |group| {
        if (group.ActivityId != activity_id) continue;
        for (assets.tables.role_tower_level.items) |level| {
            if (level.GroupId != group.Id) continue;
            var challenge: pb.RoleTowerChallengeInfo = .{
                .ChallengeId = level.Id,
                .IsUnlock = true,
                .UnlockTime = 0,
            };
            for (assets.tables.role_tower_stage.items) |stage| {
                var stage_info: pb.RoleTowerStageInfo = .{
                    .StageId = stage.Id,
                    .State = 0,
                    .EnergyCost = stage.FatigueCost,
                };
                for (assets.tables.role_tower_floor.items) |floor| {
                    if (floor.FloorGroupId != level.FloorGroupId) continue;
                    if (floor.Stage != stage.Stage) continue;
                    try stage_info.FloorInfos.append(allocator, .{
                        .FloorId = floor.Id,
                        .FloorType = floor.FloorType,
                        .HasBranch = floor.Branch != 0,
                    });
                }
                try challenge.StageInfos.append(allocator, stage_info);
            }
            try data.ChallengeInfos.append(allocator, challenge);
        }
    }
    for (assets.tables.role_tower_token.items) |token| {
        if (token.ActivityId != activity_id) continue;
        try data.UnlockTokens.append(allocator, token.Id);
    }
    return data;
}

/// Same shape as `buildActivityData` but with the player's saved state: floors
/// that were cleared report IsPassed/PassRemainTimeMs, stages report State 1,
/// and the challenge records a best record when anything has been settled.
pub fn buildActivityDataForPlayer(
    allocator: std.mem.Allocator,
    assets: *const Assets,
    activity_id: i32,
    now: i64,
    state: *const RoleTowerState,
) !pb.RoleTowerActivityData {
    var data: pb.RoleTowerActivityData = .{
        .RankRewardSettleTime = now + 7 * 24 * 60 * 60,
    };
    for (assets.tables.role_tower_level_group.items) |group| {
        if (group.ActivityId != activity_id) continue;
        for (assets.tables.role_tower_level.items) |level| {
            if (level.GroupId != group.Id) continue;
            var challenge: pb.RoleTowerChallengeInfo = .{
                .ChallengeId = level.Id,
                .IsUnlock = true,
                .UnlockTime = 0,
            };
            var best: ?pb.RoleTowerBestRecord = null;
            for (assets.tables.role_tower_stage.items) |stage| {
                const record = stageRecordFor(state, level.Id, stage.Id);
                var stage_info: pb.RoleTowerStageInfo = .{
                    .StageId = stage.Id,
                    .State = if (record != null and record.?.passed) 1 else 0,
                    .EnergyCost = stage.FatigueCost,
                    .PassRemainTimeMs = if (record) |r| r.remain_time_ms else 0,
                };
                if (record) |r| {
                    challenge.IsAllPassed = challenge.IsAllPassed or r.is_all_passed;
                    if (best == null) {
                        best = .{
                            .ChallengeId = level.Id,
                            .PassedFloorCount = r.passed_floor_count,
                            .RemainTimeMs = r.remain_time_ms,
                            .CostTimeMs = r.cost_time_ms,
                            .SettleTime = r.settle_time,
                            .IsAllPassed = r.is_all_passed,
                        };
                    }
                }
                for (assets.tables.role_tower_floor.items) |floor| {
                    if (floor.FloorGroupId != level.FloorGroupId) continue;
                    if (floor.Stage != stage.Stage) continue;
                    var floor_info: pb.RoleTowerFloorInfo = .{
                        .FloorId = floor.Id,
                        .FloorType = floor.FloorType,
                        .HasBranch = floor.Branch != 0,
                    };
                    if (record) |r| {
                        if (findFloorRecord(r, floor.Id)) |floor_record| {
                            floor_info.IsPassed = true;
                            floor_info.PassRemainTimeMs = floor_record.remain_time_ms;
                        }
                    }
                    try stage_info.FloorInfos.append(allocator, floor_info);
                }
                try challenge.StageInfos.append(allocator, stage_info);
            }
            var has_save = false;
            for (challenge.StageInfos.items) |stage_info| {
                if (stage_info.State != 0) {
                    has_save = true;
                    break;
                }
            }
            challenge.HasSave = has_save;
            if (best) |record| {
                challenge.uNS = .{ .BestRecord = record };
            }
            try data.ChallengeInfos.append(allocator, challenge);
        }
    }
    for (assets.tables.role_tower_token.items) |token| {
        if (token.ActivityId != activity_id) continue;
        try data.UnlockTokens.append(allocator, token.Id);
    }
    data.Score = state.score;
    for (state.claimed_reward_ids) |reward_id| {
        try data.ScoreTasks.append(allocator, reward_id);
    }
    return data;
}

fn stageRecordFor(state: *const RoleTowerState, challenge_id: i32, stage_id: i32) ?*const RoleTowerState.StageRecord {
    _ = challenge_id;
    return state.findRecordConst(stage_id);
}

fn findFloorRecord(record: *const RoleTowerState.StageRecord, floor_id: i32) ?RoleTowerState.FloorRecord {
    for (record.floors) |floor| {
        if (floor.floor_id == floor_id) return floor;
    }
    return null;
}

pub const EnterResult = struct {
    code: pb.ErrorCode = .Success,
    stage_info: pb.RoleTowerStageInfo = .{},
    floor_ids: std.ArrayList(i32) = .empty,
};

pub fn enterStage(
    assets: *const Assets,
    allocator: std.mem.Allocator,
    challenge_id: i32,
    stage_id: i32,
) !EnterResult {
    var result: EnterResult = .{};
    const stage = assets.tables.role_tower_stage.getDataById(stage_id) orelse {
        result.code = .RoleTowerStageConfigNotExist;
        return result;
    };
    var level: ?Assets.DataTables.RoleTowerLevel = null;
    for (assets.tables.role_tower_level.items) |row| {
        if (row.Id != challenge_id) continue;
        if (row.FloorGroupId > 0) level = row;
        break;
    }
    const selected = level orelse {
        result.code = .RoleTowerLevelConfigNotExist;
        return result;
    };
    if (stage.LevelPlayId <= 0 and stage.Id <= 0) {
        result.code = .RoleTowerLevelConfigNotExist;
        return result;
    }

    result.stage_info = .{
        .StageId = stage.Id,
        .State = 0,
        .EnergyCost = stage.FatigueCost,
    };
    for (assets.tables.role_tower_floor.items) |floor| {
        if (floor.FloorGroupId != selected.FloorGroupId) continue;
        if (floor.Stage != stage.Stage) continue;
        try result.stage_info.FloorInfos.append(allocator, .{
            .FloorId = floor.Id,
            .FloorType = floor.FloorType,
            .HasBranch = floor.Branch != 0,
        });
        try result.floor_ids.append(allocator, floor.Id);
    }
    return result;
}

pub const SettleResult = struct {
    code: pb.ErrorCode = .Success,
    is_all_passed: bool = false,
    passed_floor_count: i32 = 0,
};

/// Marks one floor cleared. Records keep the best (shortest) remain time, so a
/// slower replay never overwrites a better result.
pub fn settleFloor(
    gpa: std.mem.Allocator,
    state: *RoleTowerState,
    assets: *const Assets,
    challenge_id: i32,
    stage_id: i32,
    floor_id: i32,
    remain_time_ms: i64,
    cost_time_ms: i64,
    role_ids: []const i32,
    now: i64,
) !SettleResult {
    var result: SettleResult = .{};
    const stage = assets.tables.role_tower_stage.getDataById(stage_id) orelse {
        result.code = .RoleTowerStageConfigNotExist;
        return result;
    };
    const floor = assets.tables.role_tower_floor.getDataById(floor_id) orelse {
        result.code = .RoleTowerLevelConfigNotExist;
        return result;
    };
    if (floor.Stage != stage.Stage) {
        result.code = .RoleTowerLevelConfigNotExist;
        return result;
    }

    var level: ?Assets.DataTables.RoleTowerLevel = null;
    for (assets.tables.role_tower_level.items) |row| {
        if (row.Id != challenge_id) continue;
        level = row;
        break;
    }
    const selected = level orelse {
        result.code = .RoleTowerLevelConfigNotExist;
        return result;
    };
    if (selected.FloorGroupId != floor.FloorGroupId) {
        result.code = .RoleTowerLevelConfigNotExist;
        return result;
    }

    var record = try copyRecord(gpa, state.findRecordConst(stage_id));
    errdefer freeRecord(gpa, record);

    var floor_count: i32 = 0;
    for (assets.tables.role_tower_floor.items) |row| {
        if (row.FloorGroupId != selected.FloorGroupId) continue;
        if (row.Stage != stage.Stage) continue;
        floor_count += 1;
        if (row.Id == floor_id and !hasFloor(record.floors, floor_id)) {
            const updated = try gpa.alloc(RoleTowerState.FloorRecord, record.floors.len + 1);
            @memcpy(updated[0..record.floors.len], record.floors);
            updated[record.floors.len] = .{
                .floor_id = floor_id,
                .branch_index = floor.Branch,
                .remain_time_ms = remain_time_ms,
                .cost_time_ms = cost_time_ms,
            };
            if (record.floors.len != 0) gpa.free(record.floors);
            record.floors = updated;
        }
    }

    var passed_floor_count: i32 = 0;
    for (assets.tables.role_tower_floor.items) |row| {
        if (row.FloorGroupId != selected.FloorGroupId) continue;
        if (row.Stage != stage.Stage) continue;
        if (hasFloor(record.floors, row.Id)) passed_floor_count += 1;
    }

    record.stage_id = stage.Id;
    record.passed = true;
    record.passed_floor_count = passed_floor_count;
    record.is_all_passed = floor_count > 0 and passed_floor_count >= floor_count;
    if (record.remain_time_ms <= 0 or remain_time_ms > record.remain_time_ms) {
        record.remain_time_ms = remain_time_ms;
        record.cost_time_ms = cost_time_ms;
    }
    record.settle_time = now;
    if (record.role_ids.len == 0 and role_ids.len != 0) {
        const ids = try gpa.alloc(i32, role_ids.len);
        @memcpy(ids, role_ids);
        if (record.role_ids.len != 0) gpa.free(record.role_ids);
        record.role_ids = ids;
    }

    try replaceRecord(gpa, state, record);
    state.score = @max(state.score, passed_floor_count);

    result.is_all_passed = record.is_all_passed;
    result.passed_floor_count = passed_floor_count;
    return result;
}

fn copyRecord(gpa: std.mem.Allocator, old: ?*const RoleTowerState.StageRecord) !RoleTowerState.StageRecord {
    const src = old orelse return .{};
    var record = src.*;
    record.floors = &.{};
    record.role_ids = &.{};
    if (src.floors.len != 0) {
        const floors = try gpa.alloc(RoleTowerState.FloorRecord, src.floors.len);
        @memcpy(floors, src.floors);
        record.floors = floors;
    }
    if (src.role_ids.len != 0) {
        const roles = try gpa.alloc(i32, src.role_ids.len);
        @memcpy(roles, src.role_ids);
        record.role_ids = roles;
    }
    return record;
}

fn replaceRecord(gpa: std.mem.Allocator, state: *RoleTowerState, record: RoleTowerState.StageRecord) !void {
    if (state.findRecord(record.stage_id)) |existing| {
        freeRecord(gpa, existing.*);
        existing.* = record;
        return;
    }
    const records = try gpa.alloc(RoleTowerState.StageRecord, state.records.len + 1);
    @memcpy(records[0..state.records.len], state.records);
    records[state.records.len] = record;
    if (state.records.len != 0) gpa.free(state.records);
    state.records = records;
}

fn freeRecord(gpa: std.mem.Allocator, record: RoleTowerState.StageRecord) void {
    if (record.floors.len != 0) gpa.free(record.floors);
    if (record.role_ids.len != 0) gpa.free(record.role_ids);
}

fn hasFloor(floors: []const RoleTowerState.FloorRecord, floor_id: i32) bool {
    for (floors) |floor| {
        if (floor.floor_id == floor_id) return true;
    }
    return false;
}

pub const RewardGrant = struct {
    code: pb.ErrorCode = .Success,
    drop_ids: std.ArrayList(i32) = .empty,
};

pub fn prepareReward(
    gpa: std.mem.Allocator,
    allocator: std.mem.Allocator,
    assets: *const Assets,
    state: *RoleTowerState,
    reward_id: i32,
    score_reward_id: i32,
) !RewardGrant {
    var result: RewardGrant = .{};
    if (reward_id > 0) {
        const row = assets.tables.role_tower_reward.getDataById(reward_id) orelse {
            result.code = .RoleTowerStageConfigNotExist;
            return result;
        };
        if (state.isRewardClaimed(reward_id)) {
            result.code = .RoleTowerTaskRepeat;
            return result;
        }
        try result.drop_ids.append(allocator, row.DropId);
        try appendClaimedInt(gpa, &state.claimed_reward_ids, reward_id);
    }
    if (score_reward_id > 0) {
        const row = assets.tables.role_tower_score_reward.getDataById(score_reward_id) orelse {
            result.code = .RoleTowerStageConfigNotExist;
            return result;
        };
        if (state.isScoreRewardClaimed(score_reward_id)) {
            result.code = .RoleTowerTaskRepeat;
            return result;
        }
        if (state.score < row.NeedScore) {
            result.code = .RoleTowerLevelNotOpen;
            return result;
        }
        try result.drop_ids.append(allocator, row.DropId);
        try appendClaimedInt(gpa, &state.claimed_score_reward_ids, score_reward_id);
    }
    return result;
}

fn appendClaimedInt(gpa: std.mem.Allocator, ids: *[]i32, id: i32) !void {
    for (ids.*) |existing| {
        if (existing == id) return;
    }
    const updated = try gpa.alloc(i32, ids.len + 1);
    @memcpy(updated[0..ids.len], ids.*);
    updated[ids.len] = id;
    if (ids.len != 0) gpa.free(ids.*);
    ids.* = updated;
}

pub fn grantRewards(
    fs: *FileSystem,
    conn: *@import("../../network/Connection.zig"),
    io: std.Io,
    alloc: @import("../../mem.zig").Alloc,
    assets: *const Assets,
    inventory_comp: *PlayerInventoryComponent,
    basic_comp: *PlayerBasicComponent,
    drop_ids: []const i32,
) void {
    for (drop_ids) |drop_id| {
        if (drop_id <= 0) continue;
        Reward.grantReward(fs, conn, io, alloc, assets, inventory_comp, basic_comp, drop_id) catch |err| {
            log.err("failed to grant role tower drop {d}: {t}", .{ drop_id, err });
        };
    }
}
