const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const mem = @import("../../mem.zig");
const Assets = @import("../../data/Assets.zig");
const Connection = @import("../../network/Connection.zig");
const PlayerLivenessComponent = @import("../component/player/PlayerLivenessComponent.zig");
const PlayerBasicComponent = @import("../component/player/PlayerBasicComponent.zig");
const PlayerInventoryComponent = @import("../component/player/PlayerInventoryComponent.zig");
const PlayerQuestComponent = @import("../component/player/PlayerQuestComponent.zig");
const PlayerSideQuestComponent = @import("../component/player/PlayerSideQuestComponent.zig");
const PlayerEchoComponent = @import("../component/player/PlayerEchoComponent.zig");
const PlayerResetComponent = @import("../component/player/PlayerResetComponent.zig");
const PlayerMapComponent = @import("../component/player/PlayerMapComponent.zig");
const LivenessInfo = @import("../../fs/LivenessInfo.zig");
const condition_eval = @import("condition_eval.zig");
const Reward = @import("reward.zig");
const DailyResetScheduler = @import("../schedulers/DailyResetScheduler.zig");
const liveness_tasks = @import("liveness_tasks.zig");
const daily_progress = @import("daily_progress.zig");
const file_util = @import("../../fs/file_util.zig");

const FileSystem = common.FileSystem;
const log = std.log.scoped(.liveness);

pub const Context = struct {
    alloc: mem.Alloc,
    fs: *FileSystem,
    assets: *const Assets,
    conn: *Connection,
    io: std.Io,
    liveness_comp: *PlayerLivenessComponent,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
    echo_comp: *const PlayerEchoComponent,
    reset_comp: ?*const PlayerResetComponent = null,
    map_comp: ?*const PlayerMapComponent = null,
};

pub const TaskGrant = struct {
    item_id: i32,
    count: i32,
};

pub const TaskClaimResult = struct {
    code: pb.ErrorCode = .Success,
    task_ids: std.ArrayList(i32) = .empty,
    grants: std.ArrayList(TaskGrant) = .empty,
    points: i32 = 0,
};

fn taskOrderKey(task_id: i32, day: i64) u64 {
    var h: u64 = @as(u64, @bitCast(@as(i64, task_id))) ^
        (@as(u64, @bitCast(day)) *% 0x9E3779B97F4A7C15);
    h ^= h >> 33;
    h *%= 0xff51afd7ed558ccd;
    h ^= h >> 33;
    h *%= 0xc4ceb9fe1a85ec53;
    h ^= h >> 33;
    return h;
}

fn evalCtx(ctx: *const Context) condition_eval.Ctx {
    return .{
        .assets = ctx.assets,
        .basic_comp = ctx.basic_comp,
        .inventory_comp = ctx.inventory_comp,
        .quest_comp = ctx.quest_comp,
        .side_quest_comp = ctx.side_quest_comp,
        .echo_comp = ctx.echo_comp,
        .shop_comp = null,
        .liveness_info = &ctx.liveness_comp.info,
        .map_comp = ctx.map_comp,
    };
}

fn isKnownConditionType(cond_type: []const u8) bool {
    const supported = [_][]const u8{
        "CheckLevel",
        "CheckOriginWorldLevel",
        "CheckCurWorldLevel",
        "CheckFuncOpen",
        "ItemCheck",
        "CalabashLevel",
        "NewQuestState",
        "NewQuestStepState",
        "QuestNodeStatus",
        "CheckShop",
        "CheckDailyCounter",
    };
    for (supported) |name| {
        if (std.mem.eql(u8, cond_type, name)) return true;
    }
    return false;
}

