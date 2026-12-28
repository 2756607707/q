const std = @import("std");
const pb = @import("proto").pb;
const mem = @import("../../mem.zig");
const common = @import("common");
const FileSystem = common.FileSystem;
const Assets = @import("../../data/Assets.zig");
const Transaction = @import("../handlers.zig").Transaction;
const Connection = @import("../../network/Connection.zig");
const EventQueue = @import("../../logic/EventQueue.zig");
const Scene = @import("../../logic/Scene.zig");
const PlayerSceneComponent = @import("../../logic/component/player/PlayerSceneComponent.zig");
const PlayerDungeonComponent = @import("../../logic/component/player/PlayerDungeonComponent.zig");
const PlayerBasicComponent = @import("../../logic/component/player/PlayerBasicComponent.zig");
const PlayerInventoryComponent = @import("../../logic/component/player/PlayerInventoryComponent.zig");
const PlayerResetComponent = @import("../../logic/component/player/PlayerResetComponent.zig");
const DungeonInfo = @import("../../fs/DungeonInfo.zig");
const ResetInfo = @import("../../fs/ResetInfo.zig");
const BasicInfo = @import("../../fs/BasicInfo.zig");
const InventoryInfo = @import("../../fs/InventoryInfo.zig");
const ExchangeReward = @import("../../data/tables/ExchangeReward.zig");
const ExchangeShared = @import("../../data/tables/ExchangeShared.zig");
const InstanceEnterControl = @import("../../data/tables/InstanceEnterControl.zig");
const InstanceDungeon = @import("../../data/tables/InstanceDungeon.zig");
const DailyResetScheduler = @import("../../logic/schedulers/DailyResetScheduler.zig");
const file_util = @import("../../fs/file_util.zig");
const comp_util = @import("../../logic/component/comp_util.zig");
const player_level = @import("../../logic/helpers/player_level.zig");
const dungeon_reward = @import("../../logic/helpers/dungeon_reward.zig");
const daily_progress = @import("../../logic/helpers/daily_progress.zig");
const rogue_weekly = @import("../../logic/helpers/rogue_weekly.zig");
const simple_activity2 = @import("../../logic/helpers/simple_activity2.zig");
const activity_progress = @import("../../logic/helpers/activity_progress.zig");
const activity_mid_m4 = @import("../../logic/helpers/activity_mid_m4_logic.zig");
const cyberpunk = @import("../../logic/helpers/cyberpunk.zig");

const Allocator = std.mem.Allocator;
const log = std.log.scoped(.dungeon);

// InstanceDungeon.WorldDungeonSubType 86 marks the eight rotating tacet-field
// (无音区) challenge instances; clearing one advances the daily liveness row.
const tacet_field_world_sub_type: i32 = 86;

const ClaimGrant = struct {
    er_id: i32,
    is_weekly: bool,
};

const GrantedItem = struct {
    id: i32 = 0,
    count: i32 = 0,
    notify_count: i32 = 0,
    added: bool = true,
    is_currency: bool = false,
};

const RewardCountNotify = struct {
    reward_id: i32,
    count: i32,
};

const SharedCountNotify = struct {
    shared_id: i32,
    count: i32,
};

const ClaimResult = struct {
    items: std.ArrayList(GrantedItem) = .empty,
    reward_notifies: std.ArrayList(RewardCountNotify) = .empty,
    shared_notifies: std.ArrayList(SharedCountNotify) = .empty,
    exp_changed: bool = false,
    world_changed: bool = false,
    energy_spent: bool = false,
    instance_id: i32 = 0,
    cal: i32 = 1,
};

const Snapshot = struct {
    dungeon: [:0]const u8,
    reset: [:0]const u8,
    basic: [:0]const u8,
    inventory: [:0]const u8,
};

fn nowSeconds(io: std.Io) i64 {
    const clock: std.Io.Clock = .real;
    return clock.now(io).toSeconds();
}

fn clampTimestamp(unix_seconds: i64) i32 {
    if (unix_seconds <= 0) return 0;
    return std.math.cast(i32, unix_seconds) orelse std.math.maxInt(i32);
}

fn containsI32(items: []const i32, value: i32) bool {
    for (items) |item| {
        if (item == value) return true;
    }
    return false;
}

fn addClampedI32(a: i32, b: i32) i32 {
    const sum = @as(i64, a) + @as(i64, b);
    return @intCast(@min(sum, std.math.maxInt(i32)));
}

fn saveLastSceneForPlayer(fs: *FileSystem, scene_comp: *PlayerSceneComponent, alloc: mem.Alloc) !void {
    const path = try std.fmt.allocPrint(alloc.arena, "player/{d}/last_scene", .{scene_comp.player_id});
    try comp_util.saveStruct(fs, scene_comp.last_scene_info, path, alloc.arena);
}

fn defaultOrigin(assets: *const Assets) i32 {
    if (assets.tables.instance_dungeon.getDataById(8) != null) return 8;
    for (assets.tables.instance_dungeon.items) |row| {
        if (row.InstType == 1) return row.Id;
    }
    return 8;
}

fn isWeeklyInstance(assets: *const Assets, inst: InstanceDungeon) bool {
    if (inst.InstSubType == 0) return false;
    return assets.tables.common_params.WeekInstanceType == inst.InstSubType;
}

fn cycleForResetTime(reset_time_id: i32, now: i64) i64 {
    return switch (reset_time_id) {
        2 => DailyResetScheduler.weekIndex(now),
        3 => DailyResetScheduler.dayIndex(now),
        else => DailyResetScheduler.dayIndex(now),
    };
}

fn rewardEffectiveCount(info: *const DungeonInfo, er_id: i32, weekly: bool, now: i64) i32 {
    const count = DungeonInfo.getCount(info.reward_counts, er_id);
    if (!weekly) return count;
    const cycle = DungeonInfo.getCycle(info.reward_cycles, er_id);
    const current = DailyResetScheduler.weekIndex(now);
    if (cycle != 0 and cycle != current) return 0;
    return count;
}

fn sharedEffectiveCount(info: *const DungeonInfo, assets: *const Assets, shared_id: i32, now: i64) i32 {
    const row = assets.tables.exchange_shared.getDataById(shared_id) orelse return 0;
    const count = DungeonInfo.getCount(info.shared_counts, shared_id);
    const current = cycleForResetTime(row.ResetTimeId, now);
    const cycle = DungeonInfo.getCycle(info.shared_cycles, shared_id);
    if (cycle != 0 and cycle != current) return 0;
    return count;
}

fn sharedAllowed(info: *const DungeonInfo, assets: *const Assets, shared_id: i32, now: i64) bool {
    if (shared_id <= 0) return true;
    const row = assets.tables.exchange_shared.getDataById(shared_id) orelse return true;
    if (row.MaxCount <= 0) return true;
    return sharedEffectiveCount(info, assets, shared_id, now) < row.MaxCount;
}

