const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const Assets = @import("../../data/Assets.zig");
const mem = @import("../../mem.zig");
const FileSystem = common.FileSystem;
const activity_progress = @import("activity_progress.zig");
const activity_reward = @import("activity_reward.zig");
const simple_activity2 = @import("simple_activity2.zig");
const condition_eval = @import("condition_eval.zig");
const ActivityProgressInfo = @import("../../fs/ActivityProgressInfo.zig");

const log = std.log.scoped(.activity_leftover_l3);
const DataField = @FieldType(pb.ActivityData, "Data");

// State groups 4600-4699 (Ciaccona / DreamLink RogueWhiteCat).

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

fn resolveActivityId(assets: *const Assets, hint: i32, activity_type: pb.ActivityType) i32 {
    if (hint > 0 and activityTypeMatches(assets, hint, activity_type)) return hint;
    return findActivityIdOfType(assets, activity_type);
}

pub fn resolveCiacconaActivityId(assets: *const Assets, hint: i32) i32 {
    return resolveActivityId(assets, hint, .CiacconaActivity);
}

// =====================================================================
// Ciaccona (ActivityType 48)
// =====================================================================

const grp_ciac_sub_finished: i32 = 4601;
const grp_ciac_sub_rewarded: i32 = 4602;
const grp_ciac_choice_unlocked: i32 = 4603;
const grp_ciac_ending_rewarded: i32 = 4604;
const grp_ciac_progress_rewarded: i32 = 4605;
const grp_ciac_inspiration: i32 = 4606;
const grp_ciac_inspiration_time: i32 = 4607;

fn ciacconaChapterContainsSubEnding(chapter: Assets.DataTables.CiacconaGalChapter, sub_id: i32) bool {
    if (chapter.SubEnding1 == sub_id) return true;
    if (chapter.SubEnding2 == sub_id) return true;
    if (chapter.SubEnding3 == sub_id) return true;
    return false;
}

fn ciacconaFindChapter(assets: *const Assets, chapter_id: i32) ?Assets.DataTables.CiacconaGalChapter {
    return assets.tables.ciaccona_gal_chapter.getDataById(chapter_id);
}

fn ciacconaChapterContainsChoice(assets: *const Assets, chapter: Assets.DataTables.CiacconaGalChapter, choice_id: i32) bool {
    for (chapter.Steps) |step_id| {
        const step = assets.tables.ciaccona_gal_step.getDataById(step_id) orelse continue;
        for (step.Choices) |entry| {
            if (entry == choice_id) return true;
        }
    }
    return false;
}

fn ciacconaConditionParamInt(params: std.json.Value, key: []const u8) ?i32 {
    if (params != .object) return null;
    const value = params.object.get(key) orelse return null;
    return switch (value) {
        .integer => |n| std.math.cast(i32, n),
        .float => |f| blk: {
            if (!std.math.isFinite(f)) break :blk null;
            if (f < @as(f64, @floatFromInt(std.math.minInt(i32))) or f > @as(f64, @floatFromInt(std.math.maxInt(i32)))) break :blk null;
            break :blk @as(i32, @intFromFloat(f));
        },
        .string => |s| std.fmt.parseInt(i32, s, 10) catch null,
        else => null,
    };
}

/// Public so the generic condition evaluator can answer the same
/// CiacconaActivityResult question for gates outside this module (the Dango
/// Monopoly task list gates 2 of its 16 rows on it, reached through
/// condition_eval.evaluateGroup, which never called this file's private walk).
pub fn ciacconaEndingReached(assets: *const Assets, info: ActivityProgressInfo, activity_id: i32, ending_id: i32) bool {
    if (ending_id <= 0) return false;
    if (simple_activity2.getValue(info, activity_id, grp_ciac_ending_rewarded, ending_id) > 0) return true;
    for (assets.tables.ciaccona_gal_sub_ending.items) |sub| {
        if (sub.TriggerEnding != ending_id) continue;
        if (simple_activity2.getValue(info, activity_id, grp_ciac_sub_finished, sub.Id) > 0) return true;
    }
    return false;
}

fn ciacconaConditionSatisfied(
    assets: *const Assets,
    info: ActivityProgressInfo,
    activity_id: i32,
    cond_ctx: ?condition_eval.Ctx,
    condition_id: i32,
) bool {
    return ciacconaConditionSatisfiedDepth(assets, info, activity_id, cond_ctx, condition_id, 0);
}

