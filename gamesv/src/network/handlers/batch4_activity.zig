const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const mem = @import("../../mem.zig");
const Transaction = @import("../handlers.zig").Transaction;
const Assets = @import("../../data/Assets.zig");
const FileSystem = common.FileSystem;
const ActivityExtraInfo = @import("../../fs/ActivityExtraInfo.zig");
const InventoryInfo = @import("../../fs/InventoryInfo.zig");
const PlayerActivityExtraComponent = @import("../../logic/component/player/PlayerActivityExtraComponent.zig");
const PlayerInventoryComponent = @import("../../logic/component/player/PlayerInventoryComponent.zig");
const PlayerBasicComponent = @import("../../logic/component/player/PlayerBasicComponent.zig");
const PlayerResetComponent = @import("../../logic/component/player/PlayerResetComponent.zig");
const PlayerLivenessComponent = @import("../../logic/component/player/PlayerLivenessComponent.zig");
const comp_util = @import("../../logic/component/comp_util.zig");
const reward = @import("../../logic/helpers/reward.zig");
const batch4_activity_helper = @import("../../logic/helpers/batch4_activity.zig");
const DailyResetScheduler = @import("../../logic/schedulers/DailyResetScheduler.zig");

const log = std.log.scoped(.batch4_activity);

const daily_adventure_point_item_id: i32 = 13;

fn nowSeconds(io: std.Io) i64 {
    return (std.Io.Clock.real).now(io).toSeconds();
}

fn nowMillis(io: std.Io) i64 {
    return (std.Io.Clock.real).now(io).toMilliseconds();
}

fn hasRewardPackage(assets: *const Assets, reward_id: i32) bool {
    if (reward_id <= 0) return false;
    const package = assets.tables.drop_package.getDataById(reward_id) orelse return false;
    return package.DropPreview.map.count() != 0;
}

fn pickIndex(seed_a: i64, seed_b: i32, len: usize) usize {
    if (len == 0) return 0;
    var x: u64 = @bitCast(seed_a);
    x ^= x >> 33;
    x *%= 0xff51afd7ed558ccd;
    x ^= x >> 33;
    x *%= 0xc4ceb9fe1a85ec53;
    x ^= x >> 33;
    const b: u64 = @intCast(@as(u32, @bitCast(seed_b)));
    x ^= b *% 0x9e3779b97f4a7c15;
    return @intCast(x % @as(u64, @intCast(len)));
}

fn saveInventory(fs: *FileSystem, alloc: mem.Alloc, inventory_comp: *const PlayerInventoryComponent) void {
    const path = std.fmt.allocPrint(alloc.arena, "player/{}/{s}", .{
        inventory_comp.player_id,
        InventoryInfo.data_path,
    }) catch |err| {
        log.err("failed to build inventory path: {t}", .{err});
        return;
    };
    comp_util.saveStruct(fs, inventory_comp.info, path, alloc.arena) catch |err| {
        log.err("failed to save inventory: {t}", .{err});
    };
}

fn pushItemUpdate(
    txn: anytype,
    alloc: mem.Alloc,
    io: std.Io,
    inventory_comp: *const PlayerInventoryComponent,
    item_id: i32,
) void {
    var updates: std.ArrayList(pb.NormalItem) = .empty;
    updates.append(alloc.arena, .{
        .Id = item_id,
        .Count = inventory_comp.info.normalItemCount(item_id),
        .ExpireTime = 0,
    }) catch |err| {
        log.err("failed to build item update for {d}: {t}", .{ item_id, err });
        return;
    };
    txn.conn.push(alloc.gpa, io, pb.NormalItemUpdateNotify{
        .NormalItemList = updates,
        .NoTips = false,
    }) catch |err| {
        log.err("failed to push item update for {d}: {t}", .{ item_id, err });
    };
}

fn consumeInventoryItem(
    txn: anytype,
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    inventory_comp: *PlayerInventoryComponent,
    item_id: i32,
    count: i32,
) bool {
    if (item_id <= 0 or count <= 0) return true;
    if (inventory_comp.info.normalItemCount(item_id) < count) return false;
    const consumed = InventoryInfo.consumeNormalItem(&inventory_comp.info, alloc.gpa, item_id, count) catch |err| {
        log.err("failed to consume item {d}x{d}: {t}", .{ item_id, count, err });
        return false;
    };
    if (!consumed) return false;
    saveInventory(fs, alloc, inventory_comp);
    pushItemUpdate(txn, alloc, io, inventory_comp, item_id);
    return true;
}

const MoonConfig = struct {
    activity_id: i32,
    need_moon_num: i32,
    reward_id: i32,
    item_id: i32,
};

fn findMoonConfig(assets: *const Assets) ?MoonConfig {
    for (assets.tables.moon_phase_reward.items) |row| {
        if (row.ActivityId > 0 and assets.tables.activity.getDataById(row.ActivityId) != null) {
            return .{
                .activity_id = row.ActivityId,
                .need_moon_num = row.NeedMoonNum,
                .reward_id = row.Reward,
                .item_id = row.ItemId,
            };
        }
    }
    const moon_type = @intFromEnum(pb.ActivityType.MoonPhase);
    for (assets.tables.activity.items) |cfg| {
        if (cfg.HideActivity or cfg.Type != moon_type) continue;
        return .{
            .activity_id = cfg.Id,
            .need_moon_num = 7,
            .reward_id = 0,
            .item_id = 0,
        };
    }
    return null;
}

fn isMoonSelected(state: ActivityExtraInfo.MoonSignInState, moon_id: i32) bool {
    for (state.selected) |entry| {
        if (entry.moon_id == moon_id) return true;
    }
    return false;
}

