const std = @import("std");
pub const FloroRanchSkill_Param = struct {
    AddNum: []const u8 = "",
    X: []const u8 = "",
    C: []const u8 = "",
    N: []const u8 = "",
};

Id: i32,
Condition: i32 = 0,
Type: i32 = 0,
Mode: i32 = 0,
UseNum: i32 = 0,
SkillType: i32 = 0,
Param: FloroRanchSkill_Param = .{},
Name: []const u8 = "",
Desc: []const u8 = "",
Icon: []const u8 = "",
