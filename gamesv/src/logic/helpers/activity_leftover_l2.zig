const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const Assets = @import("../../data/Assets.zig");
const mem = @import("../../mem.zig");
const FileSystem = common.FileSystem;
const activity_progress = @import("activity_progress.zig");
const activity_reward = @import("activity_reward.zig");
const simple_activity2 = @import("simple_activity2.zig");
const ActivityProgressInfo = @import("../../fs/ActivityProgressInfo.zig");

const log = std.log.scoped(.activity_leftover_l2);
const DataField = @FieldType(pb.ActivityData, "Data");

// State groups 4500-4599 (Morale / FlagChallenge).

fn clampI32(v: i64) i32 {
    if (v > std.math.maxInt(i32)) return std.math.maxInt(i32);
    if (v < std.math.minInt(i32)) return std.math.minInt(i32);
    return @intCast(v);
}

fn activityTypeMatches(assets: *const Assets, activity_id: i32, activity_type: pb.ActivityType) bool {
    const type_int = @intFromEnum(activity_type);
    for (assets.tables.activity.items) |cfg| {
        if (cfg.Id != activity_id) continue;
        return cfg.Type == type_int;
    }
    return false;
}

fn findActivityIdOfType(assets: *const Assets, activity_type: pb.ActivityType) i32 {
    const type_int = @intFromEnum(activity_type);
    for (assets.tables.activity.items) |cfg| {
        if (cfg.HideActivity) continue;
        if (cfg.Type == type_int) return cfg.Id;
    }
    return 0;
}

// =====================================================================
// Morale (ActivityType 54)
// =====================================================================

const grp_morale_flag: i32 = 4501; // key = flag id, value = box received count
const grp_morale_area_box: i32 = 4502; // key = area id, value = explore box count
const grp_morale_reward: i32 = 4503; // key = reward index id, value = 1
const grp_morale_area_pos: i32 = 4504;

fn moraleUnlockConditionMet(_: *const Assets, _: ActivityProgressInfo) bool {
    // No condition table drives the morale flag unlock on the private server;
    // every flag whose stronghold belongs to an existing area starts unlocked.
    return true;
}

fn moraleFlagBoxTotal(assets: *const Assets, flag_id: i32) i32 {
    // A flag's box total is the number of strongholds on its level.
    var level_id: i32 = 0;
    for (assets.tables.flag_stronghold.items) |row| {
        if (row.Id != flag_id) continue;
        level_id = row.ChallengeLevelId;
        break;
    }
    if (level_id == 0) return 1;
    var count: i32 = 0;
    for (assets.tables.flag_stronghold.items) |row| {
        if (row.ChallengeLevelId != level_id) continue;
        count += 1;
    }
    return @max(count, 1);
}

pub fn buildMorale(ctx: simple_activity2.BuildContext) !pb.ActivityMoraleData {
    const info = simple_activity2.loadInfo(ctx.fs, ctx.allocator, ctx.player_id);
    var data: pb.ActivityMoraleData = .{};

    for (ctx.assets.tables.morale_area.items) |row| {
        const received = clampI32(simple_activity2.getValue(info, ctx.activity_id, grp_morale_area_box, row.Id));
        try data.AreaData.append(ctx.allocator, .{
            .AreaDataId = row.Id,
            .ExploreBoxReceivedCount = received,
        });
    }

    // Morale progress rewards come from the client's own score table; the
    // server only tracks the claimed set, which rides the claim response.
    for (ctx.assets.tables.flag_stronghold.items) |row| {
        const received = clampI32(simple_activity2.getValue(info, ctx.activity_id, grp_morale_flag, row.Id));
        try data.MoraleFlags.append(ctx.allocator, .{
            .FlagId = row.Id,
            .BoxReceivedCount = received,
            .BoxTotalCount = moraleFlagBoxTotal(ctx.assets, row.Id),
        });
    }
    return data;
}

pub const MoraleProgressClaim = struct {
    code: pb.ErrorCode = .Success,
    claimed_ids: std.ArrayList(i32) = .empty,
};