const MoonLabels = struct {
    top: i32,
    bottom: i32,
};

fn pickMoonLabels(assets: *const Assets, moon_id: i32) MoonLabels {
    const ordinal: usize = @intCast(@mod(@max(moon_id - 1, 0), 10));
    var top: i32 = @intCast((ordinal * 2 % 20) + 1);
    var bottom: i32 = @intCast(((ordinal * 2 + 1) % 20) + 1);
    const labels = assets.tables.moon_label.items;
    if (labels.len != 0) {
        const first = labels[(ordinal * 2) % labels.len];
        const second = labels[(ordinal * 2 + 1) % labels.len];
        if (first.Id > 0) top = first.Id;
        if (second.Id > 0) bottom = second.Id;
    }
    return .{ .top = top, .bottom = bottom };
}

pub fn onMoonSignInRandomRequest(
    txn: *Transaction(pb.MoonSignInRandomRequest),
    activity_extra: *PlayerActivityExtraComponent,
    assets: *const Assets,
    inventory_comp: *PlayerInventoryComponent,
    basic_comp: *PlayerBasicComponent,
    fs: *FileSystem,
    alloc: mem.Alloc,
    io: std.Io,
) !void {
    const moon_cfg = findMoonConfig(assets) orelse {
        txn.respond(.{ .ErrorCode = .PhaseMoonCfgErr });
        return;
    };
    const state = ActivityExtraInfo.moonSignInState(activity_extra.info, moon_cfg.activity_id);
    var candidates: std.ArrayList(i32) = .empty;
    for (assets.tables.phase_of_moon.items) |row| {
        if (row.Id <= 0 or isMoonSelected(state, row.Id)) continue;
        try candidates.append(alloc.arena, row.Id);
    }
    if (candidates.items.len == 0 and assets.tables.phase_of_moon.items.len == 0) {
        var moon_id: i32 = 1;
        while (moon_id <= 10) : (moon_id += 1) {
            if (!isMoonSelected(state, moon_id)) try candidates.append(alloc.arena, moon_id);
        }
    }
    if (candidates.items.len == 0) {
        txn.respond(.{ .ErrorCode = .PhaseMoonRandomErr });
        return;
    }
    if (moon_cfg.item_id > 0 and inventory_comp.info.normalItemCount(moon_cfg.item_id) < 1) {
        txn.respond(.{ .ErrorCode = .PhaseMoonItemErr });
        return;
    }

    const seed = nowMillis(io);
    const chosen_moon = candidates.items[pickIndex(seed, activity_extra.player_id, candidates.items.len)];
    const labels = pickMoonLabels(assets, chosen_moon);

    const next = ActivityExtraInfo.withMoonSignInSelection(alloc.arena, activity_extra.info, moon_cfg.activity_id, .{
        .moon_id = chosen_moon,
        .label_top_id = labels.top,
        .label_bottom_id = labels.bottom,
    }) catch |err| {
        log.err("failed to prepare moon selection state for {d}: {t}", .{ activity_extra.player_id, err });
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };
    activity_extra.applyInfo(fs, alloc.gpa, alloc.arena, next) catch |err| {
        log.err("failed to save moon selection state for {d}: {t}", .{ activity_extra.player_id, err });
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };

    if (moon_cfg.item_id > 0) {
        if (!consumeInventoryItem(txn, alloc, io, fs, inventory_comp, moon_cfg.item_id, 1)) {
            log.warn("moon sign-in item {d} consume failed after state save for {d}", .{
                moon_cfg.item_id,
                activity_extra.player_id,
            });
        }
    }
    if (assets.tables.phase_of_moon.getDataById(chosen_moon)) |phase| {
        if (phase.Reward > 0 and hasRewardPackage(assets, phase.Reward)) {
            reward.grantReward(
                fs,
                txn.conn,
                io,
                alloc,
                assets,
                inventory_comp,
                basic_comp,
                phase.Reward,
            ) catch |err| {
                log.err("failed to grant moon phase {d} reward {d}: {t}", .{
                    chosen_moon,
                    phase.Reward,
                    err,
                });
            };
        }
    }

    txn.respond(.{
        .Moon = .{
            .MoonId = chosen_moon,
            .MoonLabelTopId = labels.top,
            .MoonLabelBottomId = labels.bottom,
        },
        .ErrorCode = .Success,
    });
}

pub fn onMoonSignInRewardRequest(
    txn: *Transaction(pb.MoonSignInRewardRequest),
    activity_extra: *PlayerActivityExtraComponent,
    assets: *const Assets,
    inventory_comp: *PlayerInventoryComponent,
    basic_comp: *PlayerBasicComponent,
    fs: *FileSystem,
    alloc: mem.Alloc,
    io: std.Io,
) !void {
    const moon_cfg = findMoonConfig(assets) orelse {
        txn.respond(.{ .ErrorCode = .MoonPhaseNoOpen });
        return;
    };
    const state = ActivityExtraInfo.moonSignInState(activity_extra.info, moon_cfg.activity_id);
    if (state.grand_reward) {
        txn.respond(.{ .ErrorCode = .Success });
        return;
    }
    const need_count: usize = if (moon_cfg.need_moon_num > 0) @intCast(moon_cfg.need_moon_num) else 0;
    if (state.selected.len < need_count) {
        txn.respond(.{ .ErrorCode = .ErrMoonTargetNoFinish });
        return;
    }
    if (!hasRewardPackage(assets, moon_cfg.reward_id)) {
        txn.respond(.{ .ErrorCode = .MoonPhaseRewardErr });
        return;
    }

    const next = ActivityExtraInfo.withMoonSignInGrandReward(
        alloc.arena,
        activity_extra.info,
        moon_cfg.activity_id,
    ) catch |err| {
        log.err("failed to prepare moon grand reward state for {d}: {t}", .{ activity_extra.player_id, err });
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };
    activity_extra.applyInfo(fs, alloc.gpa, alloc.arena, next) catch |err| {
        log.err("failed to save moon grand reward state for {d}: {t}", .{ activity_extra.player_id, err });
        txn.respond(.{ .ErrorCode = .InternalError });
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
        moon_cfg.reward_id,
    ) catch |err| {
        log.err("failed to grant moon grand reward {d}: {t}", .{ moon_cfg.reward_id, err });
    };
    txn.respond(.{ .ErrorCode = .Success });
}

