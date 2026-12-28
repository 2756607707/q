const std = @import("std");
const IntMap = @import("int_map.zig").IntMap;

Id: i32,
ActivityId: i32 = 0,
CurrencyItemId: i32 = 0,
ScoreItemId: i32 = 0,
TalentTreeItemId: i32 = 0,
MaxTalentTreeItemCount: i32 = 0,
TaskDisplayItemId: i32 = 0,
TaskType: IntMap(i32, []const u8) = .{},
HelpId: i32 = 0,
AreaBoundLevelId: []const i32 = &.{},
