const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const Assets = @import("../../data/Assets.zig");
const mem = @import("../../mem.zig");
const Connection = @import("../../network/Connection.zig");
const PlayerEchoComponent = @import("../component/player/PlayerEchoComponent.zig");
const PlayerBasicComponent = @import("../component/player/PlayerBasicComponent.zig");
const PlayerInventoryComponent = @import("../component/player/PlayerInventoryComponent.zig");
const EchoInfo = @import("../../fs/EchoInfo.zig");
const file_util = @import("../../fs/file_util.zig");
const reward = @import("reward.zig");
const achievement = @import("achievement.zig");
const achievement_families = @import("achievement_families.zig");
const DailyResetScheduler = @import("../schedulers/DailyResetScheduler.zig");

const FileSystem = common.FileSystem;
const log = std.log.scoped(.echo_growth);

pub const AbsorbOutcome = struct {
    monster_id: i32,
    quality: i32,
    unlocked_conditions: usize,
    calabash_exp_gain: i32,
    player_exp_gain: i32,
    level_before: i32,
    level_after: i32,
    exp_after: i32,
    changed: bool,
};

pub const ExpResult = struct {
    level_before: i32,
    exp_before: i32,
    level_after: i32,
    exp_after: i32,
    level_changed: bool,
};

pub fn maxLevel(assets: *const Assets) i32 {
    var max: i32 = 0;
    for (assets.tables.calabash_level.items) |row| {
        if (row.Level > max) max = row.Level;
    }
    return max;
}

fn calabashLevelRow(assets: *const Assets, level: i32) ?Assets.DataTables.CalabashLevel {
    if (assets.tables.calabash_level.getDataById(level)) |row| return row;
    if (level != 0) {
        if (assets.tables.calabash_level.getDataById(0)) |row| return row;
    }
    return null;
}

pub fn calabashExpItemId(assets: *const Assets) i32 {
    const configured = assets.tables.common_params.CalabashExpItemId;
    return if (configured > 0) configured else 10;
}

pub fn levelUpConditionMet(assets: *const Assets, world_level: i32, condition_group_id: i32) bool {
    if (condition_group_id == 0) return true;
    // Condition tables are optional on some builds; missing data must not
    // hard-lock data bank progression.
    if (assets.tables.condition_group.items.len == 0 or assets.tables.condition.items.len == 0) return true;
    const group = assets.tables.condition_group.getDataById(condition_group_id) orelse {
        log.warn("calabash level-up condition group {d} missing", .{condition_group_id});
        return false;
    };
    if (group.GroupId.len == 0) return true;

    var met_count: usize = 0;
    for (group.GroupId) |condition_id| {
        if (evalCondition(assets, world_level, condition_id)) met_count += 1;
    }
    return switch (group.Relation) {
        1 => met_count > 0,
        else => met_count == group.GroupId.len,
    };
}

fn evalCondition(assets: *const Assets, world_level: i32, condition_id: i32) bool {
    const cond = assets.tables.condition.getDataById(condition_id) orelse return false;
    if (std.mem.eql(u8, cond.Type, "CheckCurWorldLevel")) {
        const need_level = conditionLevelLimit(cond) orelse return false;
        return world_level >= need_level;
    }
    log.warn("unsupported calabash condition type '{s}' ({d})", .{ cond.Type, cond.Id });
    return false;
}

fn conditionLevelLimit(cond: Assets.DataTables.Condition) ?i32 {
    switch (cond.LimitParams) {
        .object => |obj| {
            const value = obj.get("Level") orelse return null;
            return switch (value) {
                .string => |text| std.fmt.parseInt(i32, text, 10) catch null,
                .integer => |int| std.math.cast(i32, int),
                .float => |float| blk: {
                    if (!std.math.isFinite(float)) break :blk null;
                    if (float < @as(f64, @floatFromInt(std.math.minInt(i32))) or float > @as(f64, @floatFromInt(std.math.maxInt(i32)))) break :blk null;
                    break :blk @as(i32, @intFromFloat(float));
                },
                .number_string => |text| std.fmt.parseInt(i32, text, 10) catch null,
                else => null,
            };
        },
        else => return null,
    }
}

