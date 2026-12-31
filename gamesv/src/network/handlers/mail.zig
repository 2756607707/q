const std = @import("std");
const pb = @import("proto").pb;
const mem = @import("../../mem.zig");
const Connection = @import("../../network/Connection.zig");
const PlayerMailComponent = @import("../../logic/component/player/PlayerMailComponent.zig");
const PlayerInventoryComponent = @import("../../logic/component/player/PlayerInventoryComponent.zig");
const PlayerBasicComponent = @import("../../logic/component/player/PlayerBasicComponent.zig");
const Reward = @import("../../logic/helpers/reward.zig");
const file_util = @import("../../fs/file_util.zig");
const MailInfo = @import("../../fs/MailInfo.zig");
const FileSystem = @import("common").FileSystem;
const Assets = @import("../../data/Assets.zig");
const Transaction = @import("../handlers.zig").Transaction;
const log_capture = @import("../../log_capture.zig");

const log = std.log.scoped(.mail);

fn bindWindowSeconds(assets: *const Assets) i64 {
    const day_seconds: i64 = 24 * 60 * 60;
    const configured = assets.tables.common_params.MailBindRewardCloseDay;
    const days: i64 = if (configured > 0) @min(@as(i64, configured), 3650) else 30;
    return days * day_seconds;
}

fn mailPath(alloc: mem.Alloc, player_id: i32) ![]const u8 {
    return std.fmt.allocPrint(alloc.arena, "player/{d}/{s}", .{ player_id, MailInfo.data_path });
}

// Persists expiry before mutating live state. Returns the number removed; on
// write failure live mails stay intact so the next notify retries.
fn expireStaged(
    alloc: mem.Alloc,
    mail_comp: *PlayerMailComponent,
    fs: *FileSystem,
    now: i64,
) !usize {
    var removed: usize = 0;
    for (mail_comp.info.mails) |mail| {
        if (mail.isExpired(now)) removed += 1;
    }
    if (removed == 0) return 0;

    const remaining = mail_comp.info.mails.len - removed;
    var next_mails: []MailInfo.Mail = &.{};
    if (remaining != 0) next_mails = try alloc.gpa.alloc(MailInfo.Mail, remaining);
    var write_index: usize = 0;
    for (mail_comp.info.mails) |mail| {
        if (mail.isExpired(now)) continue;
        next_mails[write_index] = mail;
        write_index += 1;
    }
    var next_info = mail_comp.info;
    next_info.mails = next_mails;
    fs.writeFile(try mailPath(alloc, mail_comp.player_id), try file_util.serializeZon(alloc.arena, next_info)) catch |err| {
        if (next_mails.len != 0) alloc.gpa.free(next_mails);
        return err;
    };

    for (mail_comp.info.mails) |mail| {
        if (mail.isExpired(now)) MailInfo.freeMail(alloc.gpa, mail);
    }
    if (mail_comp.info.mails.len != 0) alloc.gpa.free(mail_comp.info.mails);
    mail_comp.info.mails = next_mails;
    return removed;
}

pub fn buildMailInfosNotify(
    alloc: mem.Alloc,
    mail_comp: *PlayerMailComponent,
    fs: *FileSystem,
    now: i64,
) !pb.MailInfosNotify {
    _ = expireStaged(alloc, mail_comp, fs, now) catch |err| {
        log_capture.err(.mail, "failed to persist expired mails for {d}: {t}", .{ mail_comp.player_id, err });
    };
    return .{ .MailInfos = try mail_comp.info.listPb(alloc.arena, now) };
}

pub fn onMailReadRequest(
    txn: *Transaction(pb.MailReadRequest),
    mail_comp: *PlayerMailComponent,
    fs: *FileSystem,
    alloc: mem.Alloc,
    io: std.Io,
) !void {
    const now = (std.Io.Clock.real).now(io).toSeconds();
    const mail_id = txn.message.Id;
    const target = MailInfo.find(&mail_comp.info, mail_id) orelse {
        txn.respond(.{ .Id = mail_id, .ErrorCode = .ErrMailNotExist });
        return;
    };
    if (target.isExpired(now)) {
        txn.respond(.{ .Id = mail_id, .ErrorCode = .ErrNoMailCanGet });
        return;
    }
    if (!target.isRead()) {
        const next_mails = try alloc.arena.alloc(MailInfo.Mail, mail_comp.info.mails.len);
        @memcpy(next_mails, mail_comp.info.mails);
        for (next_mails) |*mail| {
            if (!std.mem.eql(u8, mail.id, mail_id)) continue;
            mail.state |= MailInfo.flag_read;
            if (mail.read_time == 0) mail.read_time = now;
        }
        var next_info = mail_comp.info;
        next_info.mails = next_mails;
        fs.writeFile(try mailPath(alloc, mail_comp.player_id), try file_util.serializeZon(alloc.arena, next_info)) catch |err| {
            log_capture.err(.mail, "failed to persist mail read for {d}: {t}", .{ mail_comp.player_id, err });
            txn.respond(.{ .Id = mail_id, .ErrorCode = .InternalError });
            return;
        };
        _ = MailInfo.markRead(&mail_comp.info, mail_id, now);
    }
    const mail = MailInfo.find(&mail_comp.info, mail_id) orelse {
        txn.respond(.{ .Id = mail_id, .ErrorCode = .ErrMailNotExist });
        return;
    };
    txn.respond(.{
        .Id = mail_id,
        .ReadTime = mail.read_time,
        .ErrorCode = .Success,
        .State = mail.state,
        .ExpiryTime = mail.expiry_time,
    });
}

