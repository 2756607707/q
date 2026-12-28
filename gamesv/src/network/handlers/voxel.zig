const std = @import("std");
const pb = @import("proto").pb;
const Transaction = @import("../handlers.zig").Transaction;

// WorldModel opens an error tip whenever Q4n !== KRs and only applies
// ServerCaveMode on success, so the error code has to be explicit.
pub fn onUpdateVoxelEnvRequest(txn: *Transaction(pb.UpdateVoxelEnvRequest)) !void {
    txn.respond(.{ .ErrorCode = .Success, .ServerCaveMode = txn.message.ServerCaveMode });
}
