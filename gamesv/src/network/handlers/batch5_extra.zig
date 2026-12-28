const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const mem = @import("../../mem.zig");
const Transaction = @import("../handlers.zig").Transaction;
const Assets = @import("../../data/Assets.zig");
const FileSystem = common.FileSystem;
const Scene = @import("../../logic/Scene.zig");
const ActivityExtraInfo = @import("../../fs/ActivityExtraInfo.zig");
const InventoryInfo = @import("../../fs/InventoryInfo.zig");
const PlayerActivityExtraComponent = @import("../../logic/component/player/PlayerActivityExtraComponent.zig");
const PlayerBasicComponent = @import("../../logic/component/player/PlayerBasicComponent.zig");
const PlayerInventoryComponent = @import("../../logic/component/player/PlayerInventoryComponent.zig");
const comp_util = @import("../../logic/component/comp_util.zig");
const reward = @import("../../logic/helpers/reward.zig");
const batch4_activity_helper = @import("../../logic/helpers/batch4_activity.zig");

const log = std.log.scoped(.batch5_extra);

// RewardViewFromSource row Id=1 maps RewardSourceId 7000 to CommonRewardView
// (RewardViewId 1001); used only to open/close the spring photo reward view.
const spring_sign_reward_reason: i32 = 7000;

const ProjectionPhotoPair = struct {
    entity_id: i32,
    item_id: i32,
};

// Official LevelEntityConfig ProjectionMachine (OpenSimpleGameplay GameplayConfig)
// pairs; the first pair is also the NewHandInItems condition of LevelPlay
// 39700001 node 2.
const projection_photo_pairs = [_]ProjectionPhotoPair{
    .{ .entity_id = 39000113, .item_id = 70140004 },
    .{ .entity_id = 687700012, .item_id = 71200002 },
    .{ .entity_id = 687700167, .item_id = 71200003 },
    .{ .entity_id = 687700171, .item_id = 71200001 },
    .{ .entity_id = 687700200, .item_id = 71200005 },
    .{ .entity_id = 687700204, .item_id = 71200006 },
    .{ .entity_id = 687700212, .item_id = 71200011 },
};
const projection_level_play_tree_id: i64 = 39700001;
const projection_level_play_node_id: i32 = 2;
const projection_level_play_entity_id: i32 = 39000113;

