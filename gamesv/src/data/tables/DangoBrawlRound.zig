const std = @import("std");
const IntMap = @import("int_map.zig").IntMap;

pub const DangoBrawlRound_IntArray = struct {
    ArrayInt: []const i32 = &.{},
};

Id: i32,
Opponents: []const DangoBrawlRound_IntArray = &.{},
PointShopItem: []const DangoBrawlRound_IntArray = &.{},
RewardCoin: i32 = 0,
ShopEvtGridCount: i32 = 0,
ShopGridCount: i32 = 0,
ShopPoolWeight: IntMap(i32, i32) = .{},
ShopRateDesc: i32 = 0,
ShopRateList: []const i32 = &.{},
