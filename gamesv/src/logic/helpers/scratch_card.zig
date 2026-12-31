const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const Assets = @import("../../data/Assets.zig");
const ActivityProgressInfo = @import("../../fs/ActivityProgressInfo.zig");
const activity_progress = @import("activity_progress.zig");
const ScratchCardActivityRe = @import("../../data/tables/ScratchCardActivityRe.zig");
const ScratchCardRoundRe = @import("../../data/tables/ScratchCardRoundRe.zig");
const ScratchCardTimesRe = @import("../../data/tables/ScratchCardTimesRe.zig");
const Reward = @import("reward.zig");
const mem = @import("../../mem.zig");
const Connection = @import("../../network/Connection.zig");
const PlayerBasicComponent = @import("../component/player/PlayerBasicComponent.zig");
const PlayerInventoryComponent = @import("../component/player/PlayerInventoryComponent.zig");

const FileSystem = common.FileSystem;
const log = std.log.scoped(.scratch_card);

pub const group_revealed: i32 = 1;
pub const group_task_day: i32 = 20;
pub const group_task_granted: i32 = 21;

pub const TickResult = struct {
    conditions: std.ArrayList(pb.ScratchTicketConditionData) = .empty,
    changed: bool = false,
};

pub fn loadInfo(fs: *FileSystem, allocator: std.mem.Allocator, player_id: i32) !ActivityProgressInfo {
    return try activity_progress.load(fs, allocator, player_id);
}

pub fn saveInfo(
    fs: *FileSystem,
    allocator: std.mem.Allocator,
    player_id: i32,
    info: ActivityProgressInfo,
) !void {
    try activity_progress.save(fs, allocator, player_id, info);
}

pub fn getActivity(assets: *const Assets, activity_id: i32) ?ScratchCardActivityRe {
    return assets.tables.scratch_card_activity.getDataById(activity_id);
}

pub fn getRound(assets: *const Assets, round_id: i32) ?ScratchCardRoundRe {
    return assets.tables.scratch_card_round.getDataById(round_id);
}

pub fn roundCellCount(round: ScratchCardRoundRe) i32 {
    const size = if (round.Size > 0) round.Size else 7;
    return size * size;
}

pub fn rewardAt(assets: *const Assets, round_id: i32, cell_index: i32) ?pb.ScratchCardRewardData {
    if (cell_index < 0) return null;
    var ordinal: i32 = 0;
    for (assets.tables.scratch_card_reward.items) |row| {
        if (row.RoundId != round_id) continue;
        if (ordinal == cell_index) {
            if (row.RewardItem.Item1 <= 0 or row.RewardItem.Item2 <= 0) return null;
            return .{
                .ItemId = row.RewardItem.Item1,
                .Count = row.RewardItem.Item2,
            };
        }
        ordinal += 1;
    }
    return null;
}

pub fn isCellRevealed(info: ActivityProgressInfo, activity_id: i32, cell_index: i32) bool {
    return ActivityProgressInfo.get(info, activity_id, group_revealed, cell_index, 0) > 0;
}

pub fn revealedCount(
    assets: *const Assets,
    info: ActivityProgressInfo,
    activity_id: i32,
    round_id: i32,
) i32 {
    var count: i32 = 0;
    var ordinal: i32 = 0;
    for (assets.tables.scratch_card_reward.items) |row| {
        if (row.RoundId != round_id) continue;
        if (isCellRevealed(info, activity_id, ordinal)) count += 1;
        ordinal += 1;
    }
    return count;
}

pub fn roundComplete(
    assets: *const Assets,
    info: ActivityProgressInfo,
    activity_id: i32,
    round: ScratchCardRoundRe,
) bool {
    const total = roundCellCount(round);
    if (total <= 0) return false;
    return revealedCount(assets, info, activity_id, round.RoundId) >= total;
}

pub fn previousRoundComplete(
    assets: *const Assets,
    info: ActivityProgressInfo,
    round: ScratchCardRoundRe,
) bool {
    if (round.PreRoundId == 0) return true;
    const prev = getRound(assets, round.PreRoundId) orelse return false;
    return roundComplete(assets, info, round.ActivityId, prev);
}

