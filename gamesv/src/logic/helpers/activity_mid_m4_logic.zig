const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const mem = @import("../../mem.zig");
const Assets = @import("../../data/Assets.zig");
const FileSystem = common.FileSystem;
const ActivityProgressInfo = @import("../../fs/ActivityProgressInfo.zig");
const InventoryInfo = @import("../../fs/InventoryInfo.zig");
const activity_progress = @import("activity_progress.zig");
const activity_reward = @import("activity_reward.zig");
const condition_eval = @import("condition_eval.zig");
const simple_activity2 = @import("simple_activity2.zig");
const PlayerDungeonComponent = @import("../component/player/PlayerDungeonComponent.zig");

const log = std.log.scoped(.activity_mid_m4);

const ActivityVariant = @FieldType(pb.ActivityData, "Data");

// ---------------------------------------------------------------------------
// State groups (ActivityProgressInfo group range 2400-2499)
// ---------------------------------------------------------------------------
// MowTower: 2400-2409
pub const group_mow_first_score: i32 = 2400;
pub const group_mow_second_score: i32 = 2401;
pub const group_mow_reward_claimed: i32 = 2402;
pub const group_mow_buff: i32 = 2403;
pub const group_mow_first_roles: i32 = 2404;
pub const group_mow_second_roles: i32 = 2405;

// BossRush: 2410-2419
pub const group_boss_level_score: i32 = 2410;
pub const group_boss_level_claimed: i32 = 2411;
pub const group_boss_level_score_claimed: i32 = 2412;
pub const group_boss_score_claimed: i32 = 2413;
pub const group_boss_task_claimed: i32 = 2414;
pub const group_boss_level_buff: i32 = 2415;
pub const group_boss_level_score_buff: i32 = 2416;
pub const group_boss_unlocked_buff: i32 = 2417;

// MotorFight: 2420-2429
pub const group_motor_best_score: i32 = 2420;
pub const group_motor_cleared: i32 = 2421;
pub const group_motor_last_role: i32 = 2422;
pub const group_motor_task_claimed: i32 = 2423;
pub const group_motor_talent_unlocked: i32 = 2424;
pub const group_motor_item_unlocked: i32 = 2425;
pub const group_motor_role_unlocked: i32 = 2426;
pub const group_motor_saved: i32 = 2427;

// EdgeRunner: 2430-2439
pub const group_edge_function: i32 = 2430;
pub const group_edge_score_reward: i32 = 2431;
pub const group_edge_gym_pass: i32 = 2432;
pub const group_edge_task_claimed: i32 = 2433;
pub const group_edge_pre_unlock: i32 = 2434;

// GiantSystem: 2440-2449
pub const group_giant_eco_stable: i32 = 2440;
pub const group_giant_eco_status: i32 = 2441;
pub const group_giant_eco_max_claimed: i32 = 2442;
pub const group_giant_node_claimed: i32 = 2443;
pub const group_giant_node_active: i32 = 2444;
pub const group_giant_delivery_count: i32 = 2445;
pub const group_giant_starter: i32 = 2446;

// ---------------------------------------------------------------------------
// Small helpers
// ---------------------------------------------------------------------------
fn clampI32(v: i64) i32 {
    if (v <= 0) return 0;
    if (v >= std.math.maxInt(i32)) return std.math.maxInt(i32);
    return @intCast(v);
}

fn satAdd(a: i32, b: i32) i32 {
    const sum = @as(i64, a) + @as(i64, b);
    return clampI32(sum);
}

fn stateRaw(info: ActivityProgressInfo, activity_id: i32, group: i32, key: i32) i64 {
    return simple_activity2.getValue(info, activity_id, group, key);
}

fn state32(info: ActivityProgressInfo, activity_id: i32, group: i32, key: i32) i32 {
    return clampI32(stateRaw(info, activity_id, group, key));
}

fn slotKey(base: i32, slot: i32) i32 {
    return base * 8 + slot;
}

fn findActivityIdByType(assets: *const Assets, activity_type: pb.ActivityType) i32 {
    const type_int = @intFromEnum(activity_type);
    for (assets.tables.activity.items) |cfg| {
        if (cfg.HideActivity) continue;
        if (cfg.Type == type_int) return cfg.Id;
    }
    return 0;
}

fn buildCondCtx(ctx: simple_activity2.BuildContext) ?condition_eval.Ctx {
    const basic = ctx.basic_comp orelse return null;
    return simple_activity2.buildConditionCtx(
        ctx.assets,
        basic,
        ctx.inventory_comp,
        ctx.quest_comp,
        ctx.side_quest_comp,
        ctx.echo_comp,
    );
}

fn consumeItem(ctx: simple_activity2.Ctx, item_id: i32, count: i32) bool {
    if (item_id <= 0 or count <= 0) return true;
    if (ctx.inventory_comp.info.normalItemCount(item_id) < count) return false;
    const ok = InventoryInfo.consumeNormalItem(&ctx.inventory_comp.info, ctx.alloc.gpa, item_id, count) catch |err| blk: {
        log.err("failed to consume item {d}x{d}: {t}", .{ item_id, count, err });
        break :blk false;
    };
    if (!ok) return false;
    activity_reward.saveInventoryPublic(ctx.alloc, ctx.fs, ctx.inventory_comp) catch |err| {
        log.warn("failed to save inventory after consuming {d}: {t}", .{ item_id, err });
    };
    var updates: std.ArrayList(pb.NormalItem) = .empty;
    updates.append(ctx.alloc.arena, .{
        .Id = item_id,
        .Count = ctx.inventory_comp.info.normalItemCount(item_id),
        .ExpireTime = 0,
    }) catch {};
    if (updates.items.len != 0) {
        ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.NormalItemUpdateNotify{
            .NormalItemList = updates,
            .NoTips = false,
        }) catch |err| {
            log.warn("failed to push item update {d}: {t}", .{ item_id, err });
        };
    }
    return true;
}

fn pushItemUpdates(ctx: simple_activity2.Ctx, updates: []const pb.NormalItem) void {
    if (updates.len == 0) return;
    var list: std.ArrayList(pb.NormalItem) = .empty;
    for (updates) |item| list.append(ctx.alloc.arena, item) catch return;
    ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.NormalItemUpdateNotify{
        .NormalItemList = list,
        .NoTips = false,
    }) catch |err| {
        log.warn("failed to push item updates: {t}", .{err});
    };
}

fn appendRoleSlots(
    arena: std.mem.Allocator,
    info: ActivityProgressInfo,
    activity_id: i32,
    group: i32,
    base_id: i32,
    out: *std.ArrayList(i32),
) !void {
    var slot: i32 = 0;
    while (slot < 6) : (slot += 1) {
        const v = stateRaw(info, activity_id, group, slotKey(base_id, slot));
        if (v > 0 and v <= std.math.maxInt(i32)) {
            try out.append(arena, @intCast(v));
        }
    }
}

// ---------------------------------------------------------------------------
// MowTower (ActivityType.MowTower = 29)
// ---------------------------------------------------------------------------
fn mowLevelIsUnlocked(
    assets: *const Assets,
    info: ActivityProgressInfo,
    activity_id: i32,
    pre_level: i32,
) bool {
    if (pre_level == 0) return true;
    for (assets.tables.mow_tower_levels_re.items) |pre| {
        if (pre.Id != pre_level) continue;
        const pre_score = stateRaw(info, activity_id, group_mow_first_score, pre.Id);
        return pre_score >= @as(i64, @max(pre.PassScore, 1));
    }
    return true;
}

fn mowLevelTargetScore(assets: *const Assets, level_id: i32, pass_score: i32) i32 {
    var target: i32 = @max(pass_score, 1);
    for (assets.tables.mow_tower_reward_re.items) |rr| {
        if (rr.MowTowerLevelsId != level_id) continue;
        if (rr.Score > target) target = rr.Score;
    }
    return target;
}

