const std = @import("std");
pub const TrapDefenseBuilding_BattleLevelUpgradeConditionEntry = struct {
    ArrayInt: []const i32 = &.{},
};
pub const TrapDefenseBuilding_BattleLogicEntry = struct {
    ArrayInt: []const i32 = &.{},
};

Id: i32,
Desc: []const u8 = "",
DescArgs: []const []const u8 = &.{},
DescDetail: []const u8 = "",
DescDetailArgs: []const []const u8 = &.{},
BuildingType: i32 = 0,
DamageType: i32 = 0,
SimpleCombatSubtypeIds: []const i32 = &.{},
BattleLevelUpgradeCondition: []const TrapDefenseBuilding_BattleLevelUpgradeConditionEntry = &.{},
InitBuffs: []const i32 = &.{},
Level: i32 = 0,
Branch: i32 = 0,
BranchDesc: []const u8 = "",
BranchDescArgs: []const std.json.Value = &.{},
CoolDown: i32 = 0,
UpgradeCost: i32 = 0,
BattleLevel: i32 = 0,
BattleLogic: []const TrapDefenseBuilding_BattleLogicEntry = &.{},
ConstructDefaultCost: i32 = 0,
DeconstructDefaultReturn: i32 = 0,
Deathrattle: i32 = 0,