fn ciacconaConditionSatisfiedDepth(
    assets: *const Assets,
    info: ActivityProgressInfo,
    activity_id: i32,
    cond_ctx: ?condition_eval.Ctx,
    condition_id: i32,
    depth: u8,
) bool {
    if (condition_id == 0) return true;
    if (depth > 8) return false;
    if (assets.tables.condition.getDataById(condition_id)) |condition| {
        if (std.mem.eql(u8, condition.Type, "CiacconaChapterResult")) {
            const result_id = ciacconaConditionParamInt(condition.LimitParams, "ChapterResult") orelse return false;
            return simple_activity2.getValue(info, activity_id, grp_ciac_sub_finished, result_id) > 0;
        }
        if (std.mem.eql(u8, condition.Type, "CiacconaActivityResult")) {
            const result_id = ciacconaConditionParamInt(condition.LimitParams, "ActivityResult") orelse return false;
            return ciacconaEndingReached(assets, info, activity_id, result_id);
        }
        if (cond_ctx) |cc| return condition_eval.evaluateCondition(cc, condition_id, depth);
        return false;
    }
    if (assets.tables.condition_group.getDataById(condition_id)) |group| {
        if (group.GroupId.len == 0) return true;
        var satisfied: usize = 0;
        for (group.GroupId) |child_id| {
            if (ciacconaConditionSatisfiedDepth(assets, info, activity_id, cond_ctx, child_id, depth + 1)) satisfied += 1;
        }
        return switch (group.Relation) {
            0 => satisfied == group.GroupId.len,
            1 => satisfied > 0,
            else => false,
        };
    }
    if (cond_ctx) |cc| return condition_eval.evaluateCondition(cc, condition_id, depth);
    return false;
}

const InspirationState = struct {
    count: i32,
    refresh_time: i64,
};

fn ciacconaInspirationState(
    assets: *const Assets,
    info: ActivityProgressInfo,
    activity_id: i32,
    now: i64,
) InspirationState {
    var count: i64 = simple_activity2.getValue(info, activity_id, grp_ciac_inspiration, 0);
    var refresh: i64 = simple_activity2.getValue(info, activity_id, grp_ciac_inspiration_time, 0);
    const cfg: ?Assets.DataTables.CiacconaActivityConfig = blk: {
        if (assets.tables.ciaccona_activity_config.getDataById(activity_id)) |row| break :blk row;
        if (assets.tables.ciaccona_activity_config.items.len > 0) break :blk assets.tables.ciaccona_activity_config.items[0];
        break :blk null;
    };
    if (cfg) |row| {
        const init_value: i64 = @max(row.InspirationInitValue, 0);
        const max_value: i64 = @max(row.InspirationMaxValue, @max(init_value, 1));
        const recover_sec: i64 = @max(row.InspirationRecoverSec, 0);
        if (refresh <= 0) {
            if (count <= 0) count = init_value;
            refresh = now + recover_sec;
        }
        if (recover_sec > 0 and now >= refresh) {
            if (count < max_value) {
                const gains = @divTrunc(now - refresh, recover_sec);
                if (gains > 0) {
                    count = @min(max_value, count + gains);
                    refresh += gains * recover_sec;
                }
            }
            // Do not bank idle time while already at the inspiration cap;
            // otherwise the first spend after idling would instantly refund.
            if (count >= max_value) {
                refresh = now + recover_sec;
            }
        }
        count = @min(count, max_value);
    }
    return .{
        .count = clampI32(count),
        .refresh_time = refresh,
    };
}

fn ciacconaChapterUnlocked(
    assets: *const Assets,
    cond_ctx: ?condition_eval.Ctx,
    chapter_id: i32,
) bool {
    for (assets.tables.ciaccona_chapter_slot.items) |slot| {
        if (slot.ChapterId != chapter_id) continue;
        if (slot.UnlockCondition == 0) return true;
        if (cond_ctx) |cc| return condition_eval.evaluateGroup(cc, slot.UnlockCondition);
        return false;
    }
    return true;
}

