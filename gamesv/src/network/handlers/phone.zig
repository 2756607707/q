const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const mem = @import("../../mem.zig");
const Transaction = @import("../handlers.zig").Transaction;
const PlayerPhoneComponent = @import("../../logic/component/player/PlayerPhoneComponent.zig");
const PhoneInfo = @import("../../fs/PhoneInfo.zig");
const file_util = @import("../../fs/file_util.zig");

const FileSystem = common.FileSystem;

fn nowSeconds(io: std.Io) i64 {
    return (std.Io.Clock.real).now(io).toSeconds();
}

fn writeNextInfo(
    phone_comp: *PlayerPhoneComponent,
    fs: *FileSystem,
    alloc: mem.Alloc,
    next_info: PhoneInfo,
) !void {
    const path = try std.fmt.allocPrint(alloc.arena, "player/{d}/{s}", .{ phone_comp.player_id, PhoneInfo.data_path });
    fs.writeFile(path, try file_util.serializeZon(alloc.arena, next_info)) catch |err| return err;
}

pub fn onShortMessageReadRequest(
    txn: *Transaction(pb.ShortMessageReadRequest),
    phone_comp: *PlayerPhoneComponent,
    fs: *FileSystem,
    alloc: mem.Alloc,
    io: std.Io,
) !void {
    _ = io;
    const config_id = txn.message.ConfigId;
    const message = PhoneInfo.find(&phone_comp.info, config_id) orelse {
        txn.respond(.{ .ErrCode = .ShortMessageNoData });
        return;
    };
    if (message.is_read) {
        txn.respond(.{ .ErrCode = .Success });
        return;
    }

    const next_messages = try alloc.arena.alloc(PhoneInfo.Message, phone_comp.info.messages.len);
    @memcpy(next_messages, phone_comp.info.messages);
    for (next_messages) |*entry| {
        if (entry.config_id == config_id) entry.is_read = true;
    }
    var next_info = phone_comp.info;
    next_info.messages = next_messages;
    writeNextInfo(phone_comp, fs, alloc, next_info) catch {
        txn.respond(.{ .ErrCode = .InternalError });
        return;
    };
    message.is_read = true;
    txn.respond(.{ .ErrCode = .Success });
}

pub fn onShortMessageUpdateRequest(
    txn: *Transaction(pb.ShortMessageUpdateRequest),
    phone_comp: *PlayerPhoneComponent,
    fs: *FileSystem,
    alloc: mem.Alloc,
    io: std.Io,
) !void {
    _ = io;
    const config_id = txn.message.ConfigId;
    const message = PhoneInfo.find(&phone_comp.info, config_id) orelse {
        txn.respond(.{ .ErrCode = .ShortMessageNoData });
        return;
    };
    const want_finish = message.is_finish or txn.message.IsFinish;
    const want_last = if (txn.message.LastConfigId > 0) txn.message.LastConfigId else message.last_config_id;
    if (want_finish == message.is_finish and want_last == message.last_config_id) {
        txn.respond(.{ .ErrCode = .Success });
        return;
    }

    const next_messages = try alloc.arena.alloc(PhoneInfo.Message, phone_comp.info.messages.len);
    @memcpy(next_messages, phone_comp.info.messages);
    for (next_messages) |*entry| {
        if (entry.config_id == config_id) {
            entry.is_finish = want_finish;
            entry.last_config_id = want_last;
            // Completing the read progress implies the message was opened.
            if (want_finish) entry.is_read = true;
        }
    }
    var next_info = phone_comp.info;
    next_info.messages = next_messages;
    writeNextInfo(phone_comp, fs, alloc, next_info) catch {
        txn.respond(.{ .ErrCode = .InternalError });
        return;
    };
    message.is_finish = want_finish;
    message.last_config_id = want_last;
    if (want_finish) message.is_read = true;
    txn.respond(.{ .ErrCode = .Success });
}
