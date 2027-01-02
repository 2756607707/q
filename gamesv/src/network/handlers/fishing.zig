const std = @import("std");
const pb = @import("proto").pb;
const mem = @import("../../mem.zig");
const common = @import("common");
const Assets = @import("../../data/Assets.zig");
const Transaction = @import("../handlers.zig").Transaction;
const PlayerBasicComponent = @import("../../logic/component/player/PlayerBasicComponent.zig");
const PlayerInventoryComponent = @import("../../logic/component/player/PlayerInventoryComponent.zig");
const PlayerQuestComponent = @import("../../logic/component/player/PlayerQuestComponent.zig");
const PlayerSideQuestComponent = @import("../../logic/component/player/PlayerSideQuestComponent.zig");
const PlayerEchoComponent = @import("../../logic/component/player/PlayerEchoComponent.zig");
const PlayerShopComponent = @import("../../logic/component/player/PlayerShopComponent.zig");
const PlayerDungeonComponent = @import("../../logic/component/player/PlayerDungeonComponent.zig");
const PlayerWorldComponent = @import("../../logic/component/player/PlayerWorldComponent.zig");
const PlayerGuideComponent = @import("../../logic/component/player/PlayerGuideComponent.zig");
const condition_eval = @import("../../logic/helpers/condition_eval.zig");

fn conditionSatisfied(ctx: condition_eval.Ctx, condition_id: i32) bool {
    if (condition_id == 0) return true;
    if (ctx.assets.tables.condition_group.getDataById(condition_id) != null) {
        return condition_eval.evaluateGroup(ctx, condition_id);
    }
    return condition_eval.evaluateCondition(ctx, condition_id, 0);
}

fn rewardTargetProgress(assets: *const Assets, condition_group_id: i32) i32 {
    const group = assets.tables.condition_group.getDataById(condition_group_id) orelse return 1;
    for (group.GroupId) |condition_id| {
        const condition = assets.tables.condition.getDataById(condition_id) orelse continue;
        return @max(condition.NeedNum, 1);
    }
    return 1;
}

// The handbook row renders "Current/Target" (FishingHandBookRewardItem.Refresh)
// and every shipped FishingIllustratedReward group is a single condition whose
// NeedNum is the real target (rep level 3/6/9/12, N fish discovered). So
// `Current` has to be that condition's own counter - the reputation level or
// the discovered-fish count - not a 0/1 "met" flag, or every row reads "0/1".
fn rewardCurrentProgress(ctx: condition_eval.Ctx, condition_group_id: i32) i32 {
    const group = ctx.assets.tables.condition_group.getDataById(condition_group_id) orelse return 0;
    if (group.Relation != 0 or group.GroupId.len != 1) return 0;
    const condition_id = group.GroupId[0];
    const condition = ctx.assets.tables.condition.getDataById(condition_id) orelse return 0;
    const h1 = @import("../../logic/helpers/activity_heavy_h1_logic.zig");
    if (std.mem.eql(u8, condition.Type, "FishingReputationLevel")) {
        // The authored target is a LEVEL, so the displayed counter is the level.
        const count = h1.fishingReputationCount(ctx.assets, ctx.inventory_comp);
        return h1.fishingReputationLevelByCount(ctx.assets, count);
    }
    if (std.mem.eql(u8, condition.Type, "FishingIllustrated")) {
        const params = condition.LimitParams;
        const category = condition_eval.paramInt(params, "Category") orelse -1;
        const cup = condition_eval.paramInt(params, "Cup") orelse -1;
        const info = ctx.activity_info orelse return 0;
        return h1.fishingIllustratedDiscovered(ctx.assets, info.*, category, cup);
    }
    // Anything else keeps the coarse "met or not" reading.
    if (conditionSatisfied(ctx, condition_id)) return @max(condition.NeedNum, 1);
    return 0;
}