fn ciacconaBuildCondCtx(ctx: simple_activity2.BuildContext) ?condition_eval.Ctx {
    const basic = ctx.basic_comp orelse return null;
    return .{
        .assets = ctx.assets,
        .basic_comp = basic,
        .inventory_comp = ctx.inventory_comp,
        .quest_comp = ctx.quest_comp,
        .side_quest_comp = ctx.side_quest_comp,
        .echo_comp = ctx.echo_comp,
        .dungeon_comp = ctx.dungeon_comp,
    };
}

pub fn buildCiaccona(ctx: simple_activity2.BuildContext) !pb.ActivityCiacconaGalData {
    const assets = ctx.assets;
    const info = simple_activity2.loadInfo(ctx.fs, ctx.allocator, ctx.player_id);
    var data: pb.ActivityCiacconaGalData = .{};

    const cond_ctx = ciacconaBuildCondCtx(ctx);
    for (assets.tables.ciaccona_gal_chapter.items) |chapter| {
        var sub_endings: std.ArrayList(pb.CiacconaGalSubEndingData) = .empty;
        for (assets.tables.ciaccona_gal_sub_ending.items) |sub| {
            if (!ciacconaChapterContainsSubEnding(chapter, sub.Id)) continue;
            const finished = simple_activity2.getValue(info, ctx.activity_id, grp_ciac_sub_finished, sub.Id) > 0;
            const rewarded = simple_activity2.getValue(info, ctx.activity_id, grp_ciac_sub_rewarded, sub.Id) > 0;
            try sub_endings.append(ctx.allocator, .{
                .SubEndingDataId = sub.Id,
                .IsFinished = finished,
                .IsRewarded = rewarded,
            });
        }
        var choices: std.ArrayList(pb.CiacconaGalChoiceData) = .empty;
        for (assets.tables.ciaccona_gal_choice.items) |choice| {
            if (!ciacconaChapterContainsChoice(assets, chapter, choice.Id)) continue;
            const unlocked = simple_activity2.getValue(info, ctx.activity_id, grp_ciac_choice_unlocked, choice.Id) > 0;
            try choices.append(ctx.allocator, .{
                .ChoiceDataId = choice.Id,
                .SecondState = unlocked,
                .FirstState = unlocked,
            });
        }
        try data.ChapterData.append(ctx.allocator, .{
            .ChapterDataId = chapter.Id,
            .CanUnlock = ciacconaChapterUnlocked(assets, cond_ctx, chapter.Id),
            .CiacconaGalSubEndingData = sub_endings,
            .CiacconaGalChoiceData = choices,
        });
    }

    for (assets.tables.ciaccona_activity_reward.items) |row| {
        const rewarded = simple_activity2.getValue(info, ctx.activity_id, grp_ciac_progress_rewarded, row.Id) > 0;
        const condition_ok = row.CondGroupId <= 0 or ciacconaConditionSatisfied(assets, info, ctx.activity_id, cond_ctx, row.CondGroupId);
        try data.ProgressRewardData.append(ctx.allocator, .{
            .RewardDataId = row.Id,
            .CanReceive = !rewarded and condition_ok,
            .IsRewarded = rewarded,
        });
    }

    for (assets.tables.ciaccona_gal_ending.items) |row| {
        const rewarded = simple_activity2.getValue(info, ctx.activity_id, grp_ciac_ending_rewarded, row.Id) > 0;
        try data.EndingData.append(ctx.allocator, .{
            .SubEndingDataId = row.Id,
            .IsRewarded = rewarded,
        });
    }

    const has_cfg = assets.tables.ciaccona_activity_config.items.len > 0;
    const inspiration = ciacconaInspirationState(assets, info, ctx.activity_id, ctx.now);
    data.CiacconaGalInspirationData = .{
        .InspirationCount = if (has_cfg) inspiration.count else 0,
        .RefreshTime = inspiration.refresh_time,
    };
    var state1 = false;
    var state2 = false;
    const cfg: ?Assets.DataTables.CiacconaActivityConfig = if (assets.tables.ciaccona_activity_config.getDataById(ctx.activity_id)) |row|
        row
    else if (has_cfg)
        assets.tables.ciaccona_activity_config.items[0]
    else
        null;
    if (cfg) |row| {
        state1 = row.State1UnlockCondition == 0 or ciacconaConditionSatisfied(assets, info, ctx.activity_id, cond_ctx, row.State1UnlockCondition);
        state2 = row.State2UnlockCondition == 0 or ciacconaConditionSatisfied(assets, info, ctx.activity_id, cond_ctx, row.State2UnlockCondition);
    }
    data.State2Unlock = state1;
    data.State3Unlock = state2;
    data.RewardStartTime = ctx.now - 86400;
    data.RewardEndTime = std.math.maxInt(i64);
    return data;
}

