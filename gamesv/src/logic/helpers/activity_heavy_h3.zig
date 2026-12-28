const std = @import("std");
const pb = @import("proto").pb;
const Assets = @import("../../data/Assets.zig");
const mem = @import("../../mem.zig");
const simple_activity2 = @import("simple_activity2.zig");
const activity_progress = @import("activity_progress.zig");
const activity_reward = @import("activity_reward.zig");
const ActivityProgressInfo = @import("../../fs/ActivityProgressInfo.zig");

const log = std.log.scoped(.activity_heavy_h3);
const DataField = @FieldType(pb.ActivityData, "Data");

// State groups 5200-5799: H3 Trap/Kurotato/Floro, H4 Survivors/Rhythm, H5 Spring/Pinball/RoverRogue.

fn clampI32(v: i64) i32 {
    if (v > std.math.maxInt(i32)) return std.math.maxInt(i32);
    if (v < std.math.minInt(i32)) return std.math.minInt(i32);
    return @intCast(v);
}

pub fn resolveActivityId(assets: *const Assets, hint: i32, activity_type: pb.ActivityType) i32 {
    const type_int = @intFromEnum(activity_type);
    if (hint > 0) {
        for (assets.tables.activity.items) |cfg| {
            if (cfg.Id == hint and cfg.Type == type_int) return cfg.Id;
        }
    }
    for (assets.tables.activity.items) |cfg| {
        if (cfg.HideActivity) continue;
        if (cfg.Type == type_int) return cfg.Id;
    }
    return 0;
}

fn activityMatches(assets: *const Assets, activity_id: i32, activity_type: pb.ActivityType) bool {
    const type_int = @intFromEnum(activity_type);
    for (assets.tables.activity.items) |cfg| {
        if (cfg.Id == activity_id) return cfg.Type == type_int;
    }
    return false;
}

fn grantDrop(ctx: simple_activity2.Ctx, drop_id: i32, tag: []const u8) void {
    if (drop_id <= 0) return;
    activity_reward.grantDropOrLog(ctx.reward(), drop_id, tag);
}

// =====================================================================
// TrapDefense (ActivityType 57)
// =====================================================================

const grp_td_tech: i32 = 5201; // unlocked talent node ids
const grp_td_reward: i32 = 5202; // claimed reward ids
const grp_td_special: i32 = 5203; // claimed special rewards
const grp_td_pass: i32 = 5204; // passed challenge ids
const grp_td_build: i32 = 5205; // building level (key = building id)
const grp_td_aux: i32 = 5206; // auxiliary level (key = auxiliary id)

pub fn buildTrapDefense(ctx: simple_activity2.BuildContext) !pb.ActivityTrapDefenseData {
    const assets = ctx.assets;
    const info = simple_activity2.loadInfo(ctx.fs, ctx.allocator, ctx.player_id);
    var data: pb.ActivityTrapDefenseData = .{};
    data.StartTime = ctx.now - simple_activity2.day_seconds;
    data.EndTime = ctx.now + 30 * simple_activity2.day_seconds;

    for (assets.tables.trap_defense_tech.items) |row| {
        if (row.ActivityId != ctx.activity_id) continue;
        if (simple_activity2.getValue(info, ctx.activity_id, grp_td_tech, row.Id) > 0) {
            try data.TrapDefenseTalentNodeIds.append(ctx.allocator, row.Id);
        }
    }
    for (assets.tables.trap_defense_reward.items) |row| {
        if (row.ActivityId != ctx.activity_id) continue;
        const claimed = simple_activity2.getValue(info, ctx.activity_id, grp_td_reward, row.Id) > 0;
        try data.Rewards.append(ctx.allocator, .{
            .ActivityServerRewardItemData = .{
                .Id = row.Id,
                .Current = 1,
                .Target = 1,
                .Status = if (claimed) .ConditionTaskTaken else .ConditionTaskFinish,
            },
            .StartTime = data.StartTime,
            .EndTime = data.EndTime,
        });
    }
    for (assets.tables.trap_defense_special_reward.items) |row| {
        if (row.ActivityId != ctx.activity_id) continue;
        const claimed = simple_activity2.getValue(info, ctx.activity_id, grp_td_special, row.Id) > 0;
        try data.SpecialReward.append(ctx.allocator, .{
            .ActivityServerRewardItemData = .{
                .Id = row.Id,
                .Current = 1,
                .Target = @max(row.Target, 1),
                .Status = if (claimed) .ConditionTaskTaken else .ConditionTaskFinish,
            },
            .StartTime = data.StartTime,
            .EndTime = data.EndTime,
        });
    }
    for (assets.tables.trap_defense_building.items) |row| {
        const level = clampI32(simple_activity2.getValue(info, ctx.activity_id, grp_td_build, row.Id));
        try data.Buildings.append(ctx.allocator, .{
            .Id = row.Id,
            .Level = level,
            .Branch = 0,
            .MaxLevel = @max(row.Level, 1),
            .CellPrice = 0,
            .OriginalConstructPrice = row.UpgradeCost,
            .DiscountConstructPrice = row.UpgradeCost,
            .DeconstructReturn = 0,
        });
    }
    for (assets.tables.trap_defense_auxiliary.items) |row| {
        const level = clampI32(simple_activity2.getValue(info, ctx.activity_id, grp_td_aux, row.Id));
        try data.Auxiliaries.append(ctx.allocator, .{
            .Id = row.Id,
            .Level = level,
            .Branch = 0,
            .MaxLevel = @max(row.Level, 1),
        });
    }
    for (assets.tables.trap_defense_activity.items) |row| {
        if (row.ActivityId != ctx.activity_id) continue;
        const passed = simple_activity2.getValue(info, ctx.activity_id, grp_td_pass, row.Id) > 0;
        try data.Challenges.append(ctx.allocator, .{
            .ChallengeId = row.Id,
            .CanUnlock = true,
            .TargetProgress = .empty,
            .IsPassed = passed,
            .CanGetReward = !passed,
            .UnlockTime = data.StartTime,
            .IsLeaved = false,
            .MaxFinishWaveTimes = 0,
        });
    }
    return data;
}

