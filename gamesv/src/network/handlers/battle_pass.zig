const std = @import("std");
const pb = @import("proto").pb;
const mem = @import("../../mem.zig");
const Transaction = @import("../handlers.zig").Transaction;
const Assets = @import("../../data/Assets.zig");
const BattlePassConfig = @import("../../data/tables/BattlePass.zig");
const BattlePassTaskConfig = @import("../../data/tables/BattlePassTask.zig");
const BattlePassRewardConfig = @import("../../data/tables/BattlePassReward.zig");
const PlayerBattlePassComponent = @import("../../logic/component/player/PlayerBattlePassComponent.zig");
const PlayerMailComponent = @import("../../logic/component/player/PlayerMailComponent.zig");
const Connection = @import("../../network/Connection.zig");
const MailInfo = @import("../../fs/MailInfo.zig");
const BattlePassInfo = @import("../../fs/BattlePassInfo.zig");
const battle_pass_tasks = @import("../../logic/helpers/battle_pass_tasks.zig");
const DailyResetScheduler = @import("../../logic/schedulers/DailyResetScheduler.zig");
const season_schedule = @import("../../logic/helpers/season_schedule.zig");
const log_capture = @import("../../log_capture.zig");

const FileSystem = @import("common").FileSystem;
const log = std.log.scoped(.battle_pass);

const day_seconds: i64 = 24 * 60 * 60;
const season_seconds: i64 = 42 * day_seconds;
// Client payment requests 16617/23351 are absent from the server proto; unlock
// the paid track server-side with the highest official pay status.
const private_server_pay_status: pb.BattlePassPayStatus = .Advanced;

fn nowSeconds(io: std.Io) i64 {
    return (std.Io.Clock.real).now(io).toSeconds();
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

    var temp = comp.info;
    temp.day_index = day;
    if (week_changed) {
        temp.week_index = week;
        temp.week_exp = 0;
    }

    var kept: std.ArrayList(i32) = .empty;
    defer kept.deinit(alloc.gpa);
    for (comp.info.taken_tasks) |task_id| {
        const update_type = if (findTaskConfig(assets, task_id)) |cfg| cfg.UpdateType else 0;
        const expired = (update_type == 1 and day_changed) or (update_type == 2 and week_changed);
        if (!expired) try kept.append(alloc.gpa, task_id);
    }
    var new_tasks: ?[]i32 = null;
    if (kept.items.len != comp.info.taken_tasks.len) {
        new_tasks = try alloc.gpa.dupe(i32, kept.items);
        temp.taken_tasks = new_tasks.?;
    }
    const path = try std.fmt.allocPrint(alloc.arena, "player/{d}/{s}", .{ comp.player_id, BattlePassInfo.data_path });
    const serialized = @import("../../fs/file_util.zig").serializeZon(alloc.arena, temp) catch |err| {
        if (new_tasks) |tasks| alloc.gpa.free(tasks);
        return err;
    };
    fs.writeFile(path, serialized) catch |err| {
        if (new_tasks) |tasks| alloc.gpa.free(tasks);
        return err;
    };
    if (new_tasks) |tasks| {
        if (comp.info.taken_tasks.len != 0) alloc.gpa.free(comp.info.taken_tasks);
        comp.info.taken_tasks = tasks;
    }
    comp.info.day_index = temp.day_index;
    comp.info.week_index = temp.week_index;
    comp.info.week_exp = temp.week_exp;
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
            gop.value_ptr.* +|= count;
        } else {
            gop.value_ptr.* = count;
        }
    }
}

fn freeSettlementMail(gpa: std.mem.Allocator, mail: MailInfo.Mail) void {
    gpa.free(mail.id);
    gpa.free(mail.title);
    gpa.free(mail.content);
    gpa.free(mail.sender);
    gpa.free(mail.attachments);
}

