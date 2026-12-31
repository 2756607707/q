const std = @import("std");
const pb = @import("proto").pb;
const Assets = @import("../../data/Assets.zig");
const simple_activity2 = @import("simple_activity2.zig");
const honami_story = @import("honami_story.zig");
const condition_eval = @import("condition_eval.zig");
const activity_reward = @import("activity_reward.zig");
const MechaSyncInfo = @import("../../fs/MechaSyncInfo.zig");
const file_util = @import("../../fs/file_util.zig");
const DungeonInfo = @import("../../fs/DungeonInfo.zig");

const log = std.log.scoped(.activity_new40);

fn conditionMet(ctx: simple_activity2.BuildContext, group_id: i32) bool {
    if (group_id == 0) return true;
    const basic = ctx.basic_comp orelse return false;
    const cc = simple_activity2.buildConditionCtxWithDungeon(
        ctx.assets,
        basic,
        ctx.inventory_comp,
        ctx.quest_comp,
        ctx.side_quest_comp,
        ctx.echo_comp,
        ctx.dungeon_comp,
    );
    return condition_eval.evaluateGroup(cc, group_id);
}

fn bagFromRow(row: Assets.DataTables.HonamiStoryBackPack) pb.HonamiStoryBagInfo {
    var capacity: i32 = 0;
    if (row.Size.len > 0) capacity = row.Size[0];
    return .{
        .BagConfigId = row.Id,
        .Width = row.Wide,
        .BagSize = capacity,
        .HonamiStoryBagItemInfos = .empty,
    };
}

pub fn buildHonamiStory(ctx: simple_activity2.BuildContext) !pb.HonamiStoryActivityInfo {
    return honami_story.buildHonamiStoryWithState(ctx);
}

fn diceCount(arr: []i32, id: i32) ?usize {
    for (arr, 0..) |entry, index| {
        if (entry == id) return index;
    }
    return null;
}

pub fn buildDiceGame(ctx: simple_activity2.BuildContext) !pb.DiceGameActivityData {
    const a = ctx.allocator;
    const assets = ctx.assets;
    var data: pb.DiceGameActivityData = .{ .ActivityId = ctx.activity_id };
    const activity = assets.tables.dice_game_activity.getDataById(ctx.activity_id) orelse return data;

    var min_rank: ?Assets.DataTables.DiceGameRank = null;
    for (assets.tables.dice_game_rank.items) |row| {
        if (row.ActivityId != ctx.activity_id) continue;
        if (min_rank == null or row.RankLevel < min_rank.?.RankLevel) min_rank = row;
    }
    if (min_rank) |row| {
        data.RankInfo = .{ .RankLevel = row.RankLevel };
    }

    var default_preset: ?Assets.DataTables.DiceGamePreset = null;
    for (assets.tables.dice_game_preset.items) |row| {
        if (row.ActivityId == ctx.activity_id and row.Id == activity.DefaultPreset) {
            default_preset = row;
            break;
        }
    }
    if (default_preset) |preset| {
        var loadout: pb.DiceGameLoadout = .{
            .Name = preset.Name,
            .CoreBadgeId = preset.CoreBadgeId,
        };
        try loadout.BadgeIds.appendSlice(a, preset.BadgeIds);
        try loadout.DiceConfIds.appendSlice(a, preset.DiceIds);
        try data.Loadouts.append(a, loadout);
        var seen_dice: std.ArrayList(i32) = .empty;
        for (preset.DiceIds) |dice_id| {
            if (diceCount(seen_dice.items, dice_id) != null) continue;
            try seen_dice.append(a, dice_id);
            var num: i32 = 0;
            for (preset.DiceIds) |other| {
                if (other == dice_id) num += 1;
            }
            try data.DiceList.append(a, .{ .Id = dice_id, .Num = num });
            try data.UnlockDiceConfig.append(a, dice_id);
        }
        for (preset.BadgeIds) |badge_id| {
            try data.BadgeList.append(a, .{ .Id = badge_id });
            try data.UnlockBadgeConfig.append(a, badge_id);
        }
        if (preset.CoreBadgeId > 0) {
            try data.CoreBadges.append(a, .{ .Id = preset.CoreBadgeId, .Level = 1 });
            try data.UnlockCoreBadgeConfig.append(a, preset.CoreBadgeId);
        }
        data.CurLoadoutIndex = 0;
    }

    for (assets.tables.dice_game_dice.items) |row| {
        if (row.ActivityId != ctx.activity_id) continue;
        if (diceCount(data.UnlockDiceConfig.items, row.Id) == null) {
            try data.UnlockDiceConfig.append(a, row.Id);
        }
    }
    for (assets.tables.dice_game_badge.items) |row| {
        if (row.ActivityId != ctx.activity_id) continue;
        if (diceCount(data.UnlockBadgeConfig.items, row.Id) == null) {
            try data.UnlockBadgeConfig.append(a, row.Id);
        }
    }
    for (assets.tables.dice_game_core_badge.items) |row| {
        if (row.ActivityId != ctx.activity_id) continue;
        if (diceCount(data.UnlockCoreBadgeConfig.items, row.Id) == null) {
            try data.UnlockCoreBadgeConfig.append(a, row.Id);
        }
    }
    for (assets.tables.dice_game_weather.items) |row| {
        if (row.ActivityId != ctx.activity_id) continue;
        if (conditionMet(ctx, row.UnlockCondition)) {
            try data.UnlockWeather.append(a, row.Id);
        }
    }

    for (assets.tables.dice_game_npc.items) |npc_row| {
        if (npc_row.ActivityId != ctx.activity_id) continue;
        var entry: pb.DiceGameNpcEntry = .{ .NpcId = npc_row.Id };
        for (assets.tables.dice_game_dungeon_group.items) |group| {
            if (group.ActivityId != ctx.activity_id or group.NpcId != npc_row.Id) continue;
            try entry.DungeonInfo.append(a, .{
                .Id = group.Id,
                .ChallengeType = group.ChallengeType,
                .RankLevel = group.RecommandRank,
                .ChallengeStatus = 0,
                .RewardPool = group.FirstClearDropId,
                .HasCost = group.ChallengeCostItemId != 0,
                .CostCurrency = group.ChallengeCostItemId,
                .Loadout = null,
            });
        }
        try data.NpcList.append(a, entry);
    }
    return data;
}

