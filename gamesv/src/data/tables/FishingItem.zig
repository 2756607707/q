const std = @import("std");
const IntMap = @import("int_map.zig").IntMap;

pub const FishingItem_SizeWeightEntry = struct {
    ArrayInt: []const i32 = &.{},
};

Id: i32,
Type: i32 = 0,
Category: i32 = 0,
Name: []const u8 = "",
Desc: []const u8 = "",
Pic: []const u8 = "",
Icon: []const u8 = "",
Shap: i32 = 0,
Quality: i32 = 0,
Tech: []const i32 = &.{},
Price: []const i32 = &.{},
SizeWeight: []const FishingItem_SizeWeightEntry = &.{},
Relation: i32 = 0,
ChildRelation: i32 = 0,
ConvertItem: IntMap(i32, i32) = .{},
CanDelete: bool = false,
DetectionUnlockCondition: i32 = 0,
Area: []const i32 = &.{},
Time: i32 = 0,
Color: []const u8 = "",
Sprite: []const u8 = "",
IllustratedNum: i32 = 0,
Reputation: i32 = 0,
