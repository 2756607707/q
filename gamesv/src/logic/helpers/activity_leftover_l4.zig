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

const log = std.log.scoped(.activity_leftover_l4);
const DataField = @FieldType(pb.ActivityData, "Data");

// State groups 4700-4799 (RogueRes / RacingBets).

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

pub fn rrSeasonLevelGroup() i32 {
    return grp_rr_season_level;
}

pub fn rogueResActivityId(assets: *const Assets, hint: i32) i32 {
    return resolveActivityId(assets, hint, .RogueRes);
}

// =====================================================================
// RogueRes / PermanentRogue (ActivityType 45)
// =====================================================================

const grp_rr_end_claimed: i32 = 4701;
const grp_rr_collection: i32 = 4702;
const grp_rr_task_claimed: i32 = 4703;
const grp_rr_season_level: i32 = 4704;
// Talent tree levels, keyed by RoverRogueTalentTree.Id, one entry per talent.
const grp_rr_talent: i32 = 4705;

pub const RogueTalentClaim = struct {
    code: pb.ErrorCode = .Success,
    level: i32 = 0,
};

// 21757 Mhc {8 r5n talentId} -> 15004 Ehc {6 F6n level, 11 Q4n}
//
// Client side (ActivityPermanentRogueController.RequestRogueResTalentSkillLevel):
//   UpgradeSkill(talentId, F6n) writes SeasonData.Mqs[talentId] = F6n, i.e. the
//   reply carries the NEW LEVEL, not a delta. RogueResSkillDetail treats
//   `level >= Consule.length` as maxed.
//
// Server data caveat: the BinData table (RoverRogueTalentTree) carries a
// SCALAR `Consule` and no SeasonId, while the client reads a FlatBuffers
// config with `Consule[]` per level and a `SeasonId`; there is no
// RoverRogueTheme table in production BinData, so the talent currency id
// server-side is not available. Charging an exact per-level price would
// therefore be invented data, so this only advances the stored level and
// reports it back; the client's own display still governs when it looks maxed.
pub fn claimRogueTalent(ctx: simple_activity2.Ctx, activity_id_hint: i32, talent_id: i32) !RogueTalentClaim {
    var result: RogueTalentClaim = .{};
    const activity_id = resolveActivityId(ctx.assets, activity_id_hint, .RogueRes);
    if (activity_id == 0) {
        result.code = .ErrActivityNotOpenTip;
        return result;
    }
    var found = false;
    for (ctx.assets.tables.rover_rogue_talent_tree.items) |row| {
        if (row.Id != talent_id) continue;
        found = true;
        break;
    }
    if (!found) {
        result.code = .RequestParamError;
        return result;
    }
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    const current = simple_activity2.getValue(info, activity_id, grp_rr_talent, talent_id);
    const next = current + 1;
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_rr_talent, talent_id, next);
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) {
        result.code = .InternalError;
        return result;
    }
    result.level = clampI32(next);
    return result;
}

pub const RogueBatchClaim = struct {
    code: pb.ErrorCode = .Success,
    over_limit: bool = false,
};

// 19081 khc {3 GNc idKey list} -> 24417 qhc {4 Q4n, 12 wQ1 overLimit}
//
// ActivityPermanentRogueController.RequestIllustrationAward: on success it
// shows the "echo limit" tip when wQ1 is set, then marks each id as awarded.
// The single-id path (24834 Uhc) already exists; this is its batch form.
pub fn claimRogueResCollectionBatch(ctx: simple_activity2.Ctx, activity_id_hint: i32, id_keys: []const i32) !RogueBatchClaim {
    var result: RogueBatchClaim = .{};
    const activity_id = resolveActivityId(ctx.assets, activity_id_hint, .RogueRes);
    if (activity_id == 0) {
        result.code = .ErrActivityNotOpenTip;
        return result;
    }
    if (id_keys.len == 0) {
        result.code = .RequestParamError;
        return result;
    }
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    var pending_drops: std.ArrayList(i32) = .empty;
    for (id_keys) |id_key| {
        var drop_id: i32 = 0;
        var found = false;
        for (ctx.assets.tables.rogue_res_collection.items) |row| {
            if (row.IdKey != id_key) continue;
            found = true;
            drop_id = row.Award;
            break;
        }
        if (!found) continue;
        if (simple_activity2.getValue(info, activity_id, grp_rr_collection, id_key) > 0) continue;
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_rr_collection, id_key, 1);
        if (drop_id > 0) try pending_drops.append(ctx.alloc.arena, drop_id);
    }
    const save = activity_progress.prepareSave(ctx.alloc.arena, ctx.player_id, info) catch {
        result.code = .InternalError;
        return result;
    };
    _ = activity_reward.grantDropsWithSaves(ctx.reward(), pending_drops.items, &.{save}) catch |err| {
        log.err("failed to commit rogue_res_collection_batch: {t}", .{err});
        result.code = .InternalError;
        return result;
    };
    return result;
}

