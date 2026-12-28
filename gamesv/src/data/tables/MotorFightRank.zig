const std = @import("std");
const IntMap = @import("int_map.zig").IntMap;

Id: i32,
RoleId: i32 = 0,
DisplayThreshold: i32 = 0,
Score: i32 = 0,
WaveNum: i32 = 0,
KillNum: i32 = 0,
BuffGateNum: i32 = 0,
CollectionItem: IntMap(i32, i32) = .{},
