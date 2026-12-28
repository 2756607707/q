const EchoManagePlanInfo = @This();
const std = @import("std");

pub const data_path = "echo_manage_plan";

pub const Attr = struct {
    pub const default: Attr = .{};
    attr_id: i32 = 0,
    deal: i32 = 0,
};

pub const CostPlan = struct {
    pub const default: CostPlan = .{};
    cost_type: i32 = 0,
    attrs: []const Attr = &.{},
};

pub const SuitPlan = struct {
    pub const default: SuitPlan = .{};
    suit_id: i32 = 0,
    is_open: bool = false,
    costs: []const CostPlan = &.{},
};

pub const Plan = struct {
    pub const default: Plan = .{};
    name: []const u8 = "",
    suits: []const SuitPlan = &.{},
};

pub const default: EchoManagePlanInfo = .{};

use_plan: Plan = .{},
self_plan: Plan = .{},
self_plan_code: []const u8 = "",
five_star_switch: bool = false,

pub fn deinit(info: EchoManagePlanInfo, gpa: std.mem.Allocator) void {
    std.zon.parse.free(gpa, info);
}
