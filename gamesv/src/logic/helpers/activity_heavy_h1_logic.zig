const std = @import("std");
const pb = @import("proto").pb;
const Assets = @import("../../data/Assets.zig");
const InventoryInfo = @import("../../fs/InventoryInfo.zig");
const ActivityProgressInfo = @import("../../fs/ActivityProgressInfo.zig");
const PlayerInventoryComponent = @import("../component/player/PlayerInventoryComponent.zig");
const PlayerQuestComponent = @import("../component/player/PlayerQuestComponent.zig");
const PlayerSideQuestComponent = @import("../component/player/PlayerSideQuestComponent.zig");
const simple_activity2 = @import("simple_activity2.zig");
const activity_progress = @import("activity_progress.zig");
const activity_reward = @import("activity_reward.zig");

const log = std.log.scoped(.activity_heavy_h1);

// State groups reserved for this batch: 3100..3199.
pub const group_task_progress: i32 = 3100;
pub const group_task_claimed: i32 = 3101;
pub const group_milestone_claimed: i32 = 3102;
pub const group_fishing_meta: i32 = 3103;
pub const group_tech_level: i32 = 3104;
pub const group_illustrated_claimed: i32 = 3105;
pub const group_illustrated_discovered: i32 = 3106;
pub const group_entrust_status: i32 = 3107;
pub const group_entrust_meta: i32 = 3108;
pub const group_guide_reward: i32 = 3110;
pub const group_phantom_meta: i32 = 3111;
pub const group_phantom_challenge: i32 = 3112;
pub const group_phantom_task: i32 = 3113;
pub const group_phantom_card_unlock: i32 = 3114;
pub const group_phantom_card_reward: i32 = 3115;
pub const group_phantom_badge: i32 = 3116;
pub const group_phantom_role: i32 = 3117;
pub const group_fishing_point: i32 = 3118;

// Fishing meta keys (group_fishing_meta).
const meta_quick_sell_count: i32 = 20;
const meta_fish_caught_count: i32 = 21;
const meta_ship_skin: i32 = 1;
const meta_dock_id: i32 = 2;
const meta_ship_is_sailing: i32 = 10;
const meta_ship_is_fix: i32 = 11;
const meta_ship_sail_time: i32 = 12;
const meta_next_incr_base: i32 = 40;
const meta_saved_accumulate: i32 = 3;

// Entrust meta keys (group_entrust_meta).
const entrust_meta_trace: i32 = 0;
const entrust_meta_completed_offset: i32 = 1000;

const guide_reward_drop: i32 = 5180100;
const default_fishing_activity_id: i32 = 103700001;
const default_phantom_record_id: i32 = 107000001;
const default_phantom_guide_id: i32 = 107200001;

pub const TechLevelResult = struct {
    code: pb.ErrorCode,
    node: ?pb.ActPb_sR_ = null,
};

pub const PointInfoResult = struct {
    code: pb.ErrorCode,
    point: ?pb.ActPb_yR_ = null,
};

pub const BombResult = struct {
    code: pb.ErrorCode,
    items: std.ArrayList(pb.ActPb_CR_) = .empty,
};

pub const ClaimIdsResult = struct {
    code: pb.ErrorCode,
    ids: std.ArrayList(i32) = .empty,
};

pub const GuideClaimResult = struct {
    code: pb.ErrorCode,
    guide_id: i32 = 0,
};

fn clampI32(value: i64) i32 {
    if (value > std.math.maxInt(i32)) return std.math.maxInt(i32);
    if (value < std.math.minInt(i32)) return std.math.minInt(i32);
    return @intCast(value);
}

fn paramInt(params: std.json.Value, key: []const u8) ?i32 {
    if (params != .object) return null;
    const value = params.object.get(key) orelse return null;
    return switch (value) {
        .string => |text| std.fmt.parseInt(i32, text, 10) catch null,
        .integer => |number| std.math.cast(i32, number),
        .float => |number| @intFromFloat(number),
        .number_string => |text| std.fmt.parseInt(i32, text, 10) catch null,
        else => null,
    };
}

pub fn findActivityIdByType(assets: *const Assets, activity_type: pb.ActivityType, fallback: i32) i32 {
    const type_int = @intFromEnum(activity_type);
    for (assets.tables.activity.items) |cfg| {
        if (cfg.HideActivity) continue;
        if (cfg.Type == type_int) return cfg.Id;
    }
    return fallback;
}

fn fishingActivityConfigId(assets: *const Assets, requested: i32) i32 {
    if (requested > 0 and assets.tables.fishing_activity.getDataById(requested) != null) return requested;
    for (assets.tables.fishing_activity.items) |row| {
        return row.ActivityId;
    }
    return if (requested > 0) requested else default_fishing_activity_id;
}

fn phantomRecordActivityId(assets: *const Assets) i32 {
    if (assets.tables.phantom_battle_activity.getDataById(default_phantom_record_id) != null) return default_phantom_record_id;
    for (assets.tables.phantom_battle_activity.items) |row| {
        if (row.TimeQuantumId == 6308) return row.ActivityId;
    }
    for (assets.tables.phantom_battle_activity.items) |row| {
        if (row.ActivityId != 105200001) return row.ActivityId;
    }
    return default_phantom_record_id;
}

fn fishingTaskTarget(assets: *const Assets, task_id: i32) i32 {
    if (assets.tables.condition.getDataById(task_id)) |cond| {
        if (cond.NeedNum > 0) return cond.NeedNum;
    }
    return 1;
}

