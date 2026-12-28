const DailyResetScheduler = @This();
const std = @import("std");
const ResetInfo = @import("../../fs/ResetInfo.zig");

// Boundaries are aligned to 04:00 UTC+8 (20:00 UTC): adding 4 hours shifts
// 20:00 UTC onto the epoch day boundary.
pub const reset_offset_seconds: i64 = 4 * 60 * 60;
const seconds_per_day: i64 = 24 * 60 * 60;

pub fn dayIndex(now: i64) i64 {
    return @divFloor(now + reset_offset_seconds, seconds_per_day);
}

pub fn weekIndex(now: i64) i64 {
    // 1970-01-01 was a Thursday; +3 maps Thursday to index 3 of a Monday-based week.
    return @divFloor(dayIndex(now) + 3, 7);
}

pub fn nextDailyAt(now: i64) i64 {
    return (dayIndex(now) + 1) * seconds_per_day - reset_offset_seconds;
}

pub fn nextWeeklyAt(now: i64) i64 {
    const next_monday_day = (weekIndex(now) + 1) * 7 - 3;
    return next_monday_day * seconds_per_day - reset_offset_seconds;
}

pub fn dailyDue(info: ResetInfo, now: i64) bool {
    return info.last_daily_reset == 0 or dayIndex(now) > dayIndex(info.last_daily_reset);
}

pub fn weeklyDue(info: ResetInfo, now: i64) bool {
    return info.last_weekly_reset == 0 or weekIndex(now) > weekIndex(info.last_weekly_reset);
}

pub fn nextWakeDelayMs(info: ResetInfo, now_ms: i64) ?i64 {
    const now = @divFloor(now_ms, 1000);
    if (dailyDue(info, now) or weeklyDue(info, now)) return 0;

    const next = @min(nextDailyAt(now), nextWeeklyAt(now));
    return @max(next - now, 0) * 1000;
}

test "daily and weekly boundaries align to 04:00 UTC+8" {
    // 2026-12-12 20:00:00 UTC == 2026-12-13 04:00 UTC+8
    const boundary: i64 = 1_797_105_600;
    try std.testing.expectEqual(dayIndex(boundary), dayIndex(boundary - 1) + 1);
    try std.testing.expectEqual(boundary, nextDailyAt(boundary - 1));
    try std.testing.expect(nextDailyAt(boundary) > boundary);

    const info: ResetInfo = .{ .last_daily_reset = boundary - 1 };
    try std.testing.expect(dailyDue(info, boundary));

    // 2026-12-13 20:00:00 UTC == 2026-12-14 04:00 UTC+8 (Monday)
    const monday: i64 = boundary + 86400;
    try std.testing.expectEqual(weekIndex(monday), weekIndex(monday - 1) + 1);
    try std.testing.expectEqual(monday, nextWeeklyAt(monday - 1));
    const week_info: ResetInfo = .{ .last_weekly_reset = monday - 1 };
    try std.testing.expect(weeklyDue(week_info, monday));
}
