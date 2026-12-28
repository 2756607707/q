const std = @import("std");
pub const DangoBrawlProGroup_InitAttrEntry = struct {
    ProId: i32 = 0,
    IsPer: bool = false,
    ProValue: i32 = 0,
};

Id: i32,
InitAttr: []const DangoBrawlProGroup_InitAttrEntry = &.{},
