// typed no-op handlers for unimplemented client requests so the game doesnt freeze.
const std = @import("std");
const pb = @import("proto").pb;
const Transaction = @import("../handlers.zig").Transaction;
const mem = @import("../../mem.zig");
const FileSystem = @import("common").FileSystem;
const Assets = @import("../../data/Assets.zig");
const EchoInfo = @import("../../fs/EchoInfo.zig");
const file_util = @import("../../fs/file_util.zig");
const PlayerEchoComponent = @import("../../logic/component/player/PlayerEchoComponent.zig");
const log_capture = @import("../../log_capture.zig");

const ph_ba_success_code: pb.ErrorCode = .Success;

const default_main_phantom_costs = [_]i32{ 1, 3, 4 };
const default_cost_combinations = [_][5]i32{
    .{ 4, 3, 1, 1, 1 },
    .{ 4, 3, 3, 1, 1 },
    .{ 4, 4, 1, 1, 1 },
};

fn encodeCostCombination(costs: [5]i32) i32 {
    var value: i32 = 0;
    for (costs) |cost| value = (value << 4) | cost;
    return value;
}

fn appendCostCombinations(
    list: *std.ArrayList(pb.CostCombinationInfo),
    arena: std.mem.Allocator,
    assets: *const Assets,
) !void {
    const configured = assets.tables.common_params.CostCombinationRecommendCount;
    const limit: usize = if (configured > 0) @intCast(configured) else default_cost_combinations.len;
    for (default_cost_combinations[0..@min(limit, default_cost_combinations.len)]) |combo| {
        try list.append(arena, .{
            .CostId = encodeCostCombination(combo),
            .Usage = 0,
        });
    }
}

const MainPhantomCandidate = struct {
    monster_id: i32,
    rarity: i32,
    item_id: i32,
};

fn appendMainPhantomRecommendations(
    list: *std.ArrayList(pb.MainPhantomRecommendInfo),
    arena: std.mem.Allocator,
    assets: *const Assets,
    group_id: i32,
) !void {
    const configured = assets.tables.common_params.MainPhantomRecommendCount;
    const limit: usize = if (configured > 0) @intCast(configured) else 3;
    var candidates: std.ArrayList(MainPhantomCandidate) = .empty;
    defer candidates.deinit(arena);

    for (assets.tables.phantom_item.items) |item| {
        if (item.MonsterId <= 0) continue;
        var group_matches = false;
        for (item.FetterGroup) |item_group| {
            if (item_group == group_id) {
                group_matches = true;
                break;
            }
        }
        if (!group_matches) continue;
        const rarity = assets.tables.phantom_rarity.getDataById(item.Rarity) orelse continue;
        if (rarity.Cost != 4) continue;
        try candidates.append(arena, .{
            .monster_id = item.MonsterId,
            .rarity = item.Rarity,
            .item_id = item.ItemId,
        });
    }

    std.mem.sort(MainPhantomCandidate, candidates.items, {}, struct {
        fn lessThan(_: void, a: MainPhantomCandidate, b: MainPhantomCandidate) bool {
            if (a.rarity != b.rarity) return a.rarity > b.rarity;
            if (a.item_id != b.item_id) return a.item_id < b.item_id;
            return a.monster_id < b.monster_id;
        }
    }.lessThan);

    var added: usize = 0;
    for (candidates.items) |candidate| {
        var duplicate = false;
        for (list.items) |existing| {
            if (existing.MonsterId == candidate.monster_id) {
                duplicate = true;
                break;
            }
        }
        if (duplicate) continue;
        try list.append(arena, .{
            .Usage = 0,
            .MonsterId = candidate.monster_id,
            .FetterGroupId = group_id,
        });
        added += 1;
        if (added >= limit) break;
    }
}

