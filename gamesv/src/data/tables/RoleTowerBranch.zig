const std = @import("std");
const IntMap = @import("int_map.zig").IntMap;

Id: i32,
Type: i32 = 0,
AddTime: i32 = 0,
BranchTitle: []const u8 = "",
BranchDes: []const u8 = "",
BranchDesParam: []const []const u8 = &.{},
BranchTokenList: IntMap(i32, i32) = .{},