pub fn addCalabashExp(
    assets: *const Assets,
    calabash: *EchoInfo.CalabashInfo,
    world_level: i32,
    amount: i32,
) ExpResult {
    const level_before = calabash.level;
    const exp_before = calabash.exp;
    if (calabash.level < 0) calabash.level = 0;
    if (calabash.exp < 0) calabash.exp = 0;
    if (amount > 0) calabash.exp = calabash.exp +| amount;

    const max_level = maxLevel(assets);
    while (calabash.level < max_level) {
        const row = calabashLevelRow(assets, calabash.level) orelse break;
        const need = row.LevelUpExp;
        if (need <= 0 or calabash.exp < need) break;
        if (!levelUpConditionMet(assets, world_level, row.LevelUpCondition)) {
            if (calabash.exp > need) calabash.exp = need;
            break;
        }
        calabash.exp -= need;
        calabash.level += 1;
    }
    if (calabash.level >= max_level) {
        if (calabashLevelRow(assets, calabash.level)) |row| {
            if (row.LevelUpExp > 0 and calabash.exp > row.LevelUpExp) calabash.exp = row.LevelUpExp;
        }
    }

    return .{
        .level_before = level_before,
        .exp_before = exp_before,
        .level_after = calabash.level,
        .exp_after = calabash.exp,
        .level_changed = calabash.level != level_before,
    };
}

pub fn ensureMigrated(
    gpa: std.mem.Allocator,
    fs: *FileSystem,
    assets: *const Assets,
    echo_comp: *PlayerEchoComponent,
) !void {
    const info = echo_comp.calabash_info;
    var pending = info;
    var changed = false;
    var clear_rewarded = false;
    var clear_unlocks = false;

    const max_level = maxLevel(assets);
    if (pending.level < 0) {
        pending.level = 0;
        changed = true;
    }
    if (max_level > 0 and pending.level > max_level) {
        pending.level = max_level;
        changed = true;
    }
    if (pending.exp < 0) {
        pending.exp = 0;
        changed = true;
    }
    if (calabashLevelRow(assets, pending.level) == null) {
        pending.level = 0;
        pending.exp = 0;
        changed = true;
    }

    if (pending.level == 0) {
        if (pending.exp != 0) {
            pending.exp = 0;
            changed = true;
        }
        // Old placeholder files lacked level and pre-marked 1..30 as rewarded;
        // a real level-0 player can never have claimed any level.
        if (pending.rewarded_levels.len != 0) {
            pending.rewarded_levels = &.{};
            clear_rewarded = true;
            changed = true;
        }
        if (pending.develop_unlocks.len != 0) {
            pending.develop_unlocks = &.{};
            clear_unlocks = true;
            changed = true;
        }
    } else if (calabashLevelRow(assets, pending.level)) |row| {
        if (row.LevelUpExp > 0 and pending.exp > row.LevelUpExp) {
            pending.exp = row.LevelUpExp;
            changed = true;
        }
    }

    if (!changed) return;
    try PlayerEchoComponent.saveCalabash(gpa, fs, echo_comp.player_id, pending);
    if (clear_rewarded and echo_comp.calabash_info.rewarded_levels.len != 0) {
        gpa.free(echo_comp.calabash_info.rewarded_levels);
    }
    if (clear_unlocks and echo_comp.calabash_info.develop_unlocks.len != 0) {
        gpa.free(echo_comp.calabash_info.develop_unlocks);
    }
    echo_comp.calabash_info = pending;
}

pub fn buildMsgNotify(
    alloc: mem.Alloc,
    assets: *const Assets,
    echo_comp: *const PlayerEchoComponent,
) !pb.CalabashMsgNotify {
    const info = echo_comp.calabash_info;
    const level = @max(info.level, 0);
    const row = calabashLevelRow(assets, level);

    var unlocked_levels: std.ArrayList(i32) = .empty;
    var unlocked_level: i32 = 1;
    while (unlocked_level <= level) : (unlocked_level += 1) {
        try unlocked_levels.append(alloc.arena, unlocked_level);
    }

    var develop_infos: std.ArrayList(pb.CalabashDevelopInfo) = .empty;
    for (assets.tables.calabash_develop_reward.items) |reward_row| {
        var states: std.ArrayList(pb.CalabashDevelopConditionState) = .empty;
        for (reward_row.DevelopCondition) |condition_id| {
            if (!containsUnlock(info.develop_unlocks, reward_row.MonsterId, condition_id)) continue;
            try states.append(alloc.arena, .{
                .ConditionId = condition_id,
                .Rewarded = true,
            });
        }
        if (states.items.len == 0) continue;
        try develop_infos.append(alloc.arena, .{
            .MonsterId = reward_row.MonsterId,
            .UnlockConditions = states,
        });
    }

    var catch_gain: std.ArrayList(pb.MapEntry(i32, i32)) = .empty;
    for (assets.tables.calabash_level.items) |level_row| {
        try catch_gain.append(alloc.arena, .{
            .key = level_row.Level,
            .value = level_row.TempCatchGain,
        });
    }

    return .{
        .CalabashMsg = .{
            .Level = level,
            .Exp = @max(info.exp, 0),
            .UnlockedLevels = unlocked_levels,
            .UnlockedDevelopRewards = develop_infos,
            .IdentifyGuaranteeCount = info.identify_guarantee_count,
            .LowCostGuaranteeCount = info.low_cost_guarantee_count,
        },
        .CalabashCfg = .{
            .LevelUpExp = if (row) |r| r.LevelUpExp else 0,
            .LevelUpCondition = if (row) |r| r.LevelUpCondition else 0,
            .CatchGain = catch_gain,
        },
    };
}