pub fn buildVisionFetterRecommendation(
    arena: std.mem.Allocator,
    assets: *const Assets,
    group_id: i32,
) !?pb.PhantomFetterRecommendInfo {
    const group = assets.tables.phantom_fetter_group.getDataById(group_id) orelse return null;

    var counts: std.ArrayList(i32) = .empty;
    defer counts.deinit(arena);
    var group_it = group.FetterMap.map.iterator();
    while (group_it.next()) |entry| try counts.append(arena, entry.key_ptr.*);
    std.mem.sort(i32, counts.items, {}, struct {
        fn lessThan(_: void, a: i32, b: i32) bool {
            return a < b;
        }
    }.lessThan);

    var group_infos: std.ArrayList(pb.PhantomFetterGroupInfo) = .empty;
    for (counts.items) |count| {
        try group_infos.append(arena, .{
            .PhantomFetterGroupId = group_id,
            .CountNeed = count,
        });
    }

    var cost_infos: std.ArrayList(pb.CostCombinationInfo) = .empty;
    try appendCostCombinations(&cost_infos, arena, assets);

    var main_phantoms: std.ArrayList(pb.MainPhantomRecommendInfo) = .empty;
    try appendMainPhantomRecommendations(&main_phantoms, arena, assets, group_id);

    return .{
        .Usage = 0,
        .PhantomFetterGroupInfos = group_infos,
        .CostCombinationInfos = cost_infos,
        .MainPhantomRecommendInfos = main_phantoms,
    };
}

pub fn onRoleVisionRecommendDataRequest(
    txn: *Transaction(pb.PhantomFetterRecommendRequest),
    alloc: mem.Alloc,
    assets: *const Assets,
) !void {
    var recommendations: std.ArrayList(pb.PhantomFetterRecommendInfo) = .empty;
    if (assets.tables.phantom_recommend.getDataById(txn.message.RoleId)) |row| {
        for (row.RecommendFetterGroups) |group_id| {
            const info = try buildVisionFetterRecommendation(alloc.arena, assets, group_id) orelse continue;
            try recommendations.append(alloc.arena, info);
        }
    }
    txn.respond(.{
        .ErrorCode = .Success,
        .PhantomFetterRecommendInfos = recommendations,
    });
}

pub fn buildVisionAttrRecommendations(
    arena: std.mem.Allocator,
    assets: *const Assets,
) !std.ArrayList(pb.CostPhantomAttrRecommendInfo) {
    const common = assets.tables.common_params;
    const costs: []const i32 = if (common.AvailableMainPhantomCost.len > 0)
        common.AvailableMainPhantomCost
    else
        &default_main_phantom_costs;

    var infos: std.ArrayList(pb.CostPhantomAttrRecommendInfo) = .empty;
    for (costs) |cost| {
        const pro_limit: []const i32 = switch (cost) {
            1 => common.OneCostPhantomRecommendProLimit,
            3 => common.ThreeCostPhantomRecommendProLimit,
            4 => common.FourCostPhantomRecommendProLimit,
            else => &.{},
        };
        var main_attrs: std.ArrayList(pb.PhantomAttrRecommendInfo) = .empty;
        if (pro_limit.len >= 2) {
            try main_attrs.append(arena, .{
                .AttrType = pro_limit[0],
                .AddType = pro_limit[1],
                .Usage = 0,
            });
        }
        try infos.append(arena, .{
            .Cost = cost,
            .MainAttrRecommendInfos = main_attrs,
            .ViceAttrRecommendInfos = .empty,
        });
    }
    return infos;
}

pub fn onRoleVisionRecommendAttrRequest(
    txn: *Transaction(pb.PhantomAttrRecommendRequest),
    alloc: mem.Alloc,
    assets: *const Assets,
) !void {
    _ = txn.message;
    txn.respond(.{
        .ErrorCode = .Success,
        .CostPhantomAttrRecommendInfos = try buildVisionAttrRecommendations(alloc.arena, assets),
    });
}