pub fn buildLeftRewardItems(
    allocator: std.mem.Allocator,
    assets: *const Assets,
    info: ActivityProgressInfo,
    activity_id: i32,
    round_id: i32,
) !std.ArrayList(pb.MapEntry(i32, i32)) {
    var left: std.ArrayList(pb.MapEntry(i32, i32)) = .empty;
    var ordinal: i32 = 0;
    for (assets.tables.scratch_card_reward.items) |row| {
        if (row.RoundId != round_id) continue;
        const cell_index = ordinal;
        ordinal += 1;
        if (isCellRevealed(info, activity_id, cell_index)) continue;
        const item_id = row.RewardItem.Item1;
        const count = row.RewardItem.Item2;
        if (item_id <= 0 or count <= 0) continue;
        var found = false;
        for (left.items) |*entry| {
            if (entry.key == item_id) {
                entry.value +|= count;
                found = true;
                break;
            }
        }
        if (!found) {
            try left.append(allocator, .{ .key = item_id, .value = count });
        }
    }
    return left;
}

fn taskLimit(task: ScratchCardTimesRe) i32 {
    return if (task.RefreshTimesLimit > 0) task.RefreshTimesLimit else 1;
}

const ConditionStatus = struct {
    progress: i32,
    finished: i32,
};

fn conditionStatus(task: ScratchCardTimesRe, waveplate_spent: i32) ConditionStatus {
    const limit = taskLimit(task);
    switch (task.TaskType) {
        1 => {
            return .{ .progress = 1, .finished = @min(limit, 1) };
        },
        2 => {
            const target = if (task.TaskParams.len > 0 and task.TaskParams[0] > 0)
                task.TaskParams[0]
            else
                40;
            const spent = @max(waveplate_spent, 0);
            var units = @divFloor(spent, target);
            if (units > limit) units = limit;
            const progress = if (units >= limit) target else spent - units * target;
            return .{ .progress = progress, .finished = units };
        },
        else => return .{ .progress = 0, .finished = 0 },
    }
}

pub fn buildConditions(
    allocator: std.mem.Allocator,
    assets: *const Assets,
    info: ActivityProgressInfo,
    activity_id: i32,
    waveplate_spent: i32,
) !std.ArrayList(pb.ScratchTicketConditionData) {
    _ = info;
    var conditions: std.ArrayList(pb.ScratchTicketConditionData) = .empty;
    const activity = getActivity(assets, activity_id) orelse return conditions;
    for (activity.TaskIdList) |task_id| {
        const task = assets.tables.scratch_card_times.getDataById(task_id) orelse continue;
        const status = conditionStatus(task, waveplate_spent);
        try conditions.append(allocator, .{
            .Id = task_id,
            .Progress = status.progress,
            .FinishedAchievementNum = status.finished,
        });
    }
    return conditions;
}

