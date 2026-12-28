const std = @import("std");
const pb = @import("proto").pb;
const Transaction = @import("../handlers.zig").Transaction;

pub fn onHeartbeatRequest(txn: *Transaction(pb.HeartbeatRequest)) !void {
    std.log.scoped(.heartbeat).info("heartbeat handler invoked", .{});
    txn.respond(.{});
}

// AllMsgResponse declares ErrCode@14 and the phone-message controller reads it:
// an omitted Optional decodes client-side as `undefined`, i.e. not KRs, so the
// message list has to be reported as a failure every time.
pub fn onAllMsgRequest(txn: *Transaction(pb.AllMsgRequest)) !void {
    txn.respond(.{ .ErrCode = .Success });
}