fn entryAvailable(
    info: *const DungeonInfo,
    assets: *const Assets,
    er: ExchangeReward,
    weekly: bool,
    now: i64,
) bool {
    if (er.MaxCount > 0 and rewardEffectiveCount(info, er.Id, weekly, now) >= er.MaxCount) return false;
    return sharedAllowed(info, assets, er.SharedId, now);
}

fn enterResetCycle(row: InstanceEnterControl, now: i64) i64 {
    if (row.EnterCountConsumeType == 2) return DailyResetScheduler.dayIndex(now);
    return 0;
}

fn enterEffectiveCount(info: *const DungeonInfo, assets: *const Assets, control_id: i32, now: i64) i32 {
    const count = DungeonInfo.getCount(info.enter_counts, control_id);
    const row = assets.tables.instance_enter_control.getDataById(control_id) orelse return count;
    const current = enterResetCycle(row, now);
    if (current == 0) return count;
    const cycle = DungeonInfo.getCycle(info.enter_cycles, control_id);
    if (cycle != 0 and cycle != current) return 0;
    return count;
}

fn enterControlBlocked(assets: *const Assets, info: *const DungeonInfo, inst: InstanceDungeon, now: i64) bool {
    if (inst.EnterControlId <= 0) return false;
    const row = assets.tables.instance_enter_control.getDataById(inst.EnterControlId) orelse return false;
    if (row.EnterCount <= 0) return false;
    if (row.EnterCountConsumeType != 0 and row.EnterCountConsumeType != 3) return false;
    return enterEffectiveCount(info, assets, row.Id, now) >= row.EnterCount;
}

fn claimControlBlocked(assets: *const Assets, info: *const DungeonInfo, inst: InstanceDungeon, now: i64) bool {
    if (inst.EnterControlId <= 0) return false;
    const row = assets.tables.instance_enter_control.getDataById(inst.EnterControlId) orelse return false;
    if (row.EnterCount <= 0) return false;
    if (row.EnterCountConsumeType != 1 and row.EnterCountConsumeType != 2) return false;
    return enterEffectiveCount(info, assets, row.Id, now) >= row.EnterCount;
}

fn bumpEnterOnEnter(
    info: *DungeonInfo,
    gpa: Allocator,
    assets: *const Assets,
    inst: InstanceDungeon,
    now: i64,
) !bool {
    if (inst.EnterControlId <= 0) return false;
    const row = assets.tables.instance_enter_control.getDataById(inst.EnterControlId) orelse return false;
    if (row.EnterCount <= 0) return false;
    if (row.EnterCountConsumeType != 0 and row.EnterCountConsumeType != 3) return false;

    const base = enterEffectiveCount(info, assets, row.Id, now);
    const next = if (base == std.math.maxInt(i32)) base else base + 1;
    try DungeonInfo.setCount(&info.enter_counts, gpa, row.Id, next);
    const cycle = enterResetCycle(row, now);
    if (cycle != 0) try DungeonInfo.setCycle(&info.enter_cycles, gpa, row.Id, cycle);
    return true;
}

fn bumpEnterOnClaim(
    info: *DungeonInfo,
    gpa: Allocator,
    assets: *const Assets,
    inst: InstanceDungeon,
    now: i64,
) !bool {
    if (inst.EnterControlId <= 0) return false;
    const row = assets.tables.instance_enter_control.getDataById(inst.EnterControlId) orelse return false;
    if (row.EnterCount <= 0) return false;
    if (row.EnterCountConsumeType != 1 and row.EnterCountConsumeType != 2) return false;

    const base = enterEffectiveCount(info, assets, row.Id, now);
    const next = if (base == std.math.maxInt(i32)) base else base + 1;
    try DungeonInfo.setCount(&info.enter_counts, gpa, row.Id, next);
    const cycle = enterResetCycle(row, now);
    if (cycle != 0) try DungeonInfo.setCycle(&info.enter_cycles, gpa, row.Id, cycle);
    return true;
}

fn refreshCycles(info: *DungeonInfo, gpa: Allocator, assets: *const Assets, now: i64) !bool {
    var changed = false;
    const week = DailyResetScheduler.weekIndex(now);

    var i: usize = 0;
    while (i < info.reward_cycles.len) : (i += 1) {
        const entry = info.reward_cycles[i];
        if (entry.value == week) continue;
        try DungeonInfo.setCount(&info.reward_counts, gpa, entry.key, 0);
        info.reward_cycles[i].value = week;
        changed = true;
    }

    i = 0;
    while (i < info.shared_cycles.len) : (i += 1) {
        const key = info.shared_cycles[i].key;
        const row = assets.tables.exchange_shared.getDataById(key) orelse continue;
        const current = cycleForResetTime(row.ResetTimeId, now);
        if (info.shared_cycles[i].value == current) continue;
        try DungeonInfo.setCount(&info.shared_counts, gpa, key, 0);
        info.shared_cycles[i].value = current;
        changed = true;
    }

    i = 0;
    while (i < info.enter_cycles.len) : (i += 1) {
        const key = info.enter_cycles[i].key;
        const row = assets.tables.instance_enter_control.getDataById(key) orelse continue;
        const current = enterResetCycle(row, now);
        if (current == 0) continue;
        if (info.enter_cycles[i].value == current) continue;
        try DungeonInfo.setCount(&info.enter_counts, gpa, key, 0);
        info.enter_cycles[i].value = current;
        changed = true;
    }

    return changed;
}

fn buildEnterInfos(
    info: *const DungeonInfo,
    assets: *const Assets,
    now: i64,
    arena: Allocator,
) !std.ArrayList(pb.InstEnterInfoPb) {
    var list: std.ArrayList(pb.InstEnterInfoPb) = .empty;
    try list.ensureTotalCapacity(arena, assets.tables.instance_enter_control.items.len);
    for (assets.tables.instance_enter_control.items) |row| {
        list.appendAssumeCapacity(.{
            .Id = row.Id,
            .ChallengedTimes = enterEffectiveCount(info, assets, row.Id, now),
        });
    }
    return list;
}

fn pushEnterInfoUpdate(
    conn: *Connection,
    alloc: mem.Alloc,
    io: std.Io,
    info: *const DungeonInfo,
    assets: *const Assets,
    now: i64,
) !void {
    const enter_infos = try buildEnterInfos(info, assets, now, alloc.arena);
    try conn.push(alloc.gpa, io, pb.InstDataUpdateNotify{ .EnterInfos = enter_infos });
}

