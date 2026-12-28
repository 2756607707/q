const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const mem = @import("../../mem.zig");
const Transaction = @import("../handlers.zig").Transaction;
const Assets = @import("../../data/Assets.zig");
const FileSystem = common.FileSystem;
const ActivityExtraInfo = @import("../../fs/ActivityExtraInfo.zig");
const PlayerActivityExtraComponent = @import("../../logic/component/player/PlayerActivityExtraComponent.zig");
const PlayerInventoryComponent = @import("../../logic/component/player/PlayerInventoryComponent.zig");
const PlayerBasicComponent = @import("../../logic/component/player/PlayerBasicComponent.zig");
const role_trial = @import("../../logic/helpers/role_trial.zig");
const reward = @import("../../logic/helpers/reward.zig");

const log = std.log.scoped(.role_trial);

pub fn onRoleTrialRewardRequest(
    txn: *Transaction(pb.RoleTrialRewardRequest),
    activity_extra: *PlayerActivityExtraComponent,
    assets: *const Assets,
    inventory_comp: *PlayerInventoryComponent,
    basic_comp: *PlayerBasicComponent,
    fs: *FileSystem,
    alloc: mem.Alloc,
    io: std.Io,
) !void {
    if (basic_comp.info.attributes.level < 8) {
        txn.respond(.{ .ErrorCode = .ErrRoleTrialNotInit });
        return;
    }
    const trial_id = txn.message.RoleId;
    if (role_trial.roleTrialActivityForId(assets, trial_id) == null) {
        txn.respond(.{ .ErrorCode = .ErrRoleTrialNotInit });
        return;
    }
    const trial_info = assets.tables.role_trial_info.getDataById(trial_id) orelse {
        txn.respond(.{ .ErrorCode = .ErrRoleTrialNotInit });
        return;
    };
    if (ActivityExtraInfo.isRoleTrialClaimed(activity_extra.info, trial_id)) {
        txn.respond(.{ .ErrorCode = .Success });
        return;
    }
    var has_reward_item = false;
    var reward_check = trial_info.RewardItem.map.iterator();
    while (reward_check.next()) |entry| {
        if (entry.key_ptr.* > 0 and entry.value_ptr.* > 0) {
            has_reward_item = true;
            break;
        }
    }
    if (!has_reward_item) {
        txn.respond(.{ .ErrorCode = .ErrRoleTrialReward });
        return;
    }

    // Prepare the new claim state before paying, for the same reasons as the
    // skin path above.
    const prepared = activity_extra.prepareInfo(alloc.gpa, alloc.arena, try ActivityExtraInfo.withRoleTrialClaimed(alloc.arena, activity_extra.info, trial_id)) catch |err| {
        log.err("failed to prepare role trial claim {d} for {d}: {t}", .{ trial_id, activity_extra.player_id, err });
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };

    // Pay first, then claim: the old order wrote the claimed marker before the
    // grant, so a failed grant left a claim that could never be paid again.
    // A failed grant is reported as a failure and the claim stays open.
    var iterator = trial_info.RewardItem.map.iterator();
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
            PlayerActivityExtraComponent.discardPrepared(prepared, alloc.gpa);
            log.err("failed to grant role trial {d} item {d}x{d}: {t}", .{
                trial_id,
                item_id,
                count,
                err,
            });
            txn.respond(.{ .ErrorCode = .InternalError });
            return;
        };
    }

    activity_extra.commitPrepared(fs, alloc.gpa, prepared) catch |err| {
        log.err("failed to save role trial reward {d} for {d}: {t}", .{
            trial_id,
            activity_extra.player_id,
            err,
        });
        // The items are already paid and persisted; the in-memory marker stays
        // set so this session cannot claim a second time.
        activity_extra.adoptPrepared(alloc.gpa, prepared);
        txn.respond(.{ .ErrorCode = .Success });
        return;
    };

    txn.respond(.{ .ErrorCode = .Success });
}

pub fn onRoleTrialErrorNotify(
    _: *Transaction(pb.RoleTrialErrorNotify),
) !void {}