pub fn unlockSatisfied(ctx: *const Context, condition_id: i64) bool {
    if (condition_id <= 0) return true;
    const id_i64 = condition_id;
    if (id_i64 > std.math.maxInt(i32)) return true;
    const id: i32 = @intCast(id_i64);

    if (ctx.assets.tables.condition.getDataById(id)) |cond| {
        if (!isKnownConditionType(cond.Type)) {
            // CheckDungeonId and other client-side conditions have no server
            // progress source yet; fail open.
            return true;
        }
        return condition_eval.evaluateCondition(evalCtx(ctx), id, 0);
    }
    if (ctx.assets.tables.condition_group.getDataById(id) != null) {
        return condition_eval.evaluateGroup(evalCtx(ctx), id);
    }
    return true;
}

fn livenessTaskCount(assets: *const Assets, available: usize) usize {
    var want: i32 = assets.tables.common_params.LivenessTaskCount;
    if (want <= 0) want = 13;
    var count: usize = @intCast(want);
    if (count > available) count = available;
    if (count == 0 and available > 0) count = 1;
    return count;
}

const TaskCandidate = struct {
    id: i32,
    update_type: i32,
    key: u64,
};

fn selectTasks(ctx: *const Context, day: i64) !void {
    const info = &ctx.liveness_comp.info;
    const gpa = ctx.alloc.gpa;
    const assets = ctx.assets;

    var candidates: [256]TaskCandidate = undefined;
    var n: usize = 0;
    for (assets.tables.liveness_task.items) |cfg| {
        if (cfg.TaskId <= 0) continue;
        if (!liveness_tasks.entersDailyPool(cfg.UpdateType)) continue;
        if (n >= candidates.len) break;
        candidates[n] = .{
            .id = cfg.TaskId,
            .update_type = cfg.UpdateType,
            .key = taskOrderKey(cfg.TaskId, day),
        };
        n += 1;
    }

    var i: usize = 1;
    while (i < n) : (i += 1) {
        const cur = candidates[i];
        var j = i;
        while (j > 0 and (candidates[j - 1].key > cur.key or
            (candidates[j - 1].key == cur.key and candidates[j - 1].id > cur.id))) : (j -= 1)
        {
            candidates[j] = candidates[j - 1];
        }
        candidates[j] = cur;
    }

    const count = livenessTaskCount(assets, n);
    if (count == 0) {
        info.selected_task_ids = &.{};
        info.tasks = &.{};
        info.selected_day = day;
        return;
    }

    const slots = try gpa.alloc(i32, count);
    var written: usize = 0;

    // Band 0 (mandatory) always goes in first, then band 2 while exploration
    // is still low, then bands 1 and 3 fill the remaining slots in hash order.
    appendBand(candidates[0..n], ctx, 0, slots, &written, count);
    if (!explorationSaturated(ctx)) {
        appendBand(candidates[0..n], ctx, 2, slots, &written, count);
    }
    appendBand(candidates[0..n], ctx, 1, slots, &written, count);
    appendBand(candidates[0..n], ctx, 3, slots, &written, count);

    // Any band combination that still leaves slots open (e.g. a mandatory row
    // locked by its UnlockCondition) falls back to plain hash order.
    if (written < count) {
        for (candidates[0..n]) |candidate| {
            if (written >= count) break;
            if (containsId(slots[0..written], candidate.id)) continue;
            slots[written] = candidate.id;
            written += 1;
        }
    }

    const selected_ids = try gpa.alloc(i32, written);
    const tasks = try gpa.alloc(LivenessInfo.TaskState, written);
    var filled: usize = 0;
    for (slots[0..written], 0..) |task_id, index| {
        const cfg = assets.tables.liveness_task.getDataById(task_id) orelse continue;
        selected_ids[filled] = cfg.TaskId;
        if (liveness_tasks.specFor(cfg.TaskId)) |spec| {
            tasks[filled] = .{
                .id = cfg.TaskId,
                .current = 0,
                .target = spec.target,
                .finished = false,
                .taken = false,
            };
        } else if (cfg.TaskId == liveness_tasks.waveplate_task_id) {
            tasks[filled] = .{
                .id = cfg.TaskId,
                .current = 0,
                .target = liveness_tasks.waveplate_task_target,
                .finished = false,
                .taken = false,
            };
        } else {
            // Tasks without a derived target (login / generic daily task)
            // keep the legacy behaviour: unlocked means finished.
            const unlocked = unlockSatisfied(ctx, cfg.UnlockCondition);
            tasks[filled] = .{
                .id = cfg.TaskId,
                .current = if (unlocked) 1 else 0,
                .target = 1,
                .finished = unlocked,
                .taken = false,
            };
        }
        _ = index;
        filled += 1;
    }

    const next_ids = try gpa.dupe(i32, selected_ids[0..filled]);
    errdefer gpa.free(next_ids);
    const next_tasks = try gpa.dupe(LivenessInfo.TaskState, tasks[0..filled]);
    if (info.selected_task_ids.len != 0) gpa.free(info.selected_task_ids);
    if (info.tasks.len != 0) gpa.free(info.tasks);
    info.selected_task_ids = next_ids;
    info.tasks = next_tasks;
    gpa.free(selected_ids);
    gpa.free(tasks);
    gpa.free(slots);
    info.selected_day = day;
}

