const std = @import("std");
pub const TrapDefenseMonsterGroupConfig_MonstersEntry = struct {
    Id: i32 = 0,
};

Id: i32,
Monsters: []const TrapDefenseMonsterGroupConfig_MonstersEntry = &.{},
