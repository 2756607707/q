const std = @import("std");
pub const TrapDefenseBatchConfig_SpawnMonstersEntry_MonsterGroup = struct {
    Id: i32 = 0,
    RepeatTimes: i32 = 0,
    IntervalTime: f64 = 0,
    RepeatDelayTime: f64 = 0,
};
pub const TrapDefenseBatchConfig_SpawnMonstersEntry_Condition_ConditionsEntry = struct {
    Type: []const u8 = "",
    Id: i32 = 0,
};
pub const TrapDefenseBatchConfig_SpawnMonstersEntry_Condition = struct {
    Type: i32 = 0,
    Conditions: []const TrapDefenseBatchConfig_SpawnMonstersEntry_Condition_ConditionsEntry = &.{},
};
pub const TrapDefenseBatchConfig_SpawnMonstersEntry = struct {
    Id: i32 = 0,
    DelayTime: f64 = 0,
    SplineEntityId: []const u8 = "",
    MonsterGroup: TrapDefenseBatchConfig_SpawnMonstersEntry_MonsterGroup = .{},
    Condition: TrapDefenseBatchConfig_SpawnMonstersEntry_Condition = .{},
    EndingCountdown: i32 = 0,
    Desc: []const u8 = "",
};
pub const TrapDefenseBatchConfig_SplinesEntry = struct {
    SplineEntityId: []const u8 = "",
    DelayTime: i32 = 0,
    IntervalTime: i32 = 0,
};

Id: i32,
SpawnMonsters: []const TrapDefenseBatchConfig_SpawnMonstersEntry = &.{},
Splines: []const TrapDefenseBatchConfig_SplinesEntry = &.{},