pub fn buildRogueRes(ctx: simple_activity2.BuildContext) !pb.ActivityPermanentRogueData {
    const assets = ctx.assets;
    const info = simple_activity2.loadInfo(ctx.fs, ctx.allocator, ctx.player_id);
    var data: pb.ActivityPermanentRogueData = .{};

    for (assets.tables.rogue_season.items) |season| {
        if (season.ActivityId != ctx.activity_id) continue;
        var season_data: pb.PermanentSeasonData = .{
            .PermanentSeasonDataId = season.Id,
            .EndTime = std.math.maxInt(i64),
            .ShopItemCount = 0,
        };
        // SkillDict is the client's SeasonData.Mqs: talent id -> level.
        // Without it the talent tree panel renders nothing even after a claim.
        for (assets.tables.rover_rogue_talent_tree.items) |talent| {
            const level = simple_activity2.getValue(info, ctx.activity_id, grp_rr_talent, talent.Id);
            if (level <= 0) continue;
            try season_data.SkillDict.append(ctx.allocator, .{
                .key = talent.Id,
                .value = clampI32(level),
            });
        }
        for (assets.tables.rogue_res_end_award.items) |row| {
            if (row.SeasonId != season.Id) continue;
            const claimed = simple_activity2.getValue(info, ctx.activity_id, grp_rr_end_claimed, row.Id) > 0;
            try season_data.RogueResEndId.append(ctx.allocator, row.Id);
            try season_data.RogueResEndAward.append(ctx.allocator, .{
                .Id = row.Id,
                .Current = 1,
                .Target = 1,
                .Status = if (claimed) .ActivityTaskTaken else .ActivityTaskFinish,
                .PreItemMap = .empty,
            });
        }
        try data.PermanentSeasonData.append(ctx.allocator, season_data);
    }

    var task_data: pb.RogueResTaskData = .{};
    var collections: std.ArrayList(pb.MapEntry(i32, pb.SignState)) = .empty;
    for (assets.tables.rogue_res_collection.items) |row| {
        const claimed = simple_activity2.getValue(info, ctx.activity_id, grp_rr_collection, row.IdKey) > 0;
        try collections.append(ctx.allocator, .{
            .key = row.IdKey,
            .value = if (claimed) .IsReceive else .Unlock,
        });
    }
    task_data.RogueResCollectionState = collections;
    task_data.PermanentRogueData = .{ .Data = null };
    data.RogueResTaskData = task_data;
    return data;
}

pub const RogueResClaim = struct {
    code: pb.ErrorCode = .Success,
    claimed_ids: std.ArrayList(i32) = .empty,
};

// 28009 bhc {3 UHn seasonId, 4 c5n endAwardId} -> 17493 Lhc {15 Q4n}
pub fn claimRogueResEnd(
    ctx: simple_activity2.Ctx,
    activity_id_hint: i32,
    season_id: i32,
    award_id: i32,
) !RogueResClaim {
    var result: RogueResClaim = .{};
    const activity_id = resolveActivityId(ctx.assets, activity_id_hint, .RogueRes);
    if (activity_id == 0) {
        result.code = .ErrActivityNotOpenTip;
        return result;
    }
    _ = season_id;
    var drop_id: i32 = 0;
    var found = false;
    for (ctx.assets.tables.rogue_res_end_award.items) |row| {
        if (row.Id != award_id) continue;
        found = true;
        drop_id = row.Award;
        break;
    }
    if (!found) {
        result.code = .RequestParamError;
        return result;
    }
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    if (simple_activity2.getValue(info, activity_id, grp_rr_end_claimed, award_id) > 0) {
        result.code = .RequestParamError;
        return result;
    }
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_rr_end_claimed, award_id, 1);
    const save = activity_progress.prepareSave(ctx.alloc.arena, ctx.player_id, info) catch {
        result.code = .InternalError;
        return result;
    };
    _ = activity_reward.grantDropWithSaves(ctx.reward(), if (drop_id > 0) drop_id else 0, &.{save}) catch |err| {
        log.err("failed to commit rogue_res_end: {t}", .{err});
        result.code = .InternalError;
        return result;
    };
    try result.claimed_ids.append(ctx.alloc.arena, award_id);
    return result;
}

