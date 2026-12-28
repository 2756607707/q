const std = @import("std");
pub const FishingGridItemShape_FillStateEntry = struct {
    ArrayInt: []const i32 = &.{},
};

Id: i32,
FillState: []const FishingGridItemShape_FillStateEntry = &.{},
