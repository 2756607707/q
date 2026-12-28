const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const mem = @import("../../mem.zig");
const EventQueue = @import("../EventQueue.zig");
const Connection = @import("../../network/Connection.zig");
const Assets = @import("../../data/Assets.zig");
const PlayerLivenessComponent = @import("../component/player/PlayerLivenessComponent.zig");
const PlayerBasicComponent = @import("../component/player/PlayerBasicComponent.zig");
const PlayerInventoryComponent = @import("../component/player/PlayerInventoryComponent.zig");
const PlayerQuestComponent = @import("../component/player/PlayerQuestComponent.zig");
const PlayerSideQuestComponent = @import("../component/player/PlayerSideQuestComponent.zig");
const PlayerEchoComponent = @import("../component/player/PlayerEchoComponent.zig");
const PlayerMapComponent = @import("../component/player/PlayerMapComponent.zig");
const PlayerBattlePassComponent = @import("../component/player/PlayerBattlePassComponent.zig");
const WeeklyFrameworkState = @import("../../fs/WeeklyFrameworkState.zig");
const liveness_helper = @import("../helpers/liveness.zig");
const weekly = @import("../helpers/weekly_framework.zig");

const FileSystem = common.FileSystem;
const log = std.log.scoped(.periodic_push);

fn nowSeconds(io: std.Io) i64 {
    const realtime_clock: std.Io.Clock = .real;
    return realtime_clock.now(io).toSeconds();
}

pub fn onDailyResetPush(
    _: EventQueue.Dequeue(.daily_reset_due),
    conn: *Connection,
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    liveness_comp: *PlayerLivenessComponent,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
    echo_comp: *const PlayerEchoComponent,
    map_comp: *const PlayerMapComponent,
) !void {
    const now = nowSeconds(io);
    const ctx: liveness_helper.Context = .{
        .alloc = alloc,
        .fs = fs,
        .assets = assets,
        .conn = conn,
        .io = io,
        .liveness_comp = liveness_comp,
        .basic_comp = basic_comp,
        .inventory_comp = inventory_comp,
        .quest_comp = quest_comp,
        .side_quest_comp = side_quest_comp,
        .echo_comp = echo_comp,
        .map_comp = map_comp,
    };
    const changed = try liveness_helper.ensureDaily(&ctx, now);
    if (!changed) return;
    liveness_helper.pushDailyDataAfterReset(&ctx, now);
    log.info("daily liveness refresh pushed to player {d}", .{liveness_comp.player_id});
}

pub fn onWeeklyResetPush(
    _: EventQueue.Dequeue(.weekly_reset_due),
    conn: *Connection,
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    battle_pass_comp: *PlayerBattlePassComponent,
) !void {
    const now = nowSeconds(io);

    var scratch_state = std.heap.ArenaAllocator.init(alloc.gpa);
    defer scratch_state.deinit();
    const scratch = scratch_state.allocator();

    var state = weekly.loadState(scratch, fs, basic_comp.player_id) catch |err| blk: {
        log.err("failed to load weekly framework state for player {d}: {t}", .{
            basic_comp.player_id,
            err,
        });
        break :blk WeeklyFrameworkState{};
    };
    const ctx: weekly.Context = .{
        .alloc = alloc,
        .fs = fs,
        .assets = assets,
        .conn = conn,
        .io = io,
        .basic_comp = basic_comp,
        .inventory_comp = inventory_comp,
        .player_id = basic_comp.player_id,
        .scratch = scratch,
    };
    const changed = try weekly.rolloverIfNeeded(&ctx, &state, now);
    if (changed) {
        weekly.pushInfoNotify(&ctx, state, now);
        log.info("weekly framework rollover pushed to player {d}", .{basic_comp.player_id});
    }

    conn.push(alloc.gpa, io, pb.BattlePassExpNotify{
        .LevelExp = battle_pass_comp.info.exp,
        .RecurringRewards = .empty,
        .Level = battle_pass_comp.info.level,
        .WeekExp = battle_pass_comp.info.week_exp,
    }) catch |err| {
        log.err("failed to push battle pass exp notify after weekly reset: {t}", .{err});
    };
}
