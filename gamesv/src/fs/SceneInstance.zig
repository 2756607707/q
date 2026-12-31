const SceneInstance = @This();
const std = @import("std");

const Allocator = std.mem.Allocator;

pub const default: SceneInstance = .{};

owner_id: i32 = 0,
buff_handle: i32 = 0,
map_time: MapTime = .{},
players: []Player = &.{},

pub const MapTime = struct {
    hour: i32 = 8,
    minute: i32 = 0,
    owner_clock_time_span: i64 = 0,
    // Whole game days already elapsed while this scene has been open. Only
    // ScheduleTime/quest conditions read it; the wire never carries it.
    elapsed_days: i64 = 0,

    pub fn gameMinutes(time: MapTime, now_ms: i64, rate: i32) i64 {
        const elapsed = if (time.owner_clock_time_span > 0) @max(now_ms - time.owner_clock_time_span, 0) else 0;
        // TimeOfDay.Rate is expressed in ten-thousandths of real time.
        return time.elapsed_days * 1440 + time.hour * 60 + time.minute +
            @divTrunc(elapsed * @as(i64, rate), 60_000 * 10_000);
    }
};

pub const Player = struct {
    id: i32,
    group_type: i32 = 1,
    location: [3]f32,
    rotation: [3]f32,
};

pub fn deinit(inst: SceneInstance, gpa: Allocator) void {
    std.zon.parse.free(gpa, inst);
}
