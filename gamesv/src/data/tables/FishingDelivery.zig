const std = @import("std");
const IntMap = @import("int_map.zig").IntMap;

pub const FishingDeliveryNeedItems_NeedItemsValue = struct {
    ArrayInt: []const i32 = &.{},
};

Id: i32,
NeedItems: IntMap(i32, FishingDeliveryNeedItems_NeedItemsValue) = .{},