fn levelCleared(ctx: simple_activity2.BuildContext, inst_id: i32) bool {
    const dungeon = ctx.dungeon_comp orelse return false;
    return DungeonInfo.getCount(dungeon.info.finish_counts, inst_id) > 0;
}

pub fn buildArchipelago(ctx: simple_activity2.BuildContext) !pb.ArchipelagoActivityInfo {
    const a = ctx.allocator;
    const assets = ctx.assets;
    var data: pb.ArchipelagoActivityInfo = .{};
    const config = assets.tables.archipelago_config.getDataById(ctx.activity_id) orelse return data;

    var unlocked_areas: std.ArrayList(i32) = .empty;
    for (assets.tables.archipelago_area.items) |row| {
        if (row.ActivityId != ctx.activity_id) continue;
        if (conditionMet(ctx, row.UnLockCondition)) {
            try unlocked_areas.append(a, row.Id);
        }
    }
    data.UnLockAreas = unlocked_areas;
    for (assets.tables.archipelago_task.items) |row| {
        if (row.ActivityId != ctx.activity_id) continue;
        const unlocked = diceCount(unlocked_areas.items, row.AreaId) != null;
        try data.ActivityTasks.append(a, .{
            .Id = row.TaskId,
            .Current = if (unlocked) 1 else 0,
            .Target = 1,
            .Status = if (unlocked) .ConditionTaskFinish else .ConditionTaskRunning,
        });
    }

    var exp: i32 = 0;
    if (ctx.inventory_comp) |inv| exp = inv.info.normalItemCount(config.ExpItemId);
    var level: i32 = 0;
    while (level < config.MaxLevel) {
        var need: ?i32 = null;
        for (assets.tables.archipelago_level_exp.items) |row| {
            if (row.ActivityId == ctx.activity_id and row.Level == level) {
                need = row.NeedExp;
                break;
            }
        }
        const required = need orelse break;
        if (exp < required) break;
        exp -= required;
        level += 1;
    }
    data.ArchipelagoLevel = level;

    for (assets.tables.archipelago_challenge.items) |row| {
        if (row.ActivityId != ctx.activity_id) continue;
        var found = false;
        for (data.SoarLevels.items) |entry| {
            if (entry.MotorcyclePlayId == row.LevelPlayId) {
                found = true;
                break;
            }
        }
        if (found) continue;
        try data.SoarLevels.append(a, .{
            .MotorcyclePlayId = row.LevelPlayId,
            .HistorySoarScore = 0,
            .ReceiveIds = .empty,
        });
    }
    return data;
}

