const EchoManageConfig = @This();
const std = @import("std");

pub const data_path = "phantom_manage_config";

pub const Rule = struct {
    RuleId: i32 = 0,
    ValueList: []const i32 = &.{},
};

pub const Config = struct {
    Index: i32 = 0,
    IsOn: bool = false,
    Name: []const u8 = "",
    PhantomRule: []const Rule = &.{},
};

auto_lock: []const Config = &.{},
auto_disuse: []const Config = &.{},

pub const default: EchoManageConfig = .{};

pub fn deinit(info: EchoManageConfig, gpa: std.mem.Allocator) void {
    std.zon.parse.free(gpa, info);
}