pub fn onRoleVisionMainPhantomRequest(
    txn: *Transaction(pb.MainPhantomRecommendRequest),
    alloc: mem.Alloc,
    assets: *const Assets,
) !void {
    const configured = assets.tables.common_params.MainPhantomRecommendCount;
    const limit: usize = if (configured > 0) @intCast(configured) else 3;

    var recommendations: std.ArrayList(pb.MainPhantomRecommendInfo) = .empty;
    if (assets.tables.phantom_recommend.getDataById(txn.message.RoleId)) |row| {
        outer: for (row.RecommendFetterGroups) |group_id| {
            var group_phantoms: std.ArrayList(pb.MainPhantomRecommendInfo) = .empty;
            try appendMainPhantomRecommendations(&group_phantoms, alloc.arena, assets, group_id);
            for (group_phantoms.items) |candidate| {
                var duplicate = false;
                for (recommendations.items) |existing| {
                    if (existing.MonsterId == candidate.MonsterId) {
                        duplicate = true;
                        break;
                    }
                }
                if (duplicate) continue;
                try recommendations.append(alloc.arena, candidate);
                if (recommendations.items.len >= limit) break :outer;
            }
        }
    }
    txn.respond(.{
        .ErrorCode = .Success,
        .MainPhantomRecommendInfos = recommendations,
    });
}

pub fn onPhantomBatchOperRequest(
    txn: *Transaction(pb.PhantomBatchOperRequest),
    alloc: mem.Alloc,
    fs: *FileSystem,
    io: std.Io,
    echo_comp: *PlayerEchoComponent,
) !void {
    // 4.0 renamed PhantomFuncValueBatchRequest to PhantomBatchOperRequest;
    // FuncValue (#9) became Oper (#9) and its enum PhantomFuncValue
    // (Locked/Disuse/Reset) became PhantomBatchOper (Lock/Disuse/Reset),
    // identical values 0/1/2.
    // Client omits proto3 default 0 on the wire, so null means Lock.
    const op = txn.message.Oper orelse .Lock;
    const new_value: i32 = switch (op) {
        .Lock => 1,
        .Disuse => 2,
        .Reset => 0,
    };

    var changed: std.ArrayList(struct { incr_id: i32, item: *EchoInfo }) = .empty;
    defer changed.deinit(alloc.arena);
    for (txn.message.IncrId.items) |incr_id| {
        const item = echo_comp.echo_map.getPtr(incr_id) orelse continue;
        if (item.func_value == new_value) continue;
        var duplicate = false;
        for (changed.items) |entry| {
            if (entry.incr_id == incr_id) {
                duplicate = true;
                break;
            }
        }
        if (duplicate) continue;
        try changed.append(alloc.arena, .{ .incr_id = incr_id, .item = item });
    }
    if (changed.items.len == 0) {
        txn.respond(.{ .ErrCode = .Success });
        return;
    }

    var saves: std.ArrayList(FileSystem.Save) = .empty;
    try saves.ensureTotalCapacity(alloc.arena, changed.items.len);
    for (changed.items) |entry| {
        var staged = entry.item.*;
        staged.func_value = new_value;
        saves.appendAssumeCapacity(.{
            .path = try std.fmt.allocPrint(alloc.arena, "player/{}/{s}/{}", .{
                echo_comp.player_id,
                EchoInfo.data_dir,
                entry.incr_id,
            }),
            .content = try file_util.serializeZon(alloc.arena, staged),
        });
    }
    fs.writeRewards(saves.items) catch |err| {
        log_capture.err(.echo_config, "failed to commit echo func value batch: {t}", .{err});
        txn.respond(.{ .ErrCode = .InternalError });
        return;
    };
    for (changed.items) |entry| {
        entry.item.func_value = new_value;
        try txn.conn.push(alloc.gpa, io, pb.ItemFuncValueUpdateNotify{
            .IncrId = entry.incr_id,
            .FuncValue = new_value,
        });
    }

    txn.respond(.{ .ErrCode = .Success });
}
