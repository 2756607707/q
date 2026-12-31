const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const mem = @import("../../mem.zig");
const Transaction = @import("../handlers.zig").Transaction;
const Assets = @import("../../data/Assets.zig");
const FileSystem = common.FileSystem;
const EventQueue = @import("../../logic/EventQueue.zig");
const PlayerBasicComponent = @import("../../logic/component/player/PlayerBasicComponent.zig");
const PlayerInventoryComponent = @import("../../logic/component/player/PlayerInventoryComponent.zig");
const PlayerRoleComponent = @import("../../logic/component/player/PlayerRoleComponent.zig");
const PlayerWeaponComponent = @import("../../logic/component/player/PlayerWeaponComponent.zig");
const PlayerEchoComponent = @import("../../logic/component/player/PlayerEchoComponent.zig");
const PlayerQuestComponent = @import("../../logic/component/player/PlayerQuestComponent.zig");
const PlayerSideQuestComponent = @import("../../logic/component/player/PlayerSideQuestComponent.zig");
const simple_activity2 = @import("../../logic/helpers/simple_activity2.zig");
const activity_leftover_l1 = @import("../../logic/helpers/activity_leftover_l1.zig");
const activity_heavy_h2 = @import("../../logic/helpers/activity_heavy_h2.zig");
const activity_new40 = @import("../../logic/helpers/activity_new40.zig");
const activity_mid_m4 = @import("../../logic/helpers/activity_mid_m4_logic.zig");
const PlayerActivityExtraComponent = @import("../../logic/component/player/PlayerActivityExtraComponent.zig");
const PlayerDungeonComponent = @import("../../logic/component/player/PlayerDungeonComponent.zig");
const activity_heavy_h3 = @import("../../logic/helpers/activity_heavy_h3.zig");
const ActivityExtraInfo = @import("../../fs/ActivityExtraInfo.zig");
const DailyResetScheduler = @import("../../logic/schedulers/DailyResetScheduler.zig");
const batch4_activity = @import("../../logic/helpers/batch4_activity.zig");
const activity_reward = @import("../../logic/helpers/activity_reward.zig");
const reward_mod = @import("../../logic/helpers/reward.zig");
const log_capture = @import("../../log_capture.zig");

fn makeCtx(
    txn: anytype,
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
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
) simple_activity2.Ctx {
    return .{
        .alloc = alloc,
        .io = io,
        .fs = fs,
        .assets = assets,
        .events = events,
        .conn = txn.conn,
        .player_id = basic_comp.player_id,
        .basic_comp = basic_comp,
        .inventory_comp = inventory_comp,
        .role_comp = role_comp,
        .weapon_comp = weapon_comp,
        .echo_comp = echo_comp,
        .quest_comp = quest_comp,
        .side_quest_comp = side_quest_comp,
    };
}

pub fn onBeginnerBookRequest(
    txn: *Transaction(pb.BeginnerBookRequest),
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
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
) !void {
    const ctx = makeCtx(
        txn,
        alloc,
        io,
        fs,
        assets,
        events,
        basic_comp,
        inventory_comp,
        role_comp,
        weapon_comp,
        echo_comp,
        quest_comp,
        side_quest_comp,
    );
    const infos = simple_activity2.handleBeginnerBook(ctx, txn.message.TargetIds.items) catch |err| blk: {
        log_capture.err(.activity_extra40, "failed to handle beginner book: {t}", .{err});
        break :blk std.ArrayList(pb.ActPb_eBs).empty;
    };
    txn.respond(.{ .Infos = infos });
}

pub fn onTowerGuideInfoRequest(
    txn: *Transaction(pb.TowerGuideInfoRequest),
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
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
) !void {
    const ctx = makeCtx(
        txn,
        alloc,
        io,
        fs,
        assets,
        events,
        basic_comp,
        inventory_comp,
        role_comp,
        weapon_comp,
        echo_comp,
        quest_comp,
        side_quest_comp,
    );
    const difficulties = activity_leftover_l1.towerGuideRewarded(ctx, 0) catch |err| blk: {
        log_capture.err(.activity_extra40, "tower guide rewarded list failed: {t}", .{err});
        break :blk std.ArrayList(i32).empty;
    };
    txn.respond(.{ .Difficulties = difficulties });
}

