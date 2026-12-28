const std = @import("std");
const pb = @import("proto").pb;
const mem = @import("../../mem.zig");
const Transaction = @import("../handlers.zig").Transaction;

// 28506. The client calls FullUpdateAccessPathTimeServerConfig(e.Pb_) and that
// function starts with `e.forEach(...)` with no undefined guard, so the payload
// field must be a PRESENT array on the wire.
//
// proto/src/root.zig:92-93 encodes a Repeated field by looping over .items, so an
// empty ArrayList writes ZERO bytes -- respond(.{}) and
// respond(.{ .AccessPathTimeServerConfig = .empty }) produce byte-identical empty
// payloads (measured: both 0 bytes). The only way to make the client see a list
// is to send at least one element.
//
// There is no AccessPathTime config table, so there is no real window to
// publish. Sending one row with a window that always covers the current server
// time is the honest equivalent of "no restriction": IsAccessPathInOpenTime
// returns true while begin <= now <= end. The exact Id is irrelevant to the
// client -- it only keys the map so any later refresh replaces this row; 0 is
// used here as the neutral value.
pub fn onAccessPathTimeServerConfigRequest(
    txn: *Transaction(pb.AccessPathTimeServerConfigRequest),
    alloc: mem.Alloc,
    io: std.Io,
) !void {
    var configs: std.ArrayList(pb.AccessPathTimeServerConfig) = .empty;

    const now = std.Io.Clock.real.now(io).toSeconds();
    try configs.append(alloc.arena, .{
        .Id = 0,
        .BeginTime = 0,
        .EndTime = now + 86400 * 365 * 100,
    });

    txn.respond(.{ .AccessPathTimeServerConfig = configs });
}
