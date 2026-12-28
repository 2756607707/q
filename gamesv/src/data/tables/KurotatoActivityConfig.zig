const std = @import("std");
const IntMap = @import("int_map.zig").IntMap;

Id: i32,
ActivityId: i32 = 0,
ScoreItem: i32 = 0,
CurrencyItemId: i32 = 0,
UpgradeRewardCount: i32 = 0,
ShopProductCount: i32 = 0,
WeaponCount: i32 = 0,
DamageDefenseConst: i32 = 0,
HarvestingParams: []const f64 = &.{},
ConsecutiveKillMaxTimeInterval: i32 = 0,
ConsecutiveKillHoldDuration: i32 = 0,
ConsecutiveKillStartShowNumArray: []const i32 = &.{},
PersonalCardId: i32 = 0,
BulletCountMax: IntMap(i32, i32) = .{},
CameraShakeCd: f64 = 0,
CameraShake: IntMap(i32, []const u8) = .{},