fn loadMechaSyncInfo(arena: std.mem.Allocator, fs: *@import("common").FileSystem, player_id: i32) MechaSyncInfo {
    return file_util.loadZon(
        MechaSyncInfo,
        arena,
        arena,
        fs,
        "player/{}/{s}",
        .{ player_id, MechaSyncInfo.data_path },
    ) catch null orelse MechaSyncInfo{};
}

fn saveMechaSyncInfo(info: *const MechaSyncInfo, arena: std.mem.Allocator, fs: *@import("common").FileSystem, player_id: i32) !void {
    const path = try std.fmt.allocPrint(arena, "player/{}/{s}", .{ player_id, MechaSyncInfo.data_path });
    const serialized = try file_util.serializeZon(arena, info.*);
    try fs.writeFile(path, serialized);
}

fn jsonInt(params: std.json.Value, key: []const u8) ?i32 {
    if (params != .object) return null;
    const value = params.object.get(key) orelse return null;
    return switch (value) {
        .string => |text| std.fmt.parseInt(i32, text, 10) catch null,
        .integer => |number| std.math.cast(i32, number),
        .float => |number| blk: {
            if (!std.math.isFinite(number)) break :blk null;
            if (number < @as(f64, @floatFromInt(std.math.minInt(i32))) or number > @as(f64, @floatFromInt(std.math.maxInt(i32)))) break :blk null;
            break :blk @as(i32, @intFromFloat(number));
        },
        .number_string => |text| std.fmt.parseInt(i32, text, 10) catch null,
        else => null,
    };
}

const MechaTaskSpec = struct {
    condition: Assets.DataTables.Condition,
    is_total: bool,
};

fn findMechaTaskSpec(
    assets: *const Assets,
    task: Assets.DataTables.MechaSyncTask,
) !?MechaTaskSpec {
    // Task ids 1..22 line up with the contiguous MechaSync condition series
    // 14001100..14001121 (14 per-level best-score rows, then 8 total-score rows).
    var ordinal: i32 = 0;
    for (assets.tables.mecha_sync_task.items) |row| {
        if (row.ActivityId != task.ActivityId) continue;
        if (row.Id < task.Id) ordinal += 1;
    }
    const condition_id = 14001100 + ordinal;
    const condition = assets.tables.condition.getDataById(condition_id) orelse return null;
    if (std.mem.eql(u8, condition.Type, "MechaSyncBestScore")) {
        return .{ .condition = condition, .is_total = false };
    }
    if (std.mem.eql(u8, condition.Type, "MechaSyncTotalScore")) {
        return .{ .condition = condition, .is_total = true };
    }
    return null;
}

fn mechaMetric(
    assets: *const Assets,
    info: *const MechaSyncInfo,
    activity_id: i32,
    spec: MechaTaskSpec,
) i32 {
    if (spec.is_total) {
        if (jsonInt(spec.condition.LimitParams, "ActivityId")) |condition_activity| {
            if (condition_activity != 0 and condition_activity != activity_id) return 0;
        }
        var total: i64 = 0;
        for (assets.tables.mecha_sync_levels.items) |level| {
            if (level.ActivityId != activity_id) continue;
            total += info.bestScore(level.Id);
        }
        return @intCast(@min(total, std.math.maxInt(i32)));
    }

    const level_id = jsonInt(spec.condition.LimitParams, "Id") orelse return 0;
    const level = assets.tables.mecha_sync_levels.getDataById(level_id) orelse return 0;
    if (level.ActivityId != activity_id) return 0;
    return info.bestScore(level_id);
}

fn levelClearedForCtx(ctx: simple_activity2.Ctx, inst_id: i32) bool {
    const dungeon = ctx.dungeon_comp orelse return false;
    return DungeonInfo.getCount(dungeon.info.finish_counts, inst_id) > 0;
}

