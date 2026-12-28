const std = @import("std");
const IntMap = @import("int_map.zig").IntMap;

Id: i32,
Name: []const u8 = "",
IsNight: bool = false,
Desc: []const u8 = "",
PreviewItem: i32 = 0,
Star: i32 = 0,
EntrustType: i32 = 0,
EntrustPool: i32 = 0,
UnlockCondition: i32 = 0,
EntrustTarget: IntMap(i32, i32) = .{},
EntrustDestination: i32 = 0,
EntrustReward: IntMap(i32, i32) = .{},
AccessPath: i32 = 0,
TargetDesText: IntMap(i32, []const u8) = .{},
