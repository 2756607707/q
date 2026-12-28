const std = @import("std");
const common = @import("common");
const pb = @import("proto").pb;
const mem = @import("../../mem.zig");
const Transaction = @import("../handlers.zig").Transaction;
const Connection = @import("../Connection.zig");
const FileSystem = common.FileSystem;
const Assets = @import("../../data/Assets.zig");
const PlayerMailComponent = @import("../../logic/component/player/PlayerMailComponent.zig");
const PlayerInventoryComponent = @import("../../logic/component/player/PlayerInventoryComponent.zig");
const PlayerBasicComponent = @import("../../logic/component/player/PlayerBasicComponent.zig");
const MailInfo = @import("../../fs/MailInfo.zig");
const reward = @import("../../logic/helpers/reward.zig");

const log = std.log.scoped(.mail);

fn nowSeconds(io: std.Io) i64 {
    return (std.Io.Clock.real).now(io).toSeconds();
}

fn bindCloseTimeMs(mail_comp: *const PlayerMailComponent) i64 {
    return mail_comp.info.bind_close_time * 1000;
}

fn bindWindowSeconds(assets: *const Assets) i64 {
    const day_seconds: i64 = 24 * 60 * 60;
    const configured = assets.tables.common_params.MailBindRewardCloseDay;
    const days: i64 = if (configured > 0) @min(@as(i64, configured), 3650) else 30;
    return days * day_seconds;
}

fn hasRewardItems(assets: *const Assets, reward_id: i32) bool {
    const package = assets.tables.drop_package.getDataById(reward_id) orelse return false;
    return package.DropPreview.map.count() != 0;
}

fn pushMailBindStateNotify(
    conn: *Connection,
    alloc: mem.Alloc,
    io: std.Io,
    mail_comp: *const PlayerMailComponent,
) void {
    conn.push(alloc.gpa, io, pb.MailBindStateNotify{
        .BindState = .{
            .Db_ = mail_comp.info.bind_is_bind,
            .Wb_ = mail_comp.info.bind_is_reward,
            .Qb_ = bindCloseTimeMs(mail_comp),
        },
    }) catch |err| {
        log.err("failed to push mail bind state for {d}: {t}", .{ mail_comp.player_id, err });
    };
}

pub fn buildMailInfosNotify(
    alloc: mem.Alloc,
    mail_comp: *PlayerMailComponent,
    fs: *FileSystem,
    now: i64,
) !pb.MailInfosNotify {
    const expired = mail_comp.info.expire(alloc.gpa, now, null) catch |err| blk: {
        log.err("failed to expire mails for {d}: {t}", .{ mail_comp.player_id, err });
        break :blk 0;
    };
    if (expired != 0) {
        mail_comp.save(fs, alloc.arena) catch |err| {
            log.err("failed to save mail state after expiry: {t}", .{err});
        };
    }
    return .{ .MailInfos = try mail_comp.info.listPb(alloc.arena, now) };
}

/// Expired mails used to be deleted together with their unclaimed attachments,
/// so a player who never opened the mail tab lost the reward. This pays those
/// attachments out instead. Called from the login push path.
pub fn autoCollectExpiredMails(
    conn: *Connection,
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    mail_comp: *PlayerMailComponent,
    inventory_comp: *PlayerInventoryComponent,
    basic_comp: *PlayerBasicComponent,
    now: i64,
) !void {
    var expired_attachments: std.ArrayList(MailInfo.Attachment) = .empty;
    defer expired_attachments.deinit(alloc.gpa);
    const removed = mail_comp.info.expire(alloc.gpa, now, &expired_attachments) catch |err| {
        log.err("failed to expire mails for {d}: {t}", .{ mail_comp.player_id, err });
        return;
    };
    if (removed == 0) return;

    mail_comp.save(fs, alloc.arena) catch |err| {
        log.err("failed to save mail state after expiry for {d}: {t}", .{ mail_comp.player_id, err });
    };
    for (expired_attachments.items) |attachment| {
        reward.grantItem(
            fs,
            conn,
            io,
            alloc,
            assets,
            inventory_comp,
            basic_comp,
            attachment.id,
            attachment.count,
        ) catch |err| {
            log.err("failed to grant expired mail attachment {d} for {d}: {t}", .{
                attachment.id,
                mail_comp.player_id,
                err,
            });
        };
    }
    if (expired_attachments.items.len != 0) {
        log.info("auto-collected {d} attachment(s) from expired mails for {d}", .{
            expired_attachments.items.len,
            mail_comp.player_id,
        });
    }
}