pub fn ciacconaChapters40(
    allocator: std.mem.Allocator,
    chapters: []const pb.CiacconaGalChapterData,
) !std.ArrayList(pb.CiacconaChapterPbData) {
    var out: std.ArrayList(pb.CiacconaChapterPbData) = .empty;
    for (chapters) |chapter| {
        var results: std.ArrayList(pb.CiacconaChapterResultPbData) = .empty;
        for (chapter.CiacconaGalSubEndingData.items) |sub| {
            try results.append(allocator, .{
                .ResultId = sub.SubEndingDataId,
                .Finish = sub.IsFinished,
                .TakeReward = sub.IsRewarded,
            });
        }
        var choices: std.ArrayList(pb.CiacconaChapterChoicePbData) = .empty;
        for (chapter.CiacconaGalChoiceData.items) |choice| {
            try choices.append(allocator, .{
                .ChoiceId = choice.ChoiceDataId,
                .InspirationUnlock = choice.SecondState,
                .ConditionUnlock = choice.FirstState,
            });
        }
        try out.append(allocator, .{
            .CharacterId = chapter.ChapterDataId,
            .Unlock = chapter.CanUnlock,
            .ResultDatas = results,
            .ChoiceDatas = choices,
        });
    }
    return out;
}

pub fn ciacconaScheduleRewards40(
    allocator: std.mem.Allocator,
    rewards: []const pb.CiacconaGalRewardData,
) !std.ArrayList(pb.CiacconaScheduleRewardPbData) {
    var out: std.ArrayList(pb.CiacconaScheduleRewardPbData) = .empty;
    for (rewards) |reward| {
        try out.append(allocator, .{
            .RewardId = reward.RewardDataId,
            .CanReward = reward.CanReceive,
            .TakeReward = reward.IsRewarded,
        });
    }
    return out;
}

pub fn ciacconaActivityResults40(
    allocator: std.mem.Allocator,
    endings: []const pb.CiacconaGalEndingData,
) !std.ArrayList(pb.CiacconaActivityResultPbData) {
    var out: std.ArrayList(pb.CiacconaActivityResultPbData) = .empty;
    for (endings) |ending| {
        try out.append(allocator, .{
            .ResultId = ending.SubEndingDataId,
            .TakeReward = ending.IsRewarded,
        });
    }
    return out;
}

pub fn ciacconaInspiration40(src: pb.CiacconaGalInspirationData) pb.CiacconaInspirationPbData {
    return .{
        .Inspiration = src.InspirationCount,
        .RefreshTime = src.RefreshTime,
    };
}

pub const CiacconaClaim = struct {
    code: pb.ErrorCode = .Success,
};

// 28807 O3c {8 w6n, 10 g4c chapter, 11 u4c subEnding} -> 19681 q3c {12 Q4n}
pub fn finishCiacconaSubEnding(
    ctx: simple_activity2.Ctx,
    activity_id_hint: i32,
    chapter_id: i32,
    sub_ending_id: i32,
) !CiacconaClaim {
    var result: CiacconaClaim = .{};
    const activity_id = resolveActivityId(ctx.assets, activity_id_hint, .CiacconaActivity);
    if (activity_id == 0) {
        result.code = .ErrActivityNotOpenTip;
        return result;
    }
    var chapter: ?Assets.DataTables.CiacconaGalChapter = null;
    for (ctx.assets.tables.ciaccona_gal_chapter.items) |row| {
        if (row.Id == chapter_id) {
            chapter = row;
            break;
        }
    }
    const ch = chapter orelse {
        result.code = .RequestParamError;
        return result;
    };
    if (!ciacconaChapterContainsSubEnding(ch, sub_ending_id)) {
        result.code = .RequestParamError;
        return result;
    }
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    if (simple_activity2.getValue(info, activity_id, grp_ciac_sub_finished, sub_ending_id) > 0) {
        result.code = .RequestParamError;
        return result;
    }
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_ciac_sub_finished, sub_ending_id, 1);
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) {
        result.code = .InternalError;
        return result;
    }
    return result;
}

