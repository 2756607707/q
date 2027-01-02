const std = @import("std");
const pb = @import("proto").pb;
const Assets = @import("../../data/Assets.zig");
const InventoryInfo = @import("../../fs/InventoryInfo.zig");
const ActivityProgressInfo = @import("../../fs/ActivityProgressInfo.zig");
const PlayerInventoryComponent = @import("../component/player/PlayerInventoryComponent.zig");
const PlayerQuestComponent = @import("../component/player/PlayerQuestComponent.zig");
const PlayerSideQuestComponent = @import("../component/player/PlayerSideQuestComponent.zig");
const simple_activity2 = @import("simple_activity2.zig");
const condition_eval = @import("condition_eval.zig");
const activity_progress = @import("activity_progress.zig");
const activity_reward = @import("activity_reward.zig");

const log = std.log.scoped(.activity_heavy_h1);

// State groups reserved for this batch: 3100..3199.
pub const group_task_progress: i32 = 3100;
pub const group_task_claimed: i32 = 3101;
pub const group_milestone_claimed: i32 = 3102;
pub const group_fishing_meta: i32 = 3103;
const group_fishing_handin: i32 = 3104; // delivery progress (key = item id * 100 + delivery id)
// Catch ledger: one entry per live catch, key = Its IncrId, value = item id
// * 1000 + size (size is optional, so the low bits carry it only when known).
// Every catch that leaves the water lands here and is removed when the client
// sells it or puts it into the hold, so selling cannot be double-counted or
// performed on fish that were never caught.
const group_fishing_catch: i32 = 3119;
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
pub const meta_ship_skin: i32 = 1;
pub const meta_dock_id: i32 = 2;
pub const meta_ship_is_sailing: i32 = 10;
const meta_ship_is_fix: i32 = 11;
pub const meta_ship_sail_time: i32 = 12;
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
    node: ?pb.FishingTechInfo = null,
};

pub const PointInfoResult = struct {
    code: pb.ErrorCode,
    point: ?pb.OneFishPointInfo = null,
};