fn buildMowTowerLevels(
    arena: std.mem.Allocator,
    assets: *const Assets,
    info: ActivityProgressInfo,
    activity_id: i32,
) !std.ArrayList(pb.MowTowerLevelsInfo) {
    var list: std.ArrayList(pb.MowTowerLevelsInfo) = .empty;
    for (assets.tables.mow_tower_levels_re.items) |row| {
        if (row.ActivityId != activity_id) continue;
        const first_score = state32(info, activity_id, group_mow_first_score, row.Id);
        const second_score = state32(info, activity_id, group_mow_second_score, row.Id);
        const total = satAdd(first_score, second_score);

        var rewards: std.ArrayList(pb.MapEntry(i32, pb.MowTowerRewardStatus)) = .empty;
        for (assets.tables.mow_tower_reward_re.items) |rr| {
            if (rr.MowTowerLevelsId != row.Id) continue;
            const claimed = stateRaw(info, activity_id, group_mow_reward_claimed, rr.Id) > 0;
            const status: pb.MowTowerRewardStatus = if (claimed)
                .Rewarded
            else if (total >= rr.Score)
                .CanReward
            else
                .CanNoReward;
            try rewards.append(arena, .{ .key = rr.Id, .value = status });
        }

        var buffs: std.ArrayList(i32) = .empty;
        var slot: i32 = 0;
        while (slot < @max(row.BuffCount, 0)) : (slot += 1) {
            var buff_id = state32(info, activity_id, group_mow_buff, slotKey(row.Id, slot));
            if (buff_id == 0) {
                const ui: usize = @intCast(slot);
                if (ui < row.OptionalBuff.len) buff_id = row.OptionalBuff[ui];
            }
            if (buff_id != 0) try buffs.append(arena, buff_id);
        }

        var first_roles: std.ArrayList(i32) = .empty;
        try appendRoleSlots(arena, info, activity_id, group_mow_first_roles, row.Id, &first_roles);
        var second_roles: std.ArrayList(i32) = .empty;
        try appendRoleSlots(arena, info, activity_id, group_mow_second_roles, row.Id, &second_roles);

        try list.append(arena, .{
            .BabelTowerLevelId = row.Id,
            .UnlockTime = 0,
            .IsUnlock = mowLevelIsUnlocked(assets, info, activity_id, row.PreLevel),
            .FirstScore = first_score,
            .SecondScore = second_score,
            .LevelRewardStatus = rewards,
            .HardLevelBuffs = buffs,
            .FirstRoleSelection = first_roles,
            .SecondRoleSelection = second_roles,
        });
    }
    return list;
}

fn pushMowTowerNotify(ctx: simple_activity2.Ctx, info: ActivityProgressInfo, activity_id: i32) void {
    const levels = buildMowTowerLevels(ctx.alloc.arena, ctx.assets, info, activity_id) catch return;
    if (levels.items.len == 0) return;
    var list: std.ArrayList(pb.ActPb_Iw_) = .empty;
    for (levels.items) |lvl| {
        var reward_entries: std.ArrayList(pb.MapEntry(i32, i32)) = .empty;
        for (lvl.LevelRewardStatus.items) |entry| {
            reward_entries.append(ctx.alloc.arena, .{
                .key = entry.key,
                .value = @intFromEnum(entry.value),
            }) catch return;
        }
        list.append(ctx.alloc.arena, .{
            .F1 = lvl.BabelTowerLevelId,
            .F2 = lvl.UnlockTime,
            .F3 = lvl.IsUnlock,
            .F4 = lvl.FirstScore,
            .F5 = reward_entries,
            .F6 = lvl.HardLevelBuffs,
            .F7 = lvl.FirstRoleSelection,
            .F8 = lvl.SecondRoleSelection,
            .F9 = lvl.SecondScore,
        }) catch return;
    }
    ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.Act16031Notify{ .F13 = list }) catch |err| {
        log.warn("failed to push mow tower notify for {d}: {t}", .{ activity_id, err });
    };
}

fn buildMowTower(ctx: simple_activity2.BuildContext) !pb.MowTowerActivityData {
    const info = simple_activity2.loadInfo(ctx.fs, ctx.allocator, ctx.player_id);
    var result: pb.MowTowerActivityData = .{};
    result.MowTowerLevelsInfo = try buildMowTowerLevels(ctx.allocator, ctx.assets, info, ctx.activity_id);
    return result;
}

pub fn mowTowerClaim(ctx: simple_activity2.Ctx, reward_id: i32) !pb.ErrorCode {
    if (reward_id <= 0) return .RequestParamError;
    var reward_index: ?usize = null;
    for (ctx.assets.tables.mow_tower_reward_re.items, 0..) |row, idx| {
        if (row.Id == reward_id) {
            reward_index = idx;
            break;
        }
    }
    const ridx = reward_index orelse return .RequestParamError;
    const reward = ctx.assets.tables.mow_tower_reward_re.items[ridx];

    var level_index: ?usize = null;
    for (ctx.assets.tables.mow_tower_levels_re.items, 0..) |row, idx| {
        if (row.Id == reward.MowTowerLevelsId) {
            level_index = idx;
            break;
        }
    }
    const lidx = level_index orelse return .RequestParamError;
    const level = ctx.assets.tables.mow_tower_levels_re.items[lidx];
    const activity_id = level.ActivityId;
    const cfg = ctx.assets.tables.activity.getDataById(activity_id) orelse return .RequestParamError;
    if (cfg.Type != @intFromEnum(pb.ActivityType.MowTower)) return .RequestParamError;

    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    if (stateRaw(info, activity_id, group_mow_reward_claimed, reward.Id) > 0) return .RequestParamError;

    const first_score = state32(info, activity_id, group_mow_first_score, level.Id);
    const second_score = state32(info, activity_id, group_mow_second_score, level.Id);
    const total = satAdd(first_score, second_score);
    if (total < reward.Score) return .RequestParamError;

    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, group_mow_reward_claimed, reward.Id, 1);
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .InternalError;
    if (reward.RewardId > 0) {
        activity_reward.grantDropOrLog(ctx.reward(), reward.RewardId, "mow tower reward");
    }
    pushMowTowerNotify(ctx, info, activity_id);
    return .Success;
}

pub fn mowTowerSettle(ctx: simple_activity2.Ctx) !pb.ErrorCode {
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    var changed_ids: std.ArrayList(i32) = .empty;
    const type_int = @intFromEnum(pb.ActivityType.MowTower);
    for (ctx.assets.tables.activity.items) |cfg| {
        if (cfg.HideActivity or cfg.Type != type_int) continue;
        var advanced = false;
        for (ctx.assets.tables.mow_tower_levels_re.items) |row| {
            if (row.ActivityId != cfg.Id) continue;
            if (!mowLevelIsUnlocked(ctx.assets, info, cfg.Id, row.PreLevel)) continue;
            const target = mowLevelTargetScore(ctx.assets, row.Id, row.PassScore);
            if (state32(info, cfg.Id, group_mow_first_score, row.Id) >= target) continue;
            info = try activity_progress.set(ctx.alloc.arena, info, cfg.Id, group_mow_first_score, row.Id, target);
            advanced = true;
            break;
        }
        if (advanced) try changed_ids.append(ctx.alloc.arena, cfg.Id);
    }
    if (changed_ids.items.len == 0) return .Success;
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .InternalError;
    for (changed_ids.items) |aid| pushMowTowerNotify(ctx, info, aid);
    return .Success;
}

// ---------------------------------------------------------------------------
// BossRush (ActivityType.BossRushActivity = 14)
// ---------------------------------------------------------------------------
fn bossLevelIsOpen(
    assets: *const Assets,
    info: ActivityProgressInfo,
    activity_id: i32,
    pre_level: i32,
) bool {
    if (pre_level == 0) return true;
    for (assets.tables.boss_rush_activity.items) |pre| {
        if (pre.Id != pre_level) continue;
        const pre_score = stateRaw(info, activity_id, group_boss_level_score, pre.Id);
        return pre_score >= @as(i64, @max(pre.RewardScore, 1));
    }
    return true;
}

fn bossRushTotalScore(assets: *const Assets, info: ActivityProgressInfo, activity_id: i32) i32 {
    var total: i32 = 0;
    for (assets.tables.boss_rush_activity.items) |row| {
        if (row.ActivityId != activity_id) continue;
        total = satAdd(total, state32(info, activity_id, group_boss_level_score, row.Id));
    }
    return total;
}

