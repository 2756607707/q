const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const mem = @import("../../mem.zig");
const Assets = @import("../../data/Assets.zig");
const Connection = @import("../../network/Connection.zig");
const file_util = @import("../../fs/file_util.zig");
const comp_util = @import("../component/comp_util.zig");
const conds = @import("achievement_conditions.zig");
const AchievementInfo = @import("../../fs/AchievementInfo.zig");
const Reward = @import("reward.zig");
const PlayerInventoryComponent = @import("../component/player/PlayerInventoryComponent.zig");
const PlayerBasicComponent = @import("../component/player/PlayerBasicComponent.zig");

const FileSystem = common.FileSystem;
const log = std.log.scoped(.achievement);

pub const Context = struct {
    alloc: mem.Alloc,
    fs: *FileSystem,
    assets: *const Assets,
    conn: *Connection,
    io: std.Io,
    inventory_comp: *PlayerInventoryComponent,
    basic_comp: *PlayerBasicComponent,
    player_id: i32,
    scratch: std.mem.Allocator,
};

pub const ClaimOutcome = struct {
    code: pb.ErrorCode = .Success,
    reward_items: std.ArrayList(pb.MapEntry(i32, i32)) = .empty,
};

pub const Stats = struct {
    star: i32 = 0,
    finished: i32 = 0,
};

pub const GroupView = struct {
    finish_time: u32 = 0,
    received: bool = false,
    complete: bool = false,
};

pub fn loadInfo(scratch: std.mem.Allocator, fs: *FileSystem, player_id: i32) !AchievementInfo {
    const loaded = try file_util.loadZon(
        AchievementInfo,
        scratch,
        scratch,
        fs,
        "player/{d}/{s}",
        .{ player_id, AchievementInfo.data_path },
    );
    return loaded orelse .{};
}

pub fn saveInfo(fs: *FileSystem, player_id: i32, info: AchievementInfo, arena: std.mem.Allocator) !void {
    const path = try std.fmt.allocPrint(arena, "player/{d}/{s}", .{ player_id, AchievementInfo.data_path });
    try comp_util.saveStruct(fs, info, path, arena);
}

pub fn nowSeconds(io: std.Io) i64 {
    const realtime_clock: std.Io.Clock = .real;
    const now = realtime_clock.now(io).toSeconds();
    if (now > 0) last_known_now_s = now;
    return now;
}

// Silent achievement paths (item/quest/activity grants) have no Io in scope.
// nowSeconds() refreshes this on every io-carrying call, so the silent paths
// stamp a real completion time instead of 1970.
var last_known_now_s: i64 = 1;

/// Seeds last_known_now_s at process start. Without this, a player whose first
/// achievement completes through a silent path before anything calls
/// nowSeconds(io) would be stamped finish_time = 1 (1970).
pub fn seedClock(io: std.Io) void {
    _ = nowSeconds(io);
}

pub fn findAchievement(info: *AchievementInfo, id: i32) ?*AchievementInfo.AchievementState {
    for (info.achievements) |*state| {
        if (state.id == id) return state;
    }
    return null;
}

pub fn findGroup(info: *AchievementInfo, id: i32) ?*AchievementInfo.GroupState {
    for (info.groups) |*state| {
        if (state.id == id) return state;
    }
    return null;
}

pub fn ensureAchievement(
    scratch: std.mem.Allocator,
    info: *AchievementInfo,
    id: i32,
) !*AchievementInfo.AchievementState {
    if (findAchievement(info, id)) |state| return state;

    const next = try scratch.alloc(AchievementInfo.AchievementState, info.achievements.len + 1);
    @memcpy(next[0..info.achievements.len], info.achievements);
    next[info.achievements.len] = .{ .id = id };
    info.achievements = next;
    return &info.achievements[next.len - 1];
}