pub fn onFishingDataRequest(
    txn: *Transaction(pb.FishingInfoRequest),
    alloc: mem.Alloc,
    fs: *common.FileSystem,
    assets: *const Assets,
    basic_comp: *const PlayerBasicComponent,
    inventory_comp: *const PlayerInventoryComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
    echo_comp: *const PlayerEchoComponent,
    shop_comp: *const PlayerShopComponent,
    dungeon_comp: *const PlayerDungeonComponent,
    world_comp: *const PlayerWorldComponent,
    guide_comp: *const PlayerGuideComponent,
) !void {
    const ctx: condition_eval.Ctx = .{
        .assets = assets,
        .basic_comp = basic_comp,
        .inventory_comp = inventory_comp,
        .quest_comp = quest_comp,
        .side_quest_comp = side_quest_comp,
        .echo_comp = echo_comp,
        .shop_comp = shop_comp,
        .dungeon_comp = dungeon_comp,
        .world_comp = world_comp,
        .guide_comp = guide_comp,
    };

    // Levels live in the activity-progress file under activity 103700001,
    // group 3104, keyed by tech id — the same store fishingTechLevelUp writes.
    // A PreNode==0 node starts at level 1, so a brand-new angler must report
    // the levels UpgradeFishingTech can actually raise next.
    const h1 = @import("../../logic/helpers/activity_heavy_h1_logic.zig");
    const simple2 = @import("../../logic/helpers/simple_activity2.zig");
    const act_id = h1.fishingActivityForCondition(assets);
    var progress = simple2.loadInfo(fs, alloc.arena, basic_comp.player_id);
    const data_path = @import("../../fs/ActivityProgressInfo.zig").data_path;
    const progress_path = std.fmt.allocPrint(alloc.arena, "player/{d}/{s}", .{ basic_comp.player_id, data_path }) catch null;

    var techs: std.ArrayList(pb.FishingTechInfo) = .empty;
    for (assets.tables.fishing_tech.items) |tech| {
        const stored = simple2.getValue(progress, act_id, h1.group_tech_level, tech.Id);
        const level: i32 = if (stored > 0) @intCast(stored) else if (tech.PreNode == 0) 1 else 0;
        if (stored <= 0 and level > 0) {
            // Materialize the free root level so every later read agrees.
            progress = @import("../../logic/helpers/activity_progress.zig").set(alloc.arena, progress, act_id, h1.group_tech_level, tech.Id, level) catch progress;
        }
        // The client's own predicates: GetFishingTechUnlock(node) is
        // "UnlockCondition met AND level > 0", and GetNodePreNodeUnlock(node)
        // follows PreNode through the same predicate. CanUnlock therefore means
        // "the prerequisite is already unlocked", not "this node is unlockable".
        const can_unlock = if (tech.PreNode > 0)
            simple2.getValue(progress, act_id, h1.group_tech_level, tech.PreNode) > 0
        else
            conditionSatisfied(ctx, tech.UnlockCondition);
        try techs.append(alloc.arena, .{
            .NodeId = tech.Id,
            .Level = level,
            .CanUnlock = can_unlock,
        });
    }
    if (progress_path) |path| {
        const comp_util = @import("../../logic/component/comp_util.zig");
        comp_util.saveStruct(fs, progress, path, alloc.arena) catch |err| {
            std.log.scoped(.fishing).warn("failed to persist fishing tech roots: {t}", .{err});
        };
    }

    // HD-18: every new angler starts at Port of Riccioli (PortId=1) with the
    // Pequod (SkinId=1); other ports unlock through their conditions.
    var unlock_ports: std.ArrayList(i32) = .empty;
    try unlock_ports.append(alloc.arena, 1);
    for (assets.tables.fishing_port.items) |port| {
        if (port.Id == 1) continue;
        if (conditionSatisfied(ctx, port.UnlockCondition)) {
            try unlock_ports.append(alloc.arena, port.Id);
        }
    }

    var skin_id: i32 = 0;
    for (assets.tables.fishing_ship_skin.items) |skin| {
        if (skin_id == 0 or skin.Id < skin_id) skin_id = skin.Id;
    }
    // The sailing/fix/skin/dock writers keep five keys in the same progress
    // file; the panel must reflect them or sailing and skin changes are
    // invisible despite answering Success.
    const stored_skin: i32 = @intCast(std.math.clamp(simple2.getValue(progress, act_id, 3103, h1.meta_ship_skin), 0, std.math.maxInt(i32)));
    if (stored_skin > 0 and assets.tables.fishing_ship_skin.getDataById(stored_skin) != null) {
        skin_id = stored_skin;
    }
    const is_sailing = simple2.getValue(progress, act_id, 3103, h1.meta_ship_is_sailing) > 0;
    const stored_dock: i32 = @intCast(std.math.clamp(simple2.getValue(progress, act_id, 3103, h1.meta_dock_id), 0, std.math.maxInt(i32)));
    const port_id: i32 = if (stored_dock > 0) stored_dock else 1;
    const sail_time = simple2.getValue(progress, act_id, 3103, h1.meta_ship_sail_time);

    var rewarded: std.ArrayList(pb.FishingIllustratedRewardInfo) = .empty;
    for (assets.tables.fishing_illustrated_reward.items) |reward| {
        const finished = reward.ConditionGroup <= 0 or condition_eval.evaluateGroup(ctx, reward.ConditionGroup);
        const taken = simple2.getValue(progress, act_id, h1.group_illustrated_claimed, reward.Id) > 0;
        try rewarded.append(alloc.arena, .{
            .Id = reward.Id,
            .Current = rewardCurrentProgress(ctx, reward.ConditionGroup),
            .Target = rewardTargetProgress(assets, reward.ConditionGroup),
            .IsFinished = finished,
            .IsTaken = taken,
        });
    }

    // The handbook list is the only source the client has for its species
    // grid: without it every one of the 72 fish renders as uncaught. Size
    // bounds come from the authored SizeWeight bands (first band's min, last
    // band's max).
    var illustrated: std.ArrayList(pb.OneFishingIllustratedData) = .empty;
    for (assets.tables.fishing_item.items) |fish_row| {
        const discovered = simple2.getValue(progress, act_id, h1.group_illustrated_discovered, fish_row.Id) > 0;
        if (!discovered) continue;
        var min_size: i32 = 0;
        var max_size: i32 = 0;
        for (fish_row.SizeWeight) |band| {
            if (band.ArrayInt.len < 3) continue;
            if (min_size == 0 or band.ArrayInt[0] < min_size) min_size = band.ArrayInt[0];
            if (band.ArrayInt[1] > max_size) max_size = band.ArrayInt[1];
        }
        try illustrated.append(alloc.arena, .{
            .Id = fish_row.Id,
            .MaxSize = max_size,
            .MinSize = min_size,
        });
    }

    txn.respond(.{ .FishingInfo = .{
        .FishingTech = techs,
        .ShipInfo = .{
            .SkinId = skin_id,
            .SailingTime = sail_time,
            .IsSailing = is_sailing,
            .CabinInfo = .{},
            .EntityId = 0,
            .IsInPort = !is_sailing,
            .PortId = port_id,
            .LastPortId = port_id,
        },
        .IllustratedInfo = .{
            .IllustratedList = illustrated,
            .RewardedId = rewarded,
            .UnlockDetections = .empty,
        },
        .UnlockPortId = unlock_ports,
        // No shipped table defines a base refresh ratio: FishingManualRefresh
        // only prices the explicit refresh.  EntrustRefreshRatio is a runtime
        // meter, and 100 is full.  Sending anything less would silently
        // throttle a player who has not spent any refresh yet.
        .EntrustRefreshRatio = 100,
    } });
}