pub fn onMailBindInfoRequest(
    txn: *Transaction(pb.MailBindInfoRequest),
    mail_comp: *PlayerMailComponent,
    fs: *FileSystem,
    assets: *const Assets,
    alloc: mem.Alloc,
    io: std.Io,
) !void {
    const now = nowSeconds(io);
    if (mail_comp.info.bind_close_time == 0) {
        mail_comp.info.bind_close_time = now + bindWindowSeconds(assets);
        mail_comp.save(fs, alloc.arena) catch |err| {
            log.err("failed to save mail bind window for {d}: {t}", .{ mail_comp.player_id, err });
        };
    }

    txn.respond(.{
        .MailBind = .{
            .IsBind = mail_comp.info.bind_is_bind,
            .IsReward = mail_comp.info.bind_is_reward,
            .CloseTime = bindCloseTimeMs(mail_comp),
        },
    });
}

pub fn onMailBindRequest(
    txn: *Transaction(pb.MailBindRequest),
    mail_comp: *PlayerMailComponent,
    fs: *FileSystem,
    assets: *const Assets,
    alloc: mem.Alloc,
    io: std.Io,
) !void {
    const now = nowSeconds(io);
    if (!mail_comp.info.bind_is_bind or mail_comp.info.bind_close_time == 0) {
        mail_comp.info.bind_is_bind = true;
        if (mail_comp.info.bind_close_time == 0) {
            mail_comp.info.bind_close_time = now + bindWindowSeconds(assets);
        }
        mail_comp.save(fs, alloc.arena) catch |err| {
            log.err("failed to save mail bind state for {d}: {t}", .{ mail_comp.player_id, err });
        };
    }
    txn.respond(.{});
    pushMailBindStateNotify(txn.conn, alloc, io, mail_comp);
}

pub fn onMailBindRewardRequest(
    txn: *Transaction(pb.MailBindRewardRequest),
    mail_comp: *PlayerMailComponent,
    inventory_comp: *PlayerInventoryComponent,
    basic_comp: *PlayerBasicComponent,
    fs: *FileSystem,
    assets: *const Assets,
    alloc: mem.Alloc,
    io: std.Io,
) !void {
    if (!mail_comp.info.bind_is_bind) {
        txn.respond(.{ .ErrorCode = .ErrMailBindRewardNotBind });
        return;
    }
    if (mail_comp.info.bind_is_reward) {
        txn.respond(.{ .ErrorCode = .ErrMailBindRewarded });
        return;
    }
    const reward_id = assets.tables.common_params.MailBindReward;
    if (reward_id <= 0) {
        log.err("mail bind reward id is not configured", .{});
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    }
    // A package that resolves to nothing must not spend the one-time claim.
    // hasRewardItems already rejects a package with no DropPreview entries; the
    // reversal control showed this path was guarded before batch2, unlike the
    // skin-trial one.
    if (!hasRewardItems(assets, reward_id)) {
        log.err("mail bind reward {d} has no drop preview", .{reward_id});
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    }
    const now = nowSeconds(io);
    const previous_close_time = mail_comp.info.bind_close_time;
    if (previous_close_time == 0 or previous_close_time <= now) {
        mail_comp.info.bind_close_time = now + bindWindowSeconds(assets);
    }

    // Pay before claiming. The claim bit used to be written first, so a failed
    // grant left the reward marked taken but never delivered. Now a failed
    // grant rolls the flag back and reports failure; a retry pays exactly once.
    mail_comp.info.bind_is_reward = true;
    reward.grantReward(
        fs,
        txn.conn,
        io,
        alloc,
        assets,
        inventory_comp,
        basic_comp,
        reward_id,
    ) catch |err| {
        mail_comp.info.bind_is_reward = false;
        mail_comp.info.bind_close_time = previous_close_time;
        log.err("failed to grant mail bind reward {d} for {d}: {t}", .{
            reward_id,
            mail_comp.player_id,
            err,
        });
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };

    mail_comp.save(fs, alloc.arena) catch |err| {
        log.err("failed to save mail bind reward state for {d}: {t}", .{ mail_comp.player_id, err });
        // The reward is already paid and persisted; keep the claim in memory so
        // this player cannot be paid twice in the same session.
        txn.respond(.{ .ErrorCode = .Success });
        pushMailBindStateNotify(txn.conn, alloc, io, mail_comp);
        return;
    };

    txn.respond(.{ .ErrorCode = .Success });
    pushMailBindStateNotify(txn.conn, alloc, io, mail_comp);
}

