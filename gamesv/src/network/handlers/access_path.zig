const std = @import("std");
const pb = @import("proto").pb;
const mem = @import("../../mem.zig");
const Transaction = @import("../handlers.zig").Transaction;

pub fn onAccessPathTimeServerConfigRequest(
    txn: *Transaction(pb.AccessPathTimeServerConfigRequest),
    alloc: mem.Alloc,
    io: std.Io,
) !void {
    var configs: std.ArrayList(pb.AccessPathTimeServerConfig) = .empty;

    const now = (std.Io.Clock.real).now(io).toSeconds();
    try configs.append(alloc.arena, .{
        .Id = 0,
        .BeginTime = 0,
        .EndTime = now + 86400 * 365 * 100,
    });

    txn.respond(.{ .AccessPathTimeServerConfig = configs });
}