pub fn pushState(
    conn: *Connection,
    alloc: mem.Alloc,
    io: std.Io,
    assets: *const Assets,
    echo_comp: *const PlayerEchoComponent,
) !void {
    const notify = try buildMsgNotify(alloc, assets, echo_comp);
    try conn.push(alloc.gpa, io, notify);
}

fn qualityBit(quality: i32) u8 {
    return @as(u8, 1) << @intCast(quality - 2);
}

pub fn availableQualityMask(assets: *const Assets, monster_id: i32) u8 {
    var mask: u8 = 0;
    for (assets.tables.phantom_item.items) |item| {
        if (item.MonsterId != monster_id or item.PhantomType != 1) continue;
        if (!item.ShowInBag or !item.Destructible) continue;
        if (item.QualityId < 2 or item.QualityId > 5) continue;
        mask |= qualityBit(item.QualityId);
    }
    return mask;
}

pub fn findPhantomItemForQuality(assets: *const Assets, monster_id: i32, quality: i32) ?Assets.DataTables.PhantomItem {
    var fallback: ?Assets.DataTables.PhantomItem = null;
    for (assets.tables.phantom_item.items) |item| {
        if (item.MonsterId != monster_id or item.PhantomType != 1) continue;
        if (item.QualityId != quality) continue;
        if (item.ShowInBag and item.Destructible) return item;
        if (fallback == null) fallback = item;
    }
    return fallback;
}

pub fn rollQualityForMonster(assets: *const Assets, level: i32, monster_id: i32, rng: std.Random) i32 {
    const row = calabashLevelRow(assets, level);
    const mask = availableQualityMask(assets, monster_id);
    var weights = [_]u32{ 0, 0, 0, 0 };
    var total: u32 = 0;
    for (2..6) |quality_index| {
        const quality: i32 = @intCast(quality_index);
        if (mask != 0 and (mask & qualityBit(quality)) == 0) continue;
        var weight: i32 = 0;
        if (row) |r| {
            if (r.QualityDropWeight.map.get(quality)) |value| weight = value;
        }
        if (weight < 0) weight = 0;
        weights[quality_index - 2] = @intCast(weight);
        total += weights[quality_index - 2];
    }
    if (total == 0) {
        if (mask != 0) {
            for (2..6) |quality_index| {
                const quality: i32 = @intCast(quality_index);
                if ((mask & qualityBit(quality)) != 0) return quality;
            }
        }
        return 2;
    }
    var roll = rng.uintLessThan(u32, total);
    for (2..6) |quality_index| {
        const weight = weights[quality_index - 2];
        if (roll < weight) return @intCast(quality_index);
        roll -= weight;
    }
    return 2;
}

pub const CaptureDropOutcome = struct {
    drop: bool,
    state_changed: bool,
};

pub fn monsterCaptureCost(assets: *const Assets, monster_id: i32) i32 {
    var max_cost: i32 = 0;
    for (assets.tables.phantom_item.items) |item| {
        if (item.MonsterId != monster_id or item.PhantomType != 1) continue;
        const rarity = assets.tables.phantom_rarity.getDataById(item.Rarity) orelse continue;
        if (rarity.Cost > max_cost) max_cost = rarity.Cost;
    }
    return max_cost;
}

fn capturePityThreshold(cost: i32) i32 {
    if (cost >= 4) return 2;
    if (cost == 3) return 4;
    return 8;
}

fn resetCapturePity(info: *EchoInfo.CalabashInfo, cost: i32) void {
    if (cost >= 4) {
        info.pity_4c = 0;
    } else if (cost == 3) {
        info.pity_3c = 0;
    } else {
        info.pity_1c = 0;
    }
}

fn bumpCapturePity(info: *EchoInfo.CalabashInfo, cost: i32) i32 {
    if (cost >= 4) {
        info.pity_4c += 1;
        return info.pity_4c;
    } else if (cost == 3) {
        info.pity_3c += 1;
        return info.pity_3c;
    } else {
        info.pity_1c += 1;
        return info.pity_1c;
    }
}