pub fn onRoleTrialIntroductionDoneNotify(
    _: *Transaction(pb.RoleTrialIntroductionDoneNotify),
) !void {}

pub fn onRoleTrialSceneRollbackPush(
    _: *Transaction(pb.RoleTrialSceneRollbackPush),
) !void {}

pub fn onRoleSkinTrialRewardRequest(
    txn: *Transaction(pb.RoleSkinTrialRewardRequest),
    activity_extra: *PlayerActivityExtraComponent,
    assets: *const Assets,
    inventory_comp: *PlayerInventoryComponent,
    basic_comp: *PlayerBasicComponent,
    fs: *FileSystem,
    alloc: mem.Alloc,
    io: std.Io,
) !void {
    if (basic_comp.info.attributes.level < 8) {
        txn.respond(.{ .ErrorCode = .ErrRoleSkinTrialNotInit });
        return;
    }
    const trial_id = txn.message.Id;
    if (role_trial.roleSkinTrialActivityForId(assets, trial_id) == null) {
        txn.respond(.{ .ErrorCode = .ErrRoleSkinTrialNotInit });
        return;
    }
    const trial_info = assets.tables.role_skin_trial_info.getDataById(trial_id) orelse {
        txn.respond(.{ .ErrorCode = .ErrRoleSkinTrialNotInit });
        return;
    };
    if (ActivityExtraInfo.isRoleSkinTrialClaimed(activity_extra.info, trial_id)) {
        txn.respond(.{ .ErrorCode = .Success });
        return;
    }
    if (trial_info.DropId <= 0 or assets.tables.drop_package.getDataById(trial_info.DropId) == null or
        !reward.hasResolvableItems(assets, trial_info.DropId))
    {
        // No package, or a package that would pay nothing: never spend the claim.
        txn.respond(.{ .ErrorCode = .ErrRoleSkinTrialReward });
        return;
    }

    // Prepare the new claim state before paying: serializing and parsing it
    // into an owned copy can fail on allocation, and that must happen before
    // any item is granted, not after. The copy also owns its memory, unlike
    // `next`, which borrows the request arena that is reset once this request
    // returns.
    const prepared = activity_extra.prepareInfo(alloc.gpa, alloc.arena, try ActivityExtraInfo.withRoleSkinTrialClaimed(alloc.arena, activity_extra.info, trial_id)) catch |err| {
        log.err("failed to prepare role skin trial claim {d} for {d}: {t}", .{ trial_id, activity_extra.player_id, err });
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };

    // Pay first, then claim: the old order wrote the claimed marker before the
    // grant, so a failed grant left a claim that could never be paid again.
    reward.grantReward(
        fs,
        txn.conn,
        io,
        alloc,
        assets,
        inventory_comp,
        basic_comp,
        trial_info.DropId,
    ) catch |err| {
        PlayerActivityExtraComponent.discardPrepared(prepared, alloc.gpa);
        log.err("failed to grant role skin trial {d} drop {d}: {t}", .{
            trial_id,
            trial_info.DropId,
            err,
        });
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };

    activity_extra.commitPrepared(fs, alloc.gpa, prepared) catch |err| {
        log.err("failed to save role skin trial reward {d} for {d}: {t}", .{
            trial_id,
            activity_extra.player_id,
            err,
        });
        // The drop is already paid and persisted. Adopt the prepared claim so
        // this session cannot claim twice (a retry hits the "already claimed"
        // branch and pays nothing), and answer Success as the mail path does.
        // The claim itself did NOT reach the disk, so after a restart the trial
        // becomes claimable again - the residual risk of having no ledger.
        activity_extra.adoptPrepared(alloc.gpa, prepared);
        txn.respond(.{ .ErrorCode = .Success });
        return;
    };

    txn.respond(.{ .ErrorCode = .Success });
}

pub fn onRoleSkinTrialErrorNotify(
    _: *Transaction(pb.RoleSkinTrialErrorNotify),
) !void {}

pub fn onRoleSkinTrialUiEndNotify(
    _: *Transaction(pb.RoleSkinTrialUiEndNotify),
) !void {}