fn containsId(ids: []const i32, id: i32) bool {
    for (ids) |entry| {
        if (entry == id) return true;
    }
    return false;
}

fn appendBand(
    candidates: []const TaskCandidate,
    ctx: *const Context,
    update_type: i32,
    slots: []i32,
    written: *usize,
    limit: usize,
) void {
    for (candidates) |candidate| {
        if (written.* >= limit) return;
        if (candidate.update_type != update_type) continue;
        if (containsId(slots[0..written.*], candidate.id)) continue;
        const cfg = ctx.assets.tables.liveness_task.getDataById(candidate.id) orelse continue;
        // Mandatory band still respects its own unlock condition; other bands
        // are filtered by refreshTaskStates once the player selects them.
        if (update_type == 0 and !unlockSatisfied(ctx, cfg.UnlockCondition)) continue;
        slots[written.*] = candidate.id;
        written.* += 1;
    }
}

/// Exploration band (UpdateType 2) is skipped once every tracked area has
/// reached the 80% threshold the doc names.
fn explorationSaturated(ctx: *const Context) bool {
    const map_comp = ctx.map_comp orelse return false;
    const progress = map_comp.info.area_progress;
    if (progress.len == 0) return false;
    var any_low = false;
    for (progress) |area| {
        if (area.percent < 80) {
            any_low = true;
            break;
        }
    }
    return !any_low;
}

pub fn saveState(ctx: *const Context) !void {
    try ctx.liveness_comp.save(ctx.fs, ctx.alloc.arena);
}

fn waveplateSpentToday(ctx: *const Context) i32 {
    const reset_comp = ctx.reset_comp orelse return 0;
    const now = std.Io.Clock.real.now(ctx.io).toSeconds();
    const day = DailyResetScheduler.dayIndex(now);
    if (reset_comp.info.waveplate_spent_day != day) return 0;
    return @max(reset_comp.info.waveplate_spent_today, 0);
}

fn refreshTaskStates(ctx: *const Context) bool {
    var changed = false;
    const info = &ctx.liveness_comp.info;
    for (info.tasks) |*task| {
        if (task.finished) continue;
        const cfg = ctx.assets.tables.liveness_task.getDataById(task.id) orelse continue;
        if (!unlockSatisfied(ctx, cfg.UnlockCondition)) continue;

        if (liveness_tasks.specFor(task.id)) |spec| {
            const current = @min(@max(daily_progress.counterValue(info, spec.counter), 0), spec.target);
            if (current != task.current) {
                task.current = current;
                changed = true;
            }
            if (current >= spec.target) {
                task.finished = true;
                changed = true;
            }
            continue;
        }
        if (task.id == liveness_tasks.waveplate_task_id) {
            const spent = waveplateSpentToday(ctx);
            const current = @min(@max(spent, 0), task.target);
            if (current != task.current) {
                task.current = current;
                changed = true;
            }
            if (current >= task.target) {
                task.finished = true;
                changed = true;
            }
            continue;
        }
        task.finished = true;
        task.target = @max(task.target, 1);
        task.current = task.target;
        changed = true;
    }
    return changed;
}