fn buildBossRushLevels(
    arena: std.mem.Allocator,
    assets: *const Assets,
    info: ActivityProgressInfo,
    activity_id: i32,
) !std.ArrayList(pb.LevelInfo) {
    var list: std.ArrayList(pb.LevelInfo) = .empty;
    for (assets.tables.boss_rush_activity.items) |row| {
        if (row.ActivityId != activity_id) continue;
        const score = state32(info, activity_id, group_boss_level_score, row.Id);

        var buff_info: std.ArrayList(pb.HardLevelBuffs) = .empty;
        var slot: i32 = 1;
        while (slot <= @max(row.BuffCount, 0)) : (slot += 1) {
            var buff_id = state32(info, activity_id, group_boss_level_buff, slotKey(row.Id, slot));
            if (buff_id == 0) {
                const ui: usize = @intCast(slot - 1);
                if (ui < row.OptionalBuff.len) buff_id = row.OptionalBuff[ui];
            }
            const st: ?pb.BossRushBuffSelectionStatus = if (buff_id != 0) .BuffSelected else .BuffEmpty;
            try buff_info.append(arena, .{ .BuffId = buff_id, .Slot = slot, .State = st });
        }

        var select_score_buffs: std.ArrayList(i32) = .empty;
        var sb_slot: i32 = 0;
        while (sb_slot < 4) : (sb_slot += 1) {
            const buff_id = state32(info, activity_id, group_boss_level_score_buff, slotKey(row.Id, sb_slot));
            if (buff_id != 0) try select_score_buffs.append(arena, buff_id);
        }

        var score_reward_status: std.ArrayList(pb.BossRushRewardClaimStatus) = .empty;
        for (row.LevelScoreRewardList, 0..) |entry, sub_idx| {
            const key = slotKey(row.Id, @intCast(sub_idx));
            const claimed = stateRaw(info, activity_id, group_boss_level_score_claimed, key) > 0;
            const status: pb.BossRushRewardClaimStatus = if (claimed)
                .Claimed
            else if (score >= entry.Item1)
                .Claimable
            else
                .Incomplete;
            try score_reward_status.append(arena, status);
        }

        var level_reward_status: ?pb.BossRushRewardClaimStatus = null;
        if (row.RewardId > 0) {
            if (stateRaw(info, activity_id, group_boss_level_claimed, row.Id) > 0) {
                level_reward_status = .Claimed;
            } else if (score >= row.RewardScore) {
                level_reward_status = .Claimable;
            } else {
                level_reward_status = .Incomplete;
            }
        }

        try list.append(arena, .{
            .InstId = row.InstId,
            .StartTime = 0,
            .IsOpen = bossLevelIsOpen(assets, info, activity_id, row.PreLevel),
            .Score = score,
            .RoleInfo = .empty,
            .BuffInfo = buff_info,
            .LevelRewardClaimStatus = level_reward_status,
            .SelectScoreBuffs = select_score_buffs,
            .LevelScoreRewardStatus = score_reward_status,
        });
    }
    return list;
}

fn buildBossRushScores(
    arena: std.mem.Allocator,
    assets: *const Assets,
    info: ActivityProgressInfo,
    activity_id: i32,
    total_score: i32,
) !std.ArrayList(pb.BossRushScoreRewardData) {
    var list: std.ArrayList(pb.BossRushScoreRewardData) = .empty;
    for (assets.tables.boss_rush_score.items) |row| {
        const claimed = stateRaw(info, activity_id, group_boss_score_claimed, row.Id) > 0;
        const status: ?pb.BossRushRewardClaimStatus = if (claimed)
            .Claimed
        else if (total_score >= row.Score)
            .Claimable
        else
            .Incomplete;
        try list.append(arena, .{ .RewardDataId = row.Id, .State = status });
    }
    return list;
}

fn buildBossRushTasks(
    arena: std.mem.Allocator,
    assets: *const Assets,
    info: ActivityProgressInfo,
    activity_id: i32,
) !std.ArrayList(pb.ActivityTask) {
    var list: std.ArrayList(pb.ActivityTask) = .empty;
    for (assets.tables.boss_rush_task_config.items) |row| {
        if (row.ActivityId != activity_id) continue;
        const claimed = stateRaw(info, activity_id, group_boss_task_claimed, row.TaskId) > 0;
        try list.append(arena, .{
            .Id = row.TaskId,
            .Current = 1,
            .Target = 1,
            .Status = if (claimed) .ActivityTaskTaken else .ActivityTaskFinish,
        });
    }
    return list;
}

fn buildBossRush(ctx: simple_activity2.BuildContext) !pb.BossRushActivityData {
    const info = simple_activity2.loadInfo(ctx.fs, ctx.allocator, ctx.player_id);
    var result: pb.BossRushActivityData = .{};
    const total = bossRushTotalScore(ctx.assets, info, ctx.activity_id);
    result.LevelDetailInfo = try buildBossRushLevels(ctx.allocator, ctx.assets, info, ctx.activity_id);
    result.RewardInfo = try buildBossRushScores(ctx.allocator, ctx.assets, info, ctx.activity_id, total);
    result.TaskProgressReward = try buildBossRushTasks(ctx.allocator, ctx.assets, info, ctx.activity_id);
    for (info.entries) |entry| {
        if (entry.activity_id != ctx.activity_id) continue;
        if (entry.group == group_boss_unlocked_buff and entry.value > 0) {
            try result.UnlockedBuffIndices.append(ctx.allocator, clampI32(entry.value));
        }
    }
    return result;
}

fn pushBossRushNotify(ctx: simple_activity2.Ctx, info: ActivityProgressInfo, activity_id: i32) void {
    const total = bossRushTotalScore(ctx.assets, info, activity_id);
    const levels = buildBossRushLevels(ctx.alloc.arena, ctx.assets, info, activity_id) catch return;
    const rewards = buildBossRushScores(ctx.alloc.arena, ctx.assets, info, activity_id, total) catch return;

    var rks: std.ArrayList(pb.ActPb_Rks) = .empty;
    for (rewards.items) |reward| {
        rks.append(ctx.alloc.arena, .{
            .F1 = reward.RewardDataId,
            .F2 = @intFromEnum(reward.State orelse .Incomplete),
        }) catch return;
    }

    var lks: std.ArrayList(pb.ActPb_Lks) = .empty;
    for (levels.items) |lvl| {
        var dks: std.ArrayList(pb.ActPb_Dks) = .empty;
        for (lvl.BuffInfo.items) |b| {
            dks.append(ctx.alloc.arena, .{
                .F1 = b.BuffId,
                .F2 = b.Slot,
                .F3 = @intFromEnum(b.State orelse .BuffEmpty),
            }) catch return;
        }
        var yms: std.ArrayList(i32) = .empty;
        for (lvl.LevelScoreRewardStatus.items) |st| {
            yms.append(ctx.alloc.arena, @intFromEnum(st)) catch return;
        }
        lks.append(ctx.alloc.arena, .{
            .F1 = lvl.InstId,
            .F2 = lvl.StartTime,
            .F3 = lvl.IsOpen,
            .F4 = lvl.Score,
            .F5 = lvl.RoleInfo,
            .F6 = dks,
            .F7 = if (lvl.LevelRewardClaimStatus) |st| @intFromEnum(st) else 0,
            .F8 = lvl.SelectScoreBuffs,
            .F9 = yms,
        }) catch return;
    }

    var mms: std.ArrayList(i32) = .empty;
    for (info.entries) |entry| {
        if (entry.activity_id != activity_id) continue;
        if (entry.group == group_boss_unlocked_buff and entry.value > 0) {
            mms.append(ctx.alloc.arena, clampI32(entry.value)) catch return;
        }
    }

    ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.Act28132Notify{
        .F4 = rks,
        .F8 = activity_id,
        .F9 = lks,
        .F14 = mms,
    }) catch |err| {
        log.warn("failed to push boss rush notify for {d}: {t}", .{ activity_id, err });
    };
}

fn pushBossRushTaskNotify(ctx: simple_activity2.Ctx, info: ActivityProgressInfo, activity_id: i32) void {
    const tasks = buildBossRushTasks(ctx.alloc.arena, ctx.assets, info, activity_id) catch return;
    if (tasks.items.len == 0) return;
    ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.Act28139Notify{ .F9 = tasks }) catch |err| {
        log.warn("failed to push boss rush task notify for {d}: {t}", .{ activity_id, err });
    };
}

pub fn bossRushClaimTasks(
    ctx: simple_activity2.Ctx,
    activity_id: i32,
    task_ids: []const i32,
) !pb.ErrorCode {
    if (activity_id <= 0 or task_ids.len == 0) return .RequestParamError;
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    var drops: std.ArrayList(i32) = .empty;
    for (task_ids) |task_id| {
        if (task_id <= 0) return .RequestParamError;
        var found: ?usize = null;
        for (ctx.assets.tables.boss_rush_task_config.items, 0..) |row, idx| {
            if (row.TaskId == task_id and row.ActivityId == activity_id) {
                found = idx;
                break;
            }
        }
        const idx = found orelse return .RequestParamError;
        if (stateRaw(info, activity_id, group_boss_task_claimed, task_id) > 0) return .RequestParamError;
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, group_boss_task_claimed, task_id, 1);
        const drop_id = ctx.assets.tables.boss_rush_task_config.items[idx].DropId;
        if (drop_id > 0) try drops.append(ctx.alloc.arena, drop_id);
    }
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .InternalError;
    for (drops.items) |drop_id| {
        activity_reward.grantDropOrLog(ctx.reward(), drop_id, "boss rush task");
    }
    pushBossRushTaskNotify(ctx, info, activity_id);
    return .Success;
}

