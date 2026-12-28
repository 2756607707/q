const std = @import("std");
pub const TrapDefenseItemShop_BdDrawActionQuantitiesEntry = struct {
    ArrayInt: []const i32 = &.{},
};
pub const TrapDefenseItemShop_ItemInfosEntry = struct {
    ArrayInt: []const i32 = &.{},
};

Id: i32,
RefreshCount: i32 = 0,
BdDrawActionQuantities: []const TrapDefenseItemShop_BdDrawActionQuantitiesEntry = &.{},
ItemInfos: []const TrapDefenseItemShop_ItemInfosEntry = &.{},
TieredRefreshPrices: []const i32 = &.{},
