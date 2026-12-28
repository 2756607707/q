const std = @import("std");
Id: i32,
Type: i32 = 0,
NearbyMonsterRadius: i32 = 0,
NearbyMonsterBuffs: []const i32 = &.{},
PolluteRadius: i32 = 0,
PolluteCellCount: i32 = 0,
SpawnMonsters: []const i32 = &.{},
SpawnGoldenCoins: []const i32 = &.{},