// 19608 N3c {2 l4c choice, 4 g4c chapter, 14 w6n} -> 23610 V3c {3 Q4n}
pub fn unlockCiacconaChoice(
    ctx: simple_activity2.Ctx,
    activity_id_hint: i32,
    chapter_id: i32,
    choice_id: i32,
) !CiacconaClaim {
    var result: CiacconaClaim = .{};
    const activity_id = resolveActivityId(ctx.assets, activity_id_hint, .CiacconaActivity);
    if (activity_id == 0) {
        result.code = .ErrActivityNotOpenTip;
        return result;
    }
    const chapter = ciacconaFindChapter(ctx.assets, chapter_id) orelse {
        result.code = .RequestParamError;
        return result;
    };
    if (!ciacconaChapterContainsChoice(ctx.assets, chapter, choice_id)) {
        result.code = .RequestParamError;
        return result;
    }
    var required: i32 = 0;
    var found = false;
    for (ctx.assets.tables.ciaccona_gal_choice.items) |row| {
        if (row.Id != choice_id) continue;
        found = true;
        required = row.RequiredInspiration;
        break;
    }
    if (!found) {
        result.code = .RequestParamError;
        return result;
    }
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    if (!ciacconaChapterUnlocked(ctx.assets, ctx.conditionCtx(), chapter_id)) {
        result.code = .RequestParamError;
        return result;
    }
    if (simple_activity2.getValue(info, activity_id, grp_ciac_choice_unlocked, choice_id) > 0) {
        result.code = .RequestParamError;
        return result;
    }
    const now = std.Io.Clock.real.now(ctx.io).toSeconds();
    const insp = ciacconaInspirationState(ctx.assets, info, activity_id, now);
    if (required > 0 and insp.count < required) {
        result.code = .RequestParamError;
        return result;
    }
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_ciac_inspiration, 0, clampI32(@as(i32, insp.count) - required));
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_ciac_inspiration_time, 0, insp.refresh_time);
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_ciac_choice_unlocked, choice_id, 1);
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) {
        result.code = .InternalError;
        return result;
    }
    return result;
}

// 24597 G3c {6 u4c subEnding, 11 w6n, 13 g4c} -> 15304 F3c {14 Q4n}
pub fn claimCiacconaSubEndingReward(
    ctx: simple_activity2.Ctx,
    activity_id_hint: i32,
    chapter_id: i32,
    sub_ending_id: i32,
) !CiacconaClaim {
    var result: CiacconaClaim = .{};
    const activity_id = resolveActivityId(ctx.assets, activity_id_hint, .CiacconaActivity);
    if (activity_id == 0) {
        result.code = .ErrActivityNotOpenTip;
        return result;
    }
    const chapter = ciacconaFindChapter(ctx.assets, chapter_id) orelse {
        result.code = .RequestParamError;
        return result;
    };
    if (!ciacconaChapterContainsSubEnding(chapter, sub_ending_id)) {
        result.code = .RequestParamError;
        return result;
    }
    var drop_id: i32 = 0;
    var found = false;
    for (ctx.assets.tables.ciaccona_gal_sub_ending.items) |row| {
        if (row.Id != sub_ending_id) continue;
        found = true;
        drop_id = row.Reward;
        break;
    }
    if (!found) {
        result.code = .RequestParamError;
        return result;
    }
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    if (simple_activity2.getValue(info, activity_id, grp_ciac_sub_finished, sub_ending_id) <= 0) {
        result.code = .RequestParamError;
        return result;
    }
    if (simple_activity2.getValue(info, activity_id, grp_ciac_sub_rewarded, sub_ending_id) > 0) {
        result.code = .RequestParamError;
        return result;
    }
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_ciac_sub_rewarded, sub_ending_id, 1);
    const save = activity_progress.prepareSave(ctx.alloc.arena, ctx.player_id, info) catch {
        result.code = .InternalError;
        return result;
    };
    _ = activity_reward.grantDropWithSaves(ctx.reward(), if (drop_id > 0) drop_id else 0, &.{save}) catch |err| {
        log.err("failed to commit ciaccona_sub_ending: {t}", .{err});
        result.code = .InternalError;
        return result;
    };
    return result;
}