pub fn bossRushSettle(ctx: simple_activity2.Ctx) !pb.ErrorCode {
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    var changed_ids: std.ArrayList(i32) = .empty;
    const type_int = @intFromEnum(pb.ActivityType.BossRushActivity);
    for (ctx.assets.tables.activity.items) |cfg| {
        if (cfg.HideActivity or cfg.Type != type_int) continue;
        var advanced = false;
        for (ctx.assets.tables.boss_rush_activity.items) |row| {
            if (row.ActivityId != cfg.Id) continue;
            if (!bossLevelIsOpen(ctx.assets, info, cfg.Id, row.PreLevel)) continue;
            var target: i32 = @max(row.RewardScore, 1);
            for (row.LevelScoreRewardList) |entry| {
                if (entry.Item1 > target) target = entry.Item1;
            }
            if (state32(info, cfg.Id, group_boss_level_score, row.Id) >= target) continue;
            info = try activity_progress.set(ctx.alloc.arena, info, cfg.Id, group_boss_level_score, row.Id, target);
            advanced = true;
            break;
        }
        if (advanced) try changed_ids.append(ctx.alloc.arena, cfg.Id);
    }
    if (changed_ids.items.len == 0) return .Success;
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .InternalError;
    for (changed_ids.items) |aid| pushBossRushNotify(ctx, info, aid);
    return .Success;
}

pub fn bossRushClaimScoreReward(
    ctx: simple_activity2.Ctx,
    activity_id_req: i32,
    reward_id: i32,
) !pb.ErrorCode {
    if (reward_id <= 0) return .RequestParamError;
    var activity_id = activity_id_req;
    const type_int = @intFromEnum(pb.ActivityType.BossRushActivity);
    var activity_ok = false;
    if (activity_id > 0) {
        if (ctx.assets.tables.activity.getDataById(activity_id)) |cfg| {
            activity_ok = !cfg.HideActivity and cfg.Type == type_int;
        }
    }
    if (!activity_ok) {
        activity_id = findActivityIdByType(ctx.assets, .BossRushActivity);
        if (activity_id <= 0) return .RequestParamError;
    }

    var score_index: ?usize = null;
    for (ctx.assets.tables.boss_rush_score.items, 0..) |row, idx| {
        if (row.Id == reward_id) {
            score_index = idx;
            break;
        }
    }
    const sidx = score_index orelse return .RequestParamError;
    const score_row = ctx.assets.tables.boss_rush_score.items[sidx];

    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    if (stateRaw(info, activity_id, group_boss_score_claimed, score_row.Id) > 0) return .RequestParamError;
    const total = bossRushTotalScore(ctx.assets, info, activity_id);
    if (total < score_row.Score) return .RequestParamError;

    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, group_boss_score_claimed, score_row.Id, 1);
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .InternalError;
    if (score_row.RewardId > 0) {
        activity_reward.grantDropOrLog(ctx.reward(), score_row.RewardId, "boss rush score reward");
    }
    pushBossRushNotify(ctx, info, activity_id);
    return .Success;
}

pub fn bossRushClaimLevelReward(
    ctx: simple_activity2.Ctx,
    level_row_id: i32,
    index: i32,
) !pb.ErrorCode {
    if (level_row_id <= 0 or index < 0) return .RequestParamError;
    var level_index: ?usize = null;
    for (ctx.assets.tables.boss_rush_activity.items, 0..) |row, idx| {
        if (row.Id == level_row_id) {
            level_index = idx;
            break;
        }
    }
    const lidx = level_index orelse return .RequestParamError;
    const row = ctx.assets.tables.boss_rush_activity.items[lidx];
    const activity_id = row.ActivityId;
    const cfg = ctx.assets.tables.activity.getDataById(activity_id) orelse return .RequestParamError;
    if (cfg.Type != @intFromEnum(pb.ActivityType.BossRushActivity)) return .RequestParamError;

    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    const score = state32(info, activity_id, group_boss_level_score, row.Id);

    if (index < @as(i32, @intCast(row.LevelScoreRewardList.len))) {
        const entry = row.LevelScoreRewardList[@intCast(index)];
        const key = slotKey(row.Id, index);
        if (stateRaw(info, activity_id, group_boss_level_score_claimed, key) > 0) return .RequestParamError;
        if (score < entry.Item1) return .RequestParamError;
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, group_boss_level_score_claimed, key, 1);
        if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .InternalError;
        if (entry.Item2 > 0) {
            activity_reward.grantDropOrLog(ctx.reward(), entry.Item2, "boss rush level score reward");
        }
        pushBossRushNotify(ctx, info, activity_id);
        return .Success;
    }

    if (index == 0 and row.RewardId > 0) {
        if (stateRaw(info, activity_id, group_boss_level_claimed, row.Id) > 0) return .RequestParamError;
        if (score < row.RewardScore) return .RequestParamError;
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, group_boss_level_claimed, row.Id, 1);
        if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .InternalError;
        activity_reward.grantDropOrLog(ctx.reward(), row.RewardId, "boss rush level reward");
        pushBossRushNotify(ctx, info, activity_id);
        return .Success;
    }
    return .RequestParamError;
}

pub const BossRushBuffResult = struct {
    code: pb.ErrorCode = .Success,
    indices: std.ArrayList(i32) = .empty,
};

/// 29389 carries no activity or level id, so the level in play is the boss-rush
/// instance the player is inside. Its `OptionalBuff` pool is what the client
/// renders one item per entry (`BossRushBuffSelectInGameItem.RefreshItem` looks
/// each id up in BossRushBuff by Id), and `BuffCount` is how many of them this
/// level hands out.
fn bossRushLevelInPlay(
    assets: *const Assets,
    dungeon_comp: ?*const PlayerDungeonComponent,
) ?Assets.DataTables.BossRushActivity {
    const comp = dungeon_comp orelse return null;
    const inst_id = comp.info.current_instance_id;
    if (inst_id <= 0) return null;
    for (assets.tables.boss_rush_activity.items) |row| {
        if (row.InstId == inst_id) return row;
    }
    return null;
}

fn bossRushBuffOfferCount(row: Assets.DataTables.BossRushActivity) usize {
    if (row.OptionalBuff.len == 0) return 0;
    const want: usize = if (row.BuffCount > 0) @intCast(row.BuffCount) else 1;
    return @min(want, row.OptionalBuff.len);
}

pub fn bossRushRefreshBuffs(ctx: simple_activity2.Ctx) !BossRushBuffResult {
    var result: BossRushBuffResult = .{};
    const row = bossRushLevelInPlay(ctx.assets, ctx.dungeon_comp) orelse return result;
    const count = bossRushBuffOfferCount(row);
    if (count == 0) return result;

    // Every entry must be a real BossRushBuff id: the client looks each one up
    // and dereferences it (BossRushBuffSelectInGameItem.RefreshItem), so a zero
    // placeholder crashes the panel. A filled slot shows the pick that was made;
    // an open slot shows the pool entry the client would select for that slot.
    const info_offer = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    var slot: usize = 0;
    while (slot < count) : (slot += 1) {
        const stored = state32(info_offer, row.ActivityId, group_boss_level_buff, slotKey(row.Id, @intCast(slot)));
        var buff_id = row.OptionalBuff[slot];
        if (stored > 0 and ctx.assets.tables.boss_rush_buff.getDataById(stored) != null) {
            buff_id = stored;
        }
        try result.indices.append(ctx.alloc.arena, buff_id);
    }
    return result;}

