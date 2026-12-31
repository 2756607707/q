const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const mem = @import("../../mem.zig");
const Transaction = @import("../handlers.zig").Transaction;
const Connection = @import("../Connection.zig");
const Assets = @import("../../data/Assets.zig");
const FileSystem = common.FileSystem;
const PlayerBasicComponent = @import("../../logic/component/player/PlayerBasicComponent.zig");
const PlayerInventoryComponent = @import("../../logic/component/player/PlayerInventoryComponent.zig");
const honami = @import("../../logic/helpers/honami_story.zig");
const activity_new40 = @import("../../logic/helpers/activity_new40.zig");

const log = std.log.scoped(.honami4);

const RunResult = struct {
    code: pb.ErrorCode = .InternalError,
    activity_id: i32 = 0,
    life_support_level: i32 = 0,
    total_revenue: i32 = 0,
};

fn makeContext(
    conn: *Connection,
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
) honami.Context {
    return .{
        .alloc = alloc,
        .fs = fs,
        .conn = conn,
        .io = io,
        .assets = assets,
        .basic_comp = basic_comp,
        .inventory_comp = inventory_comp,
        .player_id = basic_comp.player_id,
        .now = std.Io.Clock.real.now(io).toSeconds(),
    };
}

fn runAction(
    conn: *Connection,
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    action: honami.Action,
    activity_id: i32,
    id: i32,
    count: i32,
    ids: []const i32,
) RunResult {
    var scratch_state = std.heap.ArenaAllocator.init(alloc.gpa);
    defer scratch_state.deinit();
    const scratch = scratch_state.allocator();
    var state = honami.loadState(scratch, fs, basic_comp.player_id) catch |err| {
        log.err("failed to load honami state for player {d}: {t}", .{ basic_comp.player_id, err });
        return .{};
    };
    const ctx = makeContext(conn, alloc, io, fs, assets, basic_comp, inventory_comp);
    var req: pb.HonamiStoryActionRequest = .{
        .Action = @intFromEnum(action),
        .ActivityId = activity_id,
        .Id = id,
        .Count = count,
    };
    if (ids.len > 0) {
        req.Ids.appendSlice(scratch, ids) catch return .{};
    }
    const outcome = honami.applyAction(&ctx, &state, req) catch |err| {
        log.err("failed to apply honami action {s} for player {d}: {t}", .{
            @tagName(action),
            basic_comp.player_id,
            err,
        });
        return .{};
    };
    const resolved = if (outcome.activity_id > 0) outcome.activity_id else if (activity_id > 0) activity_id else honami.defaultActivityId(assets);
    return .{
        .code = outcome.code,
        .activity_id = resolved,
        .life_support_level = state.life_support_level,
        .total_revenue = state.total_revenue,
    };
}

fn buildData(
    alloc: mem.Alloc,
    assets: *const Assets,
    fs: *FileSystem,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    activity_id: i32,
) ?pb.HonamiStoryActivityInfo {
    return activity_new40.buildHonamiStory(.{
        .allocator = alloc.arena,
        .assets = assets,
        .fs = fs,
        .player_id = basic_comp.player_id,
        .activity_id = activity_id,
        .now = std.Io.Clock.real.now(fs.io).toSeconds(),
        .basic_comp = basic_comp,
        .inventory_comp = inventory_comp,
    }) catch |err| blk: {
        log.warn("failed to rebuild honami data for activity {d}: {t}", .{ activity_id, err });
        break :blk null;
    };
}

fn pushNotify(conn: *Connection, alloc: mem.Alloc, io: std.Io, notify: anytype) void {
    conn.push(alloc.gpa, io, notify) catch |err| {
        log.warn("failed to push honami notify: {t}", .{err});
    };
}

fn bagList(alloc: mem.Alloc, data: pb.HonamiStoryActivityInfo) std.ArrayList(pb.HonamiStoryBagInfo) {
    var list: std.ArrayList(pb.HonamiStoryBagInfo) = .empty;
    if (data.HonamiStoryPlayerBagInfo) |bag| {
        if (bag.Warehouse) |warehouse| list.append(alloc.arena, warehouse) catch {};
        if (bag.EquipRack) |equip_rack| list.append(alloc.arena, equip_rack) catch {};
    }
    return list;
}