fn pushWuWuTaskUpdate(txn: anytype, alloc: mem.Alloc, io: std.Io, task_id: i32) void {
    txn.conn.push(alloc.gpa, io, pb.WuWuLogisticsTaskUpdateNotify{
        .Task = .{
            .Id = task_id,
            .Current = 1,
            .Target = 1,
            .Status = .ConditionTaskTaken,
        },
    }) catch |err| {
        log.err("failed to push wuwu task update {d}: {t}", .{ task_id, err });
    };
}

pub fn onWuWuLogisticsTaskRewardRequest(
    txn: *Transaction(pb.WuWuLogisticsTaskRewardRequest),
    activity_extra: *PlayerActivityExtraComponent,
    assets: *const Assets,
    inventory_comp: *PlayerInventoryComponent,
    basic_comp: *PlayerBasicComponent,
    fs: *FileSystem,
    alloc: mem.Alloc,
    io: std.Io,
) !void {
    const requested = txn.message.TaskIds.items;
    if (requested.len == 0 or requested.len > 256) {
        txn.respond(.{ .ErrorCode = .RequestParamError });
        return;
    }

    var to_grant: std.ArrayList(i32) = .empty;
    var activity_id: i32 = 0;
    for (requested) |task_id| {
        const row = assets.tables.wuwu_week_task.getDataById(task_id) orelse {
            txn.respond(.{ .ErrorCode = .ActivityConfigNotFind });
            return;
        };
        if (row.ActivityId <= 0 or assets.tables.activity.getDataById(row.ActivityId) == null) {
            txn.respond(.{ .ErrorCode = .ActivityConfigNotFind });
            return;
        }
        if (activity_id == 0) {
            activity_id = row.ActivityId;
        } else if (activity_id != row.ActivityId) {
            txn.respond(.{ .ErrorCode = .RequestParamError });
            return;
        }
        if (ActivityExtraInfo.containsId(activity_extra.info.wuwu_claimed_task_ids, task_id)) continue;
        if (ActivityExtraInfo.containsId(to_grant.items, task_id)) continue;
        if (!hasRewardPackage(assets, row.DropId)) {
            txn.respond(.{ .ErrorCode = .InternalError });
            return;
        }
        try to_grant.append(alloc.arena, task_id);
    }

    if (to_grant.items.len == 0) {
        txn.respond(.{ .ErrorCode = .Success });
        return;
    }

    const next = ActivityExtraInfo.withWuwuTasksClaimed(
        alloc.arena,
        activity_extra.info,
        to_grant.items,
    ) catch |err| {
        log.err("failed to prepare wuwu task reward state: {t}", .{err});
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };
    activity_extra.applyInfo(fs, alloc.gpa, alloc.arena, next) catch |err| {
        log.err("failed to save wuwu task reward state for {d}: {t}", .{ activity_extra.player_id, err });
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };

    for (to_grant.items) |task_id| {
        const row = assets.tables.wuwu_week_task.getDataById(task_id) orelse continue;
        if (row.DropId > 0 and hasRewardPackage(assets, row.DropId)) {
            reward.grantReward(
                fs,
                txn.conn,
                io,
                alloc,
                assets,
                inventory_comp,
                basic_comp,
                row.DropId,
            ) catch |err| {
                log.err("failed to grant wuwu task {d} drop {d}: {t}", .{ task_id, row.DropId, err });
            };
        }
        pushWuWuTaskUpdate(txn, alloc, io, task_id);
    }

    txn.respond(.{ .ErrorCode = .Success });
}

pub fn onWuWuLogisticsPackageRewardRequest(
    txn: *Transaction(pb.WuWuLogisticsPackageRewardRequest),
    activity_extra: *PlayerActivityExtraComponent,
    assets: *const Assets,
    inventory_comp: *PlayerInventoryComponent,
    basic_comp: *PlayerBasicComponent,
    fs: *FileSystem,
    alloc: mem.Alloc,
    io: std.Io,
) !void {
    const package_id = txn.message.PackageId;
    const package_row = assets.tables.wuwu_task_package.getDataById(package_id) orelse {
        txn.respond(.{ .ErrorCode = .ActivityConfigNotFind });
        return;
    };
    if (ActivityExtraInfo.containsId(activity_extra.info.wuwu_claimed_package_ids, package_id)) {
        txn.respond(.{ .ErrorCode = .Success });
        return;
    }
    if (!hasRewardPackage(assets, package_row.DropId)) {
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    }

    const next = ActivityExtraInfo.withWuwuPackageClaimed(
        alloc.arena,
        activity_extra.info,
        package_id,
    ) catch |err| {
        log.err("failed to prepare wuwu package reward state: {t}", .{err});
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };
    activity_extra.applyInfo(fs, alloc.gpa, alloc.arena, next) catch |err| {
        log.err("failed to save wuwu package reward state for {d}: {t}", .{ activity_extra.player_id, err });
        txn.respond(.{ .ErrorCode = .InternalError });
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
        package_row.DropId,
    ) catch |err| {
        log.err("failed to grant wuwu package {d} drop {d}: {t}", .{ package_id, package_row.DropId, err });
    };
    txn.respond(.{ .ErrorCode = .Success });
}

