const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const mem = @import("../../mem.zig");
const Transaction = @import("../handlers.zig").Transaction;
const Assets = @import("../../data/Assets.zig");
const BattlePassConfig = @import("../../data/tables/BattlePass.zig");
const BattlePassTaskConfig = @import("../../data/tables/BattlePassTask.zig");
const BattlePassRewardConfig = @import("../../data/tables/BattlePassReward.zig");
const PlayerBattlePassComponent = @import("../../logic/component/player/PlayerBattlePassComponent.zig");
const PlayerInventoryComponent = @import("../../logic/component/player/PlayerInventoryComponent.zig");
const PlayerBasicComponent = @import("../../logic/component/player/PlayerBasicComponent.zig");
const PlayerMailComponent = @import("../../logic/component/player/PlayerMailComponent.zig");
const PlayerResetComponent = @import("../../logic/component/player/PlayerResetComponent.zig");
const PlayerLivenessComponent = @import("../../logic/component/player/PlayerLivenessComponent.zig");
const Connection = @import("../../network/Connection.zig");
const InventoryInfo = @import("../../fs/InventoryInfo.zig");
const LivenessInfo = @import("../../fs/LivenessInfo.zig");
const MailInfo = @import("../../fs/MailInfo.zig");
const file_util = @import("../../fs/file_util.zig");
const comp_util = @import("../../logic/component/comp_util.zig");
const reward = @import("../../logic/helpers/reward.zig");
const daily_progress = @import("../../logic/helpers/daily_progress.zig");
const battle_pass_tasks = @import("../../logic/helpers/battle_pass_tasks.zig");
const DailyResetScheduler = @import("../../logic/schedulers/DailyResetScheduler.zig");

const FileSystem = common.FileSystem;
const log = std.log.scoped(.battle_pass_handler);

const day_seconds: i64 = 24 * 60 * 60;
const battle_pass_exp_item_id: i32 = 8;

fn nowSeconds(io: std.Io) i64 {
    const realtime_clock: std.Io.Clock = .real;
    return realtime_clock.now(io).toSeconds();
}

fn findCurrentConfig(assets: *const Assets) ?*const BattlePassConfig {
    var found: ?*const BattlePassConfig = null;
    for (assets.tables.battle_pass.items) |*row| {
        if (found == null or row.Id > found.?.Id) found = row;
    }
    return found;
}

fn findTaskConfig(assets: *const Assets, task_id: i32) ?*const BattlePassTaskConfig {
    for (assets.tables.battle_pass_task.items) |*row| {
        if (row.TaskId == task_id) return row;
    }
    return null;
}

fn findRewardRow(assets: *const Assets, battle_pass_reward_id: i32, level: i32) ?*const BattlePassRewardConfig {
    for (assets.tables.battle_pass_reward.items) |*row| {
        if (row.BattlePassId == battle_pass_reward_id and row.Level == level) return row;
    }
    return null;
}

const season_seconds: i64 = 42 * day_seconds;
// Client payment requests 16617/23351 are absent from the server proto; unlock
// the paid track server-side with the highest official pay status.
const private_server_pay_status: pb.BattlePassPayStatus = .Advanced;

const ProgressCtx = struct {
    gpa: std.mem.Allocator,
    fs: *FileSystem,
    assets: *const Assets,
    player_id: i32,
    reset_comp: *const PlayerResetComponent,
    liveness_comp: *const PlayerLivenessComponent,
    io: std.Io,
};

fn progressFor(ctx: *const ProgressCtx, spec: *const battle_pass_tasks.Spec) i32 {
    switch (spec.source) {
        .counter => {
            var arena_state = std.heap.ArenaAllocator.init(ctx.gpa);
            defer arena_state.deinit();
            const loaded = file_util.loadZon(
                LivenessInfo,
                ctx.gpa,
                arena_state.allocator(),
                ctx.fs,
                "player/{d}/{s}",
                .{ ctx.player_id, LivenessInfo.data_path },
            ) catch return 0;
            var info = loaded orelse return 0;
            defer info.deinit(ctx.gpa);
            return daily_progress.counterValue(&info, spec.counter);
        },
        .liveness_total => return ctx.liveness_comp.info.liveness_count,
        .waveplate_spent => {
            const now = nowSeconds(ctx.io);
            const day = DailyResetScheduler.dayIndex(now);
            if (ctx.reset_comp.info.waveplate_spent_day != day) return 0;
            return @max(ctx.reset_comp.info.waveplate_spent_today, 0);
        },
    }
}