pub fn recordMechaSyncScore(
    ctx: simple_activity2.Ctx,
    activity_id: i32,
    level_id: i32,
    score: i32,
    role_ids: []const i32,
    skill_branch_ids: []const i32,
) !pb.ErrorCode {
    if (score < 0) return .RequestParamError;
    if (ctx.assets.tables.mecha_syn_activity.getDataById(activity_id) == null) return .MechaSyncActivityIdMismatch;
    const row = ctx.assets.tables.mecha_sync_levels.getDataById(level_id) orelse return .MechaSyncLevelNotOpen;
    if (row.ActivityId != activity_id) return .MechaSyncLevelNotOpen;

    var info = loadMechaSyncInfo(ctx.alloc.arena, ctx.fs, ctx.player_id);
    if (row.PreLevelId != 0) {
        const pre = ctx.assets.tables.mecha_sync_levels.getDataById(row.PreLevelId) orelse return .MechaSyncPreLevelNotPassed;
        if (pre.ActivityId != activity_id) return .MechaSyncPreLevelNotPassed;
        const pre_cleared = levelClearedForCtx(ctx, pre.InstId) or
            (pre.TargetScore > 0 and MechaSyncInfo.bestScore(&info, pre.Id) >= pre.TargetScore);
        if (!pre_cleared) return .MechaSyncPreLevelNotPassed;
    }

    const now = std.Io.Clock.real.now(ctx.io).toSeconds();
    try MechaSyncInfo.recordScore(&info, ctx.alloc.arena, level_id, score, role_ids, skill_branch_ids, now);
    try saveMechaSyncInfo(&info, ctx.alloc.arena, ctx.fs, ctx.player_id);
    return .Success;
}

pub fn claimMechaSyncTaskReward(
    ctx: simple_activity2.Ctx,
    activity_id: i32,
    task_id: i32,
) !pb.ErrorCode {
    if (ctx.assets.tables.mecha_syn_activity.getDataById(activity_id) == null) return .MechaSyncActivityIdMismatch;

    const task = ctx.assets.tables.mecha_sync_task.getDataById(task_id) orelse return .MechaSyncTaskConfigNotFound;
    if (task.ActivityId != activity_id) return .MechaSyncTaskConfigNotFound;

    var info = loadMechaSyncInfo(ctx.alloc.arena, ctx.fs, ctx.player_id);
    const spec = (try findMechaTaskSpec(ctx.assets, task)) orelse return .MechaSyncTaskConfigNotFound;
    if (MechaSyncInfo.isTaskClaimed(&info, task_id)) return .MechaSyncTaskAlreadyRewarded;
    const target = @max(spec.condition.NeedNum, 1);
    if (mechaMetric(ctx.assets, &info, activity_id, spec) < target) return .MechaSyncTaskNotFinished;

    try MechaSyncInfo.markTaskClaimed(&info, ctx.alloc.arena, task_id);
    const save: @import("common").FileSystem.Save = .{
        .path = try std.fmt.allocPrint(ctx.alloc.arena, "player/{d}/{s}", .{ ctx.player_id, MechaSyncInfo.data_path }),
        .content = try file_util.serializeZon(ctx.alloc.arena, info),
    };
    _ = activity_reward.grantDropWithSaves(ctx.reward(), task.DropId, &.{save}) catch |err| {
        std.log.scoped(.activity_new40).err("failed to commit mecha_sync_task {d}: {t}", .{ task_id, err });
        return .InternalError;
    };
    return .Success;
}