// 18660 F91 {14 BVn rewardIds} -> 24387 N91 {10 BVn, 12 Q4n}
pub fn claimMoraleProgress(
    ctx: simple_activity2.Ctx,
    activity_id_hint: i32,
    reward_ids: []const i32,
) !MoraleProgressClaim {
    var result: MoraleProgressClaim = .{};
    var activity_id = activity_id_hint;
    if (activity_id <= 0) activity_id = findActivityIdOfType(ctx.assets, .MoraleActivity);
    if (!activityTypeMatches(ctx.assets, activity_id, .MoraleActivity)) {
        result.code = .ErrActivityNotOpenTip;
        return result;
    }
    if (reward_ids.len == 0) return result;
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    for (reward_ids) |reward_id| {
        if (simple_activity2.isClaimed(info, activity_id, grp_morale_reward, reward_id)) {
            result.code = .RequestParamError;
            return result;
        }
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_morale_reward, reward_id, 1);
        try result.claimed_ids.append(ctx.alloc.arena, reward_id);
    }
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) {
        result.code = .InternalError;
        return result;
    }
    return result;
}

// 17542 duu {} -> 29731 muu {8 puu area id}
pub fn getMoraleAreaId(ctx: simple_activity2.Ctx, activity_id_hint: i32) !i32 {
    var activity_id = activity_id_hint;
    if (activity_id <= 0) activity_id = findActivityIdOfType(ctx.assets, .MoraleActivity);
    const info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    const stored = clampI32(simple_activity2.getValue(info, activity_id, grp_morale_area_pos, 0));
    if (stored > 0) return stored;
    // Default to the lowest area id.
    var first: i32 = 0;
    for (ctx.assets.tables.morale_area.items) |row| {
        if (first == 0 or row.Id < first) first = row.Id;
    }
    return first;
}

pub const MoraleExploreBoxInfo = struct {
    code: pb.ErrorCode = .Success,
    area_id: i32 = 0,
    entity_ids: std.ArrayList(i32) = .empty,
};

// 26624 pUu {11 puu areaId} -> 23584 vUu {14 PSs entityIds, 9 puu, 3 Q4n}
pub fn moraleExploreBoxTrack(
    ctx: simple_activity2.Ctx,
    activity_id_hint: i32,
    area_id: i32,
) !MoraleExploreBoxInfo {
    var result: MoraleExploreBoxInfo = .{};
    var activity_id = activity_id_hint;
    if (activity_id <= 0) activity_id = findActivityIdOfType(ctx.assets, .MoraleActivity);
    var resolved_area = area_id;
    if (resolved_area <= 0) {
        resolved_area = try getMoraleAreaId(ctx, activity_id);
    }
    result.area_id = resolved_area;
    const info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    const received = clampI32(simple_activity2.getValue(info, activity_id, grp_morale_area_box, resolved_area));
    for (ctx.assets.tables.morale_area.items) |row| {
        if (row.Id != resolved_area) continue;
        // ExploreBox holds entity config ids; the client marks each one as a
        // tracked treasure box. Rows already received are skipped.
        for (row.ExploreBox, 0..) |entity_id, index| {
            if (@as(i32, @intCast(index)) < received) continue;
            try result.entity_ids.append(ctx.alloc.arena, entity_id);
        }
        break;
    }
    return result;
}

// =====================================================================
// FlagChallenge (ActivityType 86)
// =====================================================================

const grp_flag_task_claimed: i32 = 4511;
const grp_flag_level_passed: i32 = 4512;
const grp_flag_stronghold_passed: i32 = 4513;
const grp_flag_role_exp: i32 = 4514;
const grp_flag_unlock_teleporter: i32 = 4515;

pub fn buildFlagChallenge(ctx: simple_activity2.BuildContext) !pb.FlagChallengeActivityInfo {
    const info = simple_activity2.loadInfo(ctx.fs, ctx.allocator, ctx.player_id);
    var data: pb.FlagChallengeActivityInfo = .{};

    for (ctx.assets.tables.flag_challenge_task.items) |row| {
        if (row.ActivityId != ctx.activity_id) continue;
        const claimed = simple_activity2.isClaimed(info, ctx.activity_id, grp_flag_task_claimed, row.Id);
        try data.ConditionTasks.append(ctx.allocator, .{
            .Id = row.Id,
            .Current = if (claimed) 1 else 1,
            .Target = 1,
            .Status = if (claimed) .ConditionTaskTaken else .ConditionTaskFinish,
        });
    }

    for (ctx.assets.tables.flag_challenge_level.items) |row| {
        if (row.ActivityId != ctx.activity_id) continue;
        const passed = simple_activity2.getValue(info, ctx.activity_id, grp_flag_level_passed, row.Id) > 0;
        // 1 = unlocked (the client's level refresh compares Y4n == 1)
        try data.FlagChallengeLevelInfos.append(ctx.allocator, .{
            .Id = row.Id,
            .UnlockTime = ctx.now - 86400,
            .State = if (passed) 2 else 1,
        });
    }

    for (ctx.assets.tables.flag_stronghold.items) |row| {
        const passed = simple_activity2.getValue(info, ctx.activity_id, grp_flag_stronghold_passed, row.Id) > 0;
        try data.FlagStrongholdInfos.append(ctx.allocator, .{
            .Id = row.Id,
            .IsPass = passed,
        });
    }

    const exp = clampI32(simple_activity2.getValue(info, ctx.activity_id, grp_flag_role_exp, 0));
    var per_level: i32 = 1;
    for (ctx.assets.tables.flag_challenge_role_level.items) |row| {
        if (row.ActivityId != ctx.activity_id) continue;
        if (row.Level < 1) continue;
        per_level = row.Experience;
        break;
    }
    data.FlagChallengeRoleLevelInfo = .{ .PerLevel = per_level, .PerExp = exp };

    for (ctx.assets.tables.flag_stronghold.items) |row| {
        const unlocked = simple_activity2.getValue(info, ctx.activity_id, grp_flag_unlock_teleporter, row.Id) > 0;
        if (!unlocked) continue;
        try data.UnlockTeleporterId.append(ctx.allocator, row.MarkId);
    }
    return data;
}