fn restoreDungeon(info: *DungeonInfo, old: [:0]const u8, gpa: Allocator) void {
    const parsed = file_util.parseZon(DungeonInfo, gpa, old, null) catch |err| {
        log.err("failed to restore dungeon info: {t}", .{err});
        return;
    };
    info.deinit(gpa);
    info.* = parsed;
}

fn restoreReset(target: *ResetInfo, old: [:0]const u8, gpa: Allocator) void {
    const parsed = file_util.parseZon(ResetInfo, gpa, old, null) catch |err| {
        log.err("failed to restore reset info: {t}", .{err});
        return;
    };
    target.deinit(gpa);
    target.* = parsed;
}

fn restoreBasic(target: *BasicInfo, old: [:0]const u8, gpa: Allocator) void {
    const parsed = file_util.parseZon(BasicInfo, gpa, old, null) catch |err| {
        log.err("failed to restore basic info: {t}", .{err});
        return;
    };
    target.deinit(gpa);
    target.* = parsed;
}

fn restoreInventory(target: *InventoryInfo, old: [:0]const u8, gpa: Allocator) void {
    const parsed = file_util.parseZon(InventoryInfo, gpa, old, null) catch |err| {
        log.err("failed to restore inventory info: {t}", .{err});
        return;
    };
    target.deinit(gpa);
    target.* = parsed;
}

fn rollbackStates(
    gpa: Allocator,
    old: Snapshot,
    dungeon_comp: *PlayerDungeonComponent,
    reset_comp: *PlayerResetComponent,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
) void {
    restoreDungeon(&dungeon_comp.info, old.dungeon, gpa);
    restoreReset(&reset_comp.info, old.reset, gpa);
    restoreBasic(&basic_comp.info, old.basic, gpa);
    restoreInventory(&inventory_comp.info, old.inventory, gpa);
}

fn switchToInstance(
    conn: *Connection,
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    scene_comp: *PlayerSceneComponent,
    events: *EventQueue,
    inst: InstanceDungeon,
    reset_location: bool,
    send_create_notify: bool,
) !void {
    if (send_create_notify) {
        try conn.push(alloc.gpa, io, pb.CreateInstanceDungeonNotify{ .LevelPlayId = inst.Id });
    }
    try conn.push(alloc.gpa, io, pb.LeaveSceneNotify{
        .PlayerId = scene_comp.player_id,
        .SceneId = "",
        .TransitionOption = .{},
    });
    scene_comp.last_scene_info.instance_id = inst.Id;
    try saveLastSceneForPlayer(fs, scene_comp, alloc);
    if (reset_location) {
        const location = [3]f32{
            @floatFromInt(inst.BornPosition[0]),
            @floatFromInt(inst.BornPosition[1]),
            @floatFromInt(inst.BornPosition[2]),
        };
        const rotation = [3]f32{
            @floatFromInt(inst.BornRotation[0]),
            @floatFromInt(inst.BornRotation[1]),
            @floatFromInt(inst.BornRotation[2]),
        };
        try events.enqueue(.initial_scene_join, .{ .location = location, .rotation = rotation });
    } else {
        try events.enqueue(.initial_scene_join, .{});
    }
}

fn resetTimeForInstance(assets: *const Assets, inst: InstanceDungeon, now: i64) i64 {
    if (inst.RewardId > 0) {
        if (assets.tables.exchange_reward.getDataById(inst.RewardId)) |er| {
            if (er.SharedId > 0) {
                if (assets.tables.exchange_shared.getDataById(er.SharedId)) |shared_row| {
                    return switch (shared_row.ResetTimeId) {
                        2 => DailyResetScheduler.nextWeeklyAt(now),
                        3 => DailyResetScheduler.nextDailyAt(now),
                        else => 0,
                    };
                }
            }
        }
    }
    if (isWeeklyInstance(assets, inst)) return DailyResetScheduler.nextWeeklyAt(now);
    return 0;
}

pub fn pushInstTeleportNotify(
    conn: *Connection,
    alloc: mem.Alloc,
    io: std.Io,
    dungeon_comp: *PlayerDungeonComponent,
    instance_id: i32,
    host_id: i32,
    need_confirm: bool,
    need_edit_team: bool,
    continue_last: bool,
) !void {
    dungeon_comp.teleport_action_inc_id += 1;
    dungeon_comp.pending_teleport_instance_id = instance_id;
    try conn.push(alloc.gpa, io, pb.InstTeleportNotify{
        .HostId = host_id,
        .NeedConfirm = need_confirm,
        .NeedEditTeam = need_edit_team,
        .ActionIncId = dungeon_comp.teleport_action_inc_id,
        .InstanceId = instance_id,
        .ContinueLast = continue_last,
    });
}

pub fn onInstEntranceDetailRequest(
    txn: *Transaction(pb.InstEntranceDetailRequest),
    assets: *const Assets,
    alloc: mem.Alloc,
    io: std.Io,
) !void {
    const entrance = assets.tables.instance_dungeon_entrance.getDataById(txn.message.EntranceId) orelse {
        txn.respond(.{ .ErrorCode = .ErrCreateInstanceHaveNotEntranceConfig });
        return;
    };
    const now = nowSeconds(io);
    var instances: std.ArrayList(pb.InstEntranceInstanceInfo) = .empty;
    for (entrance.InstanceDungeonList) |instance_id| {
        const inst = assets.tables.instance_dungeon.getDataById(instance_id) orelse continue;
        try instances.append(alloc.arena, .{
            .r6n = inst.Id,
            .ZLs = resetTimeForInstance(assets, inst, now),
            .m9n = 0,
            .tUc = 0,
        });
    }
    txn.respond(.{
        .ErrorCode = .Success,
        .EndTime = 0,
        .EntranceId = entrance.Id,
        .Instances = instances,
    });
}

