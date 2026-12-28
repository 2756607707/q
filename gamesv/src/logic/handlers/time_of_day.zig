const std = @import("std");
const pb = @import("proto").pb;
const mem = @import("../../mem.zig");
const EventQueue = @import("../EventQueue.zig");
const Connection = @import("../../network/Connection.zig");
const Assets = @import("../../data/Assets.zig");
const DailyResetScheduler = @import("../schedulers/DailyResetScheduler.zig");

const log = std.log.scoped(.time_of_day);

fn nowSeconds(io: std.Io) i64 {
    return (std.Io.Clock.real).now(io).toSeconds();
}

fn currentDay(now: i64) u32 {
    const day = DailyResetScheduler.dayIndex(now);
    if (day <= 0) return 0;
    return @intCast(@min(day, @as(i64, std.math.maxInt(u32))));
}

pub fn initHourMinute(assets: *const Assets) struct { hour: i32, minute: i32 } {
    var init_minutes: i32 = 9 * 60;
    if (assets.tables.time_of_day.getDataById(1)) |row| {
        if (row.InitTime >= 0) init_minutes = row.InitTime;
    }
    const bounded = @mod(@max(init_minutes, 0), 24 * 60);
    return .{
        .hour = @divTrunc(bounded, 60),
        .minute = @mod(bounded, 60),
    };
}

pub fn pushTimeData(
    _: EventQueue.Dequeue(.push_data),
    conn: *Connection,
    alloc: mem.Alloc,
    io: std.Io,
    assets: *const Assets,
) !void {
    const realtime_now = std.Io.Clock.real.now(io);
    const now_ms = realtime_now.toMilliseconds();
    const now_sec = realtime_now.toSeconds();
    const time = initHourMinute(assets);

    conn.push(alloc.gpa, io, pb.TimeDayUpdateNotify{
        .Day = currentDay(now_sec),
    }) catch |err| {
        log.err("failed to push time day notify: {t}", .{err});
    };
    conn.push(alloc.gpa, io, pb.TimeSyncNotify{
        .Time = .{
            .Hour = time.hour,
            .Minute = time.minute,
            .TimeMs = now_ms,
        },
        .ShowUi = false,
    }) catch |err| {
        log.err("failed to push time sync notify: {t}", .{err});
    };
    conn.push(alloc.gpa, io, pb.TimeRunLockStateNotify{
        .Locked = false,
        .Hour = -1,
        .Minute = -1,
    }) catch |err| {
        log.err("failed to push time run lock state notify: {t}", .{err});
    };
}

pub fn onDailyResetTimeNotify(
    _: EventQueue.Dequeue(.daily_reset_due),
    conn: *Connection,
    alloc: mem.Alloc,
    io: std.Io,
) !void {
    const now = nowSeconds(io);
    conn.push(alloc.gpa, io, pb.TimeDayUpdateNotify{
        .Day = currentDay(now),
    }) catch |err| {
        log.err("failed to push time day notify after reset: {t}", .{err});
    };
    conn.push(alloc.gpa, io, pb.TimeResetNotify{
        .ResetType = 1,
    }) catch |err| {
        log.err("failed to push time reset notify: {t}", .{err});
    };
}
