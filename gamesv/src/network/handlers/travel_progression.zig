// Travel progression: RoadBook (motorcycle tour), RealmBetween and MapTravel
// share one protocol shape and one table family, so they live in one file.
//
// Level-up economics, verified against the 4.0 assets and the 3.8 client's
// ActivityRoadBookData.CanTravelLevelUp:
//   * <config>.ExpItemId is a BAG item (67/81/26, ItemType 13 in ItemInfo);
//     it is never spent, it is the fingerprint the level gate compares against,
//   * <LevelExp> holds 11 rows L0..L10; NeedExp is the per-level cost and
//     travel.requiredExpForLevelUp(curLevel) sums Level <= curLevel, which is
//     exactly the client's AccumulateExp(cur) + TargetExp(cur),
//   * L10 is terminal (NeedExp=0, RewardDropId=0), so max_level=10 is the last
//     level a player can hold.
// Task rewards are the only source of that exp item: every <Task>Reward drop
// package contains it, so a task claim feeds the same bag count the level gate
// reads. Neither crate carries payload fields beyond task ids.
const std = @import("std");
const pb = @import("proto").pb;
const mem = @import("../../mem.zig");
const common = @import("common");
const file_util = @import("../../fs/file_util.zig");
const Assets = @import("../../data/Assets.zig");
const EventQueue = @import("../../logic/EventQueue.zig");
const Transaction = @import("../handlers.zig").Transaction;
const quest_reward = @import("../../logic/helpers/quest_reward.zig");
const travel = @import("../../logic/helpers/travel_activity.zig");
const truth = @import("../../logic/helpers/travel_task_truth.zig");
const teleport_unlock = @import("../../logic/helpers/teleport_unlock.zig");
const TeleportState = @import("../../fs/TeleportState.zig");
const ActivityExtraInfo = @import("../../fs/ActivityExtraInfo.zig");
const QuestInfo = @import("../../fs/QuestInfo.zig");
const PlayerQuestComponent = @import("../../logic/component/player/PlayerQuestComponent.zig");
const PlayerBasicComponent = @import("../../logic/component/player/PlayerBasicComponent.zig");
const PlayerInventoryComponent = @import("../../logic/component/player/PlayerInventoryComponent.zig");
const PlayerRoleComponent = @import("../../logic/component/player/PlayerRoleComponent.zig");
const PlayerWeaponComponent = @import("../../logic/component/player/PlayerWeaponComponent.zig");
const PlayerActivityExtraComponent = @import("../../logic/component/player/PlayerActivityExtraComponent.zig");
const FileSystem = common.FileSystem;

const log = std.log.scoped(.travel_activity);

fn activityIdOf(kind: travel.TravelKind) i32 {
    return switch (kind) {
        .realm_between => travel.realm_between_activity_id,
        .road_book => travel.road_book_activity_id,
        .map_travel => travel.map_travel_activity_id,
    };
}

/// Same precedence quest_conditions.itemCount uses: ids 1..4 are attribute
/// currencies, everything else is a normal bag item. The travel exp items
/// (67/81/26) are ItemType 13 and live in the bag, so normalItemCount answers
/// them directly -- exactly what the client's GetItemCountByConfigId reads.
fn itemCount(p: Payout, item_id: i32) i32 {
    const attrs = p.basic.info.attributes;
    return switch (item_id) {
        1 => attrs.exp,
        2 => attrs.coin,
        3 => attrs.cash_coin,
        4 => attrs.rare_coin,
        else => p.inventory.info.normalItemCount(item_id),
    };
}

/// Level-up + full-reward payout need the same players of components, so they
/// are passed as one record rather than as ten parameters on every crate.
const Payout = struct {
    alloc: mem.Alloc,
    fs: *FileSystem,
    assets: *const Assets,
    events: *EventQueue,
    quest: *PlayerQuestComponent,
    basic: *PlayerBasicComponent,
    inventory: *PlayerInventoryComponent,
    role: *PlayerRoleComponent,
    weapon: *PlayerWeaponComponent,
    activity_extra: *PlayerActivityExtraComponent,
};

