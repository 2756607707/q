const std = @import("std");
pub const DaemonHackConfigCsv_CodeMatrix_PresetCodesEntry = struct {
    Code: []const u8 = "",
    IsCorrect: bool = false,
    Order: i32 = 0,
};
pub const DaemonHackConfigCsv_CodeMatrix = struct {
    MatrixSize: i32 = 0,
    PresetCodes: []const DaemonHackConfigCsv_CodeMatrix_PresetCodesEntry = &.{},
};

Id: i32,
CodeMap: []const u8 = "",
CodeMatrix: DaemonHackConfigCsv_CodeMatrix = .{},
CodeBufferSize: i32 = 0,
TargetCodes: []const []const u8 = &.{},
CountDown: i32 = 0,
FailThreshold: i32 = 0,