// ---- action handlers (the UI's 9 fishing requests) ----------------------

fn makeActionCtx(
    txn: anytype,
    alloc: mem.Alloc,
    io: std.Io,
    fs: *common.FileSystem,
    assets: *const Assets,
    events: *@import("../../logic/EventQueue.zig"),
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    role_comp: *@import("../../logic/component/player/PlayerRoleComponent.zig"),
    weapon_comp: *@import("../../logic/component/player/PlayerWeaponComponent.zig"),
    echo_comp: *PlayerEchoComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
) @import("../../logic/helpers/simple_activity2.zig").Ctx {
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

/// Push the current ship state after any write that changes it, so the
/// panel reflects sailing / fixing / skin changes without a full re-fetch.
fn pushShipInfoUpdate(
    txn: anytype,
    alloc: mem.Alloc,
    io: std.Io,
    fs: *common.FileSystem,
    assets: *const Assets,
    player_id: i32,
) void {
    const h1 = @import("../../logic/helpers/activity_heavy_h1_logic.zig");
    const simple2 = @import("../../logic/helpers/simple_activity2.zig");
    const act_id = h1.fishingActivityForCondition(assets);
    const info = simple2.loadInfo(fs, alloc.arena, player_id);
    var skin_id: i32 = 0;
    for (assets.tables.fishing_ship_skin.items) |skin| {
        if (skin_id == 0 or skin.Id < skin_id) skin_id = skin.Id;
    }
    const stored_skin: i32 = @intCast(std.math.clamp(simple2.getValue(info, act_id, h1.group_fishing_meta, h1.meta_ship_skin), 0, std.math.maxInt(i32)));
    if (stored_skin > 0 and assets.tables.fishing_ship_skin.getDataById(stored_skin) != null) skin_id = stored_skin;
    const is_sailing = simple2.getValue(info, act_id, h1.group_fishing_meta, h1.meta_ship_is_sailing) > 0;
    const stored_dock: i32 = @intCast(std.math.clamp(simple2.getValue(info, act_id, h1.group_fishing_meta, h1.meta_dock_id), 0, std.math.maxInt(i32)));
    const port_id: i32 = if (stored_dock > 0) stored_dock else 1;
    txn.conn.push(alloc.gpa, io, pb.FishingShipInfoUpdateNotify{ .ShipInfo = .{
        .SkinId = skin_id,
        .SailingTime = simple2.getValue(info, act_id, h1.group_fishing_meta, h1.meta_ship_sail_time),
        .IsSailing = is_sailing,
        .CabinInfo = .{},
        .EntityId = 0,
        .IsInPort = !is_sailing,
        .PortId = port_id,
        .LastPortId = port_id,
    } }) catch |err| std.log.scoped(.fishing).warn("ship info notify failed: {t}", .{err});
}

fn respondCode(txn: anytype, code: pb.ErrorCode) void {
    txn.respond(.{ .ErrorCode = code });
}

pub fn onFishingEntrustAcceptRequest(
    txn: *Transaction(pb.FishingEntrustAcceptRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *common.FileSystem,
    assets: *const Assets,
    events: *@import("../../logic/EventQueue.zig"),
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    role_comp: *@import("../../logic/component/player/PlayerRoleComponent.zig"),
    weapon_comp: *@import("../../logic/component/player/PlayerWeaponComponent.zig"),
    echo_comp: *PlayerEchoComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
) !void {
    const ctx = makeActionCtx(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp);
    const h1 = @import("../../logic/helpers/activity_heavy_h1_logic.zig");
    const code = h1.fishingEntrustAccept(ctx, txn.message.EntrustId, txn.message.Accept) catch |err| blk: {
        std.log.scoped(.fishing).err("entrust accept failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    respondCode(txn, code);
}

pub fn onFishingActivityLimitRewardRequest(
    txn: *Transaction(pb.FishingActivityLimitRewardRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *common.FileSystem,
    assets: *const Assets,
    events: *@import("../../logic/EventQueue.zig"),
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    role_comp: *@import("../../logic/component/player/PlayerRoleComponent.zig"),
    weapon_comp: *@import("../../logic/component/player/PlayerWeaponComponent.zig"),
    echo_comp: *PlayerEchoComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
) !void {
    const ctx = makeActionCtx(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp);
    const h1 = @import("../../logic/helpers/activity_heavy_h1_logic.zig");
    const code = h1.fishingClaimLimitTask(ctx, txn.message.TaskId) catch |err| blk: {
        std.log.scoped(.fishing).err("limit reward claim failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    respondCode(txn, code);
}

pub fn onFishingActivityMilestoneRewardRequest(
    txn: *Transaction(pb.FishingActivityMilestoneRewardRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *common.FileSystem,
    assets: *const Assets,
    events: *@import("../../logic/EventQueue.zig"),
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    role_comp: *@import("../../logic/component/player/PlayerRoleComponent.zig"),
    weapon_comp: *@import("../../logic/component/player/PlayerWeaponComponent.zig"),
    echo_comp: *PlayerEchoComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
) !void {
    const ctx = makeActionCtx(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp);
    const h1 = @import("../../logic/helpers/activity_heavy_h1_logic.zig");
    const code = h1.fishingClaimMilestones(ctx, txn.message.ActivityId, txn.message.MilestoneId.items) catch |err| blk: {
        std.log.scoped(.fishing).err("milestone reward claim failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    respondCode(txn, code);
}

pub fn onFishingIllustratedRewardRequest(
    txn: *Transaction(pb.FishingIllustratedRewardRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *common.FileSystem,
    assets: *const Assets,
    events: *@import("../../logic/EventQueue.zig"),
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    role_comp: *@import("../../logic/component/player/PlayerRoleComponent.zig"),
    weapon_comp: *@import("../../logic/component/player/PlayerWeaponComponent.zig"),
    echo_comp: *PlayerEchoComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
) !void {
    const ctx = makeActionCtx(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp);
    const h1 = @import("../../logic/helpers/activity_heavy_h1_logic.zig");
    const ids = [_]i32{txn.message.RewardId};
    const out = h1.fishingClaimIllustrated(ctx, &ids) catch |err| blk: {
        std.log.scoped(.fishing).err("illustrated reward failed: {t}", .{err});
        break :blk h1.ClaimIdsResult{ .code = pb.ErrorCode.InternalError, .ids = std.ArrayList(i32).empty };
    };
    respondCode(txn, out.code);
}

pub fn onMulFishingIllustratedRewardRequest(
    txn: *Transaction(pb.MulFishingIllustratedRewardRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *common.FileSystem,
    assets: *const Assets,
    events: *@import("../../logic/EventQueue.zig"),
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    role_comp: *@import("../../logic/component/player/PlayerRoleComponent.zig"),
    weapon_comp: *@import("../../logic/component/player/PlayerWeaponComponent.zig"),
    echo_comp: *PlayerEchoComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
) !void {
    const ctx = makeActionCtx(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp);
    const h1 = @import("../../logic/helpers/activity_heavy_h1_logic.zig");
    const out = h1.fishingClaimIllustrated(ctx, txn.message.RewardId.items) catch |err| blk: {
        std.log.scoped(.fishing).err("mul illustrated reward failed: {t}", .{err});
        break :blk h1.ClaimIdsResult{ .code = pb.ErrorCode.InternalError, .ids = std.ArrayList(i32).empty };
    };
    txn.respond(.{ .ErrorCode = out.code, .RewardId = out.ids });
}

pub fn onFishingQuickSellRequest(
    txn: *Transaction(pb.FishingQuickSellRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *common.FileSystem,
    assets: *const Assets,
    events: *@import("../../logic/EventQueue.zig"),
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    role_comp: *@import("../../logic/component/player/PlayerRoleComponent.zig"),
    weapon_comp: *@import("../../logic/component/player/PlayerWeaponComponent.zig"),
    echo_comp: *PlayerEchoComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
) !void {
    const ctx = makeActionCtx(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp);
    const h1 = @import("../../logic/helpers/activity_heavy_h1_logic.zig");
    const code = h1.fishingQuickSell(ctx) catch |err| blk: {
        std.log.scoped(.fishing).err("quick sell failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    respondCode(txn, code);
}

pub fn onFishingSailingRequest(
    txn: *Transaction(pb.FishingSailingRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *common.FileSystem,
    assets: *const Assets,
    events: *@import("../../logic/EventQueue.zig"),
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    role_comp: *@import("../../logic/component/player/PlayerRoleComponent.zig"),
    weapon_comp: *@import("../../logic/component/player/PlayerWeaponComponent.zig"),
    echo_comp: *PlayerEchoComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
) !void {
    const ctx = makeActionCtx(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp);
    const h1 = @import("../../logic/helpers/activity_heavy_h1_logic.zig");
    const code = h1.fishingSailing(ctx, txn.message.Fix, txn.message.PortId) catch |err| blk: {
        std.log.scoped(.fishing).err("sailing failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    if (code == .Success) pushShipInfoUpdate(txn, alloc, io, fs, assets, basic_comp.player_id);
    respondCode(txn, code);
}

pub fn onFishingSellRequest(
    txn: *Transaction(pb.FishingSellRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *common.FileSystem,
    assets: *const Assets,
    events: *@import("../../logic/EventQueue.zig"),
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    role_comp: *@import("../../logic/component/player/PlayerRoleComponent.zig"),
    weapon_comp: *@import("../../logic/component/player/PlayerWeaponComponent.zig"),
    echo_comp: *PlayerEchoComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
) !void {
    const ctx = makeActionCtx(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp);
    const h1 = @import("../../logic/helpers/activity_heavy_h1_logic.zig");
    const code = h1.fishingSell(ctx, txn.message.IncrIds.items) catch |err| blk: {
        std.log.scoped(.fishing).err("sell failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    respondCode(txn, code);
}

pub fn onFishingShipFixRequest(
    txn: *Transaction(pb.FishingShipFixRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *common.FileSystem,
    assets: *const Assets,
    events: *@import("../../logic/EventQueue.zig"),
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    role_comp: *@import("../../logic/component/player/PlayerRoleComponent.zig"),
    weapon_comp: *@import("../../logic/component/player/PlayerWeaponComponent.zig"),
    echo_comp: *PlayerEchoComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
) !void {
    const ctx = makeActionCtx(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp);
    const h1 = @import("../../logic/helpers/activity_heavy_h1_logic.zig");
    const code = h1.fishingShipFix(ctx) catch |err| blk: {
        std.log.scoped(.fishing).err("ship fix failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    if (code == .Success) pushShipInfoUpdate(txn, alloc, io, fs, assets, basic_comp.player_id);
    respondCode(txn, code);
}

pub fn onFishingShipSkinChangeRequest(
    txn: *Transaction(pb.FishingShipSkinChangeRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *common.FileSystem,
    assets: *const Assets,
    events: *@import("../../logic/EventQueue.zig"),
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    role_comp: *@import("../../logic/component/player/PlayerRoleComponent.zig"),
    weapon_comp: *@import("../../logic/component/player/PlayerWeaponComponent.zig"),
    echo_comp: *PlayerEchoComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
) !void {
    const ctx = makeActionCtx(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp);
    const h1 = @import("../../logic/helpers/activity_heavy_h1_logic.zig");
    const code = h1.fishingChangeSkin(ctx, txn.message.SkinId, txn.message.PortId) catch |err| blk: {
        std.log.scoped(.fishing).err("skin change failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    if (code == .Success) pushShipInfoUpdate(txn, alloc, io, fs, assets, basic_comp.player_id);
    respondCode(txn, code);
}

pub fn onFishingSkillBaitRequest(
    txn: *Transaction(pb.FishingSkillBaitRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *common.FileSystem,
    assets: *const Assets,
    events: *@import("../../logic/EventQueue.zig"),
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    role_comp: *@import("../../logic/component/player/PlayerRoleComponent.zig"),
    weapon_comp: *@import("../../logic/component/player/PlayerWeaponComponent.zig"),
    echo_comp: *PlayerEchoComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
) !void {
    const ctx = makeActionCtx(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp);
    const h1 = @import("../../logic/helpers/activity_heavy_h1_logic.zig");
    const code = h1.fishingBaitSkill(ctx, txn.message.ItemId) catch |err| blk: {
        std.log.scoped(.fishing).err("bait skill failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    respondCode(txn, code);
}

pub fn onFishingHandInRequest(
    txn: *Transaction(pb.FishingHandInRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *common.FileSystem,
    assets: *const Assets,
    events: *@import("../../logic/EventQueue.zig"),
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    role_comp: *@import("../../logic/component/player/PlayerRoleComponent.zig"),
    weapon_comp: *@import("../../logic/component/player/PlayerWeaponComponent.zig"),
    echo_comp: *PlayerEchoComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
) !void {
    const ctx = makeActionCtx(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp);
    const h1 = @import("../../logic/helpers/activity_heavy_h1_logic.zig");
    const r = h1.fishingHandIn(ctx, txn.message.Id, txn.message.RightFishingItems.items, txn.message.LeftFishingItems.items) catch |err| blk: {
        std.log.scoped(.fishing).err("hand in failed: {t}", .{err});
        break :blk h1.FishingHandInResult{ .code = pb.ErrorCode.InternalError };
    };
    txn.respond(.{ .ErrorCode = r.code, .HandInComplete = r.complete });
    _ = txn.message.RemoveIncrId;
    _ = txn.message.ActionIncrId;
}

comptime {
    if (!@hasDecl(pb, "FishingHandInRequest")) @compileError("FishingHandInRequest missing from pb");
    if (!@hasDecl(pb, "FishingHandInResponse")) @compileError("FishingHandInResponse missing from pb");
}

pub fn onFishingTechLevelUpRequest(
    txn: *Transaction(pb.FishingTechLevelUpRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *common.FileSystem,
    assets: *const Assets,
    events: *@import("../../logic/EventQueue.zig"),
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    role_comp: *@import("../../logic/component/player/PlayerRoleComponent.zig"),
    weapon_comp: *@import("../../logic/component/player/PlayerWeaponComponent.zig"),
    echo_comp: *PlayerEchoComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
) !void {
    const ctx = makeActionCtx(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp);
    const h1 = @import("../../logic/helpers/activity_heavy_h1_logic.zig");
    const r = h1.fishingTechLevelUp(ctx, txn.message.NodeId) catch |err| blk: {
        std.log.scoped(.fishing).err("tech level up failed: {t}", .{err});
        break :blk h1.TechLevelResult{ .code = pb.ErrorCode.InternalError };
    };
    txn.respond(.{ .ErrorCode = r.code, .FishingTech = r.node });
    _ = txn.message;
}

pub fn onFishingEntrustHandInRequest(
    txn: *Transaction(pb.FishingEntrustHandInRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *common.FileSystem,
    assets: *const Assets,
    events: *@import("../../logic/EventQueue.zig"),
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    role_comp: *@import("../../logic/component/player/PlayerRoleComponent.zig"),
    weapon_comp: *@import("../../logic/component/player/PlayerWeaponComponent.zig"),
    echo_comp: *PlayerEchoComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
) !void {
    const ctx = makeActionCtx(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp);
    const h1 = @import("../../logic/helpers/activity_heavy_h1_logic.zig");
    // The hand-in items are FishingHandInItem {ItemId, IncrId, Count}; the
    // helper reads them as FishingItemInfo-compatible id/count pairs.
    var items: std.ArrayList(pb.FishingItemInfo) = .empty;
    for (txn.message.HandInItem.items) |it| {
        items.append(alloc.arena, .{ .ItemId = it.ItemId, .IncrId = it.IncrId, .Size = @max(it.Count, 1) }) catch break;
    }
    const code = h1.fishingEntrustHandIn(ctx, txn.message.EntrustId, items.items) catch |err| blk: {
        std.log.scoped(.fishing).err("entrust hand in failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}

pub fn onFishingCabinPutRequest(
    txn: *Transaction(pb.FishingCabinPutRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *common.FileSystem,
    assets: *const Assets,
    events: *@import("../../logic/EventQueue.zig"),
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    role_comp: *@import("../../logic/component/player/PlayerRoleComponent.zig"),
    weapon_comp: *@import("../../logic/component/player/PlayerWeaponComponent.zig"),
    echo_comp: *PlayerEchoComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
) !void {
    const ctx = makeActionCtx(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp);
    const h1 = @import("../../logic/helpers/activity_heavy_h1_logic.zig");
    const req_type: i32 = if (txn.message.CabinType) |ct| @intFromEnum(ct) else 0;
    const code = h1.fishingCabinPut(
        ctx,
        req_type,
        txn.message.Id,
        txn.message.RemoveIncrId,
        txn.message.RightFishingItems.items,
        txn.message.LeftFishingItems.items,
    ) catch |err| blk: {
        std.log.scoped(.fishing).err("cabin put failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}

pub fn onFishingPointInfoRequest(
    txn: *Transaction(pb.FishingPointInfoRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *common.FileSystem,
    assets: *const Assets,
    events: *@import("../../logic/EventQueue.zig"),
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    role_comp: *@import("../../logic/component/player/PlayerRoleComponent.zig"),
    weapon_comp: *@import("../../logic/component/player/PlayerWeaponComponent.zig"),
    echo_comp: *PlayerEchoComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
) !void {
    const ctx = makeActionCtx(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp);
    const h1 = @import("../../logic/helpers/activity_heavy_h1_logic.zig");
    const r = h1.fishingPointInfo(ctx, txn.message.Id) catch |err| blk: {
        std.log.scoped(.fishing).err("point info failed: {t}", .{err});
        break :blk h1.PointInfoResult{ .code = pb.ErrorCode.InternalError };
    };
    txn.respond(.{ .ErrorCode = r.code, .FishPointInfo = r.point });
}


pub fn onFishingSkillBombRequest(
    txn: *Transaction(pb.FishingSkillBombRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *common.FileSystem,
    assets: *const Assets,
    events: *@import("../../logic/EventQueue.zig"),
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    role_comp: *@import("../../logic/component/player/PlayerRoleComponent.zig"),
    weapon_comp: *@import("../../logic/component/player/PlayerWeaponComponent.zig"),
    echo_comp: *PlayerEchoComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
) !void {
    const ctx = makeActionCtx(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp);
    const h1 = @import("../../logic/helpers/activity_heavy_h1_logic.zig");
    const r = h1.fishingBombSkill(ctx, txn.message.ItemId) catch |err| blk: {
        std.log.scoped(.fishing).err("bomb skill failed: {t}", .{err});
        break :blk h1.BombResult{ .code = pb.ErrorCode.InternalError, .items = std.ArrayList(pb.FishingItemInfo).empty };
    };
    txn.respond(.{ .ErrorCode = r.code, .Items = r.items });
}