pub fn ensureGroup(
    scratch: std.mem.Allocator,
    info: *AchievementInfo,
    id: i32,
) !*AchievementInfo.GroupState {
    if (findGroup(info, id)) |state| return state;

    const next = try scratch.alloc(AchievementInfo.GroupState, info.groups.len + 1);
    @memcpy(next[0..info.groups.len], info.groups);
    next[info.groups.len] = .{ .id = id };
    info.groups = next;
    return &info.groups[next.len - 1];
}

fn clampTimestamp(now: i64) u32 {
    if (now <= 0) return 1;
    return std.math.cast(u32, now) orelse std.math.maxInt(u32);
}

fn nonzeroTimestamp(now: i64) u32 {
    const ts = clampTimestamp(now);
    return if (ts == 0) 1 else ts;
}

pub fn isFinished(state: AchievementInfo.AchievementState) bool {
    return state.finish_time != 0 or state.received;
}

pub fn dropIdForAchievement(assets: *const Assets, cfg: Assets.DataTables.Achievement) i32 {
    if (cfg.OverrideDropId > 0) return cfg.OverrideDropId;
    if (cfg.Level <= 0) return 0;
    const row = assets.tables.achievement_star_level.getDataById(cfg.Level) orelse return 0;
    return row.DropId;
}

pub fn computeStats(assets: *const Assets, info: *AchievementInfo) Stats {
    var stats: Stats = .{};
    for (assets.tables.achievement.items) |cfg| {
        const state = findAchievement(info, cfg.Id) orelse continue;
        if (!isFinished(state.*)) continue;
        stats.finished += 1;
        stats.star += @max(cfg.Level, 0);
    }
    return stats;
}

pub fn groupComplete(assets: *const Assets, info: *AchievementInfo, group_id: i32) bool {
    var has_any = false;
    for (assets.tables.achievement.items) |cfg| {
        if (cfg.GroupId != group_id) continue;
        has_any = true;
        const state = findAchievement(info, cfg.Id) orelse return false;
        if (!isFinished(state.*)) return false;
    }
    return has_any;
}

pub fn effectiveGroupView(assets: *const Assets, info: *AchievementInfo, group_id: i32) GroupView {
    var finish_time: u32 = 0;
    var received = false;
    if (findGroup(info, group_id)) |g| {
        finish_time = g.finish_time;
        received = g.received;
    }
    const complete = groupComplete(assets, info, group_id);
    if (finish_time == 0 and complete) {
        var max_time: u32 = 0;
        for (assets.tables.achievement.items) |cfg| {
            if (cfg.GroupId != group_id) continue;
            if (findAchievement(info, cfg.Id)) |state| {
                max_time = @max(max_time, state.finish_time);
            }
        }
        finish_time = if (max_time != 0) max_time else 1;
    }
    return .{
        .finish_time = finish_time,
        .received = received,
        .complete = complete,
    };
}

pub fn syncGroupCompletion(
    ctx: *const Context,
    info: *AchievementInfo,
    group_id: i32,
    now: i64,
) !?AchievementInfo.GroupState {
    if (group_id == 0) return null;
    if (!groupComplete(ctx.assets, info, group_id)) return null;
    const state = try ensureGroup(ctx.scratch, info, group_id);
    if (state.finish_time != 0) return null;
    state.finish_time = nonzeroTimestamp(now);
    return state.*;
}

pub fn progressPb(state: AchievementInfo.AchievementState) pb.AchievementProgressInfo {
    const total: i32 = if (state.total > 0) state.total else 1;
    const finished = isFinished(state);
    const cur: i32 = if (finished) total else state.cur;
    return .{
        .s5n = state.id,
        .rvs = state.finish_time,
        .ovs = state.received,
        .nvs = .{ .tvs = cur, .ivs = total },
    };
}

pub fn finishPb(state: AchievementInfo.GroupState) pb.AchievementFinishInfo {
    return .{
        .s5n = state.id,
        .rvs = state.finish_time,
        .ovs = state.received,
    };
}

pub fn pushProgress(
    conn: *Connection,
    alloc: mem.Alloc,
    io: std.Io,
    state: AchievementInfo.AchievementState,
) !void {
    try conn.push(alloc.gpa, io, pb.AchievementUpdateNotify{ .Info = progressPb(state) });
}