// 19079 A2g {14 $2g taskIds, 15 w6n activityId} -> 20586 D2g {3 Q4n}
pub fn claimFlagChallengeTasks(
    ctx: simple_activity2.Ctx,
    activity_id_hint: i32,
    task_ids: []const i32,
) !pb.ErrorCode {
    var activity_id = activity_id_hint;
    if (activity_id <= 0) activity_id = findActivityIdOfType(ctx.assets, .FlagChallenge);
    if (!activityTypeMatches(ctx.assets, activity_id, .FlagChallenge)) return .ErrActivityNotOpenTip;
    if (task_ids.len == 0) return .RequestParamError;
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    var rows: std.ArrayList(Assets.DataTables.FlagChallengeTask) = .empty;
    for (task_ids) |task_id| {
        const row = ctx.assets.tables.flag_challenge_task.getDataById(task_id) orelse {
            return .RequestParamError;
        };
        if (row.ActivityId != activity_id) return .RequestParamError;
        for (rows.items) |existing| {
            if (existing.Id == row.Id) return .RequestParamError;
        }
        if (simple_activity2.isClaimed(info, activity_id, grp_flag_task_claimed, row.Id)) {
            return .RequestParamError;
        }
        try rows.append(ctx.alloc.arena, row);
    }
    for (rows.items) |row| {
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_flag_task_claimed, row.Id, 1);
    }
    var drop_ids: std.ArrayList(i32) = .empty;
    for (rows.items) |row| {
        if (row.DropId > 0) try drop_ids.append(ctx.alloc.arena, row.DropId);
    }
    const save = activity_progress.prepareSave(ctx.alloc.arena, ctx.player_id, info) catch return .InternalError;
    _ = activity_reward.grantDropsWithSaves(ctx.reward(), drop_ids.items, &.{save}) catch |err| {
        log.err("failed to commit flag_challenge: {t}", .{err});
        return .InternalError;
    };
    return .Success;
}

// Flag challenge exp: granted by the activity's exp item (FlagChallengeActivity
// ExpItemId) whenever the client reports progress; the box exp item
// (BoxExpItemId) is bound to strongholds.
pub fn addFlagChallengeExp(ctx: simple_activity2.Ctx, activity_id_hint: i32, delta: i32) !i32 {
    var activity_id = activity_id_hint;
    if (activity_id <= 0) activity_id = findActivityIdOfType(ctx.assets, .FlagChallenge);
    if (delta <= 0) return 0;
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    info = try activity_progress.add(ctx.alloc.arena, info, activity_id, grp_flag_role_exp, 0, delta);
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return 0;
    return clampI32(simple_activity2.getValue(info, activity_id, grp_flag_role_exp, 0));
}

// =====================================================================
// builder dispatch
// =====================================================================

pub fn build(
    ctx: simple_activity2.BuildContext,
    activity_type: pb.ActivityType,
) !?DataField {
    switch (activity_type) {
        .MoraleActivity => {
            const out: DataField = .{ .ActivityMoraleData = try buildMorale(ctx) };
            return out;
        },
        .FlagChallenge => {
            const out: DataField = .{ .FlagChallengeActivityInfo = try buildFlagChallenge(ctx) };
            return out;
        },
        else => return null,
    }
}
