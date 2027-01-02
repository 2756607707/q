const std = @import("std");
const pb = @import("proto").pb;
const Assets = @import("../../data/Assets.zig");
const ActivityProgressInfo = @import("../../fs/ActivityProgressInfo.zig");
const activity_progress = @import("activity_progress.zig");
const activity_reward = @import("activity_reward.zig");
const simple_activity2 = @import("simple_activity2.zig");

const log = std.log.scoped(.activity_mid_m3);

const DataField = @FieldType(pb.ActivityData, "Data");

// ===== ActivityProgressInfo group ids (batch M3: 2300-2399) =====
// Harvest (2300-2309)
pub const grp_harvest_point_claimed: i32 = 2300; // key = ScoreReward.Id
pub const grp_harvest_level_claimed: i32 = 2301; // key = KillMonstersScores.InstanceID
pub const grp_harvest_level_points: i32 = 2302; // key = InstanceID -> points
pub const grp_harvest_diff: i32 = 2303; // key = InstanceID (0 = activity default) -> diff id
// FarmGold (2310-2319)
pub const grp_farmgold_point_claimed: i32 = 2310; // key = FarmGoldScore.Id
pub const grp_farmgold_level_claimed: i32 = 2311; // key = InstId
pub const grp_farmgold_points: i32 = 2312; // key = InstId -> points
pub const grp_farmgold_diff: i32 = 2313; // key = InstId -> diff id
// DropCatch (2320-2329)
pub const grp_dropcatch_score: i32 = 2320; // key = DropCatchGameplay.Id -> best score
pub const grp_dropcatch_reward_state: i32 = 2321; // key = DropCatchReward.Id -> 2 claimed
// Tetris (2330-2339)
pub const grp_tetris_unlock_time: i32 = 2330; // key = Tetris.Id -> seconds
pub const grp_tetris_diff: i32 = 2331; // key = Tetris.Id -> difficulty index
pub const grp_tetris_results: i32 = 2332; // key = level_id * 100 + result_key -> best value
pub const grp_tetris_state: i32 = 2333; // key = Tetris.Id -> 1 unlocked / 2 finished
pub const grp_tetris_endless_best: i32 = 2334; // key = world_owner -> best endless score
// BossPiling (2340-2349)
pub const grp_boss_task_claimed: i32 = 2340; // key = BossPilingTask.Id
pub const grp_boss_level_hp: i32 = 2341; // key = BossPilingLevels.Id -> boss hp num
pub const grp_boss_select_roles: i32 = 2342; // key = level_id * 100 + index -> role id
pub const grp_boss_skill_branches: i32 = 2343; // key = level_id * 100 + index -> skill branch id
// MotorParkour (2350-2359)
pub const grp_parkour_reward_claimed: i32 = 2350; // key = MotorParkourReward.Id
pub const grp_parkour_best_time: i32 = 2351; // key = MotorParkour.Id -> best pass time
pub const grp_parkour_unlock: i32 = 2352; // key = MotorParkour.Id -> unlock time (seconds)
// OnlineMotor (2360-2369)
pub const grp_online_level_task_claimed: i32 = 2360; // key = OnlineMotorLevelTask.Id
pub const grp_online_global_task_claimed: i32 = 2361; // key = OnlineMotorGlobalTask.Id
pub const grp_online_ranking: i32 = 2362; // key = OnlineMotorLevel.Id -> ranking
pub const grp_online_time_cost: i32 = 2363; // key = OnlineMotorLevel.Id -> time cost

fn optionalChild(comptime T: type) type {
    return switch (@typeInfo(T)) {
        .optional => |opt| opt.child,
        else => T,
    };
}

const tetris_diff_wrap_type = optionalChild(@FieldType(pb.TetrisLevelInfo, "vdC"));
const tetris_state_wrap_type = optionalChild(@FieldType(pb.TetrisLevelInfo, "ehC"));
const tetris_time_wrap_type = optionalChild(@FieldType(pb.TetrisLevelInfo, "thC"));

pub fn clampI32(value: i64) i32 {
    if (value <= 0) return 0;
    if (value > std.math.maxInt(i32)) return std.math.maxInt(i32);
    return @intCast(value);
}

fn containsI32(items: []const i32, needle: i32) bool {
    for (items) |item| {
        if (item == needle) return true;
    }
    return false;
}

fn activityTypeMatches(assets: *const Assets, activity_id: i32, expected: pb.ActivityType) bool {
    if (activity_id <= 0) return false;
    const cfg = assets.tables.activity.getDataById(activity_id) orelse return false;
    return cfg.Type == @intFromEnum(expected);
}

fn findActivityIdByType(assets: *const Assets, expected: pb.ActivityType) i32 {
    const type_int = @intFromEnum(expected);
    for (assets.tables.activity.items) |cfg| {
        if (cfg.Type != type_int or cfg.HideActivity) continue;
        return cfg.Id;
    }
    for (assets.tables.activity.items) |cfg| {
        if (cfg.Type == type_int) return cfg.Id;
    }
    return 0;
}

fn rewardPreviewMap(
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
        const count = entry.value_ptr.*;
        if (item_id <= 0 or count <= 0) continue;
        try entries.append(arena, .{ .key = item_id, .value = count });
    }
    return entries;
}

pub fn build(
    ctx: simple_activity2.BuildContext,
    activity_type: pb.ActivityType,
) !?DataField {
    var data: DataField = null;
    switch (activity_type) {
        .Harvest => data = .{ .HarvestActivity = try buildHarvest(ctx) },
        .FarmGold => data = .{ .FarmGoldData = try buildFarmGold(ctx) },
        .DropCatchActivity => data = .{ .DropCatchActivityInfo = try buildDropCatch(ctx) },
        .TetrisActivity => data = .{ .TetrisActivityInfo = try buildTetris(ctx) },
        .BossPiling => data = .{ .BossPilingActivityInfo = try buildBossPiling(ctx) },
        .MotorParkourActivity => data = .{ .MotorParkourActivityInfo = try buildMotorParkour(ctx) },
        .MotorParkour => data = .{ .OnlineMotorActivityData = try buildOnlineMotor(ctx) },
        else => {},
    }
    return data;
}

// =====================================================================
// 2.5 Harvest / Mowing (ActivityType 9)
// =====================================================================

fn harvestScoreBucket(reward_id: i32) i32 {
    if (reward_id <= 0) return 0;
    return @divTrunc(reward_id, 1000);
}

// KillMonstersScores has no ActivityId column. The two Harvest activities use
// disjoint DropPackage id ranges (5033xxx vs 5050xxx), so match the level
// reward bucket against the activity's ScoreReward reward bucket.
fn harvestLevelBelongsTo(assets: *const Assets, activity_id: i32, level_reward: i32) bool {
    const bucket = harvestScoreBucket(level_reward);
    var has_activity_score = false;
    for (assets.tables.score_reward.items) |sr| {
        if (sr.ActivityId != activity_id) continue;
        has_activity_score = true;
        if (harvestScoreBucket(sr.Reward) == bucket) return true;
    }
    if (has_activity_score) return false;
    const harvest_type = @intFromEnum(pb.ActivityType.Harvest);
    var harvest_count: usize = 0;
    var only_id: i32 = 0;
    for (assets.tables.activity.items) |cfg| {
        if (cfg.Type != harvest_type) continue;
        harvest_count += 1;
        if (only_id == 0) only_id = cfg.Id;
    }
    if (harvest_count == 1 and (activity_id == 0 or activity_id == only_id)) return true;
    return false;
}

fn harvestBaselinePoints(assets: *const Assets, activity_id: i32) i32 {
    var max_threshold: i32 = 0;
    for (assets.tables.score_reward.items) |sr| {
        if (sr.ActivityId != activity_id) continue;
        if (sr.Score > max_threshold) max_threshold = sr.Score;
    }
    var level_count: i32 = 0;
    for (assets.tables.kill_monsters_scores.items) |row| {
        if (!harvestLevelBelongsTo(assets, activity_id, row.Reward)) continue;
        level_count += 1;
    }
    if (level_count <= 0) return 0;
    return @divTrunc(max_threshold + level_count - 1, level_count);
}

fn harvestEffectivePoints(
    assets: *const Assets,
    info: ActivityProgressInfo,
    activity_id: i32,
    row: Assets.DataTables.KillMonstersScores,
) i32 {
    const stored = simple_activity2.getValue(info, activity_id, grp_harvest_level_points, row.InstanceID);
    if (stored > 0) return clampI32(stored);
    return @max(row.ScoreMin, harvestBaselinePoints(assets, activity_id));
}