pub fn pushGroupFinish(
    conn: *Connection,
    alloc: mem.Alloc,
    io: std.Io,
    state: AchievementInfo.GroupState,
) !void {
    try conn.push(alloc.gpa, io, pb.AchievementFinishNotify{ .Info = finishPb(state) });
}

pub fn pushMulti(
    conn: *Connection,
    alloc: mem.Alloc,
    io: std.Io,
    states: []const AchievementInfo.AchievementState,
) !void {
    if (states.len == 0) return;
    var infos: std.ArrayList(pb.AchievementProgressInfo) = .empty;
    try infos.ensureTotalCapacity(alloc.arena, states.len);
    for (states) |state| infos.appendAssumeCapacity(progressPb(state));
    try conn.push(alloc.gpa, io, pb.AchievementMultiUpdateNotify{ .Infos = infos });
}

pub fn pushCount(
    conn: *Connection,
    alloc: mem.Alloc,
    io: std.Io,
    assets: *const Assets,
    info: *AchievementInfo,
) !void {
    const stats = computeStats(assets, info);
    try conn.push(alloc.gpa, io, pb.AchievementCountNotify{
        .FinishedCount = stats.star,
        .TotalCount = stats.finished,
    });
}

pub fn resolveRewardItems(
    alloc: mem.Alloc,
    assets: *const Assets,
    reward_id: i32,
) !std.ArrayList(pb.MapEntry(i32, i32)) {
    var items: std.ArrayList(pb.MapEntry(i32, i32)) = .empty;
    if (reward_id <= 0) return items;
    var resolved: std.ArrayList(Reward.Item) = .empty;
    try Reward.resolveReward(assets, reward_id, &resolved, alloc.arena);
    try items.ensureTotalCapacity(alloc.arena, resolved.items.len);
    for (resolved.items) |item| {
        items.appendAssumeCapacity(.{ .key = item.id, .value = item.count });
    }
    return items;
}

fn grantResolved(
    ctx: *const Context,
    reward_id: i32,
    items: []const pb.MapEntry(i32, i32),
) void {
    if (reward_id <= 0 or items.len == 0) return;
    Reward.grantReward(
        ctx.fs,
        ctx.conn,
        ctx.io,
        ctx.alloc,
        ctx.assets,
        ctx.inventory_comp,
        ctx.basic_comp,
        reward_id,
    ) catch |err| {
        log.err("failed to grant achievement reward {d} for player {d}: {t}", .{
            reward_id,
            ctx.player_id,
            err,
        });
    };
}

pub fn finishAchievement(
    ctx: *const Context,
    info: *AchievementInfo,
    achievement_id: i32,
    now: i64,
) !pb.ErrorCode {
    const cfg = ctx.assets.tables.achievement.getDataById(achievement_id) orelse {
        return .AchievementEntryNoConfig;
    };
    const state = try ensureAchievement(ctx.scratch, info, achievement_id);
    const was_finished = isFinished(state.*);
    const cond_target = conds.targetFor(achievement_id);
    state.total = @max(@as(i32, 1), @max(state.total, cond_target));
    state.cur = state.total;
    if (state.finish_time == 0) state.finish_time = nonzeroTimestamp(now);

    const group_state = try syncGroupCompletion(ctx, info, cfg.GroupId, now);
    try saveInfo(ctx.fs, ctx.player_id, info.*, ctx.alloc.arena);

    ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.AchievementUpdateNotify{
        .Info = progressPb(state.*),
    }) catch |err| {
        log.err("failed to push achievement progress notify: {t}", .{err});
    };
    if (!was_finished) {
        pushCount(ctx.conn, ctx.alloc, ctx.io, ctx.assets, info) catch |err| {
            log.err("failed to push achievement count notify: {t}", .{err});
        };
        // Ladder chains ("累计N次" 50/100/200) inherit the running total, so the
        // next tier starts at the predecessor's value instead of at zero.
        if (cfg.NextLink > 0) {
            seedNextLink(ctx, info, cfg.NextLink, state.total, now) catch |err| {
                log.err("failed to seed achievement next link {d}: {t}", .{ cfg.NextLink, err });
            };
        }
    }
    if (group_state) |group| {
        ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.AchievementFinishNotify{
            .Info = finishPb(group),
        }) catch |err| {
            log.err("failed to push achievement group finish notify: {t}", .{err});
        };
    }
    return .Success;
}