fn enterInstance(
    conn: *Connection,
    events: *EventQueue,
    fs: *FileSystem,
    alloc: mem.Alloc,
    assets: *const Assets,
    io: std.Io,
    cur_scene: *?Scene,
    scene_comp: *PlayerSceneComponent,
    dungeon_comp: *PlayerDungeonComponent,
    target_id: i32,
    entrance_id: i32,
    validate_entrance: bool,
) !?pb.ErrorCode {
    const now = nowSeconds(io);
    const inst = assets.tables.instance_dungeon.getDataById(target_id) orelse return .ErrCreateInstanceHaveNotConfig;

    if (validate_entrance and entrance_id != 0) {
        const entrance = assets.tables.instance_dungeon_entrance.getDataById(entrance_id) orelse return .ErrCreateInstanceHaveNotEntranceConfig;
        if (!containsI32(entrance.InstanceDungeonList, target_id)) return .ErrCreateInstanceNotContainEntrance;
    }

    if (enterControlBlocked(assets, &dungeon_comp.info, inst, now)) return .ErrCreateInstanceEnterCountNotEnough;

    const old = try file_util.serializeZon(alloc.arena, dungeon_comp.info);

    const current_id = if (cur_scene.*) |*scene| scene.instance_id else scene_comp.last_scene_info.instance_id;
    if (current_id != inst.Id) {
        if (assets.tables.instance_dungeon.getDataById(current_id)) |cur_cfg| {
            if (cur_cfg.InstType != 2) dungeon_comp.info.origin_instance_id = current_id;
        } else if (current_id > 0) {
            dungeon_comp.info.origin_instance_id = current_id;
        }
        if (dungeon_comp.info.origin_instance_id <= 0 or dungeon_comp.info.origin_instance_id == inst.Id) {
            dungeon_comp.info.origin_instance_id = defaultOrigin(assets);
        }
    }

    dungeon_comp.info.current_instance_id = inst.Id;
    dungeon_comp.info.run_id = if (dungeon_comp.info.run_id == std.math.maxInt(i64)) 1 else dungeon_comp.info.run_id + 1;
    dungeon_comp.info.claimed_run_id = 0;
    dungeon_comp.pending_teleport_instance_id = 0;
    dungeon_comp.teleport_action_inc_id = 0;
    // Switching to any other dungeon ends a CyberPunk run; entering 6090 again
    // starts a fresh one in onInstPrewarEnterRequest when the stage id arrives.
    if (cyberpunk.stageRowForInstance(assets, inst.Id) == null) cyberpunk.clearRun(dungeon_comp);
    // Traditional Lord Gym: instances 3924..3927 all host the same six-entrance
    // content, so the chosen gym id comes from the 16902 begin request kept on
    // the session. Entering anything else drops it.
    if (inst.InstSubType != 48) {
        dungeon_comp.lord_gym_id = 0;
        dungeon_comp.lord_gym_started_sec = 0;
        dungeon_comp.lord_gym_result_sent = false;
    }
    // WheelTower: instances 107700001/107700002 (InstSubType 47) are shared by
    // all nine cycles and both modes, so the level id comes from the prewar
    // enter request. Entering anything else drops it.
    if (inst.InstSubType != 47) dungeon_comp.clearWheelRun();

    const consumed = bumpEnterOnEnter(&dungeon_comp.info, alloc.gpa, assets, inst, now) catch |err| {
        restoreDungeon(&dungeon_comp.info, old, alloc.gpa);
        return err;
    };
    dungeon_comp.save(fs, alloc.arena) catch |err| {
        restoreDungeon(&dungeon_comp.info, old, alloc.gpa);
        return err;
    };

    try switchToInstance(conn, alloc, io, fs, scene_comp, events, inst, true, true);
    if (consumed) try pushEnterInfoUpdate(conn, alloc, io, &dungeon_comp.info, assets, now);
    return null;
}

