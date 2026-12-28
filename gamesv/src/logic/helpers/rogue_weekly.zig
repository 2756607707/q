const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const Assets = @import("../../data/Assets.zig");
const file_util = @import("../../fs/file_util.zig");
const comp_util = @import("../component/comp_util.zig");
const RogueWeeklyState = @import("../../fs/RogueWeeklyState.zig");
const PlayerBasicComponent = @import("../component/player/PlayerBasicComponent.zig");
const PlayerInventoryComponent = @import("../component/player/PlayerInventoryComponent.zig");
const weekly_framework = @import("weekly_framework.zig");
const WeeklyFrameworkState = @import("../../fs/WeeklyFrameworkState.zig");

const FileSystem = common.FileSystem;

pub const cycle_epoch_ts: i64 = 1_739_736_000;
pub const week_seconds: i64 = 7 * 24 * 60 * 60;

pub const CycleSelection = struct {
    cycle_id: i32 = 0,
    activity_id: i32 = 0,
    week_seq: i64 = 0,
    start_ts: i64 = 0,
    end_ts: i64 = 0,
    max_score: i32 = 0,
};

pub fn scoreItemId(assets: *const Assets) i32 {
    const configured = assets.tables.common_params.WeeklyChallengeScoreId;
    return if (configured > 0) configured else 78;
}

pub fn currentScore(assets: *const Assets, inventory_comp: *const PlayerInventoryComponent) i32 {
    return inventory_comp.info.normalItemCount(scoreItemId(assets));
}

pub fn selectCycle(assets: *const Assets, now: i64) CycleSelection {
    const rows = assets.tables.rogue_weekly_cycle.items;
    var scheduled_count: usize = 0;
    for (rows) |row| {
        if (row.ActivityId != 0) scheduled_count += 1;
    }

    const week_seq = @divFloor(now - cycle_epoch_ts, week_seconds);
    const start_ts = cycle_epoch_ts + week_seq * week_seconds;

    if (scheduled_count == 0) {
        if (rows.len == 0) return .{};
        const row = rows[0];
        return .{
            .cycle_id = row.Id,
            .activity_id = row.ActivityId,
            .week_seq = week_seq,
            .start_ts = start_ts,
            .end_ts = start_ts + week_seconds,
            .max_score = row.MaxScore,
        };
    }

    const target: usize = @intCast(@mod(week_seq, @as(i64, @intCast(scheduled_count))));
    var seen: usize = 0;
    for (rows) |row| {
        if (row.ActivityId == 0) continue;
        if (seen == target) {
            return .{
                .cycle_id = row.Id,
                .activity_id = row.ActivityId,
                .week_seq = week_seq,
                .start_ts = start_ts,
                .end_ts = start_ts + week_seconds,
                .max_score = row.MaxScore,
            };
        }
        seen += 1;
    }
    return .{};
}

pub fn maxRewardScore(assets: *const Assets, cycle_id: i32) i32 {
    var max_score: i32 = 0;
    for (assets.tables.rogue_weekly_reward.items) |row| {
        if (row.CycleId != cycle_id) continue;
        if (row.Score > max_score) max_score = row.Score;
    }
    return max_score;
}

pub fn loadState(fs: *FileSystem, allocator: std.mem.Allocator, player_id: i32) !RogueWeeklyState {
    return try file_util.loadZon(
        RogueWeeklyState,
        allocator,
        allocator,
        fs,
        "player/{d}/{s}",
        .{ player_id, RogueWeeklyState.data_path },
    ) orelse .{};
}

pub fn saveState(fs: *FileSystem, allocator: std.mem.Allocator, player_id: i32, state: RogueWeeklyState) !void {
    const path = try std.fmt.allocPrint(allocator, "player/{d}/{s}", .{ player_id, RogueWeeklyState.data_path });
    try comp_util.saveStruct(fs, state, path, allocator);
}

pub fn rewardDropPackage(
    assets: *const Assets,
    basic_comp: *const PlayerBasicComponent,
    target_reward: i32,
) ?i32 {
    const world_level = if (basic_comp.info.attributes.cur_world_level > 0)
        basic_comp.info.attributes.cur_world_level
    else
        1;
    return weekly_framework.resolveDropPackage(assets, target_reward, world_level);
}

/// Settles a rogue-weekly run as the player leaves its instance: the cycle
/// row whose InstId matches pays BaseScore, so every clear lands on the
/// weekly meter the reward ladder and the activity panel read.
pub fn awardScoreForInstance(
    fs: *FileSystem,
    io: std.Io,
    alloc: @import("../../mem.zig").Alloc,
    assets: *const Assets,
    conn: *@import("../../network/Connection.zig"),
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    instance_id: i32,
) !i32 {
    if (instance_id <= 0) return 0;
    const selection = selectCycle(assets, std.Io.Clock.real.now(io).toSeconds());
    if (selection.cycle_id == 0) return 0;

    var base_score: i32 = 0;
    var max_score: i32 = 0;
    for (assets.tables.rogue_weekly_cycle.items) |row| {
        if (row.Id != selection.cycle_id) continue;
        if (row.InstId != instance_id) continue;
        base_score = row.BaseScore;
        max_score = row.MaxScore;
        break;
    }
    if (base_score <= 0) return 0;

    const ctx: weekly_framework.Context = .{
        .alloc = alloc,
        .fs = fs,
        .assets = assets,
        .conn = conn,
        .io = io,
        .basic_comp = basic_comp,
        .inventory_comp = inventory_comp,
        .player_id = basic_comp.player_id,
        .scratch = alloc.arena,
    };

    // Score is stored on the inventory as a normal item, so a fresh week must
    // clear the previous week's meter before the run pays into it.
    var weekly_state = weekly_framework.loadState(alloc.arena, fs, basic_comp.player_id) catch WeeklyFrameworkState{};
    const now_s = std.Io.Clock.real.now(io).toSeconds();
    _ = weekly_framework.rolloverIfNeeded(&ctx, &weekly_state, now_s) catch {};

    const current = currentScore(assets, inventory_comp);
    const capped = if (max_score > 0) @min(base_score, @max(max_score - current, 0)) else base_score;
    if (capped <= 0) return 0;

    weekly_framework.addScore(&ctx, capped);
    return capped;
}
