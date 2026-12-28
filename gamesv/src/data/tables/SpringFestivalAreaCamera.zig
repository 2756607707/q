const std = @import("std");
pub const SpringFestivalAreaCamera_CameraLocation = struct {
    X: f64 = 0,
    Y: f64 = 0,
    Z: f64 = 0,
};
pub const SpringFestivalAreaCamera_CameraRotator = struct {
    X: f64 = 0,
    Y: f64 = 0,
    Z: f64 = 0,
};

Id: i32,
CameraName: []const u8 = "",
CameraLocation: SpringFestivalAreaCamera_CameraLocation = .{},
CameraRotator: SpringFestivalAreaCamera_CameraRotator = .{},
CameraFov: i32 = 0,
