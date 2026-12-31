const std = @import("std");
const pb = @import("proto").pb;
const mem = @import("../../mem.zig");
const Assets = @import("../../data/Assets.zig");
const Transaction = @import("../handlers.zig").Transaction;

pub fn onLoadingConfigRequest(
    txn: *Transaction(pb.LoadingLevelAreaRequest),
    assets: *const Assets,
    alloc: mem.Alloc,
    io: std.Io,
) !void {
    // 4.0 renamed LoadingConfig(.*) to LoadingLevelArea(.*); the inner row
    // LoadingConfig became LoadingAreaConfig with the same 3 fields (Id #1,
    // BeginTime #2, EndTime #3).
    const now_ms: i64 = std.Io.Clock.real.now(io).toMilliseconds();
    const default_end_ms: i64 = now_ms + 365 * 24 * 60 * 60 * 1000;
    var configs: std.ArrayList(pb.LoadingAreaConfig) = .empty;
    for (assets.tables.loading_level_area.items) |row| {
        // LoadingLevelArea uses 0/0 for permanent entries; emit real epoch-ms
        // bounds only for entries that carry an explicit schedule or limit.
        if (!row.IsLimitShow and row.BeginTime == 0 and row.EndTime == 0) continue;
        const begin_ms: i64 = if (row.BeginTime > 1_000_000_000_000)
            row.BeginTime
        else if (row.BeginTime > 1_000_000_000)
            row.BeginTime * 1000
        else
            now_ms - 86_400_000;
        const end_ms: i64 = if (row.EndTime > 1_000_000_000_000)
            row.EndTime
        else if (row.EndTime > 1_000_000_000)
            row.EndTime * 1000
        else
            default_end_ms;
        try configs.append(alloc.arena, .{
            .Id = row.Id,
            .BeginTime = begin_ms,
            .EndTime = end_ms,
        });
    }
    txn.respond(.{ .LimitConfigs = configs });
}