fn fishingTaskProgress(
    assets: *const Assets,
    info: ActivityProgressInfo,
    activity_id: i32,
    task_id: i32,
    inventory_comp: ?*const PlayerInventoryComponent,
    quest_comp: ?*const PlayerQuestComponent,
    side_quest_comp: ?*const PlayerSideQuestComponent,
) i32 {
    const stored = clampI32(simple_activity2.getValue(info, activity_id, group_task_progress, task_id));
    const cond = assets.tables.condition.getDataById(task_id) orelse return stored;
    var computed: i32 = 0;
    if (std.mem.eql(u8, cond.Type, "GetItem")) {
        const item_id = paramInt(cond.LimitParams, "ItemID") orelse 0;
        if (item_id > 0) {
            if (inventory_comp) |inv| computed = inv.info.normalItemCount(item_id);
        }
    } else if (std.mem.eql(u8, cond.Type, "FishingEntrust")) {
        const etype = paramInt(cond.LimitParams, "Type") orelse 0;
        computed = clampI32(simple_activity2.getValue(info, activity_id, group_entrust_meta, entrust_meta_completed_offset + etype));
    } else if (std.mem.eql(u8, cond.Type, "FishingTechLevel")) {
        const ttype = paramInt(cond.LimitParams, "Type") orelse -1;
        const tlevel = @max(paramInt(cond.LimitParams, "Level") orelse 1, 1);
        const tid = paramInt(cond.LimitParams, "Id") orelse -1;
        if (tid > 0) {
            const lvl = clampI32(simple_activity2.getValue(info, activity_id, group_tech_level, tid));
            if (lvl >= tlevel) computed = cond.NeedNum;
        } else {
            var count: i32 = 0;
            for (assets.tables.fishing_tech.items) |row| {
                if (row.Type != ttype) continue;
                const lvl = clampI32(simple_activity2.getValue(info, activity_id, group_tech_level, row.Id));
                if (lvl >= tlevel) count += 1;
            }
            computed = count;
        }
    } else if (std.mem.eql(u8, cond.Type, "FishingIllustrated")) {
        const cat = paramInt(cond.LimitParams, "Category") orelse -1;
        var count: i32 = 0;
        for (info.entries) |entry| {
            if (entry.activity_id != activity_id or entry.group != group_illustrated_discovered) continue;
            if (entry.value <= 0) continue;
            if (cat >= 0) {
                if (assets.tables.fishing_item.getDataById(entry.key)) |row| {
                    if (row.Category != cat) continue;
                } else continue;
            }
            count += 1;
        }
        computed = count;
    } else if (std.mem.eql(u8, cond.Type, "FishingQuickSell")) {
        computed = clampI32(simple_activity2.getValue(info, activity_id, group_fishing_meta, meta_quick_sell_count));
    } else if (std.mem.eql(u8, cond.Type, "FishingFish")) {
        computed = clampI32(simple_activity2.getValue(info, activity_id, group_fishing_meta, meta_fish_caught_count));
    } else if (std.mem.eql(u8, cond.Type, "NewQuestState") or std.mem.eql(u8, cond.Type, "NewQuestStepState")) {
        const qid = paramInt(cond.LimitParams, "NewQuestId") orelse 0;
        if (qid > 0 and simple_activity2.questFinished(quest_comp, side_quest_comp, qid)) {
            computed = @max(cond.NeedNum, 1);
        }
    }
    return @max(stored, computed);
}

fn buildCtxForHandler(ctx: simple_activity2.Ctx, activity_id: i32) simple_activity2.BuildContext {
    return .{
        .allocator = ctx.alloc.arena,
        .assets = ctx.assets,
        .fs = ctx.fs,
        .player_id = ctx.player_id,
        .activity_id = activity_id,
        .now = simple_activity2.nowSeconds(ctx.io),
        .basic_comp = ctx.basic_comp,
        .inventory_comp = ctx.inventory_comp,
        .quest_comp = ctx.quest_comp,
        .side_quest_comp = ctx.side_quest_comp,
        .echo_comp = ctx.echo_comp,
    };
}

pub fn buildFishingData(bctx: simple_activity2.BuildContext) !pb.ActivityFishingData {
    const allocator = bctx.allocator;
    const activity_id = fishingActivityConfigId(bctx.assets, bctx.activity_id);
    const info = simple_activity2.loadInfo(bctx.fs, allocator, bctx.player_id);
    const cfg = bctx.assets.tables.fishing_activity.getDataById(activity_id);
    const milestone_item_id: i32 = if (cfg) |c| c.MilestonItemId else 36;

    var accumulate: i32 = 0;
    if (bctx.inventory_comp) |inv| {
        accumulate = inv.info.normalItemCount(milestone_item_id);
    } else {
        accumulate = clampI32(simple_activity2.getValue(info, activity_id, group_fishing_meta, meta_saved_accumulate));
    }
    if (accumulate < 0) accumulate = 0;

    var data: pb.ActivityFishingData = .{};

    for (bctx.assets.tables.fishing_activity_limit_task.items) |row| {
        if (row.ActivityId != activity_id) continue;
        const target = @max(fishingTaskTarget(bctx.assets, row.TaskId), 1);
        const progress = fishingTaskProgress(
            bctx.assets,
            info,
            activity_id,
            row.TaskId,
            bctx.inventory_comp,
            bctx.quest_comp,
            bctx.side_quest_comp,
        );
        const claimed = simple_activity2.isClaimed(info, activity_id, group_task_claimed, row.TaskId);
        const status: pb.ActivityTaskState = if (claimed)
            .ActivityTaskTaken
        else if (progress >= target)
            .ActivityTaskFinish
        else
            .ActivityTaskRunning;
        try data.ActivityTaskData.append(allocator, .{
            .Id = row.TaskId,
            .Current = @min(progress, target),
            .Target = target,
            .Status = status,
        });
    }

    for (bctx.assets.tables.fishing_activity_milestone.items) |row| {
        if (row.ActivityId != 0 and row.ActivityId != activity_id) continue;
        const claimed = simple_activity2.isClaimed(info, activity_id, group_milestone_claimed, row.Id);
        const state: pb.SignState = if (claimed)
            .IsReceive
        else if (accumulate >= row.ItemNum)
            .Unlock
        else
            .Lock;
        try data.MilestoneReward.append(allocator, .{ .key = row.Id, .value = state });
    }

    const now_ms: i64 = bctx.now * 1000;
    const day_ms: i64 = 24 * 60 * 60 * 1000;
    data.LimitTimeReward = now_ms - day_ms;
    data.LimitTimeEnd = std.math.maxInt(i64);
    data.MilestoneRewardItemAccumulate = accumulate;
    return data;
}

