const std = @import("std");
const pb = @import("proto").pb;
const Assets = @import("../../data/Assets.zig");
const ActivityExtraInfo = @import("../../fs/ActivityExtraInfo.zig");
const reward_mod = @import("reward.zig");

pub const daily_adventure_point_item_id: i32 = 13;

pub fn activeDailyActivityId(assets: *const Assets) i32 {
    const daily_type = @intFromEnum(pb.ActivityType.DailyAdventureActivity);
    var active: i32 = 0;
    for (assets.tables.activity.items) |cfg| {
        if (cfg.HideActivity or cfg.Type != daily_type) continue;
        if (cfg.Id > active) active = cfg.Id;
    }
    return active;
}

pub fn findDailyActivityForTask(assets: *const Assets, task_id: i32) ?i32 {
    const activity_id = activeDailyActivityId(assets);
    if (activity_id == 0 or task_id <= 0) return null;
    if (assets.tables.activity.getDataById(activity_id) == null) return null;
    const row = assets.tables.daily_adventure_activity.getDataById(activity_id) orelse return null;
    if (!ActivityExtraInfo.containsId(row.TaskList, task_id)) return null;
    return activity_id;
}

pub fn findDailyActivityForReward(assets: *const Assets, reward_id: i32) ?i32 {
    const activity_id = activeDailyActivityId(assets);
    if (activity_id == 0 or reward_id <= 0) return null;
    if (assets.tables.activity.getDataById(activity_id) == null) return null;
    const row = assets.tables.daily_adventure_activity.getDataById(activity_id) orelse return null;
    if (!ActivityExtraInfo.containsId(row.RewardList, reward_id)) return null;
    return activity_id;
}

pub fn activeMapExploreActivityId(assets: *const Assets) i32 {
    const explore_type = @intFromEnum(pb.ActivityType.Explore);
    var active: i32 = 0;
    for (assets.tables.activity.items) |cfg| {
        if (cfg.HideActivity or cfg.Type != explore_type) continue;
        active = cfg.Id;
    }
    return active;
}

pub fn rewardPreviewEntries(
    arena: std.mem.Allocator,
    assets: *const Assets,
    reward_id: i32,
) !std.ArrayList(pb.MapEntry(i32, i32)) {
    var entries: std.ArrayList(pb.MapEntry(i32, i32)) = .empty;
    if (reward_id <= 0) return entries;
    const package = assets.tables.drop_package.getDataById(reward_id) orelse return entries;
    var iterator = package.DropPreview.map.iterator();
    while (iterator.next()) |entry| {
        const item_id = entry.key_ptr.*;
        if (item_id <= 0) continue;
        const count = entry.value_ptr.*;
        if (count > 0) {
            try entries.append(arena, .{ .key = item_id, .value = count });
        } else if (reward_mod.isValidDropItem(assets, item_id)) {
            try entries.append(arena, .{
                .key = item_id,
                .value = reward_mod.resolveZeroCountItem(item_id, 1),
            });
        }
    }
    return entries;
}

/// HD-07: Lollo Stamp (item 19) is the only reward in these tasks. The 100
/// liveness task and the legacy sort-3000 tasks roll 1..3; the other two
/// fixed stamp packages always pay 1.
pub fn resolveTurntableStampCount(drop_id: u32, rng: std.Random) u32 {
    return switch (drop_id) {
        5260053, 5080504, 5160204, 5190804, 5234003 => rng.uintLessThan(u32, 3) + 1,
        5260051, 5260052 => 1,
        else => 1,
    };
}

pub fn buildMoonSignInData(
    arena: std.mem.Allocator,
    assets: *const Assets,
    info: ActivityExtraInfo,
    activity_id: i32,
) !pb.ActivityMoonSignInData {
    _ = assets;
    const state = ActivityExtraInfo.moonSignInState(info, activity_id);
    var selected: std.ArrayList(pb.MoonSignInConfigData) = .empty;
    for (state.selected) |entry| {
        try selected.append(arena, .{
            .MoonId = entry.moon_id,
            .MoonLabelTopId = entry.label_top_id,
            .MoonLabelBottomId = entry.label_bottom_id,
        });
    }
    return .{
        .MoonPhaseSelectList = selected,
        .IsGrandReward = state.grand_reward,
        .CurrentMoonId = state.current_moon_id,
    };
}

pub fn buildDailyAdventureData(
    arena: std.mem.Allocator,
    assets: *const Assets,
    info: ActivityExtraInfo,
    activity_id: i32,
    today: i64,
) !pb.DailyAdventureActivityData {
    const config = assets.tables.daily_adventure_activity.getDataById(activity_id) orelse return .{};
    const state = ActivityExtraInfo.dailyAdventureState(info, today);

    var tasks: std.ArrayList(pb.DailyAdventureActivityTask) = .empty;
    for (config.TaskList) |task_id| {
        if (task_id <= 0) continue;
        if (assets.tables.daily_adventure_task.getDataById(task_id) == null) continue;
        const claimed = ActivityExtraInfo.containsId(state.claimed_task_ids, task_id);
        try tasks.append(arena, .{
            .Id = task_id,
            .Current = 1,
            .Target = 1,
            .Status = if (claimed) .DailyAdventureTaskTaken else .DailyAdventureTaskFinish,
        });
    }

    var taken_points: std.ArrayList(i32) = .empty;
    for (state.claimed_point_ids) |reward_id| {
        if (reward_id > 0) try taken_points.append(arena, reward_id);
    }

    return .{
        .DailyAdventureActivityTasks = tasks,
        .PtRewardTaken = taken_points,
    };
}

