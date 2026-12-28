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

pub fn buildCiaccona(ctx: simple_activity2.BuildContext) !pb.ActivityCiacconaGalData {
    const assets = ctx.assets;
    const info = simple_activity2.loadInfo(ctx.fs, ctx.allocator, ctx.player_id);
    var data: pb.ActivityCiacconaGalData = .{};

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
            const unlocked = simple_activity2.getValue(info, ctx.activity_id, grp_ciac_choice_unlocked, choice.Id) > 0;
            try choices.append(ctx.allocator, .{
                .ChoiceDataId = choice.Id,
                .SecondState = unlocked,
                .FirstState = unlocked,
            });
        }
        try data.ChapterData.append(ctx.allocator, .{
            .ChapterDataId = chapter.Id,
            .CanUnlock = true,
            .CiacconaGalSubEndingData = sub_endings,
            .CiacconaGalChoiceData = choices,
        });
    }

    for (assets.tables.ciaccona_activity_reward.items) |row| {
        const rewarded = simple_activity2.getValue(info, ctx.activity_id, grp_ciac_progress_rewarded, row.Id) > 0;
        try data.ProgressRewardData.append(ctx.allocator, .{
            .RewardDataId = row.Id,
            .CanReceive = !rewarded,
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
    data.CiacconaGalInspirationData = .{
        .InspirationCount = if (has_cfg)
            clampI32(simple_activity2.getValue(info, ctx.activity_id, grp_ciac_inspiration, 0))
        else
            0,
        .RefreshTime = simple_activity2.getValue(info, ctx.activity_id, grp_ciac_inspiration_time, 0),
    };
    data.State2Unlock = has_cfg;
    data.State3Unlock = has_cfg;
    data.RewardStartTime = ctx.now - 86400;
    data.RewardEndTime = std.math.maxInt(i64);
    return data;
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
    _ = chapter_id;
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
    if (simple_activity2.getValue(info, activity_id, grp_ciac_choice_unlocked, choice_id) > 0) {
        result.code = .RequestParamError;
        return result;
    }
    const current = clampI32(simple_activity2.getValue(info, activity_id, grp_ciac_inspiration, 0));
    if (required > 0 and current < required) {
        result.code = .RequestParamError;
        return result;
    }
    if (required > 0) {
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_ciac_inspiration, 0, current - required);
    }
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
    _ = chapter_id;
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
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) {
        result.code = .InternalError;
        return result;
    }
    if (drop_id > 0) activity_reward.grantDropOrLog(ctx.reward(), drop_id, "ciaccona_sub_ending");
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
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_ciac_ending_rewarded, ending_id, 1);
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) {
        result.code = .InternalError;
        return result;
    }
    if (drop_id > 0) activity_reward.grantDropOrLog(ctx.reward(), drop_id, "ciaccona_ending");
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
    var found = false;
    for (ctx.assets.tables.ciaccona_activity_reward.items) |row| {
        if (row.Id != reward_id) continue;
        if (row.ActivityId != 0 and row.ActivityId != activity_id) continue;
        found = true;
        drop_id = row.RewardId;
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
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_ciac_progress_rewarded, reward_id, 1);
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) {
        result.code = .InternalError;
        return result;
    }
    if (drop_id > 0) activity_reward.grantDropOrLog(ctx.reward(), drop_id, "ciaccona_progress");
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
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) {
        result.code = .InternalError;
        return result;
    }
    for (ids) |id| {
        const drop_id = dreamRewardDrop(ctx, kind, id);
        if (drop_id > 0) activity_reward.grantDropOrLog(ctx.reward(), drop_id, "dream_link");
    }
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
