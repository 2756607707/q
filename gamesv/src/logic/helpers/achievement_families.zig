// Progress hooks for achievement families whose target values are taken
// verbatim from the official Chinese achievement descriptions (absorbed
// echoes by star, data-bank level, tuned echoes, owned roles, meat/mineral
// pickups). The targets themselves live in achievement_conditions.zig.
const std = @import("std");
const conds = @import("achievement_conditions.zig");

pub const ItemPair = struct {
    item_id: i32,
    achievement_id: i32,
};

/// "获得50份鱼肉" — keyed by item id (42400120 鱼肉 / 42400010 禽肉 / 42400030 兽肉).
pub const item_pairs = [_]ItemPair{
    .{ .item_id = 42400120, .achievement_id = 100402 },
    .{ .item_id = 42400120, .achievement_id = 100403 },
    .{ .item_id = 42400120, .achievement_id = 100411 },
    .{ .item_id = 42400010, .achievement_id = 100404 },
    .{ .item_id = 42400010, .achievement_id = 100405 },
    .{ .item_id = 42400010, .achievement_id = 100412 },
    .{ .item_id = 42400030, .achievement_id = 100406 },
    .{ .item_id = 42400030, .achievement_id = 100407 },
    .{ .item_id = 42400030, .achievement_id = 100413 },
    .{ .item_id = 42601410, .achievement_id = 100408 },
    .{ .item_id = 42601410, .achievement_id = 100409 },
    .{ .item_id = 42601410, .achievement_id = 100414 },
};

pub fn itemAchievements(item_id: i32) []const ItemPair {
    var lo: usize = 0;
    var hi: usize = item_pairs.len;
    while (lo < hi) {
        const mid = lo + (hi - lo) / 2;
        if (item_pairs[mid].item_id < item_id) lo = mid + 1 else hi = mid;
    }
    var end = lo;
    while (end < item_pairs.len and item_pairs[end].item_id == item_id) end += 1;
    return item_pairs[lo..end];
}

pub fn absorbStarIds(quality: i32) []const i32 {
    return switch (quality) {
        3 => &absorb_star3_achievements,
        4 => &absorb_star4_achievements,
        5 => &absorb_star5_achievements,
        else => &.{},
    };
}

/// "调谐声骸N次" — one polish/refine operation increments all three tiers.
pub const tune_achievements = [_]i32{ 400210, 400211, 400212 };

/// "数据坞等级升至N级" — absolute data-bank level.
pub const calabash_level_achievements = [_]i32{ 400102, 400113, 400114 };

/// "累计获得N位共鸣者/角色" — absolute owned role count.
pub const role_count_achievements = [_]i32{ 400105, 400106, 400107 };

/// "累计吸收N个声骸" — every captured echo.
pub const absorb_total_achievements = [_]i32{ 400207, 400208, 400209 };

/// "吸收N个三星声骸" (400201) / "吸收一个四星声骸" (400202) / five-star tiers.
pub const absorb_star3_achievements = [_]i32{400201};
pub const absorb_star4_achievements = [_]i32{400202};
pub const absorb_star5_achievements = [_]i32{ 400203, 400204, 400213, 400214 };

/// "累计完成N次日常任务" — one daily-activity task claim.
pub const daily_quest_achievements = [_]i32{ 400108, 400109, 400110 };

/// "累计获得N位共鸣者/角色" absolute count helper applies to all role grants;
/// the achievement family is complete once owned roles reach 3/6/10.
pub fn roleCountIds() []const i32 {
    return &role_count_achievements;
}
