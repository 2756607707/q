const std = @import("std");
pub const GiantItemAccess_ItemCounts = struct {
};

Id: i32,
EcoType: i32 = 0,
ItemCounts: GiantItemAccess_ItemCounts = .{},
AccessPathId: i32 = 0,
SortIndex: i32 = 0,
Desc: []const u8 = "",
UnlockCondition: i32 = 0,
DisplayGroup: i32 = 0,