fn harvestTotalPoints(assets: *const Assets, info: ActivityProgressInfo, activity_id: i32) i32 {
    var total: i32 = 0;
    for (assets.tables.kill_monsters_scores.items) |row| {
        if (!harvestLevelBelongsTo(assets, activity_id, row.Reward)) continue;
        total +|= harvestEffectivePoints(assets, info, activity_id, row);
    }
    return total;
}

fn harvestEffectiveDiff(
    info: ActivityProgressInfo,
    activity_id: i32,
    row: Assets.DataTables.KillMonstersScores,
) i32 {
    var diff = clampI32(simple_activity2.getValue(info, activity_id, grp_harvest_diff, row.InstanceID));
    if (diff <= 0) diff = clampI32(simple_activity2.getValue(info, activity_id, grp_harvest_diff, 0));
    if (diff <= 0) {
        if (row.DifficultyOptions.len > 0) diff = row.DifficultyOptions[0] else diff = 1;
    }
    return diff;
}

fn findKmsByInstanceId(assets: *const Assets, inst_id: i32) ?Assets.DataTables.KillMonstersScores {
    if (inst_id <= 0) return null;
    for (assets.tables.kill_monsters_scores.items) |row| {
        if (row.InstanceID == inst_id) return row;
    }
    return null;
}

fn inferHarvestActivityId(assets: *const Assets, level_reward: i32) i32 {
    const bucket = harvestScoreBucket(level_reward);
    for (assets.tables.score_reward.items) |sr| {
        if (harvestScoreBucket(sr.Reward) == bucket) return sr.ActivityId;
    }
    return 0;
}

fn harvestLevelNotifyEntry(
    assets: *const Assets,
    info: ActivityProgressInfo,
    activity_id: i32,
    row: Assets.DataTables.KillMonstersScores,
) pb.ActPb_mks {
    const claimed = simple_activity2.isClaimed(info, activity_id, grp_harvest_level_claimed, row.InstanceID);
    const points = harvestEffectivePoints(assets, info, activity_id, row);
    const diff = harvestEffectiveDiff(info, activity_id, row);
    const state: pb.SignState = if (claimed)
        .IsReceive
    else if (points >= row.ScoreMin)
        .Unlock
    else
        .Lock;
    return .{
        .F1 = row.InstanceID,
        .F2 = 0,
        .F3 = true,
        .F4 = points,
        .F5 = diff,
        .F6 = @intFromEnum(state),
    };
}

pub fn buildHarvest(ctx: simple_activity2.BuildContext) !pb.HarvestActivity {
    const assets = ctx.assets;
    const info = simple_activity2.loadInfo(ctx.fs, ctx.allocator, ctx.player_id);
    var data: pb.HarvestActivity = .{};
    const total_points = harvestTotalPoints(assets, info, ctx.activity_id);

    for (assets.tables.score_reward.items) |row| {
        if (row.ActivityId != ctx.activity_id) continue;
        const claimed = simple_activity2.isClaimed(info, ctx.activity_id, grp_harvest_point_claimed, row.Id);
        const state: pb.SignState = if (claimed)
            .IsReceive
        else if (total_points >= row.Score)
            .Unlock
        else
            .Lock;
        try data.HarvestPointRewards.append(ctx.allocator, .{ .Id = row.Id, .State = state });
    }

    for (assets.tables.kill_monsters_scores.items) |row| {
        if (!harvestLevelBelongsTo(assets, ctx.activity_id, row.Reward)) continue;
        const claimed = simple_activity2.isClaimed(info, ctx.activity_id, grp_harvest_level_claimed, row.InstanceID);
        const points = harvestEffectivePoints(assets, info, ctx.activity_id, row);
        const diff = harvestEffectiveDiff(info, ctx.activity_id, row);
        const state: pb.SignState = if (claimed)
            .IsReceive
        else if (points >= row.ScoreMin)
            .Unlock
        else
            .Lock;
        try data.HarvestLevelRewards.append(ctx.allocator, .{
            .Id = row.InstanceID,
            .StartTime = 0,
            .IsOpen = true,
            .Points = points,
            .Diff = diff,
            .State = state,
        });
    }
    return data;
}

pub const RewardClaimResult = struct {
    code: pb.ErrorCode,
    reward_map: std.ArrayList(pb.MapEntry(i32, i32)) = .empty,
};

pub fn claimHarvestPoint(
    ctx: simple_activity2.Ctx,
    activity_id_arg: i32,
    score_reward_id: i32,
) !RewardClaimResult {
    var out: RewardClaimResult = .{ .code = .Success };
    const assets = ctx.assets;
    const row = assets.tables.score_reward.getDataById(score_reward_id) orelse {
        out.code = .HarvestActivityPointNotConfig;
        return out;
    };
    var activity_id = activity_id_arg;
    if (activity_id <= 0) activity_id = row.ActivityId;
    if (row.ActivityId != activity_id) {
        out.code = .HarvestActivityPointNotConfig;
        return out;
    }
    if (!activityTypeMatches(assets, activity_id, .Harvest)) {
        out.code = .HarvestActivityNotOpen;
        return out;
    }
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    if (simple_activity2.isClaimed(info, activity_id, grp_harvest_point_claimed, row.Id)) {
        out.code = .HarvestActivityPointReceived;
        return out;
    }
    if (harvestTotalPoints(assets, info, activity_id) < row.Score) {
        out.code = .HarvestActivityPointNotEnough;
        return out;
    }
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_harvest_point_claimed, row.Id, 1);
    const save = activity_progress.prepareSave(ctx.alloc.arena, ctx.player_id, info) catch {
        out.code = .InternalError;
        return out;
    };
    _ = activity_reward.grantDropWithSaves(ctx.reward(), if (row.Reward > 0) row.Reward else 0, &.{save}) catch |err| {
        log.err("failed to grant harvest point reward {d}: {t}", .{ row.Id, err });
        out.code = .InternalError;
        return out;
    };
    out.reward_map = try rewardPreviewMap(ctx.alloc.arena, assets, row.Reward);

    var updates: std.ArrayList(pb.ActPb_eMs) = .empty;
    try updates.append(ctx.alloc.arena, .{
        .F1 = row.Id,
        .F2 = @intFromEnum(pb.SignState.IsReceive),
    });
    ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.Act23843Notify{ .F2 = updates, .F3 = activity_id }) catch |err| {
        log.warn("failed to push harvest point notify {d}: {t}", .{ row.Id, err });
    };
    return out;
}

pub fn claimHarvestLevel(
    ctx: simple_activity2.Ctx,
    activity_id_arg: i32,
    inst_id: i32,
) !RewardClaimResult {
    var out: RewardClaimResult = .{ .code = .Success };
    const assets = ctx.assets;
    const row = findKmsByInstanceId(assets, inst_id) orelse {
        out.code = .HarvestActivityLevelNotConfig;
        return out;
    };
    var activity_id = activity_id_arg;
    if (activity_id <= 0) activity_id = inferHarvestActivityId(assets, row.Reward);
    if (activity_id <= 0 or !harvestLevelBelongsTo(assets, activity_id, row.Reward)) {
        out.code = .HarvestActivityLevelNotConfig;
        return out;
    }
    if (!activityTypeMatches(assets, activity_id, .Harvest)) {
        out.code = .HarvestActivityNotOpen;
        return out;
    }
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    if (simple_activity2.isClaimed(info, activity_id, grp_harvest_level_claimed, row.InstanceID)) {
        out.code = .HarvestActivityLevelReceived;
        return out;
    }
    if (harvestEffectivePoints(assets, info, activity_id, row) < row.ScoreMin) {
        out.code = .HarvestActivityLevelNotEnough;
        return out;
    }
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_harvest_level_claimed, row.InstanceID, 1);
    const save = activity_progress.prepareSave(ctx.alloc.arena, ctx.player_id, info) catch {
        out.code = .InternalError;
        return out;
    };
    _ = activity_reward.grantDropWithSaves(ctx.reward(), if (row.Reward > 0) row.Reward else 0, &.{save}) catch |err| {
        log.err("failed to grant harvest level reward {d}: {t}", .{ row.InstanceID, err });
        out.code = .InternalError;
        return out;
    };
    out.reward_map = try rewardPreviewMap(ctx.alloc.arena, assets, row.Reward);

    var updates: std.ArrayList(pb.ActPb_mks) = .empty;
    try updates.append(ctx.alloc.arena, harvestLevelNotifyEntry(assets, info, activity_id, row));
    ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.Act22145Notify{ .F9 = updates, .F15 = activity_id }) catch |err| {
        log.warn("failed to push harvest level notify {d}: {t}", .{ row.InstanceID, err });
    };
    return out;
}