pub fn buildWuWuData(
    arena: std.mem.Allocator,
    assets: *const Assets,
    info: ActivityExtraInfo,
    activity_id: i32,
) !pb.WuWuWeekActivity {
    var tasks: std.ArrayList(pb.ConditionTask) = .empty;
    for (assets.tables.wuwu_week_task.items) |row| {
        if (row.ActivityId != activity_id or row.Id <= 0) continue;
        const claimed = ActivityExtraInfo.containsId(info.wuwu_claimed_task_ids, row.Id);
        try tasks.append(arena, .{
            .Id = row.Id,
            .Current = 1,
            .Target = 1,
            .Status = if (claimed) .ConditionTaskTaken else .ConditionTaskFinish,
        });
    }

    var packs: std.ArrayList(pb.WuWuTaskPack) = .empty;
    for (assets.tables.wuwu_task_package.items) |row| {
        if (row.Id <= 0) continue;
        try packs.append(arena, .{
            .WuWuPackageId = row.Id,
            .UnLockTime = 0,
            .HadReward = ActivityExtraInfo.containsId(info.wuwu_claimed_package_ids, row.Id),
        });
    }

    return .{
        .ConditionTasks = tasks,
        .TaskPack = packs,
    };
}

pub fn buildMapExploreData(
    arena: std.mem.Allocator,
    assets: *const Assets,
    info: ActivityExtraInfo,
    activity_id: i32,
) !pb.ActivityMapExploreData {
    var tasks: std.ArrayList(pb.MapEntry(i32, pb.ActivityTaskState)) = .empty;
    for (assets.tables.explore_activity_task.items) |row| {
        if (row.ActivityId != activity_id or row.TaskId <= 0) continue;
        const claimed = ActivityExtraInfo.containsId(info.map_explore_claimed_task_ids, row.TaskId);
        try tasks.append(arena, .{
            .key = row.TaskId,
            .value = if (claimed) .ActivityTaskTaken else .ActivityTaskFinish,
        });
    }
    return .{ .ActivityTasks = tasks };
}

pub fn turntableTaskValues(
    task_description: []const u8,
    task_sort: i32,
    daily_waveplate_spent: i32,
    liveness_score: i32,
) struct { current: i32, target: i32 } {
    const is_login = std.mem.endsWith(u8, task_description, "_1_Desc") or task_sort == 1000;
    const is_waveplate = std.mem.endsWith(u8, task_description, "_2_Desc") or task_sort == 2000;
    const is_liveness = std.mem.endsWith(u8, task_description, "_3_Desc") or task_sort == 3000;
    if (is_login) return .{ .current = 1, .target = 1 };
    if (is_waveplate) return .{
        .current = @min(@max(daily_waveplate_spent, 0), 120),
        .target = 120,
    };
    if (is_liveness) return .{
        .current = @min(@max(liveness_score, 0), 100),
        .target = 100,
    };
    return .{ .current = 0, .target = 0 };
}

/// Doc item 12: the three daily turntable tasks. Sort 1000 is the login task
/// (always ready), 2000 needs 120 waveplates spent today, 3000 needs 100
/// daily-activity points. `mask` is the state's daily_claimed_mask.
pub const TurntableDaily = struct {
    login: bool,
    waveplate: bool,
    liveness: bool,
};

pub fn dailyTaskBitForSort(task_sort: i32) i32 {
    return switch (task_sort) {
        1000 => 0b001,
        2000 => 0b010,
        3000 => 0b100,
        else => 0,
    };
}

pub fn turntableDailyReady(
    daily_waveplate_spent: i32,
    liveness_score: i32,
    mask: i32,
) TurntableDaily {
    return .{
        .login = (mask & 0b001) == 0,
        .waveplate = (mask & 0b010) == 0 and daily_waveplate_spent >= 120,
        .liveness = (mask & 0b100) == 0 and liveness_score >= 100,
    };
}

/// Bit mask of the daily tasks whose condition holds right now.
pub fn turntableDailyMask(
    daily_waveplate_spent: i32,
    liveness_score: i32,
) i32 {
    var mask: i32 = 0b001;
    if (daily_waveplate_spent >= 120) mask |= 0b010;
    if (liveness_score >= 100) mask |= 0b100;
    return mask;
}

/// Drop id of the daily task whose TaskSort matches; this reuses the row's
/// authored TaskReward drop rather than inventing new item lists.
pub fn turntableDailyDropId(
    assets: *const Assets,
    activity_id: i32,
    task_sort: i32,
) ?i32 {
    for (assets.tables.turntable_task.items) |row| {
        if (row.ActivityId != activity_id) continue;
        if (row.TaskSort != task_sort) continue;
        if (row.TaskReward <= 0) return null;
        return row.TaskReward;
    }
    return null;
}

