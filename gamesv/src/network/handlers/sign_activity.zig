const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const mem = @import("../../mem.zig");
const Transaction = @import("../handlers.zig").Transaction;
const Assets = @import("../../data/Assets.zig");
const SignInfo = @import("../../fs/SignInfo.zig");
const PlayerSignComponent = @import("../../logic/component/player/PlayerSignComponent.zig");
const PlayerInventoryComponent = @import("../../logic/component/player/PlayerInventoryComponent.zig");
const PlayerBasicComponent = @import("../../logic/component/player/PlayerBasicComponent.zig");
const PlayerRoleComponent = @import("../../logic/component/player/PlayerRoleComponent.zig");
const PlayerWeaponComponent = @import("../../logic/component/player/PlayerWeaponComponent.zig");
const PlayerEchoComponent = @import("../../logic/component/player/PlayerEchoComponent.zig");
const RoleInfo = @import("../../fs/RoleInfo.zig");
const RoleStats = @import("../../logic/helpers/role_stats.zig");
const RoleHelper = @import("../../logic/helpers/role.zig");
const comp_util = @import("../../logic/component/comp_util.zig");
const EventQueue = @import("../../logic/EventQueue.zig");
const reward = @import("../../logic/helpers/reward.zig");
const DailyResetScheduler = @import("../../logic/schedulers/DailyResetScheduler.zig");

const FileSystem = common.FileSystem;
const log = std.log.scoped(.sign_activity_handler);

const activity_unlock_level: i32 = 8;
const active_sign_activity_id: i32 = 100200001;

fn nowSeconds(io: std.Io) i64 {
    const realtime_clock: std.Io.Clock = .real;
    return realtime_clock.now(io).toSeconds();
}

fn currentSignDay(activity: *const SignInfo.ActivityState, now: i64, reward_count: usize) i64 {
    const day = DailyResetScheduler.dayIndex(now);
    const elapsed = day - activity.start_day + 1;
    if (elapsed < 1) return 1;
    if (elapsed > @as(i64, @intCast(reward_count))) return @intCast(reward_count);
    return elapsed;
}

// Sign rewards 1102/1503 are RoleInfo ids: grant the character itself and
// push the role list, not a phantom normal item. The role file is written
// synchronously before the claim is marked, so a crash cannot leave the day
// received with no character on disk.
fn grantRole(
    txn: anytype,
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    events: *EventQueue,
    role_comp: *PlayerRoleComponent,
    weapon_comp: *PlayerWeaponComponent,
    echo_comp: *PlayerEchoComponent,
    role_id: i32,
) !void {
    if (role_comp.role_map.get(role_id) != null) return;

    var role = try RoleInfo.createDefault(alloc.gpa, assets, role_id);
    errdefer role.deinit(alloc.gpa);

    const path = try std.fmt.allocPrint(alloc.arena, "player/{}/role/{}", .{ role_comp.player_id, role_id });
    try comp_util.saveStruct(fs, role, path, alloc.arena);

    role_comp.role_map.put(alloc.gpa, role_id, role) catch |err| {
        role.deinit(alloc.gpa);
        return err;
    };
    _ = RoleHelper.ensureRoleWeapon(alloc, fs, assets, role_comp, weapon_comp, role_id) catch |err| {
        log.err("failed to create default weapon for role {d}: {t}", .{ role_id, err });
    };
    try events.enqueue(.role_info_modified, .{ .role_id = role_id });

    var role_list: std.ArrayList(pb.RoleInfo) = .empty;
    try role_list.append(alloc.arena, try RoleStats.toClientRoleInfo(
        alloc.gpa,
        alloc.arena,
        assets,
        role_comp,
        role_id,
        role_comp.role_map.getPtr(role_id).?,
        weapon_comp,
        echo_comp,
    ));
    try txn.conn.push(alloc.gpa, io, pb.PbGetRoleListNotify{ .RoleList = role_list });
}