fn rackRoleIds(alloc: mem.Alloc, data: pb.HonamiStoryActivityInfo) std.ArrayList(i32) {
    var list: std.ArrayList(i32) = .empty;
    if (data.HonamiStoryPlayerBagInfo) |bag| {
        for (bag.HonamiStoryRackInfos.items) |rack| {
            list.append(alloc.arena, rack.RoleId) catch {};
        }
    }
    return list;
}

fn pushBagUpdate(conn: *Connection, alloc: mem.Alloc, io: std.Io, data: pb.HonamiStoryActivityInfo) void {
    pushNotify(conn, alloc, io, pb.HonamiStoryBagInfoUpdateNotify{
        .HonamiStoryBagInfos = bagList(alloc, data),
    });
}

fn pushFormation(conn: *Connection, alloc: mem.Alloc, io: std.Io, data: pb.HonamiStoryActivityInfo) void {
    if (data.HonamiStoryPlayerBagInfo) |bag| {
        pushNotify(conn, alloc, io, pb.HonamiStorySetFormationNotify{
            .EquipRack = bag.EquipRack,
            .HonamiStoryRackInfos = bag.HonamiStoryRackInfos,
        });
    }
}

fn pushRoleUpdate(conn: *Connection, alloc: mem.Alloc, io: std.Io, activity_id: i32, data: pb.HonamiStoryActivityInfo) void {
    pushNotify(conn, alloc, io, pb.HonamiStoryRoleUpdateNotify{
        .ActivityId = activity_id,
        .RoleId = rackRoleIds(alloc, data),
    });
}

