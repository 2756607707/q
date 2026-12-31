const std = @import("std");
const pb = @import("proto").pb;
const Transaction = @import("../handlers.zig").Transaction;
const mem = @import("../../mem.zig");
const Assets = @import("../../data/Assets.zig");
const Scene = @import("../../logic/Scene.zig");
const PlayerQuestComponent = @import("../../logic/component/player/PlayerQuestComponent.zig");
const foundation_core = @import("../../logic/helpers/foundation_core.zig");

const log = std.log.scoped(.foundation_core);

pub fn onFoundationCoreOperateRequest(
    txn: *Transaction(pb.FoundationCoreOperateRequest),
    scene: *Scene,
    assets: *const Assets,
    qc: *PlayerQuestComponent,
    io: std.Io,
    alloc: mem.Alloc,
) !void {
    const outcome = foundation_core.operate(.{
        .scene = scene,
        .assets = assets,
        .conn = txn.conn,
        .io = io,
        .gpa = alloc.gpa,
        .arena = alloc.arena,
        .qc = qc,
    }, txn.message.FoundationEntityIncId, txn.message.IsTakeOut) catch |err| {
        log.warn("foundation core operate failed for {d}: {t}", .{ txn.message.FoundationEntityIncId, err });
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };

    const entity_id = std.math.cast(i32, txn.message.FoundationEntityIncId) orelse 0;
    txn.respond(.{
        .FromFoundationEntityId = entity_id,
        .ErrorCode = outcome.error_code,
        .FoundationCoreInfo = outcome.core,
    });
}