/// Persist `next_info` in the same atomic reward batch as the payout. A crash
/// can then never pay a level the save does not record (or record one that was
/// never paid), because commitStage writes the extra save together with the
/// staged reward files and rolls every one back on failure.
fn commitWithState(p: Payout, stage: *quest_reward.Stage, next_info: ActivityExtraInfo) !void {
    const serialized = try file_util.serializeZon(p.alloc.arena, next_info);
    const extra_save: FileSystem.Save = .{
        .path = try std.fmt.allocPrint(p.alloc.arena, "player/{d}/{s}", .{
            p.activity_extra.player_id,
            ActivityExtraInfo.data_path,
        }),
        .content = serialized,
    };
    try quest_reward.commitStage(
        p.alloc,
        p.fs,
        p.assets,
        p.events,
        p.inventory,
        p.basic,
        p.role,
        p.weapon,
        stage,
        &.{extra_save},
    );
    // The batch is on disk; mirror it in memory so the live session and a
    // reload agree. prepareInfo parses the same bytes into an owned copy.
    const prepared = try p.activity_extra.prepareInfo(p.alloc.gpa, p.alloc.arena, next_info);
    p.activity_extra.adoptPrepared(p.alloc.gpa, prepared);
}

/// One level-up. Grants the level's RewardDropId and records level+1.
///
/// Gate, copied verbatim from the client's ActivityRoadBookData.CanTravelLevelUp:
///   AccumulateExp(level) + TargetExp(level) <= GetExpItemCount()
/// where GetExpItemCount is the live bag count of <config>.ExpItemId and
/// AccumulateExp is the sum of every NeedExp below the current level. The exp
/// item is never spent -- it is a progression fingerprint, so a level-up only
/// moves the recorded level forward.
fn levelUp(kind: travel.TravelKind, p: Payout) !pb.ErrorCode {
    const activity_id = activityIdOf(kind);
    const config = travel.getConfig(kind, p.assets, activity_id) orelse return .UnKnownError;
    const state = ActivityExtraInfo.themeTravelState(p.activity_extra.info, activity_id);
    if (state.level >= config.max_level) return .UnKnownError;
    if (config.exp_item_id <= 0) return .UnKnownError;

    const next_level = state.level + 1;
    // requiredExpForLevelUp takes the CURRENT level: it sums NeedExp over
    // rows with Level <= that level, which is exactly the client's
    // AccumulateExp(cur) + TargetExp(cur). Passing next_level would add one
    // extra NeedExp and lock every player out one level early.
    const req_exp = travel.requiredExpForLevelUp(kind, p.assets, activity_id, state.level) orelse return .UnKnownError;
    if (itemCount(p, config.exp_item_id) < req_exp) return .UnKnownError;

    const next_info = try travel.buildNextInfo(
        p.alloc.arena,
        p.activity_extra.info,
        activity_id,
        next_level,
        null,
        &.{},
        &.{},
    );

    var stage = try quest_reward.initStaged(p.alloc.gpa, p.inventory, p.basic);
    defer quest_reward.deinitStage(&stage, p.alloc.gpa);

    if (travel.levelUpRewardId(kind, p.assets, activity_id, next_level)) |reward_id| {
        if (reward_id != 0) _ = try quest_reward.grantStaged(
            p.alloc,
            p.fs,
            p.assets,
            p.events,
            p.role,
            p.weapon,
            &stage,
            reward_id,
        );
    }

    try commitWithState(p, &stage, next_info);
    return .Success;
}

/// The full-completion crate: pays config.FinalRewardId once every task of the
/// family is claimed. Same shape for the three families.
fn fullReward(kind: travel.TravelKind, p: Payout) !pb.ErrorCode {
    const activity_id = activityIdOf(kind);
    const config = travel.getConfig(kind, p.assets, activity_id) orelse return .UnKnownError;
    const state = ActivityExtraInfo.themeTravelState(p.activity_extra.info, activity_id);
    if (state.full_reward_received) return .UnKnownError;
    if (!travel.allTasksClaimedKind(kind, p.assets, activity_id, state)) return .UnKnownError;

    const next_info = try travel.buildNextInfo(
        p.alloc.arena,
        p.activity_extra.info,
        activity_id,
        null,
        true,
        &.{},
        &.{},
    );

    var stage = try quest_reward.initStaged(p.alloc.gpa, p.inventory, p.basic);
    defer quest_reward.deinitStage(&stage, p.alloc.gpa);
    if (config.final_reward_id != 0) _ = try quest_reward.grantStaged(
        p.alloc,
        p.fs,
        p.assets,
        p.events,
        p.role,
        p.weapon,
        &stage,
        config.final_reward_id,
    );

    try commitWithState(p, &stage, next_info);
    return .Success;
}