pub fn buildPhantomRecordData(bctx: simple_activity2.BuildContext) !pb.PhantomArenaActivityData {
    const allocator = bctx.allocator;
    const act_id = if (bctx.activity_id > 0) bctx.activity_id else phantomRecordActivityId(bctx.assets);
    const info = simple_activity2.loadInfo(bctx.fs, allocator, bctx.player_id);
    var data: pb.PhantomArenaActivityData = .{};

    for (bctx.assets.tables.phantom_battle_challenge.items) |row| {
        if (row.ActivityId != act_id) continue;
        const passed = simple_activity2.isClaimed(info, act_id, group_phantom_challenge, row.Id);
        try data.PhantomArenaChallengeInfoList.append(allocator, .{
            .ChallengeInfoId = row.Id,
            .IsUnlock = true,
            .CanReChallenge = passed,
            .LastCardRoleId = row.CardRoleId,
            .LastCardGroupIndex = 0,
            .IsUncover = true,
            .IsShow = true,
        });
    }

    for (bctx.assets.tables.phantom_battle_task.items) |row| {
        if (row.ActivityId != act_id) continue;
        const taken = simple_activity2.isClaimed(info, act_id, group_phantom_task, row.TaskId);
        try data.ActivityTasks.append(allocator, .{
            .Id = row.TaskId,
            .Current = if (taken) 1 else 0,
            .Target = 1,
            .Status = if (taken) .ActivityTaskTaken else .ActivityTaskRunning,
        });
    }

    var master_level: i32 = 1;
    var have_master = false;
    for (bctx.assets.tables.phantom_battle_master_level.items) |row| {
        if (row.ActivityId != act_id) continue;
        if (!have_master or row.Level < master_level) {
            master_level = row.Level;
            have_master = true;
        }
    }
    data.PhantomArenaMasterInfo = pb.PhantomArenaMasterInfo{
        .MasterLevel = master_level,
        .MasterExp = 0,
        .MasterWeeklyExp = 0,
        .LastUsedDeckServerId = 0,
        .LastUsedCardRoleId = 0,
    };

    for (bctx.assets.tables.phantom_battle_badge.items) |row| {
        if (row.ActivityId != act_id) continue;
        try data.BadgeInfo.append(allocator, .{
            .BadgeId = row.Id,
            .IsUnlock = simple_activity2.isClaimed(info, act_id, group_phantom_badge, row.Id),
        });
    }

    for (bctx.assets.tables.phantom_battle_badge_reward.items) |row| {
        if (row.ActivityId != act_id) continue;
        try data.BadgeReward.append(allocator, .{
            .BadgeRewardId = row.Id,
            .NeedCount = @max(row.BitFlagId, 1),
            .IsTaken = false,
        });
    }

    for (bctx.assets.tables.phantom_battle_card.items) |row| {
        if (row.ActivityId != act_id) continue;
        try data.CardList.append(allocator, .{
            .CardId = row.Id,
            .IsUnlock = simple_activity2.isClaimed(info, act_id, group_phantom_card_unlock, row.Id),
            .IsCardOutlookUnlock = false,
        });
    }

    for (bctx.assets.tables.phantom_battle_card_reward.items) |row| {
        if (row.ActivityId != act_id) continue;
        try data.CardReward.append(allocator, .{
            .CardId = row.Id,
            .NeedCount = @max(row.BitFlagId, 1),
            .IsTaken = simple_activity2.isClaimed(info, act_id, group_phantom_card_reward, row.Id),
        });
    }

    for (bctx.assets.tables.phantom_battle_card_role.items) |row| {
        if (row.ActivityId != act_id) continue;
        try data.RoleInfo.append(allocator, .{
            .RoleInfoId = row.Id,
            .IsUnlock = simple_activity2.isClaimed(info, act_id, group_phantom_role, row.Id),
            .IsTaken = simple_activity2.isClaimed(info, act_id, group_phantom_role, row.Id + 100000),
        });
    }

    data.TimeLimitShopEndTime = std.math.maxInt(i64);
    return data;
}

pub fn buildPhantomGuideData(bctx: simple_activity2.BuildContext) !pb.PhantomBattleGuideActivity {
    const allocator = bctx.allocator;
    const guide_id = if (bctx.activity_id > 0) bctx.activity_id else default_phantom_guide_id;
    const info = simple_activity2.loadInfo(bctx.fs, allocator, bctx.player_id);
    const record_id = phantomRecordActivityId(bctx.assets);
    var quest_id: i32 = 0;
    if (bctx.assets.tables.phantom_battle_activity.getDataById(record_id)) |row| {
        quest_id = row.RecommendQuestId;
    }
    const drop_id: i32 = if (bctx.assets.tables.drop_package.getDataById(guide_reward_drop) != null) guide_reward_drop else 0;
    return .{
        .QuestId = quest_id,
        .DropId = drop_id,
        .RewardTotalNum = 0,
        .SendReward = simple_activity2.isClaimed(info, guide_id, group_guide_reward, guide_id),
        .RecordActId = record_id,
    };
}

pub fn build(ctx: simple_activity2.BuildContext, activity_type: pb.ActivityType) !?@FieldType(pb.ActivityData, "Data") {
    switch (activity_type) {
        .FishingActivity => {
            const data = try buildFishingData(ctx);
            const out: @FieldType(pb.ActivityData, "Data") = .{ .ActivityFishingData = data };
            return out;
        },
        .PhantomBattleRecord => {
            const data = try buildPhantomRecordData(ctx);
            const out: @FieldType(pb.ActivityData, "Data") = .{ .PhantomBattleRecordActivityInfo = data };
            return out;
        },
        .PhantomBattleRecordGuide => {
            const data = try buildPhantomGuideData(ctx);
            const out: @FieldType(pb.ActivityData, "Data") = .{ .PhantomBattleGuideActivity = data };
            return out;
        },
        else => return null,
    }
}

