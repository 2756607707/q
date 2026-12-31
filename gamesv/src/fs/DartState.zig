const DartState = @This();
const std = @import("std");

pub const default: DartState = .{};
pub const data_path = "dart_state";

finished_levels: []i32 = &.{},
equipped_dart_id: i32 = 0,
