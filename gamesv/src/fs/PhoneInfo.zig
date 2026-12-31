const PhoneInfo = @This();
const std = @import("std");
const pb = @import("proto").pb;

const Allocator = std.mem.Allocator;

pub const default: PhoneInfo = .{};
pub const data_path = "phone_info";

pub const Message = struct {
    config_id: i32 = 0,
    last_config_id: i32 = 0,
    is_read: bool = false,
    is_received: bool = true,
    unlock_time: i64 = 0,
    is_finish: bool = false,
};

messages: []Message = &.{},

pub fn toPb(message: Message) pb.ShortMessageInfo {
    return .{
        .ConfigId = message.config_id,
        .LastConfigId = message.last_config_id,
        .IsRead = message.is_read,
        .IsReceived = message.is_received,
        .UnlockTime = message.unlock_time,
        .IsFinish = message.is_finish,
    };
}

pub fn find(info: *PhoneInfo, config_id: i32) ?*Message {
    for (info.messages) |*message| {
        if (message.config_id == config_id) return message;
    }
    return null;
}

pub fn listPb(info: PhoneInfo, arena: Allocator) !std.ArrayList(pb.ShortMessageInfo) {
    var list: std.ArrayList(pb.ShortMessageInfo) = .empty;
    try list.ensureTotalCapacity(arena, info.messages.len);
    for (info.messages) |message| list.appendAssumeCapacity(toPb(message));
    return list;
}

/// Appends a new received (unread) message. Caller persists first, then swaps
/// `info.messages` with the returned slice.
pub fn withAdded(info: PhoneInfo, gpa: Allocator, message: Message) ![]Message {
    var next = try gpa.alloc(Message, info.messages.len + 1);
    @memcpy(next[0..info.messages.len], info.messages);
    next[info.messages.len] = message;
    return next;
}

pub fn deinit(info: PhoneInfo, gpa: Allocator) void {
    std.zon.parse.free(gpa, info);
}
