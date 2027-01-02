const std = @import("std");
const pb = @import("proto").pb;
const Assets = @import("../../data/Assets.zig");
const mem = @import("../../mem.zig");
const simple_activity2 = @import("simple_activity2.zig");
const condition_eval = @import("condition_eval.zig");
const activity_progress = @import("activity_progress.zig");
const activity_reward = @import("activity_reward.zig");
const ActivityProgressInfo = @import("../../fs/ActivityProgressInfo.zig");
const DungeonInfo = @import("../../fs/DungeonInfo.zig");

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

// =====================================================================
// TrapDefense (ActivityType 57)
// =====================================================================

const grp_td_tech: i32 = 5201; // unlocked talent node ids
const grp_td_reward: i32 = 5202; // claimed reward ids
const grp_td_special: i32 = 5203; // claimed special rewards
const grp_td_pass: i32 = 5204; // passed challenge ids
const grp_td_build: i32 = 5205; // building level (key = building id)

const grp_td_aux: i32 = 5206; // auxiliary level (key = auxiliary id)
const grp_td_star: i32 = 5207; // star rank reached per challenge (key = challenge id); value 0..max stars, counts upward so a lower replay never demotes
const grp_td_max_wave: i32 = 5208; // best finished wave per challenge (key = challenge id)
const grp_td_leaved: i32 = 5209; // left-mid-battle flag per challenge (key = challenge id)

const grp_td_shop_item: i32 = 5220; // bought count per TrapDefenseItem.Id
const grp_td_shop_bd: i32 = 5221; // sold BD groups (key = TrapDefenseBdGroup.Id)
const grp_td_shop_refresh: i32 = 5222; // refresh counter at key 0
const grp_td_shop_offers: i32 = 5223; // item ids on the current shelf

/// Total stars the player has earned across every TrapDefense challenge
/// (grp_td_star is written per challenge by trapDefenseQuit, counts upward and
/// never demotes). This is the only real completion signal the server owns; a
/// fresh account that has never cleared a run has 0 and therefore may claim
/// nothing. The client's reward rows carry CurProgress/Target and show Finish
/// only when CurProgress >= Target, so both the push and the claim must derive
/// progress from real play rather than treating every unclaimed row as done.
fn tdTotalStars(assets: *const Assets, info: ActivityProgressInfo, activity_id: i32) i32 {
    var total: i32 = 0;
    for (assets.tables.trap_defense_activity.items) |row| {
        if (row.ActivityId != activity_id) continue;
        const s = clampI32(simple_activity2.getValue(info, activity_id, grp_td_star, row.Id));
        total = std.math.add(i32, total, @max(s, 0)) catch std.math.maxInt(i32);
    }
    return total;
}

/// TrapDefenseReward ids encode `<type><ordinal>` (Type1 ids 1001..1006,
/// Type2 2001..2006, Type3 3001..3006, Type4/Resident 5001..5016). The trailing
/// 3 digits are the milestone ordinal: the reward unlocks at that many total
/// stars. That mirrors the client's per-type sorted progress list and keeps the
/// ladder monotonic with real clears.
fn tdRewardStarTarget(reward_id: i32) i32 {
    const ord = @mod(reward_id, 1000);
    return if (ord > 0) ord else 1;
}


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
    const total_stars = tdTotalStars(assets, info, ctx.activity_id);
    var special_owned: i32 = 0;
    if (ctx.inventory_comp) |inv| {
        for (assets.tables.trap_defense_special_reward.items) |r| {
            if (r.ActivityId != ctx.activity_id) continue;
            special_owned = clampI32(@as(i64, inv.info.normalItemCount(r.NeedItemId)));
            break;
        }
    }
    for (assets.tables.trap_defense_reward.items) |row| {
        if (row.ActivityId != ctx.activity_id) continue;
        const claimed = simple_activity2.getValue(info, ctx.activity_id, grp_td_reward, row.Id) > 0;
        const target = tdRewardStarTarget(row.Id);
        const status: pb.ConditionTaskState = if (claimed)
            .ConditionTaskTaken
        else if (total_stars >= target)
            .ConditionTaskFinish
        else
            .ConditionTaskRunning;
        try data.Rewards.append(ctx.allocator, .{
            .ActivityServerRewardItemData = .{
                .Id = row.Id,
                .Current = if (total_stars >= target) target else total_stars,
                .Target = target,
                .Status = status,
            },
            .StartTime = data.StartTime,
            .EndTime = data.EndTime,
        });
    }
    for (assets.tables.trap_defense_special_reward.items) |row| {
        if (row.ActivityId != ctx.activity_id) continue;
        const claimed = simple_activity2.getValue(info, ctx.activity_id, grp_td_special, row.Id) > 0;
        const target = @max(row.Target, 1);
        const status: pb.ConditionTaskState = if (claimed)
            .ConditionTaskTaken
        else if (special_owned >= target)
            .ConditionTaskFinish
        else
            .ConditionTaskRunning;
        try data.SpecialReward.append(ctx.allocator, .{
            .ActivityServerRewardItemData = .{
                .Id = row.Id,
                .Current = if (special_owned >= target) target else special_owned,
                .Target = target,
                .Status = status,
            },
            .StartTime = data.StartTime,
            .EndTime = data.EndTime,
        });
    }
    for (assets.tables.trap_defense_building.items) |row| {
        const level = clampI32(simple_activity2.getValue(info, ctx.activity_id, grp_td_build, row.Id));
        // Level 0 means this id was never raised; report its authored level so a
        // fresh account sees the unlocked baseline. Branch is the slot the id
        // itself encodes (row.Branch), not a fixed 0.
        try data.Buildings.append(ctx.allocator, .{
            .Id = row.Id,
            .Level = if (level > 0) level else row.Level,
            .Branch = row.Branch,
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
            .Level = if (level > 0) level else row.Level,
            .Branch = row.Branch,
            .MaxLevel = @max(row.Level, 1),
        });
    }
    for (assets.tables.trap_defense_activity.items) |row| {
        if (row.ActivityId != ctx.activity_id) continue;
        const passed = simple_activity2.getValue(info, ctx.activity_id, grp_td_pass, row.Id) > 0;
        const stars = clampI32(simple_activity2.getValue(info, ctx.activity_id, grp_td_star, row.Id));
        const max_stars: i32 = @intCast(@max(row.StarRatingConditions.len, 0));
        var targets: std.ArrayList(i32) = .empty;
        var i: i32 = 0;
        while (i < @min(stars, max_stars)) : (i += 1) {
            try targets.append(ctx.allocator, i + 1);
        }
        // Reward-taking for this challenge: a row is done when every authored
        // reward row whose star target the challenge reached has been claimed
        // and no such row remains. 4.0 field is `Rewarded` (#5) — already paid
        // out, not "has something to claim".
        var all_reached_claimed: bool = true;
        var any_reached: bool = false;
        for (assets.tables.trap_defense_reward.items) |rw| {
            if (rw.ActivityId != row.ActivityId) continue;
            if (total_stars < tdRewardStarTarget(rw.Id)) continue;
            any_reached = true;
            if (simple_activity2.getValue(info, ctx.activity_id, grp_td_reward, rw.Id) == 0) all_reached_claimed = false;
        }
        const rewarded = any_reached and all_reached_claimed;
        try data.Challenges.append(ctx.allocator, .{
            .ChallengeId = row.Id,
            .Unlock = true,
            .Target = targets,
            .Passed = passed,
            .Rewarded = rewarded,
            .UnlockTime = data.StartTime,
            .Leaved = simple_activity2.getValue(info, ctx.activity_id, grp_td_leaved, row.Id) > 0,
            .MaxWave = clampI32(simple_activity2.getValue(info, ctx.activity_id, grp_td_max_wave, row.Id)),
        });
    }
    return data;
}