pub fn setHarvestDifficulty(
    ctx: simple_activity2.Ctx,
    activity_id: i32,
    inst_id: i32,
    diff: i32,
) !pb.ErrorCode {
    const assets = ctx.assets;
    if (!activityTypeMatches(assets, activity_id, .Harvest)) return .HarvestActivityNotOpen;
    if (diff <= 0 or assets.tables.take_weeds_difficulty.getDataById(diff) == null) {
        return .HarvestDiffConfigNotFind;
    }
    if (inst_id > 0) {
        const row = findKmsByInstanceId(assets, inst_id) orelse return .HarvestInstIdInValid;
        if (!harvestLevelBelongsTo(assets, activity_id, row.Reward)) return .HarvestActivityLevelNotConfig;
        if (row.DifficultyOptions.len > 0 and !containsI32(row.DifficultyOptions, diff)) {
            return .HarvestActivityLevelDiffNotConfig;
        }
        var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_harvest_diff, inst_id, diff);
        if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .InternalError;
        var updates: std.ArrayList(pb.ActPb_mks) = .empty;
        try updates.append(ctx.alloc.arena, harvestLevelNotifyEntry(assets, info, activity_id, row));
        ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.Act22145Notify{ .F9 = updates, .F15 = activity_id }) catch |err| {
            log.warn("failed to push harvest difficulty notify {d}: {t}", .{ inst_id, err });
        };
        return .Success;
    }

    // Activity-wide default difficulty (client sends instId = 0 when there is no selected level).
    var any_options = false;
    var allowed = false;
    for (assets.tables.kill_monsters_scores.items) |row| {
        if (!harvestLevelBelongsTo(assets, activity_id, row.Reward)) continue;
        if (row.DifficultyOptions.len == 0) continue;
        any_options = true;
        if (containsI32(row.DifficultyOptions, diff)) {
            allowed = true;
            break;
        }
    }
    if (any_options and !allowed) return .HarvestActivityLevelDiffNotConfig;
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_harvest_diff, 0, diff);
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .InternalError;
    var updates: std.ArrayList(pb.ActPb_mks) = .empty;
    for (assets.tables.kill_monsters_scores.items) |row| {
        if (!harvestLevelBelongsTo(assets, activity_id, row.Reward)) continue;
        try updates.append(ctx.alloc.arena, harvestLevelNotifyEntry(assets, info, activity_id, row));
    }
    if (updates.items.len != 0) {
        ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.Act22145Notify{ .F9 = updates, .F15 = activity_id }) catch |err| {
            log.warn("failed to push harvest difficulty notify: {t}", .{err});
        };
    }
    return .Success;
}

pub fn exitHarvestDungeon(ctx: simple_activity2.Ctx) pb.ErrorCode {
    _ = ctx;
    return .Success;
}

// =====================================================================
// 2.6 FarmGold (ActivityType 33)
// =====================================================================

fn farmgoldLevelCount(assets: *const Assets, activity_id: i32) i32 {
    var count: i32 = 0;
    for (assets.tables.farm_gold_activity.items) |row| {
        if (row.ActivityId != activity_id or row.InstId <= 0) continue;
        count += 1;
    }
    return count;
}

fn farmgoldMaxScore(assets: *const Assets, activity_id: i32) i32 {
    var max_score: i32 = 0;
    for (assets.tables.farm_gold_score.items) |row| {
        if (row.ActivityId != activity_id) continue;
        if (row.Score > max_score) max_score = row.Score;
    }
    return max_score;
}

// Without a battle-settlement hook the client computes claimable rewards from
// Points >= PassScore / total >= Score. Report a full-clear baseline when no
// state has been stored yet so the activity is fully usable on a private server.
fn farmgoldBaselinePoints(
    assets: *const Assets,
    activity_id: i32,
    row: Assets.DataTables.FarmGoldActivity,
) i32 {
    const max_score = farmgoldMaxScore(assets, activity_id);
    const count = farmgoldLevelCount(assets, activity_id);
    const per_level = if (count > 0) @divTrunc(max_score + count - 1, count) else 0;
    return @max(row.PassScore, per_level);
}

fn farmgoldEffectivePoints(
    assets: *const Assets,
    info: ActivityProgressInfo,
    activity_id: i32,
    row: Assets.DataTables.FarmGoldActivity,
) i32 {
    const stored = simple_activity2.getValue(info, activity_id, grp_farmgold_points, row.InstId);
    if (stored > 0) return clampI32(stored);
    return farmgoldBaselinePoints(assets, activity_id, row);
}

fn farmgoldTotalPoints(assets: *const Assets, info: ActivityProgressInfo, activity_id: i32) i32 {
    var total: i32 = 0;
    for (assets.tables.farm_gold_activity.items) |row| {
        if (row.ActivityId != activity_id) continue;
        total +|= farmgoldEffectivePoints(assets, info, activity_id, row);
    }
    return total;
}

fn farmgoldEffectiveDiff(
    info: ActivityProgressInfo,
    activity_id: i32,
    row: Assets.DataTables.FarmGoldActivity,
) i32 {
    var diff = clampI32(simple_activity2.getValue(info, activity_id, grp_farmgold_diff, row.InstId));
    if (diff <= 0) {
        if (row.DifficultyOptions.len > 0) diff = row.DifficultyOptions[0] else diff = 1;
    }
    return diff;
}

fn findFarmGoldRowByInst(
    assets: *const Assets,
    activity_id: i32,
    inst_id: i32,
) ?Assets.DataTables.FarmGoldActivity {
    if (inst_id <= 0) return null;
    for (assets.tables.farm_gold_activity.items) |row| {
        if (row.ActivityId == activity_id and row.InstId == inst_id) return row;
    }
    return null;
}

fn farmgoldLevelNotifyEntry(
    assets: *const Assets,
    info: ActivityProgressInfo,
    activity_id: i32,
    row: Assets.DataTables.FarmGoldActivity,
) pb.ActPb_ww_ {
    return .{
        .F1 = row.InstId,
        .F2 = 0,
        .F3 = true,
        .F4 = farmgoldEffectivePoints(assets, info, activity_id, row),
        .F5 = simple_activity2.isClaimed(info, activity_id, grp_farmgold_level_claimed, row.InstId),
        .F6 = farmgoldEffectiveDiff(info, activity_id, row),
    };
}

fn pushFarmGoldLevelNotify(
    ctx: simple_activity2.Ctx,
    activity_id: i32,
    row: Assets.DataTables.FarmGoldActivity,
    info: ActivityProgressInfo,
) void {
    const entry = farmgoldLevelNotifyEntry(ctx.assets, info, activity_id, row);
    ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.Act24429Notify{ .F1 = entry, .F4 = activity_id }) catch |err| {
        log.warn("failed to push farmgold level notify {d}: {t}", .{ row.InstId, err });
    };
}

pub fn buildFarmGold(ctx: simple_activity2.BuildContext) !pb.FarmGoldData {
    const assets = ctx.assets;
    const info = simple_activity2.loadInfo(ctx.fs, ctx.allocator, ctx.player_id);
    var data: pb.FarmGoldData = .{};

    for (assets.tables.farm_gold_score.items) |row| {
        if (row.ActivityId != ctx.activity_id) continue;
        if (simple_activity2.isClaimed(info, ctx.activity_id, grp_farmgold_point_claimed, row.Id)) {
            try data.PointRewardGet.append(ctx.allocator, row.Id);
        }
    }

    for (assets.tables.farm_gold_activity.items) |row| {
        if (row.ActivityId != ctx.activity_id) continue;
        const claimed = simple_activity2.isClaimed(info, ctx.activity_id, grp_farmgold_level_claimed, row.InstId);
        try data.LevelPlayTasks.append(ctx.allocator, .{
            .InstId = row.InstId,
            .StartTime = 0,
            .Challenges = true,
            .Points = farmgoldEffectivePoints(assets, info, ctx.activity_id, row),
            .LevelRewardGet = claimed,
            .Difficulty = farmgoldEffectiveDiff(info, ctx.activity_id, row),
        });
    }
    return data;
}

pub fn setFarmGoldDifficulty(
    ctx: simple_activity2.Ctx,
    activity_id: i32,
    inst_id: i32,
    diff: i32,
) !pb.ErrorCode {
    const assets = ctx.assets;
    if (!activityTypeMatches(assets, activity_id, .FarmGold)) return .FarmGoldActivityNotOpen;
    const row = findFarmGoldRowByInst(assets, activity_id, inst_id) orelse return .FarmGoldInstIdInValid;
    if (diff <= 0 or assets.tables.farm_gold_difficulty.getDataById(diff) == null) {
        return .FarmGoldActivityLevelDiffNotConfig;
    }
    if (row.DifficultyOptions.len > 0 and !containsI32(row.DifficultyOptions, diff)) {
        return .FarmGoldActivityLevelDiffNotConfig;
    }
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_farmgold_diff, inst_id, diff);
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .InternalError;
    pushFarmGoldLevelNotify(ctx, activity_id, row, info);
    return .Success;
}