pub fn onInstPrewarEnterRequest(
    txn: *Transaction(pb.InstPrewarEnterRequest),
    events: *EventQueue,
    fs: *FileSystem,
    alloc: mem.Alloc,
    assets: *const Assets,
    io: std.Io,
    cur_scene: *?Scene,
    scene_comp: *PlayerSceneComponent,
    dungeon_comp: *PlayerDungeonComponent,
) !void {
    const failure = enterInstance(
        txn.conn,
        events,
        fs,
        alloc,
        assets,
        io,
        cur_scene,
        scene_comp,
        dungeon_comp,
        txn.message.InstanceId,
        txn.message.EntranceId,
        true,
    ) catch |err| {
        log.err("prewar enter failed: {t}", .{err});
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };
    if (failure) |code| {
        txn.respond(.{ .ErrorCode = code });
        return;
    }
    if (txn.message.RoleList.items.len > 0) {
        dungeon_comp.setTowerRoles(txn.message.RoleList.items);
    }
    dungeon_comp.clearTowerBabelSelection();
    if (txn.message.Sah) |sah| {
        if (sah.iY_) |content| {
            dungeon_comp.setTowerBabelSelection(content.ELl, content.TLl.items, content.ajC.items);
            log.info("prewar enter f7 selection: levelId={d} buffs={d} skillBranches={d}", .{
                content.ELl, content.TLl.items.len, content.ajC.items.len,
            });
        }
        // WheelTower sends the chosen NewTowerLevel.Id here.  Instances
        // 107700001/107700002 (InstSubType 47) are shared by all nine cycles
        // and both modes, so this is the only place the level id can come from.
        if (sah.orf) |content| {
            if (content.K4s) |run| {
                dungeon_comp.beginWheelRun(run.F1, run.F2, nowSeconds(io));
                log.info("prewar enter wheel tower level={d} round={d} team={d}", .{
                    run.F1, run.F2, run.F4.items.len,
                });
            }
        }
        // CyberPunk AdamSmasher sends the chosen EdgeRunnerLordGym.Id here.
        // InstanceDungeon 6090 hosts all six difficulties and carries no
        // per-stage field, so this is the only place the id can come from.
        if (sah.p8p) |stage| {
            cyberpunk.beginRun(dungeon_comp, stage.C8p, nowSeconds(io));
            log.info("prewar enter cyberpunk stage {d}", .{stage.C8p});
        }
    }
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn onInstTeleportRequest(
    txn: *Transaction(pb.InstTeleportRequest),
    events: *EventQueue,
    fs: *FileSystem,
    alloc: mem.Alloc,
    assets: *const Assets,
    io: std.Io,
    cur_scene: *?Scene,
    scene_comp: *PlayerSceneComponent,
    dungeon_comp: *PlayerDungeonComponent,
) !void {
    const pending = dungeon_comp.pending_teleport_instance_id;
    const action_matches = txn.message.ActionIncId == 0 or txn.message.ActionIncId == dungeon_comp.teleport_action_inc_id;
    if (pending <= 0 or !action_matches) {
        txn.respond(.{ .ErrorCode = .RequestParamError });
        return;
    }
    const failure = enterInstance(
        txn.conn,
        events,
        fs,
        alloc,
        assets,
        io,
        cur_scene,
        scene_comp,
        dungeon_comp,
        pending,
        0,
        false,
    ) catch |err| {
        log.err("inst teleport failed: {t}", .{err});
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };
    if (failure) |code| {
        txn.respond(.{ .ErrorCode = code });
        return;
    }
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn onInstReChallengeRequest(
    txn: *Transaction(pb.InstReChallengeRequest),
    events: *EventQueue,
    fs: *FileSystem,
    alloc: mem.Alloc,
    assets: *const Assets,
    io: std.Io,
    cur_scene: *?Scene,
    scene_comp: *PlayerSceneComponent,
    dungeon_comp: *PlayerDungeonComponent,
) !void {
    const scene = cur_scene.* orelse {
        txn.respond(.{ .ErrorCode = .NotInFbInstance });
        return;
    };
    const inst = assets.tables.instance_dungeon.getDataById(scene.instance_id) orelse {
        txn.respond(.{ .ErrorCode = .ErrInstanceConfigNotFound });
        return;
    };
    if (inst.InstType != 2) {
        txn.respond(.{ .ErrorCode = .NotInFbInstance });
        return;
    }

    const now = nowSeconds(io);
    if (enterControlBlocked(assets, &dungeon_comp.info, inst, now)) {
        txn.respond(.{ .ErrorCode = .ErrCreateInstanceEnterCountNotEnough });
        return;
    }

    const old = file_util.serializeZon(alloc.arena, dungeon_comp.info) catch |err| {
        log.err("rechallenge snapshot failed: {t}", .{err});
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };
    dungeon_comp.info.current_instance_id = inst.Id;
    dungeon_comp.info.run_id = if (dungeon_comp.info.run_id == std.math.maxInt(i64)) 1 else dungeon_comp.info.run_id + 1;
    dungeon_comp.info.claimed_run_id = 0;
    dungeon_comp.pending_teleport_instance_id = 0;
    dungeon_comp.teleport_action_inc_id = 0;

    const consumed = bumpEnterOnEnter(&dungeon_comp.info, alloc.gpa, assets, inst, now) catch |err| {
        log.err("rechallenge enter control failed: {t}", .{err});
        restoreDungeon(&dungeon_comp.info, old, alloc.gpa);
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };
    dungeon_comp.save(fs, alloc.arena) catch |err| {
        log.err("rechallenge save failed: {t}", .{err});
        restoreDungeon(&dungeon_comp.info, old, alloc.gpa);
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };

    switchToInstance(txn.conn, alloc, io, fs, scene_comp, events, inst, true, true) catch |err| {
        log.err("rechallenge scene switch failed: {t}", .{err});
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };
    if (consumed) try pushEnterInfoUpdate(txn.conn, alloc, io, &dungeon_comp.info, assets, now);
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn onInstLeaveRequest(
    txn: *Transaction(pb.InstLeaveRequest),
    events: *EventQueue,
    fs: *FileSystem,
    alloc: mem.Alloc,
    assets: *const Assets,
    io: std.Io,
    cur_scene: *?Scene,
    scene_comp: *PlayerSceneComponent,
    dungeon_comp: *PlayerDungeonComponent,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
) !void {
    const code = try leaveInstance(
        txn,
        events,
        fs,
        alloc,
        assets,
        io,
        cur_scene,
        scene_comp,
        dungeon_comp,
        basic_comp,
        inventory_comp,
        null,
    );
    txn.respond(.{ .ErrorCode = code });
}

/// Shared body of 21028 (InstLeaveRequest) and 22854 (mowing exit). The two
/// requests carry different response types, so the body returns the code and
/// each caller answers in its own type. `require_sub_type` narrows the exit to
/// one dungeon family so a stray request cannot pull the player out of a
/// different instance.
pub fn leaveInstance(
    txn: anytype,
    events: *EventQueue,
    fs: *FileSystem,
    alloc: mem.Alloc,
    assets: *const Assets,
    io: std.Io,
    cur_scene: *?Scene,
    scene_comp: *PlayerSceneComponent,
    dungeon_comp: *PlayerDungeonComponent,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    require_sub_type: ?i32,
) !pb.ErrorCode {
    const scene = cur_scene.* orelse return .NotInFbInstance;
    const inst = assets.tables.instance_dungeon.getDataById(scene.instance_id) orelse return .NotInFbInstance;
    if (inst.InstType != 2) return .NotInFbInstance;
    if (require_sub_type) |want| {
        if (inst.InstSubType != want) return .Success;
    }

    var origin = dungeon_comp.info.origin_instance_id;
    if (origin <= 0 or origin == inst.Id or assets.tables.instance_dungeon.getDataById(origin) == null) {
        origin = defaultOrigin(assets);
    }

    const old = file_util.serializeZon(alloc.arena, dungeon_comp.info) catch |err| {
        log.err("leave snapshot failed: {t}", .{err});
        return .InternalError;
    };
    dungeon_comp.info.current_instance_id = 0;
    dungeon_comp.info.claimed_run_id = 0;
    _ = DungeonInfo.recordFinish(&dungeon_comp.info, alloc.gpa, inst.Id, dungeon_comp.info.run_id) catch |err| {
        log.err("leave finish record failed: {t}", .{err});
        restoreDungeon(&dungeon_comp.info, old, alloc.gpa);
        return .InternalError;
    };
    dungeon_comp.pending_teleport_instance_id = 0;
    dungeon_comp.teleport_action_inc_id = 0;
    dungeon_comp.save(fs, alloc.arena) catch |err| {
        log.err("leave save failed: {t}", .{err});
        restoreDungeon(&dungeon_comp.info, old, alloc.gpa);
        return .InternalError;
    };

    // Rogue weekly cycles settle on leave: the cycle row naming this instance
    // pays its BaseScore onto the weekly challenge meter, capped by MaxScore.
    const score = rogue_weekly.awardScoreForInstance(
        fs,
        io,
        alloc,
        assets,
        txn.conn,
        basic_comp,
        inventory_comp,
        inst.Id,
    ) catch |err| blk: {
        log.err("rogue weekly score settlement failed: {t}", .{err});
        break :blk 0;
    };
    if (score > 0) {
        log.info("rogue weekly score +{d} for player {d} (instance {d})", .{
            score,
            basic_comp.player_id,
            inst.Id,
        });
    }

    // CyberPunk AdamSmasher settles on the clear; leaving without one is a
    // failure and has to be told to the client, which is sitting in the result
    // view waiting for 24470. The stage id is what the enter request carried.
    if (dungeon_comp.cyberpunk_stage_id > 0 and !dungeon_comp.cyberpunk_result_sent and
        cyberpunk.stageRowForInstance(assets, inst.Id) != null)
    {
        const stage_id = dungeon_comp.cyberpunk_stage_id;
        dungeon_comp.cyberpunk_result_sent = true;
        cyberpunk.pushResult(
            txn.conn,
            alloc,
            io,
            stage_id,
            false,
            0,
            false,
            false,
            &.{},
        ) catch |err| {
            log.err("arena failure push failed for stage {d}: {t}", .{ stage_id, err });
        };
        log.info("arena left without a clear: player {d} stage {d}", .{ basic_comp.player_id, stage_id });
    }
    cyberpunk.clearRun(dungeon_comp);

    try txn.conn.push(alloc.gpa, io, pb.LeaveSceneNotify{
        .PlayerId = scene_comp.player_id,
        .SceneId = "",
        .TransitionOption = .{},
    });
    scene_comp.last_scene_info.instance_id = origin;
    try saveLastSceneForPlayer(fs, scene_comp, alloc);
    try events.enqueue(.initial_scene_join, .{});
    return .Success;
}

pub fn onExchangeRewardRequest(
    txn: *Transaction(pb.ExchangeRewardRequest),
    fs: *FileSystem,
    alloc: mem.Alloc,
    assets: *const Assets,
    io: std.Io,
    dungeon_comp: *PlayerDungeonComponent,
) !void {
    const now = nowSeconds(io);
    const changed = refreshCycles(&dungeon_comp.info, alloc.gpa, assets, now) catch |err| blk: {
        log.err("exchange reward cycle refresh failed: {t}", .{err});
        break :blk false;
    };
    if (changed) {
        dungeon_comp.save(fs, alloc.arena) catch |err| {
            log.err("exchange reward save failed: {t}", .{err});
        };
    }

    var reward_entries: std.ArrayList(pb.MapEntry(i32, i32)) = .empty;
    for (dungeon_comp.info.reward_counts) |entry| {
        if (entry.value == 0) continue;
        try reward_entries.append(alloc.arena, .{ .key = entry.key, .value = entry.value });
    }
    var share_entries: std.ArrayList(pb.MapEntry(i32, i32)) = .empty;
    for (dungeon_comp.info.shared_counts) |entry| {
        if (entry.value == 0) continue;
        try share_entries.append(alloc.arena, .{ .key = entry.key, .value = entry.value });
    }

    txn.respond(.{
        .ExchangeShareData = share_entries,
        .ExchangeRewardData = reward_entries,
    });
    try pushEnterInfoUpdate(txn.conn, alloc, io, &dungeon_comp.info, assets, now);
}

fn addCurrency(basic_comp: *PlayerBasicComponent, item_id: i32, count: i32) bool {
    switch (item_id) {
        1 => basic_comp.info.attributes.exp +|= count,
        2 => basic_comp.info.attributes.coin +|= count,
        3 => basic_comp.info.attributes.cash_coin +|= count,
        4 => basic_comp.info.attributes.rare_coin +|= count,
        else => return false,
    }
    return true;
}

fn applyClaimMutations(
    alloc: mem.Alloc,
    assets: *const Assets,
    fs: *FileSystem,
    dungeon_comp: *PlayerDungeonComponent,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    reset_comp: *PlayerResetComponent,
    instance: InstanceDungeon,
    grants: []const ClaimGrant,
    cal: i32,
    total_cost: i32,
    now: i64,
) !ClaimResult {
    const gpa = alloc.gpa;
    const arena = alloc.arena;
    const info = &dungeon_comp.info;

    var result: ClaimResult = .{ .instance_id = instance.Id, .cal = cal };
    if (info.current_instance_id != instance.Id or info.run_id == 0) {
        info.current_instance_id = instance.Id;
        info.run_id = if (info.run_id == std.math.maxInt(i64)) 1 else info.run_id + 1;
        info.claimed_run_id = 0;
    }

    var world_level = basic_comp.info.attributes.cur_world_level;
    if (world_level <= 0) world_level = basic_comp.info.attributes.origin_world_level;
    if (world_level <= 0) world_level = 1;

    var raw_items: std.ArrayList(dungeon_reward.RawItem) = .empty;
    for (grants) |grant| {
        const er = assets.tables.exchange_reward.getDataById(grant.er_id) orelse continue;
        const base_count = rewardEffectiveCount(info, grant.er_id, grant.is_weekly, now);
        const next_count = if (base_count == std.math.maxInt(i32)) base_count else base_count + 1;
        try DungeonInfo.setCount(&info.reward_counts, gpa, grant.er_id, next_count);
        if (grant.is_weekly) {
            try DungeonInfo.setCycle(&info.reward_cycles, gpa, grant.er_id, DailyResetScheduler.weekIndex(now));
        }
        try result.reward_notifies.append(arena, .{ .reward_id = grant.er_id, .count = next_count });

        if (er.SharedId > 0) {
            if (assets.tables.exchange_shared.getDataById(er.SharedId)) |shared_row| {
                const base_shared = sharedEffectiveCount(info, assets, er.SharedId, now);
                const next_shared = if (base_shared == std.math.maxInt(i32)) base_shared else base_shared + 1;
                try DungeonInfo.setCount(&info.shared_counts, gpa, er.SharedId, next_shared);
                try DungeonInfo.setCycle(&info.shared_cycles, gpa, er.SharedId, cycleForResetTime(shared_row.ResetTimeId, now));
                try result.shared_notifies.append(arena, .{ .shared_id = er.SharedId, .count = next_shared });
            }
        }

        const package_id = dungeon_reward.selectRewardPackage(er, world_level);
        try dungeon_reward.collectFixedItems(assets, package_id, cal, &raw_items, arena);
    }

    _ = try bumpEnterOnClaim(info, gpa, assets, instance, now);

    if (total_cost > 0) {
        const cp = assets.tables.common_params;
        _ = reset_comp.info.applyEnergyRegen(
            now,
            cp.renew_energy_timespan,
            cp.renew_energy_limit,
            cp.store_energy_timespan,
            cp.store_energy_limit,
        );
        const spent = ResetInfo.spend(&reset_comp.info, total_cost, now);
        if (spent != total_cost) return error.EnergySpendMismatch;
        result.energy_spent = true;
    }

    for (raw_items.items) |raw| {
        try result.items.append(arena, .{
            .id = raw.id,
            .count = raw.count,
            .notify_count = raw.count,
            .added = true,
            .is_currency = false,
        });
    }

    for (result.items.items) |*item| {
        if (item.id >= 1 and item.id <= 4) {
            _ = addCurrency(basic_comp, item.id, item.count);
            item.is_currency = true;
            item.added = true;
            item.notify_count = item.count;
            if (item.id == 1) result.exp_changed = true;
        } else {
            const old_count = inventory_comp.info.normalItemCount(item.id);
            try InventoryInfo.addNormalItem(&inventory_comp.info, gpa, item.id, item.count);
            item.added = old_count == 0;
            item.notify_count = addClampedI32(old_count, item.count);
        }
    }

    if (result.exp_changed) {
        const old_world = basic_comp.info.attributes.cur_world_level;
        const old_origin = basic_comp.info.attributes.origin_world_level;
        _ = player_level.applyExp(assets, basic_comp);
        result.world_changed = basic_comp.info.attributes.cur_world_level != old_world or
            basic_comp.info.attributes.origin_world_level != old_origin;
    }

    _ = try DungeonInfo.recordFinish(info, gpa, instance.Id, info.run_id);
    info.claimed_run_id = info.run_id;
    if (instance.WorldDungeonSubType == tacet_field_world_sub_type) {
        daily_progress.bump(.{
            .gpa = gpa,
            .arena = arena,
            .fs = fs,
            .player_id = basic_comp.player_id,
        }, .tacet_field, 1);
    }
    return result;
}
fn persistClaim(
    fs: *FileSystem,
    alloc: mem.Alloc,
    dungeon_comp: *PlayerDungeonComponent,
    reset_comp: *PlayerResetComponent,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
) !void {
    try dungeon_comp.save(fs, alloc.arena);
    const reset_path = try std.fmt.allocPrint(alloc.arena, "player/{d}/{s}", .{ reset_comp.player_id, ResetInfo.data_path });
    try comp_util.saveStruct(fs, reset_comp.info, reset_path, alloc.arena);
    const basic_path = try std.fmt.allocPrint(alloc.arena, "player/{d}/basic_info", .{basic_comp.player_id});
    try comp_util.saveStruct(fs, basic_comp.info, basic_path, alloc.arena);
    const inv_path = try std.fmt.allocPrint(alloc.arena, "player/{d}/{s}", .{ inventory_comp.player_id, InventoryInfo.data_path });
    try comp_util.saveStruct(fs, inventory_comp.info, inv_path, alloc.arena);
}

fn writeOldFile(fs: *FileSystem, path: []const u8, content: [:0]const u8) void {
    fs.writeFile(path, content) catch |err| {
        log.err("failed to rollback {s}: {t}", .{ path, err });
    };
}

fn rollbackFiles(fs: *FileSystem, alloc: mem.Alloc, player_id: i32, old: Snapshot) void {
    const arena = alloc.arena;
    const dungeon_path = std.fmt.allocPrint(arena, "player/{d}/{s}", .{ player_id, DungeonInfo.data_path }) catch return;
    writeOldFile(fs, dungeon_path, old.dungeon);
    const reset_path = std.fmt.allocPrint(arena, "player/{d}/{s}", .{ player_id, ResetInfo.data_path }) catch return;
    writeOldFile(fs, reset_path, old.reset);
    const basic_path = std.fmt.allocPrint(arena, "player/{d}/basic_info", .{player_id}) catch return;
    writeOldFile(fs, basic_path, old.basic);
    const inv_path = std.fmt.allocPrint(arena, "player/{d}/{s}", .{ player_id, InventoryInfo.data_path }) catch return;
    writeOldFile(fs, inv_path, old.inventory);
}

fn pushClaimNotifications(
    conn: *Connection,
    alloc: mem.Alloc,
    io: std.Io,
    assets: *const Assets,
    result: *const ClaimResult,
    info: *const DungeonInfo,
    reset_info: *const ResetInfo,
    basic_comp: *PlayerBasicComponent,
    now: i64,
) !void {
    try conn.push(alloc.gpa, io, pb.InstResultNotify{
        .ResultType = 0,
        .Success = true,
        .RewardHaveTake = true,
        .InstanceId = result.instance_id,
    });

    var settle_items: std.ArrayList(pb.InstSettleRewardItem) = .empty;
    for (result.items.items) |item| {
        try settle_items.append(alloc.arena, .{
            .W9n = 0,
            .L8n = item.id,
            .m9n = item.count,
            .b9n = 0,
        });
    }
    var settle_map: std.ArrayList(pb.MapEntry(i32, pb.InstSettleRewardItemList)) = .empty;
    try settle_map.append(alloc.arena, .{
        .key = 0,
        .value = .{ .O9n = settle_items },
    });
    try conn.push(alloc.gpa, io, pb.InstSettleRewardNotify{
        .DoubleType = 0,
        .RewardItems = settle_map,
        .TimeNotEnough = false,
        .Magnification = result.cal,
        .HasReward = true,
    });

    for (result.reward_notifies.items) |notify| {
        try conn.push(alloc.gpa, io, pb.ExchangeRewardNotify{
            .Count = notify.count,
            .RewardId = notify.reward_id,
        });
    }

    if (result.shared_notifies.items.len != 0) {
        var share_entries: std.ArrayList(pb.MapEntry(i32, i32)) = .empty;
        for (result.shared_notifies.items) |notify| {
            try share_entries.append(alloc.arena, .{ .key = notify.shared_id, .value = notify.count });
        }
        try conn.push(alloc.gpa, io, pb.ExchangeShareNotify{ .SharedCounts = share_entries });
    }

    try pushEnterInfoUpdate(conn, alloc, io, info, assets, now);

    if (result.energy_spent) {
        var update_info: std.ArrayList(pb.EnergyInfo) = .empty;
        try update_info.append(alloc.arena, .{
            .EnergyCount = reset_info.waveplate,
            .LastRenewEnergyTime = clampTimestamp(reset_info.last_energy_renew),
            .EnergyType = 5,
        });
        try update_info.append(alloc.arena, .{
            .EnergyCount = reset_info.waveplate_overflow,
            .LastRenewEnergyTime = clampTimestamp(reset_info.last_overflow_renew),
            .EnergyType = 6,
        });
        try conn.push(alloc.gpa, io, pb.EnergyUpdateNotify{ .UpdateInfo = update_info });
    }

    var added: std.ArrayList(pb.NormalItem) = .empty;
    var updated: std.ArrayList(pb.NormalItem) = .empty;
    for (result.items.items) |item| {
        const normal_item: pb.NormalItem = .{
            .Id = item.id,
            .Count = item.notify_count,
            .ExpireTime = 0,
        };
        if (item.added) {
            try added.append(alloc.arena, normal_item);
        } else {
            try updated.append(alloc.arena, normal_item);
        }
    }
    if (added.items.len != 0) {
        try conn.push(alloc.gpa, io, pb.NormalItemAddNotify{
            .NormalItemList = added,
            .NoTips = false,
            .Reason = 0,
        });
    }
    if (updated.items.len != 0) {
        try conn.push(alloc.gpa, io, pb.NormalItemUpdateNotify{
            .NormalItemList = updated,
            .NoTips = false,
        });
    }
    if (result.exp_changed) {
        try player_level.pushAttributes(conn, alloc, io, basic_comp.info.attributes, result.world_changed);
    }
}

pub fn onInstExchangeRewardRequest(
    txn: *Transaction(pb.InstExchangeRewardRequest),
    cur_scene: *?Scene,
    fs: *FileSystem,
    alloc: mem.Alloc,
    assets: *const Assets,
    io: std.Io,
    dungeon_comp: *PlayerDungeonComponent,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    reset_comp: *PlayerResetComponent,
) !void {
    const now = nowSeconds(io);
    const scene = cur_scene.* orelse {
        txn.respond(.{ .ErrorCode = .NotInFbInstance });
        return;
    };
    const instance = assets.tables.instance_dungeon.getDataById(scene.instance_id) orelse {
        txn.respond(.{ .ErrorCode = .ErrInstanceConfigNotFound });
        return;
    };
    if (instance.InstType != 2) {
        txn.respond(.{ .ErrorCode = .NotInFbInstance });
        return;
    }

    if (dungeon_comp.info.current_instance_id == instance.Id and
        dungeon_comp.info.run_id != 0 and
        dungeon_comp.info.claimed_run_id == dungeon_comp.info.run_id)
    {
        txn.respond(.{ .ErrorCode = .Success });
        return;
    }

    const cal: i32 = if (txn.message.Cal == 0) 1 else txn.message.Cal;
    if (cal != 1 and cal != 2) {
        txn.respond(.{ .ErrorCode = .ErrMultiInstExchangeCountErr });
        return;
    }
    if (cal == 2) {
        if (!containsI32(assets.tables.common_params.MultiExchangeInstType, instance.InstSubType)) {
            txn.respond(.{ .ErrorCode = .ErrMultiInstExchangeTypeErr });
            return;
        }
        if (!containsI32(assets.tables.common_params.MultiExchangeCount, 2)) {
            txn.respond(.{ .ErrorCode = .ErrMultiInstExchangeCountErr });
            return;
        }
    }

    const normal_id = instance.RewardId;
    const first_id = instance.FirstRewardId;
    if (normal_id <= 0 and first_id <= 0) {
        txn.respond(.{ .ErrorCode = .InstPlayExchangeRewardNotExist });
        return;
    }
    if (normal_id > 0 and assets.tables.exchange_reward.getDataById(normal_id) == null) {
        txn.respond(.{ .ErrorCode = .InstPlayExchangeRewardNotExist });
        return;
    }
    if (first_id > 0 and assets.tables.exchange_reward.getDataById(first_id) == null) {
        txn.respond(.{ .ErrorCode = .InstPlayExchangeRewardNotExist });
        return;
    }

    if (claimControlBlocked(assets, &dungeon_comp.info, instance, now)) {
        txn.respond(.{ .ErrorCode = .ErrNotHaveGetRewardCount });
        return;
    }

    const weekly = isWeeklyInstance(assets, instance);
    var grants_buf: [2]ClaimGrant = undefined;
    var grant_len: usize = 0;

    if (first_id > 0 and first_id == normal_id) {
        const er = assets.tables.exchange_reward.getDataById(first_id).?;
        if (entryAvailable(&dungeon_comp.info, assets, er, weekly, now)) {
            grants_buf[grant_len] = .{ .er_id = first_id, .is_weekly = weekly };
            grant_len += 1;
        }
    } else {
        if (first_id > 0) {
            const er = assets.tables.exchange_reward.getDataById(first_id).?;
            if (entryAvailable(&dungeon_comp.info, assets, er, weekly, now)) {
                grants_buf[grant_len] = .{ .er_id = first_id, .is_weekly = weekly };
                grant_len += 1;
            }
        }
        if (normal_id > 0) {
            const er = assets.tables.exchange_reward.getDataById(normal_id).?;
            if (entryAvailable(&dungeon_comp.info, assets, er, weekly, now)) {
                grants_buf[grant_len] = .{ .er_id = normal_id, .is_weekly = weekly };
                grant_len += 1;
            }
        }
    }
    if (grant_len == 0) {
        txn.respond(.{ .ErrorCode = .ErrNotHaveGetRewardCount });
        return;
    }

    var total_cost: i32 = 0;
    if (normal_id > 0) {
        const normal_er = assets.tables.exchange_reward.getDataById(normal_id).?;
        const unit_cost = normal_er.Cost.map.get(5) orelse 0;
        if (unit_cost > 0) {
            const scaled = @as(i64, unit_cost) * @as(i64, cal);
            if (scaled > std.math.maxInt(i32)) {
                txn.respond(.{ .ErrorCode = .RequestParamError });
                return;
            }
            total_cost = @intCast(scaled);
        }
    }

    if (total_cost > 0) {
        var temp = reset_comp.info;
        const cp = assets.tables.common_params;
        _ = temp.applyEnergyRegen(
            now,
            cp.renew_energy_timespan,
            cp.renew_energy_limit,
            cp.store_energy_timespan,
            cp.store_energy_limit,
        );
        const available = @as(i64, temp.waveplate) + @as(i64, temp.waveplate_overflow);
        if (available < total_cost) {
            txn.respond(.{ .ErrorCode = .ErrExchangeRewardCostItemNotEnough });
            return;
        }
    }

    const old_dungeon = file_util.serializeZon(alloc.arena, dungeon_comp.info) catch |err| {
        log.err("claim snapshot dungeon failed: {t}", .{err});
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };
    const old_reset = file_util.serializeZon(alloc.arena, reset_comp.info) catch |err| {
        log.err("claim snapshot reset failed: {t}", .{err});
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };
    const old_basic = file_util.serializeZon(alloc.arena, basic_comp.info) catch |err| {
        log.err("claim snapshot basic failed: {t}", .{err});
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };
    const old_inventory = file_util.serializeZon(alloc.arena, inventory_comp.info) catch |err| {
        log.err("claim snapshot inventory failed: {t}", .{err});
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };
    const old: Snapshot = .{
        .dungeon = old_dungeon,
        .reset = old_reset,
        .basic = old_basic,
        .inventory = old_inventory,
    };

    var result = applyClaimMutations(
        alloc,
        assets,
        fs,
        dungeon_comp,
        basic_comp,
        inventory_comp,
        reset_comp,
        instance,
        grants_buf[0..grant_len],
        cal,
        total_cost,
        now,
    ) catch |err| {
        log.err("claim mutation failed: {t}", .{err});
        rollbackStates(alloc.gpa, old, dungeon_comp, reset_comp, basic_comp, inventory_comp);
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };

    persistClaim(fs, alloc, dungeon_comp, reset_comp, basic_comp, inventory_comp) catch |err| {
        log.err("claim persistence failed: {t}", .{err});
        rollbackStates(alloc.gpa, old, dungeon_comp, reset_comp, basic_comp, inventory_comp);
        rollbackFiles(fs, alloc, dungeon_comp.player_id, old);
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };

    pushClaimNotifications(
        txn.conn,
        alloc,
        io,
        assets,
        &result,
        &dungeon_comp.info,
        &reset_comp.info,
        basic_comp,
        now,
    ) catch |err| {
        log.err("claim notify failed: {t}", .{err});
    };

    txn.respond(.{ .ErrorCode = .Success });
}