pub fn trapDefenseClaimReward(ctx: simple_activity2.Ctx, activity_id_hint: i32, reward_id: i32) !pb.ErrorCode {
    const activity_id = resolveActivityId(ctx.assets, activity_id_hint, .TrapDefense);
    if (activity_id == 0) return .ErrActivityNotOpenTip;
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    var drop_id: i32 = 0;
    for (ctx.assets.tables.trap_defense_reward.items) |row| {
        if (row.Id != reward_id) continue;
        drop_id = row.RewardId;
        break;
    }
    if (simple_activity2.getValue(info, activity_id, grp_td_reward, reward_id) > 0) return .RequestParamError;
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_td_reward, reward_id, 1);
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .InternalError;
    grantDrop(ctx, drop_id, "trap_defense_reward");
    return .Success;
}

pub fn trapDefenseSpecialClaim(ctx: simple_activity2.Ctx, activity_id_hint: i32, reward_id: i32) !pb.ErrorCode {
    const activity_id = resolveActivityId(ctx.assets, activity_id_hint, .TrapDefense);
    if (activity_id == 0) return .ErrActivityNotOpenTip;
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    var drop_id: i32 = 0;
    for (ctx.assets.tables.trap_defense_special_reward.items) |row| {
        if (row.Id != reward_id) continue;
        drop_id = row.RewardId;
        break;
    }
    if (simple_activity2.getValue(info, activity_id, grp_td_special, reward_id) > 0) return .RequestParamError;
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_td_special, reward_id, 1);
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .InternalError;
    grantDrop(ctx, drop_id, "trap_defense_special");
    return .Success;
}

pub fn trapDefenseUnlockTech(ctx: simple_activity2.Ctx, activity_id_hint: i32, node_id: i32) !pb.ErrorCode {
    const activity_id = resolveActivityId(ctx.assets, activity_id_hint, .TrapDefense);
    if (activity_id == 0) return .ErrActivityNotOpenTip;
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    if (simple_activity2.getValue(info, activity_id, grp_td_tech, node_id) > 0) return .RequestParamError;
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_td_tech, node_id, 1);
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .InternalError;
    return .Success;
}

pub fn trapDefenseChallengeResult(
    ctx: simple_activity2.Ctx,
    activity_id_hint: i32,
    challenge_id: i32,
    passed: bool,
) !pb.ErrorCode {
    const activity_id = resolveActivityId(ctx.assets, activity_id_hint, .TrapDefense);
    if (activity_id == 0) return .ErrActivityNotOpenTip;
    if (!passed) return .Success;
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_td_pass, challenge_id, 1);
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .InternalError;
    return .Success;
}

// =====================================================================
// Kurotato (ActivityType 93)
// =====================================================================

const grp_kt_level: i32 = 5221; // finished levels
const grp_kt_role: i32 = 5222; // unlocked role (key = character id)
const grp_kt_weapon: i32 = 5223; // unlocked weapon ids
const grp_kt_item: i32 = 5224; // unlocked item ids
const grp_kt_score: i32 = 5225; // claimed score award ids
const grp_kt_res: i32 = 5226; // claimed res award ids
const grp_kt_limit: i32 = 5227; // claimed limit award ids

