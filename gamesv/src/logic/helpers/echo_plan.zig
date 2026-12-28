const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const mem = @import("../../mem.zig");
const FileSystem = common.FileSystem;
const comp_util = @import("../component/comp_util.zig");
const file_util = @import("../../fs/file_util.zig");
const EchoManagePlanInfo = @import("../../fs/EchoManagePlanInfo.zig");

pub const Plan = EchoManagePlanInfo.Plan;
pub const SuitPlan = EchoManagePlanInfo.SuitPlan;
pub const CostPlan = EchoManagePlanInfo.CostPlan;
pub const Attr = EchoManagePlanInfo.Attr;

pub const code_dir = "echo_plan_codes";

pub const Limits = struct {
    max_suits: i32 = 20,
    max_cost_types: i32 = 3,
};

pub fn loadInfo(
    scratch: std.mem.Allocator,
    fs: *FileSystem,
    player_id: i32,
) !EchoManagePlanInfo {
    const loaded = try file_util.loadZon(
        EchoManagePlanInfo,
        scratch,
        scratch,
        fs,
        "player/{d}/{s}",
        .{ player_id, EchoManagePlanInfo.data_path },
    );
    return loaded orelse .{};
}

pub fn saveInfo(
    fs: *FileSystem,
    player_id: i32,
    info: EchoManagePlanInfo,
    scratch: std.mem.Allocator,
) !void {
    const path = try std.fmt.allocPrint(scratch, "player/{d}/{s}", .{
        player_id,
        EchoManagePlanInfo.data_path,
    });
    try comp_util.saveStruct(fs, info, path, scratch);
}

pub fn isAlnumCode(code: []const u8) bool {
    if (code.len == 0) return false;
    for (code) |c| {
        const ok = (c >= '0' and c <= '9') or (c >= 'A' and c <= 'Z') or (c >= 'a' and c <= 'z');
        if (!ok) return false;
    }
    return true;
}

pub fn loadSharedPlan(
    scratch: std.mem.Allocator,
    fs: *FileSystem,
    code: []const u8,
    min_len: usize,
    max_len: usize,
) !?Plan {
    if (!isAlnumCode(code)) return null;
    if (code.len < min_len or code.len > max_len) return null;
    return try file_util.loadZon(
        Plan,
        scratch,
        scratch,
        fs,
        code_dir ++ "/{s}",
        .{code},
    );
}

pub fn saveSharedPlan(
    fs: *FileSystem,
    code: []const u8,
    plan: Plan,
    scratch: std.mem.Allocator,
) !void {
    const path = try std.fmt.allocPrint(scratch, code_dir ++ "/{s}", .{code});
    try comp_util.saveStruct(fs, plan, path, scratch);
}

const base36_alphabet = "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ";

fn encodeBase36(value: u64, out: []u8) void {
    var v = value;
    var index = out.len;
    while (index > 0) {
        index -= 1;
        out[index] = base36_alphabet[@intCast(v % 36)];
        v /= 36;
    }
}

fn fnv1a64(seed: u64, data: []const u8) u64 {
    var hash = seed;
    for (data) |byte| {
        hash ^= byte;
        hash *%= 0x100000001b3;
    }
    return hash;
}

/// 26 uppercase alphanumeric chars, inside the client's 20..30 limit.
pub fn computeCode(scratch: std.mem.Allocator, plan: Plan) ![]u8 {
    const serialized = try file_util.serializeZon(scratch, plan);
    const first = fnv1a64(0xcbf29ce484222325, serialized);
    const second = fnv1a64(0x9e3779b97f4a7c15, serialized);
    const code = try scratch.alloc(u8, 26);
    encodeBase36(first, code[0..13]);
    encodeBase36(second, code[13..26]);
    return code;
}

pub fn planFromPb(scratch: std.mem.Allocator, src: ?pb.PhBaOneAllSuitPlan) !Plan {
    const source = src orelse return .{};
    const name = if (source.Name.len != 0) try scratch.dupe(u8, source.Name) else "";
    const suits = try scratch.alloc(SuitPlan, source.SuitPlanList.items.len);
    for (source.SuitPlanList.items, 0..) |src_suit, suit_index| {
        const costs = try scratch.alloc(CostPlan, src_suit.OneCostList.items.len);
        for (src_suit.OneCostList.items, 0..) |src_cost, cost_index| {
            const attrs = try scratch.alloc(Attr, src_cost.AttrList.items.len);
            for (src_cost.AttrList.items, 0..) |src_attr, attr_index| {
                attrs[attr_index] = .{
                    .attr_id = src_attr.AttrId,
                    .deal = if (src_attr.Deal) |deal| @intFromEnum(deal) else 0,
                };
            }
            costs[cost_index] = .{
                .cost_type = if (src_cost.CostType) |cost_type| @intFromEnum(cost_type) else 0,
                .attrs = attrs,
            };
        }
        suits[suit_index] = .{
            .suit_id = src_suit.SuitId,
            .is_open = src_suit.IsOpen,
            .costs = costs,
        };
    }
    return .{ .name = name, .suits = suits };
}