pub const BombResult = struct {
    code: pb.ErrorCode,
    items: std.ArrayList(pb.FishingItemInfo) = .empty,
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

// One fish from the whole species pool, weighted by its authored SizeWeight
// bands. Type 1 (fish) rows are the catchable ones; a table with only the
// non-fish rows falls back to the full table so a catch never ends empty.
fn pickFishingCatch(assets: *const Assets, rng: std.Random) ?Assets.DataTables.FishingItem {
    var total: u64 = 0;
    for (assets.tables.fishing_item.items) |row| {
        if (row.Type != 1) continue;
        total += fishingRowWeight(&row);
    }
    if (total == 0) {
        if (assets.tables.fishing_item.items.len == 0) return null;
        return assets.tables.fishing_item.items[rng.uintLessThan(usize, assets.tables.fishing_item.items.len)];
    }
    var pick = rng.uintLessThan(u64, total);
    for (assets.tables.fishing_item.items) |row| {
        if (row.Type != 1) continue;
        const weight = fishingRowWeight(&row);
        if (pick < weight) return row;
        pick -= weight;
    }
    return null;
}

fn fishingRowWeight(row: *const Assets.DataTables.FishingItem) u64 {
    var weight: u64 = 0;
    for (row.SizeWeight) |band| {
        if (band.ArrayInt.len >= 3 and band.ArrayInt[2] > 0) weight += @intCast(band.ArrayInt[2]);
    }
    return weight;
}

// SizeWeight bands are [min, max, weight]; roll a band by weight, then a
// length inside it (inclusive). The band index is also the cup grade: the table
// authors three bands (small/ordinary/large, weights 2/96/2) which map 1:1 onto
// the wire enum SilverCup=0 / NormalCup=1 / GoldCup=2.
const FishGrade = struct { cup: pb.FishCup, size: ?i32 };

fn fishingCatchGrade(row: *const Assets.DataTables.FishingItem, rng: std.Random) FishGrade {
    var total: u64 = 0;
    for (row.SizeWeight) |band| {
        if (band.ArrayInt.len >= 3 and band.ArrayInt[2] > 0) total += @intCast(band.ArrayInt[2]);
    }
    if (total == 0) return .{ .cup = .NormalCup, .size = null };
    var pick = rng.uintLessThan(u64, total);
    for (row.SizeWeight, 0..) |band, i| {
        if (band.ArrayInt.len < 3) continue;
        const weight = band.ArrayInt[2];
        if (weight <= 0) continue;
        if (pick < @as(u64, @intCast(weight))) {
            const lo = band.ArrayInt[0];
            const hi = @max(band.ArrayInt[1], lo);
            const span = @as(u64, @intCast(hi - lo + 1));
            return .{
                .cup = switch (i) {
                    0 => .SilverCup,
                    1 => .NormalCup,
                    else => .GoldCup,
                },
                .size = lo + @as(i32, @intCast(rng.uintLessThan(u64, span))),
            };
        }
        pick -= @as(u64, @intCast(weight));
    }
    return .{ .cup = .NormalCup, .size = null };
}

// Catch-ledger value: item id fills the high bits, cup in bits 10..11, size in
// the low 10 bits (0 = unknown). Item ids are 8-digit, so this stays under i32.
fn catchRecordValue(item_id: i32, cup: pb.FishCup, size: ?i32) i64 {
    const size_bits: i64 = if (size) |s| @as(i64, @intCast(@min(@max(s, 0), 1023))) else 0;
    const cup_bits: i64 = @as(i64, @intFromEnum(cup));
    return @as(i64, item_id) * 4096 + cup_bits * 1024 + size_bits;
}

fn catchRecordItemId(value: i64) i32 {
    return @intCast(@divTrunc(value, 4096));
}

fn paramInt(params: std.json.Value, key: []const u8) ?i32 {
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

pub fn findActivityIdByType(assets: *const Assets, activity_type: pb.ActivityType, fallback: i32) i32 {
    const type_int = @intFromEnum(activity_type);
    for (assets.tables.activity.items) |cfg| {
        if (cfg.HideActivity) continue;
        if (cfg.Type == type_int) return cfg.Id;
    }
    return fallback;
}

pub fn fishingActivityConfigId(assets: *const Assets, requested: i32) i32 {
    if (requested > 0 and assets.tables.fishing_activity.getDataById(requested) != null) return requested;
    for (assets.tables.fishing_activity.items) |row| {
        return row.ActivityId;
    }
    return if (requested > 0) requested else default_fishing_activity_id;
}

/// The fishing activity id the fishing tech / entrust paths persist under:
/// the single FishingActivity row when present, else the type-registered one.
// Fishing reputation level. The 3.8 client derives it purely from an item's
// stack count (FishingModel.GetFishingReputationLevelByItemCount: the highest
// FishingReputation row whose Exp the count reaches), and the item is named by
// CommonParam FishingSailingExpItemId (35). So no exp ledger is needed: the
// level is a function of the backpack. Reputation rows are a Level/Exp ladder
// (1:0, 2:200, 3:700 ... 12).
pub fn fishingReputationExpItem(assets: *const Assets) i32 {
    const id = assets.tables.common_params.FishingSailingExpItemId;
    if (id > 0) return id;
    return 35;
}

/// Reputation level for `exp_item_count`, mirroring the client exactly:
/// start at 1 and take the highest row whose Exp the count reaches.
pub fn fishingReputationLevelByCount(assets: *const Assets, exp_item_count: i32) i32 {
    var level: i32 = 1;
    for (assets.tables.fishing_reputation.items) |row| {
        if (exp_item_count >= row.Exp and level <= row.Level) level = row.Level;
    }
    return level;
}

/// Raw star-reputation progress for a `/target` display: the exp count itself.
pub fn fishingReputationCount(assets: *const Assets, inventory_comp: ?*const PlayerInventoryComponent) i32 {
    const inv = inventory_comp orelse return 0;
    return clampI32(inv.info.normalItemCount(fishingReputationExpItem(assets)));
}

pub fn fishingActivityForCondition(assets: *const Assets) i32 {
    return fishingActivityConfigId(assets, findActivityIdByType(assets, .FishingActivity, default_fishing_activity_id));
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
    ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.FishingActivityLimitTaskNotify{ .ActivityTasks = data.ActivityTaskData }) catch |err| {
        log.warn("failed to push fishing task notify: {t}", .{err});
    };
}

fn pushFishingMilestones(ctx: simple_activity2.Ctx, activity_id: i32) void {
    const bctx = buildCtxForHandler(ctx, activity_id);
    const data = buildFishingData(bctx) catch return;
    var list: std.ArrayList(pb.MapEntry(i32, pb.SignState)) = .empty;
    for (data.MilestoneReward.items) |entry| {
        list.append(ctx.alloc.arena, .{ .key = entry.key, .value = @enumFromInt(@intFromEnum(entry.value)) }) catch return;
    }
    ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.FishingActivityMileStoneNotify{ .MilestoneRewarded = list }) catch |err| {
        log.warn("failed to push fishing milestone notify: {t}", .{err});
    };
}

