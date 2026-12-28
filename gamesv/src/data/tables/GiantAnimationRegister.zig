const std = @import("std");
pub const GiantAnimationRegister_AnimData = struct {
    Type: []const u8 = "",
    IdleType: []const u8 = "",
    MontagePath: []const u8 = "",
    IsCanBeInterrupt: bool = false,
};

Id: i32,
Desc: []const u8 = "",
AnimData: GiantAnimationRegister_AnimData = .{},
