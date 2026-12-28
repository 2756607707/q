const std = @import("std");
Id: i32,
Type: i32 = 0,
SpawnDrops: []const i32 = &.{},
SpawnDropProbability: i32 = 0,
SpawnMonsters: []const i32 = &.{},
SpawnEntityRadius: i32 = 0,
SpawnEntityDelay: f64 = 0,
