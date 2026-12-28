const std = @import("std");
pub const FloroRanchSkillType_Param1 = struct {
    AddNum: []const u8 = "",
    X: []const u8 = "",
    N: []const u8 = "",
};
pub const FloroRanchSkillType_Param2 = struct {
    C: []const u8 = "",
    X: []const u8 = "",
};
pub const FloroRanchSkillType_Param3 = struct {
    N: []const u8 = "",
};

Id: i32,
Param1: FloroRanchSkillType_Param1 = .{},
Param2: FloroRanchSkillType_Param2 = .{},
Param3: FloroRanchSkillType_Param3 = .{},