const SeasonWindow = struct {
    begin: i64,
    end: i64,
};

fn applyPeriodicReset(
    comp: *PlayerBattlePassComponent,
    fs: *FileSystem,
    assets: *const Assets,
    alloc: mem.Alloc,
    io: std.Io,
) !void {
    const now = nowSeconds(io);
    const day = DailyResetScheduler.dayIndex(now);
    const week = DailyResetScheduler.weekIndex(now);
    const day_changed = comp.info.day_index != day;
    const week_changed = comp.info.week_index != week;
    if (!day_changed and !week_changed) return;

    comp.info.day_index = day;
    if (week_changed) {
        comp.info.week_index = week;
        comp.info.week_exp = 0;
    }

    var kept: std.ArrayList(i32) = .empty;
    defer kept.deinit(alloc.gpa);
    for (comp.info.taken_tasks) |task_id| {
        const update_type = if (findTaskConfig(assets, task_id)) |cfg| cfg.UpdateType else 0;
        const expired = (update_type == 1 and day_changed) or (update_type == 2 and week_changed);
        if (!expired) try kept.append(alloc.gpa, task_id);
    }
    if (kept.items.len != comp.info.taken_tasks.len) {
        const new_tasks = try alloc.gpa.dupe(i32, kept.items);
        if (comp.info.taken_tasks.len != 0) alloc.gpa.free(comp.info.taken_tasks);
        comp.info.taken_tasks = new_tasks;
    }
    try comp.save(fs, alloc.arena);
}

fn collectUntaken(
    alloc: mem.Alloc,
    map: *std.array_hash_map.Auto(i32, i32),
    comp: *PlayerBattlePassComponent,
    level: i32,
    bp_type: i32,
    rewards: anytype,
) !void {
    var iterator = rewards.map.iterator();
    while (iterator.next()) |entry| {
        const item_id = entry.key_ptr.*;
        const count = entry.value_ptr.*;
        if (item_id <= 0 or count <= 0) continue;
        if (comp.info.isRewardTaken(level, item_id, bp_type)) continue;
        const gop = try map.getOrPut(alloc.gpa, item_id);
        if (gop.found_existing) {
            gop.value_ptr.* += count;
        } else {
            gop.value_ptr.* = count;
        }
    }
}

fn settleSeasonRewards(
    comp: *PlayerBattlePassComponent,
    fs: *FileSystem,
    assets: *const Assets,
    alloc: mem.Alloc,
    io: std.Io,
    conn: *Connection,
    mail_comp: *PlayerMailComponent,
    now: i64,
) !void {
    const config = findCurrentConfig(assets) orelse return;
    if (comp.info.level <= 0) return;

    var grants: std.array_hash_map.Auto(i32, i32) = .empty;
    defer grants.deinit(alloc.gpa);
    const paid = comp.info.pay_status != 0;
    for (assets.tables.battle_pass_reward.items) |*row| {
        if (row.BattlePassId != config.BattlePassRewardId) continue;
        if (row.Level > comp.info.level) continue;
        try collectUntaken(alloc, &grants, comp, row.Level, @intFromEnum(pb.BattlePassType.Free), row.FreeReward);
        if (paid) {
            try collectUntaken(alloc, &grants, comp, row.Level, @intFromEnum(pb.BattlePassType.Pay), row.PayReward);
        }
    }
    if (grants.count() == 0) return;

    var attachments: std.ArrayList(MailInfo.Attachment) = .empty;
    var iterator = grants.iterator();
    while (iterator.next()) |entry| {
        if (entry.key_ptr.* <= 0 or entry.value_ptr.* <= 0) continue;
        try attachments.append(alloc.arena, .{
            .id = entry.key_ptr.*,
            .count = entry.value_ptr.*,
        });
    }
    if (attachments.items.len == 0) return;

    const settle_mail_id = assets.tables.common_params.BattlePassSettleMail;
    const max_days_cfg = assets.tables.common_params.BattlePassSettleMailMaxTime;
    const max_days: i64 = if (max_days_cfg > 0) @intCast(max_days_cfg) else 30;
    const expiry = now + max_days * day_seconds;
    const mail = try mail_comp.info.add(
        alloc.gpa,
        "战令赛季结算",
        "未领取的战令奖励已通过邮件补发。",
        "系统",
        attachments.items,
        now,
        expiry,
    );
    mail.config_id = settle_mail_id;
    try mail_comp.save(fs, alloc.arena);

    if (@import("mail.zig").buildMailInfosNotify(alloc, mail_comp, fs, now)) |notify| {
        conn.push(alloc.gpa, io, notify) catch |err| {
            log.err("failed to push mail notify after battle pass settlement: {t}", .{err});
        };
    } else |err| {
        log.err("failed to build mail notify after battle pass settlement: {t}", .{err});
    }
    log.info("settled {d} battle pass reward stacks into mail for player {d}", .{
        attachments.items.len,
        comp.player_id,
    });
}

