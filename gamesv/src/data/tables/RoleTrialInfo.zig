const IntMap = @import("int_map.zig").IntMap;

Id: i32,
RoleId: i32 = 0,
TrialRoleId: i32 = 0,
InstanceId: i32 = 0,
RewardItem: IntMap(i32, i32) = .{},
GachaId: i32 = 0,
