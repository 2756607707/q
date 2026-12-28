const std = @import("std");
pub const KurotatoLevelGrowth_PropertyGrowth = struct {
    __: f64 = 0,
    ____: f64 = 0,
    ___: f64 = 0,
    _____2: f64 = 0,
};

Id: i32,
GroupId: i32 = 0,
ActiveLeveld: i32 = 0,
ActiveWaveId: i32 = 0,
PropertyGrowth: KurotatoLevelGrowth_PropertyGrowth = .{},