pub fn exitFarmGoldDungeon(ctx: simple_activity2.Ctx) !pb.ErrorCode {
    _ = ctx;
    return .Success;
}

pub fn claimFarmGoldLevelRewards(
    ctx: simple_activity2.Ctx,
    activity_id: i32,
    inst_ids: []const i32,
) !pb.ErrorCode {
    const assets = ctx.assets;
    if (!activityTypeMatches(assets, activity_id, .FarmGold)) return .FarmGoldActivityNotOpen;
    if (inst_ids.len == 0) return .FarmGoldLevelReqErr;
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    var rows: std.ArrayList(Assets.DataTables.FarmGoldActivity) = .empty;
    for (inst_ids) |inst_id| {
        const row = findFarmGoldRowByInst(assets, activity_id, inst_id) orelse {
            return .FarmGoldActivityLevelNotConfig;
        };
        for (rows.items) |existing| {
            if (existing.InstId == row.InstId) return .FarmGoldLevelReqErr;
        }
        if (simple_activity2.isClaimed(info, activity_id, grp_farmgold_level_claimed, row.InstId)) {
            return .FarmGoldActivityLevelReceived;
        }
        if (farmgoldEffectivePoints(assets, info, activity_id, row) < row.PassScore) {
            return .FarmGoldActivityPointNotEnough;
        }
        try rows.append(ctx.alloc.arena, row);
    }
    for (rows.items) |row| {
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_farmgold_level_claimed, row.InstId, 1);
    }
    var drop_ids: std.ArrayList(i32) = .empty;
    for (rows.items) |row| {
        if (row.RewardId > 0) try drop_ids.append(ctx.alloc.arena, row.RewardId);
    }
    const save = activity_progress.prepareSave(ctx.alloc.arena, ctx.player_id, info) catch return .InternalError;
    _ = activity_reward.grantDropsWithSaves(ctx.reward(), drop_ids.items, &.{save}) catch |err| {
        log.err("failed to commit farmgold_level: {t}", .{err});
        return .InternalError;
    };
    for (rows.items) |row| {
        pushFarmGoldLevelNotify(ctx, activity_id, row, info);
    }
    return .Success;
}

pub fn claimFarmGoldPointRewards(
    ctx: simple_activity2.Ctx,
    activity_id: i32,
    score_reward_ids: []const i32,
) !pb.ErrorCode {
    const assets = ctx.assets;
    if (!activityTypeMatches(assets, activity_id, .FarmGold)) return .FarmGoldActivityNotOpen;
    if (score_reward_ids.len == 0) return .FarmGoldPointReqErr;
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    const total_points = farmgoldTotalPoints(assets, info, activity_id);
    var rows: std.ArrayList(Assets.DataTables.FarmGoldScore) = .empty;
    for (score_reward_ids) |score_id| {
        const row = assets.tables.farm_gold_score.getDataById(score_id) orelse {
            return .FarmGoldActivityPointNotConfig;
        };
        if (row.ActivityId != activity_id) return .FarmGoldActivityPointNotConfig;
        for (rows.items) |existing| {
            if (existing.Id == row.Id) return .FarmGoldPointReqErr;
        }
        if (simple_activity2.isClaimed(info, activity_id, grp_farmgold_point_claimed, row.Id)) {
            return .FarmGoldActivityPointReceived;
        }
        if (total_points < row.Score) return .FarmGoldActivityPointNotEnough;
        try rows.append(ctx.alloc.arena, row);
    }
    for (rows.items) |row| {
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_farmgold_point_claimed, row.Id, 1);
    }
    var drop_ids: std.ArrayList(i32) = .empty;
    for (rows.items) |row| {
        if (row.RewardId > 0) try drop_ids.append(ctx.alloc.arena, row.RewardId);
    }
    const save = activity_progress.prepareSave(ctx.alloc.arena, ctx.player_id, info) catch return .InternalError;
    _ = activity_reward.grantDropsWithSaves(ctx.reward(), drop_ids.items, &.{save}) catch |err| {
        log.err("failed to commit farmgold_point: {t}", .{err});
        return .InternalError;
    };
    return .Success;
}

// =====================================================================
// 2.7 DropCatchActivity (ActivityType 90)
// =====================================================================

fn dropCatchBaselineScore(assets: *const Assets, row: Assets.DataTables.DropCatchGameplay) i32 {
    var best: i32 = 0;
    for (row.RewardIds) |reward_id| {
        const reward = assets.tables.drop_catch_reward.getDataById(reward_id) orelse continue;
        if (reward.Score > best) best = reward.Score;
    }
    return best;
}

fn dropCatchEffectiveScore(
    assets: *const Assets,
    info: ActivityProgressInfo,
    activity_id: i32,
    row: Assets.DataTables.DropCatchGameplay,
) i32 {
    const stored = simple_activity2.getValue(info, activity_id, grp_dropcatch_score, row.Id);
    if (stored > 0) return clampI32(stored);
    return dropCatchBaselineScore(assets, row);
}

fn dropCatchRewardState(
    assets: *const Assets,
    info: ActivityProgressInfo,
    activity_id: i32,
    reward_id: i32,
    score: i32,
) i32 {
    const stored = simple_activity2.getValue(info, activity_id, grp_dropcatch_reward_state, reward_id);
    if (stored >= 2) return 2;
    const reward = assets.tables.drop_catch_reward.getDataById(reward_id) orelse return 0;
    if (score >= reward.Score) return 1;
    return 0;
}

fn dropCatchLevelEntry(
    arena: std.mem.Allocator,
    assets: *const Assets,
    info: ActivityProgressInfo,
    activity_id: i32,
    row: Assets.DataTables.DropCatchGameplay,
) !pb.DropCatchLevelInfo {
    const score = dropCatchEffectiveScore(assets, info, activity_id, row);
    var states: std.ArrayList(i32) = .empty;
    for (row.RewardIds) |reward_id| {
        try states.append(arena, dropCatchRewardState(assets, info, activity_id, reward_id, score));
    }
    return .{
        .DropCatchId = row.Id,
        .RewardStates = states,
        .UnlockTime = 0,
        .Score = score,
    };
}

/// One row's reward states moved (a level was finished or claimed, or a new
/// best score crossed a threshold). 4.0's
/// `DropCatchLevelRewardUpdateNotify` (17472, `DropCatchLevelInfos@3`) carries
/// exactly the entries `dropCatchLevelEntry` already builds, so a per-row
/// change does not need to re-send the whole activity panel.
fn pushDropCatchLevelNotify(
    ctx: simple_activity2.Ctx,
    activity_id: i32,
    row: Assets.DataTables.DropCatchGameplay,
    info: ActivityProgressInfo,
) void {
    var entries: std.ArrayList(pb.DropCatchLevelInfo) = .empty;
    const entry = dropCatchLevelEntry(ctx.alloc.arena, ctx.assets, info, activity_id, row) catch |err| {
        log.err("failed to build dropcatch level entry {d}: {t}", .{ row.Id, err });
        return;
    };
    entries.append(ctx.alloc.arena, entry) catch return;
    ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.DropCatchLevelRewardUpdateNotify{
        .DropCatchLevelInfos = entries,
    }) catch |err| {
        log.err("failed to push dropcatch level update {d}: {t}", .{ row.Id, err });
    };
}

pub fn buildDropCatch(ctx: simple_activity2.BuildContext) !pb.DropCatchActivityInfo {
    const assets = ctx.assets;
    const info = simple_activity2.loadInfo(ctx.fs, ctx.allocator, ctx.player_id);
    var data: pb.DropCatchActivityInfo = .{};
    for (assets.tables.drop_catch_gameplay.items) |row| {
        if (row.ActivityId != ctx.activity_id) continue;
        const entry = try dropCatchLevelEntry(ctx.allocator, assets, info, ctx.activity_id, row);
        try data.DropCatchLevelInfos.append(ctx.allocator, entry);
    }
    return data;
}

