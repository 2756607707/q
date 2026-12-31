const std = @import("std");

pub const day_seconds: i64 = 24 * 60 * 60;
pub const hour_seconds: i64 = 60 * 60;
pub const period_28d_seconds: i64 = 28 * day_seconds;

/// 逆境深塔 S43 anchor: 2026-12-07 04:00 UTC+8.
pub const TOWER_S43_EPOCH: i64 = 1796587200;
/// 冥歌海墟 S25 anchor: 2026-12-21 04:00 UTC+8, staggered 14 days.
pub const SLASH_S25_EPOCH: i64 = 1797796800;
/// 4.0 NewTower cycle window: 2026-12-29 04:00 ~ 2027-02-02 03:59 UTC+8.
pub const NEW_TOWER_40_START: i64 = 1798488000;
pub const NEW_TOWER_40_END: i64 = 1801511940;

pub const Window = struct {
    begin: i64,
    end: i64,
};

pub const SeasonWindow = struct {
    season_id: i32,
    begin: i64,
    end: i64,
};

pub const bp_start_maintenance_delta: i64 = 7 * hour_seconds + 60;

const bp_starts = [_]struct { id: i32, begin: i64 }{
    .{ .id = 1, .begin = 1716429600 },
    .{ .id = 2, .begin = 1719543600 },
    .{ .id = 3, .begin = 1723690800 },
    .{ .id = 4, .begin = 1727578800 },
    .{ .id = 5, .begin = 1731553200 },
    .{ .id = 6, .begin = 1735786800 },
    .{ .id = 10, .begin = 1749697200 },
    .{ .id = 12, .begin = 1756350000 },
    .{ .id = 14, .begin = 1763521200 },
    .{ .id = 15, .begin = 1766631600 },
    .{ .id = 16, .begin = 1770260400 },
    .{ .id = 17, .begin = 1773889200 },
    .{ .id = 20, .begin = 1783652400 },
    .{ .id = 23, .begin = 1794452400 },
    .{ .id = 24, .begin = 1797908400 },
};

pub fn battlePassWindow(bp_id: i32) ?Window {
    for (bp_starts) |row| {
        if (row.id != bp_id) continue;
        if (bp_id == 24) return .{ .begin = row.begin, .end = 1801511940 };
        // HD-12 only fixes the 4.0 end timestamp explicitly; earlier periods
        // use the standard 42-day maintenance-boundary approximation.
        return .{
            .begin = row.begin,
            .end = row.begin + 42 * day_seconds - bp_start_maintenance_delta,
        };
    }
    return null;
}

pub fn battlePassIdForTime(now: i64) ?i32 {
    var active: ?i32 = null;
    for (bp_starts) |row| {
        if (now < row.begin) break;
        active = row.id;
    }
    return active;
}

pub fn towerWindow(now: i64) SeasonWindow {
    const offset = @divFloor(now - TOWER_S43_EPOCH, period_28d_seconds);
    const start = TOWER_S43_EPOCH + offset * period_28d_seconds;
    const season_i64 = 43 + offset;
    const season: i32 = std.math.cast(i32, season_i64) orelse
        (if (season_i64 < 1) 1 else std.math.maxInt(i32));
    return .{
        .season_id = season,
        .begin = start,
        .end = start + period_28d_seconds - 60,
    };
}

pub fn slashWindow(now: i64) SeasonWindow {
    const offset = @divFloor(now - SLASH_S25_EPOCH, period_28d_seconds);
    const start = SLASH_S25_EPOCH + offset * period_28d_seconds;
    const season_i64 = 25 + offset;
    const season: i32 = std.math.cast(i32, season_i64) orelse
        (if (season_i64 < 1) 1 else std.math.maxInt(i32));
    return .{
        .season_id = season,
        .begin = start,
        .end = start + period_28d_seconds - 60,
    };
}

pub fn newTower40Window() Window {
    return .{ .begin = NEW_TOWER_40_START, .end = NEW_TOWER_40_END };
}

/// HD-14 wave score formula. `round_number` is 1-based (1/2/3); other values
/// use the third-round multiplier.
pub fn newTowerWaveScore(
    damage_dealt: i64,
    boss_max_hp: i64,
    damage_rate: i64,
    kill_score: i64,
    round_number: i32,
) i64 {
    if (damage_dealt <= 0 or boss_max_hp <= 0 or damage_rate <= 0) {
        const base_i128 = @as(i128, if (kill_score > 0) kill_score else 0);
        return applyRoundMult(base_i128, round_number);
    }
    const numerator = @as(i128, damage_dealt) * @as(i128, damage_rate) * 10;
    const ratio_part = @divFloor(numerator, @as(i128, boss_max_hp));
    const base = ratio_part + @as(i128, if (kill_score > 0) kill_score else 0);
    return applyRoundMult(base, round_number);
}

fn applyRoundMult(base: i128, round_number: i32) i64 {
    const mult_num: i128 = switch (round_number) {
        1 => 100,
        2 => 115,
        else => 125,
    };
    const value = @divFloor(base * mult_num, 100);
    if (value <= 0) return 0;
    if (value > std.math.maxInt(i64)) return std.math.maxInt(i64);
    return @intCast(value);
}
