const MonthCardState = @This();
const std = @import("std");

pub const default: MonthCardState = .{};
pub const data_path = "month_card_info";

end_ts: i64 = 0,
last_daily_day: i64 = -1,
bought_count: i32 = 0,