/// Carries a ladder's running total into its successor: the next tier starts
/// at the value already accumulated rather than at zero.
fn seedNextLink(
    ctx: *const Context,
    info: *AchievementInfo,
    next_id: i32,
    carried_total: i32,
    now: i64,
) !void {
    _ = now;
    if (ctx.assets.tables.achievement.getDataById(next_id) == null) return;
    const target = @max(conds.targetFor(next_id), 1);
    const state = try ensureAchievement(ctx.scratch, info, next_id);
    if (isFinished(state.*)) return;
    state.total = @max(state.total, target);
    if (state.cur < carried_total) state.cur = @min(state.total, carried_total);
    try saveInfo(ctx.fs, ctx.player_id, info.*, ctx.alloc.arena);
    pushProgress(ctx.conn, ctx.alloc, ctx.io, state.*) catch |err| {
        log.err("failed to push achievement next-link progress: {t}", .{err});
    };
}

fn advanceAchievement(
    ctx: *const Context,
    info: *AchievementInfo,
    achievement_id: i32,
    delta: i32,
    now: i64,
) !void {
    if (ctx.assets.tables.achievement.getDataById(achievement_id) == null) return;
    if (findAchievement(info, achievement_id)) |existing| {
        if (isFinished(existing.*)) return;
    }

    const target = @max(conds.targetFor(achievement_id), 1);
    const state = try ensureAchievement(ctx.scratch, info, achievement_id);
    state.total = @max(state.total, target);
    if (state.cur < 0) state.cur = 0;
    state.cur = @min(state.total, state.cur + @max(delta, 0));
    if (state.cur >= state.total) {
        _ = try finishAchievement(ctx, info, achievement_id, now);
        return;
    }

    try saveInfo(ctx.fs, ctx.player_id, info.*, ctx.alloc.arena);
    pushProgress(ctx.conn, ctx.alloc, ctx.io, state.*) catch |err| {
        log.err("failed to push achievement progress notify {d}: {t}", .{ achievement_id, err });
    };
}

fn collectUnique(scratch: std.mem.Allocator, ids: []const i32) !std.ArrayList(i32) {
    var out: std.ArrayList(i32) = .empty;
    for (ids) |id| {
        var seen = false;
        for (out.items) |existing| {
            if (existing == id) {
                seen = true;
                break;
            }
        }
        if (!seen) try out.append(scratch, id);
    }
    return out;
}

pub fn reportKill(
    ctx: *const Context,
    info: *AchievementInfo,
    config_id: i64,
    map_id: i32,
    now: i64,
) !void {
    const cid = std.math.cast(i32, config_id) orelse return;
    var raw: std.ArrayList(i32) = .empty;
    defer raw.deinit(ctx.scratch);
    const map_pairs = conds.killMapAchievements(map_id, cid);
    if (map_pairs.len > 0) {
        for (map_pairs) |pair| try raw.append(ctx.scratch, pair.achievement_id);
    } else {
        const pairs = conds.killAchievements(cid);
        if (pairs.len == 0) return;
        for (pairs) |pair| try raw.append(ctx.scratch, pair.achievement_id);
    }
    const ids = try collectUnique(ctx.scratch, raw.items);
    for (ids.items) |achievement_id| {
        try advanceAchievement(ctx, info, achievement_id, 1, now);
    }
}