pub fn buildTurntableData(
    arena: std.mem.Allocator,
    assets: *const Assets,
    info: ActivityExtraInfo,
    activity_id: i32,
    daily_waveplate_spent: i32,
    liveness_score: i32,
    today_index: i64,
) !pb.ActivityTurnTableData {
    const turntable_info = assets.tables.turntable_info.getDataById(activity_id) orelse return .{};
    const state = ActivityExtraInfo.turntableState(info, activity_id);
    const claimed_mask: i32 = if (state.daily_claimed_day == today_index) state.daily_claimed_mask else 0;
    var rewards: std.ArrayList(i32) = .empty;
    for (state.claimed_ids) |reward_id| {
        if (reward_id > 0) try rewards.append(arena, reward_id);
    }
    var turntable_tasks: std.ArrayList(pb.ActivityTask) = .empty;
    if (turntable_info.TurntableType == 2) {
        for (assets.tables.turntable_task.items) |row| {
            if (row.ActivityId != activity_id or row.TaskId <= 0) continue;
            const values = turntableTaskValues(
                row.TaskDescription,
                row.TaskSort,
                daily_waveplate_spent,
                liveness_score,
            );
            const daily_bit = dailyTaskBitForSort(row.TaskSort);
            const status: pb.ActivityTaskState = if (daily_bit != 0 and (claimed_mask & daily_bit) != 0)
                .ActivityTaskTaken
            else if (values.target > 0 and values.current >= values.target)
                .ActivityTaskFinish
            else
                .ActivityTaskRunning;
            try turntable_tasks.append(arena, .{
                .Id = row.TaskId,
                .Current = values.current,
                .Target = values.target,
                .Status = status,
                .PreItemMap = try rewardPreviewEntries(arena, assets, row.TaskReward),
            });
        }
    }
    return .{
        .IsAllFinish = state.is_all_finish,
        .GroupId = state.group_id,
        .Rewards = rewards,
        .TurntableTasks = turntable_tasks,
    };
}

pub fn buildSpringSignData(
    arena: std.mem.Allocator,
    assets: *const Assets,
    info: ActivityExtraInfo,
    activity_id: i32,
) !pb.SpringSignData {
    var sign_count: usize = 0;
    for (assets.tables.spring_sign.items) |row| {
        if (row.ActivityId == activity_id and row.Id > 0) sign_count += 1;
    }
    var invited: std.ArrayList(i32) = .empty;
    for (info.spring_sign_invited_ids) |id| {
        if (id <= 0) continue;
        var valid = false;
        for (assets.tables.spring_sign.items) |row| {
            if (row.ActivityId == activity_id and row.Id == id) {
                valid = true;
                break;
            }
        }
        if (valid) try invited.append(arena, id);
    }
    const invited_count: i32 = @intCast(invited.items.len);

    var tasks: std.ArrayList(pb.ActivityTask) = .empty;
    for (assets.tables.spring_reward.items) |row| {
        if (row.ActivityId != activity_id or row.Id <= 0) continue;
        const target: i32 = if (row.TaskThreshold > 0) row.TaskThreshold else 0;
        const finished = invited_count >= target;
        const taken = ActivityExtraInfo.isSpringSignTaskRewarded(info, row.Id);
        const status: pb.ActivityTaskState = if (taken)
            .ActivityTaskTaken
        else if (finished)
            .ActivityTaskFinish
        else
            .ActivityTaskRunning;
        try tasks.append(arena, .{
            .Id = row.Id,
            .Current = if (finished) target else invited_count,
            .Target = target,
            .Status = status,
            .PreItemMap = try rewardPreviewEntries(arena, assets, row.TaskReward),
        });
    }
    return .{
        .SpringSignActivityTasks = tasks,
        .CanInvite = sign_count != 0 and invited.items.len < sign_count,
        .DrawRoles = invited,
        .SkinReward = ActivityExtraInfo.isSpringSignSkinRewarded(info),
    };
}

pub fn buildMatchThreeData(
    arena: std.mem.Allocator,
    assets: *const Assets,
    info: ActivityExtraInfo,
    activity_id: i32,
) !pb.MatchThreeActivityInfo {
    var levels: std.ArrayList(pb.MatchThreeLevelInfo) = .empty;
    for (assets.tables.match_three_level.items) |row| {
        if (row.ActivityId != activity_id or row.Id <= 0) continue;
        const progress = ActivityExtraInfo.matchThreeLevel(info, row.Id);
        var level_info: pb.MatchThreeLevelInfo = .{
            .Id = row.Id,
            .UnlockTime = 0,
            .FirstPass = progress.first_pass,
        };
        if (row.EndLess) {
            const HbyType = @typeInfo(@TypeOf(level_info.Hby)).optional.child;
            const hby: HbyType = .{ .Score = progress.score };
            level_info.Hby = hby;
        }
        try levels.append(arena, level_info);
    }
    return .{ .MatchThreeLevelInfos = levels };
}