pub const CiacconaEndingClaim = struct {
    code: pb.ErrorCode = .Success,
    claimed_ids: std.ArrayList(i32) = .empty,
};

// 19569 j3c {8 u4c ending, 10 w6n} -> 18003 H3c {10 C4c, 6 Q4n}
pub fn claimCiacconaEndingReward(
    ctx: simple_activity2.Ctx,
    activity_id_hint: i32,
    ending_id: i32,
) !CiacconaEndingClaim {
    var result: CiacconaEndingClaim = .{};
    const activity_id = resolveActivityId(ctx.assets, activity_id_hint, .CiacconaActivity);
    if (activity_id == 0) {
        result.code = .ErrActivityNotOpenTip;
        return result;
    }
    var drop_id: i32 = 0;
    var found = false;
    for (ctx.assets.tables.ciaccona_gal_ending.items) |row| {
        if (row.Id != ending_id) continue;
        found = true;
        drop_id = row.Reward;
        break;
    }
    if (!found) {
        result.code = .RequestParamError;
        return result;
    }
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    if (simple_activity2.getValue(info, activity_id, grp_ciac_ending_rewarded, ending_id) > 0) {
        result.code = .RequestParamError;
        return result;
    }
    if (!ciacconaEndingReached(ctx.assets, info, activity_id, ending_id)) {
        result.code = .RequestParamError;
        return result;
    }
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_ciac_ending_rewarded, ending_id, 1);
    const save = activity_progress.prepareSave(ctx.alloc.arena, ctx.player_id, info) catch {
        result.code = .InternalError;
        return result;
    };
    _ = activity_reward.grantDropWithSaves(ctx.reward(), if (drop_id > 0) drop_id else 0, &.{save}) catch |err| {
        log.err("failed to commit ciaccona_ending: {t}", .{err});
        result.code = .InternalError;
        return result;
    };
    try result.claimed_ids.append(ctx.alloc.arena, ending_id);
    return result;
}

// 15291 $3c {9 N6n rewardId, 12 w6n} -> 24763 W3c {14 Q4n}
pub fn claimCiacconaProgressReward(
    ctx: simple_activity2.Ctx,
    activity_id_hint: i32,
    reward_id: i32,
) !CiacconaClaim {
    var result: CiacconaClaim = .{};
    const activity_id = resolveActivityId(ctx.assets, activity_id_hint, .CiacconaActivity);
    if (activity_id == 0) {
        result.code = .ErrActivityNotOpenTip;
        return result;
    }
    var drop_id: i32 = 0;
    var cond_group_id: i32 = 0;
    var found = false;
    for (ctx.assets.tables.ciaccona_activity_reward.items) |row| {
        if (row.Id != reward_id) continue;
        if (row.ActivityId != 0 and row.ActivityId != activity_id) continue;
        found = true;
        drop_id = row.RewardId;
        cond_group_id = row.CondGroupId;
        break;
    }
    if (!found) {
        result.code = .RequestParamError;
        return result;
    }
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    if (simple_activity2.getValue(info, activity_id, grp_ciac_progress_rewarded, reward_id) > 0) {
        result.code = .RequestParamError;
        return result;
    }
    if (!ciacconaConditionSatisfied(ctx.assets, info, activity_id, ctx.conditionCtx(), cond_group_id)) {
        result.code = .RequestParamError;
        return result;
    }
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_ciac_progress_rewarded, reward_id, 1);
    const save = activity_progress.prepareSave(ctx.alloc.arena, ctx.player_id, info) catch {
        result.code = .InternalError;
        return result;
    };
    _ = activity_reward.grantDropWithSaves(ctx.reward(), if (drop_id > 0) drop_id else 0, &.{save}) catch |err| {
        log.err("failed to commit ciaccona_progress: {t}", .{err});
        result.code = .InternalError;
        return result;
    };
    return result;
}

// =====================================================================
// DreamLink RogueWhiteCat (ActivityType 26)
// =====================================================================