pub fn trapDefenseClaimReward(ctx: simple_activity2.Ctx, activity_id_hint: i32, reward_id: i32) !pb.ErrorCode {
    const activity_id = resolveActivityId(ctx.assets, activity_id_hint, .TrapDefense);
    if (activity_id == 0) return .ErrActivityNotOpenTip;
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    var drop_id: i32 = 0;
    var found = false;
    for (ctx.assets.tables.trap_defense_reward.items) |row| {
        if (row.Id != reward_id) continue;
        drop_id = row.RewardId;
        found = true;
        break;
    }
    if (!found) return .RequestParamError;
    if (simple_activity2.getValue(info, activity_id, grp_td_reward, reward_id) > 0) return .RequestParamError;
    const target = tdRewardStarTarget(reward_id);
    if (tdTotalStars(ctx.assets, info, activity_id) < target) return .ErrMoonActivityReward;
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_td_reward, reward_id, 1);
    const save = activity_progress.prepareSave(ctx.alloc.arena, ctx.player_id, info) catch return .InternalError;
    _ = activity_reward.grantDropWithSaves(ctx.reward(), if (drop_id > 0) drop_id else 0, &.{save}) catch |err| {
        log.err("failed to grant trap_defense_reward {d}: {t}", .{ reward_id, err });
        return .InternalError;
    };
    return .Success;
}

pub fn trapDefenseSpecialClaim(ctx: simple_activity2.Ctx, activity_id_hint: i32, reward_id: i32) !pb.ErrorCode {
    const activity_id = resolveActivityId(ctx.assets, activity_id_hint, .TrapDefense);
    if (activity_id == 0) return .ErrActivityNotOpenTip;
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    var drop_id: i32 = 0;
    var need_item: i32 = 0;
    var target: i32 = 0;
    var found = false;
    for (ctx.assets.tables.trap_defense_special_reward.items) |row| {
        if (row.Id != reward_id) continue;
        drop_id = row.RewardId;
        need_item = row.NeedItemId;
        target = @max(row.Target, 1);
        found = true;
        break;
    }
    if (!found) return .RequestParamError;
    if (simple_activity2.getValue(info, activity_id, grp_td_special, reward_id) > 0) return .RequestParamError;
    // The special reward tracks a cumulative item tally (NeedItemId owned vs
    // Target); claiming before that tally is reached is the same "no completion
    // producer" exploit the regular rewards had.
    if (need_item > 0 and clampI32(@as(i64, ctx.inventory_comp.info.normalItemCount(need_item))) < target)
        return .ErrMoonActivityReward;
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_td_special, reward_id, 1);
    const save = activity_progress.prepareSave(ctx.alloc.arena, ctx.player_id, info) catch return .InternalError;
    _ = activity_reward.grantDropWithSaves(ctx.reward(), if (drop_id > 0) drop_id else 0, &.{save}) catch |err| {
        log.err("failed to grant trap_defense_special {d}: {t}", .{ reward_id, err });
        return .InternalError;
    };
    return .Success;
}

pub fn trapDefenseUnlockTech(ctx: simple_activity2.Ctx, activity_id_hint: i32, node_id: i32) !pb.ErrorCode {
    const activity_id = resolveActivityId(ctx.assets, activity_id_hint, .TrapDefense);
    if (activity_id == 0) return .ErrActivityNotOpenTip;
    var tech: ?Assets.DataTables.TrapDefenseTech = null;
    for (ctx.assets.tables.trap_defense_tech.items) |row| {
        if (row.Id == node_id) { tech = row; break; }
    }
    const row = tech orelse return .ErrTrapDefenseActivityConfig;
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    // A node needs every PreNode unlocked first.
    for (row.PreNode) |pre| {
        if (simple_activity2.getValue(info, activity_id, grp_td_tech, pre) == 0) return .ErrTrapDefenseActivityConfig;
    }
    if (simple_activity2.getValue(info, activity_id, grp_td_tech, node_id) > 0) return .RequestParamError;
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_td_tech, node_id, 1);
    return tdSpend(ctx, info, tdTechPointItem(ctx.assets), row.UnlockCost);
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

/// Star rank for one challenge, as the number of star milestones reached.
/// Rows are judged by TrapDefenseActivity.StarRatingConditions order, matching
/// the client's GetStarStateList, where index N counts only if TargetProgress
/// holds at least N+1 entries.
pub fn trapDefenseStarCount(ctx: simple_activity2.Ctx, activity_id: i32, row: Assets.DataTables.TrapDefenseActivity, for_wave: i32) i32 {
    _ = ctx;
    _ = activity_id;
    // Wave-derived stars: every StarRatingCondition with an ArrayInt wave
    // threshold <= for_wave counts as reached. The table stores those as
    // {kind, value}, and the flag 1 has historically meant "wave target".
    var stars: i32 = 0;
    for (row.StarRatingConditions) |entry| {
        const vals = entry.ArrayInt;
        if (vals.len < 2) continue;
        if (vals[0] != 1) continue;
        if (for_wave >= vals[1]) stars += 1;
    }
    return stars;
}

pub fn trapDefenseWaveTargets(row: Assets.DataTables.TrapDefenseActivity) i32 {
    return @intCast(row.StarRatingConditions.len);
}

/// Result of leaving a TrapDefense battle: persist stars, pass state and wave
/// history. `settle` mirrors TrapDefenseChallengeQuitRequest.Settle — the
/// client only settles a run it did not abandon.
// ---------------------------------------------------------------- TrapDefense
// development: building/auxiliary level, branch pick and reset.
//
// Ids are dense: TrapDefenseBuilding Id = <BuildingType>*10000 + <Level>*100 +
// <Branch> (e.g. 1010301 is type 1, level 3, branch 1). A type starts unlocked
// at InitMaxLevel on branch 0, levels up to MaxLevel spending
// TrapDefenseBuilding.UpgradeCost, and once at max level picks one branch
// (BranchCount rows). Upgrading the branch row into the same slot then costs
// its own UpgradeCost. Every spend is TechPointItem from TrapDefenseBaseConfig.

fn tdTechPointItem(assets: *const Assets) i32 {
    for (assets.tables.trap_defense_base_config.items) |row| {
        return row.TechPointItem;
    }
    return 0;
}

fn tdActivityId(assets: *const Assets) i32 {
    for (assets.tables.trap_defense_base_config.items) |row| {
        return row.ActivityId;
    }
    return 0;
}

/// Resolve a client dev id (either the full table Id like 1010100, or a bare
/// building type like 1) to the building's canonical base row (branch 0).
/// buildTrapDefense reads grp_td_build keyed by row.Id, so callers must store
/// under that same row.Id — never under the raw request id.
fn tdBuildingRowById(assets: *const Assets, raw: i32) ?Assets.DataTables.TrapDefenseBuilding {
    for (assets.tables.trap_defense_building.items) |row| {
        if (row.Id == raw) return row;
    }
    // Bare id: the type's branch-0 base row (Level 1). The table always ships a
    // `<type>*10000 + 100` row for each type, which is the canonical slot.
    for (assets.tables.trap_defense_building.items) |row| {
        if (row.BuildingType == raw and row.Branch == 0) return row;
    }
    return null;
}

fn tdAuxRowById(assets: *const Assets, raw: i32) ?Assets.DataTables.TrapDefenseAuxiliary {
    for (assets.tables.trap_defense_auxiliary.items) |row| {
        if (row.Id == raw) return row;
    }
    for (assets.tables.trap_defense_auxiliary.items) |row| {
        if (row.AuxiliaryType == raw and row.Branch == 0) return row;
    }
    return null;
}

