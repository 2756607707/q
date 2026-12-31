const IntMap = @import("int_map.zig").IntMap;

Id: i32,
ActivityId: i32 = 0,
SlotPos: i32 = 0,
ConsumeItems: IntMap(i32, i32) = .{},