fn saveInventory(fs: *FileSystem, alloc: mem.Alloc, inventory_comp: *const PlayerInventoryComponent) void {
    const path = std.fmt.allocPrint(alloc.arena, "player/{}/{s}", .{
        inventory_comp.player_id,
        InventoryInfo.data_path,
    }) catch |err| {
        log.err("failed to build inventory path after projection hand-in: {t}", .{err});
        return;
    };
    comp_util.saveStruct(fs, inventory_comp.info, path, alloc.arena) catch |err| {
        log.err("failed to save inventory after projection hand-in: {t}", .{err});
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

pub fn onExploreHookEndRequest(
    txn: *Transaction(pb.ExploreHookEndRequest),
    scene: *?Scene,
) !void {
    if (scene.*) |*active_scene| {
        if (active_scene.net_id_map.get(txn.message.EntityId) == null) {
            log.debug("hook end for entity {d} absent from server scene", .{txn.message.EntityId});
        }
    }
    log.debug("hook end entity={d} end_type={d}", .{ txn.message.EntityId, txn.message.EndType });
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn onExploreHookDestroyRequest(
    txn: *Transaction(pb.ExploreHookDestroyRequest),
    scene: *?Scene,
    alloc: mem.Alloc,
    fs: *FileSystem,
    io: std.Io,
) !void {
    const entity_id = txn.message.EntityId;
    if (scene.*) |*active_scene| {
        if (entity_id > 0 and active_scene.net_id_map.get(entity_id) != null) {
            active_scene.remove(alloc.gpa, fs, entity_id) catch |err| {
                log.err("failed to remove hook entity {d}: {t}", .{ entity_id, err });
                txn.respond(.{ .ErrorCode = .Success });
                return;
            };
            var remove_infos: std.ArrayList(pb.EntityRemoveInfo) = .empty;
            remove_infos.append(alloc.arena, .{ .EntityId = entity_id }) catch |err| {
                log.err("failed to prepare hook entity remove notify for {d}: {t}", .{ entity_id, err });
                txn.respond(.{ .ErrorCode = .Success });
                return;
            };
            txn.conn.push(alloc.gpa, io, pb.EntityRemoveNotify{
                .IsRemove = true,
                .RemoveInfos = remove_infos,
            }) catch |err| {
                log.warn("failed to push hook entity remove notify for {d}: {t}", .{ entity_id, err });
            };
        }
    }
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn onExploreHookTargetRequest(
    txn: *Transaction(pb.ExploreHookTargetRequest),
    scene: *?Scene,
) !void {
    if (scene.*) |*active_scene| {
        if (active_scene.net_id_map.get(txn.message.EntityId) == null) {
            log.debug("hook target entity {d} absent from server scene", .{txn.message.EntityId});
        }
    }
    log.debug("hook target entity={d}", .{txn.message.EntityId});
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn onQueryOnlinePlayersAreaRequest(
    txn: *Transaction(pb.QueryOnlinePlayersAreaRequest),
) !void {
    txn.respond(.{
        .PlayerAreaMap = .empty,
        .ErrorCode = .Success,
    });
}

pub fn onSpringSignPhotoRewardRequest(
    txn: *Transaction(pb.SpringSignPhotoRewardRequest),
    activity_extra: *PlayerActivityExtraComponent,
    assets: *const Assets,
    basic_comp: *PlayerBasicComponent,
    fs: *FileSystem,
    alloc: mem.Alloc,
    io: std.Io,
) !void {
    const sprint_sign_type = @intFromEnum(pb.ActivityType.SprintSign);
    var activity_id: i32 = 0;
    for (assets.tables.activity.items) |cfg| {
        if (cfg.HideActivity or cfg.Type != sprint_sign_type) continue;
        activity_id = cfg.Id;
        break;
    }
    if (activity_id == 0) {
        txn.respond(.{ .ErrorCode = .SpringSignNoOpen });
        return;
    }
    const settle = assets.tables.settle_reward.getDataById(activity_id) orelse {
        txn.respond(.{ .ErrorCode = .ActivityConfigNotFind });
        return;
    };
    var sign_count: usize = 0;
    for (assets.tables.spring_sign.items) |row| {
        if (row.ActivityId == activity_id and row.Id > 0) sign_count += 1;
    }
    if (sign_count == 0) {
        txn.respond(.{ .ErrorCode = .SpringSignDataErr });
        return;
    }
    if (ActivityExtraInfo.isSpringSignPhotoRewarded(activity_extra.info)) {
        txn.respond(.{ .ErrorCode = .Success });
        return;
    }
    const drop_id: i32 = if (basic_comp.info.attributes.sex == 1)
        settle.PhotoReward
    else
        settle.PhotoRewardFemale;
    if (drop_id <= 0) {
        txn.respond(.{ .ErrorCode = .ActivityConfigNotFind });
        return;
    }

    const next = ActivityExtraInfo.withSpringSignPhotoRewarded(activity_extra.info);
    activity_extra.applyInfo(fs, alloc.gpa, alloc.arena, next) catch |err| {
        log.err("failed to save spring sign photo reward state for {d}: {t}", .{ activity_extra.player_id, err });
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };
    txn.conn.push(alloc.gpa, io, pb.ItemRewardNotify{
        .DropId = drop_id,
        .Reason = spring_sign_reward_reason,
        .Magnification = 1,
    }) catch |err| {
        log.warn("failed to push spring sign photo reward view for {d}: {t}", .{ activity_extra.player_id, err });
    };
    txn.respond(.{ .ErrorCode = .Success });
}

fn findActiveSpringSignActivityId(assets: *const Assets) ?i32 {
    const sprint_sign_type = @intFromEnum(pb.ActivityType.SprintSign);
    for (assets.tables.activity.items) |cfg| {
        if (cfg.HideActivity or cfg.Type != sprint_sign_type) continue;
        return cfg.Id;
    }
    return null;
}

fn springSignInvitedCount(assets: *const Assets, info: ActivityExtraInfo, activity_id: i32) i32 {
    var count: i32 = 0;
    for (assets.tables.spring_sign.items) |row| {
        if (row.ActivityId != activity_id or row.Id <= 0) continue;
        if (ActivityExtraInfo.isSpringSignRoleInvited(info, row.Id)) count += 1;
    }
    return count;
}

fn springSignRequiredThreshold(assets: *const Assets, activity_id: i32) i32 {
    var threshold: i32 = 0;
    for (assets.tables.spring_reward.items) |row| {
        if (row.ActivityId != activity_id or row.Id <= 0) continue;
        if (row.TaskThreshold > threshold) threshold = row.TaskThreshold;
    }
    return threshold;
}

fn springSignCanClaimSkin(assets: *const Assets, info: ActivityExtraInfo, activity_id: i32) bool {
    var sign_count: usize = 0;
    for (assets.tables.spring_sign.items) |row| {
        if (row.ActivityId != activity_id or row.Id <= 0) continue;
        sign_count += 1;
        if (!ActivityExtraInfo.isSpringSignRoleInvited(info, row.Id)) return false;
    }
    if (sign_count == 0) return false;
    return springSignInvitedCount(assets, info, activity_id) >= springSignRequiredThreshold(assets, activity_id);
}

fn pushSpringSignUpdate(
    txn: anytype,
    alloc: mem.Alloc,
    io: std.Io,
    assets: *const Assets,
    activity_extra: *const PlayerActivityExtraComponent,
    activity_id: i32,
) void {
    const cfg = assets.tables.activity.getDataById(activity_id) orelse {
        log.warn("spring sign activity config {d} missing for update notify", .{activity_id});
        return;
    };
    const data = batch4_activity_helper.buildSpringSignData(
        alloc.arena,
        assets,
        activity_extra.info,
        activity_id,
    ) catch |err| {
        log.warn("failed to build spring sign update data for {d}: {t}", .{ activity_id, err });
        return;
    };
    const now = (std.Io.Clock.real).now(io).toSeconds();
    const begin_time = now - 24 * 60 * 60;
    const end_time = std.math.maxInt(i64);
    const open_type = std.enums.fromInt(pb.ActivityOpenType, cfg.OpenType) orelse .TimeLimited;
    var activities: std.ArrayList(pb.ActivityData) = .empty;
    activities.append(alloc.arena, .{
        .Id = cfg.Id,
        .Type = .SprintSign,
        .BeginShowTime = begin_time,
        .EndShowTime = end_time,
        .BeginOpenTime = begin_time,
        .EndOpenTime = end_time,
        .IsUnlock = true,
        .IsFirstOpen = false,
        .ActivityOpenType = open_type,
        .IsPreOpen = false,
        .StartTime = begin_time,
        .EndTime = end_time,
        .BeginRewardTimeInternal = begin_time,
        .EndRewardTimeInternal = end_time,
        .Data = .{ .SpringSignData = data },
    }) catch |err| {
        log.warn("failed to prepare spring sign update notify for {d}: {t}", .{ activity_id, err });
        return;
    };
    txn.conn.push(alloc.gpa, io, pb.ActivityUpdateNotify{ .Activities = activities }) catch |err| {
        log.warn("failed to push spring sign activity update for {d}: {t}", .{ activity_id, err });
    };
}

pub fn onSpringSignDrawRoleRequest(
    txn: *Transaction(pb.SpringSignDrawRoleRequest),
    activity_extra: *PlayerActivityExtraComponent,
    assets: *const Assets,
    fs: *FileSystem,
    alloc: mem.Alloc,
) !void {
    const activity_id = findActiveSpringSignActivityId(assets) orelse {
        txn.respond(.{ .ErrorCode = .SpringSignNoOpen });
        return;
    };
    var sign_count: usize = 0;
    var chosen: i32 = 0;
    for (assets.tables.spring_sign.items) |row| {
        if (row.ActivityId != activity_id or row.Id <= 0) continue;
        sign_count += 1;
        if (chosen == 0 and !ActivityExtraInfo.isSpringSignRoleInvited(activity_extra.info, row.Id)) {
            chosen = row.Id;
        }
    }
    if (sign_count == 0) {
        txn.respond(.{ .ErrorCode = .SpringSignDataErr });
        return;
    }
    if (chosen == 0) {
        txn.respond(.{ .ErrorCode = .SpringSignInviteNum });
        return;
    }
    const next = ActivityExtraInfo.withSpringSignInvited(
        alloc.arena,
        activity_extra.info,
        chosen,
    ) catch |err| {
        log.err("failed to prepare spring sign invite state for {d}: {t}", .{ activity_extra.player_id, err });
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };
    activity_extra.applyInfo(fs, alloc.gpa, alloc.arena, next) catch |err| {
        log.err("failed to save spring sign invite state for {d}: {t}", .{ activity_extra.player_id, err });
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };
    // Do not push ActivityUpdateNotify here. The 25860 response handler in the
    // client already updates DrawRoles/tasks locally, and PhraseEx resets
    // CurrentSignId unless DialogueView/EnvelopeView is open; an immediate
    // update would skip the unlock dialogue/envelope/photo-share flow. The
    // updated state is returned by the next ActivityRequest, and reward/skin
    // handlers push an update after their responses (also re-enabling CanInvite).
    txn.respond(.{
        .RoleId = chosen,
        .ErrorCode = .Success,
    });
}

pub fn onSpringSignDrawRewardRequest(
    txn: *Transaction(pb.SpringSignDrawRewardRequest),
    activity_extra: *PlayerActivityExtraComponent,
    assets: *const Assets,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    fs: *FileSystem,
    alloc: mem.Alloc,
    io: std.Io,
) !void {
    const activity_id = findActiveSpringSignActivityId(assets) orelse {
        txn.respond(.{ .ErrorCode = .SpringSignNoOpen });
        return;
    };
    const task_id = txn.message.TaskId;
    if (task_id <= 0) {
        txn.respond(.{ .ErrorCode = .SpringSignNoTask });
        return;
    }
    const row = assets.tables.spring_reward.getDataById(task_id) orelse {
        txn.respond(.{ .ErrorCode = .SpringSignNoTask });
        return;
    };
    if (row.ActivityId != activity_id or row.Id <= 0) {
        txn.respond(.{ .ErrorCode = .SpringSignNoTask });
        return;
    }
    if (ActivityExtraInfo.isSpringSignTaskRewarded(activity_extra.info, task_id)) {
        txn.respond(.{ .ErrorCode = .SpringSignRewardDone });
        return;
    }
    const threshold: i32 = if (row.TaskThreshold > 0) row.TaskThreshold else 0;
    const invited_count = springSignInvitedCount(assets, activity_extra.info, activity_id);
    if (invited_count < threshold) {
        txn.respond(.{ .ErrorCode = .SpringSignRewardGetErr });
        return;
    }
    const next = ActivityExtraInfo.withSpringSignTaskRewarded(
        alloc.arena,
        activity_extra.info,
        task_id,
    ) catch |err| {
        log.err("failed to prepare spring sign reward state for {d}: {t}", .{ activity_extra.player_id, err });
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };
    activity_extra.applyInfo(fs, alloc.gpa, alloc.arena, next) catch |err| {
        log.err("failed to save spring sign reward state for {d}: {t}", .{ activity_extra.player_id, err });
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };
    if (row.TaskReward > 0) {
        reward.grantReward(
            fs,
            txn.conn,
            io,
            alloc,
            assets,
            inventory_comp,
            basic_comp,
            row.TaskReward,
        ) catch |err| {
            log.err("failed to grant spring sign task {d} reward {d}: {t}", .{ task_id, row.TaskReward, err });
        };
    }
    txn.respondNow(alloc.gpa, io, .{ .ErrorCode = .Success }) catch |err| {
        log.err("failed to send spring sign draw reward response for {d}: {t}", .{ activity_extra.player_id, err });
        return;
    };
    pushSpringSignUpdate(txn, alloc, io, assets, activity_extra, activity_id);
}

pub fn onSpringSignSkinRewardRequest(
    txn: *Transaction(pb.SpringSignSkinRewardRequest),
    activity_extra: *PlayerActivityExtraComponent,
    assets: *const Assets,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    fs: *FileSystem,
    alloc: mem.Alloc,
    io: std.Io,
) !void {
    const activity_id = findActiveSpringSignActivityId(assets) orelse {
        txn.respond(.{ .ErrorCode = .SpringSignNoOpen });
        return;
    };
    const settle = assets.tables.settle_reward.getDataById(activity_id) orelse {
        txn.respond(.{ .ErrorCode = .ActivityConfigNotFind });
        return;
    };
    if (settle.SkinReward <= 0) {
        txn.respond(.{ .ErrorCode = .ActivityConfigNotFind });
        return;
    }
    if (ActivityExtraInfo.isSpringSignSkinRewarded(activity_extra.info)) {
        txn.respond(.{ .ErrorCode = .SpringSignRewardDone });
        return;
    }
    if (!springSignCanClaimSkin(assets, activity_extra.info, activity_id)) {
        txn.respond(.{ .ErrorCode = .SpringSignRewardGetErr });
        return;
    }
    const next = ActivityExtraInfo.withSpringSignSkinRewarded(activity_extra.info);
    activity_extra.applyInfo(fs, alloc.gpa, alloc.arena, next) catch |err| {
        log.err("failed to save spring sign skin reward state for {d}: {t}", .{ activity_extra.player_id, err });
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
        settle.SkinReward,
    ) catch |err| {
        log.err("failed to grant spring sign skin reward {d}: {t}", .{ settle.SkinReward, err });
    };
    txn.respondNow(alloc.gpa, io, .{ .ErrorCode = .Success }) catch |err| {
        log.err("failed to send spring sign skin reward response for {d}: {t}", .{ activity_extra.player_id, err });
        return;
    };
    pushSpringSignUpdate(txn, alloc, io, assets, activity_extra, activity_id);
}

pub fn onProjectionPhotoHandInRequest(
    txn: *Transaction(pb.ProjectionPhotoHandInRequest),
    activity_extra: *PlayerActivityExtraComponent,
    inventory_comp: *PlayerInventoryComponent,
    fs: *FileSystem,
    alloc: mem.Alloc,
    io: std.Io,
) !void {
    const item = txn.message.Item orelse {
        txn.respond(.{ .ErrorCode = .RequestParamError });
        return;
    };
    if (item.EntityPbDataId <= 0 or item.ItemId <= 0) {
        txn.respond(.{ .ErrorCode = .ErrItemInvalidParams });
        return;
    }
    var valid_pair = false;
    for (projection_photo_pairs) |pair| {
        if (pair.entity_id == item.EntityPbDataId and pair.item_id == item.ItemId) {
            valid_pair = true;
            break;
        }
    }
    if (!valid_pair) {
        txn.respond(.{ .ErrorCode = .ErrNewHandInItemTypeInvalid });
        return;
    }
    if (ActivityExtraInfo.hasProjectionPhotoHandin(activity_extra.info, item.EntityPbDataId)) {
        txn.respond(.{ .ErrorCode = .Success });
        return;
    }
    if (inventory_comp.info.normalItemCount(item.ItemId) < 1) {
        txn.respond(.{ .ErrorCode = .ErrItemNotEnough });
        return;
    }

    const consumed = InventoryInfo.consumeNormalItem(&inventory_comp.info, alloc.gpa, item.ItemId, 1) catch |err| {
        log.err("failed to consume projection photo item {d}: {t}", .{ item.ItemId, err });
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };
    if (!consumed) {
        txn.respond(.{ .ErrorCode = .ErrItemNotEnough });
        return;
    }
    const next = ActivityExtraInfo.withProjectionPhotoHandin(
        alloc.arena,
        activity_extra.info,
        item.EntityPbDataId,
    ) catch |err| {
        log.err("failed to prepare projection photo handin state: {t}", .{err});
        InventoryInfo.addNormalItem(&inventory_comp.info, alloc.gpa, item.ItemId, 1) catch {};
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };
    activity_extra.applyInfo(fs, alloc.gpa, alloc.arena, next) catch |err| {
        log.err("failed to save projection photo handin state for {d}: {t}", .{ activity_extra.player_id, err });
        InventoryInfo.addNormalItem(&inventory_comp.info, alloc.gpa, item.ItemId, 1) catch {};
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };
    saveInventory(fs, alloc, inventory_comp);
    pushItemUpdate(txn, alloc, io, inventory_comp, item.ItemId);
    if (item.EntityPbDataId == projection_level_play_entity_id) {
        txn.conn.push(alloc.gpa, io, pb.UpdateChildQuestNodeStatusNotify{
            .TreeOwnerId = activity_extra.player_id,
            .TreeIncId = projection_level_play_tree_id,
            .NodeId = projection_level_play_node_id,
            .Status = .Finished,
        }) catch |err| {
            log.warn("failed to push projection photo level play node status: {t}", .{err});
        };
    }
    txn.respond(.{ .ErrorCode = .Success });
}