pub fn buildMechaSync(ctx: simple_activity2.BuildContext) !pb.MechaSyncActivityInfo {
    const a = ctx.allocator;
    const assets = ctx.assets;
    const info = loadMechaSyncInfo(a, ctx.fs, ctx.player_id);
    var data: pb.MechaSyncActivityInfo = .{};

    for (assets.tables.mecha_sync_task.items) |row| {
        if (row.ActivityId != ctx.activity_id) continue;
        const spec = try findMechaTaskSpec(assets, row);
        var current: i32 = 0;
        var target: i32 = 1;
        var status: pb.ConditionTaskState = .ConditionTaskRunning;
        if (spec) |task_spec| {
            target = @max(task_spec.condition.NeedNum, 1);
            current = @min(mechaMetric(assets, &info, ctx.activity_id, task_spec), target);
            status = if (MechaSyncInfo.isTaskClaimed(&info, row.Id))
                .ConditionTaskTaken
            else if (current >= target)
                .ConditionTaskFinish
            else
                .ConditionTaskRunning;
        }
        try data.ConditionTasks.append(a, .{
            .Id = row.Id,
            .Current = current,
            .Target = target,
            .Status = status,
        });
    }

    for (assets.tables.mecha_sync_levels.items) |row| {
        if (row.ActivityId != ctx.activity_id) continue;
        const entry = MechaSyncInfo.findLevelConst(&info, row.Id);
        const best_score = if (entry) |e| @max(e.BestScore, 0) else 0;
        const cleared = levelCleared(ctx, row.InstId) or
            (row.TargetScore > 0 and best_score >= row.TargetScore);
        var pre_cleared = row.PreLevelId == 0;
        if (!pre_cleared) {
            for (assets.tables.mecha_sync_levels.items) |pre| {
                if (pre.ActivityId != ctx.activity_id or pre.Id != row.PreLevelId) continue;
                const pre_best = MechaSyncInfo.bestScore(&info, pre.Id);
                pre_cleared = levelCleared(ctx, pre.InstId) or
                    (pre.TargetScore > 0 and pre_best >= pre.TargetScore);
                break;
            }
        }
        const state: i32 = if (cleared) 2 else if (pre_cleared) 1 else 0;

        var roles: std.ArrayList(i32) = .empty;
        var skill_branches: std.ArrayList(i32) = .empty;
        if (entry) |e| {
            try roles.appendSlice(a, e.RoleIds);
            try skill_branches.appendSlice(a, e.SkillBranchIds);
        }
        try data.LevelInfos.append(a, .{
            .LevelId = row.Id,
            .UnlockTime = if (entry) |e| e.UnlockTime else 0,
            .State = state,
            .BestScore = best_score,
            .LastRoleIds = roles,
            .LastSkillBranchId = skill_branches,
        });
    }
    return data;
}

pub fn buildGeograph(ctx: simple_activity2.BuildContext) !pb.GeographActivityInfo {
    const a = ctx.allocator;
    const assets = ctx.assets;
    var data: pb.GeographActivityInfo = .{};
    for (assets.tables.geograph_level.items) |row| {
        if (row.ActivityId != ctx.activity_id) continue;
        var unlocked_hints: i32 = 0;
        for (row.HintUnlockGuessCounts) |threshold| {
            if (threshold <= 0) unlocked_hints += 1;
        }
        try data.LevelInfos.append(a, .{
            .Id = row.Id,
            .UnlockTime = 0,
            .GuessCount = 0,
            .BestScore = 0,
            .UsedHintBits = 0,
            .PhotoCompleted = false,
            .Rewarded = false,
            .RecentGuesses = .empty,
            .UnlockedHintCount = unlocked_hints,
            .Answer = null,
            .MapLocation = .{ .MapId = row.MapId, .MultiMapFloorId = 0 },
            .PhotoTime = 0,
            .UsedHints = .empty,
        });
    }
    return data;
}

pub fn buildInfrThemeV2(ctx: simple_activity2.BuildContext) !pb.InfrThemeActivityPb {
    const a = ctx.allocator;
    const assets = ctx.assets;
    var tasks: std.ArrayList(pb.ActivityTask) = .empty;
    for (assets.tables.infr_v2_reward.items) |row| {
        if (row.ActivityId != ctx.activity_id) continue;
        const done = conditionMet(ctx, row.ConditionGroup);
        try tasks.append(a, .{
            .Id = row.Id,
            .Current = if (done) 1 else 0,
            .Target = 1,
            .Status = if (done) .ActivityTaskFinish else .ActivityTaskRunning,
        });
    }
    return .{ .ActivityTaskData = .{ .ActivityTasks = tasks } };
}

pub fn buildMainlineReward(ctx: simple_activity2.BuildContext) !pb.MainlineRewardActivityInfo {
    const a = ctx.allocator;
    const assets = ctx.assets;
    var data: pb.MainlineRewardActivityInfo = .{};
    const config = assets.tables.mainline_reward_activity.getDataById(ctx.activity_id) orelse return data;
    for (config.RewardList) |reward_id| {
        const reward = assets.tables.mainline_reward_activity_reward.getDataById(reward_id);
        const done = if (reward) |row| conditionMet(ctx, row.ConditionGroup) else false;
        try data.ConditionTasks.append(a, .{
            .Id = reward_id,
            .Current = if (done) 1 else 0,
            .Target = 1,
            .Status = if (done) .ConditionTaskFinish else .ConditionTaskRunning,
        });
    }
    return data;
}