pub fn claimDropCatchRewards(
    ctx: simple_activity2.Ctx,
    gameplay_id: i32,
    indices: []const i32,
) !pb.ErrorCode {
    const assets = ctx.assets;
    const row = assets.tables.drop_catch_gameplay.getDataById(gameplay_id) orelse return .DropCatchNoConfig;
    if (!activityTypeMatches(assets, row.ActivityId, .DropCatchActivity)) return .ErrDropCatchActivityDataNotExist;
    if (indices.len == 0 or indices.len > row.RewardIds.len) return .ErrDropCatchLevelRewardIndexLengthError;
    for (indices, 0..) |idx, i| {
        for (indices[i + 1 ..]) |other| {
            if (idx == other) return .ErrDropCatchLevelRewardIndexDuplicate;
        }
    }
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    const score = dropCatchEffectiveScore(assets, info, row.ActivityId, row);

    var rewards: std.ArrayList(Assets.DataTables.DropCatchReward) = .empty;
    for (indices) |idx| {
        if (idx < 0 or @as(usize, @intCast(idx)) >= row.RewardIds.len) {
            return .ErrDropCatchLevelRewardIndexInvalid;
        }
        const reward_id = row.RewardIds[@intCast(idx)];
        const reward = assets.tables.drop_catch_reward.getDataById(reward_id) orelse {
            return .ErrDropCatchRewardCfgNotExist;
        };
        const state = dropCatchRewardState(assets, info, row.ActivityId, reward.Id, score);
        if (state >= 2) return .ErrDropCatchRewardNotAvailable;
        if (state != 1) return .ErrDropCatchRewardNotAvailable;
        try rewards.append(ctx.alloc.arena, reward);
    }
    for (rewards.items) |reward| {
        info = try activity_progress.set(ctx.alloc.arena, info, row.ActivityId, grp_dropcatch_reward_state, reward.Id, 2);
    }
    var drop_ids: std.ArrayList(i32) = .empty;
    for (rewards.items) |reward| {
        if (reward.DropId > 0) try drop_ids.append(ctx.alloc.arena, reward.DropId);
    }
    const save = activity_progress.prepareSave(ctx.alloc.arena, ctx.player_id, info) catch return .InternalError;
    _ = activity_reward.grantDropsWithSaves(ctx.reward(), drop_ids.items, &.{save}) catch |err| {
        log.err("failed to grant dropcatch rewards: {t}", .{err});
        return .InternalError;
    };
    pushDropCatchLevelNotify(ctx, row.ActivityId, row, info);
    return .Success;
}

pub fn recordDropCatchScore(
    ctx: simple_activity2.Ctx,
    gameplay_id: i32,
    score: i32,
) !pb.ErrorCode {
    if (score < 0) return .ErrDropCatchLevelScoreInvalid;
    const assets = ctx.assets;
    const row = assets.tables.drop_catch_gameplay.getDataById(gameplay_id) orelse return .DropCatchNoConfig;
    if (!activityTypeMatches(assets, row.ActivityId, .DropCatchActivity)) return .ErrDropCatchActivityDataNotExist;
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    const previous = simple_activity2.getValue(info, row.ActivityId, grp_dropcatch_score, row.Id);
    if (@as(i64, score) > previous) {
        info = try activity_progress.set(ctx.alloc.arena, info, row.ActivityId, grp_dropcatch_score, row.Id, score);
        if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .InternalError;
    }
    pushDropCatchLevelNotify(ctx, row.ActivityId, row, info);
    return .Success;
}

pub const DropCatchHistoryResult = struct {
    code: pb.ErrorCode,
    items: std.ArrayList(pb.ActPb_ntC) = .empty,
};

pub fn queryDropCatchHistory(ctx: simple_activity2.Ctx) !DropCatchHistoryResult {
    var out: DropCatchHistoryResult = .{ .code = .Success };
    const assets = ctx.assets;
    const info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    for (assets.tables.drop_catch_gameplay.items) |row| {
        if (row.ActivityId <= 0 or row.Id <= 0) continue;
        const stored = simple_activity2.getValue(info, row.ActivityId, grp_dropcatch_score, row.Id);
        if (stored <= 0) continue;
        try out.items.append(ctx.alloc.arena, try dropCatchLevelEntry(ctx.alloc.arena, assets, info, row.ActivityId, row));
    }
    return out;
}

// =====================================================================
// 2.8 TetrisActivity (ActivityType 91)
// =====================================================================

fn tetrisTargetFor(
    row: Assets.DataTables.Tetris,
    diff_idx: i32,
) ?@TypeOf(row.TargetResult) {
    if (row.TargetResults.len > 0) {
        if (diff_idx < 0) return null;
        const idx: usize = @intCast(diff_idx);
        if (idx >= row.TargetResults.len) return null;
        return row.TargetResults[idx].MapIntInt;
    }
    if (diff_idx != 0) return null;
    return row.TargetResult;
}

fn tetrisStoredResults(
    arena: std.mem.Allocator,
    info: ActivityProgressInfo,
    activity_id: i32,
    level_id: i32,
) !std.ArrayList(pb.MapEntry(i32, i32)) {
    var results: std.ArrayList(pb.MapEntry(i32, i32)) = .empty;
    for (info.entries) |entry| {
        if (entry.activity_id != activity_id or entry.group != grp_tetris_results) continue;
        if (@divTrunc(entry.key, 100) != level_id) continue;
        try results.append(arena, .{ .key = @mod(entry.key, 100), .value = clampI32(entry.value) });
    }
    return results;
}

fn tetrisResultValue(results: []const pb.MapEntry(i32, i32), key: i32) i32 {
    for (results) |entry| {
        if (entry.key == key) return entry.value;
    }
    return 0;
}

fn tetrisMergeResult(
    arena: std.mem.Allocator,
    results: *std.ArrayList(pb.MapEntry(i32, i32)),
    key: i32,
    value: i32,
) !void {
    if (key < 0 or value < 0) return;
    for (results.items) |*entry| {
        if (entry.key == key) {
            if (value > entry.value) entry.value = value;
            return;
        }
    }
    try results.append(arena, .{ .key = key, .value = value });
}

fn tetrisTargetComplete(
    row: Assets.DataTables.Tetris,
    diff_idx: i32,
    results: []const pb.MapEntry(i32, i32),
) bool {
    var target = tetrisTargetFor(row, diff_idx) orelse return false;
    var iterator = target.map.iterator();
    while (iterator.next()) |entry| {
        const need = entry.value_ptr.*;
        if (need <= 0) continue;
        if (tetrisResultValue(results, entry.key_ptr.*) < need) return false;
    }
    return true;
}

pub fn buildTetris(ctx: simple_activity2.BuildContext) !pb.TetrisActivityInfo {
    const assets = ctx.assets;
    const info = simple_activity2.loadInfo(ctx.fs, ctx.allocator, ctx.player_id);
    var data: pb.TetrisActivityInfo = .{};
    for (assets.tables.tetris.items) |row| {
        if (row.ActivityId != ctx.activity_id) continue;
        var diff: i32 = clampI32(simple_activity2.getValue(info, ctx.activity_id, grp_tetris_diff, row.Id));
        if (row.TargetResults.len > 0) {
            const max_diff: i32 = @intCast(row.TargetResults.len);
            if (diff >= max_diff) diff = 0;
        } else if (diff != 0) {
            diff = 0;
        }
        const state_value = simple_activity2.getValue(info, ctx.activity_id, grp_tetris_state, row.Id);
        const state: pb.TetrisState = if (state_value >= 2) .TetrisFinished else .TetrisUnlocked;
        const unlock = simple_activity2.getValue(info, ctx.activity_id, grp_tetris_unlock_time, row.Id);
        const results = try tetrisStoredResults(ctx.allocator, info, ctx.activity_id, row.Id);
        var level: pb.TetrisLevelInfo = .{
            .Id = row.Id,
            .Results = results,
        };
        level.vdC = @unionInit(tetris_diff_wrap_type, "DifficultyIdx", @as(i32, diff));
        level.ehC = @unionInit(tetris_state_wrap_type, "State", @as(?pb.TetrisState, state));
        level.thC = @unionInit(tetris_time_wrap_type, "UnlockTime", @as(i64, unlock));
        try data.TetrisLevelInfos.append(ctx.allocator, level);
    }
    return data;
}

pub const TetrisCompleteResult = struct {
    code: pb.ErrorCode,
    results: std.ArrayList(pb.MapEntry(i32, i32)) = .empty,
};