/// Counter bumps happen on a separate disk copy through daily_progress.bump;
/// reloading before any live mutation prevents a stale live snapshot from
/// persisting over newer counters.
fn refreshFromDisk(ctx: *const Context) void {
    var scratch_state = std.heap.ArenaAllocator.init(ctx.alloc.gpa);
    defer scratch_state.deinit();
    const loaded = file_util.loadZon(
        LivenessInfo,
        ctx.alloc.gpa,
        scratch_state.allocator(),
        ctx.fs,
        "player/{d}/{s}",
        .{ ctx.liveness_comp.player_id, LivenessInfo.data_path },
    ) catch |err| {
        log.warn("failed to reload liveness info for player {d}: {t}", .{ ctx.liveness_comp.player_id, err });
        return;
    };
    if (loaded) |info| {
        ctx.liveness_comp.info.deinit(ctx.alloc.gpa);
        ctx.liveness_comp.info = info;
    }
}

pub fn ensureDaily(ctx: *const Context, now: i64) !bool {
    refreshFromDisk(ctx);
    const info = &ctx.liveness_comp.info;
    const day = DailyResetScheduler.dayIndex(now);
    var changed = false;

    if (info.last_reset_day != day) {
        try info.resetDaily(ctx.alloc.gpa);
        info.last_reset_day = day;
        changed = true;
    }
    if (info.selected_day != day or info.selected_task_ids.len == 0 or info.tasks.len == 0) {
        try selectTasks(ctx, day);
        changed = true;
    }
    if (refreshTaskStates(ctx)) changed = true;
    if (changed) try saveState(ctx);
    return changed;
}

pub fn findTask(info: *LivenessInfo, task_id: i32) ?*LivenessInfo.TaskState {
    for (info.tasks) |*task| {
        if (task.id == task_id) return task;
    }
    return null;
}

pub fn buildInfoPb(ctx: *const Context, now: i64) !pb.LivenessInfo {
    const info = ctx.liveness_comp.info;
    var tasks: std.ArrayList(pb.LivenessTask) = .empty;
    try tasks.ensureTotalCapacity(ctx.alloc.arena, info.tasks.len);
    for (info.tasks) |task| {
        const target: i32 = if (task.target > 0) task.target else 1;
        const current: i32 = if (task.finished) @max(task.current, target) else task.current;
        tasks.appendAssumeCapacity(.{
            .Id = task.id,
            .Current = current,
            .Target = target,
            .IsFinished = task.finished,
            .IsTaken = task.taken,
            .ConditionFinishState = task.finished,
        });
    }

    var rewarded: std.ArrayList(i32) = .empty;
    try rewarded.appendSlice(ctx.alloc.arena, info.rewarded);

    return .{
        .LivenessCount = info.liveness_count,
        .RewardedLiveness = rewarded,
        .Tasks = tasks,
        .DayEnd = DailyResetScheduler.nextDailyAt(now),
        .AreaId = 0,
    };
}

/// The liveness counter alone moved (a task paid its points). 4.0 has
/// `LivenessCountUpdateNotify` (17062) carrying exactly `LivenessCount`, so a
/// count-only change does not need to re-send the whole panel.
pub fn pushUpdate(ctx: *const Context, now: i64) void {
    _ = now;
    ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.LivenessCountUpdateNotify{
        .LivenessCount = ctx.liveness_comp.info.liveness_count,
    }) catch |err| {
        log.err("failed to push liveness count: {t}", .{err});
    };
}

pub fn pushCount(ctx: *const Context) void {
    ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.LivenessCountUpdateNotify{
        .LivenessCount = ctx.liveness_comp.info.liveness_count,
    }) catch |err| {
        log.err("failed to push liveness count: {t}", .{err});
    };
}