fn pushFishingAccumulate(ctx: simple_activity2.Ctx, activity_id: i32) void {
    const bctx = buildCtxForHandler(ctx, activity_id);
    const data = buildFishingData(bctx) catch return;
    ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.FishingActivityMilestoneItemNumNotify{ .MilestoneItemNum = data.MilestoneRewardItemAccumulate }) catch |err| {
        log.warn("failed to push fishing accumulate notify: {t}", .{err});
    };
}

fn pushFishingEntrusts(ctx: simple_activity2.Ctx, activity_id: i32, info: ActivityProgressInfo) void {
    var list: std.ArrayList(pb.MapEntry(i32, pb.FishingEntrustStatus)) = .empty;
    for (ctx.assets.tables.fishing_entrust.items) |row| {
        const completed = simple_activity2.getValue(info, activity_id, group_entrust_meta, row.Id) > 0;
        if (completed) continue;
        const status = clampI32(simple_activity2.getValue(info, activity_id, group_entrust_status, row.Id));
        if (status == 0) continue;
        const st = std.enums.fromInt(pb.FishingEntrustStatus, status) orelse .Created;
        list.append(ctx.alloc.arena, .{ .key = row.Id, .value = st }) catch return;
    }
    const trace = clampI32(simple_activity2.getValue(info, activity_id, group_entrust_meta, entrust_meta_trace));
    ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.FishingEntrustUpdateNotify{
        .Entrusts = list,
        .TraceEntrusts = trace,
        .EntrustRefreshRatio = 100,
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

/// Read one fishing tech node's stored level (group 3104) for the
/// FishingTechLevel condition. The upgrade path writes exactly this key, so
/// the gate and the UI read the same number.
pub fn fishingTechLevelGet(assets: *const Assets, info: ActivityProgressInfo, tech_id: i32) i32 {
    if (tech_id <= 0) return 0;
    const activity_id = fishingActivityForCondition(assets);
    return clampI32(simple_activity2.getValue(info, activity_id, group_tech_level, tech_id));
}

/// How many times one entrust id has been handed in (group 3108 keyed by
/// entrust id), the source FishingTargetEntrustCount asks for.
pub fn fishingEntrustCompleted(assets: *const Assets, info: ActivityProgressInfo, entrust_id: i32) i64 {
    if (entrust_id <= 0) return 0;
    const activity_id = fishingActivityForCondition(assets);
    return simple_activity2.getValue(info, activity_id, group_entrust_meta, entrust_id);
}

/// Count of discovered fish for one illustrated category. Illustrated rows are
/// keyed by reward id in group 3106; the category comes from the
/// FishingIllustratedReward row, so a category gate has to walk the table.
/// The client's own book counts entries in the illustrated list, and the
/// server records them under group_illustrated_discovered with the row id.
pub fn fishingIllustratedDiscovered(assets: *const Assets, info: ActivityProgressInfo, category: i32, cup: i32) i32 {
    const activity_id = fishingActivityForCondition(assets);
    // Ledger key is the FishingItem id (written by the catch paths), so the
    // count must be taken over FishingItem, not FishingIllustratedReward
    // (whose ids 1..13 never appear in the ledger). Category < 0 means "all" —
    // the authored rows use -1 for the anywhere tiers; a 0 would be a malformed
    // row rather than "nothing". Cup -1 means any grade; otherwise the entry's
    // stored best-grade (1=Silver,2=Normal,3=Gold in the value) must reach it.
    if (category == 0) return 0;
    var count: i32 = 0;
    for (assets.tables.fishing_item.items) |row| {
        if (category > 0 and row.Category != category) continue;
        const stored = simple_activity2.getValue(info, activity_id, group_illustrated_discovered, row.Id);
        if (stored <= 0) continue;
        if (cup >= 0 and stored - 1 < cup) continue;
        count += 1;
    }
    return count;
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

    const item_txn = @import("item_txn.zig");
    var consumes: std.ArrayList(item_txn.Item) = .empty;
    var take_it = effect_row.Consume.map.iterator();
    while (take_it.next()) |entry| {
        const item_id = entry.key_ptr.*;
        const need = entry.value_ptr.*;
        if (need <= 0) continue;
        try consumes.append(ctx.alloc.arena, .{ .id = item_id, .count = need });
    }
    const new_level = current + 1;
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, group_tech_level, tech_id, new_level);
    const save = activity_progress.prepareSave(ctx.alloc.arena, ctx.player_id, info) catch {
        return .{ .code = .InternalError, .node = null };
    };
    _ = item_txn.transact(
        ctx.alloc,
        ctx.fs,
        ctx.conn,
        ctx.io,
        ctx.assets,
        ctx.inventory_comp,
        ctx.basic_comp,
        consumes.items,
        &.{},
        &.{save},
    ) catch |err| {
        if (err == error.ConsumeNotEnough) return .{ .code = .ErrItemNotEnough, .node = null };
        log.err("failed to commit fishing tech level up: {t}", .{err});
        return .{ .code = .InternalError, .node = null };
    };
    const node: pb.FishingTechInfo = .{
        .NodeId = tech_id,
        .Level = new_level,
        .CanUnlock = true,
    };
    ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.FishingTechInfoUpdateNotify{ .TechInfo = node }) catch |err| {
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
        .point = pb.OneFishPointInfo{
            .Id = point.Id,
            .EntityConfigId = if (point.EntityConfigId != 0) point.EntityConfigId else point_id,
            .CurCount = current,
            .MaxCount = max_count,
            .LastUpdateTime = now,
            .NextUpdateTime = now + @as(i64, @intCast(@max(point.RefreshTime, 0))),
            .RefreshTime = @max(point.RefreshTime, 0),
            .GamePlayId = point.GamePlayId,
            .Interacted = false,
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
    items: []const pb.FishingItemInfo,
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
                if (mi.ItemId == entry.key_ptr.*) have +|= @max(mi.Size, 0);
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
    var grants: std.ArrayList(activity_reward.ItemGrant) = .empty;
    var reward_it = row.EntrustReward.map.iterator();
    while (reward_it.next()) |entry| {
        try grants.append(ctx.alloc.arena, .{
            .id = entry.key_ptr.*,
            .count = entry.value_ptr.*,
        });
    }
    const save = activity_progress.prepareSave(ctx.alloc.arena, ctx.player_id, info) catch return .InternalError;
    _ = activity_reward.grantItemsWithSaves(ctx.reward(), grants.items, &.{save}) catch |err| {
        log.err("failed to commit fishing entrust {d} reward: {t}", .{ entrust_id, err });
        return .InternalError;
    };

    pushFishingEntrusts(ctx, activity_id, info);
    pushFishingTasks(ctx, activity_id);
    pushFishingAccumulate(ctx, activity_id);
    pushFishingRefresh(ctx, activity_id);
    return .Success;
}

pub fn fishingBombSkill(ctx: simple_activity2.Ctx, item_id: i32) !BombResult {
    if (item_id <= 0) return .{ .code = .ErrFishingBombItem, .items = std.ArrayList(pb.FishingItemInfo).empty };
    if (ctx.inventory_comp.info.normalItemCount(item_id) < 1) {
        return .{ .code = .ErrFishingBombItem, .items = std.ArrayList(pb.FishingItemInfo).empty };
    }
    const activity_id = fishingActivityConfigId(ctx.assets, findActivityIdByType(ctx.assets, .FishingActivity, default_fishing_activity_id));
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    const next_counter = simple_activity2.getValue(info, activity_id, group_fishing_meta, meta_fish_caught_count) + 1;
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, group_fishing_meta, meta_fish_caught_count, next_counter);

    var result_items: std.ArrayList(pb.FishingItemInfo) = .empty;
    // Roll a fish out of the whole table instead of always taking the first
    // authored row: the old code pinned every catch to 80121101, so 71 of the
    // 72 species could never be discovered. `Size` comes from the row's
    // authored SizeWeight bands; `Cup` (silver/normal/gold) is still a
    // server-side decision we have no authored threshold for, so let it be
    // null rather than pinning every catch to the lowest tier.
    var seed_bytes: [8]u8 = undefined;
    std.Io.random(ctx.io, &seed_bytes);
    var prng = std.Random.DefaultPrng.init(std.mem.readInt(u64, &seed_bytes, .little));
    const picked = pickFishingCatch(ctx.assets, prng.random());
    if (picked) |fish| {
        const grade = fishingCatchGrade(&fish, prng.random());
        const raw_incr = simple_activity2.getValue(info, activity_id, group_fishing_meta, meta_next_incr_base) + 1;
        const next_incr = @max(raw_incr, 1);
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, group_fishing_meta, meta_next_incr_base, next_incr);
        const incr_id: i32 = clampI32(100_000_000 + next_incr);
        const price: i32 = if (fish.Price.len > 1) fish.Price[1] else 0;
        try result_items.append(ctx.alloc.arena, .{
            .ItemId = fish.Id,
            .IncrId = incr_id,
            .Rotate = null,
            .Pos = null,
            .Size = grade.size orelse 0,
            .Cup = grade.cup,
            .Quality = fish.Quality,
            .Price = price,
        });
        // Illustrated discovery: the best cup ever landed for this species
        // (1 = discovered, +cup grade in the high bits) so cup-filtered tiers
        // can be counted without a second ledger.
        const prev_discovery = simple_activity2.getValue(info, activity_id, group_illustrated_discovered, fish.Id);
        const cup_grade: i64 = @intFromEnum(grade.cup);
        if (prev_discovery <= cup_grade) {
            info = try activity_progress.set(ctx.alloc.arena, info, activity_id, group_illustrated_discovered, fish.Id, 1 + cup_grade);
        }
        // Record the live catch so the sell / cabin paths can verify it exists
        // and take it out of the ledger when it leaves.
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, group_fishing_catch, incr_id, catchRecordValue(fish.Id, grade.cup, grade.size));
    }
    const item_txn = @import("item_txn.zig");
    const save = activity_progress.prepareSave(ctx.alloc.arena, ctx.player_id, info) catch {
        return .{ .code = .InternalError, .items = std.ArrayList(pb.FishingItemInfo).empty };
    };
    const consumes = [_]item_txn.Item{.{ .id = item_id, .count = 1 }};
    _ = item_txn.transact(
        ctx.alloc,
        ctx.fs,
        ctx.conn,
        ctx.io,
        ctx.assets,
        ctx.inventory_comp,
        ctx.basic_comp,
        &consumes,
        &.{},
        &.{save},
    ) catch |err| {
        if (err == error.ConsumeNotEnough) return .{ .code = .ErrFishingBombItem, .items = std.ArrayList(pb.FishingItemInfo).empty };
        log.err("failed to commit fishing bomb skill: {t}", .{err});
        return .{ .code = .InternalError, .items = std.ArrayList(pb.FishingItemInfo).empty };
    };
    pushFishingTasks(ctx, activity_id);
    pushFishingRefresh(ctx, activity_id);
    return .{ .code = .Success, .items = result_items };
}