pub fn buildKurotato(ctx: simple_activity2.BuildContext) !pb.KurotatoActivityData {
    const assets = ctx.assets;
    const info = simple_activity2.loadInfo(ctx.fs, ctx.allocator, ctx.player_id);
    var data: pb.KurotatoActivityData = .{};

    for (assets.tables.kurotato_level.items) |row| {
        if (row.ActivityId != ctx.activity_id) continue;
        const finished = simple_activity2.getValue(info, ctx.activity_id, grp_kt_level, row.Id) > 0;
        try data.KurotatoLevelInfos.append(ctx.allocator, .{
            .jSp = null,
            .DOLLARSp = null,
            .LevelId = row.Id,
            .IsUnlock = true,
            .UnlockTime = ctx.now - simple_activity2.day_seconds,
            .IsFinished = finished,
        });
        for (row.UnLockedWeapons) |weapon_id| {
            if (simple_activity2.getValue(info, ctx.activity_id, grp_kt_weapon, weapon_id) > 0 or true) {
                try data.UnlockWeapons.append(ctx.allocator, weapon_id);
            }
        }
        for (row.UnLockedItems) |item_id| {
            try data.UnlockItems.append(ctx.allocator, item_id);
        }
    }
    for (assets.tables.kurotato_character.items) |row| {
        if (row.ActivityId != ctx.activity_id) continue;
        try data.KurotatoRoleInfos.append(ctx.allocator, .{
            .DOLLARSp = null,
            .roleId = row.Id,
            .IsUnlock = true,
            .MaxFinishWave = 0,
            .KillCount = 0,
        });
    }
    for (assets.tables.kurotato_score_award.items) |row| {
        if (row.ActivityId != ctx.activity_id) continue;
        if (simple_activity2.getValue(info, ctx.activity_id, grp_kt_score, row.Id) > 0) continue;
        try data.ScoreTasks.append(ctx.allocator, row.Id);
    }
    for (assets.tables.kurotato_res_award.items) |row| {
        if (row.ActivityId != ctx.activity_id) continue;
        const claimed = simple_activity2.getValue(info, ctx.activity_id, grp_kt_res, row.Id) > 0;
        try data.ResTasks.append(ctx.allocator, .{
            .Id = row.Id,
            .Current = 1,
            .Target = 1,
            .Status = if (claimed) .ConditionTaskTaken else .ConditionTaskFinish,
        });
    }
    for (assets.tables.kurotato_limit_award.items) |row| {
        if (row.ActivityId != ctx.activity_id) continue;
        const claimed = simple_activity2.getValue(info, ctx.activity_id, grp_kt_limit, row.Id) > 0;
        try data.LimitTasks.append(ctx.allocator, .{
            .Id = row.Id,
            .Current = 1,
            .Target = 1,
            .Status = if (claimed) .ConditionTaskTaken else .ConditionTaskFinish,
        });
    }
    return data;
}

pub fn kurotatoClaimAward(
    ctx: simple_activity2.Ctx,
    activity_id_hint: i32,
    kind: enum { score, res, limit },
    ids: []const i32,
) !pb.ErrorCode {
    const activity_id = resolveActivityId(ctx.assets, activity_id_hint, .Kurotato);
    if (activity_id == 0) return .ErrActivityNotOpenTip;
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    var pending_drops: std.ArrayList(i32) = .empty;
    for (ids) |id| {
        var drop_id: i32 = 0;
        var group: i32 = 0;
        switch (kind) {
            .score => {
                group = grp_kt_score;
                for (ctx.assets.tables.kurotato_score_award.items) |row| {
                    if (row.Id != id) continue;
                    drop_id = row.DropId;
                    break;
                }
            },
            .res => {
                group = grp_kt_res;
                for (ctx.assets.tables.kurotato_res_award.items) |row| {
                    if (row.Id != id) continue;
                    drop_id = row.DropId;
                    break;
                }
            },
            .limit => {
                group = grp_kt_limit;
                for (ctx.assets.tables.kurotato_limit_award.items) |row| {
                    if (row.Id != id) continue;
                    drop_id = row.DropId;
                    break;
                }
            },
        }
        if (simple_activity2.getValue(info, activity_id, group, id) > 0) continue;
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, group, id, 1);
        try pending_drops.append(ctx.alloc.arena, drop_id);
    }
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .InternalError;

    for (pending_drops.items) |pending_drop| {
        grantDrop(ctx, pending_drop, "kurotato_award");
    }
    return .Success;
}

pub fn kurotatoSetPassed(ctx: simple_activity2.Ctx, activity_id_hint: i32, level_id: i32) !pb.ErrorCode {
    const activity_id = resolveActivityId(ctx.assets, activity_id_hint, .Kurotato);
    if (activity_id == 0) return .ErrActivityNotOpenTip;
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_kt_level, level_id, 1);
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .InternalError;
    return .Success;
}

// =====================================================================
// FloroRanch (ActivityType 55)
// =====================================================================

const grp_fr_task: i32 = 5241;
const grp_fr_milestone: i32 = 5242;
const grp_fr_tech: i32 = 5243;
const grp_fr_race: i32 = 5244;
const grp_fr_read: i32 = 5245;