pub fn bossRushChooseBuff(ctx: simple_activity2.Ctx, index: i32) !pb.ErrorCode {
    if (index < 0) return .RequestParamError;
    const row = bossRushLevelInPlay(ctx.assets, ctx.dungeon_comp) orelse {
        // Outside a boss-rush instance there is no level to validate the pick
        // against, and nothing in the client reads a stored pick back here,
        // so an otherwise well-formed request is accepted as a no-op.
        return .Success;
    };

    const count = bossRushBuffOfferCount(row);
    if (@as(usize, @intCast(index)) >= count) return .RequestParamError;

    const buff_id = row.OptionalBuff[@intCast(index)];
    if (ctx.assets.tables.boss_rush_buff.getDataById(buff_id) == null) return .RequestParamError;

    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    info = activity_progress.set(
        ctx.alloc.arena,
        info,
        row.ActivityId,
        group_boss_level_buff,
        slotKey(row.Id, index),
        buff_id,
    ) catch return .InternalError;
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .InternalError;
    return .Success;
}

// ---------------------------------------------------------------------------
// MotorFight (ActivityType.MotorFight = 78)
// ---------------------------------------------------------------------------
fn motorLevelUnlocked(
    info: ActivityProgressInfo,
    activity_id: i32,
    pre_ids: []const i32,
) bool {
    if (pre_ids.len == 0) return true;
    for (pre_ids) |pre_id| {
        if (pre_id <= 0) continue;
        if (stateRaw(info, activity_id, group_motor_cleared, pre_id) <= 0) return false;
    }
    return true;
}

fn motorDefaultRoleId(assets: *const Assets, activity_id: i32) i32 {
    for (assets.tables.motor_fight_role.items) |row| {
        if (row.ActivityId != activity_id) continue;
        return row.Id;
    }
    return 1001;
}

fn motorTalentPrecondition(
    cond_ctx: ?condition_eval.Ctx,
    unlock_condition: i32,
) bool {
    if (unlock_condition <= 0) return true;
    const cc = cond_ctx orelse return false;
    return condition_eval.evaluateGroup(cc, unlock_condition);
}

fn buildMotorFightTasksList(
    arena: std.mem.Allocator,
    assets: *const Assets,
    info: ActivityProgressInfo,
    activity_id: i32,
) !std.ArrayList(pb.ConditionTask) {
    var list: std.ArrayList(pb.ConditionTask) = .empty;
    for (assets.tables.motor_fight_task.items) |row| {
        if (row.ActivityId != activity_id) continue;
        const claimed = stateRaw(info, activity_id, group_motor_task_claimed, row.Id) > 0;
        try list.append(arena, .{
            .Id = row.Id,
            .Current = 1,
            .Target = 1,
            .Status = if (claimed) .ConditionTaskTaken else .ConditionTaskFinish,
        });
    }
    return list;
}

fn buildMotorFightTalents(
    arena: std.mem.Allocator,
    assets: *const Assets,
    info: ActivityProgressInfo,
    activity_id: i32,
    cond_ctx: ?condition_eval.Ctx,
) !std.ArrayList(pb.MotorFightTalentPb) {
    var list: std.ArrayList(pb.MotorFightTalentPb) = .empty;
    for (assets.tables.motor_fight_talent.items) |row| {
        if (row.ActivityId != activity_id) continue;
        const unlocked = stateRaw(info, activity_id, group_motor_talent_unlocked, row.Id) > 0;
        try list.append(arena, .{
            .Id = row.Id,
            .Unlock = motorTalentPrecondition(cond_ctx, row.UnlockCondition),
            .InUse = unlocked,
        });
    }
    return list;
}

fn buildMotorFight(ctx: simple_activity2.BuildContext) !pb.MotorFightActivityPb {
    const info = simple_activity2.loadInfo(ctx.fs, ctx.allocator, ctx.player_id);
    const cond_ctx = buildCondCtx(ctx);
    var result: pb.MotorFightActivityPb = .{};

    for (ctx.assets.tables.motor_fight_level.items) |row| {
        if (row.ActivityId != ctx.activity_id) continue;
        const cleared = stateRaw(info, ctx.activity_id, group_motor_cleared, row.Id) > 0;
        try result.MotorFightLevelPb.append(ctx.allocator, .{
            .LevelId = row.Id,
            .OpenTime = 0,
            .Cleared = cleared,
            .BestScore = state32(info, ctx.activity_id, group_motor_best_score, row.Id),
            .LastRoleId = state32(info, ctx.activity_id, group_motor_last_role, row.Id),
        });
    }

    result.Task = try buildMotorFightTasksList(ctx.allocator, ctx.assets, info, ctx.activity_id);
    result.TalentTree = .{ .Talent = try buildMotorFightTalents(ctx.allocator, ctx.assets, info, ctx.activity_id, cond_ctx) };

    for (ctx.assets.tables.motor_fight_item.items) |row| {
        if (row.ActivityId != ctx.activity_id) continue;
        var unlocked = stateRaw(info, ctx.activity_id, group_motor_item_unlocked, row.Id) > 0;
        if (!unlocked and row.UnlockCondition > 0) {
            if (cond_ctx) |cc| unlocked = condition_eval.evaluateGroup(cc, row.UnlockCondition);
        }
        if (unlocked) try result.UnlockedItem.append(ctx.allocator, row.Id);
    }

    for (ctx.assets.tables.motor_fight_role.items) |row| {
        if (row.ActivityId != ctx.activity_id) continue;
        var unlocked = stateRaw(info, ctx.activity_id, group_motor_role_unlocked, row.Id) > 0;
        if (!unlocked and row.UnlockCondition > 0) {
            if (cond_ctx) |cc| unlocked = condition_eval.evaluateGroup(cc, row.UnlockCondition);
        }
        if (unlocked) try result.UnlockedRole.append(ctx.allocator, row.Id);
    }

    return result;
}

fn pushMotorTalentNotify(ctx: simple_activity2.Ctx, info: ActivityProgressInfo, activity_id: i32) void {
    const cond_ctx = ctx.conditionCtx();
    const talents = buildMotorFightTalents(ctx.alloc.arena, ctx.assets, info, activity_id, cond_ctx) catch return;
    if (talents.items.len == 0) return;
    var list: std.ArrayList(pb.ActPb_yxf) = .empty;
    for (talents.items) |t| {
        list.append(ctx.alloc.arena, .{ .F1 = t.Id, .F3 = t.Unlock, .F4 = t.InUse }) catch return;
    }
    ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.Act21599Notify{ .F1 = list }) catch |err| {
        log.warn("failed to push motor fight talent notify: {t}", .{err});
    };
}

fn pushMotorTaskNotify(ctx: simple_activity2.Ctx, info: ActivityProgressInfo, activity_id: i32) void {
    const tasks = buildMotorFightTasksList(ctx.alloc.arena, ctx.assets, info, activity_id) catch return;
    if (tasks.items.len == 0) return;
    ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.Act28108Notify{ .F5 = tasks }) catch |err| {
        log.warn("failed to push motor fight task notify: {t}", .{err});
    };
}

pub const MotorFightSettleResult = struct {
    code: pb.ErrorCode = .Success,
    win: bool = false,
    xgg: pb.ActPb_xgg = .{},
    now: i64 = 0,
};

pub fn motorFightSettle(ctx: simple_activity2.Ctx) !MotorFightSettleResult {
    const now = simple_activity2.nowSeconds(ctx.io);
    const activity_id = findActivityIdByType(ctx.assets, .MotorFight);
    if (activity_id <= 0) return .{ .code = .RequestParamError, .now = now };

    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    var target_id: i32 = 0;
    var first_any: i32 = 0;
    for (ctx.assets.tables.motor_fight_level.items) |row| {
        if (row.ActivityId != activity_id) continue;
        if (first_any == 0) first_any = row.Id;
        if (!motorLevelUnlocked(info, activity_id, row.PreId)) continue;
        if (stateRaw(info, activity_id, group_motor_cleared, row.Id) > 0) continue;
        target_id = row.Id;
        break;
    }
    if (target_id == 0) target_id = first_any;
    if (target_id == 0) return .{ .code = .RequestParamError, .now = now };

    var was_cleared = false;
    var reward_id: i32 = 0;
    for (ctx.assets.tables.motor_fight_level.items) |row| {
        if (row.Id != target_id or row.ActivityId != activity_id) continue;
        was_cleared = stateRaw(info, activity_id, group_motor_cleared, row.Id) > 0;
        reward_id = row.RewardId;
        break;
    }

    var score: i32 = 1000;
    var wave_num: i32 = 1;
    for (ctx.assets.tables.motor_fight_main_level.items) |main_row| {
        if (main_row.LevelId != target_id) continue;
        score = @max(@max(main_row.BigScore, 100) * 2, 1000);
        wave_num = @max(@as(i32, @intCast(main_row.SubLevels.len)), 1);
        break;
    }
    const prev_best = state32(info, activity_id, group_motor_best_score, target_id);
    if (score < prev_best) score = prev_best;
    const role_id = motorDefaultRoleId(ctx.assets, activity_id);

    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, group_motor_best_score, target_id, score);
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, group_motor_cleared, target_id, 1);
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, group_motor_last_role, target_id, role_id);
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) {
        return .{ .code = .InternalError, .now = now };
    }
    if (!was_cleared and reward_id > 0) {
        activity_reward.grantDropOrLog(ctx.reward(), reward_id, "motor fight level");
    }

    return .{
        .code = .Success,
        .win = true,
        .now = now,
        .xgg = .{
            .F1 = target_id,
            .F3 = wave_num,
            .F4 = role_id,
            .F5 = .empty,
            .F6 = score,
            .F7 = null,
            .F8 = 0,
            .F9 = 0,
        },
    };
}