fn pushActivityRefresh(
    ctx: simple_activity2.Ctx,
    activity_id: i32,
    activity_type: pb.ActivityType,
    data: @FieldType(pb.ActivityData, "Data"),
) void {
    const cfg = ctx.assets.tables.activity.getDataById(activity_id) orelse return;
    const open_type = std.enums.fromInt(pb.ActivityOpenType, cfg.OpenType) orelse .TimeLimited;
    const now = simple_activity2.nowSeconds(ctx.io);
    const begin_time = now - simple_activity2.day_seconds;
    const end_time = std.math.maxInt(i64);
    var list: std.ArrayList(pb.ActivityData) = .empty;
    list.append(ctx.alloc.arena, .{
        .Id = cfg.Id,
        .Type = activity_type,
        .BeginShowTime = begin_time,
        .EndShowTime = end_time,
        .BeginOpenTime = begin_time,
        .EndOpenTime = end_time,
        .IsUnlock = true,
        .ActivityOpenType = open_type,
        .StartTime = begin_time,
        .EndTime = end_time,
        .BeginRewardTimeInternal = begin_time,
        .EndRewardTimeInternal = end_time,
        .Data = data,
    }) catch return;
    ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.ActivityUpdateNotify{ .Activities = list }) catch |err| {
        log.warn("failed to push activity update for {d}: {t}", .{ activity_id, err });
    };
}

pub fn pushFishingRefresh(ctx: simple_activity2.Ctx, activity_id: i32) void {
    const bctx = buildCtxForHandler(ctx, activity_id);
    const data = buildFishingData(bctx) catch |err| {
        log.warn("failed to build fishing data for refresh: {t}", .{err});
        return;
    };
    pushActivityRefresh(ctx, activity_id, .FishingActivity, .{ .ActivityFishingData = data });
}

fn pushGuideRefresh(ctx: simple_activity2.Ctx, guide_id: i32) void {
    const bctx = buildCtxForHandler(ctx, guide_id);
    const data = buildPhantomGuideData(bctx) catch |err| {
        log.warn("failed to build phantom guide data for refresh: {t}", .{err});
        return;
    };
    pushActivityRefresh(ctx, guide_id, .PhantomBattleRecordGuide, .{ .PhantomBattleGuideActivity = data });
}

fn pushFishingTasks(ctx: simple_activity2.Ctx, activity_id: i32) void {
    const bctx = buildCtxForHandler(ctx, activity_id);
    const data = buildFishingData(bctx) catch return;
    ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.Act28644Notify{ .F11 = data.ActivityTaskData }) catch |err| {
        log.warn("failed to push fishing task notify: {t}", .{err});
    };
}

fn pushFishingMilestones(ctx: simple_activity2.Ctx, activity_id: i32) void {
    const bctx = buildCtxForHandler(ctx, activity_id);
    const data = buildFishingData(bctx) catch return;
    var list: std.ArrayList(pb.MapEntry(i32, i32)) = .empty;
    for (data.MilestoneReward.items) |entry| {
        list.append(ctx.alloc.arena, .{ .key = entry.key, .value = @intFromEnum(entry.value) }) catch return;
    }
    ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.Act19138Notify{ .F15 = list }) catch |err| {
        log.warn("failed to push fishing milestone notify: {t}", .{err});
    };
}

fn pushFishingAccumulate(ctx: simple_activity2.Ctx, activity_id: i32) void {
    const bctx = buildCtxForHandler(ctx, activity_id);
    const data = buildFishingData(bctx) catch return;
    ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.Act24887Notify{ .F2 = data.MilestoneRewardItemAccumulate }) catch |err| {
        log.warn("failed to push fishing accumulate notify: {t}", .{err});
    };
}

fn pushFishingEntrusts(ctx: simple_activity2.Ctx, activity_id: i32, info: ActivityProgressInfo) void {
    var list: std.ArrayList(pb.MapEntry(i32, i32)) = .empty;
    for (ctx.assets.tables.fishing_entrust.items) |row| {
        const completed = simple_activity2.getValue(info, activity_id, group_entrust_meta, row.Id) > 0;
        if (completed) continue;
        const status = clampI32(simple_activity2.getValue(info, activity_id, group_entrust_status, row.Id));
        if (status == 0) continue;
        list.append(ctx.alloc.arena, .{ .key = row.Id, .value = status }) catch return;
    }
    const trace = clampI32(simple_activity2.getValue(info, activity_id, group_entrust_meta, entrust_meta_trace));
    ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.Act28710Notify{
        .F1 = list,
        .F2 = 0,
        .F5 = trace,
    }) catch |err| {
        log.warn("failed to push fishing entrust notify: {t}", .{err});
    };
}

fn pushInventoryUpdates(
    ctx: simple_activity2.Ctx,
    updates: []const pb.NormalItem,
) void {
    if (updates.len == 0) return;
    var list: std.ArrayList(pb.NormalItem) = .empty;
    list.appendSlice(ctx.alloc.arena, updates) catch return;
    ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.NormalItemUpdateNotify{
        .NormalItemList = list,
        .NoTips = false,
    }) catch |err| {
        log.warn("failed to push normal item update: {t}", .{err});
    };
}

pub fn fishingChangeSkin(ctx: simple_activity2.Ctx, skin_id: i32, dock_id: i32) !pb.ErrorCode {
    if (skin_id <= 0 or ctx.assets.tables.fishing_ship_skin.getDataById(skin_id) == null) {
        return .ErrFishingSkinConfig;
    }
    const activity_id = fishingActivityConfigId(ctx.assets, findActivityIdByType(ctx.assets, .FishingActivity, default_fishing_activity_id));
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, group_fishing_meta, meta_ship_skin, skin_id);
    if (dock_id > 0) {
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, group_fishing_meta, meta_dock_id, dock_id);
    }
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .InternalError;
    return .Success;
}