pub fn buildFloroRanch(ctx: simple_activity2.BuildContext) !pb.FloroRanchActivityData {
    const assets = ctx.assets;
    const info = simple_activity2.loadInfo(ctx.fs, ctx.allocator, ctx.player_id);
    var data: pb.FloroRanchActivityData = .{};
    var range: pb.FloroRangeData = .{};
    range.FloroRangeUnlockTime = ctx.now - simple_activity2.day_seconds;
    range.FloroRangeEndTime = ctx.now + 30 * simple_activity2.day_seconds;
    range.IsReadComic = simple_activity2.getValue(info, ctx.activity_id, grp_fr_read, 0) > 0;

    for (assets.tables.floro_ranch_task.items) |row| {
        if (row.ActivityId != ctx.activity_id) continue;
        const claimed = simple_activity2.getValue(info, ctx.activity_id, grp_fr_task, row.Id) > 0;
        try range.ConditionTask.append(ctx.allocator, .{
            .Id = row.Id,
            .Current = 1,
            .Target = 1,
            .Status = if (claimed) .ConditionTaskTaken else .ConditionTaskFinish,
        });
    }
    for (assets.tables.floro_ranch_reward.items) |row| {
        if (row.ActivityId != ctx.activity_id) continue;
        if (simple_activity2.getValue(info, ctx.activity_id, grp_fr_milestone, row.Id) > 0) continue;
        try range.FloroRanchMilestoneData.append(ctx.allocator, row.Id);
    }
    for (assets.tables.floro_ranch_tech.items) |row| {
        _ = row;
    }
    for (assets.tables.floro_ranch_activity.items) |row| {
        _ = row;
    }
    var cur_weekly: i32 = 0;
    for (assets.tables.floro_ranch_ins.items) |row| {
        if (row.ActivityId != ctx.activity_id) continue;
        if (cur_weekly == 0) cur_weekly = row.Id;
        try range.FloroRanchSubDungeonData.append(ctx.allocator, .{
            .DataId = row.Id,
            .ConditionId = 0,
            .IsLocked = false,
            .IsFinished = simple_activity2.getValue(info, ctx.activity_id, grp_fr_race, row.Id) > 0,
        });
    }
    data.FloroRangeData = range;
    data.CurWeeklyInsId = cur_weekly;
    data.UnFinishedSubIns = 0;
    data.SavedStage = clampI32(simple_activity2.getValue(info, ctx.activity_id, grp_fr_tech, 0));
    return data;
}

pub fn floroRanchClaimTask(ctx: simple_activity2.Ctx, activity_id_hint: i32, task_ids: []const i32) !pb.ErrorCode {
    const activity_id = resolveActivityId(ctx.assets, activity_id_hint, .FloroRanchActivity);
    if (activity_id == 0) return .ErrActivityNotOpenTip;
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    var pending_drops: std.ArrayList(i32) = .empty;
    for (task_ids) |task_id| {
        if (simple_activity2.getValue(info, activity_id, grp_fr_task, task_id) > 0) continue;
        var drop_id: i32 = 0;
        for (ctx.assets.tables.floro_ranch_task.items) |row| {
            if (row.Id != task_id) continue;
            drop_id = row.DropId;
            break;
        }
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_fr_task, task_id, 1);
        try pending_drops.append(ctx.alloc.arena, drop_id);
    }
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .InternalError;

    for (pending_drops.items) |pending_drop| {
        grantDrop(ctx, pending_drop, "floro_ranch_task");
    }
    return .Success;
}

// =====================================================================
// Survivors (ActivityType 63)
// =====================================================================

const grp_sv_task: i32 = 5261;
const grp_sv_score: i32 = 5262;
const grp_sv_talent: i32 = 5263; // talent node level (key = node id)
const grp_sv_role: i32 = 5264;
const grp_sv_weapon: i32 = 5265;