// Expired season: settle untaken rewards into mail and reset the pass in one
// writeRewards transaction, so a crash or write failure can neither duplicate
// the settlement mail nor reset the season without paying it.
fn expireSeason(
    comp: *PlayerBattlePassComponent,
    fs: *FileSystem,
    assets: *const Assets,
    alloc: mem.Alloc,
    io: std.Io,
    conn: *Connection,
    mail_comp: *PlayerMailComponent,
    now: i64,
) !void {
    const config = findCurrentConfig(assets);
    var attachments: std.ArrayList(MailInfo.Attachment) = .empty;

    if (config) |cfg| {
        if (comp.info.level > 0) {
            var grants: std.array_hash_map.Auto(i32, i32) = .empty;
            defer grants.deinit(alloc.gpa);
            const paid = comp.info.pay_status != 0;
            for (assets.tables.battle_pass_reward.items) |*row| {
                if (row.BattlePassId != cfg.BattlePassRewardId) continue;
                if (row.Level > comp.info.level) continue;
                try collectUntaken(alloc, &grants, comp, row.Level, @intFromEnum(pb.BattlePassType.Free), row.FreeReward);
                if (paid) {
                    try collectUntaken(alloc, &grants, comp, row.Level, @intFromEnum(pb.BattlePassType.Pay), row.PayReward);
                }
            }
            var iterator = grants.iterator();
            while (iterator.next()) |entry| {
                if (entry.key_ptr.* <= 0 or entry.value_ptr.* <= 0) continue;
                try attachments.append(alloc.arena, .{
                    .id = entry.key_ptr.*,
                    .count = entry.value_ptr.*,
                });
            }
        }
    }

    var temp_mail = mail_comp.info;
    var have_new_mail = false;
    var temp_mail_owned = false;
    var mail_committed = false;
    var new_mail: MailInfo.Mail = undefined;
    defer if (have_new_mail and !mail_committed) {
        freeSettlementMail(alloc.gpa, new_mail);
        if (temp_mail_owned and temp_mail.mails.len != 0) alloc.gpa.free(temp_mail.mails);
    };

    if (attachments.items.len != 0) {
        const old_mails = mail_comp.info.mails;
        if (old_mails.len != 0) temp_mail.mails = try alloc.gpa.dupe(MailInfo.Mail, old_mails) else temp_mail.mails = &.{};
        const settle_mail_id = assets.tables.common_params.BattlePassSettleMail;
        const max_days_cfg = assets.tables.common_params.BattlePassSettleMailMaxTime;
        const max_days: i64 = if (max_days_cfg > 0) @intCast(max_days_cfg) else 30;
        const expiry = now + max_days * day_seconds;
        const added = MailInfo.add(
            &temp_mail,
            alloc.gpa,
            "战令赛季结算",
            "未领取的战令奖励已通过邮件补发。",
            "系统",
            attachments.items,
            now,
            expiry,
        ) catch |err| {
            if (old_mails.len != 0) alloc.gpa.free(temp_mail.mails);
            return err;
        };
        added.config_id = settle_mail_id;
        new_mail = added.*;
        have_new_mail = true;
        temp_mail_owned = true;
    }

    const paid_status: i32 = @intFromEnum(private_server_pay_status);
    const initial_level: i32 = if (config) |cfg| cfg.InitialLevel else 0;
    const next_begin = if (config) |cfg|
        if (season_schedule.battlePassWindow(cfg.Id)) |window| window.begin else now - day_seconds
    else
        now - day_seconds;
    var next_bp = comp.info;
    next_bp.taken_rewards = &.{};
    next_bp.taken_tasks = &.{};
    next_bp.level = initial_level;
    next_bp.exp = 0;
    next_bp.week_exp = 0;
    next_bp.pay_status = paid_status;
    next_bp.had_enter = false;
    next_bp.begin_time = next_begin;
    next_bp.day_index = DailyResetScheduler.dayIndex(now);
    next_bp.week_index = DailyResetScheduler.weekIndex(now);

    var saves: std.ArrayList(FileSystem.Save) = .empty;
    if (have_new_mail) try saves.append(alloc.arena, .{
        .path = try std.fmt.allocPrint(alloc.arena, "player/{d}/{s}", .{ mail_comp.player_id, MailInfo.data_path }),
        .content = try @import("../../fs/file_util.zig").serializeZon(alloc.arena, temp_mail),
    });
    try saves.append(alloc.arena, .{
        .path = try std.fmt.allocPrint(alloc.arena, "player/{d}/{s}", .{ comp.player_id, BattlePassInfo.data_path }),
        .content = try @import("../../fs/file_util.zig").serializeZon(alloc.arena, next_bp),
    });
    try fs.writeRewards(saves.items);

    if (have_new_mail) {
        if (mail_comp.info.mails.len != 0) alloc.gpa.free(mail_comp.info.mails);
        mail_comp.info.mails = temp_mail.mails;
        mail_comp.info.next_mail_id = temp_mail.next_mail_id;
        mail_committed = true;
        temp_mail.mails = &.{};
    }
    comp.info.resetSeason(alloc.gpa, initial_level);
    comp.info.begin_time = next_begin;
    comp.info.day_index = DailyResetScheduler.dayIndex(now);
    comp.info.week_index = DailyResetScheduler.weekIndex(now);
    comp.info.pay_status = paid_status;

    if (have_new_mail) {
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
    const config = findCurrentConfig(assets);
    const schedule = if (config) |cfg| season_schedule.battlePassWindow(cfg.Id) else null;
    const schedule_expired = schedule != null and now >= schedule.?.end;
    const rolling_expired = now >= comp.info.begin_time + season_seconds;
    if (comp.info.begin_time == 0) {
        comp.info.begin_time = if (schedule) |w| w.begin else now - day_seconds;
        comp.info.day_index = DailyResetScheduler.dayIndex(now);
        comp.info.week_index = DailyResetScheduler.weekIndex(now);
        comp.info.pay_status = paid_status;
        try comp.save(fs, alloc.arena);
    } else if (now < comp.info.begin_time or schedule_expired or rolling_expired) {
        if (schedule_expired or rolling_expired) {
            try expireSeason(comp, fs, assets, alloc, io, conn, mail_comp, now);
            log.info("battle pass season window reset for player {d}", .{comp.player_id});
        } else {
            const initial_level: i32 = if (config) |cfg| cfg.InitialLevel else 0;
            comp.info.resetSeason(alloc.gpa, initial_level);
            comp.info.begin_time = if (schedule) |w| w.begin else now - day_seconds;
            comp.info.day_index = DailyResetScheduler.dayIndex(now);
            comp.info.week_index = DailyResetScheduler.weekIndex(now);
            comp.info.pay_status = paid_status;
            try comp.save(fs, alloc.arena);
            log.info("battle pass season window reset for player {d}", .{comp.player_id});
        }
    } else if (schedule) |w| {
        // Migrate legacy rolling begin_time to the official schedule anchor;
        // a begin older than the current season by more than two days belongs
        // to the previous season and must settle first.
        if (comp.info.begin_time < w.begin and w.begin - comp.info.begin_time > 2 * day_seconds) {
            try expireSeason(comp, fs, assets, alloc, io, conn, mail_comp, now);
            log.info("battle pass season window reset for player {d}", .{comp.player_id});
        } else if (comp.info.begin_time != w.begin) {
            comp.info.begin_time = w.begin;
            if (comp.info.day_index == 0) comp.info.day_index = DailyResetScheduler.dayIndex(now);
            if (comp.info.week_index == 0) comp.info.week_index = DailyResetScheduler.weekIndex(now);
            try comp.save(fs, alloc.arena);
        } else if (comp.info.pay_status != paid_status) {
            comp.info.pay_status = paid_status;
            try comp.save(fs, alloc.arena);
        }
    } else if (comp.info.pay_status != paid_status) {
        comp.info.pay_status = paid_status;
        try comp.save(fs, alloc.arena);
    }
    if (schedule) |w| return .{ .begin = w.begin, .end = w.end };
    return .{ .begin = comp.info.begin_time, .end = comp.info.begin_time + season_seconds };
}

fn inWindow(now: i64, window: SeasonWindow) bool {
    return now >= window.begin and now <= window.end;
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

    applyPeriodicReset(bp_comp, fs, assets, alloc, io) catch |err| {
        log.err("failed to persist battle pass periodic reset for player {d}: {t}", .{ bp_comp.player_id, err });
        txn.respond(.{ .BattlePass = null, .ErrorCode = .InternalError });
        return;
    };
    const now = nowSeconds(io);
    const window = ensureSeasonWindow(bp_comp, fs, assets, alloc, io, txn.conn, mail_comp) catch |err| {
        log_capture.err(.battle_pass, "failed to resolve battle pass season for player {d}: {t}", .{ bp_comp.player_id, err });
        txn.respond(.{ .BattlePass = null, .ErrorCode = .InternalError });
        return;
    };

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