pub const MotorFightSavedResult = struct {
    code: pb.ErrorCode = .Success,
    has: bool = false,
    exf: pb.ActPb_Exf = .{},
};

pub fn motorFightLastSaved(ctx: simple_activity2.Ctx) !MotorFightSavedResult {
    const activity_id = findActivityIdByType(ctx.assets, .MotorFight);
    if (activity_id <= 0) return .{ .code = .RequestParamError };
    const info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    if (stateRaw(info, activity_id, group_motor_saved, 0) <= 0) return .{ .has = false };
    return .{
        .has = true,
        .exf = .{
            .F1 = state32(info, activity_id, group_motor_saved, 1),
            .F2 = stateRaw(info, activity_id, group_motor_saved, 2),
            .F3 = state32(info, activity_id, group_motor_saved, 3),
        },
    };
}

pub fn motorFightUnlockTalent(ctx: simple_activity2.Ctx, talent_id: i32) !pb.ErrorCode {
    if (talent_id <= 0) return .RequestParamError;
    const activity_id = findActivityIdByType(ctx.assets, .MotorFight);
    if (activity_id <= 0) return .RequestParamError;

    var talent_index: ?usize = null;
    for (ctx.assets.tables.motor_fight_talent.items, 0..) |row, idx| {
        if (row.Id == talent_id and row.ActivityId == activity_id) {
            talent_index = idx;
            break;
        }
    }
    const tidx = talent_index orelse return .RequestParamError;
    const trow = ctx.assets.tables.motor_fight_talent.items[tidx];

    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    if (stateRaw(info, activity_id, group_motor_talent_unlocked, talent_id) > 0) return .RequestParamError;
    for (trow.PreNode) |pre_id| {
        if (stateRaw(info, activity_id, group_motor_talent_unlocked, pre_id) <= 0) return .RequestParamError;
    }
    if (trow.UnlockCondition > 0) {
        if (!condition_eval.evaluateGroup(ctx.conditionCtx(), trow.UnlockCondition)) return .RequestParamError;
    }

    var coin_item: i32 = 0;
    for (ctx.assets.tables.motor_fight_activity.items) |arow| {
        if (arow.ActivityId != activity_id) continue;
        coin_item = arow.TalentTreeItemId;
        break;
    }
    if (trow.Consume > 0) {
        if (coin_item <= 0) return .RequestParamError;
        if (ctx.inventory_comp.info.normalItemCount(coin_item) < trow.Consume) return .RequestParamError;
    }

    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, group_motor_talent_unlocked, talent_id, 1);
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .InternalError;
    if (trow.Consume > 0 and coin_item > 0) {
        _ = consumeItem(ctx, coin_item, trow.Consume);
    }
    pushMotorTalentNotify(ctx, info, activity_id);
    return .Success;
}

pub fn motorFightClaimTasks(ctx: simple_activity2.Ctx, task_ids: []const i32) !pb.ErrorCode {
    if (task_ids.len == 0) return .RequestParamError;
    const activity_id = findActivityIdByType(ctx.assets, .MotorFight);
    if (activity_id <= 0) return .RequestParamError;
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    var drops: std.ArrayList(i32) = .empty;
    for (task_ids) |task_id| {
        if (task_id <= 0) return .RequestParamError;
        var found: ?usize = null;
        for (ctx.assets.tables.motor_fight_task.items, 0..) |row, idx| {
            if (row.Id == task_id and row.ActivityId == activity_id) {
                found = idx;
                break;
            }
        }
        const idx = found orelse return .RequestParamError;
        if (stateRaw(info, activity_id, group_motor_task_claimed, task_id) > 0) return .RequestParamError;
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, group_motor_task_claimed, task_id, 1);
        const drop_id = ctx.assets.tables.motor_fight_task.items[idx].DropId;
        if (drop_id > 0) try drops.append(ctx.alloc.arena, drop_id);
    }
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .InternalError;
    for (drops.items) |drop_id| {
        activity_reward.grantDropOrLog(ctx.reward(), drop_id, "motor fight task");
    }
    pushMotorTaskNotify(ctx, info, activity_id);
    return .Success;
}

pub fn motorFightSelfRank(ctx: simple_activity2.Ctx) !?pb.ActPb_Sxf {
    const activity_id = findActivityIdByType(ctx.assets, .MotorFight);
    if (activity_id <= 0) return null;
    const info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    var best_score: i32 = 0;
    var best_level: i32 = 0;
    for (ctx.assets.tables.motor_fight_level.items) |row| {
        if (row.ActivityId != activity_id) continue;
        const score = state32(info, activity_id, group_motor_best_score, row.Id);
        if (score > best_score) {
            best_score = score;
            best_level = row.Id;
        }
    }
    if (best_score <= 0) return null;
    var wave_num: i32 = 1;
    for (ctx.assets.tables.motor_fight_main_level.items) |main_row| {
        if (main_row.LevelId != best_level) continue;
        wave_num = @max(@as(i32, @intCast(main_row.SubLevels.len)), 1);
        break;
    }
    const role_id = motorDefaultRoleId(ctx.assets, activity_id);
    const name = ctx.basic_comp.info.attributes.name;
    return .{
        .F1 = 1,
        .F2 = name,
        .F3 = .{
            .F1 = best_level,
            .F3 = wave_num,
            .F4 = role_id,
            .F5 = .empty,
            .F6 = best_score,
            .F7 = null,
            .F8 = 0,
            .F9 = 0,
        },
    };
}

// ---------------------------------------------------------------------------
// EdgeRunner (ActivityType.EdgeRunnerActivity = 100)
// ---------------------------------------------------------------------------
fn buildEdgeRunner(ctx: simple_activity2.BuildContext) !pb.EdgeRunnerActivityInfo {
    const info = simple_activity2.loadInfo(ctx.fs, ctx.allocator, ctx.player_id);
    const cond_ctx = buildCondCtx(ctx);
    const activity_id = ctx.activity_id;
    var result: pb.EdgeRunnerActivityInfo = .{};

    for (info.entries) |entry| {
        if (entry.activity_id != activity_id) continue;
        if (entry.group == group_edge_function and entry.value > 0 and entry.key > 0) {
            try result.EdgeRunnerFunctionIds.append(ctx.allocator, entry.key);
        }
    }
    result.RewardScoreId = state32(info, activity_id, group_edge_score_reward, 0);

    for (ctx.assets.tables.edge_runner_lord_gym.items) |row| {
        if (row.ActivityId != activity_id) continue;
        const pass_time = stateRaw(info, activity_id, group_edge_gym_pass, row.Id);
        if (pass_time > 0) {
            try result.EdgeRunnerLordGymPassRecords.append(ctx.allocator, .{
                .LoadGymId = row.Id,
                .PassTime = clampI32(pass_time),
            });
        }
    }

    for (ctx.assets.tables.edge_runner_reward.items) |row| {
        if (row.ActivityId != activity_id) continue;
        const claimed = stateRaw(info, activity_id, group_edge_task_claimed, row.Id) > 0;
        var done = row.ConditionGroup <= 0;
        if (!done and !claimed) {
            if (cond_ctx) |cc| done = condition_eval.evaluateGroup(cc, row.ConditionGroup);
        }
        const status: pb.ConditionTaskState = if (claimed)
            .ConditionTaskTaken
        else if (done)
            .ConditionTaskFinish
        else
            .ConditionTaskRunning;
        try result.ConditionTasks.append(ctx.allocator, .{
            .Id = row.Id,
            .Current = if (done or claimed) @as(i32, 1) else @as(i32, 0),
            .Target = 1,
            .Status = status,
        });
    }

    for (info.entries) |entry| {
        if (entry.activity_id != activity_id) continue;
        if (entry.group == group_edge_pre_unlock and entry.value > 0 and entry.key > 0) {
            try result.PreUnlockIds.append(ctx.allocator, entry.key);
        }
    }
    return result;
}