pub fn buildSurvivors(ctx: simple_activity2.BuildContext) !pb.SurvivorsActivityData {
    const assets = ctx.assets;
    const info = simple_activity2.loadInfo(ctx.fs, ctx.allocator, ctx.player_id);
    var data: pb.SurvivorsActivityData = .{};
    var normal: pb.ActivityTaskData = .{};
    for (assets.tables.survivors_task.items) |row| {
        if (row.ActivityId != ctx.activity_id) continue;
        const claimed = simple_activity2.getValue(info, ctx.activity_id, grp_sv_task, row.Id) > 0;
        try normal.ActivityTasks.append(ctx.allocator, .{
            .Id = row.Id,
            .Current = 1,
            .Target = 1,
            .Status = if (claimed) .ActivityTaskTaken else .ActivityTaskFinish,
            .PreItemMap = .empty,
        });
    }
    data.NormalTaskData = normal;
    for (assets.tables.survivors_score_reward.items) |row| {
        if (row.Activity != ctx.activity_id) continue;
        const claimed = simple_activity2.getValue(info, ctx.activity_id, grp_sv_score, row.Id) > 0;
        if (claimed) try data.ScoreTaskDatas.append(ctx.allocator, row.Id);
    }
    for (assets.tables.survivors_role.items) |row| {
        if (row.ActivityId != ctx.activity_id) continue;
        try data.UnlockedRoles.append(ctx.allocator, row.Id);
    }
    for (assets.tables.survivors_weapon.items) |row| {
        if (row.ActivityId != ctx.activity_id) continue;
        try data.UnlockedWeapons.append(ctx.allocator, row.Id);
    }
    for (assets.tables.survivors_talent_tree.items) |row| {
        if (row.ActivityId != ctx.activity_id) continue;
        const level = clampI32(simple_activity2.getValue(info, ctx.activity_id, grp_sv_talent, row.Id));
        try data.TalentTreeNodes.append(ctx.allocator, .{ .key = row.Id, .value = level });
    }
    for (assets.tables.survivors_level.items) |row| {
        if (row.ActivityId != ctx.activity_id) continue;
        try data.SurvivorsChallengeInfos.append(ctx.allocator, .{
            .ModeInfo = null,
            .LevelId = row.Id,
            .OpenTime = ctx.now - simple_activity2.day_seconds,
            .NormalInfo = .{
                .IsUnlocked = true,
                .ConditionGroupId = 0,
                .WaveId = 0,
                .KillMonsterCount = 0,
                .IsFinished = false,
            },
        });
    }
    return data;
}

pub fn survivorsClaimTask(ctx: simple_activity2.Ctx, activity_id_hint: i32, task_ids: []const i32) !pb.ErrorCode {
    const activity_id = resolveActivityId(ctx.assets, activity_id_hint, .Survivors);
    if (activity_id == 0) return .ErrActivityNotOpenTip;
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    var pending_drops: std.ArrayList(i32) = .empty;
    for (task_ids) |task_id| {
        if (simple_activity2.getValue(info, activity_id, grp_sv_task, task_id) > 0) continue;
        var drop_id: i32 = 0;
        for (ctx.assets.tables.survivors_task.items) |row| {
            if (row.Id != task_id) continue;
            drop_id = row.DropId;
            break;
        }
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_sv_task, task_id, 1);
        try pending_drops.append(ctx.alloc.arena, drop_id);
    }
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .InternalError;

    for (pending_drops.items) |pending_drop| {
        grantDrop(ctx, pending_drop, "survivors_task");
    }
    return .Success;
}

pub fn survivorsClaimScore(ctx: simple_activity2.Ctx, activity_id_hint: i32, ids: []const i32) !pb.ErrorCode {
    const activity_id = resolveActivityId(ctx.assets, activity_id_hint, .Survivors);
    if (activity_id == 0) return .ErrActivityNotOpenTip;
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    var pending_drops: std.ArrayList(i32) = .empty;
    for (ids) |id| {
        if (simple_activity2.getValue(info, activity_id, grp_sv_score, id) > 0) continue;
        var drop_id: i32 = 0;
        for (ctx.assets.tables.survivors_score_reward.items) |row| {
            if (row.Id != id) continue;
            drop_id = row.DropId;
            break;
        }
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_sv_score, id, 1);
        try pending_drops.append(ctx.alloc.arena, drop_id);
    }
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .InternalError;

    for (pending_drops.items) |pending_drop| {
        grantDrop(ctx, pending_drop, "survivors_score");
    }
    return .Success;
}

pub fn survivorsTalentLevelUp(ctx: simple_activity2.Ctx, activity_id_hint: i32, node_id: i32) !pb.ErrorCode {
    const activity_id = resolveActivityId(ctx.assets, activity_id_hint, .Survivors);
    if (activity_id == 0) return .ErrActivityNotOpenTip;
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    info = try activity_progress.add(ctx.alloc.arena, info, activity_id, grp_sv_talent, node_id, 1);
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .InternalError;
    return .Success;
}

// =====================================================================
// Rhythm (ActivityType 87)
// =====================================================================

const grp_ry_task: i32 = 5281;
const grp_ry_level: i32 = 5282; // sub level cleared (key = level id)
const grp_ry_role: i32 = 5283; // selected rhythm role at key 0