/// Absolute-progress report: sets the achievement's counter to `value`
/// (e.g. data-bank level, owned role count). The target comes from the
/// generated `targets` table, which is parsed from the official Chinese
/// achievement descriptions.
pub fn reportAbsolute(
    ctx: *const Context,
    info: *AchievementInfo,
    achievement_id: i32,
    value: i32,
    now: i64,
) !void {
    if (ctx.assets.tables.achievement.getDataById(achievement_id) == null) return;
    if (findAchievement(info, achievement_id)) |existing| {
        if (isFinished(existing.*)) return;
    }
    const target = @max(conds.targetFor(achievement_id), 1);
    const state = try ensureAchievement(ctx.scratch, info, achievement_id);
    state.total = target;
    state.cur = @min(@max(value, 0), target);
    if (state.cur >= target) {
        _ = try finishAchievement(ctx, info, achievement_id, now);
        return;
    }
    try saveInfo(ctx.fs, ctx.player_id, info.*, ctx.alloc.arena);
    pushProgress(ctx.conn, ctx.alloc, ctx.io, state.*) catch |err| {
        log.err("failed to push achievement progress notify {d}: {t}", .{ achievement_id, err });
    };
}

/// Count-by-id report for families keyed by a config id (e.g. item ids
/// "获得50份鱼肉"). `pairs` are looked up by that id.
pub fn reportPairs(
    ctx: *const Context,
    info: *AchievementInfo,
    pairs: []const conds.KillPair,
    delta: i32,
    now: i64,
) !void {
    if (pairs.len == 0) return;
    for (pairs) |pair| {
        try advanceAchievement(ctx, info, pair.achievement_id, delta, now);
    }
}

/// Advances a set of achievements without pushing any notification. Used
/// from reward paths that have no connection at hand (the progress still
/// lands on disk and shows up on the next client query).
pub fn advanceSilent(
    gpa: std.mem.Allocator,
    fs: *FileSystem,
    assets: *const Assets,
    player_id: i32,
    achievement_ids: []const i32,
    delta: i32,
) void {
    if (achievement_ids.len == 0 or delta <= 0) return;
    var scratch_state = std.heap.ArenaAllocator.init(gpa);
    defer scratch_state.deinit();
    const scratch = scratch_state.allocator();
    var info = loadInfo(scratch, fs, player_id) catch return;

    var changed = false;
    for (achievement_ids) |id| {
        if (assets.tables.achievement.getDataById(id) == null) continue;
        if (findAchievement(&info, id)) |existing| {
            if (isFinished(existing.*)) continue;
        }
        const target = @max(conds.targetFor(id), 1);
        const state = ensureAchievement(scratch, &info, id) catch continue;
        state.total = target;
        if (state.cur < 0) state.cur = 0;
        state.cur = @min(target, state.cur + delta);
        if (state.cur >= target) state.finish_time = nonzeroTimestamp(nowSecondsSafe());
        changed = true;
    }
    if (!changed) return;
    saveInfo(fs, player_id, info, scratch) catch |err| {
        log.err("failed to save silent achievement progress for player {d}: {t}", .{ player_id, err });
    };
}

/// Sets absolute progress (e.g. owned role count) without notifications.
pub fn setAbsoluteSilent(
    gpa: std.mem.Allocator,
    fs: *FileSystem,
    assets: *const Assets,
    player_id: i32,
    achievement_ids: []const i32,
    value: i32,
) void {
    if (achievement_ids.len == 0 or value < 0) return;
    var scratch_state = std.heap.ArenaAllocator.init(gpa);
    defer scratch_state.deinit();
    const scratch = scratch_state.allocator();
    var info = loadInfo(scratch, fs, player_id) catch return;

    var changed = false;
    for (achievement_ids) |id| {
        if (assets.tables.achievement.getDataById(id) == null) continue;
        if (findAchievement(&info, id)) |existing| {
            if (isFinished(existing.*)) continue;
        }
        const target = @max(conds.targetFor(id), 1);
        const state = ensureAchievement(scratch, &info, id) catch continue;
        state.total = target;
        state.cur = @min(@max(value, 0), target);
        if (state.cur >= target) state.finish_time = nonzeroTimestamp(nowSecondsSafe());
        changed = true;
    }
    if (!changed) return;
    saveInfo(fs, player_id, info, scratch) catch |err| {
        log.err("failed to save silent achievement progress for player {d}: {t}", .{ player_id, err });
    };
}