pub fn fishingBaitSkill(ctx: simple_activity2.Ctx, item_id: i32) !pb.ErrorCode {
    if (item_id <= 0) return .ErrFishingBombItem;
    if (ctx.inventory_comp.info.normalItemCount(item_id) < 1) return .ErrFishingBombItem;
    const item_txn = @import("item_txn.zig");
    const consumes = [_]item_txn.Item{.{ .id = item_id, .count = 1 }};
    _ = item_txn.transact(
        ctx.alloc,
        ctx.fs,
        ctx.conn,
        ctx.io,
        ctx.assets,
        ctx.inventory_comp,
        ctx.basic_comp,
        &consumes,
        &.{},
        &.{},
    ) catch |err| {
        if (err == error.ConsumeNotEnough) return .ErrFishingBombItem;
        return err;
    };
    return .Success;
}

// Counter pair for an illustrated reward row: the authored condition is
// always a single member, so Current is that member's own counter (rep level
// or discovered-fish count) and Target is its NeedNum. Rows without a group
// read as a met 1/1 placeholder.
fn fishingClaimTarget(assets: *const Assets, group_id: i32) i32 {
    if (group_id <= 0) return 1;
    const group = assets.tables.condition_group.getDataById(group_id) orelse return 1;
    for (group.GroupId) |condition_id| {
        const condition = assets.tables.condition.getDataById(condition_id) orelse continue;
        return @max(condition.NeedNum, 1);
    }
    return 1;
}

