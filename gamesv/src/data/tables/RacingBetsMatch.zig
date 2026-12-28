const std = @import("std");
Id: i32,
SeasonId: i32 = 0,
Name: []const u8 = "",
GroupMatchList: []const i32 = &.{},
AdvancedDangoIdSourceGroupMatchList: []const i32 = &.{},
AdvancedDangoIdTargetGroupMatchList: []const i32 = &.{},
FarewellMatchId: i32 = 0,
