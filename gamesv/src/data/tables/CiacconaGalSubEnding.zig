const std = @import("std");
Id: i32,
Title: []const u8 = "",
Desc: []const u8 = "",
Type: i32 = 0,
BackgroundImage: []const u8 = "",
Reward: i32 = 0,
TriggerEnding: i32 = 0,
ExitOnFinish: bool = false,