fn fishingClaimCurrent(ctx: simple_activity2.Ctx, group_id: i32) i32 {
    if (group_id <= 0) return 1;
    const group = ctx.assets.tables.condition_group.getDataById(group_id) orelse return 1;
    if (group.Relation != 0 or group.GroupId.len != 1) return 1;
    const condition = ctx.assets.tables.condition.getDataById(group.GroupId[0]) orelse return 1;
    if (std.mem.eql(u8, condition.Type, "FishingReputationLevel")) {
        const count = fishingReputationCount(ctx.assets, ctx.inventory_comp);
        return fishingReputationLevelByCount(ctx.assets, count);
    }
    if (std.mem.eql(u8, condition.Type, "FishingIllustrated")) {
        const category = paramInt(condition.LimitParams, "Category") orelse -1;
        const cup = paramInt(condition.LimitParams, "Cup") orelse -1;
        const info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
        return fishingIllustratedDiscovered(ctx.assets, info, category, cup);
    }
    return if (condition_eval.evaluateCondition(ctx.conditionCtx(), group.GroupId[0], 0)) @max(condition.NeedNum, 1) else 0;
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
    var drop_ids: std.ArrayList(i32) = .empty;
    for (ids) |id| {
        // Gate first, then mark: a row whose condition group is not met must
        // not be recorded as claimed (the progress file is only written on a
        // successful commit, but a failed row would poison this same batch).
        if (ctx.assets.tables.fishing_illustrated_reward.getDataById(id)) |row| {
            // A row without its condition group is a placeholder; unlockable
            // rows carry their own group and must be earned (13 authored).
            if (row.ConditionGroup > 0) {
                const cond = ctx.conditionCtx();
                if (ctx.assets.tables.condition_group.getDataById(row.ConditionGroup) != null and
                    !condition_eval.evaluateGroup(cond, row.ConditionGroup))
                {
                    return .{ .code = .ErrFishingIllustratedRewardNotFound, .ids = std.ArrayList(i32).empty };
                }
            }
            if (row.DropId > 0) try drop_ids.append(ctx.alloc.arena, row.DropId);
        }
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, group_illustrated_claimed, id, 1);
        try claimed.append(ctx.alloc.arena, id);
    }
    const save = activity_progress.prepareSave(ctx.alloc.arena, ctx.player_id, info) catch {
        return .{ .code = .InternalError, .ids = std.ArrayList(i32).empty };
    };
    _ = activity_reward.grantDropsWithSaves(ctx.reward(), drop_ids.items, &.{save}) catch |err| {
        log.err("failed to commit fishing illustrated rewards: {t}", .{err});
        return .{ .code = .InternalError, .ids = std.ArrayList(i32).empty };
    };
    // FishingIllustratedRewardInfoUpdateNotify (20821) is the only way the
    // handbook learns a row flipped to taken; the claim reply only carries the
    // error code, so without this the tick never appears until a full reload.
    for (claimed.items) |id| {
        const row = ctx.assets.tables.fishing_illustrated_reward.getDataById(id) orelse continue;
        const current: i32 = @intCast(std.math.clamp(
            @as(i64, fishingClaimCurrent(ctx, row.ConditionGroup)),
            0,
            std.math.maxInt(i32),
        ));
        ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.FishingIllustratedRewardInfoUpdateNotify{
            .RewardInfo = .{
                .Id = id,
                .Current = current,
                .Target = fishingClaimTarget(ctx.assets, row.ConditionGroup),
                .IsFinished = true,
                .IsTaken = true,
            },
        }) catch |err| {
            log.warn("failed to push fishing illustrated reward update: {t}", .{err});
        };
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
    var drop_ids: std.ArrayList(i32) = .empty;
    for (ids) |id| {
        if (ctx.assets.tables.fishing_activity_milestone.getDataById(id)) |row| {
            if (row.DropId > 0) try drop_ids.append(ctx.alloc.arena, row.DropId);
        }
    }
    const save = activity_progress.prepareSave(ctx.alloc.arena, ctx.player_id, info) catch return .InternalError;
    _ = activity_reward.grantDropsWithSaves(ctx.reward(), drop_ids.items, &.{save}) catch |err| {
        log.err("failed to commit fishing milestone rewards: {t}", .{err});
        return .InternalError;
    };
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
    const save = activity_progress.prepareSave(ctx.alloc.arena, ctx.player_id, info) catch return .InternalError;
    _ = activity_reward.grantDropWithSaves(ctx.reward(), if (row.DropId > 0) row.DropId else 0, &.{save}) catch |err| {
        log.err("failed to grant fishing limit task reward {d}: {t}", .{ task_id, err });
        return .InternalError;
    };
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
    right: []const pb.FishingItemInfo,
    left: []const pb.FishingItemInfo,
) !pb.ErrorCode {
    _ = request_id;
    for (right) |item| {
        if (item.ItemId <= 0) return .ErrFishingItemConfigNotFound;
        if (ctx.assets.tables.fishing_item.getDataById(item.ItemId) == null) return .ErrFishingItemConfigNotFound;
    }
    for (left) |item| {
        if (item.ItemId <= 0) return .ErrFishingItemConfigNotFound;
        if (ctx.assets.tables.fishing_item.getDataById(item.ItemId) == null) return .ErrFishingItemConfigNotFound;
    }
    const activity_id = fishingActivityConfigId(ctx.assets, findActivityIdByType(ctx.assets, .FishingActivity, default_fishing_activity_id));
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, group_fishing_meta, 31, req_type);
    // Fish that go into the hold leave the live-catch ledger, otherwise the
    // same fish could be both stored and sold.
    if (remove_incr_id > 0) {
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, group_fishing_catch, remove_incr_id, 0);
    }
    for (right) |item| {
        if (item.IncrId > 0) info = try activity_progress.set(ctx.alloc.arena, info, activity_id, group_fishing_catch, item.IncrId, 0);
    }
    for (left) |item| {
        if (item.IncrId > 0) info = try activity_progress.set(ctx.alloc.arena, info, activity_id, group_fishing_catch, item.IncrId, 0);
    }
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
    // Only catches that are still in the ledger can be sold: the client trusts
    // its own bookkeeping and sends any IncrId, so paying out for ids the
    // server never issued would be an unlimited money path.
    var payout: i64 = 0;
    var sold: i32 = 0;
    for (incr_ids) |incr_id| {
        const record = simple_activity2.getValue(info, activity_id, group_fishing_catch, incr_id);
        if (record <= 0) continue;
        const item_id = catchRecordItemId(record);
        if (ctx.assets.tables.fishing_item.getDataById(item_id)) |row| {
            // Price[1] is the ordinary catch value; Price[0] is the sell floor
            // used when only one entry is authored.
            payout += if (row.Price.len > 1) row.Price[1] else if (row.Price.len == 1) row.Price[0] else 0;
        }
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, group_fishing_catch, incr_id, 0);
        sold += 1;
    }
    if (sold == 0) return .ErrFishingNoSellItem;
    const sold_key: i32 = 22;
    const prev = simple_activity2.getValue(info, activity_id, group_fishing_meta, sold_key);
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, group_fishing_meta, sold_key, prev + @as(i64, sold));
    var grants: std.ArrayList(activity_reward.ItemGrant) = .empty;
    if (payout > 0) try grants.append(ctx.alloc.arena, .{ .id = 2, .count = clampI32(payout) });
    const save = activity_progress.prepareSave(ctx.alloc.arena, ctx.player_id, info) catch return .InternalError;
    _ = activity_reward.grantItemsWithSaves(ctx.reward(), grants.items, &.{save}) catch |err| {
        log.err("failed to pay fishing sell: {t}", .{err});
        return .InternalError;
    };
    pushFishingTasks(ctx, activity_id);
    pushFishingRefresh(ctx, activity_id);
    return .Success;
}

