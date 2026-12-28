const std = @import("std");
const pb = @import("proto").pb;
const mem = @import("../../mem.zig");
const Transaction = @import("../handlers.zig").Transaction;
const Assets = @import("../../data/Assets.zig");

pub fn onForgeInfoRequest(
    txn: *Transaction(pb.ForgeInfoRequest),
    alloc: mem.Alloc,
    assets: *const Assets,
) !void {
    var info_list: std.ArrayList(pb.OneForgeInfo) = .empty;
    for (assets.tables.forge_formula.items) |formula| {
        if (!formula.Unlock) continue;
        try info_list.append(alloc.arena, .{
            .Id = formula.Id,
            .LastRoleId = 0,
            .LimitTotalCount = 0,
            .LimitForgeCount = 0,
            .StartTime = 0,
            .EndTime = 0,
        });
    }

    var configs: std.ArrayList(pb.OneForgeConfig) = .empty;
    for (assets.tables.forge_skill.items) |skill| {
        try configs.append(alloc.arena, .{
            .Id = skill.Id,
            .StartTime = 0,
            .EndTime = 0,
        });
    }

    txn.respond(.{
        .ErrorCode = .Success,
        .ForgeInfoList = info_list,
        .ForgeConfigs = configs,
        .LimitRefreshTime = 0,
    });
}
