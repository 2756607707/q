const std = @import("std");
const pb = @import("proto").pb;
const Transaction = @import("../handlers.zig").Transaction;
const common = @import("common");
const mem = @import("../../mem.zig");
const Assets = @import("../../data/Assets.zig");
const FileSystem = common.FileSystem;
const PlayerBasicComponent = @import("../../logic/component/player/PlayerBasicComponent.zig");
const PlayerInventoryComponent = @import("../../logic/component/player/PlayerInventoryComponent.zig");
const DailyResetScheduler = @import("../../logic/schedulers/DailyResetScheduler.zig");
const month_card = @import("../../logic/helpers/month_card.zig");
const MonthCardState = @import("../../fs/MonthCardState.zig");
const Reward = @import("../../logic/helpers/reward.zig");

const log = std.log.scoped(.month_card);

fn nowSeconds(io: std.Io) i64 {
    const clock: std.Io.Clock = .real;
    return clock.now(io).toSeconds();
}

pub fn onMonthCardRequest(
    txn: *Transaction(pb.MonthCardRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
) !void {
    const now = nowSeconds(io);
    var state = month_card.loadState(fs, alloc.arena, basic_comp.player_id) catch |err| blk: {
        log.warn("failed to load month card state for player {d}: {t}", .{ basic_comp.player_id, err });
        break :blk MonthCardState{};
    };

    var daily_got = false;
    if (state.end_ts > now) {
        const today = DailyResetScheduler.dayIndex(now);
        if (state.last_daily_day != today) {
            const reward = month_card.dailyReward(assets);
            state.last_daily_day = today;
            month_card.saveState(fs, alloc.arena, basic_comp.player_id, state) catch |err| {
                log.err("failed to save month card state for player {d}: {t}", .{ basic_comp.player_id, err });
                txn.respond(.{
                    .Days = month_card.remainingDays(state, now),
                    .IsDailyGot = false,
                    .ErrorCode = .InternalError,
                });
                return;
            };
            Reward.grantItem(
                fs,
                txn.conn,
                io,
                alloc,
                assets,
                inventory_comp,
                basic_comp,
                reward.item_id,
                reward.count,
            ) catch |err| {
                log.err("failed to grant month card daily reward for player {d}: {t}", .{
                    basic_comp.player_id,
                    err,
                });
            };
            txn.conn.push(alloc.gpa, io, month_card.buildDailyNotify(
                reward.item_id,
                reward.count,
                month_card.remainingDays(state, now),
            )) catch |err| {
                log.warn("failed to push month card daily reward notify: {t}", .{err});
            };
            daily_got = true;
        } else {
            daily_got = true;
        }
    }

    txn.respond(.{
        .Days = month_card.remainingDays(state, now),
        .IsDailyGot = daily_got,
        .ErrorCode = .Success,
    });
}