pub fn onHonamiStoryActivateTalentRequest(
    txn: *Transaction(pb.HonamiStoryActivateTalentRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
) !void {
    const req = txn.message;
    const run = runAction(txn.conn, alloc, io, fs, assets, basic_comp, inventory_comp, .activate_talent, 0, req.TalentId, 0, &.{});
    if (run.code == .Success) {
        if (buildData(alloc, assets, fs, basic_comp, inventory_comp, run.activity_id)) |data| {
            pushNotify(txn.conn, alloc, io, pb.HonamiStoryTalentInfoUpdateNotify{
                .HonamiStoryTalentInfos = data.HonamiStoryTalentInfos,
            });
        }
    }
    txn.respond(.{ .ErrorCode = run.code, .TalentId = req.TalentId });
}

pub fn onHonamiStoryAreaSecretRewardRequest(
    txn: *Transaction(pb.HonamiStoryAreaSecretRewardRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
) !void {
    const req = txn.message;
    const run = runAction(txn.conn, alloc, io, fs, assets, basic_comp, inventory_comp, .claim_area_secret, 0, req.AreaSecretId, 0, &.{});
    if (run.code == .Success) {
        if (buildData(alloc, assets, fs, basic_comp, inventory_comp, run.activity_id)) |data| {
            pushNotify(txn.conn, alloc, io, pb.HonamiStoryAreaInfoUpdateNotify{
                .HonamiStoryAreaInfo = data.HonamiStoryAreaInfos,
            });
        }
    }
    txn.respond(.{ .ErrorCode = run.code });
}

pub fn onHonamiStoryBagOperateRequest(
    txn: *Transaction(pb.HonamiStoryBagOperateRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
) !void {
    _ = alloc;
    _ = io;
    _ = fs;
    _ = basic_comp;
    _ = inventory_comp;
    const req = txn.message;
    if (req.ActivityId > 0 and assets.tables.honami_story_activity.getDataById(req.ActivityId) == null) {
        txn.respond(.{ .ErrorCode = .HonamiStoryActivityIdErr });
        return;
    }
    log.info("honami bag operate not decoded: contexts={d}", .{req.HonamiStoryBagUpdateContext.items.len});
    txn.respond(.{ .ErrorCode = .HonamiStoryItemUpdateTypeErr });
}

pub fn onHonamiStoryDiscardItemRequest(
    txn: *Transaction(pb.HonamiStoryDiscardItemRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
) !void {
    _ = alloc;
    _ = io;
    _ = fs;
    _ = assets;
    _ = basic_comp;
    _ = inventory_comp;
    txn.respond(.{ .ErrorCode = .HonamiStoryItemUpdateTypeErr });
}

pub fn onHonamiStoryEquipRoleRequest(
    txn: *Transaction(pb.HonamiStoryEquipRoleRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
) !void {
    const req = txn.message;
    const run = runAction(txn.conn, alloc, io, fs, assets, basic_comp, inventory_comp, .equip_role, req.ActivityId, 0, 0, req.RoleId.items);
    var echo_roles = req.RoleId;
    if (run.code == .Success) {
        if (buildData(alloc, assets, fs, basic_comp, inventory_comp, run.activity_id)) |data| {
            pushRoleUpdate(txn.conn, alloc, io, run.activity_id, data);
            pushFormation(txn.conn, alloc, io, data);
            pushBagUpdate(txn.conn, alloc, io, data);
        }
    } else {
        echo_roles = .empty;
    }
    txn.respond(.{
        .ErrorCode = run.code,
        .RoleId = echo_roles,
        .ActivityId = run.activity_id,
    });
}

pub fn onHonamiStoryInstLeaveRequest(
    txn: *Transaction(pb.HonamiStoryInstLeaveRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
) !void {
    const activity_id = honami.defaultActivityId(assets);
    if (activity_id <= 0) {
        txn.respond(.{ .ErrorCode = .HonamiStoryNoConfig });
        return;
    }
    if (buildData(alloc, assets, fs, basic_comp, inventory_comp, activity_id)) |data| {
        pushNotify(txn.conn, alloc, io, pb.HonamiStorySafeLeaveNotify{
            .ActivityId = activity_id,
            .CanSafeLeave = true,
        });
        pushNotify(txn.conn, alloc, io, pb.HonamiStoryTotalRevenueNotify{
            .TotalRevenue = data.TotalRevenue,
        });
    }
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn onHonamiStoryItemCollectionRequest(
    txn: *Transaction(pb.HonamiStoryItemCollectionRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
) !void {
    const req = txn.message;
    const run = runAction(txn.conn, alloc, io, fs, assets, basic_comp, inventory_comp, .claim_item_collection, req.ActivityId, 0, 0, req.HonamiStoryItemCollectionId.items);
    if (run.code == .Success) {
        if (buildData(alloc, assets, fs, basic_comp, inventory_comp, run.activity_id)) |data| {
            pushNotify(txn.conn, alloc, io, pb.HonamiStoryItemCollectionInfoUpdateNotify{
                .HonamiStoryItemCollectionInfos = data.HonamiStoryItemCollectionInfos,
            });
        }
    }
    txn.respond(.{
        .ErrorCode = run.code,
        .ActivityId = run.activity_id,
        .HonamiStoryItemCollectionId = if (run.code == .Success) req.HonamiStoryItemCollectionId else .empty,
    });
}

pub fn onHonamiStoryLifeSupportUpRequest(
    txn: *Transaction(pb.HonamiStoryLifeSupportUpRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
) !void {
    const req = txn.message;
    const run = runAction(txn.conn, alloc, io, fs, assets, basic_comp, inventory_comp, .life_support_up, req.ActivityId, 0, 0, &.{});
    if (run.code == .Success) {
        pushNotify(txn.conn, alloc, io, pb.HonamiStoryLifeSupportNotify{
            .ActivityId = run.activity_id,
            .LifeSupportLevel = run.life_support_level,
        });
    }
    txn.respond(.{
        .ErrorCode = run.code,
        .ActivityId = run.activity_id,
        .LifeSupportLevel = if (run.code == .Success) run.life_support_level else 0,
    });
}

pub fn onHonamiStoryLimitTaskRewardRequest(
    txn: *Transaction(pb.HonamiStoryLimitTaskRewardRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
) !void {
    const req = txn.message;
    var single = [_]i32{req.LimitTaskId};
    const ids: []const i32 = if (req.LimitTaskIds.items.len > 0) req.LimitTaskIds.items else single[0..];
    const run = runAction(txn.conn, alloc, io, fs, assets, basic_comp, inventory_comp, .claim_limit_task, req.ActivityId, 0, 0, ids);
    if (run.code == .Success) {
        if (buildData(alloc, assets, fs, basic_comp, inventory_comp, run.activity_id)) |data| {
            pushNotify(txn.conn, alloc, io, pb.HonamiStoryLimitTaskInfoUpdateNotify{
                .ConditionTasks = data.HonamiStoryLimitTask,
            });
        }
    }
    txn.respond(.{ .ErrorCode = run.code });
}

pub fn onHonamiStoryLockItemRequest(
    txn: *Transaction(pb.HonamiStoryLockItemRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
) !void {
    const req = txn.message;
    var scratch_state = std.heap.ArenaAllocator.init(alloc.gpa);
    defer scratch_state.deinit();
    const scratch = scratch_state.allocator();
    var state = honami.loadState(scratch, fs, basic_comp.player_id) catch |err| {
        log.err("failed to load honami state for player {d}: {t}", .{ basic_comp.player_id, err });
        txn.respond(.{ .ErrorCode = .InternalError, .BackPackId = req.BackPackId, .ItemUid = req.ItemUid, .IsLock = req.IsLock });
        return;
    };
    const ctx = makeContext(txn.conn, alloc, io, fs, assets, basic_comp, inventory_comp);
    const outcome = honami.lockBagItem(&ctx, &state, req.BackPackId, req.ItemUid, req.IsLock) catch |err| {
        log.err("failed to lock honami item {d}: {t}", .{ req.ItemUid, err });
        txn.respond(.{ .ErrorCode = .InternalError, .BackPackId = req.BackPackId, .ItemUid = req.ItemUid, .IsLock = req.IsLock });
        return;
    };
    if (outcome.code == .Success) {
        const activity_id = if (outcome.activity_id > 0) outcome.activity_id else honami.defaultActivityId(assets);
        if (buildData(alloc, assets, fs, basic_comp, inventory_comp, activity_id)) |data| {
            pushBagUpdate(txn.conn, alloc, io, data);
        }
    }
    txn.respond(.{
        .ErrorCode = outcome.code,
        .BackPackId = req.BackPackId,
        .ItemUid = req.ItemUid,
        .IsLock = req.IsLock,
    });
}

pub fn onHonamiStoryMascotRewardRequest(
    txn: *Transaction(pb.HonamiStoryMascotRewardRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
) !void {
    const req = txn.message;
    const run = runAction(txn.conn, alloc, io, fs, assets, basic_comp, inventory_comp, .claim_mascot, 0, req.HonamiStoryMascotId, 0, &.{});
    if (run.code == .Success) {
        if (buildData(alloc, assets, fs, basic_comp, inventory_comp, run.activity_id)) |data| {
            pushNotify(txn.conn, alloc, io, pb.HonamiStoryMascotInfoUpdateNotify{
                .HonamiStoryMascotInfos = data.HonamiStoryMascotInfos,
            });
        }
    }
    txn.respond(.{ .ErrorCode = run.code });
}

pub fn onHonamiStoryPickUpItemRequest(
    txn: *Transaction(pb.HonamiStoryPickUpItemRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
) !void {
    _ = alloc;
    _ = io;
    _ = fs;
    _ = assets;
    _ = basic_comp;
    _ = inventory_comp;
    txn.respond(.{ .ErrorCode = .HonamiStoryItemUpdateTypeErr });
}

pub fn onHonamiStoryResidentTaskRewardRequest(
    txn: *Transaction(pb.HonamiStoryResidentTaskRewardRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
) !void {
    const req = txn.message;
    const run = runAction(txn.conn, alloc, io, fs, assets, basic_comp, inventory_comp, .claim_resident_task, req.ActivityId, 0, 0, req.ResidentTaskIds.items);
    if (run.code == .Success) {
        if (buildData(alloc, assets, fs, basic_comp, inventory_comp, run.activity_id)) |data| {
            pushNotify(txn.conn, alloc, io, pb.HonamiStoryResidentTaskInfoUpdateNotify{
                .ConditionTasks = data.HonamiStoryResidentTask,
            });
        }
    }
    txn.respond(.{ .ErrorCode = run.code });
}

pub fn onHonamiStoryScoreRewardRequest(
    txn: *Transaction(pb.HonamiStoryScoreRewardRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
) !void {
    const req = txn.message;
    const run = runAction(txn.conn, alloc, io, fs, assets, basic_comp, inventory_comp, .claim_score_reward, req.ActivityId, 0, 0, req.ScoreRewardId.items);
    if (run.code == .Success) {
        if (buildData(alloc, assets, fs, basic_comp, inventory_comp, run.activity_id)) |data| {
            pushNotify(txn.conn, alloc, io, pb.HonamiStoryScoreRewardInfoUpdateNotify{
                .HonamiStoryScoreRewardInfos = data.HonamiStoryScoreRewardInfos,
            });
        }
    }
    txn.respond(.{
        .ErrorCode = run.code,
        .ScoreRewardId = if (run.code == .Success) req.ScoreRewardId else .empty,
        .ActivityId = run.activity_id,
    });
}

pub fn onHonamiStorySellItemRequest(
    txn: *Transaction(pb.HonamiStorySellItemRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
) !void {
    const req = txn.message;
    var ids: std.ArrayList(i32) = .empty;
    for (req.HonamiStoryItemUidInfos.items) |entry| {
        try ids.appendSlice(alloc.arena, entry.value.ItemUId.items);
    }
    const run = runAction(txn.conn, alloc, io, fs, assets, basic_comp, inventory_comp, .sell_item, req.ActivityId, 0, 0, ids.items);
    if (run.code == .Success) {
        pushNotify(txn.conn, alloc, io, pb.HonamiStoryTotalRevenueNotify{
            .TotalRevenue = run.total_revenue,
        });
    }
    txn.respond(.{
        .ErrorCode = run.code,
        .ActivityId = run.activity_id,
        .HonamiStoryItemUidInfos = if (run.code == .Success) req.HonamiStoryItemUidInfos else .empty,
    });
}

pub fn onHonamiStoryUnlockSlotRequest(
    txn: *Transaction(pb.HonamiStoryUnlockSlotRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
) !void {
    const req = txn.message;
    const run = runAction(txn.conn, alloc, io, fs, assets, basic_comp, inventory_comp, .unlock_slot, 0, req.SlotId, req.RackIndex, &.{});
    if (run.code == .Success) {
        if (buildData(alloc, assets, fs, basic_comp, inventory_comp, run.activity_id)) |data| {
            pushRoleUpdate(txn.conn, alloc, io, run.activity_id, data);
        }
    }
    txn.respond(.{
        .ErrorCode = run.code,
        .SlotId = req.SlotId,
        .RackIndex = req.RackIndex,
    });
}

pub fn onHonamiStoryWeaponDressRequest(
    txn: *Transaction(pb.HonamiStoryWeaponDressRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
) !void {
    const req = txn.message;
    const run = runAction(txn.conn, alloc, io, fs, assets, basic_comp, inventory_comp, .dress_weapon, req.ActivityId, req.RackIndex, req.WeaponItemId, &.{});
    if (run.code == .Success) {
        if (buildData(alloc, assets, fs, basic_comp, inventory_comp, run.activity_id)) |data| {
            pushRoleUpdate(txn.conn, alloc, io, run.activity_id, data);
            pushFormation(txn.conn, alloc, io, data);
        }
    }
    txn.respond(.{
        .ErrorCode = run.code,
        .WeaponItemId = req.WeaponItemId,
        .RackIndex = req.RackIndex,
    });
}