/// Claim N travel tasks in one transaction. All-or-nothing: the client marks
/// every requested id done on success and nothing on failure, so a partial
/// commit would desync it. Each id must belong to the family's task table and
/// not already be in claimed_tasks; its TaskReward package is what pays the
/// exp item the level gate later reads.
const Claimed = struct {
    code: pb.ErrorCode,
    /// Ids that were granted; only meaningful when code == .Success and the
    /// response message carries a task-id list.
    ids: std.ArrayList(i32) = .empty,
};

fn claimTasks(kind: travel.TravelKind, p: Payout, requested: []const i32) !Claimed {
    const arena = p.alloc.arena;
    var out: Claimed = .{ .code = .Success, .ids = .empty };
    const activity_id = activityIdOf(kind);
    const state = ActivityExtraInfo.themeTravelState(p.activity_extra.info, activity_id);
    if (requested.len == 0) {
        out.code = .UnKnownError;
        return out;
    }

    // Completion evidence lives in the beacon ledger and the quest engine.
    var tp_state = teleport_unlock.loadState(p.alloc.gpa, arena, p.fs, p.quest.player_id) catch TeleportState{};
    defer tp_state.deinit(p.alloc.gpa);

    var accepted: std.ArrayList(i32) = .empty;
    try accepted.ensureTotalCapacity(arena, requested.len);
    for (requested) |task_id| {
        // Reject any id the family never authored, and any repeat claim.
        if (travel.findTaskReward(kind, p.assets, activity_id, task_id) == null) {
            out.code = .UnKnownError;
            return out;
        }
        if (ActivityExtraInfo.containsId(state.claimed_tasks, task_id) or ActivityExtraInfo.containsId(accepted.items, task_id)) {
            out.code = .UnKnownError;
            return out;
        }
        // Gate only tasks whose truth the server can actually observe. A task
        // whose completion link points nowhere stays claimable: several of the
        // candidate quests have no StoryPlan entry, and gating on one of those
        // would lock its reward away forever.
        if (truth.gatingSource(p.assets, activity_id, task_id) != null and
            !truth.taskDone(p.assets, &p.quest.info, &tp_state, activity_id, task_id))
        {
            out.code = .UnKnownError;
            return out;
        }
        accepted.appendAssumeCapacity(task_id);
    }

    const next_info = try travel.buildNextInfo(
        arena,
        p.activity_extra.info,
        activity_id,
        null,
        null,
        accepted.items,
        &.{},
    );

    var stage = try quest_reward.initStaged(p.alloc.gpa, p.inventory, p.basic);
    defer quest_reward.deinitStage(&stage, p.alloc.gpa);
    for (accepted.items) |task_id| {
        const reward_id = travel.findTaskReward(kind, p.assets, activity_id, task_id) orelse continue;
        if (reward_id != 0) _ = try quest_reward.grantStaged(
            p.alloc,
            p.fs,
            p.assets,
            p.events,
            p.role,
            p.weapon,
            &stage,
            reward_id,
        );
    }

    try commitWithState(p, &stage, next_info);
    out.ids = accepted;
    return out;
}

// ---- RoadBook ------------------------------------------------------------