pub fn onTowerGuideClaimRequest(
    txn: *Transaction(pb.TowerGuideClaimRequest),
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
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
) !void {
    const ctx = makeCtx(
        txn,
        alloc,
        io,
        fs,
        assets,
        events,
        basic_comp,
        inventory_comp,
        role_comp,
        weapon_comp,
        echo_comp,
        quest_comp,
        side_quest_comp,
    );
    const code = activity_leftover_l1.claimTowerGuide(ctx, 0, txn.message.Difficulty) catch |err| blk: {
        log_capture.err(.activity_extra40, "tower guide claim failed {d}: {t}", .{ txn.message.Difficulty, err });
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}

pub fn onRiskHarvestInstRewardRequest(
    txn: *Transaction(pb.RiskHarvestInstRewardRequest),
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
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
) !void {
    const ctx = makeCtx(
        txn,
        alloc,
        io,
        fs,
        assets,
        events,
        basic_comp,
        inventory_comp,
        role_comp,
        weapon_comp,
        echo_comp,
        quest_comp,
        side_quest_comp,
    );
    const code = activity_heavy_h2.riskHarvestClaimInst(ctx, 0, txn.message.Id) catch |err| blk: {
        log_capture.err(.activity_extra40, "risk harvest inst claim failed {d}: {t}", .{ txn.message.Id, err });
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}

pub fn onRiskHarvestStarRewardRequest(
    txn: *Transaction(pb.RiskHarvestStarRewardRequest),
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
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
) !void {
    const ctx = makeCtx(
        txn,
        alloc,
        io,
        fs,
        assets,
        events,
        basic_comp,
        inventory_comp,
        role_comp,
        weapon_comp,
        echo_comp,
        quest_comp,
        side_quest_comp,
    );
    const code = activity_heavy_h2.riskHarvestClaimStar(ctx, 0, txn.message.Id, txn.message.Index) catch |err| blk: {
        log_capture.err(.activity_extra40, "risk harvest star claim failed {d}/{d}: {t}", .{ txn.message.Id, txn.message.Index, err });
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}

pub fn onRiskHarvestScoreRewardRequest(
    txn: *Transaction(pb.RiskHarvestScoreRewardRequest),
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
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
) !void {
    const ctx = makeCtx(
        txn,
        alloc,
        io,
        fs,
        assets,
        events,
        basic_comp,
        inventory_comp,
        role_comp,
        weapon_comp,
        echo_comp,
        quest_comp,
        side_quest_comp,
    );
    const code = activity_heavy_h2.riskHarvestClaimScore(ctx, 0, txn.message.Id) catch |err| blk: {
        log_capture.err(.activity_extra40, "risk harvest score claim failed {d}: {t}", .{ txn.message.Id, err });
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}

pub fn onRiskHarvestSettleRequest(
    txn: *Transaction(pb.RiskHarvestSettleRequest),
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
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
) !void {
    const ctx = makeCtx(
        txn,
        alloc,
        io,
        fs,
        assets,
        events,
        basic_comp,
        inventory_comp,
        role_comp,
        weapon_comp,
        echo_comp,
        quest_comp,
        side_quest_comp,
    );
    const code = activity_heavy_h2.riskHarvestSettle(ctx, 0) catch |err| blk: {
        log_capture.err(.activity_extra40, "risk harvest settle failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}

pub fn onMowTowerLevelsRewardRequest(
    txn: *Transaction(pb.MowTowerLevelsRewardRequest),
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
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
) !void {
    const ctx = makeCtx(
        txn,
        alloc,
        io,
        fs,
        assets,
        events,
        basic_comp,
        inventory_comp,
        role_comp,
        weapon_comp,
        echo_comp,
        quest_comp,
        side_quest_comp,
    );
    const code = activity_mid_m4.mowTowerClaim(ctx, txn.message.RewardId) catch |err| blk: {
        log_capture.err(.activity_extra40, "mow tower reward claim failed {d}: {t}", .{ txn.message.RewardId, err });
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}

pub fn onMowTowerSettlementRequest(
    txn: *Transaction(pb.MowTowerSettlementRequest),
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
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
) !void {
    const ctx = makeCtx(
        txn,
        alloc,
        io,
        fs,
        assets,
        events,
        basic_comp,
        inventory_comp,
        role_comp,
        weapon_comp,
        echo_comp,
        quest_comp,
        side_quest_comp,
    );
    const code = activity_mid_m4.mowTowerSettle(ctx) catch |err| blk: {
        log_capture.err(.activity_extra40, "mow tower settlement failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}

// NOTE: there is deliberately no handler for `MechaSyncSubmitRequest` any more.
// The 3.8 protocol had a client-side "submit score" request, but the 4.0 schema
// has no such message: MechaSync scores are computed from the settle flow
// (MechaSyncSettleRequest 21335 / MechaSyncSettleNotify 23807), and msg_id
// 16069 now belongs to WeatherControlUnlockNotify. Keeping the old handler
// would decode that weather push into the mecha fields and read garbage, so it
// was removed; activity_new40.recordMechaSyncScore stays for the settle path.

pub fn onMechaSyncTaskRewardRequest(
    txn: *Transaction(pb.MechaSyncTaskRewardRequest),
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
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
) !void {
    const ctx = makeCtx(
        txn,
        alloc,
        io,
        fs,
        assets,
        events,
        basic_comp,
        inventory_comp,
        role_comp,
        weapon_comp,
        echo_comp,
        quest_comp,
        side_quest_comp,
    );
    const code = activity_new40.claimMechaSyncTaskReward(ctx, txn.message.ActivityId, txn.message.TaskId) catch |err| blk: {
        log_capture.err(.activity_extra40, "mecha sync task reward failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}

fn pushDailyTaskUpdate(
    txn: anytype,
    alloc: mem.Alloc,
    io: std.Io,
    activity_extra: *const PlayerActivityExtraComponent,
    assets: *const Assets,
    activity_id: i32,
    today: i64,
) void {
    const data = batch4_activity.buildDailyAdventureData(
        alloc.arena,
        assets,
        activity_extra.info,
        activity_id,
        today,
    ) catch |err| {
        log_capture.err(.activity_extra40, "failed to build daily adventure task list for notify: {t}", .{err});
        return;
    };
    txn.conn.push(alloc.gpa, io, pb.DailyAdventureTaskUpdateNotify{
        .DailyAdventureActivityTasks = data.DailyAdventureActivityTasks,
        .ResetDaily = false,
    }) catch |err| {
        log_capture.err(.activity_extra40, "failed to push daily adventure task update: {t}", .{err});
    };
}

pub fn onDailyAdventureTaskRewardRequest(
    txn: *Transaction(pb.DailyAdventureTaskRewardRequest),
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
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
    activity_extra: *PlayerActivityExtraComponent,
) !void {
    const task_id = txn.message.Id;
    const task_row = assets.tables.daily_adventure_task.getDataById(task_id) orelse {
        txn.respond(.{ .ErrorCode = .RequestParamError });
        return;
    };
    const activity_id = batch4_activity.findDailyActivityForTask(assets, task_id) orelse {
        txn.respond(.{ .ErrorCode = .RequestParamError });
        return;
    };
    const today = DailyResetScheduler.dayIndex(simple_activity2.nowSeconds(io));
    const state = ActivityExtraInfo.dailyAdventureState(activity_extra.info, today);
    if (ActivityExtraInfo.containsId(state.claimed_task_ids, task_id)) {
        txn.respond(.{ .ErrorCode = .Success });
        pushDailyTaskUpdate(txn, alloc, io, activity_extra, assets, activity_id, today);
        return;
    }

    var grants: std.ArrayList(activity_reward.ItemGrant) = .empty;
    var iterator = task_row.TaskReward.map.iterator();
    while (iterator.next()) |entry| {
        const item_id = entry.key_ptr.*;
        const count = entry.value_ptr.*;
        if (item_id <= 0 or count <= 0) continue;
        try grants.append(alloc.arena, .{ .id = item_id, .count = count });
    }
    if (grants.items.len == 0) {
        txn.respond(.{ .ErrorCode = .RequestParamError });
        return;
    }

    const next = ActivityExtraInfo.withDailyAdventureTaskClaimed(
        alloc.arena,
        activity_extra.info,
        today,
        task_id,
    ) catch |err| {
        log_capture.err(.activity_extra40, "failed to prepare daily adventure task state: {t}", .{err});
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };
    const prepared = activity_extra.prepareInfo(alloc.gpa, alloc.arena, next) catch |err| {
        log_capture.err(.activity_extra40, "failed to serialize daily adventure task state: {t}", .{err});
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };
    const extra_saves = [_]FileSystem.Save{.{ .path = prepared.path, .content = prepared.serialized }};
    const ctx = makeCtx(
        txn,
        alloc,
        io,
        fs,
        assets,
        events,
        basic_comp,
        inventory_comp,
        role_comp,
        weapon_comp,
        echo_comp,
        quest_comp,
        side_quest_comp,
    );
    _ = activity_reward.grantItemsWithSaves(ctx.reward(), grants.items, &extra_saves) catch |err| {
        PlayerActivityExtraComponent.discardPrepared(prepared, alloc.gpa);
        log_capture.err(.activity_extra40, "failed to commit daily adventure task {d} reward: {t}", .{ task_id, err });
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };
    activity_extra.adoptPrepared(alloc.gpa, prepared);
    txn.respond(.{ .ErrorCode = .Success });
    pushDailyTaskUpdate(txn, alloc, io, activity_extra, assets, activity_id, today);
}

pub fn onDailyAdventurePtRewardRequest(
    txn: *Transaction(pb.DailyAdventurePtRewardRequest),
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
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
    activity_extra: *PlayerActivityExtraComponent,
) !void {
    const reward_id = txn.message.Id;
    const point_row = assets.tables.daily_adventure_point.getDataById(reward_id) orelse {
        txn.respond(.{ .ErrorCode = .RequestParamError });
        return;
    };
    if (batch4_activity.findDailyActivityForReward(assets, reward_id) == null) {
        txn.respond(.{ .ErrorCode = .RequestParamError });
        return;
    }
    const today = DailyResetScheduler.dayIndex(simple_activity2.nowSeconds(io));
    const state = ActivityExtraInfo.dailyAdventureState(activity_extra.info, today);
    if (ActivityExtraInfo.containsId(state.claimed_point_ids, reward_id)) {
        txn.respond(.{ .ErrorCode = .Success });
        return;
    }
    const progress = inventory_comp.info.normalItemCount(batch4_activity.daily_adventure_point_item_id);
    if (progress < point_row.NeedPt) {
        txn.respond(.{ .ErrorCode = .ErrDailyAdventureActivityPtEnough });
        return;
    }
    if (!reward_mod.hasResolvableItems(assets, point_row.Drop)) {
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    }

    const next = ActivityExtraInfo.withDailyAdventurePointClaimed(
        alloc.arena,
        activity_extra.info,
        today,
        reward_id,
    ) catch |err| {
        log_capture.err(.activity_extra40, "failed to prepare daily adventure point state: {t}", .{err});
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };
    const prepared = activity_extra.prepareInfo(alloc.gpa, alloc.arena, next) catch |err| {
        log_capture.err(.activity_extra40, "failed to serialize daily adventure point state: {t}", .{err});
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };
    const extra_saves = [_]FileSystem.Save{.{ .path = prepared.path, .content = prepared.serialized }};
    const ctx = makeCtx(
        txn,
        alloc,
        io,
        fs,
        assets,
        events,
        basic_comp,
        inventory_comp,
        role_comp,
        weapon_comp,
        echo_comp,
        quest_comp,
        side_quest_comp,
    );
    _ = activity_reward.grantDropWithSaves(ctx.reward(), point_row.Drop, &extra_saves) catch |err| {
        PlayerActivityExtraComponent.discardPrepared(prepared, alloc.gpa);
        log_capture.err(.activity_extra40, "failed to commit daily adventure point {d} drop {d}: {t}", .{
            reward_id,
            point_row.Drop,
            err,
        });
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };
    activity_extra.adoptPrepared(alloc.gpa, prepared);
    txn.respond(.{ .ErrorCode = .Success });
}

fn pushAdventureChapterUpdate(
    txn: anytype,
    alloc: mem.Alloc,
    io: std.Io,
    assets: *const Assets,
    fs: *FileSystem,
    player_id: i32,
    activity_id: i32,
) void {
    const chapters = simple_activity2.refreshAdventureChapters(
        alloc.arena,
        assets,
        fs,
        player_id,
        activity_id,
    ) catch |err| {
        log_capture.err(.activity_extra40, "failed to refresh adventure chapters: {t}", .{err});
        return;
    };
    txn.conn.push(alloc.gpa, io, pb.NewbieAdventureTaskUpdateNotify{
        .ActivityId = activity_id,
        .Chapter = chapters,
    }) catch |err| {
        log_capture.err(.activity_extra40, "failed to push newbie adventure update: {t}", .{err});
    };
}

pub fn onNewbieAdventureChapterDropRequest(
    txn: *Transaction(pb.NewbieAdventureChapterDropRequest),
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
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
) !void {
    const ctx = makeCtx(
        txn,
        alloc,
        io,
        fs,
        assets,
        events,
        basic_comp,
        inventory_comp,
        role_comp,
        weapon_comp,
        echo_comp,
        quest_comp,
        side_quest_comp,
    );
    const activity_id = txn.message.ActivityId;
    const code = simple_activity2.claimNewbieAdventureChapter(ctx, activity_id, txn.message.ChapterId) catch |err| blk: {
        log_capture.err(.activity_extra40, "failed to claim newbie adventure chapter {d}: {t}", .{ txn.message.ChapterId, err });
        break :blk pb.ErrorCode.InternalError;
    };
    if (code == .Success) pushAdventureChapterUpdate(txn, alloc, io, assets, fs, basic_comp.player_id, activity_id);
    txn.respond(.{ .ErrorCode = code });
}

pub fn onNewbieAdventureRoleRewardRequest(
    txn: *Transaction(pb.NewbieAdventureRoleRewardRequest),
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
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
) !void {
    const ctx = makeCtx(
        txn,
        alloc,
        io,
        fs,
        assets,
        events,
        basic_comp,
        inventory_comp,
        role_comp,
        weapon_comp,
        echo_comp,
        quest_comp,
        side_quest_comp,
    );
    const activity_id = txn.message.ActivityId;
    const code = simple_activity2.selectNewbieAdventureRole(
        ctx,
        activity_id,
        txn.message.ChapterId,
        txn.message.RoleId,
    ) catch |err| blk: {
        log_capture.err(.activity_extra40, "failed to select newbie adventure role {d}: {t}", .{ txn.message.RoleId, err });
        break :blk pb.ErrorCode.InternalError;
    };
    if (code == .Success) pushAdventureChapterUpdate(txn, alloc, io, assets, fs, basic_comp.player_id, activity_id);
    txn.respond(.{ .ErrorCode = code });
}

pub fn onNewbieAdventureTaskRewardRequest(
    txn: *Transaction(pb.NewbieAdventureTaskRewardRequest),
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
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
) !void {
    const ctx = makeCtx(
        txn,
        alloc,
        io,
        fs,
        assets,
        events,
        basic_comp,
        inventory_comp,
        role_comp,
        weapon_comp,
        echo_comp,
        quest_comp,
        side_quest_comp,
    );
    const activity_id = txn.message.ActivityId;
    const code = simple_activity2.claimNewbieAdventureTasks(ctx, activity_id, txn.message.TaskIds.items) catch |err| blk: {
        log_capture.err(.activity_extra40, "failed to claim newbie adventure tasks: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    if (code == .Success) pushAdventureChapterUpdate(txn, alloc, io, assets, fs, basic_comp.player_id, activity_id);
    txn.respond(.{ .ErrorCode = code });
}

fn respondBossRushCode(txn: anytype, code: pb.ErrorCode) void {
    txn.respond(.{ .ErrorCode = code });
}

pub fn onBossRushClaimRewardRequest(
    txn: *Transaction(pb.BossRushClaimRewardRequest),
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
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
) !void {
    const ctx = makeCtx(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp);
    const kind = txn.message.RewardType orelse .Level;
    const code = switch (kind) {
        .Level => activity_mid_m4.bossRushClaimLevelReward(ctx, txn.message.RewardId, 0) catch |err| blk: {
            std.log.scoped(.activity_extra40).err("boss rush level claim failed: {t}", .{err});
            break :blk pb.ErrorCode.InternalError;
        },
        .Score => activity_mid_m4.bossRushClaimScoreReward(ctx, txn.message.ActivityId, txn.message.RewardId) catch |err| blk: {
            std.log.scoped(.activity_extra40).err("boss rush score claim failed: {t}", .{err});
            break :blk pb.ErrorCode.InternalError;
        },
    };
    respondBossRushCode(txn, code);
}

pub fn onBossRushBatchClaimRewardRequest(
    txn: *Transaction(pb.BossRushBatchClaimRewardRequest),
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
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
) !void {
    const ctx = makeCtx(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp);
    const code = activity_mid_m4.bossRushClaimTasks(ctx, txn.message.ActivityId, txn.message.TaskRewardIds.items) catch |err| blk: {
        std.log.scoped(.activity_extra40).err("boss rush task claim failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    respondBossRushCode(txn, code);
}

pub fn onBossRushChooseBuffRequest(
    txn: *Transaction(pb.BossRushChooseBuffRequest),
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
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
) !void {
    // 4.0 BossRushChooseBuffRequest carries no index field; the in-game pick is
    // the offer slot the client last surfaced. Without a slot it cannot be
    // matched to config, so answer Success as the earlier no-op path did.
    _ = .{ alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp };
    _ = txn.message;
    respondBossRushCode(txn, pb.ErrorCode.Success);
}

pub fn onBossRushSettlementRequest(
    txn: *Transaction(pb.BossRushSettlementRequest),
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
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
) !void {
    const ctx = makeCtx(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp);
    const code = activity_mid_m4.bossRushSettle(ctx) catch |err| blk: {
        std.log.scoped(.activity_extra40).err("boss rush settle failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    respondBossRushCode(txn, code);
}

pub fn onBossRushLevelScoreRewardRequest(
    txn: *Transaction(pb.BossRushLevelScoreRewardRequest),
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
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
) !void {
    const ctx = makeCtx(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp);
    const code = activity_mid_m4.bossRushClaimScoreReward(ctx, txn.message.BossRushActivityId, txn.message.Index) catch |err| blk: {
        std.log.scoped(.activity_extra40).err("boss rush level score reward failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    // This response spells its code field Error, not ErrorCode.
    txn.respond(.{ .Error = code });
}

pub fn onBossRushTaskRewardRequest(
    txn: *Transaction(pb.BossRushTaskRewardRequest),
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
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
) !void {
    const ctx = makeCtx(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp);
    const activity_id = activity_mid_m4.bossRushActivityId(assets);
    var ids = [1]i32{txn.message.TaskId};
    const code = activity_mid_m4.bossRushClaimTasks(ctx, activity_id, ids[0..]) catch |err| blk: {
        std.log.scoped(.activity_extra40).err("boss rush task reward failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    respondBossRushCode(txn, code);
}

pub fn onBossRushBuffChooseResultRequest(
    txn: *Transaction(pb.BossRushBuffChooseResultRequest),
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
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
    dungeon_comp: *const PlayerDungeonComponent,
) !void {
    const ctx = makeCtx(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp);
    var ctx2 = ctx;
    ctx2.dungeon_comp = dungeon_comp;
    // The real in-run pick: unlike BossRushChooseBuffRequest this carries an
    // Index that matches the live level offer list.
    const code = activity_mid_m4.bossRushChooseBuff(ctx2, txn.message.Index) catch |err| blk: {
        std.log.scoped(.activity_extra40).err("boss rush buff choose failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    respondBossRushCode(txn, code);
}

pub fn onPinballQuitRequest(
    txn: *Transaction(pb.PinballQuitRequest),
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
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
    dungeon_comp: *const PlayerDungeonComponent,
) !void {
    const ctx = makeCtx(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp);
    var ctx2 = ctx;
    ctx2.dungeon_comp = dungeon_comp;
    const code = activity_heavy_h3.pinballQuit(ctx2, txn.message.Payload) catch |err| blk: {
        std.log.scoped(.activity_extra40).err("pinball quit failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrCode = code });
}