pub fn fishingTechLevelUp(ctx: simple_activity2.Ctx, tech_id: i32) !TechLevelResult {
    const row = ctx.assets.tables.fishing_tech.getDataById(tech_id) orelse {
        return .{ .code = .ErrFishingTechConfig, .node = null };
    };
    const max_level: i32 = clampI32(@as(i64, @intCast(row.Effect.len)));
    if (max_level <= 0) return .{ .code = .ErrFishingLevelMax, .node = null };

    const activity_id = fishingActivityConfigId(ctx.assets, findActivityIdByType(ctx.assets, .FishingActivity, default_fishing_activity_id));
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    const current = clampI32(simple_activity2.getValue(info, activity_id, group_tech_level, tech_id));
    if (current >= max_level) return .{ .code = .ErrFishingLevelMax, .node = null };
    if (row.PreNode > 0) {
        const pre_level = simple_activity2.getValue(info, activity_id, group_tech_level, row.PreNode);
        if (pre_level <= 0) return .{ .code = .ErrFishingPreNodeLock, .node = null };
    }
    const safe_current: i32 = @max(current, 0);
    const effect_index: usize = @intCast(safe_current);
    if (effect_index >= row.Effect.len) return .{ .code = .ErrFishingLevelMax, .node = null };
    const effect_id = row.Effect[effect_index];
    const effect_row = ctx.assets.tables.fishing_tech_effect.getDataById(effect_id) orelse {
        return .{ .code = .ErrFishingTechOutputNotFound, .node = null };
    };

    // Check and consume the required materials for the next level.
    var check_it = effect_row.Consume.map.iterator();
    while (check_it.next()) |entry| {
        const item_id = entry.key_ptr.*;
        const need = entry.value_ptr.*;
        if (need <= 0) continue;
        if (ctx.inventory_comp.info.normalItemCount(item_id) < need) {
            return .{ .code = .ErrItemNotEnough, .node = null };
        }
    }

    var updates: std.ArrayList(pb.NormalItem) = .empty;
    var take_it = effect_row.Consume.map.iterator();
    while (take_it.next()) |entry| {
        const item_id = entry.key_ptr.*;
        const need = entry.value_ptr.*;
        if (need <= 0) continue;
        const ok = InventoryInfo.consumeNormalItem(&ctx.inventory_comp.info, ctx.alloc.gpa, item_id, need) catch false;
        if (!ok) return .{ .code = .ErrItemNotEnough, .node = null };
        try updates.append(ctx.alloc.arena, .{
            .Id = item_id,
            .Count = ctx.inventory_comp.info.normalItemCount(item_id),
            .ExpireTime = 0,
        });
    }
    if (updates.items.len != 0) {
        try activity_reward.saveInventoryPublic(ctx.alloc, ctx.fs, ctx.inventory_comp);
        pushInventoryUpdates(ctx, updates.items);
    }

    const new_level = current + 1;
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, group_tech_level, tech_id, new_level);
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) {
        return .{ .code = .InternalError, .node = null };
    }
    const node: pb.ActPb_sR_ = .{
        .F1 = tech_id,
        .F2 = new_level,
        .F3 = true,
    };
    ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.Act29078Notify{ .F6 = node }) catch |err| {
        log.warn("failed to push fishing tech notify: {t}", .{err});
    };
    pushFishingRefresh(ctx, activity_id);
    return .{ .code = .Success, .node = node };
}

pub fn fishingPointInfo(ctx: simple_activity2.Ctx, point_id: i32) !PointInfoResult {
    var row = ctx.assets.tables.fishing_point.getDataById(point_id);
    if (row == null) {
        for (ctx.assets.tables.fishing_point.items) |candidate| {
            if (candidate.EntityConfigId == point_id) {
                row = candidate;
                break;
            }
        }
    }
    const point = row orelse return .{ .code = .ErrFishingPointConfig, .point = null };
    const activity_id = fishingActivityConfigId(ctx.assets, findActivityIdByType(ctx.assets, .FishingActivity, default_fishing_activity_id));
    const now = simple_activity2.nowSeconds(ctx.io);
    const info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    const stored = simple_activity2.getValue(info, activity_id, group_fishing_point, point.Id);
    const max_count: i32 = @max(point.Count, 0);
    const current: i32 = if (stored > 0) clampI32(stored) else max_count;
    return .{
        .code = .Success,
        .point = pb.ActPb_yR_{
            .F1 = if (point.EntityConfigId != 0) point.EntityConfigId else point_id,
            .F2 = current,
            .F3 = max_count,
            .F4 = now,
            .F5 = point.Id,
            .F6 = now + @as(i64, @intCast(@max(point.RefreshTime, 0))),
            .F7 = 0,
            .F8 = point.GamePlayId,
            .F9 = false,
        },
    };
}

pub fn fishingEntrustAccept(ctx: simple_activity2.Ctx, entrust_id: i32, accept: bool) !pb.ErrorCode {
    if (ctx.assets.tables.fishing_entrust.getDataById(entrust_id) == null) {
        return .ErrFishingEntrustConfig;
    }
    const activity_id = fishingActivityConfigId(ctx.assets, findActivityIdByType(ctx.assets, .FishingActivity, default_fishing_activity_id));
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    const completed = simple_activity2.getValue(info, activity_id, group_entrust_meta, entrust_id) > 0;
    if (completed) return .ErrFishingEntrustDumplicate;
    const status = clampI32(simple_activity2.getValue(info, activity_id, group_entrust_status, entrust_id));
    if (status == 2) return .ErrFishingEntrustDumplicate;
    const new_status: i32 = if (accept) 2 else 1;
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, group_entrust_status, entrust_id, new_status);
    if (accept) {
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, group_entrust_meta, entrust_meta_trace, entrust_id);
    }
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .InternalError;
    pushFishingEntrusts(ctx, activity_id, info);
    return .Success;
}