// 24834 Uhc {10 v9n collectionIdKey} -> 29739 Bhc {12 Q4n}
pub fn claimRogueResCollection(ctx: simple_activity2.Ctx, activity_id_hint: i32, id_key: i32) !RogueResClaim {
    var result: RogueResClaim = .{};
    const activity_id = resolveActivityId(ctx.assets, activity_id_hint, .RogueRes);
    if (activity_id == 0) {
        result.code = .ErrActivityNotOpenTip;
        return result;
    }
    var drop_id: i32 = 0;
    var found = false;
    for (ctx.assets.tables.rogue_res_collection.items) |row| {
        if (row.IdKey != id_key) continue;
        found = true;
        drop_id = row.Award;
        break;
    }
    if (!found) {
        result.code = .RequestParamError;
        return result;
    }
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    if (simple_activity2.getValue(info, activity_id, grp_rr_collection, id_key) > 0) {
        result.code = .RequestParamError;
        return result;
    }
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_rr_collection, id_key, 1);
    const save = activity_progress.prepareSave(ctx.alloc.arena, ctx.player_id, info) catch {
        result.code = .InternalError;
        return result;
    };
    _ = activity_reward.grantDropWithSaves(ctx.reward(), if (drop_id > 0) drop_id else 0, &.{save}) catch |err| {
        log.err("failed to commit rogue_res_collection: {t}", .{err});
        result.code = .InternalError;
        return result;
    };
    try result.claimed_ids.append(ctx.alloc.arena, id_key);
    return result;
}

// =====================================================================
// RacingBets / BetHorses (ActivityType 42)
// =====================================================================

const grp_bets_reward_claimed: i32 = 4721;
const grp_bets_cash: i32 = 4722;
const grp_bets_total_cash: i32 = 4723;
const grp_bets_hit: i32 = 4724;
const grp_bets_close_settle: i32 = 4725;

fn betsSeasonRow(assets: *const Assets) ?Assets.DataTables.RacingBetsSeason {
    if (assets.tables.racing_bets_season.items.len > 0) return assets.tables.racing_bets_season.items[0];
    return null;
}

pub fn buildRacingBets(ctx: simple_activity2.BuildContext) !pb.ActivityBetHorsesData {
    const assets = ctx.assets;
    const info = simple_activity2.loadInfo(ctx.fs, ctx.allocator, ctx.player_id);
    var data: pb.ActivityBetHorsesData = .{ .ActivityId = ctx.activity_id };

    const season = betsSeasonRow(assets);
    const start = ctx.now - 86400 * 2;
    const end = ctx.now + 30 * 86400;
    data.StartAndEndTime = .{ .BeginTime = start, .EndTime = end };

    for (assets.tables.racing_bets_group_match.items) |row| {
        var leg_list: std.ArrayList(pb.RacingBetsLegMatch) = .empty;
        for (assets.tables.racing_bets_leg_matches.items) |leg| {
            if (leg.MatchId != row.Id) continue;
            try leg_list.append(ctx.allocator, .{ .Id = leg.Id });
        }
        try data.MatchInfo.append(ctx.allocator, .{
            .MatchId = row.Id,
            .GroupMatchTime = .{ .BeginTime = start, .EndTime = end },
            .LegMatch = leg_list,
            .PromoteDangoList = .empty,
            .Dangos = .empty,
        });
    }

    var season_data: pb.RacingBetsSeasonData = .{};
    season_data.CurCash = clampI32(simple_activity2.getValue(info, ctx.activity_id, grp_bets_cash, 0));
    season_data.TotalCash = clampI32(simple_activity2.getValue(info, ctx.activity_id, grp_bets_total_cash, 0));
    season_data.HitNum = clampI32(simple_activity2.getValue(info, ctx.activity_id, grp_bets_hit, 0));
    for (assets.tables.racing_bets_leg_matches.items) |leg| {
        try season_data.RacingBetsLegMatchData.append(ctx.allocator, .{ .LegMatchesId = leg.Id });
    }
    data.RacingBetsSeasonData = season_data;

    for (assets.tables.racing_bets_reward.items) |row| {
        const claimed = simple_activity2.getValue(info, ctx.activity_id, grp_bets_reward_claimed, row.Id) > 0;
        try data.BetsRewardData.append(ctx.allocator, .{
            .Id = row.Id,
            .Status = if (claimed) .Received else .TaskFinish,
            .Progress = 1,
            .TargetProgress = 1,
            .ConditionFinishState = true,
        });
    }

    var times: std.ArrayList(i64) = .empty;
    try times.append(ctx.allocator, start);
    data.LegMatchTimeList = times;

    var closed: std.ArrayList(i32) = .empty;
    for (assets.tables.racing_bets_leg_matches.items) |leg| {
        if (simple_activity2.getValue(info, ctx.activity_id, grp_bets_close_settle, leg.Id) > 0) {
            try closed.append(ctx.allocator, leg.Id);
        }
    }
    data.CloseSettleMenuLegMatchList = closed;
    if (season) |s| {
        _ = s;
    }
    return data;
}

