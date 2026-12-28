const std = @import("std");
const IntMap = @import("int_map.zig").IntMap;

pub const DangoBrawlShopEvt_AddAttrEntry = struct {
    ProId: i32 = 0,
    IsPer: bool = false,
    ProValue: i32 = 0,
};

Id: i32,
AddAttr: []const DangoBrawlShopEvt_AddAttrEntry = &.{},
Quality: i32 = 0,
QualityBg: []const u8 = "",
QualityCircle: []const u8 = "",
Name: []const u8 = "",
Icon: []const u8 = "",
Desc: []const u8 = "",
RecommendOccupation: []const i32 = &.{},
IsShowTips: bool = false,
HyperLinkType: i32 = 0,
Term2ItemId: IntMap(i32, i32) = .{},
