const std = @import("std");
const pb = @import("proto").pb;
const Transaction = @import("../handlers.zig").Transaction;
const common = @import("common");
const mem = @import("../../mem.zig");
const Assets = @import("../../data/Assets.zig");
const FileSystem = common.FileSystem;
const PlayerBasicComponent = @import("../../logic/component/player/PlayerBasicComponent.zig");
const PlayerInventoryComponent = @import("../../logic/component/player/PlayerInventoryComponent.zig");
const PlayerQuestComponent = @import("../../logic/component/player/PlayerQuestComponent.zig");
const PlayerSideQuestComponent = @import("../../logic/component/player/PlayerSideQuestComponent.zig");
const PlayerRoleComponent = @import("../../logic/component/player/PlayerRoleComponent.zig");
const PlayerWeaponComponent = @import("../../logic/component/player/PlayerWeaponComponent.zig");
const PlayerEchoComponent = @import("../../logic/component/player/PlayerEchoComponent.zig");
const EventQueue = @import("../../logic/EventQueue.zig");
const simple = @import("../../logic/helpers/simple_activity_bundle.zig");
const activity_reward = @import("../../logic/helpers/activity_reward.zig");

const log = std.log.scoped(.simple_activity);

pub fn onRoleGiftRewardRequest(
    txn: *Transaction(pb.RoleGiftRewardRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    events: *EventQueue,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    role_comp: *PlayerRoleComponent,
    weapon_comp: *PlayerWeaponComponent,
    echo_comp: *PlayerEchoComponent,
) !void {
    const config_id = txn.message.ConfigId;
    const code = simple.claimRoleGift(
        fs,
        alloc,
        assets,
        txn.conn,
        io,
        basic_comp,
        inventory_comp,
        basic_comp.player_id,
        config_id,
    ) catch |err| blk: {
        log.err("failed to claim role gift {d}: {t}", .{ config_id, err });
        break :blk pb.ErrorCode.InternalError;
    };
    if (code == .Success) {
        if (assets.tables.role_gift_config.getDataById(config_id)) |row| {
            activity_reward.grantDropOrLog(.{
                .conn = txn.conn,
                .alloc = alloc,
                .io = io,
                .fs = fs,
                .assets = assets,
                .events = events,
                .inventory_comp = inventory_comp,
                .basic_comp = basic_comp,
                .role_comp = role_comp,
                .weapon_comp = weapon_comp,
                .echo_comp = echo_comp,
            }, row.DropId, "role gift");
        }
    }
    txn.respond(.{ .ErrorCode = code });
}

pub fn onRoleGiveRewardRequest(
    txn: *Transaction(pb.RoleGiveRewardRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    events: *EventQueue,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    role_comp: *PlayerRoleComponent,
    weapon_comp: *PlayerWeaponComponent,
    echo_comp: *PlayerEchoComponent,
) !void {
    const activity_id = txn.message.ActivityId;
    const code = simple.claimRoleGive(
        fs,
        alloc,
        assets,
        txn.conn,
        io,
        basic_comp,
        inventory_comp,
        basic_comp.player_id,
        activity_id,
    ) catch |err| blk: {
        log.err("failed to claim role give {d}: {t}", .{ activity_id, err });
        break :blk pb.ErrorCode.InternalError;
    };
    if (code == .Success) {
        if (assets.tables.track_moon_phase_activity.getDataById(activity_id)) |row| {
            activity_reward.grantDropOrLog(.{
                .conn = txn.conn,
                .alloc = alloc,
                .io = io,
                .fs = fs,
                .assets = assets,
                .events = events,
                .inventory_comp = inventory_comp,
                .basic_comp = basic_comp,
                .role_comp = role_comp,
                .weapon_comp = weapon_comp,
                .echo_comp = echo_comp,
            }, row.DropId, "role give");
        }
    }
    txn.respond(.{ .ErrorCode = code });
}

pub fn onLinkageCheckInRewardRequest(
    txn: *Transaction(pb.LinkageCheckInRewardRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
) !void {
    const code = simple.claimLinkageCheckIn(
        fs,
        alloc,
        assets,
        txn.conn,
        io,
        basic_comp,
        inventory_comp,
        basic_comp.player_id,
        txn.message.RewardIds.items,
        txn.message.CheckInType,
    ) catch |err| blk: {
        log.err("failed to claim linkage check-in rewards: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}

pub fn onNewBieCourseRewardRequest(
    txn: *Transaction(pb.NewBieCourseRewardRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
) !void {
    const level = txn.message.Level;
    const code = simple.claimNewBieCourse(
        fs,
        alloc,
        assets,
        txn.conn,
        io,
        basic_comp,
        inventory_comp,
        basic_comp.player_id,
        level,
    ) catch |err| blk: {
        log.err("failed to claim newbie course level {d}: {t}", .{ level, err });
        break :blk pb.ErrorCode.InternalError;
    };
    if (code == .Success) {
        var levels: std.ArrayList(i32) = .empty;
        try levels.append(alloc.arena, level);
        txn.conn.push(alloc.gpa, io, pb.NewBieCourseReceiveNotify{
            .ReceivedLevels = levels,
        }) catch |err| {
            log.warn("failed to push newbie course notify: {t}", .{err});
        };
    }
    txn.respond(.{ .ErrorCode = code });
}

pub fn onNewbieCourseV2RewardRequest(
    txn: *Transaction(pb.NewbieCourseV2RewardRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
) !void {
    const activity_id = txn.message.ActivityId;
    const code = simple.claimNewbieCourseV2(
        fs,
        alloc,
        assets,
        txn.conn,
        io,
        basic_comp,
        inventory_comp,
        basic_comp.player_id,
        activity_id,
        txn.message.TargetLevels.items,
    ) catch |err| blk: {
        log.err("failed to claim newbie course v2 rewards for {d}: {t}", .{ activity_id, err });
        break :blk pb.ErrorCode.InternalError;
    };
    if (code == .Success) {
        var levels: std.ArrayList(i32) = .empty;
        for (txn.message.TargetLevels.items) |level| {
            try levels.append(alloc.arena, level);
        }
        txn.conn.push(alloc.gpa, io, pb.NewbieCourseV2ReceiveNotify{
            .ActivityId = activity_id,
            .ReceivedLevels = levels,
        }) catch |err| {
            log.warn("failed to push newbie course v2 notify: {t}", .{err});
        };
    }
    txn.respond(.{ .ErrorCode = code });
}

pub fn onNewbieMainScoreRewardRequest(
    txn: *Transaction(pb.NewbieMainScoreRewardRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest: *const PlayerSideQuestComponent,
) !void {
    const activity_id = txn.message.ActivityId;
    const code = simple.claimNewbieMainScore(
        fs,
        alloc,
        assets,
        txn.conn,
        io,
        basic_comp,
        inventory_comp,
        basic_comp.player_id,
        activity_id,
        txn.message.RewardIds.items,
        quest_comp,
        side_quest,
    ) catch |err| blk: {
        log.err("failed to claim newbie main score rewards for {d}: {t}", .{ activity_id, err });
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}
