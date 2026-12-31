const std = @import("std");

var active_capture: ?*usize = null;

/// Test-only hook: expected fault-injection error logs are counted instead of
/// reaching the test runner's global error counter. Production never enables it.
pub fn beginCapture(counter: *usize) void {
    counter.* = 0;
    active_capture = counter;
}

pub fn endCapture() void {
    active_capture = null;
}

pub fn err(comptime scope: @TypeOf(.enum_literal), comptime format: []const u8, args: anytype) void {
    if (active_capture) |counter| {
        counter.* +|= 1;
        return;
    }
    std.log.scoped(scope).err(format, args);
}