pub fn onRoadBookLevelUpRequest(
    txn: *Transaction(pb.RoadBookLevelUpRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    events: *EventQueue,
    basic: *PlayerBasicComponent,
    inventory: *PlayerInventoryComponent,
    role: *PlayerRoleComponent,
    weapon: *PlayerWeaponComponent,
    activity_extra: *PlayerActivityExtraComponent,
    quest: *PlayerQuestComponent,
) !void {
    _ = io;
    const code = levelUp(.road_book, .{
        .alloc = alloc,
        .fs = fs,
        .assets = assets,
        .events = events,
        .basic = basic,
        .inventory = inventory,
        .role = role,
        .weapon = weapon,
        .activity_extra = activity_extra,
        .quest = quest,
    }) catch |err| blk: {
        log.err("road book level up failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}

pub fn onRoadBookFullRewardRequest(
    txn: *Transaction(pb.RoadBookFullRewardRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    events: *EventQueue,
    basic: *PlayerBasicComponent,
    inventory: *PlayerInventoryComponent,
    role: *PlayerRoleComponent,
    weapon: *PlayerWeaponComponent,
    activity_extra: *PlayerActivityExtraComponent,
    quest: *PlayerQuestComponent,
) !void {
    _ = io;
    const code = fullReward(.road_book, .{
        .alloc = alloc,
        .fs = fs,
        .assets = assets,
        .events = events,
        .basic = basic,
        .inventory = inventory,
        .role = role,
        .weapon = weapon,
        .activity_extra = activity_extra,
        .quest = quest,
    }) catch |err| blk: {
        log.err("road book full reward failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}

// ---- RealmBetween -------------------------------------------------------

pub fn onRealmBetweenLevelUpRequest(
    txn: *Transaction(pb.RealmBetweenLevelUpRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    events: *EventQueue,
    basic: *PlayerBasicComponent,
    inventory: *PlayerInventoryComponent,
    role: *PlayerRoleComponent,
    weapon: *PlayerWeaponComponent,
    activity_extra: *PlayerActivityExtraComponent,
    quest: *PlayerQuestComponent,
) !void {
    _ = io;
    const code = levelUp(.realm_between, .{
        .alloc = alloc,
        .fs = fs,
        .assets = assets,
        .events = events,
        .basic = basic,
        .inventory = inventory,
        .role = role,
        .weapon = weapon,
        .activity_extra = activity_extra,
        .quest = quest,
    }) catch |err| blk: {
        log.err("realm between level up failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}

pub fn onRealmBetweenFullRewardRequest(
    txn: *Transaction(pb.RealmBetweenFullRewardRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    events: *EventQueue,
    basic: *PlayerBasicComponent,
    inventory: *PlayerInventoryComponent,
    role: *PlayerRoleComponent,
    weapon: *PlayerWeaponComponent,
    activity_extra: *PlayerActivityExtraComponent,
    quest: *PlayerQuestComponent,
) !void {
    _ = io;
    const code = fullReward(.realm_between, .{
        .alloc = alloc,
        .fs = fs,
        .assets = assets,
        .events = events,
        .basic = basic,
        .inventory = inventory,
        .role = role,
        .weapon = weapon,
        .activity_extra = activity_extra,
        .quest = quest,
    }) catch |err| blk: {
        log.err("realm between full reward failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}

// ---- MapTravel ---------------------------------------------------------

pub fn onMapTravelLevelUpRequest(
    txn: *Transaction(pb.MapTravelLevelUpRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    events: *EventQueue,
    basic: *PlayerBasicComponent,
    inventory: *PlayerInventoryComponent,
    role: *PlayerRoleComponent,
    weapon: *PlayerWeaponComponent,
    activity_extra: *PlayerActivityExtraComponent,
    quest: *PlayerQuestComponent,
) !void {
    _ = io;
    const code = levelUp(.map_travel, .{
        .alloc = alloc,
        .fs = fs,
        .assets = assets,
        .events = events,
        .basic = basic,
        .inventory = inventory,
        .role = role,
        .weapon = weapon,
        .activity_extra = activity_extra,
        .quest = quest,
    }) catch |err| blk: {
        log.err("map travel level up failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}

pub fn onMapTravelFullRewardRequest(
    txn: *Transaction(pb.MapTravelFullRewardRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    events: *EventQueue,
    basic: *PlayerBasicComponent,
    inventory: *PlayerInventoryComponent,
    role: *PlayerRoleComponent,
    weapon: *PlayerWeaponComponent,
    activity_extra: *PlayerActivityExtraComponent,
    quest: *PlayerQuestComponent,
) !void {
    _ = io;
    const code = fullReward(.map_travel, .{
        .alloc = alloc,
        .fs = fs,
        .assets = assets,
        .events = events,
        .basic = basic,
        .inventory = inventory,
        .role = role,
        .weapon = weapon,
        .activity_extra = activity_extra,
        .quest = quest,
    }) catch |err| blk: {
        log.err("map travel full reward failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}

// ---- Task rewards -------------------------------------------------------

pub fn onRoadBookTaskRewardRequest(
    txn: *Transaction(pb.RoadBookTaskRewardRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    events: *EventQueue,
    basic: *PlayerBasicComponent,
    inventory: *PlayerInventoryComponent,
    role: *PlayerRoleComponent,
    weapon: *PlayerWeaponComponent,
    activity_extra: *PlayerActivityExtraComponent,
    quest: *PlayerQuestComponent,
) !void {
    _ = io;
    const p: Payout = .{
        .alloc = alloc,
        .fs = fs,
        .assets = assets,
        .events = events,
        .basic = basic,
        .inventory = inventory,
        .role = role,
        .weapon = weapon,
        .activity_extra = activity_extra,
        .quest = quest,
    };
    const res = claimTasks(.road_book, p, txn.message.TaskIds.items) catch |err| blk: {
        log.err("road book task reward failed: {t}", .{err});
        break :blk Claimed{ .code = .InternalError };
    };
    txn.respond(.{ .ErrorCode = res.code, .TaskIds = res.ids });
}

pub fn onRealmBetweenTaskRewardRequest(
    txn: *Transaction(pb.RealmBetweenTaskRewardRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    events: *EventQueue,
    basic: *PlayerBasicComponent,
    inventory: *PlayerInventoryComponent,
    role: *PlayerRoleComponent,
    weapon: *PlayerWeaponComponent,
    activity_extra: *PlayerActivityExtraComponent,
    quest: *PlayerQuestComponent,
) !void {
    _ = io;
    const p: Payout = .{
        .alloc = alloc,
        .fs = fs,
        .assets = assets,
        .events = events,
        .basic = basic,
        .inventory = inventory,
        .role = role,
        .weapon = weapon,
        .activity_extra = activity_extra,
        .quest = quest,
    };
    const res = claimTasks(.realm_between, p, txn.message.TaskIds.items) catch |err| blk: {
        log.err("realm between task reward failed: {t}", .{err});
        break :blk Claimed{ .code = .InternalError };
    };
    txn.respond(.{ .ErrorCode = res.code, .TaskIds = res.ids });
}

/// Single-id form. Its response carries only ErrorCode, so the client learns
/// which id was granted from the notify each family already sends on claim.
pub fn onMapTravelTaskRewardRequest(
    txn: *Transaction(pb.MapTravelTaskRewardRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    events: *EventQueue,
    basic: *PlayerBasicComponent,
    inventory: *PlayerInventoryComponent,
    role: *PlayerRoleComponent,
    weapon: *PlayerWeaponComponent,
    activity_extra: *PlayerActivityExtraComponent,
    quest: *PlayerQuestComponent,
) !void {
    _ = io;
    const p: Payout = .{
        .alloc = alloc,
        .fs = fs,
        .assets = assets,
        .events = events,
        .basic = basic,
        .inventory = inventory,
        .role = role,
        .weapon = weapon,
        .activity_extra = activity_extra,
        .quest = quest,
    };
    const res = claimTasks(.map_travel, p, &.{txn.message.TaskId}) catch |err| blk: {
        log.err("map travel task reward failed: {t}", .{err});
        break :blk Claimed{ .code = .InternalError };
    };
    txn.respond(.{ .ErrorCode = res.code });
}

pub fn onMulMapTravelTaskRewardRequest(
    txn: *Transaction(pb.MulMapTravelTaskRewardRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    events: *EventQueue,
    basic: *PlayerBasicComponent,
    inventory: *PlayerInventoryComponent,
    role: *PlayerRoleComponent,
    weapon: *PlayerWeaponComponent,
    activity_extra: *PlayerActivityExtraComponent,
    quest: *PlayerQuestComponent,
) !void {
    _ = io;
    const p: Payout = .{
        .alloc = alloc,
        .fs = fs,
        .assets = assets,
        .events = events,
        .basic = basic,
        .inventory = inventory,
        .role = role,
        .weapon = weapon,
        .activity_extra = activity_extra,
        .quest = quest,
    };
    const res = claimTasks(.map_travel, p, txn.message.TaskId.items) catch |err| blk: {
        log.err("map travel multi task reward failed: {t}", .{err});
        break :blk Claimed{ .code = .InternalError };
    };
    txn.respond(.{ .ErrorCode = res.code, .TaskId = res.ids });
}