pub fn planToPb(alloc: mem.Alloc, plan: Plan) !pb.PhBaOneAllSuitPlan {
    var suits: std.ArrayList(pb.PhBaOneSuitPlan) = .empty;
    for (plan.suits) |suit| {
        var costs: std.ArrayList(pb.PhBaOneCostPlan) = .empty;
        for (suit.costs) |cost| {
            var attrs: std.ArrayList(pb.PhBaPlanAttr) = .empty;
            for (cost.attrs) |attr| {
                try attrs.append(alloc.arena, .{
                    .AttrId = attr.attr_id,
                    .Deal = std.enums.fromInt(pb.PhBaPlanAttrDeal, attr.deal) orelse .PhBaDefault,
                });
            }
            try costs.append(alloc.arena, .{
                .CostType = std.enums.fromInt(pb.PhBaCostType, cost.cost_type) orelse .PhBaCostDefault,
                .AttrList = attrs,
            });
        }
        try suits.append(alloc.arena, .{
            .SuitId = suit.suit_id,
            .OneCostList = costs,
            .IsOpen = suit.is_open,
        });
    }
    return .{
        .SuitPlanList = suits,
        .Name = try alloc.arena.dupe(u8, plan.name),
    };
}

fn attrEql(a: Attr, b: Attr) bool {
    return a.attr_id == b.attr_id and a.deal == b.deal;
}

fn costEql(a: CostPlan, b: CostPlan) bool {
    if (a.cost_type != b.cost_type or a.attrs.len != b.attrs.len) return false;
    for (a.attrs, b.attrs) |left, right| {
        if (!attrEql(left, right)) return false;
    }
    return true;
}

fn suitEql(a: SuitPlan, b: SuitPlan) bool {
    if (a.suit_id != b.suit_id or a.is_open != b.is_open or a.costs.len != b.costs.len) return false;
    for (a.costs, b.costs) |left, right| {
        if (!costEql(left, right)) return false;
    }
    return true;
}

pub fn planEql(a: Plan, b: Plan) bool {
    if (a.suits.len != b.suits.len) return false;
    for (a.suits, b.suits) |left, right| {
        if (!suitEql(left, right)) return false;
    }
    return true;
}

pub fn validatePlan(plan: Plan, limits: Limits) ?pb.ErrorCode {
    if (@as(i64, @intCast(plan.suits.len)) > @as(i64, limits.max_suits)) return .PhBaPlanSuitCountErr;
    for (plan.suits, 0..) |suit, suit_index| {
        if (suit.suit_id <= 0) return .PhBaPlanErr;
        for (plan.suits[0..suit_index]) |prev| {
            if (prev.suit_id == suit.suit_id) return .PhBaPlanSuitIdRepeat;
        }
        if (@as(i64, @intCast(suit.costs.len)) > @as(i64, limits.max_cost_types)) return .PhBaPlanErr;
        for (suit.costs, 0..) |cost, cost_index| {
            if (cost.cost_type != 1 and cost.cost_type != 3 and cost.cost_type != 4) return .PhBaPlanErr;
            for (suit.costs[0..cost_index]) |prev| {
                if (prev.cost_type == cost.cost_type) return .PhBaPlanCostTypeRepeat;
            }
            for (cost.attrs) |attr| {
                if (attr.attr_id <= 0 or attr.deal < 0 or attr.deal > 2) return .PhBaPlanErr;
            }
        }
    }
    return null;
}

pub fn setSuitOpen(scratch: std.mem.Allocator, plan: *Plan, suit_id: i32, open: bool) !bool {
    var found = false;
    for (plan.suits) |suit| {
        if (suit.suit_id == suit_id) {
            found = true;
            break;
        }
    }
    const suits = try scratch.alloc(SuitPlan, plan.suits.len + (if (found) @as(usize, 0) else 1));
    for (plan.suits, 0..) |suit, i| {
        suits[i] = suit;
        if (suit.suit_id == suit_id) suits[i].is_open = open;
    }
    if (!found) {
        suits[plan.suits.len] = .{
            .suit_id = suit_id,
            .is_open = open,
            .costs = &.{},
        };
    }
    plan.suits = suits;
    return true;
}
