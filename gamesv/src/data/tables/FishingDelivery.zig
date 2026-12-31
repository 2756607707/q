const std = @import("std");
const IntMap = @import("int_map.zig").IntMap;
pub const FishingDelivery_NeedItemsEntry = struct {
    ArrayInt: []const i32 = &.{},
};

Id: i32,
NeedItems: IntMap(i32, FishingDelivery_NeedItemsEntry) = .{},