const grp_dream_progress: i32 = 4620;
const grp_dream_energy_claimed: i32 = 4621;
const grp_dream_limit_claimed: i32 = 4622;
const grp_dream_boss_claimed: i32 = 4623;
const grp_dream_inst_unlocked: i32 = 4624;
const grp_dream_run_task_done: i32 = 4625;

pub fn buildDreamLink(ctx: simple_activity2.BuildContext) !pb.DreamLinkActivityData {
    const assets = ctx.assets;
    const info = simple_activity2.loadInfo(ctx.fs, ctx.allocator, ctx.player_id);
    var data: pb.DreamLinkActivityData = .{};

    data.MaxEnergy = if (assets.tables.rogue_white_cat.items.len > 0)
        assets.tables.rogue_white_cat.items[0].MaxEnergy
    else
        0;
    for (assets.tables.rogue_white_cat_inst.items) |row| {
        const unlocked = simple_activity2.getValue(info, ctx.activity_id, grp_dream_inst_unlocked, row.Id) > 0;
        try data.RoleInstanceList.append(ctx.allocator, .{
            .InstId = row.Id,
            .IsUnlock = unlocked,
            .CanUnlock = true,
        });
    }
    for (assets.tables.rogue_white_cat_reward.items) |row| {
        const claimed = simple_activity2.getValue(info, ctx.activity_id, grp_dream_energy_claimed, row.Id) > 0;
        try data.SignStateList.append(ctx.allocator, if (claimed) .IsReceive else .Unlock);
    }
    for (assets.tables.rogue_white_cat_boss_reward.items) |row| {
        const claimed = simple_activity2.getValue(info, ctx.activity_id, grp_dream_boss_claimed, row.Id) > 0;
        try data.BossRewardIds.append(ctx.allocator, if (claimed) .IsReceive else .Unlock);
    }
    data.LimitTimeReward = if (assets.tables.rogue_white_cat.items.len > 0)
        @as(i64, assets.tables.rogue_white_cat.items[0].LimitedTimeId)
    else
        0;
    data.LimitTimeEnd = ctx.now + 7 * 86400;
    data.PlayTime = clampI32(simple_activity2.getValue(info, ctx.activity_id, grp_dream_progress, 0));
    return data;
}

pub const DreamClaim = struct { code: pb.ErrorCode = .Success, claimed_ids: std.ArrayList(i32) = .empty };

const DreamRewardKind = enum { energy, limit, boss };

fn dreamRewardDrop(ctx: simple_activity2.Ctx, kind: DreamRewardKind, id: i32) i32 {
    switch (kind) {
        .energy => {
            for (ctx.assets.tables.rogue_white_cat_reward.items) |row| {
                if (row.Id == id) return row.DropId;
            }
        },
        .limit => {
            for (ctx.assets.tables.rogue_white_cat_boss_reward.items) |row| {
                // Limit-time rewards reuse the boss reward drop table on the
                // private server; the client only distinguishes by request id.
                if (row.Id == id) return row.DropId;
            }
        },
        .boss => {
            for (ctx.assets.tables.rogue_white_cat_boss_reward.items) |row| {
                if (row.Id == id) return row.DropId;
            }
        },
    }
    return 0;
}

fn dreamLinkClaim(
    ctx: simple_activity2.Ctx,
    activity_id_hint: i32,
    ids: []const i32,
    group: i32,
    kind: DreamRewardKind,
) !DreamClaim {
    var result: DreamClaim = .{};
    const activity_id = resolveActivityId(ctx.assets, activity_id_hint, .RogueWhiteCat);
    if (activity_id == 0) {
        result.code = .ErrActivityNotOpenTip;
        return result;
    }
    if (ids.len == 0) return result;
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    for (ids, 0..) |id, index| {
        const drop_id = dreamRewardDrop(ctx, kind, id);
        if (drop_id == 0) {
            result.code = .RequestParamError;
            return result;
        }
        for (ids[0..index]) |existing| {
            if (existing == id) {
                result.code = .RequestParamError;
                return result;
            }
        }
        if (simple_activity2.getValue(info, activity_id, group, id) > 0) {
            result.code = .RequestParamError;
            return result;
        }
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, group, id, 1);
        try result.claimed_ids.append(ctx.alloc.arena, id);
    }
    var drop_ids: std.ArrayList(i32) = .empty;
    for (ids) |id| {
        const drop_id = dreamRewardDrop(ctx, kind, id);
        if (drop_id > 0) try drop_ids.append(ctx.alloc.arena, drop_id);
    }
    const save = activity_progress.prepareSave(ctx.alloc.arena, ctx.player_id, info) catch {
        result.code = .InternalError;
        return result;
    };
    _ = activity_reward.grantDropsWithSaves(ctx.reward(), drop_ids.items, &.{save}) catch |err| {
        log.err("failed to commit dream_link: {t}", .{err});
        result.code = .InternalError;
        return result;
    };
    return result;
}