fn findDailyActivityForTask(assets: *const Assets, task_id: i32) ?i32 {
    const activity_id = batch4_activity_helper.activeDailyActivityId(assets);
    if (activity_id == 0) return null;
    if (assets.tables.activity.getDataById(activity_id) == null) return null;
    const row = assets.tables.daily_adventure_activity.getDataById(activity_id) orelse return null;
    if (!ActivityExtraInfo.containsId(row.TaskList, task_id)) return null;
    return activity_id;
}

fn findDailyActivityForReward(assets: *const Assets, reward_id: i32) ?i32 {
    const activity_id = batch4_activity_helper.activeDailyActivityId(assets);
    if (activity_id == 0) return null;
    if (assets.tables.activity.getDataById(activity_id) == null) return null;
    const row = assets.tables.daily_adventure_activity.getDataById(activity_id) orelse return null;
    if (!ActivityExtraInfo.containsId(row.RewardList, reward_id)) return null;
    return activity_id;
}

fn pushDailyTaskList(
    txn: anytype,
    alloc: mem.Alloc,
    io: std.Io,
    activity_extra: *const PlayerActivityExtraComponent,
    assets: *const Assets,
    activity_id: i32,
    today: i64,
) void {
    const data = batch4_activity_helper.buildDailyAdventureData(
        alloc.arena,
        assets,
        activity_extra.info,
        activity_id,
        today,
    ) catch |err| {
        log.err("failed to build daily adventure task list for notify: {t}", .{err});
        return;
    };
    txn.conn.push(alloc.gpa, io, pb.DailyAdventureTaskListNotify{
        .Tasks = data.DailyAdventureActivityTasks,
        .ExtraFlag = false,
    }) catch |err| {
        log.err("failed to push daily adventure task list: {t}", .{err});
    };
}

pub fn onDailyAdventureTaskRewardRequest(
    txn: *Transaction(pb.DailyAdventureTaskRewardRequest),
    activity_extra: *PlayerActivityExtraComponent,
    assets: *const Assets,
    inventory_comp: *PlayerInventoryComponent,
    basic_comp: *PlayerBasicComponent,
    fs: *FileSystem,
    alloc: mem.Alloc,
    io: std.Io,
) !void {
    const task_id = txn.message.TaskId;
    const task_row = assets.tables.daily_adventure_task.getDataById(task_id) orelse {
        txn.respond(.{ .ErrorCode = .RequestParamError });
        return;
    };
    const activity_id = findDailyActivityForTask(assets, task_id) orelse {
        txn.respond(.{ .ErrorCode = .RequestParamError });
        return;
    };
    const today = DailyResetScheduler.dayIndex(nowSeconds(io));
    const state = ActivityExtraInfo.dailyAdventureState(activity_extra.info, today);
    if (ActivityExtraInfo.containsId(state.claimed_task_ids, task_id)) {
        txn.respond(.{ .ErrorCode = .Success });
        pushDailyTaskList(txn, alloc, io, activity_extra, assets, activity_id, today);
        return;
    }
    if (task_row.TaskReward.map.count() == 0) {
        txn.respond(.{ .ErrorCode = .RequestParamError });
        return;
    }

    const next = ActivityExtraInfo.withDailyAdventureTaskClaimed(
        alloc.arena,
        activity_extra.info,
        today,
        task_id,
    ) catch |err| {
        log.err("failed to prepare daily adventure task state: {t}", .{err});
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };
    activity_extra.applyInfo(fs, alloc.gpa, alloc.arena, next) catch |err| {
        log.err("failed to save daily adventure task state for {d}: {t}", .{ activity_extra.player_id, err });
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };

    var iterator = task_row.TaskReward.map.iterator();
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
            log.err("failed to grant daily adventure task {d} item {d}x{d}: {t}", .{
                task_id,
                item_id,
                count,
                err,
            });
        };
    }
    txn.respond(.{ .ErrorCode = .Success });
    pushDailyTaskList(txn, alloc, io, activity_extra, assets, activity_id, today);
}

pub fn onDailyAdventurePointRewardRequest(
    txn: *Transaction(pb.DailyAdventurePointRewardRequest),
    activity_extra: *PlayerActivityExtraComponent,
    assets: *const Assets,
    inventory_comp: *PlayerInventoryComponent,
    basic_comp: *PlayerBasicComponent,
    fs: *FileSystem,
    alloc: mem.Alloc,
    io: std.Io,
) !void {
    const reward_id = txn.message.RewardId;
    const point_row = assets.tables.daily_adventure_point.getDataById(reward_id) orelse {
        txn.respond(.{ .ErrorCode = .RequestParamError });
        return;
    };
    if (findDailyActivityForReward(assets, reward_id) == null) {
        txn.respond(.{ .ErrorCode = .RequestParamError });
        return;
    }
    const today = DailyResetScheduler.dayIndex(nowSeconds(io));
    const state = ActivityExtraInfo.dailyAdventureState(activity_extra.info, today);
    if (ActivityExtraInfo.containsId(state.claimed_point_ids, reward_id)) {
        txn.respond(.{ .ErrorCode = .Success });
        return;
    }
    const progress = inventory_comp.info.normalItemCount(daily_adventure_point_item_id);
    if (progress < point_row.NeedPt) {
        txn.respond(.{ .ErrorCode = .ErrDailyAdventureActivityPtEnough });
        return;
    }
    if (!hasRewardPackage(assets, point_row.Drop)) {
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    }

    const next = ActivityExtraInfo.withDailyAdventurePointClaimed(
        alloc.arena,
        activity_extra.info,
        today,
        reward_id,
    ) catch |err| {
        log.err("failed to prepare daily adventure point state: {t}", .{err});
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };
    activity_extra.applyInfo(fs, alloc.gpa, alloc.arena, next) catch |err| {
        log.err("failed to save daily adventure point state for {d}: {t}", .{ activity_extra.player_id, err });
        txn.respond(.{ .ErrorCode = .InternalError });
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
        point_row.Drop,
    ) catch |err| {
        log.err("failed to grant daily adventure point {d} drop {d}: {t}", .{ reward_id, point_row.Drop, err });
    };
    txn.respond(.{ .ErrorCode = .Success });
}