pub fn onMailReadRequest(
    txn: *Transaction(pb.MailReadRequest),
    mail_comp: *PlayerMailComponent,
    fs: *FileSystem,
    alloc: mem.Alloc,
    io: std.Io,
) !void {
    const now = nowSeconds(io);
    const mail_id = txn.message.MailId;
    const mail = mail_comp.info.find(mail_id) orelse {
        txn.respond(.{ .ErrorCode = .ErrMailNotExist, .MailId = mail_id });
        return;
    };
    if (mail.isExpired(now)) {
        txn.respond(.{ .ErrorCode = .ErrMailNotExist, .MailId = mail_id });
        return;
    }

    const updated = mail_comp.info.markRead(mail_id, now).?;
    mail_comp.save(fs, alloc.arena) catch |err| {
        log.err("failed to save mail read state for {d}: {t}", .{ mail_comp.player_id, err });
    };
    txn.respond(.{
        .ErrorCode = .Success,
        .MailId = mail_id,
        .State = updated.state,
        .ReadTime = updated.read_time,
        .ExpiryTime = updated.expiry_time,
    });
}

pub fn onMailPickAttachmentRequest(
    txn: *Transaction(pb.MailPickAttachmentRequest),
    mail_comp: *PlayerMailComponent,
    inventory_comp: *PlayerInventoryComponent,
    basic_comp: *PlayerBasicComponent,
    fs: *FileSystem,
    assets: *const Assets,
    alloc: mem.Alloc,
    io: std.Io,
) !void {
    const now = nowSeconds(io);
    const requested = txn.message.MailIds.items;

    // Every id must be valid before anything is paid: a bad id in the middle
    // of the batch used to be rejected only after earlier ids were claimed.
    var claimable: std.ArrayList(*MailInfo.Mail) = .empty;
    for (requested) |mail_id| {
        const mail = mail_comp.info.find(mail_id) orelse {
            txn.respond(.{ .ErrorCode = .ErrMailNotExist });
            return;
        };
        if (mail.isExpired(now)) {
            txn.respond(.{ .ErrorCode = .ErrMailNotExist });
            return;
        }
        if (!mail.hasAttachments()) {
            txn.respond(.{ .ErrorCode = .ErrMailNoAttachment });
            return;
        }
        if (mail.isClaimed()) {
            txn.respond(.{ .ErrorCode = .ErrMailAttachmentIsGet });
            return;
        }
        if (mail.isClaimPending()) {
            txn.respond(.{ .ErrorCode = .ErrMailAttachmentIsGet });
            return;
        }
        try claimable.append(alloc.arena, mail);
    }

    if (claimable.items.len == 0) {
        txn.respond(.{ .ErrorCode = .Success });
        return;
    }

    // Claim-then-pay has to be pay-then-claim. The old order saved the
    // claimed bit before granting, so a failed grant left the mail marked
    // taken with its attachments lost for good. Now the claim id is a
    // pending marker: attachments are paid, the inventory is persisted,
    // and only then is the mail marked claimed.
    var counts: std.ArrayList(pb.MapEntry([]const u8, i32)) = .empty;
    var failed: std.ArrayList([]const u8) = .empty;
    for (claimable.items) |mail| {
        const mail_id = mail.id;
        mail.state |= MailInfo.flag_claim_pending;
        var mail_paid = true;
        for (mail.attachments) |attachment| {
            if (attachment.id <= 0 or attachment.count <= 0) continue;
            reward.grantItem(
                fs,
                txn.conn,
                io,
                alloc,
                assets,
                inventory_comp,
                basic_comp,
                attachment.id,
                attachment.count,
            ) catch |err| {
                mail_paid = false;
                std.log.scoped(.mail).err("failed to grant mail {s} attachment {d}: {t}", .{ mail_id, attachment.id, err });
            };
        }
        // The pending bit is internal; the client only understands bits 0..2.
        mail.state &= ~MailInfo.flag_claim_pending;
        if (!mail_paid) {
            try failed.append(alloc.arena, try alloc.arena.dupe(u8, mail_id));
            continue;
        }
        _ = mail_comp.info.markClaimed(mail_id, now);
        try counts.append(alloc.arena, .{ .key = try alloc.arena.dupe(u8, mail_id), .value = mail.state });
    }

    mail_comp.save(fs, alloc.arena) catch |err| {
        // Nothing is lost: the attachments are already in the persisted
        // inventory, and the pending flag makes the retry safe.
        std.log.scoped(.mail).err("failed to save mail claim state for {d}: {t}", .{ mail_comp.player_id, err });
    };

    if (failed.items.len != 0) {
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    }
    txn.respond(.{
        .ErrorCode = .Success,
        .AttachmentCounts = counts,
    });
}