pub fn onSignTakeRewardRequest(
    txn: *Transaction(pb.SignTakeRewardRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    events: *EventQueue,
    sign_comp: *PlayerSignComponent,
    inventory_comp: *PlayerInventoryComponent,
    basic_comp: *PlayerBasicComponent,
    role_comp: *PlayerRoleComponent,
    weapon_comp: *PlayerWeaponComponent,
    echo_comp: *PlayerEchoComponent,
) !void {
    if (basic_comp.info.attributes.level < activity_unlock_level) {
        txn.respond(.{ .ErrorCode = .ErrActivityNotOpenTip });
        return;
    }

    const activity_id = txn.message.ActivityId;
    if (activity_id != active_sign_activity_id) {
        txn.respond(.{ .ErrorCode = .ErrSignRewardCfg });
        return;
    }
    const config = assets.tables.activity_sign.getDataById(activity_id) orelse {
        txn.respond(.{ .ErrorCode = .ErrSignRewardCfg });
        return;
    };
    const reward_count = config.SignRewards.len;
    if (reward_count == 0) {
        txn.respond(.{ .ErrorCode = .ErrSignRewardCfg });
        return;
    }

    const index = txn.message.SignIndex;
    if (index < 0 or index >= @as(i32, @intCast(reward_count))) {
        txn.respond(.{ .ErrorCode = .ErrSignRewardCfg });
        return;
    }

    const now = nowSeconds(io);
    const activity = try sign_comp.info.ensureActivity(
        alloc.gpa,
        activity_id,
        DailyResetScheduler.dayIndex(now),
        reward_count,
    );

    const sign_index: usize = @intCast(index);
    if (@as(i64, @intCast(sign_index + 1)) > currentSignDay(activity, now, reward_count)) {
        txn.respond(.{ .ErrorCode = .ErrSignRewardCfg });
        return;
    }
    if (activity.isReceived(sign_index)) {
        txn.respond(.{ .ErrorCode = .ErrCircumSignHadRwd });
        return;
    }

    const sign_reward = config.SignRewards[sign_index];
    const role_config = assets.tables.role_info.getDataById(sign_reward.ItemId);
    const already_owned = role_config != null and role_comp.role_map.get(sign_reward.ItemId) != null;

    if (role_config != null and !already_owned) {
        // Persist the character first: losing a character to a crash after the
        // claim write is worse than a duplicate spillover on the retry path.
        grantRole(
            txn,
            alloc,
            io,
            fs,
            assets,
            events,
            role_comp,
            weapon_comp,
            echo_comp,
            sign_reward.ItemId,
        ) catch |err| {
            log.err("failed to grant sign role {d} of activity {d} day {d}: {t}", .{ sign_reward.ItemId, activity_id, index, err });
            txn.respond(.{ .ErrorCode = .ErrSignRewardCfg });
            return;
        };

        activity.markReceived(sign_index);
        sign_comp.save(fs, alloc.arena) catch |err| {
            activity.states[sign_index] = SignInfo.state_unlock;
            log.err("failed to save sign claim activity {d} day {d}: {t}", .{ activity_id, index, err });
            txn.respond(.{ .ErrorCode = .ErrSignRewardCfg });
            return;
        };
    } else {
        // Item/currency rewards: claim first. Inventory and sign_info are
        // separate files, so a crash between the two writes must fail toward
        // "no double pay"; a rare grant failure is logged after the claim.
        activity.markReceived(sign_index);
        sign_comp.save(fs, alloc.arena) catch |err| {
            activity.states[sign_index] = SignInfo.state_unlock;
            log.err("failed to save sign claim activity {d} day {d}: {t}", .{ activity_id, index, err });
            txn.respond(.{ .ErrorCode = .ErrSignRewardCfg });
            return;
        };

        if (role_config) |cfg| {
            var iterator = cfg.SpilloverItem.map.iterator();
            while (iterator.next()) |entry| {
                const item_id = entry.key_ptr.*;
                const count = entry.value_ptr.*;
                if (item_id <= 0 or count <= 0) continue;
                reward.grantItem(
                    fs,
                    txn.conn,
                    io,
                    alloc,
                    assets,
                    inventory_comp,
                    basic_comp,
                    item_id,
                    count,
                ) catch |err| {
                    log.err("failed to grant sign spillover item {d} of role {d}: {t}", .{ item_id, sign_reward.ItemId, err });
                };
            }
        } else {
            reward.grantItem(
                fs,
                txn.conn,
                io,
                alloc,
                assets,
                inventory_comp,
                basic_comp,
                sign_reward.ItemId,
                sign_reward.Count,
            ) catch |err| {
                log.err("failed to grant sign reward activity {d} day {d}: {t}", .{ activity_id, index, err });
            };
        }
    }

    txn.respond(.{ .ErrorCode = .Success });
    try txn.conn.push(alloc.gpa, io, pb.SignStateNotify{
        .ActivityId = activity_id,
        .SignIndex = index,
        .SignState = .IsReceive,
    });
    log.info("player {d} signed activity {d} day {d}", .{ sign_comp.player_id, activity_id, index });
}

pub fn onSignFreeDropRequest(
    txn: *Transaction(pb.SignFreeDropRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    sign_comp: *PlayerSignComponent,
    inventory_comp: *PlayerInventoryComponent,
    basic_comp: *PlayerBasicComponent,
) !void {
    if (basic_comp.info.attributes.level < activity_unlock_level) {
        txn.respond(.{ .ErrorCode = .ErrActivityNotOpenTip });
        return;
    }

    const activity_id = txn.message.ActivityId;
    if (activity_id != active_sign_activity_id) {
        txn.respond(.{ .ErrorCode = .ErrSignRewardCfg });
        return;
    }
    const config = assets.tables.activity_sign.getDataById(activity_id) orelse {
        txn.respond(.{ .ErrorCode = .ErrSignRewardCfg });
        return;
    };
    if (config.FreeDropId == 0) {
        txn.respond(.{ .ErrorCode = .ErrSignRewardCfg });
        return;
    }

    const now = nowSeconds(io);
    const activity = try sign_comp.info.ensureActivity(
        alloc.gpa,
        activity_id,
        DailyResetScheduler.dayIndex(now),
        @max(config.SignRewards.len, 1),
    );
    if (activity.free_taken) {
        txn.respond(.{ .ErrorCode = .ErrCircumSignHadRwd });
        return;
    }

    // Claim first, like the daily rewards: a crash between the two writes can
    // lose the drop but must never hand it out twice on reconnect.
    activity.free_taken = true;
    sign_comp.save(fs, alloc.arena) catch |err| {
        activity.free_taken = false;
        log.err("failed to save free drop claim of activity {d}: {t}", .{ activity_id, err });
        txn.respond(.{ .ErrorCode = .ErrSignRewardCfg });
        return;
    };

    reward.grantReward(
        fs,
        txn.conn,
        io,
        alloc,
        assets,
        inventory_comp,
        basic_comp,
        config.FreeDropId,
    ) catch |err| {
        log.err("failed to grant free drop {d} of activity {d}: {t}", .{ config.FreeDropId, activity_id, err });
    };

    txn.respond(.{ .ErrorCode = .Success });
    log.info("player {d} claimed free drop of activity {d}", .{ sign_comp.player_id, activity_id });
}
