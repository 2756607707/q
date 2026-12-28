const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const mem = @import("../../mem.zig");
const Assets = @import("../../data/Assets.zig");
const Connection = @import("../../network/Connection.zig");
const file_util = @import("../../fs/file_util.zig");
const comp_util = @import("../component/comp_util.zig");
const InventoryInfo = @import("../../fs/InventoryInfo.zig");
const WeeklyFrameworkState = @import("../../fs/WeeklyFrameworkState.zig");
const PlayerBasicComponent = @import("../component/player/PlayerBasicComponent.zig");
const PlayerInventoryComponent = @import("../component/player/PlayerInventoryComponent.zig");
const Reward = @import("reward.zig");
const DailyResetScheduler = @import("../schedulers/DailyResetScheduler.zig");

const FileSystem = common.FileSystem;
const log = std.log.scoped(.weekly_framework);

const week_seconds: i64 = 7 * 24 * 60 * 60;

pub const Context = struct {
    alloc: mem.Alloc,
    fs: *FileSystem,
    assets: *const Assets,
    conn: *Connection,
    io: std.Io,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    player_id: i32,
    scratch: std.mem.Allocator,
};

pub const Window = struct {
    begin: i64,
    end: i64,
};

pub fn weekWindow(now: i64) Window {
    const end = DailyResetScheduler.nextWeeklyAt(now);
    return .{ .begin = end - week_seconds, .end = end };
}

pub fn loadState(
    scratch: std.mem.Allocator,
    fs: *FileSystem,
    player_id: i32,
) !WeeklyFrameworkState {
    const loaded = try file_util.loadZon(
        WeeklyFrameworkState,
        scratch,
        scratch,
        fs,
        "player/{d}/{s}",
        .{ player_id, WeeklyFrameworkState.data_path },
    );
    return loaded orelse .{};
}

pub fn saveState(
    fs: *FileSystem,
    player_id: i32,
    state: WeeklyFrameworkState,
    arena: std.mem.Allocator,
) !void {
    const path = try std.fmt.allocPrint(arena, "player/{d}/{s}", .{ player_id, WeeklyFrameworkState.data_path });
    try comp_util.saveStruct(fs, state, path, arena);
}

fn saveInventory(ctx: *const Context) !void {
    const path = try std.fmt.allocPrint(ctx.alloc.arena, "player/{d}/{s}", .{
        ctx.player_id,
        InventoryInfo.data_path,
    });
    try comp_util.saveStruct(ctx.fs, ctx.inventory_comp.info, path, ctx.alloc.arena);
}

pub fn scoreItemId(assets: *const Assets) i32 {
    const configured = assets.tables.common_params.WeeklyChallengeScoreId;
    return if (configured > 0) configured else 78;
}

pub fn currentScore(ctx: *const Context) i32 {
    const item_id = scoreItemId(ctx.assets);
    return ctx.inventory_comp.info.normalItemCount(item_id);
}

pub fn worldLevel(basic_comp: *const PlayerBasicComponent) i32 {
    const level = basic_comp.info.attributes.cur_world_level;
    return if (level > 0) level else 1;
}

fn weeklyConfigId(assets: *const Assets) i32 {
    var fallback: i32 = 0;
    for (assets.tables.activity.items) |cfg| {
        if (cfg.Type != 36) continue;
        if (fallback == 0) fallback = cfg.Id;
        if (!cfg.HideActivity) return cfg.Id;
    }
    return if (fallback != 0) fallback else 1;
}

pub fn buildInfoPb(ctx: *const Context, state: WeeklyFrameworkState, now: i64) !pb.WeeklyFrameworkInfo {
    const window = weekWindow(now);

    var claimed: std.ArrayList(i32) = .empty;
    try claimed.appendSlice(ctx.alloc.arena, state.claimed_ids);

    var play_datas: std.ArrayList(pb.WeeklyPlayData) = .empty;
    for (ctx.assets.tables.weekly_frame_help.items) |row| {
        if (row.Id <= 0) continue;
        const activity_type = std.enums.fromInt(pb.ActivityType, row.ActivityType) orelse continue;
        var entry: pb.WeeklyPlayData = .{
            .id = row.Id,
            .type = activity_type,
            .qWp = null,
        };
        switch (activity_type) {
            .RogueWeekly => {
                entry.qWp = .{ .RogueWeeklyPlayData = .{ .HasRecord = false } };
            },
            .FloroRanchActivity => {
                entry.qWp = .{ .FloroFarmPlayData = .{ .HasRecord = false } };
            },
            else => {},
        }
        try play_datas.append(ctx.alloc.arena, entry);
    }

    return .{
        .ConfigId = weeklyConfigId(ctx.assets),
        .BeginTime = window.begin,
        .EndTime = window.end,
        .ScoreTasks = claimed,
        .WeeklyPlayDatas = play_datas,
        .WorldLevel = worldLevel(ctx.basic_comp),
    };
}