fn ensureSeasonWindow(
    comp: *PlayerBattlePassComponent,
    fs: *FileSystem,
    assets: *const Assets,
    alloc: mem.Alloc,
    io: std.Io,
    conn: *Connection,
    mail_comp: *PlayerMailComponent,
) !SeasonWindow {
    const now = nowSeconds(io);
    const paid_status: i32 = @intFromEnum(private_server_pay_status);
    if (comp.info.begin_time == 0) {
        comp.info.begin_time = now - day_seconds;
        comp.info.day_index = DailyResetScheduler.dayIndex(now);
        comp.info.week_index = DailyResetScheduler.weekIndex(now);
        comp.info.pay_status = paid_status;
        try comp.save(fs, alloc.arena);
    } else if (now < comp.info.begin_time or now >= comp.info.begin_time + season_seconds) {
        const expired = now >= comp.info.begin_time + season_seconds;
        if (expired) {
            settleSeasonRewards(comp, fs, assets, alloc, io, conn, mail_comp, now) catch |err| {
                log.err("failed to settle expired battle pass season for player {d}: {t}", .{
                    comp.player_id,
                    err,
                });
            };
        }
        const config = findCurrentConfig(assets);
        const initial_level: i32 = if (config) |cfg| cfg.InitialLevel else 0;
        comp.info.resetSeason(alloc.gpa, initial_level);
        comp.info.begin_time = now - day_seconds;
        comp.info.day_index = DailyResetScheduler.dayIndex(now);
        comp.info.week_index = DailyResetScheduler.weekIndex(now);
        comp.info.pay_status = paid_status;
        try comp.save(fs, alloc.arena);
        log.info("battle pass season window reset for player {d}", .{comp.player_id});
    } else if (comp.info.pay_status != paid_status) {
        comp.info.pay_status = paid_status;
        try comp.save(fs, alloc.arena);
    }
    return .{ .begin = comp.info.begin_time, .end = comp.info.begin_time + season_seconds };
}

fn inWindow(now: i64, window: SeasonWindow) bool {
    return now >= window.begin and now <= window.end;
}

fn pushTaskNotify(
    conn: *Connection,
    alloc: mem.Alloc,
    io: std.Io,
    assets: *const Assets,
    comp: *PlayerBattlePassComponent,
    task_ids: []const i32,
) !void {
    var tasks: std.ArrayList(pb.BattlePassTaskEntry) = .empty;
    for (task_ids) |task_id| {
        const config = findTaskConfig(assets, task_id) orelse continue;
        try tasks.append(alloc.arena, .{
            .TaskId = config.TaskId,
            .Current = 1,
            .Target = 1,
            .IsFinished = true,
            .IsTaken = comp.info.isTaskTaken(task_id),
        });
    }
    if (tasks.items.len == 0) return;

    try conn.push(alloc.gpa, io, pb.BattlePassTaskNotify{ .Tasks = tasks });
}

