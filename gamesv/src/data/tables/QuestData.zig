const std = @import("std");

QuestId: i32,
Data: DataRow = .{},

pub const DataRow = struct {
    Id: i32 = 0,
    Type: i32 = 0,
    DistributeType: []const u8 = "",
    DungeonId: i32 = 0,
    Key: []const u8 = "",
    AddInteractOption: ?AddInteractOption = null,
    ActiveActions: []const std.json.Value = &.{},
    FinishActions: []const std.json.Value = &.{},
    ProvideType: ?std.json.Value = null,
};

pub const AddInteractOption = struct {
    EntityId: i64 = 0,
    Option: ?std.json.Value = null,
};