fn rejectMatchThreeComplete(txn: anytype, code: pb.ErrorCode) void {
    txn.respond(.{ .ErrorCode = code, .Success = false });
}

pub fn onMatchThreeStartRequest(
    txn: *Transaction(pb.MatchThreeStartRequest),
    activity_extra: *PlayerActivityExtraComponent,
    assets: *const Assets,
    fs: *FileSystem,
    alloc: mem.Alloc,
    io: std.Io,
) !void {
    const level_id = txn.message.LevelId;
    const role_id = txn.message.RoleId;
    const level_row = assets.tables.match_three_level.getDataById(level_id) orelse {
        txn.respond(.{ .ErrorCode = .ActivityConfigNotFind });
        return;
    };
    if (level_row.ActivityId <= 0 or assets.tables.activity.getDataById(level_row.ActivityId) == null) {
        txn.respond(.{ .ErrorCode = .ActivityConfigNotFind });
        return;
    }
    if (role_id < 0) {
        txn.respond(.{ .ErrorCode = .RequestParamError });
        return;
    }
    const session = std.fmt.allocPrint(alloc.arena, "mt3-{d}-{d}-{d}", .{
        activity_extra.player_id,
        level_id,
        nowMillis(io),
    }) catch |err| {
        log.err("failed to build match three session id: {t}", .{err});
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };
    const next = ActivityExtraInfo.withMatchThreeSession(
        alloc.arena,
        activity_extra.info,
        session,
        level_id,
        role_id,
    ) catch |err| {
        log.err("failed to prepare match three session state: {t}", .{err});
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };
    activity_extra.applyInfo(fs, alloc.gpa, alloc.arena, next) catch |err| {
        log.err("failed to save match three session for {d}: {t}", .{ activity_extra.player_id, err });
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };
    txn.respond(.{
        .SessionId = session,
        .ErrorCode = .Success,
    });
}

pub fn onMatchThreeCompleteRequest(
    txn: *Transaction(pb.MatchThreeCompleteRequest),
    activity_extra: *PlayerActivityExtraComponent,
    assets: *const Assets,
    inventory_comp: *PlayerInventoryComponent,
    basic_comp: *PlayerBasicComponent,
    fs: *FileSystem,
    alloc: mem.Alloc,
    io: std.Io,
) !void {
    const level_id = txn.message.LevelId;
    const level_row = assets.tables.match_three_level.getDataById(level_id) orelse {
        rejectMatchThreeComplete(txn, .ActivityConfigNotFind);
        return;
    };
    if (level_row.ActivityId <= 0 or assets.tables.activity.getDataById(level_row.ActivityId) == null) {
        rejectMatchThreeComplete(txn, .ActivityConfigNotFind);
        return;
    }
    if (txn.message.SessionId.len == 0 or
        !std.mem.eql(u8, activity_extra.info.match_three_session_id, txn.message.SessionId) or
        activity_extra.info.match_three_session_level != level_id)
    {
        rejectMatchThreeComplete(txn, .RequestParamError);
        return;
    }

    var score: i32 = 0;
    var clear_type2: i32 = 0;
    var clear_type3: i32 = 0;
    for (txn.message.ScoreMap.items, 0..) |entry, index| {
        if (entry.value < 0 or entry.key < 1 or entry.key > 3) {
            rejectMatchThreeComplete(txn, .ErrMatchThreeScoreInvalid);
            return;
        }
        for (txn.message.ScoreMap.items[0..index]) |previous| {
            if (previous.key == entry.key) {
                rejectMatchThreeComplete(txn, .ErrMatchThreeScoreInvalid);
                return;
            }
        }
        switch (entry.key) {
            1 => score = entry.value,
            2 => clear_type2 = entry.value,
            3 => clear_type3 = entry.value,
            else => unreachable,
        }
    }

    var valid_clear = false;
    var goals_checked = false;
    if (assets.tables.match_three_gameplay.getDataById(level_id)) |gameplay| {
        goals_checked = true;
        valid_clear = true;
        if (gameplay.Goal.len == 0) {
            valid_clear = score > 0;
        } else {
            var goal_check_failed = false;
            for (gameplay.Goal) |goal_id| {
                const goal = assets.tables.match_three_goal.getDataById(goal_id) orelse {
                    goal_check_failed = true;
                    break;
                };
                if (goal.Params.len == 0) {
                    goal_check_failed = true;
                    break;
                }
                const target = goal.Params[goal.Params.len - 1];
                const achieved: i32 = switch (goal.CondType) {
                    1 => score,
                    2 => clear_type2,
                    3 => clear_type3,
                    else => blk: {
                        goal_check_failed = true;
                        break :blk 0;
                    },
                };
                if (achieved < target) valid_clear = false;
            }
            if (goal_check_failed) goals_checked = false;
        }
    }
    if (!goals_checked) {
        log.warn("match three level {d} goal config missing; using score-only clear check", .{level_id});
        valid_clear = !level_row.EndLess or score > 0;
    }

    const old_progress = ActivityExtraInfo.matchThreeLevel(activity_extra.info, level_id);
    const new_first_pass = old_progress.first_pass or valid_clear;
    const grant_first_clear = !old_progress.first_pass and valid_clear and level_row.RewardDrop > 0;
    if (grant_first_clear and !hasRewardPackage(assets, level_row.RewardDrop)) {
        rejectMatchThreeComplete(txn, .InternalError);
        return;
    }
    const new_progress = ActivityExtraInfo.MatchThreeLevelProgress{
        .level_id = level_id,
        .first_pass = new_first_pass,
        .score = if (level_row.EndLess and valid_clear and score > old_progress.score) score else old_progress.score,
    };
    const next = ActivityExtraInfo.withMatchThreeComplete(
        alloc.arena,
        activity_extra.info,
        new_progress,
    ) catch |err| {
        log.err("failed to prepare match three complete state: {t}", .{err});
        rejectMatchThreeComplete(txn, .InternalError);
        return;
    };
    activity_extra.applyInfo(fs, alloc.gpa, alloc.arena, next) catch |err| {
        log.err("failed to save match three complete state for {d}: {t}", .{ activity_extra.player_id, err });
        rejectMatchThreeComplete(txn, .InternalError);
        return;
    };

    if (grant_first_clear) {
        reward.grantReward(
            fs,
            txn.conn,
            io,
            alloc,
            assets,
            inventory_comp,
            basic_comp,
            level_row.RewardDrop,
        ) catch |err| {
            log.err("failed to grant match three level {d} drop {d}: {t}", .{
                level_id,
                level_row.RewardDrop,
                err,
            });
        };
    }
    txn.respond(.{ .ErrorCode = .Success, .Success = valid_clear });
}