fn tdBuildingRow(assets: *const Assets, type_id: i32, level: i32, branch: i32) ?Assets.DataTables.TrapDefenseBuilding {
    for (assets.tables.trap_defense_building.items) |row| {
        if (row.BuildingType == type_id and row.Level == level and row.Branch == branch) return row;
    }
    return null;
}

fn tdAuxRow(assets: *const Assets, type_id: i32, level: i32, branch: i32) ?Assets.DataTables.TrapDefenseAuxiliary {
    for (assets.tables.trap_defense_auxiliary.items) |row| {
        if (row.AuxiliaryType == type_id and row.Level == level and row.Branch == branch) return row;
    }
    return null;
}

fn tdTypeMaxLevel(assets: *const Assets, is_building: bool, type_id: i32) i32 {
    if (is_building) {
        for (assets.tables.trap_defense_building_type.items) |row| {
            if (row.Id == type_id) return row.MaxLevel;
        }
    } else {
        for (assets.tables.trap_defense_auxiliary_type.items) |row| {
            if (row.Id == type_id) return row.MaxLevel;
        }
    }
    return 1;
}

fn tdSpend(ctx: simple_activity2.Ctx, info: ActivityProgressInfo, item_id: i32, count: i32) !pb.ErrorCode {
    const save = activity_progress.prepareSave(ctx.alloc.arena, ctx.player_id, info) catch return .InternalError;
    const item_txn = @import("item_txn.zig");
    var one: [1]item_txn.Item = .{.{ .id = item_id, .count = count }};
    var none: [0]item_txn.Item = .{};
    const consumes = if (count > 0) one[0..] else none[0..];
    _ = item_txn.transact(
        ctx.alloc,
        ctx.fs,
        ctx.conn,
        ctx.io,
        ctx.assets,
        ctx.inventory_comp,
        ctx.basic_comp,
        consumes,
        &.{},
        &.{save},
    ) catch |err| {
        if (err == error.ConsumeNotEnough) return .ErrItemNotEnough;
        log.err("trap defense spend failed: {t}", .{err});
        return .InternalError;
    };
    return .Success;
}

/// Raise one building/auxiliary slot to `target_level`, spending the row's
/// UpgradeCost. Shared by level-up and branch pick: the caller resolves the
/// target row, this stores it.
fn tdStoreLevel(ctx: simple_activity2.Ctx, activity_id: i32, group: i32, key: i32, target_level: i32, price: i32) !pb.ErrorCode {
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    const current = clampI32(simple_activity2.getValue(info, activity_id, group, key));
    if (target_level <= current) return .Success;
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, group, key, target_level);
    return tdSpend(ctx, info, tdTechPointItem(ctx.assets), price);
}

/// Put the trap-defense tool item in the run (ItemConfigId is TrapDefenseItem.Id
/// whose ExploreToolId is the carried backpack item). Consuming the carried item
/// is the spend; the in-run effect is client-side.
/// Push the whole development panel after any building/auxiliary change, so the
/// client sees the new levels without a full activity refetch.
pub fn pushTrapDefenseDevelop(ctx: simple_activity2.Ctx, activity_id_hint: i32) void {
    const activity_id = resolveActivityId(ctx.assets, activity_id_hint, .TrapDefense);
    if (activity_id == 0) return;
    const info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    var buildings: std.ArrayList(pb.TrapDefenseBuildingInfo) = .empty;
    var auxiliaries: std.ArrayList(pb.TrapDefenseAuxiliaryInfo) = .empty;
    for (ctx.assets.tables.trap_defense_building.items) |row| {
        const level = clampI32(simple_activity2.getValue(info, activity_id, grp_td_build, row.Id));
        buildings.append(ctx.alloc.arena, .{
            .Id = row.Id,
            .Level = if (level > 0) level else row.Level,
            .Branch = row.Branch,
            .CurMaxLevel = @max(row.Level, 1),
            .CellPrice = 0,
            .OriginalConstructPrice = row.UpgradeCost,
            .DiscountConstructPrice = row.UpgradeCost,
            .DeconstructReturn = 0,
        }) catch return;
    }
    for (ctx.assets.tables.trap_defense_auxiliary.items) |row| {
        const level = clampI32(simple_activity2.getValue(info, activity_id, grp_td_aux, row.Id));
        auxiliaries.append(ctx.alloc.arena, .{
            .Id = row.Id,
            .Level = if (level > 0) level else row.Level,
            .Branch = row.Branch,
            .CurMaxLevel = @max(row.Level, 1),
        }) catch return;
    }
    ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.TrapDefenseDevelopInfoUpdateNotify{
        .Auxiliaries = auxiliaries,
        .Buildings = buildings,
    }) catch |err| log.warn("trap defense develop notify failed: {t}", .{err});
}

// ---------------------------------------------------------------- TrapDefense shop
//
// The shop is per-run: the client pays with in-run gold and keeps stock local,
// so the server's only job is to bound refreshes and stock per challenge and
// reset those counters when the run ends. Every key is folded with the
// challenge id (`(challenge & 0xffff) << 16 | raw`) so two challenges never
// share a shelf, and quitting outside a challenge answers with the last
// observed shelf instead of refusing.

const td_shop_key_mask: i32 = 0xffff;

fn tdShopKey(challenge_id: i32, raw: i32) i32 {
    return (@as(i32, @intCast(challenge_id & td_shop_key_mask)) << 16) | @as(i32, @intCast(raw & td_shop_key_mask));
}

/// The shop row belongs to the challenge through its authored wave config:
/// TrapDefenseWave.ShopConfigId is the TrapDefenseItemShop.Id in play.
fn tdShopRowForChallenge(assets: *const Assets, challenge_id: i32) ?Assets.DataTables.TrapDefenseItemShop {
    var shop_id: i32 = 0;
    for (assets.tables.trap_defense_wave.items) |wave| {
        if (wave.TrapDefenseLevelId == challenge_id and wave.ShopConfigId > 0) {
            shop_id = wave.ShopConfigId;
            break;
        }
    }
    if (shop_id == 0) return tdShopRow(assets);
    return assets.tables.trap_defense_item_shop.getDataById(shop_id);
}

fn tdShopRow(assets: *const Assets) ?Assets.DataTables.TrapDefenseItemShop {
    for (assets.tables.trap_defense_item_shop.items) |row| return row;
    return null;
}

fn tdRefreshCost(shop: Assets.DataTables.TrapDefenseItemShop, used: i32) i32 {
    if (shop.TieredRefreshPrices.len == 0) return 0;
    const idx: usize = @intCast(@min(@max(used, 0), @as(i32, @intCast(shop.TieredRefreshPrices.len - 1))));
    return shop.TieredRefreshPrices[idx];
}

fn tdItemPrice(shop: Assets.DataTables.TrapDefenseItemShop, item_id: i32) ?i32 {
    for (shop.ItemInfos) |entry| {
        const vals = entry.ArrayInt;
        if (vals.len >= 2 and vals[0] == item_id) return vals[1];
    }
    return null;
}

fn tdItemInitStock(shop: Assets.DataTables.TrapDefenseItemShop, item_id: i32) ?i32 {
    for (shop.ItemInfos) |entry| {
        const vals = entry.ArrayInt;
        if (vals.len >= 3 and vals[0] == item_id) return vals[2];
    }
    return null;
}

fn tdItemMaxStock(shop: Assets.DataTables.TrapDefenseItemShop, item_id: i32) ?i32 {
    for (shop.ItemInfos) |entry| {
        const vals = entry.ArrayInt;
        if (vals.len >= 4 and vals[0] == item_id) return vals[3];
    }
    return null;
}

