const MailInfo = @This();
const std = @import("std");
const pb = @import("proto").pb;

const Allocator = std.mem.Allocator;

pub const default: MailInfo = .{};
pub const data_path = "mail_info";

// Wire State is a bitmask read by the client:
// bit0 = read/scanned, bit1 = attachments taken, bit2 = favorite.
pub const flag_read: i32 = 1;
pub const flag_claimed: i32 = 2;
pub const flag_favorite: i32 = 4;
// Not sent to the client: set while a claim is being paid so a concurrent
// favourite/delete cannot drop the mail between grant and mark.
pub const flag_claim_pending: i32 = 8;

pub const Attachment = struct {
    id: i32,
    count: i32 = 1,
};

pub const Mail = struct {
    id: []const u8 = "",
    title: []const u8 = "",
    content: []const u8 = "",
    sender: []const u8 = "",
    level: i32 = 1,
    state: i32 = 0,
    received_time: i64 = 0,
    read_time: i64 = 0,
    expiry_time: i64 = 0,
    config_id: i32 = 0,
    is_interval_mail: bool = false,
    attachments: []Attachment = &.{},

    pub fn hasAttachments(mail: Mail) bool {
        return mail.attachments.len != 0;
    }

    pub fn isRead(mail: Mail) bool {
        return mail.state & flag_read != 0;
    }

    pub fn isClaimed(mail: Mail) bool {
        return mail.state & flag_claimed != 0;
    }

    pub fn isFavorite(mail: Mail) bool {
        return mail.state & flag_favorite != 0;
    }

    pub fn isClaimPending(mail: Mail) bool {
        return mail.state & flag_claim_pending != 0;
    }

    pub fn isExpired(mail: Mail, now: i64) bool {
        return mail.expiry_time != 0 and mail.expiry_time <= now;
    }

    pub fn toPb(mail: Mail, arena: Allocator) !pb.PbMailInfo {
        var attachments: std.ArrayList(pb.PbMailAttachment) = .empty;
        try attachments.ensureTotalCapacity(arena, mail.attachments.len);
        for (mail.attachments) |attachment| {
            attachments.appendAssumeCapacity(.{
                .Id = attachment.id,
                .Count = attachment.count,
            });
        }

        return .{
            .Id = try arena.dupe(u8, mail.id),
            .ReceivedTime = mail.received_time,
            .ReadTime = mail.read_time,
            .State = mail.state,
            .Level = switch (mail.level) {
                0 => .None,
                1 => .General,
                2 => .Important,
                else => .Administration,
            },
            .Title = try arena.dupe(u8, mail.title),
            .Content = try arena.dupe(u8, mail.content),
            .Sender = try arena.dupe(u8, mail.sender),
            .ValidTime = 0,
            .ReadValidTime = 0,
            .Attachments = attachments,
            .ConfigId = mail.config_id,
            .ExpiryTime = mail.expiry_time,
            .IsIntervalMail = mail.is_interval_mail,
        };
    }
};

mails: []Mail = &.{},
next_mail_id: i64 = 1,
bind_is_bind: bool = false,
bind_is_reward: bool = false,
bind_close_time: i64 = 0,

pub fn freeMail(gpa: Allocator, mail: Mail) void {
    gpa.free(mail.id);
    gpa.free(mail.title);
    gpa.free(mail.content);
    gpa.free(mail.sender);
    gpa.free(mail.attachments);
}

pub fn find(info: *MailInfo, id: []const u8) ?*Mail {
    for (info.mails) |*mail| {
        if (std.mem.eql(u8, mail.id, id)) return mail;
    }
    return null;
}

pub fn findByConfigId(info: *const MailInfo, config_id: i32) ?*const Mail {
    if (config_id <= 0) return null;
    for (info.mails) |*mail| {
        if (mail.config_id == config_id) return mail;
    }
    return null;
}

