const std = @import("std");
const pb = @import("proto").pb;
const Transaction = @import("../handlers.zig").Transaction;

pub fn onPlayerVoxelEnvRequest(txn: *Transaction(pb.PlayerVoxelEnvRequest)) !void {
    // 4.0 renamed UpdateVoxelEnvRequest to PlayerVoxelEnvRequest and
    // ServerCaveMode to VoxelEnv on both sides (wire number 8 / 4 unchanged).
    txn.respond(.{ .ErrorCode = .Success, .VoxelEnv = txn.message.VoxelEnv });
}