pub fn fishingQuickSell(ctx: simple_activity2.Ctx) !pb.ErrorCode {
    const activity_id = fishingActivityConfigId(ctx.assets, findActivityIdByType(ctx.assets, .FishingActivity, default_fishing_activity_id));
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    // Quick sell empties the whole live ledger; with none left there is
    // nothing to pay for.
    var sold: i32 = 0;
    for (info.entries) |entry| {
        if (entry.activity_id != activity_id or entry.group != group_fishing_catch) continue;
        if (entry.value <= 0) continue;
        sold += 1;
    }
    if (sold > 0) {
        var cleared = info;
        const entries = try ctx.alloc.arena.dupe(@import("../../fs/ActivityProgressInfo.zig").Entry, info.entries);
        for (entries) |*entry| {
            if (entry.activity_id == activity_id and entry.group == group_fishing_catch) entry.value = 0;
        }
        cleared.entries = entries;
        info = cleared;
    } else {
        return .ErrFishingNoSellItem;
    }
    const prev = simple_activity2.getValue(info, activity_id, group_fishing_meta, meta_quick_sell_count) + 1;
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, group_fishing_meta, meta_quick_sell_count, prev);
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .InternalError;
    pushFishingTasks(ctx, activity_id);
    pushFishingRefresh(ctx, activity_id);
    return .Success;
}