pub fn tickConditions(
    fs: *FileSystem,
    alloc: mem.Alloc,
    assets: *const Assets,
    conn: *Connection,
    io: std.Io,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    player_id: i32,
    activity_id: i32,
    waveplate_spent: i32,
    today: i64,
) !TickResult {
    var result: TickResult = .{};
    const activity = getActivity(assets, activity_id) orelse return result;

    var info = loadInfo(fs, alloc.arena, player_id) catch |err| blk: {
        log.warn("failed to load activity progress for player {d}: {t}", .{ player_id, err });
        break :blk ActivityProgressInfo{};
    };

    var items: std.ArrayList(Reward.Item) = .empty;
    for (activity.TaskIdList) |task_id| {
        const task = assets.tables.scratch_card_times.getDataById(task_id) orelse continue;
        const status = conditionStatus(task, waveplate_spent);

        const stored_day = ActivityProgressInfo.get(info, activity_id, group_task_day, task_id, -1);
        var granted: i32 = 0;
        if (stored_day == today) {
            const raw = ActivityProgressInfo.get(info, activity_id, group_task_granted, task_id, 0);
            granted = @intCast(@max(raw, 0));
        } else {
            info = try activity_progress.set(alloc.arena, info, activity_id, group_task_day, task_id, today);
            info = try activity_progress.set(alloc.arena, info, activity_id, group_task_granted, task_id, 0);
            result.changed = true;
        }

        if (status.finished > granted) {
            var due = status.finished - granted;
            if (due > 16) due = 16;
            if (task.TaskReward > 0) {
                var resolved: std.ArrayList(Reward.Item) = .empty;
                try Reward.resolveRewardAtWorldLevel(assets, task.TaskReward, basic_comp.info.attributes.cur_world_level, &resolved, alloc.arena);
                var i: i32 = 0;
                while (i < due) : (i += 1) {
                    for (resolved.items) |it| {
                        if (it.id > 0 and it.count > 0) try items.append(alloc.arena, it);
                    }
                }
            }
            info = try activity_progress.set(
                alloc.arena,
                info,
                activity_id,
                group_task_granted,
                task_id,
                status.finished,
            );
            result.changed = true;
        }

        try result.conditions.append(alloc.arena, .{
            .Id = task_id,
            .Progress = status.progress,
            .FinishedAchievementNum = status.finished,
        });
    }

    if (result.changed) {
        if (items.items.len == 0) {
            saveInfo(fs, alloc.arena, player_id, info) catch |err| {
                log.err("failed to save activity progress for player {d}: {t}", .{ player_id, err });
            };
        } else {
            const save = activity_progress.prepareSave(alloc.arena, player_id, info) catch |err| {
                log.err("failed to prepare scratch card save for player {d}: {t}", .{ player_id, err });
                return result;
            };
            Reward.grantItems(fs, conn, io, alloc, assets, inventory_comp, basic_comp, activity_id, items.items, save) catch |err| {
                log.err("failed to commit scratch card task rewards for player {d}: {t}", .{ player_id, err });
            };
        }
    }
    return result;
}

fn roundLessThan(_: void, a: *const ScratchCardRoundRe, b: *const ScratchCardRoundRe) bool {
    return a.PreRoundId < b.PreRoundId;
}

pub fn buildActivityData(
    allocator: std.mem.Allocator,
    assets: *const Assets,
    fs: *FileSystem,
    player_id: i32,
    activity_id: i32,
    waveplate_spent: i32,
) !pb.ActivityScratchTicketData {
    var result: pb.ActivityScratchTicketData = .{};
    if (getActivity(assets, activity_id) == null) return result;

    const info = loadInfo(fs, allocator, player_id) catch ActivityProgressInfo{};

    var rounds: std.ArrayList(*const ScratchCardRoundRe) = .empty;
    for (assets.tables.scratch_card_round.items) |*row| {
        if (row.ActivityId == activity_id) try rounds.append(allocator, row);
    }
    std.mem.sort(*const ScratchCardRoundRe, rounds.items, {}, roundLessThan);

    for (rounds.items) |round| {
        const total = roundCellCount(round.*);
        var round_data: pb.ScratchTicketRoundData = .{
            .RoundId = round.RoundId,
            .UnlockTime = 0,
        };
        var ordinal: i32 = 0;
        for (assets.tables.scratch_card_reward.items) |row| {
            if (row.RoundId != round.RoundId) continue;
            const cell_index = ordinal;
            ordinal += 1;
            if (cell_index >= total) continue;
            if (row.RewardItem.Item1 <= 0 or row.RewardItem.Item2 <= 0) continue;
            if (!isCellRevealed(info, activity_id, cell_index)) continue;
            try round_data.AreaStageRewardDataList.append(allocator, .{
                .key = cell_index,
                .value = .{
                    .ItemId = row.RewardItem.Item1,
                    .Count = row.RewardItem.Item2,
                },
            });
        }
        round_data.LeftRewardItem = try buildLeftRewardItems(
            allocator,
            assets,
            info,
            activity_id,
            round.RoundId,
        );
        try result.RoundData.append(allocator, round_data);
    }

    result.ConditionData = try buildConditions(allocator, assets, info, activity_id, waveplate_spent);
    return result;
}