pub fn buildRhythm(ctx: simple_activity2.BuildContext) !pb.RhythmActivityPb {
    const assets = ctx.assets;
    const info = simple_activity2.loadInfo(ctx.fs, ctx.allocator, ctx.player_id);
    var data: pb.RhythmActivityPb = .{};
    data.RhythmRoleId = clampI32(simple_activity2.getValue(info, ctx.activity_id, grp_ry_role, 0));

    for (assets.tables.rhythm_ship_planet.items) |row| {
        if (row.ActivityId != ctx.activity_id) continue;
        var planet: pb.RhythmShipPlanetPb = .{
            .PlanetId = row.Id,
            .OpenTime = ctx.now - simple_activity2.day_seconds,
            .RhythmShipLevelPb = .empty,
        };
        for (assets.tables.rhythm_ship_level.items) |level| {
            if (level.Planet != row.Id) continue;
            const cleared = simple_activity2.getValue(info, ctx.activity_id, grp_ry_level, level.Id) > 0;
            var sub_levels: std.ArrayList(pb.RhythmSubLevelPb) = .empty;
            try sub_levels.append(ctx.allocator, .{
                .SubLevelId = level.Id,
                .Cleared = cleared,
                .BestScore = 0,
                .BestAccuracy = 0,
                .BestRank = null,
            });
            try planet.RhythmShipLevelPb.append(ctx.allocator, .{
                .LevelId = level.Id,
                .RhythmSubLevelPb = sub_levels,
            });
        }
        try data.RhythmShipPlanetPb.append(ctx.allocator, planet);
    }
    for (assets.tables.rhythm_task.items) |row| {
        if (row.ActivityId != ctx.activity_id) continue;
        const claimed = simple_activity2.getValue(info, ctx.activity_id, grp_ry_task, row.Id) > 0;
        try data.RhythmTask.append(ctx.allocator, .{
            .TaskType = @enumFromInt(row.TaskType),
            .Task = blk: {
                var list: std.ArrayList(pb.ConditionTask) = .empty;
                try list.append(ctx.allocator, .{
                    .Id = row.Id,
                    .Current = 1,
                    .Target = 1,
                    .Status = if (claimed) .ConditionTaskTaken else .ConditionTaskFinish,
                });
                break :blk list;
            },
        });
    }
    for (assets.tables.rhythm_role.items) |row| {
        try data.UnlockedRole.append(ctx.allocator, row.Id);
    }
    data.RedDot = .{ .ReadPlanet = .empty, .ReadSubLevel = .empty, .ReadRole = .empty };
    return data;
}

pub fn rhythmClaimTask(ctx: simple_activity2.Ctx, activity_id_hint: i32, task_ids: []const i32) !pb.ErrorCode {
    const activity_id = resolveActivityId(ctx.assets, activity_id_hint, .Rhythm);
    if (activity_id == 0) return .ErrActivityNotOpenTip;
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    var pending_drops: std.ArrayList(i32) = .empty;
    for (task_ids) |task_id| {
        if (simple_activity2.getValue(info, activity_id, grp_ry_task, task_id) > 0) continue;
        var drop_id: i32 = 0;
        for (ctx.assets.tables.rhythm_task.items) |row| {
            if (row.Id != task_id) continue;
            drop_id = row.DropId;
            break;
        }
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_ry_task, task_id, 1);
        try pending_drops.append(ctx.alloc.arena, drop_id);
    }
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .InternalError;

    for (pending_drops.items) |pending_drop| {
        grantDrop(ctx, pending_drop, "rhythm_task");
    }
    return .Success;
}

pub fn rhythmSettle(ctx: simple_activity2.Ctx, activity_id_hint: i32, sub_level_id: i32) !pb.ErrorCode {
    const activity_id = resolveActivityId(ctx.assets, activity_id_hint, .Rhythm);
    if (activity_id == 0) return .ErrActivityNotOpenTip;
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_ry_level, sub_level_id, 1);
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .InternalError;
    return .Success;
}

// =====================================================================
// SpringFestival (ActivityType 81)
// =====================================================================

const grp_sf_task: i32 = 5301;
const grp_sf_score: i32 = 5302;
const grp_sf_area: i32 = 5303;

pub fn buildSpringFestival(ctx: simple_activity2.BuildContext) !pb.SpringFestivalActivityInfo {
    const assets = ctx.assets;
    const info = simple_activity2.loadInfo(ctx.fs, ctx.allocator, ctx.player_id);
    var data: pb.SpringFestivalActivityInfo = .{};
    for (assets.tables.spring_festival_area.items) |row| {
        try data.AreaInfos.append(ctx.allocator, .{
            .AreaId = row.Id,
            .Atmosphere = 0,
            .FurnitureDiySlotInfos = .empty,
        });
    }
    for (assets.tables.spring_festival_reward.items) |row| {
        if (row.ActivityId != ctx.activity_id) continue;
        const claimed = simple_activity2.getValue(info, ctx.activity_id, grp_sf_task, row.Id) > 0;
        try data.ConditionTasks.append(ctx.allocator, .{
            .Id = row.Id,
            .Current = 1,
            .Target = 1,
            .Status = if (claimed) .ConditionTaskTaken else .ConditionTaskFinish,
        });
    }
    for (assets.tables.spring_festival_unlock.items) |row| {
        if (row.ActivityId != ctx.activity_id) continue;
        if (simple_activity2.getValue(info, ctx.activity_id, grp_sf_area, row.Id) > 0) {
            try data.SpringFunctionIds.append(ctx.allocator, row.Id);
        }
    }
    for (assets.tables.spring_festival_score_reward.items) |row| {
        if (row.Activity != ctx.activity_id) continue;
        if (simple_activity2.getValue(info, ctx.activity_id, grp_sf_score, row.Id) > 0) continue;
    }
    return data;
}