pub fn onMailBindInfoRequest(
    txn: *Transaction(pb.MailBindInfoRequest),
    mail_comp: *PlayerMailComponent,
    fs: *FileSystem,
    assets: *const Assets,
    alloc: mem.Alloc,
    io: std.Io,
) !void {
    const now = (std.Io.Clock.real).now(io).toSeconds();
    if (mail_comp.info.bind_close_time == 0) {
        var next_info = mail_comp.info;
        next_info.bind_close_time = now + bindWindowSeconds(assets);
        fs.writeFile(try mailPath(alloc, mail_comp.player_id), try file_util.serializeZon(alloc.arena, next_info)) catch |err| {
            log_capture.err(.mail, "failed to persist mail bind window for {d}: {t}", .{ mail_comp.player_id, err });
            txn.respond(.{
                .MailBind = .{
                    .IsBind = mail_comp.info.bind_is_bind,
                    .IsReward = mail_comp.info.bind_is_reward,
                    .CloseTime = mail_comp.info.bind_close_time * 1000,
                },
            });
            return;
        };
        // Only advertise the new window once it is durably stored.
        mail_comp.info.bind_close_time = next_info.bind_close_time;
    }

    txn.respond(.{
        .MailBind = .{
            .IsBind = mail_comp.info.bind_is_bind,
            .IsReward = mail_comp.info.bind_is_reward,
            .CloseTime = mail_comp.info.bind_close_time * 1000,
        },
    });
}

pub fn onMailClaimAttachmentRequest(
    txn: *Transaction(pb.MailClaimAttachmentRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    mail_comp: *PlayerMailComponent,
    inventory_comp: *PlayerInventoryComponent,
    basic_comp: *PlayerBasicComponent,
) !void {
    const now = (std.Io.Clock.real).now(io).toSeconds();
    const mail_id = txn.message.MailId;

    const target = MailInfo.find(&mail_comp.info, mail_id) orelse {
        txn.respond(.{ .ErrorCode = .ErrMailNotExist, .MailId = mail_id });
        return;
    };
    if (target.isExpired(now)) {
        txn.respond(.{ .ErrorCode = .ErrNoMailCanGet, .MailId = mail_id });
        return;
    }
    if (!target.hasAttachments()) {
        txn.respond(.{ .ErrorCode = .ErrMailNoAttachment, .MailId = mail_id });
        return;
    }
    if (target.isClaimed() or target.isClaimPending()) {
        txn.respond(.{ .ErrorCode = .ErrMailAttachmentIsGet, .MailId = mail_id });
        return;
    }

    var items: std.ArrayList(Reward.Item) = .empty;
    var item_map: std.ArrayList(pb.MapEntry(i32, i32)) = .empty;
    for (target.attachments) |attachment| {
        if (attachment.id <= 0 or attachment.count <= 0) {
            txn.respond(.{ .ErrorCode = .ErrMailAttachmentItemInvalidCount, .MailId = mail_id });
            return;
        }
        try items.append(alloc.arena, .{ .id = attachment.id, .count = attachment.count });
        try item_map.append(alloc.arena, .{ .key = attachment.id, .value = attachment.count });
    }
    if (items.items.len == 0) {
        txn.respond(.{ .ErrorCode = .ErrMailNoAttachment, .MailId = mail_id });
        return;
    }

    // Serialize the post-claim mail state without mutating live memory; the
    // claim save rides in the same writeRewards batch as the granted items.
    var next_mails = try alloc.arena.alloc(MailInfo.Mail, mail_comp.info.mails.len);
    var target_index: ?usize = null;
    for (mail_comp.info.mails, 0..) |mail, index| {
        next_mails[index] = mail;
        if (std.mem.eql(u8, mail.id, mail_id)) target_index = index;
    }
    const idx = target_index orelse {
        txn.respond(.{ .ErrorCode = .ErrMailNotExist, .MailId = mail_id });
        return;
    };
    next_mails[idx].state |= MailInfo.flag_read | MailInfo.flag_claimed;
    if (next_mails[idx].read_time == 0) next_mails[idx].read_time = now;
    var next_info = mail_comp.info;
    next_info.mails = next_mails;

    Reward.grantItems(
        fs,
        txn.conn,
        io,
        alloc,
        assets,
        inventory_comp,
        basic_comp,
        0,
        items.items,
        .{
            .path = try mailPath(alloc, mail_comp.player_id),
            .content = try file_util.serializeZon(alloc.arena, next_info),
        },
    ) catch |err| {
        log_capture.err(.mail, "failed to commit mail attachment claim for {d}: {t}", .{ mail_comp.player_id, err });
        txn.respond(.{ .ErrorCode = .InternalError, .MailId = mail_id });
        return;
    };

    _ = MailInfo.markClaimed(&mail_comp.info, mail_id, now);
    txn.respond(.{ .ErrorCode = .Success, .MailId = mail_id, .Items = item_map });
}