pub fn completeTetrisLevel(
    ctx: simple_activity2.Ctx,
    activity_id: i32,
    level_info: ?pb.ActPb_FlC,
) !TetrisCompleteResult {
    var out: TetrisCompleteResult = .{ .code = .Success };
    const assets = ctx.assets;
    if (!activityTypeMatches(assets, activity_id, .TetrisActivity)) {
        out.code = .ErrTetrisActivityDataNotFound;
        return out;
    }
    const request = level_info orelse {
        out.code = .ErrTetrisLevelConfigNotExist;
        return out;
    };
    const level_id = request.F1;
    const diff_idx = request.F2;
    const row = assets.tables.tetris.getDataById(level_id) orelse {
        out.code = .ErrTetrisLevelConfigNotExist;
        return out;
    };
    if (row.ActivityId != activity_id) {
        out.code = .ErrActivityNotMatchTetrisLevel;
        return out;
    }
    if (tetrisTargetFor(row, diff_idx) == null) {
        out.code = .ErrTetrisLevelDifficultyIndexInvalid;
        return out;
    }
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    if (row.UnlockId != 0 and row.UnlockId != row.Id) {
        if (assets.tables.tetris.getDataById(row.UnlockId)) |pre_row| {
            if (pre_row.ActivityId == activity_id) {
                const pre_state = simple_activity2.getValue(info, activity_id, grp_tetris_state, row.UnlockId);
                if (pre_state < 2) {
                    out.code = .ErrTetrisPreLevelNotFinished;
                    return out;
                }
            }
        }
    }
    var results = try tetrisStoredResults(ctx.alloc.arena, info, activity_id, level_id);
    for (request.F5.items) |entry| {
        try tetrisMergeResult(ctx.alloc.arena, &results, entry.key, entry.value);
    }
    const completed = tetrisTargetComplete(row, diff_idx, results.items);
    const prev_state = simple_activity2.getValue(info, activity_id, grp_tetris_state, level_id);
    const already_finished = prev_state >= 2;
    const new_state: i64 = if (completed) 2 else if (prev_state >= 1) prev_state else 1;

    for (results.items) |entry| {
        const key = level_id * 100 + entry.key;
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_tetris_results, key, entry.value);
    }
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_tetris_diff, level_id, diff_idx);
    if (request.F4 > 0) {
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_tetris_unlock_time, level_id, request.F4);
    }
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_tetris_state, level_id, new_state);
    const save = activity_progress.prepareSave(ctx.alloc.arena, ctx.player_id, info) catch {
        out.code = .InternalError;
        return out;
    };
    const drop_id: i32 = if (completed and !already_finished and row.DropId > 0) row.DropId else 0;
    _ = activity_reward.grantDropWithSaves(ctx.reward(), drop_id, &.{save}) catch |err| {
        log.err("failed to commit tetris: {t}", .{err});
        out.code = .InternalError;
        return out;
    };
    out.results = results;
    return out;
}

pub fn submitTetrisEndlessScore(
    ctx: simple_activity2.Ctx,
    entity_id: i64,
    world_owner: i32,
    score: i32,
) !pb.ErrorCode {
    _ = entity_id;
    if (score < 0) return .ErrTetrisScoreInvalid;
    const activity_id = findActivityIdByType(ctx.assets, .TetrisActivity);
    if (activity_id <= 0) return .ErrTetrisActivityDataNotFound;
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    const previous = simple_activity2.getValue(info, activity_id, grp_tetris_endless_best, world_owner);
    if (@as(i64, score) > previous) {
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_tetris_endless_best, world_owner, score);
        if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .InternalError;
    }
    return .Success;
}

// =====================================================================
// 2.9 BossPiling (ActivityType 98)
// =====================================================================

fn bossPilingBaselineHp(assets: *const Assets, activity_id: i32, level_id: i32) i32 {
    var best: i32 = 0;
    for (assets.tables.boss_piling_task.items) |row| {
        if (row.ActivityId != activity_id or row.BelongLevel != level_id) continue;
        if (row.RewardCount > best) best = row.RewardCount;
    }
    if (best <= 0) {
        for (assets.tables.boss_piling_levels.items) |level_row| {
            if (level_row.ActivityId != activity_id or level_row.Id != level_id) continue;
            for (level_row.Achievement) |ach| {
                if (ach > best) best = ach;
            }
        }
    }
    return best;
}

fn bossPilingEffectiveHp(
    assets: *const Assets,
    info: ActivityProgressInfo,
    activity_id: i32,
    level_id: i32,
) i32 {
    const stored = simple_activity2.getValue(info, activity_id, grp_boss_level_hp, level_id);
    if (stored > 0) return clampI32(stored);
    return bossPilingBaselineHp(assets, activity_id, level_id);
}

fn bossPilingTaskEntry(
    assets: *const Assets,
    info: ActivityProgressInfo,
    activity_id: i32,
    row: Assets.DataTables.BossPilingTask,
) pb.ConditionTask {
    const claimed = simple_activity2.isClaimed(info, activity_id, grp_boss_task_claimed, row.Id);
    const hp = bossPilingEffectiveHp(assets, info, activity_id, row.BelongLevel);
    const target: i32 = if (row.RewardCount > 0) row.RewardCount else 1;
    const current: i32 = @min(hp, target);
    const status: pb.ConditionTaskState = if (claimed)
        .ConditionTaskTaken
    else if (hp >= row.RewardCount)
        .ConditionTaskFinish
    else
        .ConditionTaskRunning;
    return .{
        .Id = row.Id,
        .Current = current,
        .Target = target,
        .Status = status,
    };
}

fn bossPilingStoredIds(
    arena: std.mem.Allocator,
    info: ActivityProgressInfo,
    activity_id: i32,
    group: i32,
    level_id: i32,
) !std.ArrayList(i32) {
    var ids: std.ArrayList(i32) = .empty;
    var index: i32 = 0;
    while (index < 64) : (index += 1) {
        const value = simple_activity2.getValue(info, activity_id, group, level_id * 100 + index);
        if (value <= 0) break;
        try ids.append(arena, clampI32(value));
    }
    return ids;
}

pub fn buildBossPiling(ctx: simple_activity2.BuildContext) !pb.BossPilingActivityInfo {
    const assets = ctx.assets;
    const info = simple_activity2.loadInfo(ctx.fs, ctx.allocator, ctx.player_id);
    var data: pb.BossPilingActivityInfo = .{};

    for (assets.tables.boss_piling_task.items) |row| {
        if (row.ActivityId != ctx.activity_id) continue;
        try data.ConditionTasks.append(ctx.allocator, bossPilingTaskEntry(assets, info, ctx.activity_id, row));
    }
    for (assets.tables.boss_piling_levels.items) |row| {
        if (row.ActivityId != ctx.activity_id) continue;
        var level: pb.BossPilingLevelInfo = .{
            .id = row.Id,
            .UnlockTime = 0,
            .BossHpNum = bossPilingEffectiveHp(assets, info, ctx.activity_id, row.Id),
        };
        level.SelectRoleIds = try bossPilingStoredIds(ctx.allocator, info, ctx.activity_id, grp_boss_select_roles, row.Id);
        level.SkillBranchId = try bossPilingStoredIds(ctx.allocator, info, ctx.activity_id, grp_boss_skill_branches, row.Id);
        try data.BossPilingLevelInfos.append(ctx.allocator, level);
    }
    return data;
}

pub fn claimBossPilingTasks(
    ctx: simple_activity2.Ctx,
    activity_id_arg: i32,
    task_ids: []const i32,
) !pb.ErrorCode {
    const assets = ctx.assets;
    var activity_id = activity_id_arg;
    if (activity_id <= 0 and task_ids.len > 0) {
        if (assets.tables.boss_piling_task.getDataById(task_ids[0])) |first_row| {
            activity_id = first_row.ActivityId;
        }
    }
    if (!activityTypeMatches(assets, activity_id, .BossPiling)) return .BossPilingActivityNoOpen;
    if (task_ids.len == 0) return .BossPilingTaskNoFinish;

    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    var rows: std.ArrayList(Assets.DataTables.BossPilingTask) = .empty;
    for (task_ids) |task_id| {
        if (task_id <= 0) return .BossPilingNoConfig;
        const row = assets.tables.boss_piling_task.getDataById(task_id) orelse return .BossPilingNoConfig;
        if (row.ActivityId != activity_id) return .BossPilingNoConfig;
        for (rows.items) |existing| {
            if (existing.Id == row.Id) return .BossPilingRewardRepeat;
        }
        if (simple_activity2.isClaimed(info, activity_id, grp_boss_task_claimed, row.Id)) {
            return .BossPilingTaskRewarded;
        }
        const entry = bossPilingTaskEntry(assets, info, activity_id, row);
        if (entry.Status) |status| {
            if (status == .ConditionTaskTaken) return .BossPilingTaskRewarded;
            if (status != .ConditionTaskFinish) return .BossPilingTaskNoFinish;
        } else {
            return .BossPilingTaskNoFinish;
        }
        try rows.append(ctx.alloc.arena, row);
    }
    for (rows.items) |row| {
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_boss_task_claimed, row.Id, 1);
    }
    var drop_ids: std.ArrayList(i32) = .empty;
    for (rows.items) |row| {
        if (row.DropId > 0) try drop_ids.append(ctx.alloc.arena, row.DropId);
    }
    const save = activity_progress.prepareSave(ctx.alloc.arena, ctx.player_id, info) catch return .InternalError;
    _ = activity_reward.grantDropsWithSaves(ctx.reward(), drop_ids.items, &.{save}) catch |err| {
        log.err("failed to commit boss_piling: {t}", .{err});
        return .InternalError;
    };

    var updates: std.ArrayList(pb.ConditionTask) = .empty;
    for (assets.tables.boss_piling_task.items) |row| {
        if (row.ActivityId != activity_id) continue;
        try updates.append(ctx.alloc.arena, bossPilingTaskEntry(assets, info, activity_id, row));
    }
    if (updates.items.len != 0) {
        ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.Act15232Notify{ .F7 = updates }) catch |err| {
            log.warn("failed to push boss piling task notify: {t}", .{err});
        };
    }
    return .Success;
}