pub fn fishingEntrustHandIn(
    ctx: simple_activity2.Ctx,
    entrust_id: i32,
    items: []const pb.ActPb_MR_,
) !pb.ErrorCode {
    const row = ctx.assets.tables.fishing_entrust.getDataById(entrust_id) orelse {
        return .ErrFishingEntrustConfig;
    };
    const activity_id = fishingActivityConfigId(ctx.assets, findActivityIdByType(ctx.assets, .FishingActivity, default_fishing_activity_id));
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    if (simple_activity2.getValue(info, activity_id, group_entrust_meta, entrust_id) > 0) {
        return .ErrFishingEntrustDumplicate;
    }
    const status = clampI32(simple_activity2.getValue(info, activity_id, group_entrust_status, entrust_id));
    if (status != 2) return .ErrFishingEntrustNotAccepted;

    if (items.len > 0) {
        var target_it = row.EntrustTarget.map.iterator();
        while (target_it.next()) |entry| {
            const need = entry.value_ptr.*;
            if (need <= 0) continue;
            var have: i32 = 0;
            for (items) |mi| {
                if (mi.F1 == entry.key_ptr.*) have += @max(mi.F3, 0);
            }
            if (have < need) return .ErrFishingEntrustItemTotalNotMatch;
        }
    }

    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, group_entrust_meta, entrust_id, 1);
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, group_entrust_status, entrust_id, 0);
    const completed_key = entrust_meta_completed_offset + row.EntrustType;
    const completed_count = simple_activity2.getValue(info, activity_id, group_entrust_meta, completed_key) + 1;
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, group_entrust_meta, completed_key, completed_count);
    if (simple_activity2.getValue(info, activity_id, group_entrust_meta, entrust_meta_trace) == @as(i64, entrust_id)) {
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, group_entrust_meta, entrust_meta_trace, 0);
    }
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .InternalError;

    var grants: std.ArrayList(activity_reward.ItemGrant) = .empty;
    var reward_it = row.EntrustReward.map.iterator();
    while (reward_it.next()) |entry| {
        try grants.append(ctx.alloc.arena, .{
            .id = entry.key_ptr.*,
            .count = entry.value_ptr.*,
        });
    }
    if (grants.items.len != 0) {
        _ = activity_reward.grantItems(ctx.reward(), grants.items) catch |err| {
            log.err("failed to grant fishing entrust {d} reward: {t}", .{ entrust_id, err });
        };
    }

    pushFishingEntrusts(ctx, activity_id, info);
    pushFishingTasks(ctx, activity_id);
    pushFishingAccumulate(ctx, activity_id);
    pushFishingRefresh(ctx, activity_id);
    return .Success;
}

pub fn fishingBombSkill(ctx: simple_activity2.Ctx, item_id: i32) !BombResult {
    if (item_id <= 0) return .{ .code = .ErrFishingBombItem, .items = std.ArrayList(pb.ActPb_CR_).empty };
    if (ctx.inventory_comp.info.normalItemCount(item_id) < 1) {
        return .{ .code = .ErrFishingBombItem, .items = std.ArrayList(pb.ActPb_CR_).empty };
    }
    const consumed = InventoryInfo.consumeNormalItem(&ctx.inventory_comp.info, ctx.alloc.gpa, item_id, 1) catch false;
    if (!consumed) return .{ .code = .ErrFishingBombItem, .items = std.ArrayList(pb.ActPb_CR_).empty };
    try activity_reward.saveInventoryPublic(ctx.alloc, ctx.fs, ctx.inventory_comp);
    var updates: std.ArrayList(pb.NormalItem) = .empty;
    try updates.append(ctx.alloc.arena, .{
        .Id = item_id,
        .Count = ctx.inventory_comp.info.normalItemCount(item_id),
        .ExpireTime = 0,
    });
    pushInventoryUpdates(ctx, updates.items);

    const activity_id = fishingActivityConfigId(ctx.assets, findActivityIdByType(ctx.assets, .FishingActivity, default_fishing_activity_id));
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    const next_counter = simple_activity2.getValue(info, activity_id, group_fishing_meta, meta_fish_caught_count) + 1;
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, group_fishing_meta, meta_fish_caught_count, next_counter);

    var result_items: std.ArrayList(pb.ActPb_CR_) = .empty;
    var picked: ?Assets.DataTables.FishingItem = null;
    for (ctx.assets.tables.fishing_item.items) |row| {
        if (row.Type == 1 and row.Category == 1 and row.Price.len > 1) {
            picked = row;
            break;
        }
    }
    if (picked == null) {
        for (ctx.assets.tables.fishing_item.items) |row| {
            picked = row;
            break;
        }
    }
    if (picked) |fish| {
        const raw_incr = simple_activity2.getValue(info, activity_id, group_fishing_meta, meta_next_incr_base) + 1;
        const next_incr = @max(raw_incr, 1);
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, group_fishing_meta, meta_next_incr_base, next_incr);
        const incr_id: i32 = clampI32(100_000_000 + next_incr);
        const cup: i32 = 1;
        const price: i32 = if (fish.Price.len > 1) fish.Price[1] else 0;
        try result_items.append(ctx.alloc.arena, .{
            .F1 = fish.Id,
            .F2 = incr_id,
            .F4 = 0,
            .F5 = pb.ActPb_gR_{ .F1 = 0, .F2 = 0 },
            .F6 = 0,
            .F7 = cup,
            .F8 = fish.Quality,
            .F9 = price,
        });
        // Track the fish as illustrated discovery for handbook/task progress.
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, group_illustrated_discovered, fish.Id, 1);
    }
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) {
        return .{ .code = .InternalError, .items = result_items };
    }
    pushFishingTasks(ctx, activity_id);
    pushFishingRefresh(ctx, activity_id);
    return .{ .code = .Success, .items = result_items };
}