/// The free first shelf: authored stock before any purchase. The client pays
/// in run gold, so a purchase only decrements this shelf; no account item is
/// touched.
fn tdItemOfferStock(shop: Assets.DataTables.TrapDefenseItemShop, info: ActivityProgressInfo, activity_id: i32, challenge_id: i32, item_id: i32) i32 {
    const init_stock = tdItemInitStock(shop, item_id) orelse 0;
    const bought = clampI32(simple_activity2.getValue(info, activity_id, grp_td_shop_item, tdShopKey(challenge_id, item_id)));
    return @max(init_stock - bought, 0);
}

pub fn trapDefenseShopPanel(ctx: simple_activity2.Ctx, activity_id: i32, challenge_id: i32) ?pb.TrapDefenseShopPanelInfo {
    const shop = tdShopRowForChallenge(ctx.assets, challenge_id) orelse return null;
    const info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    var panel: pb.TrapDefenseShopPanelInfo = .{};
    const used = clampI32(simple_activity2.getValue(info, activity_id, grp_td_shop_refresh, tdShopKey(challenge_id, 0)));
    panel.RemainRefreshTimes = @max(shop.RefreshCount - used, 0);
    panel.TotalRefreshTimes = shop.RefreshCount;
    panel.RefreshCost = tdRefreshCost(shop, used);
    for (ctx.assets.tables.trap_defense_item.items) |item| {
        const price = tdItemPrice(shop, item.Id) orelse continue;
        panel.ShopProductPbInfos.append(ctx.alloc.arena, .{
            .ProductInfo = .{ .ItemPbInfo = .{ .ItemConfigId = item.Id, .StockCount = tdItemOfferStock(shop, info, activity_id, challenge_id, item.Id) } },
            .OriginalPrice = price,
            .DiscountPrice = price,
        }) catch return panel;
    }
    for (ctx.assets.tables.trap_defense_bd_group.items) |grp| {
        const sold = simple_activity2.getValue(info, activity_id, grp_td_shop_bd, tdShopKey(challenge_id, grp.Id)) > 0;
        panel.ShopProductPbInfos.append(ctx.alloc.arena, .{
            .ProductInfo = .{ .BdGroupPbInfo = .{ .BdGrougConfigId = grp.Id, .IsSold = sold } },
            .OriginalPrice = grp.ShopPrice,
            .DiscountPrice = grp.ShopPrice,
        }) catch return panel;
    }
    return panel;
}

pub const TdShopResult = struct { code: pb.ErrorCode = .Success, panel: ?pb.TrapDefenseShopPanelInfo = null };

/// Resolve the challenge the player is currently inside from the scene instance.
pub fn trapDefenseChallengeForInstance(assets: *const Assets, inst_id: i32) i32 {
    if (inst_id <= 0) return 0;
    for (assets.tables.trap_defense_activity.items) |row| {
        if (row.InstId == inst_id) return row.Id;
    }
    return 0;
}

pub fn trapDefenseShopRefresh(ctx: simple_activity2.Ctx, inst_id: i32) !TdShopResult {
    var out: TdShopResult = .{};
    const challenge_id = trapDefenseChallengeForInstance(ctx.assets, inst_id);
    if (challenge_id == 0) {
        // Outside a run there is no shelf to refresh; the authored default
        // shelf is what the client shows next time it enters.
        out.code = .ErrTrapDefenseChallengeConfig;
        return out;
    }
    const activity_id = resolveActivityId(ctx.assets, tdActivityId(ctx.assets), .TrapDefense);
    if (activity_id == 0) { out.code = .ErrActivityNotOpenTip; return out; }
    const shop = tdShopRowForChallenge(ctx.assets, challenge_id) orelse { out.code = .TrapDefenseShopConfigNotExist; return out; };
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    const used = clampI32(simple_activity2.getValue(info, activity_id, grp_td_shop_refresh, tdShopKey(challenge_id, 0)));
    if (used >= shop.RefreshCount) { out.code = .TrapDefenseShopRefreshCountNotEnough; return out; }
    // Refresh rolls a fresh shelf: clear per-item purchases and sold groups
    // for this challenge, then bump the counter.
    for (ctx.assets.tables.trap_defense_item.items) |item| {
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_td_shop_item, tdShopKey(challenge_id, item.Id), 0);
    }
    for (ctx.assets.tables.trap_defense_bd_group.items) |grp| {
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_td_shop_bd, tdShopKey(challenge_id, grp.Id), 0);
    }
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_td_shop_refresh, tdShopKey(challenge_id, 0), used + 1);
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) { out.code = .InternalError; return out; }
    out.panel = trapDefenseShopPanel(ctx, activity_id, challenge_id);
    return out;
}

pub fn trapDefenseShopBuyItem(ctx: simple_activity2.Ctx, inst_id: i32, item_id: i32, buy_count: i32) !TdShopResult {
    var out: TdShopResult = .{};
    const challenge_id = trapDefenseChallengeForInstance(ctx.assets, inst_id);
    if (challenge_id == 0) { out.code = .ErrTrapDefenseChallengeConfig; return out; }
    const activity_id = resolveActivityId(ctx.assets, tdActivityId(ctx.assets), .TrapDefense);
    if (activity_id == 0) { out.code = .ErrActivityNotOpenTip; return out; }
    const shop = tdShopRowForChallenge(ctx.assets, challenge_id) orelse { out.code = .TrapDefenseShopConfigNotExist; return out; };
    if (item_id <= 0) { out.code = .RequestParamError; return out; }
    _ = tdItemPrice(shop, item_id) orelse { out.code = .RequestParamError; return out; };
    const want = @max(buy_count, 1);
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    const key = tdShopKey(challenge_id, item_id);
    const bought = clampI32(simple_activity2.getValue(info, activity_id, grp_td_shop_item, key));
    if (tdItemOfferStock(shop, info, activity_id, challenge_id, item_id) < want) { out.code = .ErrItemNotEnough; return out; }
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_td_shop_item, key, bought + want);
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) { out.code = .InternalError; return out; }
    out.panel = trapDefenseShopPanel(ctx, activity_id, challenge_id);
    return out;
}

pub fn trapDefenseShopBuyBdGroup(ctx: simple_activity2.Ctx, inst_id: i32, group_id: i32) !TdShopResult {
    var out: TdShopResult = .{};
    const challenge_id = trapDefenseChallengeForInstance(ctx.assets, inst_id);
    if (challenge_id == 0) { out.code = .ErrTrapDefenseChallengeConfig; return out; }
    const activity_id = resolveActivityId(ctx.assets, tdActivityId(ctx.assets), .TrapDefense);
    if (activity_id == 0) { out.code = .ErrActivityNotOpenTip; return out; }
    var found = false;
    for (ctx.assets.tables.trap_defense_bd_group.items) |row| { if (row.Id == group_id) { found = true; break; } }
    if (!found) { out.code = .RequestParamError; return out; }
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    const key = tdShopKey(challenge_id, group_id);
    if (simple_activity2.getValue(info, activity_id, grp_td_shop_bd, key) > 0) { out.code = .RequestParamError; return out; }
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_td_shop_bd, key, 1);
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) { out.code = .InternalError; return out; }
    out.panel = trapDefenseShopPanel(ctx, activity_id, challenge_id);
    return out;
}

/// Clear the challenge's shelf when the run ends, so re-entry starts from the
/// authored shelf. Called from the quit handler on both settle and abandon.
pub fn trapDefenseShopClear(ctx: simple_activity2.Ctx, challenge_id: i32) !void {
    const activity_id = resolveActivityId(ctx.assets, tdActivityId(ctx.assets), .TrapDefense);
    if (activity_id == 0) return;
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    for (ctx.assets.tables.trap_defense_item.items) |item| {
        info = activity_progress.set(ctx.alloc.arena, info, activity_id, grp_td_shop_item, tdShopKey(challenge_id, item.Id), 0) catch return;
    }
    for (ctx.assets.tables.trap_defense_bd_group.items) |grp| {
        info = activity_progress.set(ctx.alloc.arena, info, activity_id, grp_td_shop_bd, tdShopKey(challenge_id, grp.Id), 0) catch return;
    }
    info = activity_progress.set(ctx.alloc.arena, info, activity_id, grp_td_shop_refresh, tdShopKey(challenge_id, 0), 0) catch return;
    _ = simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info);
}

