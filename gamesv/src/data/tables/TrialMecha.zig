const IntMap = @import("int_map.zig").IntMap;
Id: i32,
BindToTrialRole: i32 = 0,
ModelId: i32 = 0,
Level: i32 = 0,
SkillLevels: IntMap(i32, i32) = .{},
UsePlayerDiy: bool = false,