pub fn fishingBaitSkill(ctx: simple_activity2.Ctx, item_id: i32) !pb.ErrorCode {
    if (item_id <= 0) return .ErrFishingBombItem;
    if (ctx.inventory_comp.info.normalItemCount(item_id) < 1) return .ErrFishingBombItem;
    const consumed = InventoryInfo.consumeNormalItem(&ctx.inventory_comp.info, ctx.alloc.gpa, item_id, 1) catch false;
    if (!consumed) return .ErrFishingBombItem;
    try activity_reward.saveInventoryPublic(ctx.alloc, ctx.fs, ctx.inventory_comp);
    var updates: std.ArrayList(pb.NormalItem) = .empty;
    try updates.append(ctx.alloc.arena, .{
        .Id = item_id,
        .Count = ctx.inventory_comp.info.normalItemCount(item_id),
        .ExpireTime = 0,
    });
    pushInventoryUpdates(ctx, updates.items);
    return .Success;
}

pub fn fishingClaimIllustrated(ctx: simple_activity2.Ctx, ids: []const i32) !ClaimIdsResult {
    if (ids.len == 0) return .{ .code = .RequestParamError, .ids = std.ArrayList(i32).empty };
    const activity_id = fishingActivityConfigId(ctx.assets, findActivityIdByType(ctx.assets, .FishingActivity, default_fishing_activity_id));
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);

    for (ids, 0..) |id, i| {
        if (ctx.assets.tables.fishing_illustrated_reward.getDataById(id) == null) {
            return .{ .code = .ErrFishingIllustratedRewardNotFound, .ids = std.ArrayList(i32).empty };
        }
        if (simple_activity2.isClaimed(info, activity_id, group_illustrated_claimed, id)) {
            return .{ .code = .ErrFishingIllustratedRewarded, .ids = std.ArrayList(i32).empty };
        }
        for (ids[0..i]) |prev| {
            if (prev == id) return .{ .code = .ErrFishingDuplicate, .ids = std.ArrayList(i32).empty };
        }
    }
    var claimed: std.ArrayList(i32) = .empty;
    for (ids) |id| {
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, group_illustrated_claimed, id, 1);
        try claimed.append(ctx.alloc.arena, id);
    }
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) {
        return .{ .code = .InternalError, .ids = std.ArrayList(i32).empty };
    }
    for (ids) |id| {
        if (ctx.assets.tables.fishing_illustrated_reward.getDataById(id)) |row| {
            if (row.DropId > 0) {
                _ = activity_reward.grantDrop(ctx.reward(), row.DropId) catch |err| {
                    log.err("failed to grant fishing illustrated reward {d}: {t}", .{ id, err });
                };
            }
        }
    }
    pushFishingTasks(ctx, activity_id);
    pushFishingRefresh(ctx, activity_id);
    return .{ .code = .Success, .ids = claimed };
}

pub fn fishingClaimMilestones(ctx: simple_activity2.Ctx, requested_activity_id: i32, ids: []const i32) !pb.ErrorCode {
    const activity_id = fishingActivityConfigId(ctx.assets, requested_activity_id);
    if (ctx.assets.tables.fishing_activity.getDataById(activity_id) == null) {
        return .NoFishingActivityConfig;
    }
    if (ids.len == 0) return .RequestParamError;
    const cfg = ctx.assets.tables.fishing_activity.getDataById(activity_id).?;
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    const accumulate: i32 = ctx.inventory_comp.info.normalItemCount(cfg.MilestonItemId);

    for (ids, 0..) |id, i| {
        const row = ctx.assets.tables.fishing_activity_milestone.getDataById(id) orelse return .NoFishingActivityMileConfig;
        if (row.ActivityId != 0 and row.ActivityId != activity_id) return .NoFishingActivityMileConfig;
        for (ids[0..i]) |prev| {
            if (prev == id) return .FishingActivitySameMileId;
        }
        if (simple_activity2.isClaimed(info, activity_id, group_milestone_claimed, id)) return .FishingActivityRewarded;
        if (accumulate < row.ItemNum) return .FishingActivityCanNoReward;
    }
    for (ids) |id| {
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, group_milestone_claimed, id, 1);
    }
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .InternalError;
    for (ids) |id| {
        if (ctx.assets.tables.fishing_activity_milestone.getDataById(id)) |row| {
            if (row.DropId > 0) {
                _ = activity_reward.grantDrop(ctx.reward(), row.DropId) catch |err| {
                    log.err("failed to grant fishing milestone reward {d}: {t}", .{ id, err });
                };
            }
        }
    }
    pushFishingMilestones(ctx, activity_id);
    pushFishingRefresh(ctx, activity_id);
    return .Success;
}

pub fn fishingClaimLimitTask(ctx: simple_activity2.Ctx, task_id: i32) !pb.ErrorCode {
    var found: ?Assets.DataTables.FishingActivityLimitTask = null;
    for (ctx.assets.tables.fishing_activity_limit_task.items) |row| {
        if (row.TaskId == task_id) {
            found = row;
            break;
        }
    }
    const row = found orelse return .NoFishingActivityConfig;
    const activity_id = fishingActivityConfigId(ctx.assets, row.ActivityId);
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    if (simple_activity2.isClaimed(info, activity_id, group_task_claimed, task_id)) return .FishingActivityRewarded;
    const target = @max(fishingTaskTarget(ctx.assets, task_id), 1);
    const progress = fishingTaskProgress(
        ctx.assets,
        info,
        activity_id,
        task_id,
        ctx.inventory_comp,
        ctx.quest_comp,
        ctx.side_quest_comp,
    );
    if (progress < target) return .FishingActivityCanNoReward;

    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, group_task_claimed, task_id, 1);
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .InternalError;
    if (row.DropId > 0) {
        _ = activity_reward.grantDrop(ctx.reward(), row.DropId) catch |err| {
            log.err("failed to grant fishing limit task reward {d}: {t}", .{ task_id, err });
        };
    }
    pushFishingTasks(ctx, activity_id);
    pushFishingAccumulate(ctx, activity_id);
    pushFishingRefresh(ctx, activity_id);
    return .Success;
}

