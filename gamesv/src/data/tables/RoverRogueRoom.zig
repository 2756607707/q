const std = @import("std");
Id: i32,
RoomTypeId: []const u8 = "",
SubLevels: []const []const u8 = &.{},
BornEntityId: i32 = 0,
EnableRepeat: bool = false,
RoleBuffList: []const i32 = &.{},
EnemyBuffList: []const i64 = &.{},
MusicState: []const u8 = "",
