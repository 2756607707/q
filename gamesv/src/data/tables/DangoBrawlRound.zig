const std = @import("std");
const IntMap = @import("int_map.zig").IntMap;

pub const DangoBrawlRound_OpponentsEntry = struct {
    ArrayInt: []const i32 = &.{},
};
pub const DangoBrawlRound_PointShopItemEntry = struct {
    ArrayInt: []const i32 = &.{},
};

Id: i32,
Opponents: []const DangoBrawlRound_OpponentsEntry = &.{},
RewardCoin: i32 = 0,
ShopPoolWeight: IntMap(i32, i32) = .{},
PointShopItem: []const DangoBrawlRound_PointShopItemEntry = &.{},
ShopGridCount: i32 = 0,
ShopEvtGridCount: i32 = 0,
ShopRateList: []const i32 = &.{},
ShopRateDesc: []const u8 = "",