pub fn fishingCabinPut(
    ctx: simple_activity2.Ctx,
    req_type: i32,
    request_id: i32,
    remove_incr_id: i32,
    right: []const pb.ActPb_CR_,
    left: []const pb.ActPb_CR_,
) !pb.ErrorCode {
    _ = request_id;
    _ = remove_incr_id;
    for (right) |item| {
        if (item.F1 <= 0) return .ErrFishingItemConfigNotFound;
        if (ctx.assets.tables.fishing_item.getDataById(item.F1) == null) return .ErrFishingItemConfigNotFound;
    }
    for (left) |item| {
        if (item.F1 <= 0) return .ErrFishingItemConfigNotFound;
        if (ctx.assets.tables.fishing_item.getDataById(item.F1) == null) return .ErrFishingItemConfigNotFound;
    }
    const activity_id = fishingActivityConfigId(ctx.assets, findActivityIdByType(ctx.assets, .FishingActivity, default_fishing_activity_id));
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, group_fishing_meta, 31, req_type);
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .InternalError;
    return .Success;
}

pub fn fishingSailing(ctx: simple_activity2.Ctx, is_fix: bool, dock_id: i32) !pb.ErrorCode {
    const activity_id = fishingActivityConfigId(ctx.assets, findActivityIdByType(ctx.assets, .FishingActivity, default_fishing_activity_id));
    const now = simple_activity2.nowSeconds(ctx.io);
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, group_fishing_meta, meta_ship_is_sailing, 1);
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, group_fishing_meta, meta_ship_is_fix, if (is_fix) 1 else 0);
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, group_fishing_meta, meta_ship_sail_time, now);
    if (dock_id > 0) {
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, group_fishing_meta, meta_dock_id, dock_id);
    }
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .InternalError;
    return .Success;
}

pub fn fishingShipFix(ctx: simple_activity2.Ctx) !pb.ErrorCode {
    const activity_id = fishingActivityConfigId(ctx.assets, findActivityIdByType(ctx.assets, .FishingActivity, default_fishing_activity_id));
    const now = simple_activity2.nowSeconds(ctx.io);
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, group_fishing_meta, 32, now);
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .InternalError;
    return .Success;
}

pub fn fishingSell(ctx: simple_activity2.Ctx, incr_ids: []const i32) !pb.ErrorCode {
    if (incr_ids.len == 0) return .ErrFishingNoSellItem;
    const activity_id = fishingActivityConfigId(ctx.assets, findActivityIdByType(ctx.assets, .FishingActivity, default_fishing_activity_id));
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    const sold_key: i32 = 22;
    const prev = simple_activity2.getValue(info, activity_id, group_fishing_meta, sold_key);
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, group_fishing_meta, sold_key, prev + @as(i64, clampI32(@as(i64, @intCast(incr_ids.len)))));
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .InternalError;
    return .Success;
}

pub fn fishingQuickSell(ctx: simple_activity2.Ctx) !pb.ErrorCode {
    const activity_id = fishingActivityConfigId(ctx.assets, findActivityIdByType(ctx.assets, .FishingActivity, default_fishing_activity_id));
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    const prev = simple_activity2.getValue(info, activity_id, group_fishing_meta, meta_quick_sell_count) + 1;
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, group_fishing_meta, meta_quick_sell_count, prev);
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .InternalError;
    pushFishingTasks(ctx, activity_id);
    pushFishingRefresh(ctx, activity_id);
    return .Success;
}

pub fn fishingHandIn(
    ctx: simple_activity2.Ctx,
    interact_id: i32,
    action_id: i32,
    remove_incr_id: i32,
    right: []const pb.ActPb_CR_,
    left: []const pb.ActPb_CR_,
) !pb.ErrorCode {
    _ = interact_id;
    _ = action_id;
    _ = remove_incr_id;
    for (right) |item| {
        if (item.F1 > 0 and ctx.assets.tables.fishing_item.getDataById(item.F1) == null) {
            return .ErrFishingItemConfigNotFound;
        }
    }
    for (left) |item| {
        if (item.F1 > 0 and ctx.assets.tables.fishing_item.getDataById(item.F1) == null) {
            return .ErrFishingItemConfigNotFound;
        }
    }
    return .Success;
}

pub fn phantomGuideClaim(ctx: simple_activity2.Ctx) !GuideClaimResult {
    const guide_id = findActivityIdByType(ctx.assets, .PhantomBattleRecordGuide, default_phantom_guide_id);
    if (ctx.assets.tables.phantom_battle_guide.getDataById(guide_id) == null) {
        return .{ .code = .PhantomBattleGuideActTableNotExist, .guide_id = guide_id };
    }
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    if (simple_activity2.isClaimed(info, guide_id, group_guide_reward, guide_id)) {
        return .{ .code = .ActivityRewardHasTake, .guide_id = guide_id };
    }
    info = try activity_progress.set(ctx.alloc.arena, info, guide_id, group_guide_reward, guide_id, 1);
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) {
        return .{ .code = .InternalError, .guide_id = guide_id };
    }
    const drop_id: i32 = if (ctx.assets.tables.drop_package.getDataById(guide_reward_drop) != null) guide_reward_drop else 0;
    if (drop_id > 0) {
        _ = activity_reward.grantDrop(ctx.reward(), drop_id) catch |err| {
            log.err("failed to grant phantom guide drop {d}: {t}", .{ drop_id, err });
        };
    }
    pushGuideRefresh(ctx, guide_id);
    return .{ .code = .Success, .guide_id = guide_id };
}