/// The whole panel after a daily reset: task list, taken flags, milestone
/// state and the new `DayEnd`. `LivenessRefreshNotify` (15025) carries a
/// complete `LivenessInfo`, which is what a reset invalidates. Callers that
/// lack the inventory/quest/echo components send `pushCount` directly instead.
pub fn pushFullData(ctx: *const Context, now: i64) void {
    const info = buildInfoPb(ctx, now) catch |err| {
        log.err("failed to build liveness panel for reset push: {t}", .{err});
        return;
    };
    ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.LivenessRefreshNotify{
        .LivenessInfo = info,
    }) catch |err| {
        log.err("failed to push liveness refresh: {t}", .{err});
    };
}

pub fn prepareTaskClaim(ctx: *const Context, ids: []const i32) !TaskClaimResult {
    if (ids.len == 0) return .{ .code = .ErrLivenessTaskRewardParam };

    const info = &ctx.liveness_comp.info;
    const liveness_item_id: i32 = if (ctx.assets.tables.common_params.LivenessItemId > 0)
        ctx.assets.tables.common_params.LivenessItemId
    else
        9;

    var result: TaskClaimResult = .{};
    for (ids, 0..) |id, index| {
        if (std.mem.indexOfScalar(i32, ids[0..index], id) != null) {
            return .{ .code = .ErrLivenessTaskRewarded };
        }
        const task = findTask(info, id) orelse return .{ .code = .ErrLivenessTaskNotFound };
        const cfg = ctx.assets.tables.liveness_task.getDataById(id) orelse {
            return .{ .code = .ErrLivenessTaskDataNotFound };
        };
        if (!task.finished) return .{ .code = .ErrLivenessTaskNotFinish };
        if (task.taken) return .{ .code = .ErrLivenessTaskRewarded };

        var iterator = cfg.TaskReward.map.iterator();
        while (iterator.next()) |entry| {
            const item_id = entry.key_ptr.*;
            const count = entry.value_ptr.*;
            if (item_id <= 0 or count <= 0) continue;
            if (item_id == liveness_item_id) {
                result.points += count;
            } else {
                try result.grants.append(ctx.alloc.arena, .{ .item_id = item_id, .count = count });
            }
        }
        try result.task_ids.append(ctx.alloc.arena, id);
    }
    return result;
}

pub fn applyTaskClaim(ctx: *const Context, task_ids: []const i32, points: i32) !void {
    const info = &ctx.liveness_comp.info;
    for (task_ids) |id| {
        const task = findTask(info, id) orelse continue;
        task.taken = true;
    }
    info.liveness_count = info.liveness_count +| points;
    try saveState(ctx);
}