pub fn edgeRunnerClaimScore(ctx: simple_activity2.Ctx, reward_id: i32) !pb.ErrorCode {
    if (reward_id <= 0) return .RequestParamError;
    var found: ?usize = null;
    for (ctx.assets.tables.edge_runner_score_reward.items, 0..) |row, idx| {
        if (row.Id == reward_id) {
            found = idx;
            break;
        }
    }
    if (found == null) {
        for (ctx.assets.tables.edge_runner_score_reward.items, 0..) |row, idx| {
            if (row.Index == reward_id) {
                found = idx;
                break;
            }
        }
    }
    const idx = found orelse return .RequestParamError;
    const row = ctx.assets.tables.edge_runner_score_reward.items[idx];
    const activity_id = row.Activity;
    const er_row = ctx.assets.tables.edge_runner.getDataById(activity_id) orelse return .RequestParamError;
    _ = ctx.assets.tables.activity.getDataById(activity_id) orelse return .RequestParamError;

    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    if (stateRaw(info, activity_id, group_edge_score_reward, 0) == row.Id) return .RequestParamError;
    if (er_row.ScoreItemId > 0) {
        if (ctx.inventory_comp.info.normalItemCount(er_row.ScoreItemId) < row.Score) return .RequestParamError;
    }

    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, group_edge_score_reward, 0, row.Id);
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .InternalError;
    if (row.DropId > 0) {
        activity_reward.grantDropOrLog(ctx.reward(), row.DropId, "edge runner score reward");
    }
    return .Success;
}

pub fn edgeRunnerClaimTasks(
    ctx: simple_activity2.Ctx,
    activity_id_req: i32,
    task_ids: []const i32,
) !pb.ErrorCode {
    if (task_ids.len == 0) return .RequestParamError;
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    var drops: std.ArrayList(i32) = .empty;
    for (task_ids) |task_id| {
        if (task_id <= 0) return .RequestParamError;
        var found: ?usize = null;
        for (ctx.assets.tables.edge_runner_reward.items, 0..) |row, idx| {
            if (row.Id == task_id) {
                found = idx;
                break;
            }
        }
        const idx = found orelse return .RequestParamError;
        const row = ctx.assets.tables.edge_runner_reward.items[idx];
        if (activity_id_req > 0 and row.ActivityId != activity_id_req) return .RequestParamError;
        const activity_id = row.ActivityId;
        if (activity_id <= 0) return .RequestParamError;
        if (stateRaw(info, activity_id, group_edge_task_claimed, row.Id) > 0) return .RequestParamError;
        if (row.ConditionGroup > 0) {
            if (!condition_eval.evaluateGroup(ctx.conditionCtx(), row.ConditionGroup)) return .RequestParamError;
        }
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, group_edge_task_claimed, row.Id, 1);
        if (row.DropId > 0) try drops.append(ctx.alloc.arena, row.DropId);
    }
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .InternalError;
    for (drops.items) |drop_id| {
        activity_reward.grantDropOrLog(ctx.reward(), drop_id, "edge runner task reward");
    }
    return .Success;
}

pub fn edgeRunnerPreOpenFunction(ctx: simple_activity2.Ctx, function_id: i32) !pb.ErrorCode {
    if (function_id <= 0) return .RequestParamError;
    const activity_id = findActivityIdByType(ctx.assets, .EdgeRunnerActivity);
    if (activity_id <= 0) return .RequestParamError;
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, group_edge_function, function_id, 1);
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .InternalError;
    return .Success;
}

// ---------------------------------------------------------------------------
// GiantSystemActivity (ActivityType.GiantSystemActivity = 118)
// ---------------------------------------------------------------------------
fn giantLevelFor(row: Assets.DataTables.GiantDeliveryReward, stable: i32) i32 {
    for (row.Goal, 0..) |goal, idx| {
        if (stable < goal) return @intCast(idx + 1);
    }
    return @intCast(row.Goal.len + 1);
}

fn giantStatusFor(row: Assets.DataTables.GiantDeliveryReward, stable: i32, max_claimed: bool) i32 {
    if (max_claimed) return 3;
    if (stable >= @max(row.MaxStableValue, 1)) return 2;
    if (giantLevelFor(row, stable) >= @as(i32, @intCast(row.Goal.len)) + 1) return 2;
    if (row.UnlockCondition > 0 and stable <= 0) return 0;
    return 1;
}

fn giantTotalStable(assets: *const Assets, info: ActivityProgressInfo, activity_id: i32) i32 {
    var total: i32 = 0;
    var eco: i32 = 0;
    while (eco < 3) : (eco += 1) {
        if (assets.tables.giant_delivery_reward.getDataById(eco) == null) continue;
        total = satAdd(total, state32(info, activity_id, group_giant_eco_stable, eco));
    }
    return total;
}

fn buildGiant(ctx: simple_activity2.BuildContext) !pb.GiantActivityInfo {
    const info = simple_activity2.loadInfo(ctx.fs, ctx.allocator, ctx.player_id);
    var result: pb.GiantActivityInfo = .{};
    result.TotalStableValue = giantTotalStable(ctx.assets, info, ctx.activity_id);
    for (ctx.assets.tables.giant_total_progress.items) |row| {
        if (row.ActivityId != 0 and row.ActivityId != ctx.activity_id) continue;
        if (stateRaw(info, ctx.activity_id, group_giant_node_claimed, row.Id) > 0) {
            try result.GotRewardIds.append(ctx.allocator, row.Id);
        }
        if (stateRaw(info, ctx.activity_id, group_giant_node_active, row.Id) > 0) {
            try result.ActiveIds.append(ctx.allocator, row.Id);
        }
    }
    return result;
}

fn pushGiantStateNotify(ctx: simple_activity2.Ctx, info: ActivityProgressInfo, activity_id: i32) void {
    var ecos: std.ArrayList(pb.ActPb_Rby) = .empty;
    var eco: i32 = 0;
    while (eco < 3) : (eco += 1) {
        const row = ctx.assets.tables.giant_delivery_reward.getDataById(eco) orelse continue;
        const stable = state32(info, activity_id, group_giant_eco_stable, eco);
        const max_claimed = stateRaw(info, activity_id, group_giant_eco_max_claimed, eco) > 0;
        ecos.append(ctx.alloc.arena, .{
            .F1 = eco,
            .F2 = giantLevelFor(row, stable),
            .F3 = stable,
            .F4 = giantStatusFor(row, stable, max_claimed),
        }) catch return;
    }
    var unlocked: std.ArrayList(i32) = .empty;
    for (ctx.assets.tables.giant_delivery_reward.items) |row| {
        for (row.ItemIds) |item_id| {
            unlocked.append(ctx.alloc.arena, item_id) catch return;
        }
    }
    const access: std.ArrayList(pb.ActPb_rtS) = .empty;
    ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.Act29120Notify{
        .F4 = access,
        .F5 = unlocked,
        .F11 = false,
        .F12 = ecos,
        .F13 = 0,
    }) catch |err| {
        log.warn("failed to push giant state notify: {t}", .{err});
    };
}

pub const GiantStableResult = struct {
    code: pb.ErrorCode = .Success,
    got_ids: std.ArrayList(i32) = .empty,
};

