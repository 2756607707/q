const IntMap = @import("int_map.zig").IntMap;

pub const RuleEntry = struct {
    ArrayInt: []const i32 = &.{},
};

Id: i32,
Type: i32,
SlotIndex: i32,
IsEnable: bool = false,
Name: []const u8 = "",
RuleMap: IntMap(i32, RuleEntry) = .{},