pub fn trapDefenseUseItem(ctx: simple_activity2.Ctx, item_config_id: i32) !pb.ErrorCode {
    var row_opt: ?Assets.DataTables.TrapDefenseItem = null;
    for (ctx.assets.tables.trap_defense_item.items) |row| {
        if (row.Id == item_config_id) { row_opt = row; break; }
    }
    const row = row_opt orelse return .RequestParamError;
    if (row.ExploreToolId <= 0) return .Success;
    if (ctx.inventory_comp.info.normalItemCount(row.ExploreToolId) < 1) return .ErrItemNotEnough;
    const item_txn = @import("item_txn.zig");
    const consumes = [_]item_txn.Item{.{ .id = row.ExploreToolId, .count = 1 }};
    _ = item_txn.transact(
        ctx.alloc, ctx.fs, ctx.conn, ctx.io, ctx.assets,
        ctx.inventory_comp, ctx.basic_comp, &consumes, &.{}, &.{},
    ) catch |err| {
        if (err == error.ConsumeNotEnough) return .ErrItemNotEnough;
        log.err("trap defense use item failed: {t}", .{err});
        return .InternalError;
    };
    return .Success;
}

pub fn trapDefenseBuildingLevelUp(ctx: simple_activity2.Ctx, dev_id: i32) !pb.ErrorCode {
    const activity_id = tdActivityId(ctx.assets);
    if (activity_id == 0) return .ErrActivityNotOpenTip;
    const base = tdBuildingRowById(ctx.assets, dev_id) orelse return .ErrTrapDefenseBuildingConfig;
    const type_id = base.BuildingType;
    const max_level = tdTypeMaxLevel(ctx.assets, true, type_id);
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    const cur = clampI32(simple_activity2.getValue(info, activity_id, grp_td_build, base.Id));
    const cur_level = if (cur > 0) cur else base.Level;
    // Level alone is persisted (grp_td_build keyed by the branch-0 row id);
    // branch rows exist only at max level, so a chosen branch can never be
    // walked back by a later level-up - reaching max ends leveling either way.
    if (cur_level >= max_level) return .Success;
    const next = tdBuildingRow(ctx.assets, type_id, cur_level + 1, 0) orelse return .Success;
    const price: i32 = if (next.Level == cur_level + 1) next.UpgradeCost else 0;
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_td_build, base.Id, next.Level);
    return tdSpend(ctx, info, tdTechPointItem(ctx.assets), price);
}

pub fn trapDefenseBuildingBranch(ctx: simple_activity2.Ctx, dev_id: i32, branch: i32) !pb.ErrorCode {
    const activity_id = tdActivityId(ctx.assets);
    if (activity_id == 0) return .ErrActivityNotOpenTip;
    const base = tdBuildingRowById(ctx.assets, dev_id) orelse return .ErrTrapDefenseBuildingConfig;
    const max_level = tdTypeMaxLevel(ctx.assets, true, base.BuildingType);
    const row = tdBuildingRow(ctx.assets, base.BuildingType, max_level, branch) orelse return .ErrTrapDefenseBuildingBranch;
    return tdStoreLevel(ctx, activity_id, grp_td_build, base.Id, row.Level, row.UpgradeCost);
}

pub fn trapDefenseBuildingReset(ctx: simple_activity2.Ctx, dev_id: i32) !pb.ErrorCode {
    const activity_id = tdActivityId(ctx.assets);
    if (activity_id == 0) return .ErrActivityNotOpenTip;
    const base = tdBuildingRowById(ctx.assets, dev_id) orelse return .ErrTrapDefenseBuildingConfig;
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_td_build, base.Id, base.Level);
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .InternalError;
    return .Success;
}

pub fn trapDefenseAuxLevelUp(ctx: simple_activity2.Ctx, dev_id: i32) !pb.ErrorCode {
    const activity_id = tdActivityId(ctx.assets);
    if (activity_id == 0) return .ErrActivityNotOpenTip;
    const base = tdAuxRowById(ctx.assets, dev_id) orelse return .ErrTrapDefenseAuxiliaryConfig;
    const type_id = base.AuxiliaryType;
    const max_level = tdTypeMaxLevel(ctx.assets, false, type_id);
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    const cur = clampI32(simple_activity2.getValue(info, activity_id, grp_td_aux, base.Id));
    const cur_level = if (cur > 0) cur else base.Level;
    if (cur_level >= max_level) return .Success;
    const next = tdAuxRow(ctx.assets, type_id, cur_level + 1, 0) orelse return .Success;
    const price: i32 = if (next.Level == cur_level + 1) next.UpgradeCost else 0;
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_td_aux, base.Id, next.Level);
    return tdSpend(ctx, info, tdTechPointItem(ctx.assets), price);
}

pub fn trapDefenseAuxBranch(ctx: simple_activity2.Ctx, dev_id: i32, branch: i32) !pb.ErrorCode {
    const activity_id = tdActivityId(ctx.assets);
    if (activity_id == 0) return .ErrActivityNotOpenTip;
    const base = tdAuxRowById(ctx.assets, dev_id) orelse return .ErrTrapDefenseAuxiliaryConfig;
    const max_level = tdTypeMaxLevel(ctx.assets, false, base.AuxiliaryType);
    const row = tdAuxRow(ctx.assets, base.AuxiliaryType, max_level, branch) orelse return .ErrTrapDefenseAuxiliaryBranch;
    return tdStoreLevel(ctx, activity_id, grp_td_aux, base.Id, row.Level, row.UpgradeCost);
}

pub fn trapDefenseAuxReset(ctx: simple_activity2.Ctx, dev_id: i32) !pb.ErrorCode {
    const activity_id = tdActivityId(ctx.assets);
    if (activity_id == 0) return .ErrActivityNotOpenTip;
    const base = tdAuxRowById(ctx.assets, dev_id) orelse return .ErrTrapDefenseAuxiliaryConfig;
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_td_aux, base.Id, base.Level);
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .InternalError;
    return .Success;
}

pub fn trapDefenseDevelopReset(ctx: simple_activity2.Ctx, activity_id_hint: i32) !pb.ErrorCode {
    const activity_id = resolveActivityId(ctx.assets, activity_id_hint, .TrapDefense);
    if (activity_id == 0) return .ErrActivityNotOpenTip;
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    // Reset every known slot back to its level-1 branch-0 baseline; the client
    // rebuilds the panel from these rows.
    for (ctx.assets.tables.trap_defense_building.items) |row| {
        if (row.Level == 1 and row.Branch == 0) info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_td_build, row.Id, 1);
    }
    for (ctx.assets.tables.trap_defense_auxiliary.items) |row| {
        if (row.Level == 1 and row.Branch == 0) info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_td_aux, row.Id, 1);
    }
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .InternalError;
    return .Success;
}

