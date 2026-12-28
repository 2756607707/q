const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const Assets = @import("../../data/Assets.zig");
const file_util = @import("../../fs/file_util.zig");
const comp_util = @import("../component/comp_util.zig");
const MonthCardState = @import("../../fs/MonthCardState.zig");
const DailyResetScheduler = @import("../schedulers/DailyResetScheduler.zig");

const FileSystem = common.FileSystem;

const day_seconds: i64 = 24 * 60 * 60;

pub fn loadState(fs: *FileSystem, allocator: std.mem.Allocator, player_id: i32) !MonthCardState {
    return try file_util.loadZon(
        MonthCardState,
        allocator,
        allocator,
        fs,
        "player/{d}/{s}",
        .{ player_id, MonthCardState.data_path },
    ) orelse .{};
}

pub fn saveState(fs: *FileSystem, allocator: std.mem.Allocator, player_id: i32, state: MonthCardState) !void {
    const path = try std.fmt.allocPrint(allocator, "player/{d}/{s}", .{ player_id, MonthCardState.data_path });
    try comp_util.saveStruct(fs, state, path, allocator);
}

pub fn remainingDays(state: MonthCardState, now: i64) i32 {
    if (state.end_ts <= now) return -1;
    const remaining = state.end_ts - now;
    const days = @divFloor(remaining + day_seconds - 1, day_seconds);
    return @intCast(@max(days, 0));
}

pub fn activeDays(state: MonthCardState, now: i64) i32 {
    const days = remainingDays(state, now);
    return if (days < 0) 0 else days;
}

pub fn dailyReward(assets: *const Assets) struct { item_id: i32, count: i32 } {
    const params = assets.tables.common_params;
    const item_id = if (params.MonthCardDailyItemId > 0) params.MonthCardDailyItemId else 3;
    const count = if (params.MonthCardDailyItemCount > 0) params.MonthCardDailyItemCount else 90;
    return .{ .item_id = item_id, .count = count };
}

pub fn purchaseConfig(assets: *const Assets) ?Assets.DataTables.MonthCardContent {
    return assets.tables.month_card_content.getDataById(1);
}

pub fn addDays(assets: *const Assets, state: MonthCardState, now: i64) MonthCardState {
    var days: i32 = 30;
    if (assets.tables.month_card_content.getDataById(1)) |cfg| {
        if (cfg.Days > 0) days = cfg.Days;
    }
    var end_ts = if (state.end_ts > now) state.end_ts else now;
    end_ts += @as(i64, @intCast(days)) * day_seconds;
    const max_days = assets.tables.common_params.MonthCardMaxDays;
    if (max_days > 0) {
        const max_end = now + @as(i64, @intCast(max_days)) * day_seconds;
        if (end_ts > max_end) end_ts = max_end;
    }
    var next = state;
    next.end_ts = end_ts;
    next.bought_count = state.bought_count + 1;
    return next;
}

pub fn dailyClaimDue(state: MonthCardState, now: i64) bool {
    return state.end_ts > now and state.last_daily_day != DailyResetScheduler.dayIndex(now);
}

pub fn buildDailyNotify(item_id: i32, count: i32, days: i32) pb.MonthCardDailyRewardNotify {
    return .{
        .ItemId = item_id,
        .Count = count,
        .Days = days,
    };
}

pub fn buildBuyNotify(days: i32, item_id: i32, count: i32) pb.MonthCardBuyNotify {
    return .{
        .ItemId = item_id,
        .Days = days,
        .Count = count,
    };
}

pub fn isMonthCardPayGift(assets: *const Assets, goods_id: i32) bool {
    if (goods_id <= 0) return false;
    const params = assets.tables.common_params;
    for (assets.tables.pay_gift.items) |row| {
        if (row.Id != goods_id) continue;
        if (params.MonthCardPayItemId > 0 and goods_id == params.MonthCardPayItemId) return true;
        if (params.MonthCardItemId > 0 and row.ItemId == params.MonthCardItemId) return true;
    }
    return false;
}
