const IntMap = @import("int_map.zig").IntMap;

ItemId: i32,
Times: i32,
GainCount: i32,
Consume: IntMap(i32, i32),