fn nowSecondsSafe() i64 {
    return last_known_now_s;
}

pub fn reportQuestComplete(
    ctx: *const Context,
    info: *AchievementInfo,
    quest_id: i32,
    now: i64,
) !void {
    const pairs = conds.questAchievements(quest_id);
    if (pairs.len == 0) return;

    var raw: std.ArrayList(i32) = .empty;
    defer raw.deinit(ctx.scratch);
    for (pairs) |pair| try raw.append(ctx.scratch, pair.achievement_id);
    const ids = try collectUnique(ctx.scratch, raw.items);
    for (ids.items) |achievement_id| {
        try advanceAchievement(ctx, info, achievement_id, 1, now);
    }
}

pub fn reportBeaconUnlock(
    ctx: *const Context,
    info: *AchievementInfo,
    unlocked: []const i32,
    now: i64,
) !void {
    for (conds.conditions) |cond| {
        if (cond.kind != .beacons) continue;
        const map_id = cond.param;
        var required: i32 = 0;
        var unlocked_count: i32 = 0;
        for (ctx.assets.tables.teleporter.items) |tp| {
            if (tp.MapId != map_id) continue;
            if (tp.Type != 1 and tp.Type != 2) continue;
            required += 1;
            for (unlocked) |id| {
                if (id == tp.Id) {
                    unlocked_count += 1;
                    break;
                }
            }
        }
        if (required <= 0) continue;
        if (ctx.assets.tables.achievement.getDataById(cond.id) == null) continue;
        if (findAchievement(info, cond.id)) |existing| {
            if (isFinished(existing.*)) continue;
        }

        const state = try ensureAchievement(ctx.scratch, info, cond.id);
        state.total = required;
        state.cur = @min(unlocked_count, required);
        if (state.cur >= required) {
            _ = try finishAchievement(ctx, info, cond.id, now);
            continue;
        }
        try saveInfo(ctx.fs, ctx.player_id, info.*, ctx.alloc.arena);
        pushProgress(ctx.conn, ctx.alloc, ctx.io, state.*) catch |err| {
            log.err("failed to push beacon achievement progress {d}: {t}", .{ cond.id, err });
        };
    }
}

pub fn validateAchievementClaim(
    assets: *const Assets,
    info: *AchievementInfo,
    achievement_id: i32,
) pb.ErrorCode {
    if (assets.tables.achievement.getDataById(achievement_id) == null) {
        return .AchievementEntryNoConfig;
    }
    const state = findAchievement(info, achievement_id) orelse return .AchievementEntryNotExist;
    if (!isFinished(state.*)) return .AchievementEntryNotFinish;
    if (state.received) return .AchievementEntryIsReceive;
    return .Success;
}

pub fn claimAchievement(
    ctx: *const Context,
    info: *AchievementInfo,
    achievement_id: i32,
) !ClaimOutcome {
    const code = validateAchievementClaim(ctx.assets, info, achievement_id);
    if (code != .Success) return .{ .code = code };

    const cfg = ctx.assets.tables.achievement.getDataById(achievement_id).?;
    const state = findAchievement(info, achievement_id).?;
    const drop_id = dropIdForAchievement(ctx.assets, cfg);
    const items = try resolveRewardItems(ctx.alloc, ctx.assets, drop_id);

    state.received = true;
    try saveInfo(ctx.fs, ctx.player_id, info.*, ctx.alloc.arena);
    grantResolved(ctx, drop_id, items.items);

    pushProgress(ctx.conn, ctx.alloc, ctx.io, state.*) catch |err| {
        log.err("failed to push achievement progress notify: {t}", .{err});
    };
    return .{ .code = .Success, .reward_items = items };
}