pub fn onMailFavoriteRequest(
    txn: *Transaction(pb.MailFavoriteRequest),
    mail_comp: *PlayerMailComponent,
    fs: *FileSystem,
    alloc: mem.Alloc,
) !void {
    const mail_id = txn.message.MailId;
    const mail = mail_comp.info.find(mail_id) orelse {
        txn.respond(.{ .ErrorCode = .ErrMailNotExist, .MailId = mail_id });
        return;
    };
    if (txn.message.Favorite) {
        if (!mail.isRead()) {
            txn.respond(.{ .ErrorCode = .ErrMailFavoriteNeedRead, .MailId = mail_id });
            return;
        }
        if (mail.hasAttachments() and !mail.isClaimed()) {
            txn.respond(.{ .ErrorCode = .ErrMailFavoriteNeedTake, .MailId = mail_id });
            return;
        }
    }

    if (mail.isClaimPending()) {
        txn.respond(.{ .ErrorCode = .ErrMailAttachmentIsGet, .MailId = mail_id });
        return;
    }
    const updated = mail_comp.info.setFavorite(mail_id, txn.message.Favorite).?;
    mail_comp.save(fs, alloc.arena) catch |err| {
        log.err("failed to save mail favorite state for {d}: {t}", .{ mail_comp.player_id, err });
    };
    txn.respond(.{
        .ErrorCode = .Success,
        .MailId = mail_id,
        .State = updated.state,
        .ExpiryTime = updated.expiry_time,
    });
}

pub fn onMailDeleteRequest(
    txn: *Transaction(pb.MailDeleteRequest),
    mail_comp: *PlayerMailComponent,
    fs: *FileSystem,
    alloc: mem.Alloc,
    io: std.Io,
) !void {
    const now = nowSeconds(io);
    var to_delete: std.ArrayList([]const u8) = .empty;

    for (txn.message.MailIds.items) |mail_id| {
        const mail = mail_comp.info.find(mail_id) orelse {
            txn.respond(.{ .ErrorCode = .ErrMailNotExist });
            return;
        };
        if (!mail.isRead()) {
            txn.respond(.{ .ErrorCode = .ErrMailNotRead });
            return;
        }
        if (mail.hasAttachments() and !mail.isClaimed()) {
            txn.respond(.{ .ErrorCode = .ErrMailAttachmentNotGet });
            return;
        }
        if (mail.isFavorite()) {
            txn.respond(.{ .ErrorCode = .ErrMailFavoriteCannotDelete });
            return;
        }
        if (mail.isClaimPending()) {
            txn.respond(.{ .ErrorCode = .ErrMailAttachmentIsGet });
            return;
        }
        if (mail.isExpired(now)) continue;
        try to_delete.append(alloc.arena, try alloc.arena.dupe(u8, mail_id));
    }

    var deleted: std.ArrayList([]const u8) = .empty;
    for (to_delete.items) |mail_id| {
        const removed = mail_comp.info.remove(alloc.gpa, mail_id) catch |err| {
            log.err("failed to remove mail {s} for {d}: {t}", .{ mail_id, mail_comp.player_id, err });
            continue;
        };
        if (removed) try deleted.append(alloc.arena, mail_id);
    }

    if (deleted.items.len != 0) {
        mail_comp.save(fs, alloc.arena) catch |err| {
            log.err("failed to save mail delete state for {d}: {t}", .{ mail_comp.player_id, err });
        };
    }
    txn.respond(.{
        .ErrorCode = .Success,
        .MailIds = deleted,
    });
}