// 24493 l8u {1 c5n ids, 4 w6n} -> 19677 _8u {3 c5n, 11 Q4n} - energy rewards
pub fn claimDreamLinkEnergy(ctx: simple_activity2.Ctx, activity_id_hint: i32, ids: []const i32) !DreamClaim {
    return dreamLinkClaim(ctx, activity_id_hint, ids, grp_dream_energy_claimed, .energy);
}

// 29426 cg_ {9 c5n id} -> 25823 ug_ {7 Q4n} - limit time reward
pub fn claimDreamLinkLimitTime(ctx: simple_activity2.Ctx, activity_id_hint: i32, id: i32) !DreamClaim {
    const single = [_]i32{id};
    return dreamLinkClaim(ctx, activity_id_hint, &single, grp_dream_limit_claimed, .limit);
}

// 19415 _C_ {7 w6n, 15 c5n id} -> 23662 cC_ {11 Q4n} - boss reward
pub fn claimDreamLinkBoss(ctx: simple_activity2.Ctx, activity_id_hint: i32, id: i32) !DreamClaim {
    const single = [_]i32{id};
    return dreamLinkClaim(ctx, activity_id_hint, &single, grp_dream_boss_claimed, .boss);
}

// 23990 yg_ {3 w6n, 8 e5n progress} -> 27210 Sg_ {10 Q4n}
pub fn setDreamLinkProgress(ctx: simple_activity2.Ctx, activity_id_hint: i32, progress: i32) !pb.ErrorCode {
    const activity_id = resolveActivityId(ctx.assets, activity_id_hint, .RogueWhiteCat);
    if (activity_id == 0) return .ErrActivityNotOpenTip;
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_dream_progress, 0, clampI32(progress));
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .InternalError;
    return .Success;
}

// 27659 xf_ {5 w6n, 7 c5n instId} -> 18259 Uf_ {10 Q4n}
pub fn unlockDreamLinkInst(ctx: simple_activity2.Ctx, activity_id_hint: i32, inst_id: i32) !pb.ErrorCode {
    const activity_id = resolveActivityId(ctx.assets, activity_id_hint, .RogueWhiteCat);
    if (activity_id == 0) return .ErrActivityNotOpenTip;
    var found = false;
    for (ctx.assets.tables.rogue_white_cat_inst.items) |row| {
        if (row.Id == inst_id) {
            found = true;
            break;
        }
    }
    if (!found) return .RequestParamError;
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_dream_inst_unlocked, inst_id, 1);
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .InternalError;
    return .Success;
}

// 25589 uC_ {3 c5n taskId, 6 w6n} -> 22369 dC_ {2 Q4n}
pub fn completeDreamLinkTask(ctx: simple_activity2.Ctx, activity_id_hint: i32, task_id: i32) !pb.ErrorCode {
    const activity_id = resolveActivityId(ctx.assets, activity_id_hint, .RogueWhiteCat);
    if (activity_id == 0) return .ErrActivityNotOpenTip;
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_dream_run_task_done, task_id, 1);
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .InternalError;
    return .Success;
}

// =====================================================================
// builder dispatch
// =====================================================================

pub fn build(
    ctx: simple_activity2.BuildContext,
    activity_type: pb.ActivityType,
) !?DataField {
    switch (activity_type) {
        .CiacconaActivity => {
            const out: DataField = .{ .ActivityCiacconaGalData = try buildCiaccona(ctx) };
            return out;
        },
        .RogueWhiteCat => {
            const out: DataField = .{ .DreamLinkActivityData = try buildDreamLink(ctx) };
            return out;
        },
        else => return null,
    }
}