fn buildMapExploreStates(
    arena: std.mem.Allocator,
    assets: *const Assets,
    info: ActivityExtraInfo,
    activity_id: i32,
) !std.ArrayList(pb.MapEntry(i32, i32)) {
    var states: std.ArrayList(pb.MapEntry(i32, i32)) = .empty;
    for (assets.tables.explore_activity_task.items) |row| {
        if (row.ActivityId != activity_id or row.TaskId <= 0) continue;
        const claimed = ActivityExtraInfo.containsId(info.map_explore_claimed_task_ids, row.TaskId);
        try states.append(arena, .{
            .key = row.TaskId,
            .value = if (claimed) 2 else 1,
        });
    }
    return states;
}

fn pushMapExploreStates(
    txn: anytype,
    alloc: mem.Alloc,
    io: std.Io,
    activity_extra: *const PlayerActivityExtraComponent,
    assets: *const Assets,
    activity_id: i32,
) void {
    const states = buildMapExploreStates(alloc.arena, assets, activity_extra.info, activity_id) catch |err| {
        log.err("failed to build map explore states: {t}", .{err});
        return;
    };
    txn.conn.push(alloc.gpa, io, pb.MapExploreTaskStateNotify{
        .TaskStates = states,
    }) catch |err| {
        log.err("failed to push map explore task states: {t}", .{err});
    };
}

pub fn onMapExploreRewardRequest(
    txn: *Transaction(pb.MapExploreRewardRequest),
    activity_extra: *PlayerActivityExtraComponent,
    assets: *const Assets,
    inventory_comp: *PlayerInventoryComponent,
    basic_comp: *PlayerBasicComponent,
    fs: *FileSystem,
    alloc: mem.Alloc,
    io: std.Io,
) !void {
    const task_id = txn.message.TaskId;
    const task_row = assets.tables.explore_activity_task.getDataById(task_id) orelse {
        txn.respond(.{ .ErrorCode = .RequestParamError });
        return;
    };
    if (task_row.ActivityId <= 0 or assets.tables.activity.getDataById(task_row.ActivityId) == null) {
        txn.respond(.{ .ErrorCode = .ExploreActivityNoOpen });
        return;
    }
    if (task_row.ActivityId != batch4_activity_helper.activeMapExploreActivityId(assets)) {
        txn.respond(.{ .ErrorCode = .ExploreActivityNoOpen });
        return;
    }
    if (ActivityExtraInfo.containsId(activity_extra.info.map_explore_claimed_task_ids, task_id)) {
        txn.respond(.{ .ErrorCode = .Success });
        pushMapExploreStates(txn, alloc, io, activity_extra, assets, task_row.ActivityId);
        return;
    }
    if (!hasRewardPackage(assets, task_row.DropId)) {
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    }

    const next = ActivityExtraInfo.withMapExploreClaimed(
        alloc.arena,
        activity_extra.info,
        task_id,
    ) catch |err| {
        log.err("failed to prepare map explore state: {t}", .{err});
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };
    activity_extra.applyInfo(fs, alloc.gpa, alloc.arena, next) catch |err| {
        log.err("failed to save map explore state for {d}: {t}", .{ activity_extra.player_id, err });
        txn.respond(.{ .ErrorCode = .InternalError });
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
        task_row.DropId,
    ) catch |err| {
        log.err("failed to grant map explore task {d} drop {d}: {t}", .{ task_id, task_row.DropId, err });
    };
    txn.respond(.{ .ErrorCode = .Success });
    pushMapExploreStates(txn, alloc, io, activity_extra, assets, task_row.ActivityId);
}

