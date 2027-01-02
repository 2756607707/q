const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const mem = @import("../../mem.zig");
const EventQueue = @import("../EventQueue.zig");
const Connection = @import("../../network/Connection.zig");
const Assets = @import("../../data/Assets.zig");
const PlayerResetComponent = @import("../component/player/PlayerResetComponent.zig");
const PlayerGachaComponent = @import("../component/player/PlayerGachaComponent.zig");
const PlayerMotorComponent = @import("../component/player/PlayerMotorComponent.zig");
const PlayerLivenessComponent = @import("../component/player/PlayerLivenessComponent.zig");
const PlayerBattlePassComponent = @import("../component/player/PlayerBattlePassComponent.zig");
const PlayerItemExchangeComponent = @import("../component/player/PlayerItemExchangeComponent.zig");
const PlayerDungeonComponent = @import("../component/player/PlayerDungeonComponent.zig");
const GachaInfo = @import("../../fs/GachaInfo.zig");
const DungeonInfo = @import("../../fs/DungeonInfo.zig");
const comp_util = @import("../component/comp_util.zig");
const DailyResetScheduler = @import("../schedulers/DailyResetScheduler.zig");

const FileSystem = common.FileSystem;
const log = std.log.scoped(.daily_reset);

fn nowSeconds(io: std.Io) i64 {
    const realtime_clock: std.Io.Clock = .real;
    return realtime_clock.now(io).toSeconds();
}

fn clampTimestamp(unix_seconds: i64) i32 {
    if (unix_seconds <= 0) return 0;
    return std.math.cast(i32, unix_seconds) orelse std.math.maxInt(i32);
}

fn pushEnergy(
    conn: *Connection,
    alloc: mem.Alloc,
    io: std.Io,
    reset_comp: *const PlayerResetComponent,
) !void {
    var update_info: std.ArrayList(pb.EnergyInfo) = .empty;
    defer update_info.deinit(alloc.gpa);
    try update_info.append(alloc.gpa, .{
        .EnergyCount = reset_comp.info.waveplate,
        .LastRenewEnergyTime = clampTimestamp(reset_comp.info.last_energy_renew),
        .EnergyType = 5,
    });
    try update_info.append(alloc.gpa, .{
        .EnergyCount = reset_comp.info.waveplate_overflow,
        .LastRenewEnergyTime = clampTimestamp(reset_comp.info.last_overflow_renew),
        .EnergyType = 6,
    });
    try conn.push(alloc.gpa, io, pb.EnergyUpdateNotify{ .UpdateInfo = update_info });
}

fn refreshDungeonCycles(
    info: *DungeonInfo,
    gpa: std.mem.Allocator,
    assets: *const Assets,
    now: i64,
) !bool {
    var changed = false;
    const day = DailyResetScheduler.dayIndex(now);
    const week = DailyResetScheduler.weekIndex(now);

    for (info.reward_cycles) |*entry| {
        if (entry.value == week) continue;
        try DungeonInfo.setCount(&info.reward_counts, gpa, entry.key, 0);
        entry.value = week;
        changed = true;
    }

    for (info.shared_cycles) |*entry| {
        const row = assets.tables.exchange_shared.getDataById(entry.key) orelse continue;
        const current: i64 = switch (row.ResetTimeId) {
            2 => week,
            else => day,
        };
        if (entry.value == current) continue;
        try DungeonInfo.setCount(&info.shared_counts, gpa, entry.key, 0);
        entry.value = current;
        changed = true;
    }

    for (info.enter_cycles) |*entry| {
        const row = assets.tables.instance_enter_control.getDataById(entry.key) orelse continue;
        if (row.EnterCountConsumeType != 2) continue;
        if (entry.value == day) continue;
        try DungeonInfo.setCount(&info.enter_counts, gpa, entry.key, 0);
        entry.value = day;
        changed = true;
    }

    return changed;
}

fn dungeonEnterEffectiveCount(
    info: *const DungeonInfo,
    assets: *const Assets,
    control_id: i32,
    now: i64,
) i32 {
    const count = DungeonInfo.getCount(info.enter_counts, control_id);
    const row = assets.tables.instance_enter_control.getDataById(control_id) orelse return count;
    if (row.EnterCountConsumeType != 2) return count;
    const cycle = DungeonInfo.getCycle(info.enter_cycles, control_id);
    const current = DailyResetScheduler.dayIndex(now);
    if (cycle != 0 and cycle != current) return 0;
    return count;
}