pub fn trapDefenseQuit(
    ctx: simple_activity2.Ctx,
    challenge_id: i32,
    wave: i32,
    settle: bool,
) !pb.ErrorCode {
    const row = ctx.assets.tables.trap_defense_activity.getDataById(challenge_id) orelse {
        return .ErrTrapDefenseChallengeConfig;
    };
    const activity_id = resolveActivityId(ctx.assets, row.ActivityId, .TrapDefense);
    if (activity_id == 0) return .ErrActivityNotOpenTip;

    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    // The client's quit request only carries Settle (no wave), and the caller
    // passes wave=0. StarRatingConditions are wave ladders (thresholds 1/5/10),
    // so wave=0 yields 0 stars and a settled clear would never accrue any — the
    // star gate on reward claims would then lock every reward. On a settle the
    // player cleared the full ladder, so credit the challenge's maximum star
    // threshold: use the largest wave threshold in the row as the effective
    // wave. A non-settled quit keeps the reported (0) wave.
    var effective_wave = wave;
    if (settle) {
        for (row.StarRatingConditions) |entry| {
            const vals = entry.ArrayInt;
            if (vals.len < 2 or vals[0] != 1) continue;
            if (vals[1] > effective_wave) effective_wave = vals[1];
        }
    }
    const stars = trapDefenseStarCount(ctx, activity_id, row, effective_wave);
    const prev_stars = clampI32(simple_activity2.getValue(info, activity_id, grp_td_star, challenge_id));
    if (stars > prev_stars) {
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_td_star, challenge_id, stars);
    }
    const prev_wave = clampI32(simple_activity2.getValue(info, activity_id, grp_td_max_wave, challenge_id));
    if (effective_wave > prev_wave) {
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_td_max_wave, challenge_id, effective_wave);
    }
    if (settle) {
        // Every star route above assumes the wave ladder completed when the
        // client settled; the client only sends Settle=true after its own
        // clear, so mark the row passed and clear the abandoned flag.
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_td_pass, challenge_id, 1);
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_td_leaved, challenge_id, 0);
    } else {
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_td_leaved, challenge_id, 1);
    }
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .InternalError;
    return .Success;
}

pub fn trapDefenseRecordSlot(ctx: simple_activity2.Ctx, activity_id_hint: i32, slot: pb.TrapDefenseSlot) !pb.ErrorCode {
    const activity_id = resolveActivityId(ctx.assets, activity_id_hint, .TrapDefense);
    if (activity_id == 0) return .ErrActivityNotOpenTip;
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    if (slot.Equip) |equip| switch (equip) {
        .Building => |maybe_b| if (maybe_b) |b| {
            info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_td_build, b.Id, b.Level);
        },
        .Auxiliary => |maybe_a| if (maybe_a) |a| {
            info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_td_aux, a.Id, a.Level);
        },
    };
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
        var found = false;
        var group: i32 = 0;
        switch (kind) {
            .score => {
                group = grp_kt_score;
                for (ctx.assets.tables.kurotato_score_award.items) |row| {
                    if (row.Id != id) continue;
                    drop_id = row.DropId;
                    found = true;
                    break;
                }
            },
            .res => {
                group = grp_kt_res;
                for (ctx.assets.tables.kurotato_res_award.items) |row| {
                    if (row.Id != id) continue;
                    drop_id = row.DropId;
                    found = true;
                    break;
                }
            },
            .limit => {
                group = grp_kt_limit;
                for (ctx.assets.tables.kurotato_limit_award.items) |row| {
                    if (row.Id != id) continue;
                    drop_id = row.DropId;
                    found = true;
                    break;
                }
            },
        }
        if (!found) continue;
        if (simple_activity2.getValue(info, activity_id, group, id) > 0) continue;
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, group, id, 1);
        if (drop_id > 0) try pending_drops.append(ctx.alloc.arena, drop_id);
    }
    const save = activity_progress.prepareSave(ctx.alloc.arena, ctx.player_id, info) catch return .InternalError;
    _ = activity_reward.grantDropsWithSaves(ctx.reward(), pending_drops.items, &.{save}) catch |err| {
        log.err("failed to commit kurotato_award: {t}", .{err});
        return .InternalError;
    };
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
        var found = false;
        for (ctx.assets.tables.floro_ranch_task.items) |row| {
            if (row.Id != task_id) continue;
            drop_id = row.DropId;
            found = true;
            break;
        }
        if (!found) continue;
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_fr_task, task_id, 1);
        if (drop_id > 0) try pending_drops.append(ctx.alloc.arena, drop_id);
    }
    const save = activity_progress.prepareSave(ctx.alloc.arena, ctx.player_id, info) catch return .InternalError;
    _ = activity_reward.grantDropsWithSaves(ctx.reward(), pending_drops.items, &.{save}) catch |err| {
        log.err("failed to commit floro_ranch_task: {t}", .{err});
        return .InternalError;
    };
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
        const finished = if (ctx.dungeon_comp) |comp| row.InstId > 0 and DungeonInfo.getCount(comp.info.finish_counts, row.InstId) > 0 else false;
        try data.SurvivorsChallengeInfos.append(ctx.allocator, .{
            .ModeInfo = null,
            .LevelId = row.Id,
            .OpenTime = ctx.now - simple_activity2.day_seconds,
            .NormalInfo = .{
                .IsUnlocked = true,
                .ConditionGroupId = 0,
                .WaveId = 0,
                .KillMonsterCount = 0,
                .IsFinished = finished,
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
        var found = false;
        for (ctx.assets.tables.survivors_task.items) |row| {
            if (row.Id != task_id) continue;
            drop_id = row.DropId;
            found = true;
            break;
        }
        if (!found) continue;
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_sv_task, task_id, 1);
        if (drop_id > 0) try pending_drops.append(ctx.alloc.arena, drop_id);
    }
    const save = activity_progress.prepareSave(ctx.alloc.arena, ctx.player_id, info) catch return .InternalError;
    _ = activity_reward.grantDropsWithSaves(ctx.reward(), pending_drops.items, &.{save}) catch |err| {
        log.err("failed to commit survivors_task: {t}", .{err});
        return .InternalError;
    };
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
        var found = false;
        for (ctx.assets.tables.survivors_score_reward.items) |row| {
            if (row.Id != id) continue;
            drop_id = row.DropId;
            found = true;
            break;
        }
        if (!found) continue;
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_sv_score, id, 1);
        if (drop_id > 0) try pending_drops.append(ctx.alloc.arena, drop_id);
    }
    const save = activity_progress.prepareSave(ctx.alloc.arena, ctx.player_id, info) catch return .InternalError;
    _ = activity_reward.grantDropsWithSaves(ctx.reward(), pending_drops.items, &.{save}) catch |err| {
        log.err("failed to commit survivors_score: {t}", .{err});
        return .InternalError;
    };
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
const grp_ry_score: i32 = 5284; // best score (key = sub level id)
const grp_ry_accuracy: i32 = 5285; // best accuracy (key = sub level id)
pub const grp_ry_rank: i32 = 5286; // best rank (key = sub level id; lower = better)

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
            var sub_levels: std.ArrayList(pb.RhythmSubLevelPb) = .empty;
            for (assets.tables.rhythm_sub_level.items) |sub| {
                if (sub.LevelId != level.Id) continue;
                const best_score = clampI32(simple_activity2.getValue(info, ctx.activity_id, grp_ry_score, sub.Id));
                const best_accuracy = clampI32(simple_activity2.getValue(info, ctx.activity_id, grp_ry_accuracy, sub.Id));
                const rank_raw = clampI32(simple_activity2.getValue(info, ctx.activity_id, grp_ry_rank, sub.Id));
                const best_rank: ?pb.RhythmShipRank = if (rank_raw > 0)
                    std.enums.fromInt(pb.RhythmShipRank, rank_raw)
                else
                    null;
                try sub_levels.append(ctx.allocator, .{
                    .SubLevelId = sub.Id,
                    .Cleared = simple_activity2.getValue(info, ctx.activity_id, grp_ry_level, sub.Id) > 0,
                    .BestScore = best_score,
                    .BestAccuracy = best_accuracy,
                    .BestRank = best_rank,
                });
            }
            try planet.RhythmShipLevelPb.append(ctx.allocator, .{
                .LevelId = level.Id,
                .RhythmSubLevelPb = sub_levels,
            });
        }
        try data.RhythmShipPlanetPb.append(ctx.allocator, planet);
    }
    const RhythmTaskItem = std.meta.Elem(@FieldType(@FieldType(pb.RhythmActivityPb, "RhythmTask"), "items"));
    const RhythmTaskField = @FieldType(RhythmTaskItem, "TaskType");
    const RhythmTaskEnum = if (@typeInfo(RhythmTaskField) == .optional) @typeInfo(RhythmTaskField).optional.child else RhythmTaskField;
    for (assets.tables.rhythm_task.items) |row| {
        if (row.ActivityId != ctx.activity_id) continue;
        const task_type = std.enums.fromInt(RhythmTaskEnum, row.TaskType) orelse continue;
        const claimed = simple_activity2.getValue(info, ctx.activity_id, grp_ry_task, row.Id) > 0;
        try data.RhythmTask.append(ctx.allocator, .{
            .TaskType = task_type,
            .Task = blk: {
                var list: std.ArrayList(pb.ConditionTask) = .empty;
                // A task row carries no condition column; TaskTab is the
                // number of cleared sub levels it asks for.
                const target = @max(row.TaskTab, 1);
                const cleared = rhythmClearedCount(ctx.assets, info, ctx.activity_id);
                const done = cleared >= target;
                const status: pb.ConditionTaskState = if (claimed)
                    .ConditionTaskTaken
                else if (done)
                    .ConditionTaskFinish
                else
                    .ConditionTaskRunning;
                try list.append(ctx.allocator, .{
                    .Id = row.Id,
                    .Current = @min(cleared, target),
                    .Target = target,
                    .Status = status,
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

/// Cleared sub levels for one rhythm activity (grp_ry_level keys per sub id).
fn rhythmClearedCount(assets: *const Assets, info: ActivityProgressInfo, activity_id: i32) i32 {
    var cleared: i32 = 0;
    for (assets.tables.rhythm_sub_level.items) |sub| {
        if (simple_activity2.getValue(info, activity_id, grp_ry_level, sub.Id) > 0) cleared += 1;
    }
    return cleared;
}

fn rhythmTaskDone(assets: *const Assets, info: ActivityProgressInfo, activity_id: i32, task_tab: i32) bool {
    const target = @max(task_tab, 1);
    return rhythmClearedCount(assets, info, activity_id) >= target;
}

pub fn rhythmClaimTask(ctx: simple_activity2.Ctx, activity_id_hint: i32, task_ids: []const i32) !pb.ErrorCode {
    const activity_id = resolveActivityId(ctx.assets, activity_id_hint, .Rhythm);
    if (activity_id == 0) return .ErrActivityNotOpenTip;
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    var pending_drops: std.ArrayList(i32) = .empty;
    for (task_ids) |task_id| {
        if (simple_activity2.getValue(info, activity_id, grp_ry_task, task_id) > 0) continue;
        var drop_id: i32 = 0;
        var task_tab: i32 = 0;
        var found = false;
        for (ctx.assets.tables.rhythm_task.items) |row| {
            if (row.Id != task_id) continue;
            drop_id = row.DropId;
            task_tab = row.TaskTab;
            found = true;
            break;
        }
        if (!found) continue;
        if (!rhythmTaskDone(ctx.assets, info, activity_id, task_tab)) continue;
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_ry_task, task_id, 1);
        if (drop_id > 0) try pending_drops.append(ctx.alloc.arena, drop_id);
    }
    const save = activity_progress.prepareSave(ctx.alloc.arena, ctx.player_id, info) catch return .InternalError;
    _ = activity_reward.grantDropsWithSaves(ctx.reward(), pending_drops.items, &.{save}) catch |err| {
        log.err("failed to commit rhythm_task: {t}", .{err});
        return .InternalError;
    };
    return .Success;
}

pub fn rhythmSettle(ctx: simple_activity2.Ctx, activity_id_hint: i32, sub_level_id: i32, payload: ?pb.RhythmResultPayload) !pb.ErrorCode {
    const activity_id = resolveActivityId(ctx.assets, activity_id_hint, .Rhythm);
    if (activity_id == 0) return .ErrActivityNotOpenTip;
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_ry_level, sub_level_id, 1);
    if (payload) |p| {
        const cur_score = simple_activity2.getValue(info, activity_id, grp_ry_score, sub_level_id);
        if (p.Score > cur_score) {
            info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_ry_score, sub_level_id, p.Score);
        }
        const cur_acc = simple_activity2.getValue(info, activity_id, grp_ry_accuracy, sub_level_id);
        if (p.Accuracy > cur_acc) {
            info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_ry_accuracy, sub_level_id, p.Accuracy);
        }
        if (p.Rank) |rank| {
            const rank_value: i32 = @intFromEnum(rank);
            if (rank_value > 0) {
                // RhythmShipRank: SSS=1 is best, B=5 is worst; keep the smaller value.
                const cur_rank = simple_activity2.getValue(info, activity_id, grp_ry_rank, sub_level_id);
                if (cur_rank == 0 or rank_value < cur_rank) {
                    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_ry_rank, sub_level_id, rank_value);
                }
            }
        }
    }
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .InternalError;
    return .Success;
}

pub fn rhythmChangeRole(ctx: simple_activity2.Ctx, activity_id_hint: i32, role_id: i32) !pb.ErrorCode {
    const activity_id = resolveActivityId(ctx.assets, activity_id_hint, .Rhythm);
    if (activity_id == 0) return .ErrActivityNotOpenTip;
    var valid = false;
    for (ctx.assets.tables.rhythm_role.items) |row| {
        if (row.Id == role_id) {
            valid = true;
            break;
        }
    }
    if (!valid and role_id != 0) return .RequestParamError;
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_ry_role, 0, role_id);
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .InternalError;
    return .Success;
}

