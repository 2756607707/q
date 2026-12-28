const WeatherInfo = @This();
const std = @import("std");

pub const data_path = "weather";

current_weather_id: i32 = 0,
unlocked_switch_ids: []const i32 = &.{},

pub const default: WeatherInfo = .{};

pub fn deinit(info: WeatherInfo, gpa: std.mem.Allocator) void {
    std.zon.parse.free(gpa, info);
}