pub fn add(
    info: *MailInfo,
    gpa: Allocator,
    title: []const u8,
    content: []const u8,
    sender: []const u8,
    attachments: []const Attachment,
    received_time: i64,
    expiry_time: i64,
) !*Mail {
    const id = try std.fmt.allocPrint(gpa, "{d}", .{info.next_mail_id});
    errdefer gpa.free(id);
    const title_copy = try gpa.dupe(u8, title);
    errdefer gpa.free(title_copy);
    const content_copy = try gpa.dupe(u8, content);
    errdefer gpa.free(content_copy);
    const sender_copy = try gpa.dupe(u8, sender);
    errdefer gpa.free(sender_copy);
    const attachments_copy = try gpa.dupe(Attachment, attachments);
    errdefer gpa.free(attachments_copy);

    var new_mails = try gpa.alloc(Mail, info.mails.len + 1);
    errdefer gpa.free(new_mails);
    @memcpy(new_mails[0..info.mails.len], info.mails);
    new_mails[info.mails.len] = .{
        .id = id,
        .title = title_copy,
        .content = content_copy,
        .sender = sender_copy,
        .received_time = received_time,
        .expiry_time = expiry_time,
        .attachments = attachments_copy,
    };

    if (info.mails.len != 0) gpa.free(info.mails);
    info.mails = new_mails;
    info.next_mail_id += 1;
    return &info.mails[info.mails.len - 1];
}

pub fn markRead(info: *MailInfo, id: []const u8, now: i64) ?*Mail {
    const mail = info.find(id) orelse return null;
    if (mail.read_time == 0) mail.read_time = now;
    mail.state |= flag_read;
    return mail;
}

pub fn markClaimed(info: *MailInfo, id: []const u8, now: i64) ?*Mail {
    const mail = info.find(id) orelse return null;
    if (mail.read_time == 0) mail.read_time = now;
    mail.state |= flag_read | flag_claimed;
    return mail;
}

pub fn setFavorite(info: *MailInfo, id: []const u8, favorite: bool) ?*Mail {
    const mail = info.find(id) orelse return null;
    if (favorite) {
        mail.state |= flag_favorite;
    } else {
        mail.state &= ~flag_favorite;
    }
    return mail;
}

pub fn remove(info: *MailInfo, gpa: Allocator, id: []const u8) !bool {
    const index = for (info.mails, 0..) |mail, i| {
        if (std.mem.eql(u8, mail.id, id)) break i;
    } else return false;

    const remaining = info.mails.len - 1;
    var new_mails: []Mail = &.{};
    if (remaining != 0) new_mails = try gpa.alloc(Mail, remaining);
    @memcpy(new_mails[0..index], info.mails[0..index]);
    @memcpy(new_mails[index..], info.mails[index + 1 ..]);

    freeMail(gpa, info.mails[index]);
    gpa.free(info.mails);
    info.mails = new_mails;
    return true;
}

/// Removes expired mails. When `out_expired_attachments` is given, the
/// unclaimed attachments of every removed mail are appended to it first so the
/// caller can pay them out; otherwise the reward dies with the mail.
pub fn expire(
    info: *MailInfo,
    gpa: Allocator,
    now: i64,
    out_expired_attachments: ?*std.ArrayList(Attachment),
) !usize {
    var removed: usize = 0;
    for (info.mails) |mail| {
        if (mail.isExpired(now)) removed += 1;
    }
    if (removed == 0) return 0;

    const remaining = info.mails.len - removed;
    var new_mails: []Mail = &.{};
    if (remaining != 0) new_mails = try gpa.alloc(Mail, remaining);

    var write_index: usize = 0;
    for (info.mails) |mail| {
        if (mail.isExpired(now)) {
            if (out_expired_attachments) |out| {
                if (mail.hasAttachments() and (mail.state & flag_claimed) == 0) {
                    try out.appendSlice(gpa, mail.attachments);
                }
            }
            freeMail(gpa, mail);
            continue;
        }
        new_mails[write_index] = mail;
        write_index += 1;
    }

    gpa.free(info.mails);
    info.mails = new_mails;
    return removed;
}

pub fn listPb(info: MailInfo, arena: Allocator, now: i64) !std.ArrayList(pb.PbMailInfo) {
    var list: std.ArrayList(pb.PbMailInfo) = .empty;
    try list.ensureTotalCapacity(arena, info.mails.len);
    for (info.mails) |mail| {
        if (mail.isExpired(now)) continue;
        list.appendAssumeCapacity(try mail.toPb(arena));
    }
    return list;
}

pub fn deinit(info: MailInfo, gpa: Allocator) void {
    std.zon.parse.free(gpa, info);
}