fn pushTurntableTaskStates(
    txn: anytype,
    alloc: mem.Alloc,
    io: std.Io,
    activity_extra: *const PlayerActivityExtraComponent,
    assets: *const Assets,
    activity_id: i32,
    daily_waveplate_spent: i32,
    liveness_score: i32,
    today_index: i64,
) void {
    const data = batch4_activity_helper.buildTurntableData(
        alloc.arena,
        assets,
        activity_extra.info,
        activity_id,
        daily_waveplate_spent,
        liveness_score,
        today_index,
    ) catch |err| {
        log.err("failed to build turntable tasks for notify: {t}", .{err});
        return;
    };
    for (data.TurntableTasks.items) |task| {
        txn.conn.push(alloc.gpa, io, pb.TurntableTaskNotify{ .Task = task }) catch |err| {
            log.err("failed to push turntable task {d}: {t}", .{ task.Id, err });
        };
    }
}

/// Doc item 12: pays each of the three daily turntable tasks the moment its
/// condition holds, and latches the bit in the 3-bit mask so the 04:00 daily
/// reset is the only thing that lets it pay again. Called from the turntable
/// data build and from the daily reset push.
pub fn autoGrantTurntableDailies(
    txn_conn: anytype,
    alloc: mem.Alloc,
    io: std.Io,
    activity_extra: *PlayerActivityExtraComponent,
    assets: *const Assets,
    inventory_comp: *PlayerInventoryComponent,
    basic_comp: *PlayerBasicComponent,
    activity_id: i32,
    daily_waveplate_spent: i32,
    liveness_score: i32,
    today_index: i64,
    fs: *FileSystem,
) i32 {
    if (activity_id <= 0) return 0;
    if (assets.tables.turntable_info.getDataById(activity_id) == null) return 0;

    const state = ActivityExtraInfo.turntableState(activity_extra.info, activity_id);
    const mask = if (state.daily_claimed_day == today_index) state.daily_claimed_mask else 0;
    const ready = batch4_activity_helper.turntableDailyReady(
        daily_waveplate_spent,
        liveness_score,
        mask,
    );
    var new_mask = mask;
    var pending_drops: std.ArrayList(i32) = .empty;

    const daily_tasks = [_]struct { ready: bool, sort: i32, bit: i32 }{
        .{ .ready = ready.login, .sort = 1000, .bit = 0b001 },
        .{ .ready = ready.waveplate, .sort = 2000, .bit = 0b010 },
        .{ .ready = ready.liveness, .sort = 3000, .bit = 0b100 },
    };
    for (daily_tasks) |entry| {
        if (!entry.ready) continue;
        new_mask |= entry.bit;
        if (batch4_activity_helper.turntableDailyDropId(assets, activity_id, entry.sort)) |drop_id| {
            pending_drops.append(alloc.arena, drop_id) catch {};
        }
    }

    if (new_mask == state.daily_claimed_mask and state.daily_claimed_day == today_index) return 0;

    var next_state = state;
    next_state.daily_claimed_mask = new_mask;
    next_state.daily_claimed_day = today_index;
    const next_info = ActivityExtraInfo.withTurntableState(alloc.arena, activity_extra.info, next_state) catch {
        return 0;
    };
    activity_extra.applyInfo(fs, alloc.gpa, alloc.arena, next_info) catch |err| {
        // The mask is the idempotency latch: if it is not on disk, paying now
        // would pay again on the next build. Drop the drops instead.
        log.err("failed to save turntable daily mask for {d}: {t}", .{ activity_extra.player_id, err });
        return 0;
    };

    var paid: i32 = 0;
    for (pending_drops.items) |drop_id| {
        reward.grantReward(
            fs,
            txn_conn,
            io,
            alloc,
            assets,
            inventory_comp,
            basic_comp,
            drop_id,
        ) catch |err| {
            log.err("failed to auto-grant turntable daily drop {d} for {d}: {t}", .{
                drop_id,
                activity_extra.player_id,
                err,
            });
        };
        paid += 1;
    }
    return paid;
}