pub fn captureHasPhantom(assets: *const Assets, monster_id: i32) bool {
    for (assets.tables.phantom_item.items) |item| {
        if (item.MonsterId == monster_id and item.PhantomType == 1) return true;
    }
    return false;
}

pub fn rollCaptureDrop(
    gpa: std.mem.Allocator,
    assets: *const Assets,
    fs: *FileSystem,
    io: std.Io,
    echo_comp: *PlayerEchoComponent,
    monster_id: i32,
    now_sec: i64,
    guaranteed: bool,
) !CaptureDropOutcome {
    const cost = monsterCaptureCost(assets, monster_id);
    if (guaranteed) {
        // Bosses always drop; their guaranteed slot is not a weekly pity use.
        return .{ .drop = true, .state_changed = false };
    }
    if (cost <= 0) return .{ .drop = true, .state_changed = false };

    var pending = echo_comp.calabash_info;
    var changed = false;

    const week = DailyResetScheduler.weekIndex(now_sec);
    if (pending.capture_week_index != week) {
        pending.capture_week_index = week;
        if (calabashLevelRow(assets, pending.level)) |row| {
            pending.identify_guarantee_count = @max(row.IntensifyCaptureGuarantee, 0);
            pending.low_cost_guarantee_count = @max(row.LowCostIntensifyCaptureGuarantee, 0);
        } else {
            pending.identify_guarantee_count = 0;
            pending.low_cost_guarantee_count = 0;
        }
        changed = true;
    }

    var drop = false;
    if (cost >= 4) {
        if (pending.identify_guarantee_count > 0) {
            pending.identify_guarantee_count -= 1;
            resetCapturePity(&pending, cost);
            drop = true;
            changed = true;
        }
    } else {
        if (pending.low_cost_guarantee_count > 0) {
            pending.low_cost_guarantee_count -= 1;
            resetCapturePity(&pending, cost);
            drop = true;
            changed = true;
        }
    }

    if (!drop) {
        var seed_bytes: [8]u8 = undefined;
        std.Io.random(io, &seed_bytes);
        var prng = std.Random.DefaultPrng.init(std.mem.readInt(u64, &seed_bytes, .little));
        const rng = prng.random();
        if (rng.uintLessThan(u8, 100) < 20) {
            resetCapturePity(&pending, cost);
            drop = true;
        } else {
            const count = bumpCapturePity(&pending, cost);
            if (count >= capturePityThreshold(cost)) {
                resetCapturePity(&pending, cost);
                drop = true;
            }
        }
        changed = true;
    }

    if (changed) {
        PlayerEchoComponent.saveCalabash(gpa, fs, echo_comp.player_id, pending) catch |err| {
            log.err("failed to save capture pity state for player {d}: {t}", .{ echo_comp.player_id, err });
            return .{ .drop = true, .state_changed = false };
        };
        echo_comp.calabash_info = pending;
    }
    return .{ .drop = drop, .state_changed = changed };
}

