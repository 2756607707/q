const IntMap = @import("int_map.zig").IntMap;

Id: i32,
Area: i32,
ExploreType: i32,
SubTypeScore: IntMap(i32, i32),
IsShowProgress: bool = false,
IsShowTrack: bool = false,
IsRecommend: bool = false,
PhantomSkillId: i32 = 0,
UnlockTextId: []const u8 = "",
LockTextId: []const u8 = "",