pub fn validateGroupClaim(
    assets: *const Assets,
    info: *AchievementInfo,
    group_id: i32,
) pb.ErrorCode {
    if (assets.tables.achievement_group.getDataById(group_id) == null) {
        return .AchievementGroupEntryNoConfig;
    }
    const view = effectiveGroupView(assets, info, group_id);
    if (view.finish_time == 0) return .AchievementGroupEntryNotFinish;
    if (view.received) return .AchievementGroupEntryIsReceive;
    return .Success;
}

pub fn claimGroup(
    ctx: *const Context,
    info: *AchievementInfo,
    group_id: i32,
    now: i64,
) !ClaimOutcome {
    const code = validateGroupClaim(ctx.assets, info, group_id);
    if (code != .Success) return .{ .code = code };

    const cfg = ctx.assets.tables.achievement_group.getDataById(group_id).?;
    const view = effectiveGroupView(ctx.assets, info, group_id);
    const state = try ensureGroup(ctx.scratch, info, group_id);
    if (state.finish_time == 0) state.finish_time = if (view.finish_time != 0) view.finish_time else nonzeroTimestamp(now);
    state.received = true;

    const drop_id = cfg.DropId;
    const items = try resolveRewardItems(ctx.alloc, ctx.assets, drop_id);
    try saveInfo(ctx.fs, ctx.player_id, info.*, ctx.alloc.arena);
    grantResolved(ctx, drop_id, items.items);

    pushGroupFinish(ctx.conn, ctx.alloc, ctx.io, state.*) catch |err| {
        log.err("failed to push achievement group finish notify: {t}", .{err});
    };
    return .{ .code = .Success, .reward_items = items };
}

pub fn appendEntryPb(
    arena: std.mem.Allocator,
    entries: *std.ArrayList(pb.AchievementEntry),
    info: *AchievementInfo,
    cfg: Assets.DataTables.Achievement,
    include_hidden_finished: bool,
) !void {
    const state = findAchievement(info, cfg.Id);
    const finished = if (state) |s| isFinished(s.*) else false;
    if (cfg.Hidden and !(include_hidden_finished and finished)) return;

    const cond_target = @max(conds.targetFor(cfg.Id), 1);
    const total: i32 = if (state) |s| @max(@max(s.total, 1), cond_target) else cond_target;
    const cur: i32 = if (state) |s| (if (finished) total else @min(@max(s.cur, 0), total)) else 0;
    try entries.append(arena, .{
        .Id = cfg.Id,
        .FinishTime = if (state) |s| s.finish_time else 0,
        .IsReceive = if (state) |s| s.received else false,
        .Progress = .{ .CurProgress = cur, .TotalProgress = total },
    });
}

pub fn buildGroupInfos(
    alloc: mem.Alloc,
    assets: *const Assets,
    info: *AchievementInfo,
) !std.ArrayList(pb.AchievementGroupInfo) {
    var groups: std.ArrayList(pb.AchievementGroupInfo) = .empty;
    for (assets.tables.achievement_group.items) |group_cfg| {
        if (!group_cfg.Enable) continue;

        var entries: std.ArrayList(pb.AchievementEntry) = .empty;
        for (assets.tables.achievement.items) |cfg| {
            if (cfg.GroupId != group_cfg.Id) continue;
            try appendEntryPb(alloc.arena, &entries, info, cfg, true);
        }
        if (entries.items.len == 0) continue;

        const view = effectiveGroupView(assets, info, group_cfg.Id);
        try groups.append(alloc.arena, .{
            .AchievementGroupEntry = .{
                .Id = group_cfg.Id,
                .FinishTime = view.finish_time,
                .IsReceive = view.received,
            },
            .AchievementEntryList = entries,
        });
    }
    return groups;
}

pub fn buildFlatEntries(
    alloc: mem.Alloc,
    assets: *const Assets,
    info: *AchievementInfo,
) !std.ArrayList(pb.AchievementEntry) {
    var entries: std.ArrayList(pb.AchievementEntry) = .empty;
    for (assets.tables.achievement.items) |cfg| {
        if (cfg.Hidden) continue;
        try appendEntryPb(alloc.arena, &entries, info, cfg, false);
    }
    return entries;
}
