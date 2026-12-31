const std = @import("std");
const IntMap = @import("int_map.zig").IntMap;

pub const RogueSeason_InstanceDungeonListEntry = struct {
    ArrayInt: []const i32 = &.{},
};

Id: i32,
ActivityId: i32 = 0,
SeasonName: std.json.Value = .null,
PointItem: i32 = 0,
InstanceDungeonEntrance: i32 = 0,
InstanceDungeonList: IntMap(i32, RogueSeason_InstanceDungeonListEntry) = .{},
InstanceDungeonTypeName: IntMap(i32, []const u8) = .{},
ChallengeInstanceId: i32 = 0,
SaveDataMaxNum: i32 = 0,
TabIcon: []const u8 = "",
ShopId: i32 = 0,
Achievement: i32 = 0,
ParamId: i32 = 0,
RogueThemeType: std.json.Value = .null,