pub fn settleBossPiling(ctx: simple_activity2.Ctx) !pb.ErrorCode {
    if (findActivityIdByType(ctx.assets, .BossPiling) <= 0) return .BossPilingActivityNoOpen;
    return .Success;
}

// =====================================================================
// 2.12 MotorParkourActivity (ActivityType 82)
// =====================================================================

fn parkourBaselineBestTime(assets: *const Assets, row: Assets.DataTables.MotorParkour) i32 {
    var best: i32 = 0;
    var any = false;
    for (row.RewardIds) |reward_id| {
        const reward = assets.tables.motor_parkour_reward.getDataById(reward_id) orelse continue;
        const record = assets.tables.motor_parkour_record.getDataById(reward.RecordId) orelse continue;
        if (record.Record <= 0) continue;
        if (!any or record.Record < best) {
            best = record.Record;
            any = true;
        }
    }
    return if (any) best else 0;
}

fn parkourEffectiveBestTime(
    assets: *const Assets,
    info: ActivityProgressInfo,
    activity_id: i32,
    row: Assets.DataTables.MotorParkour,
) i32 {
    const stored = simple_activity2.getValue(info, activity_id, grp_parkour_best_time, row.Id);
    if (stored > 0) return clampI32(stored);
    return parkourBaselineBestTime(assets, row);
}

fn parkourRewardState(
    assets: *const Assets,
    info: ActivityProgressInfo,
    activity_id: i32,
    reward: Assets.DataTables.MotorParkourReward,
    best_time: i32,
) pb.MotorParkourRewardState {
    if (simple_activity2.isClaimed(info, activity_id, grp_parkour_reward_claimed, reward.Id)) {
        return .MotorParkourRewardRewarded;
    }
    if (assets.tables.motor_parkour_record.getDataById(reward.RecordId)) |record| {
        if (best_time > 0 and best_time <= record.Record) return .MotorParkourRewardAvailable;
        return .MotorParkourRewardLocked;
    }
    return .MotorParkourRewardAvailable;
}

fn parkourNotifyEntry(
    arena: std.mem.Allocator,
    assets: *const Assets,
    info: ActivityProgressInfo,
    activity_id: i32,
    row: Assets.DataTables.MotorParkour,
) !pb.ActPb_zIf {
    const best = parkourEffectiveBestTime(assets, info, activity_id, row);
    var states: std.ArrayList(i32) = .empty;
    for (row.RewardIds) |reward_id| {
        var state: pb.MotorParkourRewardState = .MotorParkourRewardLocked;
        if (assets.tables.motor_parkour_reward.getDataById(reward_id)) |reward| {
            state = parkourRewardState(assets, info, activity_id, reward, best);
        }
        try states.append(arena, @intFromEnum(state));
    }
    return .{
        .F1 = row.Id,
        .F2 = states,
        .F3 = 0,
        .F4 = best,
    };
}

pub fn buildMotorParkour(ctx: simple_activity2.BuildContext) !pb.MotorParkourActivityInfo {
    const assets = ctx.assets;
    const info = simple_activity2.loadInfo(ctx.fs, ctx.allocator, ctx.player_id);
    var data: pb.MotorParkourActivityInfo = .{};
    for (assets.tables.motor_parkour.items) |row| {
        if (row.ActivityId != ctx.activity_id) continue;
        const best = parkourEffectiveBestTime(assets, info, ctx.activity_id, row);
        var states: std.ArrayList(pb.MotorParkourRewardState) = .empty;
        for (row.RewardIds) |reward_id| {
            var state: pb.MotorParkourRewardState = .MotorParkourRewardLocked;
            if (assets.tables.motor_parkour_reward.getDataById(reward_id)) |reward| {
                state = parkourRewardState(assets, info, ctx.activity_id, reward, best);
            }
            try states.append(ctx.allocator, state);
        }
        try data.MotorParkourLevelInfos.append(ctx.allocator, .{
            .MotorParkourId = row.Id,
            .RewardStates = states,
            .UnlockTime = 0,
            .BestPassTime = best,
        });
    }
    return data;
}

pub fn claimMotorParkourRewards(
    ctx: simple_activity2.Ctx,
    level_id: i32,
    indices: []const i32,
) !pb.ErrorCode {
    const assets = ctx.assets;
    const row = assets.tables.motor_parkour.getDataById(level_id) orelse return .MotorParkourNoConfig;
    if (!activityTypeMatches(assets, row.ActivityId, .MotorParkourActivity)) return .MotorParkourLevelNoOpen;
    if (indices.len == 0 or indices.len > row.RewardIds.len) {
        return .ErrMotorParkourLevelRewardIndexLengthError;
    }
    for (indices, 0..) |idx, i| {
        for (indices[i + 1 ..]) |other| {
            if (idx == other) return .ErrMotorParkourLevelRewardIndexDuplicate;
        }
    }
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    const best = parkourEffectiveBestTime(assets, info, row.ActivityId, row);
    var rewards: std.ArrayList(Assets.DataTables.MotorParkourReward) = .empty;
    for (indices) |idx| {
        if (idx < 0 or @as(usize, @intCast(idx)) >= row.RewardIds.len) {
            return .ErrMotorParkourLevelRewardIndexInvalid;
        }
        const reward_id = row.RewardIds[@intCast(idx)];
        const reward = assets.tables.motor_parkour_reward.getDataById(reward_id) orelse {
            return .ErrMotorParkourRewardCfgNotExist;
        };
        if (simple_activity2.isClaimed(info, row.ActivityId, grp_parkour_reward_claimed, reward.Id)) {
            return .ErrMotorParkourRewardNotAvailable;
        }
        const state = parkourRewardState(assets, info, row.ActivityId, reward, best);
        if (state != .MotorParkourRewardAvailable) return .ErrMotorParkourRewardNotAvailable;
        try rewards.append(ctx.alloc.arena, reward);
    }
    for (rewards.items) |reward| {
        info = try activity_progress.set(ctx.alloc.arena, info, row.ActivityId, grp_parkour_reward_claimed, reward.Id, 1);
    }
    var drop_ids: std.ArrayList(i32) = .empty;
    for (rewards.items) |reward| {
        if (reward.DropId > 0) try drop_ids.append(ctx.alloc.arena, reward.DropId);
    }
    const save = activity_progress.prepareSave(ctx.alloc.arena, ctx.player_id, info) catch return .InternalError;
    _ = activity_reward.grantDropsWithSaves(ctx.reward(), drop_ids.items, &.{save}) catch |err| {
        log.err("failed to commit motor_parkour: {t}", .{err});
        return .InternalError;
    };
    var updates: std.ArrayList(pb.ActPb_zIf) = .empty;
    try updates.append(ctx.alloc.arena, try parkourNotifyEntry(ctx.alloc.arena, assets, info, row.ActivityId, row));
    ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.Act16941Notify{ .F12 = updates }) catch |err| {
        log.warn("failed to push motor parkour notify {d}: {t}", .{ level_id, err });
    };
    return .Success;
}

// =====================================================================
// 2.13 MotorParkour / OnlineMotor (ActivityType 102)
// =====================================================================

const OnlineMotorBaseline = struct {
    play: i32 = 0,
    champion: i32 = 0,
    speed_lap: i32 = 0,
    first_runner: i32 = 0,
};

fn onlineMotorBaseline(assets: *const Assets, activity_id: i32) OnlineMotorBaseline {
    var base: OnlineMotorBaseline = .{};
    for (assets.tables.online_motor_level_task.items) |row| {
        if (row.ActivityId != activity_id) continue;
        if (row.PlayCount > base.play) base.play = row.PlayCount;
        if (row.Champion > base.champion) base.champion = row.Champion;
        if (row.SpeedLap > base.speed_lap) base.speed_lap = row.SpeedLap;
        if (row.FirstRunner > base.first_runner) base.first_runner = row.FirstRunner;
    }
    for (assets.tables.online_motor_global_task.items) |row| {
        if (row.ActivityId != activity_id) continue;
        if (row.PlayCount > base.play) base.play = row.PlayCount;
        if (row.Champion > base.champion) base.champion = row.Champion;
        if (row.SpeedLap > base.speed_lap) base.speed_lap = row.SpeedLap;
        if (row.FirstRunner > base.first_runner) base.first_runner = row.FirstRunner;
    }
    return base;
}