pub fn onTurntableRunRequest(
    txn: *Transaction(pb.TurntableRunRequest),
    activity_extra: *PlayerActivityExtraComponent,
    assets: *const Assets,
    inventory_comp: *PlayerInventoryComponent,
    basic_comp: *PlayerBasicComponent,
    reset_comp: *const PlayerResetComponent,
    liveness_comp: *const PlayerLivenessComponent,
    fs: *FileSystem,
    alloc: mem.Alloc,
    io: std.Io,
) !void {
    const activity_id = txn.message.ActivityId;
    const activity_cfg = assets.tables.activity.getDataById(activity_id) orelse {
        txn.respond(.{ .ErrorCode = .ErrTurntableConfigNotFound });
        return;
    };
    if (activity_cfg.Type != @intFromEnum(pb.ActivityType.TurnTableActivity)) {
        txn.respond(.{ .ErrorCode = .ErrTurntableConfigNotFound });
        return;
    }
    const info_row = assets.tables.turntable_info.getDataById(activity_id) orelse {
        txn.respond(.{ .ErrorCode = .ErrTurntableConfigNotFound });
        return;
    };
    const state = ActivityExtraInfo.turntableState(activity_extra.info, activity_id);
    if (state.is_all_finish) {
        txn.respond(.{ .ErrorCode = .ErrTurntableActivityIsFinish });
        return;
    }
    if (info_row.CostItemId > 0 and info_row.CostItemCount > 0 and
        inventory_comp.info.normalItemCount(info_row.CostItemId) < info_row.CostItemCount)
    {
        txn.respond(.{ .ErrorCode = .ErrItemNotEnough });
        return;
    }

    var group_id: i32 = state.group_id;
    var candidates: std.ArrayList(usize) = .empty;
    while (true) {
        candidates.clearRetainingCapacity();
        var found_group = false;
        for (assets.tables.turntable_awards.items, 0..) |award, index| {
            if (award.ActivityId != activity_id or award.GroupId != group_id) continue;
            found_group = true;
            if (ActivityExtraInfo.containsId(state.claimed_ids, award.Id)) continue;
            try candidates.append(alloc.arena, index);
        }
        if (found_group and candidates.items.len != 0) break;
        var next_group: ?i32 = null;
        for (assets.tables.turntable_awards.items) |award| {
            if (award.ActivityId != activity_id or award.GroupId <= group_id) continue;
            if (next_group == null or award.GroupId < next_group.?) next_group = award.GroupId;
        }
        if (next_group) |next_id| {
            group_id = next_id;
            continue;
        }
        var finish_state = state;
        finish_state.group_id = group_id;
        finish_state.is_all_finish = true;
        var next_finish = activity_extra.info;
        next_finish = ActivityExtraInfo.withTurntableState(alloc.arena, next_finish, finish_state) catch {
            txn.respond(.{ .ErrorCode = .ErrTurntableActivityIsFinish });
            return;
        };
        activity_extra.applyInfo(fs, alloc.gpa, alloc.arena, next_finish) catch {};
        txn.respond(.{ .ErrorCode = .ErrTurntableActivityIsFinish });
        return;
    }

    const seed = nowMillis(io);
    const chosen_index = candidates.items[pickIndex(seed, activity_extra.player_id, candidates.items.len)];
    const chosen = assets.tables.turntable_awards.items[chosen_index];

    var next_state = state;
    next_state.group_id = group_id;
    if (chosen.IsSpecial) {
        var claimed = state.claimed_ids;
        for (assets.tables.turntable_awards.items) |award| {
            if (award.ActivityId != activity_id or award.GroupId != chosen.GroupId) continue;
            claimed = try ActivityExtraInfo.appendUnique(alloc.arena, claimed, award.Id);
        }
        next_state.claimed_ids = claimed;
        next_state.group_id = chosen.GroupId + 1;
    } else {
        next_state.claimed_ids = try ActivityExtraInfo.appendUnique(alloc.arena, state.claimed_ids, chosen.Id);
    }

    var all_claimed = true;
    for (assets.tables.turntable_awards.items) |award| {
        if (award.ActivityId != activity_id) continue;
        if (award.GroupId < next_state.group_id) continue;
        if (ActivityExtraInfo.containsId(next_state.claimed_ids, award.Id)) continue;
        all_claimed = false;
        break;
    }
    next_state.is_all_finish = all_claimed;
    if (all_claimed) {
        var max_group: i32 = next_state.group_id;
        for (assets.tables.turntable_awards.items) |award| {
            if (award.ActivityId == activity_id and award.GroupId >= max_group) max_group = award.GroupId;
        }
        next_state.group_id = max_group;
    }

    var next_info = activity_extra.info;
    next_info = ActivityExtraInfo.withTurntableState(alloc.arena, next_info, next_state) catch |err| {
        log.err("failed to prepare turntable state: {t}", .{err});
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };
    activity_extra.applyInfo(fs, alloc.gpa, alloc.arena, next_info) catch |err| {
        log.err("failed to save turntable state for {d}: {t}", .{ activity_extra.player_id, err });
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };

    if (info_row.CostItemId > 0 and info_row.CostItemCount > 0) {
        if (!consumeInventoryItem(
            txn,
            alloc,
            io,
            fs,
            inventory_comp,
            info_row.CostItemId,
            info_row.CostItemCount,
        )) {
            log.warn("turntable cost item {d}x{d} consume failed after state save for {d}", .{
                info_row.CostItemId,
                info_row.CostItemCount,
                activity_extra.player_id,
            });
        }
    }

    var reward_map: std.ArrayList(pb.MapEntry(i32, i32)) = .empty;
    var reward_iterator = chosen.RewardItem.map.iterator();
    while (reward_iterator.next()) |entry| {
        const item_id = entry.key_ptr.*;
        const count = entry.value_ptr.*;
        if (item_id <= 0 or count <= 0) continue;
        try reward_map.append(alloc.arena, .{ .key = item_id, .value = count });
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
            log.err("failed to grant turntable award {d} item {d}x{d}: {t}", .{
                chosen.Id,
                item_id,
                count,
                err,
            });
        };
    }

    txn.respond(.{
        .ErrorCode = .Success,
        .Flag = false,
        .ResultId = chosen.Id,
        .RewardMap = reward_map,
    });
    const turntable_now = nowSeconds(io);
    const today_index = DailyResetScheduler.dayIndex(turntable_now);
    const daily_waveplate_spent: i32 = if (reset_comp.info.waveplate_spent_day == today_index)
        @max(reset_comp.info.waveplate_spent_today, 0)
    else
        0;
    const liveness_score: i32 = if (liveness_comp.info.last_reset_day == today_index)
        @max(liveness_comp.info.liveness_count, 0)
    else
        0;
    // Doc item 12: three daily turntable tasks auto-pay on condition; the
    // mask latches each one so it cannot pay twice before the next 04:00.
    _ = autoGrantTurntableDailies(
        txn.conn,
        alloc,
        io,
        activity_extra,
        assets,
        inventory_comp,
        basic_comp,
        activity_id,
        daily_waveplate_spent,
        liveness_score,
        today_index,
        fs,
    );
    pushTurntableTaskStates(
        txn,
        alloc,
        io,
        activity_extra,
        assets,
        activity_id,
        daily_waveplate_spent,
        liveness_score,
        today_index,
    );
}