fn pushScoreCleared(ctx: *const Context, score_item: i32) void {
    var list: std.ArrayList(pb.NormalItem) = .empty;
    list.append(ctx.alloc.arena, .{ .Id = score_item, .Count = 0, .ExpireTime = 0 }) catch return;
    ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.NormalItemUpdateNotify{
        .NormalItemList = list,
        .NoTips = true,
    }) catch |err| {
        log.err("failed to push weekly score reset notify: {t}", .{err});
    };
}

pub fn rolloverIfNeeded(
    ctx: *const Context,
    state: *WeeklyFrameworkState,
    now: i64,
) !bool {
    const week = DailyResetScheduler.weekIndex(now);
    if (state.week_index == week) return false;

    state.week_index = week;
    state.claimed_ids = &.{};
    try saveState(ctx.fs, ctx.player_id, state.*, ctx.alloc.arena);

    const score_item = scoreItemId(ctx.assets);
    if (score_item > 0 and ctx.inventory_comp.info.normalItemCount(score_item) > 0) {
        _ = try ctx.inventory_comp.info.removeNormalItem(ctx.alloc.gpa, score_item);
        try saveInventory(ctx);
        pushScoreCleared(ctx, score_item);
    }
    return true;
}

pub fn resolveDropPackage(
    assets: *const Assets,
    exchange_id: i32,
    world_level_value: i32,
) ?i32 {
    if (exchange_id <= 0) return null;
    const exchange = assets.tables.exchange_reward.getDataById(exchange_id) orelse return null;
    var best_key: i32 = -1;
    var best_value: i32 = 0;
    var iterator = exchange.RewardId.map.iterator();
    while (iterator.next()) |entry| {
        const key = entry.key_ptr.*;
        const value = entry.value_ptr.*;
        if (key <= 0 or key > world_level_value or value <= 0) continue;
        if (key > best_key) {
            best_key = key;
            best_value = value;
        }
    }
    if (best_key < 0 or best_value <= 0) return null;
    return best_value;
}

pub fn claimScoreRewards(
    ctx: *const Context,
    state: *WeeklyFrameworkState,
    ids: []const i32,
    now: i64,
) !pb.ErrorCode {
    _ = now;
    if (ids.len == 0) return .WeeklyFrameScoreAwardZero;

    const score = currentScore(ctx);
    const wl = worldLevel(ctx.basic_comp);
    var grants: std.ArrayList(i32) = .empty;
    for (ids, 0..) |id, index| {
        if (std.mem.indexOfScalar(i32, ids[0..index], id) != null) {
            return .WeeklyFrameScoreAwardRepeat;
        }
        const row = ctx.assets.tables.weekly_frame_award.getDataById(id) orelse {
            return .WeeklyFrameScoreAwardNoConf;
        };
        if (std.mem.indexOfScalar(i32, state.claimed_ids, id) != null) {
            return .WeeklyFrameScoreAwardTaken;
        }
        if (score < row.Score) return .WeeklyFrameScoreAwardNotFinish;
        const drop_package_id = resolveDropPackage(ctx.assets, row.DropId, wl) orelse {
            return .WeeklyFrameScoreAwardNoConf;
        };
        try grants.append(ctx.alloc.arena, drop_package_id);
    }

    const next = try ctx.scratch.alloc(i32, state.claimed_ids.len + ids.len);
    @memcpy(next[0..state.claimed_ids.len], state.claimed_ids);
    @memcpy(next[state.claimed_ids.len..], ids);
    state.claimed_ids = next;
    try saveState(ctx.fs, ctx.player_id, state.*, ctx.alloc.arena);

    for (grants.items) |drop_package_id| {
        Reward.grantReward(
            ctx.fs,
            ctx.conn,
            ctx.io,
            ctx.alloc,
            ctx.assets,
            ctx.inventory_comp,
            ctx.basic_comp,
            drop_package_id,
        ) catch |err| {
            log.err("failed to grant weekly reward package {d} for player {d}: {t}", .{
                drop_package_id,
                ctx.player_id,
                err,
            });
        };
    }
    return .Success;
}

pub fn pushInfoNotify(ctx: *const Context, state: WeeklyFrameworkState, now: i64) void {
    const info = buildInfoPb(ctx, state, now) catch |err| {
        log.err("failed to build weekly framework info for player {d}: {t}", .{
            ctx.player_id,
            err,
        });
        return;
    };
    ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.WeeklyFrameworkInfoNotify{
        .FrameworkInfo = info,
    }) catch |err| {
        log.err("failed to push weekly framework notify: {t}", .{err});
    };
}

pub fn addScore(ctx: *const Context, count: i32) void {
    if (count <= 0) return;
    const item_id = scoreItemId(ctx.assets);
    if (item_id <= 0) return;
    Reward.grantItem(
        ctx.fs,
        ctx.conn,
        ctx.io,
        ctx.alloc,
        ctx.assets,
        ctx.inventory_comp,
        ctx.basic_comp,
        item_id,
        count,
    ) catch |err| {
        log.err("failed to add weekly challenge score {d} for player {d}: {t}", .{
            count,
            ctx.player_id,
            err,
        });
    };
}
