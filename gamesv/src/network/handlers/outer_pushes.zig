const std = @import("std");
const pb = @import("proto").pb;
const Transaction = @import("../handlers.zig").Transaction;
const Scene = @import("../../logic/Scene.zig");
const mem = @import("../../mem.zig");

const log = std.log.scoped(.outer_push);
const max_entity_dilation: f32 = 32.0;
const max_need_block_ids: usize = 4096;

pub fn onEntityTimeDilationPush(
    txn: *Transaction(pb.EntityTimeDilationPush),
    scene: *Scene,
    alloc: mem.Alloc,
) !void {
    const entity_id = txn.message.EntityId;
    const raw = txn.message.TimeDilation;
    if (entity_id <= 0 or !std.math.isFinite(raw)) {
        log.debug("ignored invalid entity time dilation entity={d} dilation={}", .{ entity_id, raw });
        return;
    }
    const dilation = std.math.clamp(raw, 0.0, max_entity_dilation);
    if (dilation == 1.0) {
        _ = scene.entity_time_dilations.remove(entity_id);
        return;
    }
    try scene.entity_time_dilations.put(alloc.gpa, entity_id, dilation);
}

pub fn onSceneBlockSplitPlayerNeedBlockPush(
    txn: *Transaction(pb.SceneBlockSplitPlayerNeedBlockPush),
    scene: *Scene,
    alloc: mem.Alloc,
) !void {
    scene.player_need_block_ids.clearRetainingCapacity();
    for (txn.message.PlayerNeedBlockId.items) |block_id| {
        if (block_id <= 0) continue;
        if (scene.player_need_block_ids.items.len >= max_need_block_ids) break;
        try scene.player_need_block_ids.append(alloc.gpa, block_id);
    }
}

pub fn onScreenShotTakenPush(
    _: *Transaction(pb.ScreenShotTakenPush),
    scene: *?Scene,
) !void {
    if (scene.*) |active_scene| {
        log.info("screenshot taken player={d} scene={d}", .{ active_scene.player_id, active_scene.instance_id });
    } else {
        log.info("screenshot taken outside an active scene", .{});
    }
}

fn clip(value: []const u8) []const u8 {
    return value[0..@min(value.len, 96)];
}

pub fn onVersionInfoPush(txn: *Transaction(pb.VersionInfoPush)) !void {
    log.info("client version app={s} launcher={s} resource={s}", .{
        clip(txn.message.AppVersion),
        clip(txn.message.LauncherVersion),
        clip(txn.message.ResourceVersion),
    });
}