fn onlineMotorTaskEntry(
    task_id: i32,
    claimed: bool,
    base: OnlineMotorBaseline,
    req_play: i32,
    req_champion: i32,
    req_speed: i32,
    req_first: i32,
) pb.OnlineMotorTask {
    const done = base.play >= req_play and base.champion >= req_champion and
        base.speed_lap >= req_speed and base.first_runner >= req_first;
    const state: pb.ActivityTaskState = if (claimed)
        .ActivityTaskTaken
    else if (done)
        .ActivityTaskFinish
    else
        .ActivityTaskRunning;
    return .{
        .taskId = task_id,
        .state = state,
        .PlayCount = if (req_play > 0) @min(base.play, req_play) else 0,
        .Champion = if (req_champion > 0) @min(base.champion, req_champion) else 0,
        .SpeedLap = if (req_speed > 0) @min(base.speed_lap, req_speed) else 0,
        .FirstRunner = if (req_first > 0) @min(base.first_runner, req_first) else 0,
    };
}

fn onlineMotorTaskNotifyEntry(task: pb.OnlineMotorTask) pb.ActPb_cjp {
    const state_value: i32 = if (task.state) |state| @intFromEnum(state) else 0;
    return .{
        .F1 = task.taskId,
        .F2 = state_value,
        .F3 = task.PlayCount,
        .F4 = task.Champion,
        .F5 = task.SpeedLap,
        .F6 = task.FirstRunner,
    };
}

fn onlineMotorTaskFinished(task: pb.OnlineMotorTask) bool {
    const state = task.state orelse return false;
    return state == .ActivityTaskFinish or state == .ActivityTaskTaken;
}

pub fn buildOnlineMotor(ctx: simple_activity2.BuildContext) !pb.OnlineMotorActivityData {
    const assets = ctx.assets;
    const info = simple_activity2.loadInfo(ctx.fs, ctx.allocator, ctx.player_id);
    const base = onlineMotorBaseline(assets, ctx.activity_id);
    var data: pb.OnlineMotorActivityData = .{};

    for (assets.tables.online_motor_level.items) |row| {
        if (row.ActivityId != ctx.activity_id) continue;
        try data.OnlineMotorLevelInfos.append(ctx.allocator, .{
            .LevelId = row.Id,
            .Ranking = clampI32(simple_activity2.getValue(info, ctx.activity_id, grp_online_ranking, row.Id)),
            .TimeCost = clampI32(simple_activity2.getValue(info, ctx.activity_id, grp_online_time_cost, row.Id)),
        });
        try data.UnLocks.append(ctx.allocator, .{ .LevelId = row.Id, .UnLockTime = 0 });
    }
    for (assets.tables.online_motor_level_task.items) |row| {
        if (row.ActivityId != ctx.activity_id) continue;
        const claimed = simple_activity2.isClaimed(info, ctx.activity_id, grp_online_level_task_claimed, row.Id);
        try data.LevelTasks.append(ctx.allocator, onlineMotorTaskEntry(
            row.Id,
            claimed,
            base,
            row.PlayCount,
            row.Champion,
            row.SpeedLap,
            row.FirstRunner,
        ));
    }
    for (assets.tables.online_motor_global_task.items) |row| {
        if (row.ActivityId != ctx.activity_id) continue;
        const claimed = simple_activity2.isClaimed(info, ctx.activity_id, grp_online_global_task_claimed, row.Id);
        try data.GlobalTasks.append(ctx.allocator, onlineMotorTaskEntry(
            row.Id,
            claimed,
            base,
            row.PlayCount,
            row.Champion,
            row.SpeedLap,
            row.FirstRunner,
        ));
    }
    return data;
}

pub fn claimOnlineMotorRewards(
    ctx: simple_activity2.Ctx,
    reward_type: i32,
    task_ids: []const i32,
) !pb.ErrorCode {
    const assets = ctx.assets;
    if (reward_type != 0 and reward_type != 1) return .RequestParamError;
    if (task_ids.len == 0) return .RequestParamError;
    const activity_id = findActivityIdByType(assets, .MotorParkour);
    if (activity_id <= 0) return .ActivityConfigNotFind;
    if (!activityTypeMatches(assets, activity_id, .MotorParkour)) return .ActivityNotOpen;
    const is_global = reward_type == 1;
    const base = onlineMotorBaseline(assets, activity_id);
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);

    var accepted: std.ArrayList(i32) = .empty;
    for (task_ids) |raw_id| {
        var task_id = raw_id;
        if (is_global and task_id < 0) task_id = -task_id;
        if (task_id <= 0) return .RequestParamError;
        for (accepted.items) |existing| {
            if (existing == task_id) return .ActivityTaskRewardRepeat;
        }
        if (is_global) {
            const row = assets.tables.online_motor_global_task.getDataById(task_id) orelse return .ActivityDataNotFind;
            if (row.ActivityId != activity_id) return .ActivityConfigNotFind;
            if (simple_activity2.isClaimed(info, activity_id, grp_online_global_task_claimed, task_id)) {
                return .ActivityTaskRewardRepeat;
            }
            const task = onlineMotorTaskEntry(task_id, false, base, row.PlayCount, row.Champion, row.SpeedLap, row.FirstRunner);
            if (!onlineMotorTaskFinished(task)) return .ActivityTaskLock;
        } else {
            const row = assets.tables.online_motor_level_task.getDataById(task_id) orelse return .ActivityDataNotFind;
            if (row.ActivityId != activity_id) return .ActivityConfigNotFind;
            if (simple_activity2.isClaimed(info, activity_id, grp_online_level_task_claimed, task_id)) {
                return .ActivityTaskRewardRepeat;
            }
            const task = onlineMotorTaskEntry(task_id, false, base, row.PlayCount, row.Champion, row.SpeedLap, row.FirstRunner);
            if (!onlineMotorTaskFinished(task)) return .ActivityTaskLock;
        }
        try accepted.append(ctx.alloc.arena, task_id);
    }

    const group = if (is_global) grp_online_global_task_claimed else grp_online_level_task_claimed;
    for (accepted.items) |task_id| {
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, group, task_id, 1);
    }
    var drop_ids: std.ArrayList(i32) = .empty;
    for (accepted.items) |task_id| {
        if (is_global) {
            if (assets.tables.online_motor_global_task.getDataById(task_id)) |row| {
                if (row.DropId > 0) try drop_ids.append(ctx.alloc.arena, row.DropId);
            }
        } else {
            if (assets.tables.online_motor_level_task.getDataById(task_id)) |row| {
                if (row.DropId > 0) try drop_ids.append(ctx.alloc.arena, row.DropId);
            }
        }
    }
    const save = activity_progress.prepareSave(ctx.alloc.arena, ctx.player_id, info) catch return .InternalError;
    _ = activity_reward.grantDropsWithSaves(ctx.reward(), drop_ids.items, &.{save}) catch |err| {
        log.err("failed to commit online_motor tasks: {t}", .{err});
        return .InternalError;
    };

    var level_tasks: std.ArrayList(pb.ActPb_cjp) = .empty;
    var global_tasks: std.ArrayList(pb.ActPb_cjp) = .empty;
    for (assets.tables.online_motor_level_task.items) |row| {
        if (row.ActivityId != activity_id) continue;
        const claimed = simple_activity2.isClaimed(info, activity_id, grp_online_level_task_claimed, row.Id);
        try level_tasks.append(ctx.alloc.arena, onlineMotorTaskNotifyEntry(onlineMotorTaskEntry(
            row.Id,
            claimed,
            base,
            row.PlayCount,
            row.Champion,
            row.SpeedLap,
            row.FirstRunner,
        )));
    }
    for (assets.tables.online_motor_global_task.items) |row| {
        if (row.ActivityId != activity_id) continue;
        const claimed = simple_activity2.isClaimed(info, activity_id, grp_online_global_task_claimed, row.Id);
        try global_tasks.append(ctx.alloc.arena, onlineMotorTaskNotifyEntry(onlineMotorTaskEntry(
            row.Id,
            claimed,
            base,
            row.PlayCount,
            row.Champion,
            row.SpeedLap,
            row.FirstRunner,
        )));
    }
    const payload: pb.ActPb_iKp = .{ .F1 = level_tasks, .F2 = global_tasks };
    ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.Act20286Notify{ .F8 = payload }) catch |err| {
        log.warn("failed to push online motor notify: {t}", .{err});
    };
    return .Success;
}