pub const FishingHandInResult = struct { code: pb.ErrorCode = .Success, complete: bool = false };

/// Cabin-to-hold delivery. The client sends the items it loaded into the
/// delivery slots (Incrs -> FishingItem config + count) and expects the rotation
/// to be acknowledged in the reply; the delivery id fixes what the hold still
/// wants. Progress lives in group_fishing_handin keyed by delivery id, one
/// entry per delivered item id, so a partial delivery is remembered and the
/// reply reports completion.
pub fn fishingHandIn(
    ctx: simple_activity2.Ctx,
    delivery_id: i32,
    right: []const pb.FishingItemInfo,
    left: []const pb.FishingItemInfo,
) !FishingHandInResult {
    const activity_id = fishingActivityConfigId(ctx.assets, findActivityIdByType(ctx.assets, .FishingActivity, default_fishing_activity_id));
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);

    for (right) |item| {
        if (item.ItemId > 0 and ctx.assets.tables.fishing_item.getDataById(item.ItemId) == null) {
            return .{ .code = .ErrFishingItemConfigNotFound };
        }
    }
    for (left) |item| {
        if (item.ItemId == 0) continue;
        if (ctx.assets.tables.fishing_item.getDataById(item.ItemId) == null) {
            return .{ .code = .ErrFishingItemConfigNotFound };
        }
        // A delivery removes the item from the cabin, so the slot must not be
        // empty: the client only fills the cabin through fishing.
        if (item.IncrId == 0) return .{ .code = .ErrFishingItemConfigNotFound };
    }

    const delivery = ctx.assets.tables.fishing_delivery.getDataById(delivery_id);
    if (delivery) |row| {
        var it = row.NeedItems.map.iterator();
        while (it.next()) |entry| {
            const need_arr = entry.value_ptr.*;
            var need: i32 = 0;
            for (need_arr.ArrayInt) |v| need = @max(need, v);
            if (need <= 0) continue;
            var have = clampI32(simple_activity2.getValue(info, activity_id, group_fishing_handin, entry.key_ptr.* * 100 + delivery_id));
            for (left) |item| {
                if (item.ItemId == entry.key_ptr.*) have +|= 1;
            }
            if (have >= need) continue;
            info = activity_progress.set(ctx.alloc.arena, info, activity_id, group_fishing_handin, entry.key_ptr.* * 100 + delivery_id, @min(have, need)) catch return .{ .code = .InternalError };
        }
        if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .{ .code = .InternalError };
        // Complete means every authored need is now met, checked against the
        // merged (stored + this delivery) progress above.
        var all_met = true;
        it = row.NeedItems.map.iterator();
        while (it.next()) |entry| {
            const need_arr = entry.value_ptr.*;
            var need: i32 = 0;
            for (need_arr.ArrayInt) |v| need = @max(need, v);
            if (need <= 0) continue;
            var have = clampI32(simple_activity2.getValue(info, activity_id, group_fishing_handin, entry.key_ptr.* * 100 + delivery_id));
            for (left) |item| {
                if (item.ItemId == entry.key_ptr.*) have +|= 1;
            }
            if (have < need) all_met = false;
        }
        return .{ .complete = all_met };
    }

    // Without a delivery row the client's own bookkeeping stands; record the
    // loaded count so the task ledger still sees the interaction.
    const caught = simple_activity2.getValue(info, activity_id, group_fishing_meta, meta_fish_caught_count);
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, group_fishing_meta, meta_fish_caught_count, caught + @as(i64, clampI32(@as(i64, @intCast(left.len)))));
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .{ .code = .InternalError };
    return .{};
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
    const drop_id: i32 = if (ctx.assets.tables.drop_package.getDataById(guide_reward_drop) != null) guide_reward_drop else 0;
    const save = activity_progress.prepareSave(ctx.alloc.arena, ctx.player_id, info) catch {
        return .{ .code = .InternalError, .guide_id = guide_id };
    };
    _ = activity_reward.grantDropWithSaves(ctx.reward(), drop_id, &.{save}) catch |err| {
        log.err("failed to grant phantom guide drop {d}: {t}", .{ drop_id, err });
        return .{ .code = .InternalError, .guide_id = guide_id };
    };
    pushGuideRefresh(ctx, guide_id);
    return .{ .code = .Success, .guide_id = guide_id };
}
