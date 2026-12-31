const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const Assets = @import("../../data/Assets.zig");
const ActivityProgressInfo = @import("../../fs/ActivityProgressInfo.zig");
const activity_progress = @import("activity_progress.zig");
const TimePointRewardActivity = @import("../../data/tables/TimePointRewardActivity.zig");
const Reward = @import("reward.zig");
const mem = @import("../../mem.zig");
const Connection = @import("../../network/Connection.zig");
const PlayerBasicComponent = @import("../component/player/PlayerBasicComponent.zig");
const PlayerInventoryComponent = @import("../component/player/PlayerInventoryComponent.zig");

const FileSystem = common.FileSystem;
const log = std.log.scoped(.time_point_reward);

pub const group_reward_claimed: i32 = 30;

pub fn loadInfo(fs: *FileSystem, allocator: std.mem.Allocator, player_id: i32) !ActivityProgressInfo {
    return try activity_progress.load(fs, allocator, player_id);
}

pub fn rewardRowsForActivity(
    allocator: std.mem.Allocator,
    assets: *const Assets,
    activity_id: i32,
) !std.ArrayList(*const TimePointRewardActivity) {
    var rows: std.ArrayList(*const TimePointRewardActivity) = .empty;
    for (assets.tables.time_point_reward_activity.items) |*row| {
        if (row.ActivityId == activity_id) try rows.append(allocator, row);
    }
    std.mem.sort(*const TimePointRewardActivity, rows.items, {}, struct {
        fn lessThan(_: void, a: *const TimePointRewardActivity, b: *const TimePointRewardActivity) bool {
            return a.Id < b.Id;
        }
    }.lessThan);
    return rows;
}

pub fn isClaimed(
    info: ActivityProgressInfo,
    activity_id: i32,
    reward_id: i32,
) bool {
    return ActivityProgressInfo.get(info, activity_id, group_reward_claimed, reward_id, 0) > 0;
}

pub fn buildActivityData(
    allocator: std.mem.Allocator,
    assets: *const Assets,
    fs: *FileSystem,
    player_id: i32,
    activity_id: i32,
) !pb.ActivityTimePointRewarData {
    var data: pb.ActivityTimePointRewarData = .{};
    const info = loadInfo(fs, allocator, player_id) catch ActivityProgressInfo{};
    const rows = try rewardRowsForActivity(allocator, assets, activity_id);
    for (rows.items) |row| {
        const claimed = isClaimed(info, activity_id, row.Id);
        try data.Rewards.append(allocator, .{
            .Id = row.Id,
            .RewardTime = 0,
            .Rewarded = claimed,
            .CanGetReward = !claimed,
            .Task = .{
                .Id = row.Id,
                .Current = if (claimed) 1 else 0,
                .Target = 1,
                .Status = if (claimed) .ConditionTaskTaken else .ConditionTaskFinish,
            },
        });
    }
    return data;
}

pub fn claimRewards(
    fs: *FileSystem,
    alloc: mem.Alloc,
    assets: *const Assets,
    conn: *Connection,
    io: std.Io,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    player_id: i32,
    activity_id: i32,
    reward_ids: []const i32,
) !pb.ErrorCode {
    if (activity_id <= 0 or assets.tables.activity.getDataById(activity_id) == null) {
        return .ErrTimePointRewardActivityConfigNotFound;
    }
    if (reward_ids.len == 0) return .RequestParamError;

    var info = loadInfo(fs, alloc.arena, player_id) catch |err| blk: {
        log.warn("failed to load time point reward state for player {d}: {t}", .{ player_id, err });
        break :blk ActivityProgressInfo{};
    };

    var rows: std.ArrayList(TimePointRewardActivity) = .empty;
    for (reward_ids) |reward_id| {
        const row = assets.tables.time_point_reward_activity.getDataById(reward_id) orelse {
            return .ErrTimePointRewardActivityConfigNotFound;
        };
        if (row.ActivityId != activity_id) return .ErrTimePointRewardActivityConfigNotFound;
        for (rows.items) |existing| {
            if (existing.Id == reward_id) return .RequestParamRepeat;
        }
        if (isClaimed(info, activity_id, reward_id)) return .ErrTimePointRewardActivityRewarded;
        try rows.append(alloc.arena, row);
    }

    var items: std.ArrayList(Reward.Item) = .empty;
    for (rows.items) |row| {
        info = try activity_progress.set(
            alloc.arena,
            info,
            activity_id,
            group_reward_claimed,
            row.Id,
            1,
        );
        for (row.Rewards) |entry| {
            if (entry.Item1 <= 0 or entry.Item2 <= 0) continue;
            try items.append(alloc.arena, .{ .id = entry.Item1, .count = entry.Item2 });
        }
    }
    if (items.items.len == 0) {
        activity_progress.save(fs, alloc.arena, player_id, info) catch |err| {
            log.err("failed to save time point reward state for player {d}: {t}", .{ player_id, err });
            return .InternalError;
        };
        return .Success;
    }
    const save = activity_progress.prepareSave(alloc.arena, player_id, info) catch |err| {
        log.err("failed to prepare time point reward state for player {d}: {t}", .{ player_id, err });
        return .InternalError;
    };
    Reward.grantItems(
        fs,
        conn,
        io,
        alloc,
        assets,
        inventory_comp,
        basic_comp,
        activity_id,
        items.items,
        save,
    ) catch |err| {
        log.err("failed to commit time point reward for player {d}: {t}", .{ player_id, err });
        return .InternalError;
    };
    return .Success;
}
