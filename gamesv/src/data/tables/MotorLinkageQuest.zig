const std = @import("std");
const IntMap = @import("int_map.zig").IntMap;

TaskId: i32,
Ip: i32 = 0,
Sort: i32 = 0,
TaskName: []const u8 = "",
AccessId: i32 = 0,
RewardInfo: IntMap(i32, i32) = .{},
HasSticker: bool = false,
StickerIcon: []const u8 = "",