fn pushDungeonEnterInfos(
    conn: *Connection,
    alloc: mem.Alloc,
    io: std.Io,
    info: *const DungeonInfo,
    assets: *const Assets,
    now: i64,
) !void {
    var list: std.ArrayList(pb.InstEnterInfoPb) = .empty;
    try list.ensureTotalCapacity(alloc.arena, assets.tables.instance_enter_control.items.len);
    for (assets.tables.instance_enter_control.items) |row| {
        list.appendAssumeCapacity(.{
            .Id = row.Id,
            .ChallengedTimes = dungeonEnterEffectiveCount(info, assets, row.Id, now),
        });
    }
    try conn.push(alloc.gpa, io, pb.InstDataNotify{ .EnterInfos = list });
}

pub fn onDailyResetDue(
    _: EventQueue.Dequeue(.daily_reset_due),
    conn: *Connection,
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    reset_comp: *PlayerResetComponent,
    gacha_comp: *PlayerGachaComponent,
    motor_comp: *PlayerMotorComponent,
    liveness_comp: *PlayerLivenessComponent,
    item_exchange_comp: *PlayerItemExchangeComponent,
    dungeon_comp: *PlayerDungeonComponent,
) !void {
    const now = nowSeconds(io);
    if (!DailyResetScheduler.dailyDue(reset_comp.info, now)) return;

    reset_comp.info.last_daily_reset = now;
    const params = assets.tables.common_params;
    _ = reset_comp.info.applyEnergyRegen(
        now,
        params.renew_energy_timespan,
        params.renew_energy_limit,
        params.store_energy_timespan,
        params.store_energy_limit,
    );

    for (gacha_comp.info.banners) |*banner| {
        banner.daily_pulls = 0;
    }
    motor_comp.info.daily_exp_gain = 0;
    const motor_limit = params.MotorExpMonsterDropDailyLimit;
    if (motor_limit > 0 and motor_comp.info.daily_exp_limit != motor_limit) {
        motor_comp.info.daily_exp_limit = motor_limit;
    }

    const day = DailyResetScheduler.dayIndex(now);
    try liveness_comp.info.resetDaily(alloc.gpa);
    liveness_comp.info.last_reset_day = day;
    try liveness_comp.save(fs, alloc.arena);

    if (item_exchange_comp.info.ensureDay(day)) {
        try item_exchange_comp.save(fs, alloc.arena);
    }

    const dungeon_changed = try refreshDungeonCycles(&dungeon_comp.info, alloc.gpa, assets, now);
    if (dungeon_changed) {
        try dungeon_comp.save(fs, alloc.arena);
    }

    try reset_comp.save(fs, alloc.arena);
    const gacha_path = try std.fmt.allocPrint(alloc.arena, "player/{}/{s}", .{
        gacha_comp.player_id,
        GachaInfo.data_path,
    });
    try comp_util.saveStruct(fs, gacha_comp.info, gacha_path, alloc.arena);
    try motor_comp.save(fs, alloc.arena);

    pushEnergy(conn, alloc, io, reset_comp) catch |err| {
        log.err("failed to push energy after daily reset: {t}", .{err});
    };
    // `resetDaily` just zeroed the task list and the counter. Without a push the
    // client keeps showing yesterday's panel until the player reopens it.
    // `liveness_helper.Context` requires the inventory/quest/echo components
    // that rebuild a full panel, and this queue does not carry them, so send the
    // counter message the helper would send for `include_panel = false`.
    conn.push(alloc.gpa, io, pb.LivenessCountUpdateNotify{
        .LivenessCount = liveness_comp.info.liveness_count,
    }) catch |err| {
        log.err("failed to push liveness count after daily reset: {t}", .{err});
    };
    if (dungeon_changed) {
        pushDungeonEnterInfos(conn, alloc, io, &dungeon_comp.info, assets, now) catch |err| {
            log.err("failed to push dungeon enter infos after daily reset: {t}", .{err});
        };
    }
    log.info("daily reset applied to player {d} at {d}", .{ reset_comp.player_id, now });
}

pub fn onWeeklyResetDue(
    _: EventQueue.Dequeue(.weekly_reset_due),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    reset_comp: *PlayerResetComponent,
    battle_pass_comp: *PlayerBattlePassComponent,
) !void {
    const now = nowSeconds(io);
    if (!DailyResetScheduler.weeklyDue(reset_comp.info, now)) return;

    reset_comp.info.last_weekly_reset = now;
    battle_pass_comp.info.week_exp = 0;
    battle_pass_comp.info.week_index = -1;

    try battle_pass_comp.save(fs, alloc.arena);
    try reset_comp.save(fs, alloc.arena);
    log.info("weekly reset applied to player {d} at {d}", .{ reset_comp.player_id, now });
}
