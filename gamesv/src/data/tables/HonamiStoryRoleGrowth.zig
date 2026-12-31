const IntMap = @import("int_map.zig").IntMap;

Id: i32,
ActivityId: i32 = 0,
Level: i32 = 0,
AddPro: IntMap(i32, i32) = .{},
