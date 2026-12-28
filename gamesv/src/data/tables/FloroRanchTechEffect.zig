const std = @import("std");
pub const FloroRanchTechEffect_Param1 = struct {
    AddNum: []const u8 = "",
    Stage: []const u8 = "",
    CardNum: []const u8 = "",
    Rate: []const u8 = "",
};
pub const FloroRanchTechEffect_Param2 = struct {
    AddNum: []const u8 = "",
    Rarity: []const u8 = "",
    Rate: []const u8 = "",
};
pub const FloroRanchTechEffect_Param3 = struct {
};

Id: i32,
Param1: FloroRanchTechEffect_Param1 = .{},
Param2: FloroRanchTechEffect_Param2 = .{},
Param3: FloroRanchTechEffect_Param3 = .{},