pub fn springFestivalClaimTask(ctx: simple_activity2.Ctx, activity_id_hint: i32, ids: []const i32) !pb.ErrorCode {
    const activity_id = resolveActivityId(ctx.assets, activity_id_hint, .SpringFestivalActivity);
    if (activity_id == 0) return .ErrActivityNotOpenTip;
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    var pending_drops: std.ArrayList(i32) = .empty;
    for (ids) |id| {
        if (simple_activity2.getValue(info, activity_id, grp_sf_task, id) > 0) continue;
        var drop_id: i32 = 0;
        for (ctx.assets.tables.spring_festival_reward.items) |row| {
            if (row.Id != id) continue;
            drop_id = row.DropId;
            break;
        }
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_sf_task, id, 1);
        try pending_drops.append(ctx.alloc.arena, drop_id);
    }
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .InternalError;

    for (pending_drops.items) |pending_drop| {
        grantDrop(ctx, pending_drop, "spring_festival_task");
    }
    return .Success;
}

// =====================================================================
// Pinball (ActivityType 94)
// =====================================================================

const grp_pb_task: i32 = 5321;
const grp_pb_role_level: i32 = 5322; // key = role level config id, value = level
const grp_pb_weapon: i32 = 5323; // owned weapon ids

pub fn buildPinball(ctx: simple_activity2.BuildContext) !pb.PinballActivityData {
    const assets = ctx.assets;
    const info = simple_activity2.loadInfo(ctx.fs, ctx.allocator, ctx.player_id);
    var data: pb.PinballActivityData = .{};
    for (assets.tables.pinball_chapter_config.items) |row| {
        if (row.ActivityId != ctx.activity_id) continue;
        try data.Chapters.append(ctx.allocator, .{
            .ChapterId = row.Id,
            .UnLockTime = ctx.now - simple_activity2.day_seconds,
        });
    }
    for (assets.tables.pinball_level_config.items) |row| {
        try data.Levels.append(ctx.allocator, .{
            .data = null,
            .ConfigId = row.Id,
        });
    }
    for (assets.tables.pinball_task.items) |row| {
        if (row.ActivityId != ctx.activity_id) continue;
        const claimed = simple_activity2.getValue(info, ctx.activity_id, grp_pb_task, row.Id) > 0;
        try data.ConditionTasks.append(ctx.allocator, .{
            .Id = row.Id,
            .Current = 1,
            .Target = 1,
            .Status = if (claimed) .ConditionTaskTaken else .ConditionTaskFinish,
        });
    }
    return data;
}

pub fn pinballClaimTask(ctx: simple_activity2.Ctx, activity_id_hint: i32, task_ids: []const i32) !pb.ErrorCode {
    const activity_id = resolveActivityId(ctx.assets, activity_id_hint, .PinballActivity);
    if (activity_id == 0) return .ErrActivityNotOpenTip;
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    var pending_drops: std.ArrayList(i32) = .empty;
    for (task_ids) |task_id| {
        if (simple_activity2.getValue(info, activity_id, grp_pb_task, task_id) > 0) continue;
        var drop_id: i32 = 0;
        for (ctx.assets.tables.pinball_task.items) |row| {
            if (row.Id != task_id) continue;
            drop_id = row.DropId;
            break;
        }
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_pb_task, task_id, 1);
        try pending_drops.append(ctx.alloc.arena, drop_id);
    }
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .InternalError;

    for (pending_drops.items) |pending_drop| {
        grantDrop(ctx, pending_drop, "pinball_task");
    }
    return .Success;
}

pub fn pinballRoleLevelUp(ctx: simple_activity2.Ctx, activity_id_hint: i32, config_id: i32, delta: i32) !pb.ErrorCode {
    const activity_id = resolveActivityId(ctx.assets, activity_id_hint, .PinballActivity);
    if (activity_id == 0) return .ErrActivityNotOpenTip;
    if (delta <= 0) return .RequestParamError;
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    info = try activity_progress.add(ctx.alloc.arena, info, activity_id, grp_pb_role_level, config_id, delta);
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .InternalError;
    return .Success;
}

// =====================================================================
// RoverRogue (ActivityType 112)
// =====================================================================

const grp_rv_talent: i32 = 5341;
const grp_rv_role: i32 = 5342;
const grp_rv_bless: i32 = 5343;
const grp_rv_item: i32 = 5344;
const grp_rv_loot: i32 = 5345;
const grp_rv_task: i32 = 5346;
const grp_rv_equip: i32 = 5347;