pub fn claimMilestones(ctx: *const Context, ids: []const i32) !pb.LivenessTakeResponse {
    refreshFromDisk(ctx);
    const info = &ctx.liveness_comp.info;
    if (ids.len == 0) return .{ .Ids = .empty, .ErrorCode = .ErrLivenessRewardParam };

    var drop_ids: std.ArrayList(i32) = .empty;
    for (ids, 0..) |id, index| {
        const cfg = ctx.assets.tables.liveness.getDataById(id) orelse {
            return .{ .Ids = .empty, .ErrorCode = .ErrLivenessRewardNotFound };
        };
        if (info.isRewarded(id) or std.mem.indexOfScalar(i32, ids[0..index], id) != null) {
            return .{ .Ids = .empty, .ErrorCode = .ErrLivenessTaskRewarded };
        }
        if (info.liveness_count < cfg.Goal) {
            return .{ .Ids = .empty, .ErrorCode = .ErrLivenessGoalNotReach };
        }
        try drop_ids.append(ctx.alloc.arena, cfg.DropId);
    }

    var items: std.ArrayList(Reward.Item) = .empty;
    for (drop_ids.items) |drop_id| {
        const before = items.items.len;
        try Reward.resolveReward(ctx.assets, drop_id, &items, ctx.alloc.arena);
        if (items.items.len == before) return .{ .Ids = .empty, .ErrorCode = .ErrLivenessRewardNotFound };
    }
    var claimed: std.ArrayList(i32) = .empty;
    try claimed.appendSlice(ctx.alloc.arena, ids);
    // Keep the live list unchanged until the reward and all claims commit.
    const rewarded = try ctx.alloc.gpa.alloc(i32, info.rewarded.len + ids.len);
    var committed = false;
    defer if (!committed) ctx.alloc.gpa.free(rewarded);
    @memcpy(rewarded[0..info.rewarded.len], info.rewarded);
    @memcpy(rewarded[info.rewarded.len..], ids);
    var next = info.*;
    next.rewarded = rewarded;
    const path = try std.fmt.allocPrint(ctx.alloc.arena, "player/{d}/{s}", .{ ctx.liveness_comp.player_id, LivenessInfo.data_path });
    Reward.grantItems(ctx.fs, ctx.conn, ctx.io, ctx.alloc, ctx.assets, ctx.inventory_comp, ctx.basic_comp, drop_ids.items[0], items.items, .{
        .path = path,
        .content = try @import("../../fs/file_util.zig").serializeZon(ctx.alloc.arena, next),
    }) catch |err| {
        log.warn("milestone batch not committed: {t}", .{err});
        return .{ .Ids = .empty, .ErrorCode = .InternalError };
    };
    committed = true;
    ctx.alloc.gpa.free(info.rewarded);
    info.rewarded = rewarded;
    return .{ .Ids = claimed, .ErrorCode = .Success };
}

pub fn claimTasks(ctx: *const Context, ids: []const i32) !pb.LivenessTaskClaimResponse {
    if (ids.len == 0) return .{ .ErrorCode = .ErrLivenessTaskRewardParam };
    refreshFromDisk(ctx);
    const result = try prepareTaskClaim(ctx, ids);
    if (result.code != .Success) return .{ .ErrorCode = result.code };

    const info = &ctx.liveness_comp.info;
    var next = info.*;
    const next_tasks = try ctx.alloc.arena.alloc(LivenessInfo.TaskState, info.tasks.len);
    @memcpy(next_tasks, info.tasks);
    for (result.task_ids.items) |task_id| {
        for (next_tasks) |*task| {
            if (task.id == task_id) {
                task.taken = true;
                break;
            }
        }
    }
    next.tasks = next_tasks;
    next.liveness_count = std.math.add(i32, info.liveness_count, result.points) catch std.math.maxInt(i32);

    var items: std.ArrayList(Reward.Item) = .empty;
    for (result.grants.items) |grant| {
        try items.append(ctx.alloc.arena, .{ .id = grant.item_id, .count = grant.count });
    }
    const save: FileSystem.Save = .{
        .path = try std.fmt.allocPrint(ctx.alloc.arena, "player/{d}/{s}", .{ ctx.liveness_comp.player_id, LivenessInfo.data_path }),
        .content = try file_util.serializeZon(ctx.alloc.arena, next),
    };
    if (items.items.len != 0) {
        try Reward.grantItems(
            ctx.fs,
            ctx.conn,
            ctx.io,
            ctx.alloc,
            ctx.assets,
            ctx.inventory_comp,
            ctx.basic_comp,
            items.items[0].id,
            items.items,
            save,
        );
    } else {
        try ctx.fs.writeRewards(&.{save});
    }

    for (result.task_ids.items) |task_id| {
        if (findTask(info, task_id)) |task| task.taken = true;
    }
    info.liveness_count = next.liveness_count;
    return .{ .ErrorCode = .Success, .TaskIds = result.task_ids };
}

pub fn pushDailyDataAfterReset(ctx: *const Context, now: i64) void {
    pushFullData(ctx, now);
    pushCount(ctx);
}
