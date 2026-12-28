const std = @import("std");
const pb = @import("proto").pb;
const Transaction = @import("../../handlers.zig").Transaction;
const mem = @import("../../../mem.zig");
const Connection = @import("../../../network/Connection.zig");
const FileSystem = @import("common").FileSystem;
const Assets = @import("../../../data/Assets.zig");
const PlayerEchoComponent = @import("../../../logic/component/player/PlayerEchoComponent.zig");
const PlayerInventoryComponent = @import("../../../logic/component/player/PlayerInventoryComponent.zig");
const PlayerBasicComponent = @import("../../../logic/component/player/PlayerBasicComponent.zig");
const reward = @import("../../../logic/helpers/reward.zig");

const log = std.log.scoped(.calabash);

pub fn onCalabashLevelRewardRequest(
    txn: *Transaction(pb.CalabashLevelRewardRequest),
    alloc: mem.Alloc,
    fs: *FileSystem,
    assets: *const Assets,
    echo_comp: *PlayerEchoComponent,
    inventory_comp: *PlayerInventoryComponent,
    basic_comp: *PlayerBasicComponent,
    io: std.Io,
) !void {
    var claimed: std.ArrayList(i32) = .empty;
    const levels = [_]i32{txn.message.Level};
    const code = claimLevels(
        alloc,
        fs,
        txn.conn,
        io,
        assets,
        echo_comp,
        inventory_comp,
        basic_comp,
        &levels,
        &claimed,
    ) catch |err| {
        log.err("failed to claim calabash level {d} for player {d}: {t}", .{
            txn.message.Level,
            echo_comp.player_id,
            err,
        });
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };
    if (code != .Success) {
        txn.respond(.{ .ErrorCode = code });
        return;
    }

    try pushRewarded(txn.conn, alloc, io, echo_comp.calabash_info.rewarded_levels);
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn onCalabashMultiLevelRewardRequest(
    txn: *Transaction(pb.CalabashMultiLevelRewardRequest),
    alloc: mem.Alloc,
    fs: *FileSystem,
    assets: *const Assets,
    echo_comp: *PlayerEchoComponent,
    inventory_comp: *PlayerInventoryComponent,
    basic_comp: *PlayerBasicComponent,
    io: std.Io,
) !void {
    var claimed: std.ArrayList(i32) = .empty;
    const code = claimLevels(
        alloc,
        fs,
        txn.conn,
        io,
        assets,
        echo_comp,
        inventory_comp,
        basic_comp,
        txn.message.Levels.items,
        &claimed,
    ) catch |err| {
        log.err("failed to claim multi calabash levels for player {d}: {t}", .{
            echo_comp.player_id,
            err,
        });
        txn.respond(.{
            .ErrorCode = .InternalError,
            .Levels = std.ArrayList(i32).empty,
        });
        return;
    };
    if (code != .Success) {
        txn.respond(.{
            .ErrorCode = code,
            .Levels = std.ArrayList(i32).empty,
        });
        return;
    }

    try pushRewarded(txn.conn, alloc, io, echo_comp.calabash_info.rewarded_levels);
    var claimed_pb: std.ArrayList(i32) = .empty;
    try claimed_pb.appendSlice(alloc.arena, claimed.items);
    txn.respond(.{
        .ErrorCode = .Success,
        .Levels = claimed_pb,
    });
}

fn claimLevels(
    alloc: mem.Alloc,
    fs: *FileSystem,
    conn: *Connection,
    io: std.Io,
    assets: *const Assets,
    echo_comp: *PlayerEchoComponent,
    inventory_comp: *PlayerInventoryComponent,
    basic_comp: *PlayerBasicComponent,
    requested: []const i32,
    claimed_out: *std.ArrayList(i32),
) !pb.ErrorCode {
    const info = &echo_comp.calabash_info;
    var to_claim: std.ArrayList(i32) = .empty;
    defer to_claim.deinit(alloc.gpa);

    for (requested) |level| {
        const config = assets.tables.calabash_level.getDataById(level) orelse return .ErrCalabashLevelConfig;
        if (level <= 0 or config.RewardId == 0) return .ErrCalabashLevelConfig;
        if (level > info.level) return .ErrCalabashLevelRequest;
        if (!rewardResolvable(assets, config.RewardId)) return .ErrCalabashConfig;
        if (containsInt(info.rewarded_levels, level)) continue;
        if (containsInt(to_claim.items, level)) continue;
        try to_claim.append(alloc.gpa, level);
    }
    if (to_claim.items.len == 0) return .Success;

    const old_levels = info.rewarded_levels;
    const levels = try alloc.gpa.alloc(i32, old_levels.len + to_claim.items.len);
    @memcpy(levels[0..old_levels.len], old_levels);
    @memcpy(levels[old_levels.len..], to_claim.items);

    var pending = info.*;
    pending.rewarded_levels = levels;
    PlayerEchoComponent.saveCalabash(alloc.gpa, fs, echo_comp.player_id, pending) catch |err| {
        alloc.gpa.free(levels);
        log.err("failed to save calabash level rewards for player {d}: {t}", .{ echo_comp.player_id, err });
        return .InternalError;
    };
    info.rewarded_levels = levels;

    for (to_claim.items) |level| {
        const config = assets.tables.calabash_level.getDataById(level) orelse continue;
        reward.grantReward(fs, conn, io, alloc, assets, inventory_comp, basic_comp, config.RewardId) catch |err| {
            // reward.grantReward mutates and saves basic/inventory before its
            // notifies, so the claim stays recorded even if a push failed.
            log.err("failed to grant calabash level {d} reward for player {d}: {t}", .{
                level,
                echo_comp.player_id,
                err,
            });
        };
        try claimed_out.append(alloc.arena, level);
    }
    if (old_levels.len != 0) alloc.gpa.free(old_levels);
    return .Success;
}

fn rewardResolvable(assets: *const Assets, reward_id: i32) bool {
    if (reward_id == 0) return false;
    const package = assets.tables.drop_package.getDataById(reward_id) orelse return false;
    var iterator = package.DropPreview.map.iterator();
    while (iterator.next()) |entry| {
        if (entry.key_ptr.* != 0) return true;
    }
    return false;
}

fn pushRewarded(conn: *Connection, alloc: mem.Alloc, io: std.Io, rewarded_levels: []const i32) !void {
    try conn.push(alloc.gpa, io, pb.CalabashLevelsRewardNotify{
        .RewardedLevels = try intList(rewarded_levels, alloc.arena),
    });
}

fn containsInt(values: []const i32, needle: i32) bool {
    for (values) |value| {
        if (value == needle) return true;
    }
    return false;
}

fn intList(values: []const i32, arena: std.mem.Allocator) !std.ArrayList(i32) {
    var list: std.ArrayList(i32) = .empty;
    try list.ensureTotalCapacity(arena, values.len);
    for (values) |value| list.appendAssumeCapacity(value);
    return list;
}
