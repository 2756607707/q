const std = @import("std");
pub const LevelDescStrEntry = struct {
    ArrayString: []const []const u8 = &.{},
};

Id: i32,
PhantomSkillId: i32,
BuffEffects: []const i64,
BuffIds: []const []const u8 = &.{},
SettleIds: []const []const u8 = &.{},
ChargeEfficiency: i32 = 0,
SkillGroupId: i32 = 0,
SkillCD: i32 = 0,
DescriptionEx: []const u8 = "",
SimplyDescription: []const u8 = "",
IfCounterSkill: bool = false,
CurLevelDescriptionEx: []const []const u8 = &.{},
LevelDescStrArray: []const LevelDescStrEntry = &.{},
BattleViewIcon: []const u8 = "",
SpecialBattleViewIcon: []const u8 = "",
