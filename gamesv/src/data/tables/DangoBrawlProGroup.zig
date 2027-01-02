const std = @import("std");

pub const DangoBrawlProGroup_Attr = struct {
    ProId: i32 = 0,
    IsPer: bool = false,
    ProValue: i32 = 0,
};

Id: i32,
InitAttr: []const DangoBrawlProGroup_Attr = &.{},