pub const BetClaim = struct {
    code: pb.ErrorCode = .Success,
    cur_cash: i32 = 0,
    total_cash: i32 = 0,
    hit_num: i32 = 0,
};

// 16270 Az_ {5 Kz_ amount, 9 zZ_ oddsVersion, 12 w6n, 13 _J_, 14 mJ_ legId, 15 gJ_} -> 29611 Pz_ {12 jRs, 1 Q4n}
// 22909 ZRc {4 Kz_ amount, 7 w6n, 14 mJ_} -> 17070 KSc {4 Q4n}
// Both mutate the player's cash balance; the private server keeps a simple
// cash ledger (bet debits, refunds credit) without simulating races.
pub fn racingBetsCash(
    ctx: simple_activity2.Ctx,
    activity_id_hint: i32,
    delta: i32,
) !BetClaim {
    var result: BetClaim = .{};
    const activity_id = resolveActivityId(ctx.assets, activity_id_hint, .BetHorses);
    if (activity_id == 0) {
        result.code = .ErrActivityNotOpenTip;
        return result;
    }
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    const cur = clampI32(simple_activity2.getValue(info, activity_id, grp_bets_cash, 0));
    const next = cur + delta;
    if (next < 0) {
        result.code = .RequestParamError;
        result.cur_cash = cur;
        return result;
    }
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_bets_cash, 0, next);
    if (delta > 0) {
        const total = clampI32(simple_activity2.getValue(info, activity_id, grp_bets_total_cash, 0));
        if (next > total) {
            info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_bets_total_cash, 0, next);
        }
        info = try activity_progress.add(ctx.alloc.arena, info, activity_id, grp_bets_hit, 0, 1);
    }
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) {
        result.code = .InternalError;
        return result;
    }
    result.cur_cash = next;
    result.total_cash = clampI32(simple_activity2.getValue(info, activity_id, grp_bets_total_cash, 0));
    result.hit_num = clampI32(simple_activity2.getValue(info, activity_id, grp_bets_hit, 0));
    return result;
}

// 17938 Bz_ {13 gps rewardId} -> 19125 qz_ {7 zz_, 9 UJ_, 2 Q4n, 8 DJ_}
pub fn claimRacingBetsReward(ctx: simple_activity2.Ctx, activity_id_hint: i32, reward_id: i32) !BetClaim {
    var result: BetClaim = .{};
    const activity_id = resolveActivityId(ctx.assets, activity_id_hint, .BetHorses);
    if (activity_id == 0) {
        result.code = .ErrActivityNotOpenTip;
        return result;
    }
    var found = false;
    var drop_id: i32 = 0;
    for (ctx.assets.tables.racing_bets_reward.items) |row| {
        if (row.Id != reward_id) continue;
        found = true;
        var it = row.TargetReward.map.iterator();
        while (it.next()) |entry| {
            if (entry.key_ptr.* > 0 and entry.value_ptr.* > 0) {
                drop_id = entry.key_ptr.*;
                break;
            }
        }
        break;
    }
    if (!found) {
        result.code = .RequestParamError;
        return result;
    }
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    if (simple_activity2.getValue(info, activity_id, grp_bets_reward_claimed, reward_id) > 0) {
        result.code = .RequestParamError;
        return result;
    }
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_bets_reward_claimed, reward_id, 1);
    const save = activity_progress.prepareSave(ctx.alloc.arena, ctx.player_id, info) catch {
        result.code = .InternalError;
        return result;
    };
    _ = activity_reward.grantDropWithSaves(ctx.reward(), if (drop_id > 0) drop_id else 0, &.{save}) catch |err| {
        log.err("failed to commit racing_bets_reward: {t}", .{err});
        result.code = .InternalError;
        return result;
    };
    return result;
}

// 15685 gTC {3 mJ_ legId, 15 w6n} -> 23836 fTC {7 Q4n} - close settle menu
pub fn closeRacingBetsSettleMenu(ctx: simple_activity2.Ctx, activity_id_hint: i32, leg_id: i32) !pb.ErrorCode {
    const activity_id = resolveActivityId(ctx.assets, activity_id_hint, .BetHorses);
    if (activity_id == 0) return .ErrActivityNotOpenTip;
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_bets_close_settle, leg_id, 1);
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
        .RogueRes => {
            const out: DataField = .{ .ActivityPermanentRogueData = try buildRogueRes(ctx) };
            return out;
        },
        .BetHorses => {
            const out: DataField = .{ .ActivityBetHorsesData = try buildRacingBets(ctx) };
            return out;
        },
        else => return null,
    }
}