pub fn onBattlePassRequest(
    txn: *Transaction(pb.BattlePassRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    bp_comp: *PlayerBattlePassComponent,
    mail_comp: *PlayerMailComponent,
) !void {
    const config = findCurrentConfig(assets) orelse {
        txn.respond(.{ .BattlePass = null, .ErrorCode = .ErrNoValidBattlePass });
        return;
    };

    try applyPeriodicReset(bp_comp, fs, assets, alloc, io);
    const now = nowSeconds(io);
    const window = try ensureSeasonWindow(bp_comp, fs, assets, alloc, io, txn.conn, mail_comp);

    var taken: std.ArrayList(pb.PbBattlePassReward) = .empty;
    for (bp_comp.info.taken_rewards) |item| {
        try taken.append(alloc.arena, .{
            .Level = item.level,
            .ItemId = item.item_id,
            .Type = std.enums.fromInt(pb.BattlePassType, item.bp_type),
        });
    }

    const pay_status = std.enums.fromInt(pb.BattlePassPayStatus, bp_comp.info.pay_status) orelse .NoPaid;
    txn.respond(.{
        .BattlePass = .{
            .InTimeRange = inWindow(now, window),
            .Id = config.Id,
            .Level = bp_comp.info.level,
            .Exp = bp_comp.info.exp,
            .WeeklyTotalExp = bp_comp.info.week_exp,
            .PayStatus = pay_status,
            .TakenRewards = taken,
            .BeginTime = window.begin,
            .EndTime = window.end,
            .RecurringRewards = .empty,
            .HadEnter = bp_comp.info.had_enter,
        },
        .ErrorCode = .Success,
    });
}

pub fn onBattlePassTaskRequest(
    txn: *Transaction(pb.BattlePassTaskRequest),
    assets: *const Assets,
    io: std.Io,
    alloc: mem.Alloc,
    fs: *FileSystem,
    bp_comp: *PlayerBattlePassComponent,
    reset_comp: *const PlayerResetComponent,
    liveness_comp: *const PlayerLivenessComponent,
) !void {
    try applyPeriodicReset(bp_comp, fs, assets, alloc, io);

    const now = nowSeconds(io);
    const day_end = DailyResetScheduler.nextDailyAt(now);

    var progress_ctx = ProgressCtx{
        .gpa = alloc.gpa,
        .fs = fs,
        .assets = assets,
        .player_id = bp_comp.player_id,
        .reset_comp = reset_comp,
        .liveness_comp = liveness_comp,
        .io = io,
    };

    var tasks: std.ArrayList(pb.BattlePassTaskEntry) = .empty;
    for (assets.tables.battle_pass_task.items) |task_cfg| {
        const spec = battle_pass_tasks.specFor(task_cfg.TaskId);
        var current: i32 = 1;
        var target: i32 = 1;
        var finished = true;
        if (spec) |s| {
            target = s.target;
            current = progressFor(&progress_ctx, s);
            if (current > target) current = target;
            finished = current >= target;
        }
        try tasks.append(alloc.arena, .{
            .TaskId = task_cfg.TaskId,
            .Current = current,
            .Target = target,
            .IsFinished = finished,
            .IsTaken = bp_comp.info.isTaskTaken(task_cfg.TaskId),
        });
    }

    txn.respond(.{
        .ErrorCode = .Success,
        .Tasks = tasks,
        .DayEnd = day_end,
        .WeekEnd = DailyResetScheduler.nextWeeklyAt(now),
    });
}

pub fn onBattlePassTaskTakeRequest(
    txn: *Transaction(pb.BattlePassTaskTakeRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    bp_comp: *PlayerBattlePassComponent,
    inventory_comp: *PlayerInventoryComponent,
    basic_comp: *PlayerBasicComponent,
    mail_comp: *PlayerMailComponent,
    reset_comp: *const PlayerResetComponent,
    liveness_comp: *const PlayerLivenessComponent,
) !void {
    const config = findCurrentConfig(assets) orelse {
        txn.respond(.{ .TaskIds = .empty, .ErrorCode = .ErrNoValidBattlePass });
        return;
    };

    const now = nowSeconds(io);
    const window = try ensureSeasonWindow(bp_comp, fs, assets, alloc, io, txn.conn, mail_comp);
    if (!inWindow(now, window)) {
        txn.respond(.{ .TaskIds = .empty, .ErrorCode = .ErrNoValidBattlePass });
        return;
    }

    try applyPeriodicReset(bp_comp, fs, assets, alloc, io);

    const ids = txn.message.TaskIds.items;
    if (ids.len == 0) {
        txn.respond(.{ .TaskIds = .empty, .ErrorCode = .ErrBattlePassTaskNotFound });
        return;
    }

    var progress_ctx = ProgressCtx{
        .gpa = alloc.gpa,
        .fs = fs,
        .assets = assets,
        .player_id = bp_comp.player_id,
        .reset_comp = reset_comp,
        .liveness_comp = liveness_comp,
        .io = io,
    };

    var unique_ids: std.ArrayList(i32) = .empty;
    var seen: std.array_hash_map.Auto(i32, void) = .empty;
    defer seen.deinit(alloc.gpa);
    for (ids) |task_id| {
        if (findTaskConfig(assets, task_id) == null) {
            txn.respond(.{ .TaskIds = .empty, .ErrorCode = .ErrBattlePassTaskNotFound });
            return;
        }
        if (bp_comp.info.isTaskTaken(task_id)) {
            txn.respond(.{ .TaskIds = .empty, .ErrorCode = .ErrBattlePassTaskTaken });
            return;
        }
        if (battle_pass_tasks.specFor(task_id)) |spec| {
            if (progressFor(&progress_ctx, spec) < spec.target) {
                txn.respond(.{ .TaskIds = .empty, .ErrorCode = .ErrBattlePassTaskNotFinished });
                return;
            }
        }
        const gop = try seen.getOrPut(alloc.gpa, task_id);
        if (gop.found_existing) continue;
        try unique_ids.append(alloc.arena, task_id);
    }
    if (unique_ids.items.len == 0) {
        txn.respond(.{ .TaskIds = .empty, .ErrorCode = .ErrBattlePassTaskNotFound });
        return;
    }

    // Persist taken/exp state before granting, so a crash can only lose
    // rewards but never hand the same task out twice on retry.
    var newly_taken: std.ArrayList(i32) = .empty;
    for (unique_ids.items) |task_id| {
        if (!try bp_comp.info.markTaskTaken(alloc.gpa, task_id)) continue;
        const task_config = findTaskConfig(assets, task_id).?;
        var iterator = task_config.TaskReward.map.iterator();
        while (iterator.next()) |entry| {
            const item_id = entry.key_ptr.*;
            const count = entry.value_ptr.*;
            if (item_id == battle_pass_exp_item_id) {
                // UpdateType 0 is the season-long band: its exp is neither
                // clamped by nor counted into the weekly meter. Daily (1) and
                // weekly (2) tasks share the 12000 ceiling, and exp past it is
                // simply not granted.
                if (task_config.UpdateType == 0) {
                    bp_comp.info.addExp(count, config.LevelUpExp, config.LevelLimit);
                } else {
                    const week_limit = if (config.WeekExpLimit > 0)
                        config.WeekExpLimit
                    else
                        @as(i32, 12000);
                    const room = @max(week_limit - bp_comp.info.week_exp, 0);
                    const granted = @min(count, room);
                    if (granted > 0) {
                        bp_comp.info.addExp(granted, config.LevelUpExp, config.LevelLimit);
                        bp_comp.info.week_exp += granted;
                    }
                }
            }
        }
        try newly_taken.append(alloc.arena, task_id);
    }
    try bp_comp.save(fs, alloc.arena);

    for (newly_taken.items) |task_id| {
        const task_config = findTaskConfig(assets, task_id).?;
        var iterator = task_config.TaskReward.map.iterator();
        while (iterator.next()) |entry| {
            const item_id = entry.key_ptr.*;
            const count = entry.value_ptr.*;
            if (item_id == battle_pass_exp_item_id) continue;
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
                log.err("failed to grant battle pass task {d} item {d}: {t}", .{ task_id, item_id, err });
            };
        }
    }

    var taken_ids: std.ArrayList(i32) = .empty;
    try taken_ids.appendSlice(alloc.arena, newly_taken.items);
    txn.respond(.{ .TaskIds = taken_ids, .ErrorCode = .Success });

    try pushTaskNotify(txn.conn, alloc, io, assets, bp_comp, newly_taken.items);
    try txn.conn.push(alloc.gpa, io, pb.BattlePassExpNotify{
        .LevelExp = bp_comp.info.exp,
        .RecurringRewards = .empty,
        .Level = bp_comp.info.level,
        .WeekExp = bp_comp.info.week_exp,
    });

    log.info("player {d} took {d} battle pass tasks", .{ bp_comp.player_id, newly_taken.items.len });
}

pub fn onBattlePassTakeRewardRequest(
    txn: *Transaction(pb.BattlePassTakeRewardRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    bp_comp: *PlayerBattlePassComponent,
    inventory_comp: *PlayerInventoryComponent,
    basic_comp: *PlayerBasicComponent,
    mail_comp: *PlayerMailComponent,
) !void {
    const config = findCurrentConfig(assets) orelse {
        txn.respond(.{ .ErrorCode = .ErrNoValidBattlePass });
        return;
    };

    const now = nowSeconds(io);
    const window = try ensureSeasonWindow(bp_comp, fs, assets, alloc, io, txn.conn, mail_comp);
    if (!inWindow(now, window)) {
        txn.respond(.{ .ErrorCode = .ErrNoValidBattlePass });
        return;
    }

    const bp_type = txn.message.Type orelse .Free;
    const level = txn.message.Level;
    const item_id = txn.message.ItemId;

    const paid = bp_comp.info.pay_status != 0;
    if (bp_type == .Pay and !paid) {
        txn.respond(.{ .ErrorCode = .ErrBattlePassNotPaid });
        return;
    }
    if (level <= 0 or level > config.LevelLimit or level > bp_comp.info.level) {
        txn.respond(.{ .ErrorCode = .ErrBattlePassRewardLocked });
        return;
    }

    const row = findRewardRow(assets, config.BattlePassRewardId, level) orelse {
        txn.respond(.{ .ErrorCode = .ErrBattlePassRewardNotFound });
        return;
    };

    const rewards = if (bp_type == .Pay) row.PayReward else row.FreeReward;
    var count: ?i32 = null;
    var iterator = rewards.map.iterator();
    while (iterator.next()) |entry| {
        if (entry.key_ptr.* == item_id) {
            count = entry.value_ptr.*;
            break;
        }
    }
    const item_count = count orelse {
        txn.respond(.{ .ErrorCode = .ErrBattlePassRewardNotFound });
        return;
    };
    if (item_count <= 0) {
        txn.respond(.{ .ErrorCode = .ErrBattlePassRewardNotFound });
        return;
    }
    if (bp_comp.info.isRewardTaken(level, item_id, @intFromEnum(bp_type))) {
        txn.respond(.{ .ErrorCode = .ErrBattlePassRewardTaken });
        return;
    }

    // Persist before granting: a crash loses at most this reward, never dupes it.
    _ = try bp_comp.info.markRewardTaken(alloc.gpa, level, item_id, @intFromEnum(bp_type));
    try bp_comp.save(fs, alloc.arena);
    reward.grantItem(
        fs,
        txn.conn,
        io,
        alloc,
        assets,
        inventory_comp,
        basic_comp,
        item_id,
        item_count,
    ) catch |err| {
        log.err("failed to grant battle pass reward level {d} item {d}: {t}", .{ level, item_id, err });
    };

    txn.respond(.{ .ErrorCode = .Success });
    log.info("player {d} took battle pass reward level {d} item {d}", .{ bp_comp.player_id, level, item_id });
}

const Grant = struct {
    item_id: i32,
    count: i32,
};

fn takeRewardMap(
    alloc: mem.Alloc,
    bp_comp: *PlayerBattlePassComponent,
    level: i32,
    bp_type: pb.BattlePassType,
    rewards: anytype,
    taken: *std.ArrayList(pb.PbBattlePassReward),
    grants: *std.ArrayList(Grant),
) !void {
    var iterator = rewards.map.iterator();
    while (iterator.next()) |entry| {
        const item_id = entry.key_ptr.*;
        const count = entry.value_ptr.*;
        if (item_id <= 0 or count <= 0) continue;
        if (bp_comp.info.isRewardTaken(level, item_id, @intFromEnum(bp_type))) continue;

        _ = try bp_comp.info.markRewardTaken(alloc.gpa, level, item_id, @intFromEnum(bp_type));
        try grants.append(alloc.arena, .{ .item_id = item_id, .count = count });
        try taken.append(alloc.arena, .{
            .Level = level,
            .ItemId = item_id,
            .Type = bp_type,
        });
    }
}

pub fn onBattlePassTakeAllRequest(
    txn: *Transaction(pb.BattlePassTakeAllRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    bp_comp: *PlayerBattlePassComponent,
    inventory_comp: *PlayerInventoryComponent,
    basic_comp: *PlayerBasicComponent,
    mail_comp: *PlayerMailComponent,
) !void {
    const config = findCurrentConfig(assets) orelse {
        txn.respond(.{ .ErrorCode = .ErrNoValidBattlePass });
        return;
    };

    const now = nowSeconds(io);
    const window = try ensureSeasonWindow(bp_comp, fs, assets, alloc, io, txn.conn, mail_comp);
    if (!inWindow(now, window)) {
        txn.respond(.{ .ErrorCode = .ErrNoValidBattlePass });
        return;
    }

    var taken: std.ArrayList(pb.PbBattlePassReward) = .empty;
    var grants: std.ArrayList(Grant) = .empty;
    const paid = bp_comp.info.pay_status != 0;
    for (assets.tables.battle_pass_reward.items) |*row| {
        if (row.BattlePassId != config.BattlePassRewardId) continue;
        if (row.Level > bp_comp.info.level) continue;
        try takeRewardMap(
            alloc,
            bp_comp,
            row.Level,
            .Free,
            row.FreeReward,
            &taken,
            &grants,
        );
        if (paid) {
            try takeRewardMap(
                alloc,
                bp_comp,
                row.Level,
                .Pay,
                row.PayReward,
                &taken,
                &grants,
            );
        }
    }
    try bp_comp.save(fs, alloc.arena);

    for (grants.items) |grant| {
        reward.grantItem(
            fs,
            txn.conn,
            io,
            alloc,
            assets,
            inventory_comp,
            basic_comp,
            grant.item_id,
            grant.count,
        ) catch |err| {
            log.err("failed to grant battle pass take-all item {d}: {t}", .{ grant.item_id, err });
        };
    }

    txn.respond(.{
        .ErrorCode = .Success,
        .RecurringRewards = .empty,
        .Rewards = taken,
    });
    log.info("player {d} took all battle pass rewards: {d}", .{ bp_comp.player_id, taken.items.len });
}

fn pushAttrNotify(
    conn: *Connection,
    alloc: mem.Alloc,
    io: std.Io,
    key: pb.PlayerAttrKey,
    value: i32,
) !void {
    var list: std.ArrayList(pb.PlayerAttr) = .empty;
    try list.append(alloc.arena, .{
        .Key = key,
        .ValueType = .Int32,
        .Value = .{ .Int32Value = value },
    });
    try conn.push(alloc.gpa, io, pb.PlayerAttrNotify{ .Attributes = list });
}

fn consumeCost(
    fs: *FileSystem,
    conn: *Connection,
    alloc: mem.Alloc,
    io: std.Io,
    inventory_comp: *PlayerInventoryComponent,
    basic_comp: *PlayerBasicComponent,
    item_id: i32,
    total: i32,
) !bool {
    if (item_id <= 0 or total <= 0) return false;
    const attrs = &basic_comp.info.attributes;
    var attr_key: ?pb.PlayerAttrKey = null;
    var attr_value: i32 = 0;
    switch (item_id) {
        1 => {
            if (attrs.exp < total) return false;
            attrs.exp -= total;
            attr_key = .Exp;
            attr_value = attrs.exp;
        },
        2 => {
            if (attrs.coin < total) return false;
            attrs.coin -= total;
            attr_key = .Coin;
            attr_value = attrs.coin;
        },
        3 => {
            if (attrs.cash_coin < total) return false;
            attrs.cash_coin -= total;
            attr_key = .CashCoin;
            attr_value = attrs.cash_coin;
        },
        4 => {
            if (attrs.rare_coin < total) return false;
            attrs.rare_coin -= total;
            attr_key = .RareCoin;
            attr_value = attrs.rare_coin;
        },
        else => {
            const consumed = try InventoryInfo.consumeNormalItem(
                &inventory_comp.info,
                alloc.gpa,
                item_id,
                total,
            );
            if (!consumed) return false;
            const inventory_path = try std.fmt.allocPrint(alloc.arena, "player/{d}/{s}", .{
                inventory_comp.player_id,
                InventoryInfo.data_path,
            });
            try comp_util.saveStruct(fs, inventory_comp.info, inventory_path, alloc.arena);
            var list: std.ArrayList(pb.NormalItem) = .empty;
            try list.append(alloc.arena, .{
                .Id = item_id,
                .Count = inventory_comp.info.normalItemCount(item_id),
                .ExpireTime = 0,
            });
            conn.push(alloc.gpa, io, pb.NormalItemUpdateNotify{
                .NormalItemList = list,
                .NoTips = false,
            }) catch |err| {
                log.err("failed to push battle pass cost item notify: {t}", .{err});
            };
            return true;
        },
    }

    const basic_path = try std.fmt.allocPrint(alloc.arena, "player/{d}/basic_info", .{basic_comp.player_id});
    try comp_util.saveStruct(fs, basic_comp.info, basic_path, alloc.arena);
    if (attr_key) |key| {
        pushAttrNotify(conn, alloc, io, key, attr_value) catch |err| {
            log.err("failed to push battle pass cost attr notify: {t}", .{err});
        };
    }
    return true;
}

pub fn onBattlePassBuyLevelRequest(
    txn: *Transaction(pb.BattlePassBuyLevelRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    bp_comp: *PlayerBattlePassComponent,
    inventory_comp: *PlayerInventoryComponent,
    basic_comp: *PlayerBasicComponent,
    mail_comp: *PlayerMailComponent,
) !void {
    const config = findCurrentConfig(assets) orelse {
        txn.respond(.{ .ErrorCode = .ErrNoValidBattlePass });
        return;
    };

    const now = nowSeconds(io);
    const window = try ensureSeasonWindow(bp_comp, fs, assets, alloc, io, txn.conn, mail_comp);
    if (!inWindow(now, window)) {
        txn.respond(.{ .ErrorCode = .ErrNoValidBattlePass });
        return;
    }

    const count = txn.message.Level;
    if (count <= 0) {
        txn.respond(.{ .ErrorCode = .ErrBattlePassBuyLevelError });
        return;
    }
    if (config.ConsumeCount <= 0 or config.ConsumeId <= 0) {
        txn.respond(.{ .ErrorCode = .ErrBattlePassBuyLevelError });
        return;
    }
    const target_level_i64 = @as(i64, bp_comp.info.level) + @as(i64, count);
    if (target_level_i64 > config.LevelLimit) {
        txn.respond(.{ .ErrorCode = .ErrBattlePassBuyLevelLimit });
        return;
    }
    const total_cost_i64 = @as(i64, count) * @as(i64, config.ConsumeCount);
    if (total_cost_i64 <= 0 or total_cost_i64 > std.math.maxInt(i32)) {
        txn.respond(.{ .ErrorCode = .ErrBattlePassBuyLevelError });
        return;
    }
    const total_cost: i32 = @intCast(total_cost_i64);

    const consumed = consumeCost(
        fs,
        txn.conn,
        alloc,
        io,
        inventory_comp,
        basic_comp,
        config.ConsumeId,
        total_cost,
    ) catch |err| blk: {
        log.err("failed to consume battle pass buy-level cost for player {d}: {t}", .{
            bp_comp.player_id,
            err,
        });
        break :blk false;
    };
    if (!consumed) {
        txn.respond(.{ .ErrorCode = .ErrBattlePassBuyLevelError });
        return;
    }

    bp_comp.info.level = @intCast(target_level_i64);
    if (bp_comp.info.level >= config.LevelLimit) {
        bp_comp.info.exp = 0;
    } else {
        const level_up_exp = config.LevelUpExp;
        if (level_up_exp > 0) {
            while (bp_comp.info.level < config.LevelLimit and bp_comp.info.exp >= level_up_exp) {
                bp_comp.info.exp -= level_up_exp;
                bp_comp.info.level += 1;
            }
        }
    }
    try bp_comp.save(fs, alloc.arena);

    txn.respond(.{ .ErrorCode = .Success });
    txn.conn.push(alloc.gpa, io, pb.BattlePassExpNotify{
        .LevelExp = bp_comp.info.exp,
        .RecurringRewards = .empty,
        .Level = bp_comp.info.level,
        .WeekExp = bp_comp.info.week_exp,
    }) catch |err| {
        log.err("failed to push battle pass exp notify after buy level: {t}", .{err});
    };
    log.info("player {d} bought {d} battle pass levels (now {d})", .{
        bp_comp.player_id,
        count,
        bp_comp.info.level,
    });
}

pub fn onBattlePassHadEnterRequest(
    txn: *Transaction(pb.BattlePassHadEnterRequest),
    alloc: mem.Alloc,
    fs: *FileSystem,
    bp_comp: *PlayerBattlePassComponent,
) !void {
    _ = txn;
    if (bp_comp.info.had_enter) return;
    bp_comp.info.had_enter = true;
    try bp_comp.save(fs, alloc.arena);
}
