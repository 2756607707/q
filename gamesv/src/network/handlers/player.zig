const std = @import("std");
const pb = @import("proto").pb;
const mem = @import("../../mem.zig");
const Transaction = @import("../handlers.zig").Transaction;
const PlayerPhoneComponent = @import("../../logic/component/player/PlayerPhoneComponent.zig");
const PhoneInfo = @import("../../fs/PhoneInfo.zig");

pub fn onHeartbeatRequest(txn: *Transaction(pb.HeartbeatRequest)) !void {
    txn.respond(.{});
}

// 4.0 id 27824 / 19154 (legacy name AllMsgRequest/AllMsgResponse, same wire fields).
pub fn onAllMsgRequest(
    txn: *Transaction(pb.ShortMessageInfoRequest),
    phone_comp: *PlayerPhoneComponent,
    alloc: mem.Alloc,
) !void {
    const infos = try phone_comp.info.listPb(alloc.arena);
    txn.respond(.{ .ErrCode = .Success, .ShortMessageInfos = infos });
}