pub fn buildRoverRogue(ctx: simple_activity2.BuildContext) !pb.RoverRogueActivityData {
    const assets = ctx.assets;
    const info = simple_activity2.loadInfo(ctx.fs, ctx.allocator, ctx.player_id);
    var data: pb.RoverRogueActivityData = .{ .activityId = ctx.activity_id };
    for (assets.tables.rover_rogue_activity.items) |row| {
        if (row.Id != ctx.activity_id) continue;
        data.TokenItem = row.TokenItemId;
        data.TalentItem = row.TalentPointItemId;
        break;
    }
    for (assets.tables.rover_rogue_talent_tree.items) |row| {
        if (simple_activity2.getValue(info, ctx.activity_id, grp_rv_talent, row.Id) > 0) {
            try data.UnlockTalentIdList.append(ctx.allocator, row.Id);
        }
    }
    for (assets.tables.rover_rogue_role.items) |row| {
        if (row.ActivityId != ctx.activity_id) continue;
        try data.UnlockRoleIdList.append(ctx.allocator, row.Id);
    }
    for (assets.tables.rover_rogue_bless.items) |row| {
        try data.UnlockBlessIdList.append(ctx.allocator, row.Id);
    }
    for (assets.tables.rover_rogue_item.items) |row| {
        try data.UnlockItemIdList.append(ctx.allocator, row.Id);
    }
    for (assets.tables.rover_rogue_loot.items) |row| {
        try data.UnlockLootIdList.append(ctx.allocator, row.Id);
    }
    for (assets.tables.rover_rogue_reward.items) |row| {
        if (row.ActivityId != ctx.activity_id) continue;
        const claimed = simple_activity2.getValue(info, ctx.activity_id, grp_rv_task, row.Id) > 0;
        try data.ConditionTasks.append(ctx.allocator, .{
            .Id = row.Id,
            .Current = 1,
            .Target = 1,
            .Status = if (claimed) .ConditionTaskTaken else .ConditionTaskFinish,
        });
    }
    for (assets.tables.rover_rogue_ins.items) |row| {
        if (row.ActivityId != ctx.activity_id) continue;
        try data.InsInfoList.append(ctx.allocator, .{
            .instId = row.InstId,
            .DifficultyName = "",
            .Level = 0,
            .ExpectedTimeMinSec = 0,
            .ExpectedTimeMaxSec = 0,
            .Unlocked = true,
            .BestGrade = null,
        });
    }
    data.EquippedLoot = clampI32(simple_activity2.getValue(info, ctx.activity_id, grp_rv_equip, 0));
    data.HistoryInsInfo = null;
    return data;
}

pub fn roverRogueClaimTask(ctx: simple_activity2.Ctx, activity_id_hint: i32, ids: []const i32) !pb.ErrorCode {
    const activity_id = resolveActivityId(ctx.assets, activity_id_hint, .RoverRogue);
    if (activity_id == 0) return .ErrActivityNotOpenTip;
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    var pending_drops: std.ArrayList(i32) = .empty;
    for (ids) |id| {
        if (simple_activity2.getValue(info, activity_id, grp_rv_task, id) > 0) continue;
        var drop_id: i32 = 0;
        for (ctx.assets.tables.rover_rogue_reward.items) |row| {
            if (row.Id != id) continue;
            drop_id = row.DropId;
            break;
        }
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_rv_task, id, 1);
        try pending_drops.append(ctx.alloc.arena, drop_id);
    }
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .InternalError;

    for (pending_drops.items) |pending_drop| {
        grantDrop(ctx, pending_drop, "rover_rogue_task");
    }
    return .Success;
}

pub fn roverRogueUnlockTalent(ctx: simple_activity2.Ctx, activity_id_hint: i32, talent_id: i32) !pb.ErrorCode {
    const activity_id = resolveActivityId(ctx.assets, activity_id_hint, .RoverRogue);
    if (activity_id == 0) return .ErrActivityNotOpenTip;
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    if (simple_activity2.getValue(info, activity_id, grp_rv_talent, talent_id) > 0) return .RequestParamError;
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_rv_talent, talent_id, 1);
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .InternalError;
    return .Success;
}

pub fn build(ctx: simple_activity2.BuildContext, activity_type: pb.ActivityType) !?DataField {
    switch (activity_type) {
        .TrapDefense => return .{ .ActivityTrapDefenseData = try buildTrapDefense(ctx) },
        .Kurotato => return .{ .KurotatoActivityData = try buildKurotato(ctx) },
        .FloroRanchActivity => return .{ .FloroRanchActivityData = try buildFloroRanch(ctx) },
        .Survivors => return .{ .SurvivorsActivityData = try buildSurvivors(ctx) },
        .Rhythm => return .{ .RhythmActivityPb = try buildRhythm(ctx) },
        .SpringFestivalActivity => return .{ .SpringFestivalActivityInfo = try buildSpringFestival(ctx) },
        .PinballActivity => return .{ .PinballActivityData = try buildPinball(ctx) },
        .RoverRogue => return .{ .RoverRogueActivityData = try buildRoverRogue(ctx) },
        else => return null,
    }
}