pub fn rhythmSubLevelRank(ctx: simple_activity2.Ctx, activity_id_hint: i32, sub_level_id: i32) i32 {
    const activity_id = resolveActivityId(ctx.assets, activity_id_hint, .Rhythm);
    if (activity_id == 0) return 0;
    const info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    return clampI32(simple_activity2.getValue(info, activity_id, grp_ry_rank, sub_level_id));
}

/// Pure read off an already-loaded progress record, for condition evaluators
/// that receive the activity info instead of doing their own file read.
pub fn rhythmSubLevelRankValue(info: ActivityProgressInfo, activity_id: i32, sub_level_id: i32) i32 {
    return clampI32(simple_activity2.getValue(info, activity_id, grp_ry_rank, sub_level_id));
}

pub fn rhythmBestScore(ctx: simple_activity2.Ctx, activity_id_hint: i32, sub_level_id: i32) i32 {
    const activity_id = resolveActivityId(ctx.assets, activity_id_hint, .Rhythm);
    if (activity_id == 0) return 0;
    const info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    return rhythmBestScoreValue(info, activity_id, sub_level_id);
}

pub fn rhythmBestScoreValue(info: ActivityProgressInfo, activity_id: i32, sub_level_id: i32) i32 {
    return clampI32(simple_activity2.getValue(info, activity_id, grp_ry_score, sub_level_id));
}

pub fn rhythmBestAccuracy(ctx: simple_activity2.Ctx, activity_id_hint: i32, sub_level_id: i32) i32 {
    const activity_id = resolveActivityId(ctx.assets, activity_id_hint, .Rhythm);
    if (activity_id == 0) return 0;
    const info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    return rhythmBestAccuracyValue(info, activity_id, sub_level_id);
}

