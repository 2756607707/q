const Map = @import("std").json.ArrayHashMap;

Id: i32,
FreeStunts: []const i32,
DynamicStunts: []const i32,
DefaultFreeStunts: []const i32,
DefaultDynamicStunts: Map(i32),