pub fn absorbMonster(
    alloc: mem.Alloc,
    fs: *FileSystem,
    conn: *Connection,
    io: std.Io,
    assets: *const Assets,
    echo_comp: *PlayerEchoComponent,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    monster_id: i32,
    quality_override: ?i32,
    low_cost: bool,
) !AbsorbOutcome {
    const gpa = alloc.gpa;
    if (monster_id == 0) return error.InvalidMonster;

    var calabash = echo_comp.calabash_info;
    const level_before = calabash.level;
    if (calabash.level < 0) calabash.level = 0;
    if (calabash.exp < 0) calabash.exp = 0;

    var seed_bytes: [8]u8 = undefined;
    std.Io.random(io, &seed_bytes);
    var prng = std.Random.DefaultPrng.init(std.mem.readInt(u64, &seed_bytes, .little));
    const rng = prng.random();
    const quality = if (quality_override) |override_quality|
        override_quality
    else
        rollQualityForMonster(assets, calabash.level, monster_id, rng);

    var calabash_exp_gain: i32 = 0;
    var player_exp_gain: i32 = 0;
    if (calabashLevelRow(assets, calabash.level)) |row| {
        calabash_exp_gain = if (low_cost and row.LowCostTempCatchGain > 0)
            row.LowCostTempCatchGain
        else
            row.TempCatchGain;
    }
    if (calabash_exp_gain < 0) calabash_exp_gain = 0;

    var new_unlocks: std.ArrayList(EchoInfo.DevelopUnlock) = .empty;
    defer new_unlocks.deinit(gpa);
    var added_unlocks: usize = 0;
    const exp_item_id = calabashExpItemId(assets);
    if (assets.tables.calabash_develop_reward.getDataById(monster_id)) |reward_row| {
        for (reward_row.DevelopCondition) |condition_id| {
            const cond_row = assets.tables.calabash_develop_condition.getDataById(condition_id) orelse continue;
            if (cond_row.Condition != 4) continue;
            if (!containsInt(cond_row.ConditionParam, quality)) continue;
            if (containsUnlock(calabash.develop_unlocks, monster_id, condition_id)) continue;
            if (containsUnlock(new_unlocks.items, monster_id, condition_id)) continue;
            try new_unlocks.append(gpa, .{
                .monster_id = monster_id,
                .condition_id = condition_id,
            });
            added_unlocks += 1;

            var iterator = cond_row.RewardExp.map.iterator();
            while (iterator.next()) |entry| {
                const key = entry.key_ptr.*;
                const value = entry.value_ptr.*;
                if (value <= 0) continue;
                if (exp_item_id != 0 and key == exp_item_id) {
                    calabash_exp_gain = calabash_exp_gain +| value;
                } else if (key == 1) {
                    player_exp_gain = player_exp_gain +| value;
                } else {
                    log.warn("calabash develop condition {d} has unsupported reward item {d}", .{ condition_id, key });
                }
            }
        }
    }

    var pending = calabash;
    var owned_unlocks: ?[]EchoInfo.DevelopUnlock = null;
    if (added_unlocks > 0) {
        const owned = try new_unlocks.toOwnedSlice(gpa);
        owned_unlocks = owned;
        pending.develop_unlocks = owned;
    } else {
        pending.develop_unlocks = calabash.develop_unlocks;
    }

    const exp_result = addCalabashExp(assets, &pending, basic_comp.info.attributes.cur_world_level, calabash_exp_gain);
    const changed = added_unlocks > 0 or
        calabash_exp_gain > 0 or
        exp_result.level_changed or
        pending.exp != calabash.exp;
    if (!changed) {
        if (owned_unlocks) |owned| gpa.free(owned);
        return .{
            .monster_id = monster_id,
            .quality = quality,
            .unlocked_conditions = 0,
            .calabash_exp_gain = 0,
            .player_exp_gain = 0,
            .level_before = level_before,
            .level_after = pending.level,
            .exp_after = pending.exp,
            .changed = false,
        };
    }

    if (player_exp_gain > 0) {
        const calabash_save: FileSystem.Save = .{
            .path = try std.fmt.allocPrint(alloc.arena, "player/{d}/{s}", .{ echo_comp.player_id, EchoInfo.calabash_data_path }),
            .content = try file_util.serializeZon(alloc.arena, pending),
        };
        const items = [_]reward.Item{.{ .id = 1, .count = player_exp_gain }};
        reward.grantItems(fs, conn, io, alloc, assets, inventory_comp, basic_comp, 0, &items, calabash_save) catch |err| {
            if (owned_unlocks) |owned| gpa.free(owned);
            return err;
        };
    } else {
        PlayerEchoComponent.saveCalabash(gpa, fs, echo_comp.player_id, pending) catch |err| {
            if (owned_unlocks) |owned| gpa.free(owned);
            return err;
        };
    }
    if (owned_unlocks) |owned| {
        if (echo_comp.calabash_info.develop_unlocks.len != 0) {
            gpa.free(echo_comp.calabash_info.develop_unlocks);
        }
        echo_comp.calabash_info = pending;
        _ = owned;
    } else {
        echo_comp.calabash_info = pending;
    }

    if (pending.level != level_before) {
        achievement.setAbsoluteSilent(
            gpa,
            fs,
            assets,
            echo_comp.player_id,
            &achievement_families.calabash_level_achievements,
            pending.level,
        );
    }

    pushState(conn, alloc, io, assets, echo_comp) catch |err| {
        log.err("failed to push calabash state for player {d}: {t}", .{ echo_comp.player_id, err });
    };

    return .{
        .monster_id = monster_id,
        .quality = quality,
        .unlocked_conditions = added_unlocks,
        .calabash_exp_gain = calabash_exp_gain,
        .player_exp_gain = player_exp_gain,
        .level_before = level_before,
        .level_after = pending.level,
        .exp_after = pending.exp,
        .changed = true,
    };
}

fn containsInt(values: []const i32, needle: i32) bool {
    for (values) |value| {
        if (value == needle) return true;
    }
    return false;
}

fn containsUnlock(values: []const EchoInfo.DevelopUnlock, monster_id: i32, condition_id: i32) bool {
    for (values) |entry| {
        if (entry.monster_id == monster_id and entry.condition_id == condition_id) return true;
    }
    return false;
}
