const std = @import("std");
const pb = @import("proto").pb;
const Transaction = @import("../handlers.zig").Transaction;
const dispatch = @import("combat.zig");
const Scene = @import("../../logic/Scene.zig");
const Io = std.Io;

// Dilation below this is treated as a "hold" that must expire; a client that
// never sends the matching resume used to freeze scene time for the whole
// session, which stops boss FSM animation and player movement.
const min_allowed_dilation: f64 = 0.05;
const frozen_recover_ms: i64 = 3_000;
const max_dilation: f64 = 32.0;

fn sanitizeDilation(raw: f64) struct { dilation: f64, recovered: bool } {
    if (!std.math.isFinite(raw)) return .{ .dilation = 1.0, .recovered = true };
    if (raw < min_allowed_dilation) return .{ .dilation = min_allowed_dilation, .recovered = false };
    return .{ .dilation = @min(raw, max_dilation), .recovered = true };
}

pub fn RTimeStopPush(
    push: pb.RTimeStopPush,
    scene: *Scene,
    io: Io,
) !void {
    const clock: Io.Clock = .awake;
    const now = clock.now(io).toMilliseconds();
    const dilation: f64 = @floatFromInt(push.Dilation);
    const sane = sanitizeDilation(dilation);
    scene.scene_time.setDilation(now, sane.dilation);
    scene.scene_time_recover_at_ms = if (sane.recovered) 0 else now + frozen_recover_ms;
}

pub fn onTimeStopPush(
    txn: *Transaction(pb.TimeStopPush),
    scene: *Scene,
    io: Io,
) !void {
    const clock: Io.Clock = .awake;
    const now = clock.now(io).toMilliseconds();
    const sane = sanitizeDilation(txn.message.TimeDilation);
    scene.scene_time.setDilation(now, sane.dilation);
    scene.scene_time_recover_at_ms = if (sane.recovered) 0 else now + frozen_recover_ms;
}

/// Called from the connection tick: restores normal scene time if a client
/// stopped it and never sent the resume push.
pub fn expiringTimeStops(scene: *Scene, io: Io) bool {
    if (scene.scene_time_recover_at_ms == 0) return false;
    const clock: Io.Clock = .awake;
    const now = clock.now(io).toMilliseconds();
    if (now < scene.scene_time_recover_at_ms) return false;
    scene.scene_time_recover_at_ms = 0;
    scene.scene_time.setDilation(now, 1.0);
    return true;
}

pub fn onTimeCheckRequest(
    txn: *Transaction(pb.TimeCheckRequest),
    io: Io,
    scene: *Scene,
) !void {
    const rtc: Io.Clock = .real;
    const monotonic_clock: Io.Clock = .awake;
    const now_ms = rtc.now(io).toMilliseconds();
    const monotonic_now = monotonic_clock.now(io).toMilliseconds();
    const flow_ts = scene.scene_time.currentFlowTimestamp(monotonic_now);
    std.log.scoped(.time).info("timecheck client={d} server={d} flow={d} dil={d} fdil={d}", .{
        txn.message.ClientTime, now_ms, flow_ts, txn.message.TimeDilation, txn.message.FlowTimeDilation,
    });
    txn.respond(.{
        .ClientTime = txn.message.ClientTime,
        .ServerTime = now_ms,
        .ServerCombatTime = now_ms,
        .ServerStopTime = now_ms,
        .ServerFlowTimestamp = flow_ts,
        .ErrorCode = .Success,
    });
}