pub fn rhythmBestAccuracyValue(info: ActivityProgressInfo, activity_id: i32, sub_level_id: i32) i32 {
    return clampI32(simple_activity2.getValue(info, activity_id, grp_ry_accuracy, sub_level_id));
}

pub fn rhythmCurrentRole(ctx: simple_activity2.Ctx, activity_id_hint: i32) i32 {
    const activity_id = resolveActivityId(ctx.assets, activity_id_hint, .Rhythm);
    if (activity_id == 0) return 0;
    const info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    return rhythmCurrentRoleValue(info, activity_id);
}

pub fn rhythmCurrentRoleValue(info: ActivityProgressInfo, activity_id: i32) i32 {
    return clampI32(simple_activity2.getValue(info, activity_id, grp_ry_role, 0));
}

pub fn rhythmBestRank(ctx: simple_activity2.Ctx, activity_id_hint: i32, sub_level_id: i32) ?pb.RhythmShipRank {
    const raw = rhythmSubLevelRank(ctx, activity_id_hint, sub_level_id);
    if (raw <= 0) return null;
    return std.enums.fromInt(pb.RhythmShipRank, raw);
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
        var group_id: i32 = 0;
        var found = false;
        for (ctx.assets.tables.spring_festival_reward.items) |row| {
            if (row.Id != id) continue;
            drop_id = row.DropId;
            group_id = row.ConditionGroup;
            found = true;
            break;
        }
        if (!found) continue;
        // Each authored row gates on its own ConditionGroup; claiming without
        // it would hand out all 20 rewards on a fresh account.
        if (group_id > 0 and ctx.assets.tables.condition_group.getDataById(group_id) != null and
            !condition_eval.evaluateGroup(ctx.conditionCtx(), group_id))
        {
            return .ErrActivityNotOpenTip;
        }
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_sf_task, id, 1);
        if (drop_id > 0) try pending_drops.append(ctx.alloc.arena, drop_id);
    }
    const save = activity_progress.prepareSave(ctx.alloc.arena, ctx.player_id, info) catch return .InternalError;
    _ = activity_reward.grantDropsWithSaves(ctx.reward(), pending_drops.items, &.{save}) catch |err| {
        log.err("failed to commit spring_festival_task: {t}", .{err});
        return .InternalError;
    };
    return .Success;
}

// =====================================================================
// Pinball (ActivityType 94)
// =====================================================================

const grp_pb_task: i32 = 5321;
const grp_pb_role_level: i32 = 5322; // key = role level config id, value = level
const grp_pb_weapon: i32 = 5323; // owned weapon ids
const grp_pb_cow_score: i32 = 5324; // key = PinballLevelConfig.Id, value = best CowLevel score
const grp_pb_star: i32 = 5325; // key = level id, value = star byte (bitmask of StarByte bits)
const grp_pb_tower_time: i32 = 5326; // key = level id, value = best tower clear seconds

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
        const stars = clampI32(simple_activity2.getValue(info, ctx.activity_id, grp_pb_star, row.Id));
        const cow_score = clampI32(simple_activity2.getValue(info, ctx.activity_id, grp_pb_cow_score, row.Id));
        const tower_time = clampI32(simple_activity2.getValue(info, ctx.activity_id, grp_pb_tower_time, row.Id));
        const inner: @TypeOf(@as(pb.PinballLevelData, .{}).data) = if (row.Type == 2)
            .{ .CowLevel = .{ .LevelScore = cow_score } }
        else if (row.Type == 3)
            .{ .TowerLevel = .{ .StarByte = stars, .CostTime = tower_time } }
        else
            .{ .NormalLevel = .{ .StarByte = stars } };
        try data.Levels.append(ctx.allocator, .{
            .data = inner,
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
        var found = false;
        for (ctx.assets.tables.pinball_task.items) |row| {
            if (row.Id != task_id) continue;
            drop_id = row.DropId;
            found = true;
            break;
        }
        if (!found) continue;
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_pb_task, task_id, 1);
        if (drop_id > 0) try pending_drops.append(ctx.alloc.arena, drop_id);
    }
    const save = activity_progress.prepareSave(ctx.alloc.arena, ctx.player_id, info) catch return .InternalError;
    _ = activity_reward.grantDropsWithSaves(ctx.reward(), pending_drops.items, &.{save}) catch |err| {
        log.err("failed to commit pinball_task: {t}", .{err});
        return .InternalError;
    };
    return .Success;
}

/// Record a Cow-level run: the payload carries the score the client got, and
/// PinballCowScore reads it back through grp_pb_cow_score keyed by level id.
/// A better score overwrites a worse one; a worse one never demotes.
pub fn pinballQuit(ctx: simple_activity2.Ctx, payload: ?pb.PinballSettlePayload) !pb.ErrorCode {
    const p = payload orelse return .Success;
    if (p.Score <= 0) return .Success;
    const activity_id = resolveActivityId(ctx.assets, 0, .PinballActivity);
    if (activity_id == 0) return .ErrActivityNotOpenTip;
    // Resolve the level from the instance the player is in; the payload itself
    // names no level, and the quit path leaves the scene right afterwards.
    var level_id: i32 = 0;
    if (ctx.dungeon_comp) |comp| {
        if (comp.info.current_instance_id > 0) {
            for (ctx.assets.tables.pinball_level_config.items) |row| {
                if (row.InstId != comp.info.current_instance_id) continue;
                level_id = row.Id;
                break;
            }
        }
    }
    if (level_id <= 0) return .Success;
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    const prev = clampI32(simple_activity2.getValue(info, activity_id, grp_pb_cow_score, level_id));
    if (p.Score > prev) {
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_pb_cow_score, level_id, p.Score);
        if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .InternalError;
    }
    return .Success;
}

/// Best CowLevel score recorded for one pinball level (group 5324 keyed by
/// level id). 0 when the level was never played.
pub fn pinballCowScore(info: ActivityProgressInfo, activity_id: i32, level_id: i32) i32 {
    return clampI32(simple_activity2.getValue(info, activity_id, grp_pb_cow_score, level_id));
}

/// A pinball role's current level: its authored InitLevelId plus the upgrades
/// accumulated in group 5322 keyed by PinballRoleConfig.Id. The client adds the
/// requested AddLv directly onto GetLevel(), so this is the same arithmetic.
pub fn pinballRoleLevel(info: ActivityProgressInfo, activity_id: i32, role: Assets.DataTables.PinballRoleConfig) i32 {
    const delta = clampI32(simple_activity2.getValue(info, activity_id, grp_pb_role_level, role.Id));
    return role.InitLevelId + delta;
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
        var found = false;
        for (ctx.assets.tables.rover_rogue_reward.items) |row| {
            if (row.Id != id) continue;
            drop_id = row.DropId;
            found = true;
            break;
        }
        if (!found) continue;
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_rv_task, id, 1);
        if (drop_id > 0) try pending_drops.append(ctx.alloc.arena, drop_id);
    }
    const save = activity_progress.prepareSave(ctx.alloc.arena, ctx.player_id, info) catch return .InternalError;
    _ = activity_reward.grantDropsWithSaves(ctx.reward(), pending_drops.items, &.{save}) catch |err| {
        log.err("failed to commit rover_rogue_task: {t}", .{err});
        return .InternalError;
    };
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

/// Whether that RoverRogue talent node was unlocked (group 5341). The unlock
/// path writes exactly this key, so the gate reads the same bit.
pub fn roverRogueTalentUnlocked(assets: *const Assets, info: ActivityProgressInfo, activity_id: i32, talent_id: i32) bool {
    if (activity_id <= 0 or talent_id <= 0) return false;
    _ = assets;
    return simple_activity2.getValue(info, activity_id, grp_rv_talent, talent_id) > 0;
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
