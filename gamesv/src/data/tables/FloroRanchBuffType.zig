const std = @import("std");
pub const FloroRanchBuffType_Param1 = struct {
    AddSalary: []const u8 = "",
};
pub const FloroRanchBuffType_Param2 = struct {
};
pub const FloroRanchBuffType_Param3 = struct {
};

Id: i32,
Param1: FloroRanchBuffType_Param1 = .{},
Param2: FloroRanchBuffType_Param2 = .{},
Param3: FloroRanchBuffType_Param3 = .{},