pub fn giantStableValue(ctx: simple_activity2.Ctx, claim_ids: []const i32) !GiantStableResult {
    const activity_id = findActivityIdByType(ctx.assets, .GiantSystemActivity);
    if (activity_id <= 0) return .{ .code = .RequestParamError };
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    const total = giantTotalStable(ctx.assets, info, activity_id);

    for (claim_ids) |id| {
        for (ctx.assets.tables.giant_total_progress.items) |row| {
            if (row.Id != id) continue;
            if (stateRaw(info, activity_id, group_giant_node_active, row.Id) <= 0) {
                info = try activity_progress.set(ctx.alloc.arena, info, activity_id, group_giant_node_active, row.Id, 1);
            }
            break;
        }
    }

    var drops: std.ArrayList(i32) = .empty;
    for (ctx.assets.tables.giant_total_progress.items) |row| {
        if (row.ActivityId != 0 and row.ActivityId != activity_id) continue;
        if (row.DropId <= 0) continue;
        if (stateRaw(info, activity_id, group_giant_node_claimed, row.Id) > 0) continue;
        if (total < row.Goal) continue;
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, group_giant_node_claimed, row.Id, 1);
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, group_giant_node_active, row.Id, 1);
        try drops.append(ctx.alloc.arena, row.DropId);
    }

    var starter_grants: [4]activity_reward.ItemGrant = undefined;
    var starter_count: usize = 0;
    if (stateRaw(info, activity_id, group_giant_starter, 0) <= 0 and total <= 0) {
        for (ctx.assets.tables.giant_delivery_reward.items) |row| {
            if (starter_count >= starter_grants.len) break;
            if (row.ItemIds.len == 0) continue;
            starter_grants[starter_count] = .{ .id = row.ItemIds[0], .count = 10 };
            starter_count += 1;
        }
        if (starter_count > 0) {
            info = try activity_progress.set(ctx.alloc.arena, info, activity_id, group_giant_starter, 0, 1);
        }
    }

    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .{ .code = .InternalError };
    for (drops.items) |drop_id| {
        activity_reward.grantDropOrLog(ctx.reward(), drop_id, "giant total progress");
    }
    if (starter_count > 0) {
        _ = activity_reward.grantItems(ctx.reward(), starter_grants[0..starter_count]) catch |err| blk: {
            log.warn("failed to grant giant starter items: {t}", .{err});
            break :blk false;
        };
    }

    var result: GiantStableResult = .{};
    for (ctx.assets.tables.giant_total_progress.items) |row| {
        if (row.ActivityId != 0 and row.ActivityId != activity_id) continue;
        if (stateRaw(info, activity_id, group_giant_node_claimed, row.Id) > 0) {
            try result.got_ids.append(ctx.alloc.arena, row.Id);
        }
    }
    pushGiantStateNotify(ctx, info, activity_id);
    return result;
}

pub const GiantDeliverResult = struct {
    code: pb.ErrorCode = .Success,
    cby: pb.ActPb_Rby = .{},
    gained: i32 = 0,
    flag: bool = false,
};

pub fn giantDeliver(
    ctx: simple_activity2.Ctx,
    eco_id: i32,
    items: []const pb.MapEntry(i32, i32),
    max_level: bool,
) !GiantDeliverResult {
    const activity_id = findActivityIdByType(ctx.assets, .GiantSystemActivity);
    if (activity_id <= 0) return .{ .code = .RequestParamError };
    const row = ctx.assets.tables.giant_delivery_reward.getDataById(eco_id) orelse return .{ .code = .RequestParamError };

    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    const old_stable = state32(info, activity_id, group_giant_eco_stable, eco_id);
    const was_max_claimed = stateRaw(info, activity_id, group_giant_eco_max_claimed, eco_id) > 0;
    if (max_level) {
        if (was_max_claimed) return .{ .code = .RequestParamError };
        if (giantLevelFor(row, old_stable) < @as(i32, @intCast(row.Goal.len)) + 1) {
            return .{ .code = .RequestParamError };
        }
    }

    var added_i64: i64 = 0;
    var consumed_items: std.ArrayList(pb.NormalItem) = .empty;
    for (items) |entry| {
        if (entry.key <= 0 or entry.value <= 0) continue;
        var allowed = false;
        for (row.ItemIds) |item_id| {
            if (item_id == entry.key) {
                allowed = true;
                break;
            }
        }
        if (!allowed) continue;
        const item_row = ctx.assets.tables.giant_item.getDataById(entry.key) orelse continue;
        const avail = ctx.inventory_comp.info.normalItemCount(entry.key);
        const take = @min(entry.value, avail);
        if (take <= 0) continue;
        const ok = InventoryInfo.consumeNormalItem(&ctx.inventory_comp.info, ctx.alloc.gpa, entry.key, take) catch |err| blk: {
            log.err("giant deliver consume {d}x{d} failed: {t}", .{ entry.key, take, err });
            break :blk false;
        };
        if (!ok) continue;
        added_i64 += @as(i64, @max(item_row.AddStableValue, 0)) * @as(i64, take);
        try consumed_items.append(ctx.alloc.arena, .{
            .Id = entry.key,
            .Count = ctx.inventory_comp.info.normalItemCount(entry.key),
            .ExpireTime = 0,
        });
    }

    if (consumed_items.items.len == 0) return .{ .code = .RequestParamError };
    activity_reward.saveInventoryPublic(ctx.alloc, ctx.fs, ctx.inventory_comp) catch |err| {
        log.warn("failed to save inventory after giant deliver: {t}", .{err});
    };
    pushItemUpdates(ctx, consumed_items.items);

    var new_stable = old_stable;
    var gained: i32 = 0;
    var drops: std.ArrayList(i32) = .empty;
    var max_claimed = was_max_claimed;
    if (max_level) {
        new_stable = @max(row.MaxStableValue, old_stable);
        gained = @max(new_stable - old_stable, 0);
        max_claimed = true;
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, group_giant_eco_max_claimed, eco_id, 1);
        if (row.MaxLevelDropId > 0) try drops.append(ctx.alloc.arena, row.MaxLevelDropId);
    } else {
        const added32 = clampI32(added_i64);
        new_stable = @min(satAdd(old_stable, added32), @max(row.MaxStableValue, 0));
        if (new_stable < old_stable) new_stable = old_stable;
        gained = new_stable - old_stable;
        const old_level = giantLevelFor(row, old_stable);
        const new_level = giantLevelFor(row, new_stable);
        var lv = old_level;
        while (lv < new_level) : (lv += 1) {
            const goal_idx: usize = @intCast(@max(lv - 1, 0));
            if (goal_idx < row.DropIds.len) {
                const drop_id = row.DropIds[goal_idx];
                if (drop_id > 0) try drops.append(ctx.alloc.arena, drop_id);
            }
        }
        const count = state32(info, activity_id, group_giant_delivery_count, eco_id);
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, group_giant_delivery_count, eco_id, count + 1);
    }
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, group_giant_eco_stable, eco_id, new_stable);
    const status = giantStatusFor(row, new_stable, max_claimed);
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, group_giant_eco_status, eco_id, status);

    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .{ .code = .InternalError };
    for (drops.items) |drop_id| {
        activity_reward.grantDropOrLog(ctx.reward(), drop_id, "giant delivery");
    }

    return .{
        .code = .Success,
        .gained = gained,
        .flag = false,
        .cby = .{
            .F1 = eco_id,
            .F2 = giantLevelFor(row, new_stable),
            .F3 = new_stable,
            .F4 = status,
        },
    };
}

pub fn giantQueryConditions(ctx: simple_activity2.Ctx, groups: []const i32) !std.ArrayList(pb.ActPb_csy) {
    var out: std.ArrayList(pb.ActPb_csy) = .empty;
    const cond_ctx = ctx.conditionCtx();
    for (groups) |group_id| {
        var satisfied: std.ArrayList(i32) = .empty;
        if (ctx.assets.tables.condition_group.getDataById(group_id)) |group| {
            for (group.GroupId) |condition_id| {
                if (condition_eval.evaluateCondition(cond_ctx, condition_id, 0)) {
                    try satisfied.append(ctx.alloc.arena, condition_id);
                }
            }
        }
        try out.append(ctx.alloc.arena, .{ .F1 = group_id, .F2 = satisfied });
    }
    return out;
}

// ---------------------------------------------------------------------------
// ActivityData builder entry point
// ---------------------------------------------------------------------------
pub fn build(ctx: simple_activity2.BuildContext, activity_type: pb.ActivityType) !?ActivityVariant {
    switch (activity_type) {
        .MowTower => {
            const value: ActivityVariant = .{ .MowTowerActivityData = try buildMowTower(ctx) };
            return value;
        },
        .BossRushActivity => {
            const value: ActivityVariant = .{ .BossRushActivityData = try buildBossRush(ctx) };
            return value;
        },
        .MotorFight => {
            const value: ActivityVariant = .{ .MotorFightActivityPb = try buildMotorFight(ctx) };
            return value;
        },
        .EdgeRunnerActivity => {
            const value: ActivityVariant = .{ .EdgeRunnerActivityInfo = try buildEdgeRunner(ctx) };
            return value;
        },
        .GiantSystemActivity => {
            const value: ActivityVariant = .{ .GiantActivityInfo = try buildGiant(ctx) };
            return value;
        },
        else => return null,
    }
}
