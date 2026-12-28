const std = @import("std");
Id: i32,
DataId: i32 = 0,
TemplateId: i32 = 0,
SimpleCombatSubtypeId: i32 = 0,
AbsorbEffects: []const std.json.Value = &.{},
ContentType: i32 = 0,
Deathrattle: i32 = 0,
