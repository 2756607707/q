const std = @import("std");

QuestId: i32,
Data: DataRow = .{},

pub const DataRow = struct {
    Id: i32 = 0,
    Type: i32 = 0,
    DistributeType: []const u8 = "",
    DungeonId: i32 = 0,
    Key: []const u8 = "",
    // RegionId feeds ExploreProgress / map region gating; without it a
    // region-locked quest shows as if it belonged to region 0.
    RegionId: i32 = 0,
    // A quest's child trees are addressed by their "e_31_<id>" references;
    // the flow runner reads this to spawn the subordinate tree set.
    Children: ?[]const []const u8 = null,
    BindSystems: ?[]const []const u8 = null,
    ObjType: []const u8 = "",
    OnlineType: []const u8 = "",
    TidName: []const u8 = "",
    TidDesc: []const u8 = "",
    IsHideInTaskList: bool = false,
    IsHideAcceptMarkOnNpc: bool = false,
    IsAutoTrack: bool = false,
    IsAutoCoverCurTrack: bool = false,
    UnlockDelayTime: ?std.json.Value = null,
    AddInteractOption: ?AddInteractOption = null,
    ActiveActions: []const std.json.Value = &.{},
    FinishActions: []const std.json.Value = &.{},
    TerminateActions: []const std.json.Value = &.{},
    ProvideType: ?std.json.Value = null,
    RewardId: i32 = 0,
    RoleId: []const u8 = "",
};

pub const AddInteractOption = struct {
    EntityId: i64 = 0,
    Option: ?std.json.Value = null,
    IsManualFinish: bool = false,
    IsManualDelete: bool = false,
};
