const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const mem = @import("../../mem.zig");
const Assets = @import("../../data/Assets.zig");
const RedNameState = @import("../../fs/RedNameState.zig");
const PlayerBasicComponent = @import("../component/player/PlayerBasicComponent.zig");
const PlayerInventoryComponent = @import("../component/player/PlayerInventoryComponent.zig");
const Connection = @import("../../network/Connection.zig");
const condition_eval = @import("condition_eval.zig");
const reward = @import("reward.zig");
const item_txn = @import("item_txn.zig");
const file_util = @import("../../fs/file_util.zig");
const log_capture = @import("../../log_capture.zig");

const FileSystem = common.FileSystem;
const log = std.log.scoped(.red_name);

pub const ClearResult = struct {
    response: pb.RedNameClearResponse = .{},
    next_state: ?RedNameState = null,
};

pub const ClaimResult = struct {
    code: pb.ErrorCode = .Success,
    claimed: bool = false,
    item_map: std.ArrayList(pb.MapEntry(i32, i32)) = .empty,
};

fn activityById(assets: *const Assets, id: i32) ?*const Assets.DataTables.Activity {
    for (assets.tables.activity.items) |*cfg| {
        if (cfg.Id == id) return cfg;
    }
    return null;
}

fn redNameTypeInt() i32 {
    return @intFromEnum(pb.ActivityType.RedNameMonster);
}

pub fn findOpenActivity(
    assets: *const Assets,
    hint: i32,
    cond_ctx: condition_eval.Ctx,
) ?*const Assets.DataTables.Activity {
    const wanted_type = redNameTypeInt();
    if (hint > 0) {
        const cfg = activityById(assets, hint) orelse return null;
        if (cfg.Type != wanted_type) return null;
        if (assets.tables.red_name_monster_activity.getDataById(cfg.Id) == null) return null;
        if (!condition_eval.evaluateGroup(cond_ctx, cfg.PreConditionGroupId)) return null;
        return cfg;
    }
    for (assets.tables.red_name_monster_activity.items) |row| {
        const cfg = activityById(assets, row.ActivityId) orelse continue;
        if (cfg.Type != wanted_type) continue;
        if (!condition_eval.evaluateGroup(cond_ctx, cfg.PreConditionGroupId)) continue;
        return cfg;
    }
    return null;
}

fn findMonsterByPlayId(assets: *const Assets, play_id: i32) ?Assets.DataTables.RedNameMonster {
    for (assets.tables.red_name_monster.items) |row| {
        if (row.PlayId == play_id) return row;
    }
    return null;
}

fn findBossByPlayId(assets: *const Assets, play_id: i32) ?Assets.DataTables.RedNameBoss {
    for (assets.tables.red_name_boss.items) |row| {
        if (row.PlayId == play_id) return row;
    }
    return null;
}

pub fn clearedNormalCount(assets: *const Assets, state: RedNameState, activity_id: i32) i32 {
    var count: i32 = 0;
    for (assets.tables.red_name_monster.items, 0..) |row, index| {
        var duplicate = false;
        for (assets.tables.red_name_monster.items[0..index]) |prior| {
            if (prior.PlayId == row.PlayId) {
                duplicate = true;
                break;
            }
        }
        if (duplicate) continue;
        const entry = RedNameState.find(state, activity_id, row.PlayId, false) orelse continue;
        if (entry.cleared) count += 1;
    }
    return count;
}

fn withEntry(arena: std.mem.Allocator, state: RedNameState, entry: RedNameState.Entry) !RedNameState {
    var found = false;
    for (state.entries) |existing| {
        if (existing.activity_id == entry.activity_id and
            existing.play_id == entry.play_id and
            existing.is_boss == entry.is_boss)
        {
            found = true;
            break;
        }
    }
    const extra: usize = if (found) 0 else 1;
    const entries = try arena.alloc(RedNameState.Entry, state.entries.len + extra);
    if (state.entries.len != 0) @memcpy(entries[0..state.entries.len], state.entries);
    if (found) {
        for (entries) |*existing| {
            if (existing.activity_id == entry.activity_id and
                existing.play_id == entry.play_id and
                existing.is_boss == entry.is_boss)
            {
                existing.* = entry;
                break;
            }
        }
    } else {
        entries[state.entries.len] = entry;
    }
    var next = state;
    next.entries = entries;
    return next;
}

pub fn loadState(gpa: std.mem.Allocator, fs: *FileSystem, player_id: i32) !RedNameState {
    var scratch_state = std.heap.ArenaAllocator.init(gpa);
    defer scratch_state.deinit();
    const loaded = try file_util.loadZon(
        RedNameState,
        gpa,
        scratch_state.allocator(),
        fs,
        "player/{d}/{s}",
        .{ player_id, RedNameState.data_path },
    );
    return loaded orelse .{};
}

pub fn stateSave(alloc: mem.Alloc, player_id: i32, state: RedNameState) !FileSystem.Save {
    const path = try std.fmt.allocPrint(alloc.arena, "player/{d}/{s}", .{ player_id, RedNameState.data_path });
    return .{
        .path = path,
        .content = try file_util.serializeZon(alloc.arena, state),
    };
}

pub fn saveState(alloc: mem.Alloc, fs: *FileSystem, player_id: i32, state: RedNameState) !void {
    var saves = [_]FileSystem.Save{try stateSave(alloc, player_id, state)};
    try fs.writeRewards(saves[0..]);
}

pub fn buildInfoResponse(
    alloc: mem.Alloc,
    assets: *const Assets,
    state: RedNameState,
    activity_hint: i32,
    cond_ctx: condition_eval.Ctx,
) !pb.RedNameInfoResponse {
    var response: pb.RedNameInfoResponse = .{ .ActivityId = activity_hint };
    const cfg = findOpenActivity(assets, activity_hint, cond_ctx) orelse {
        response.ErrorCode = .ErrActivityNotOpenTip;
        return response;
    };
    response.ErrorCode = .Success;
    response.ActivityId = cfg.Id;
    if (assets.tables.red_name_monster_activity.getDataById(cfg.Id)) |row| {
        try response.TileRange.appendSlice(alloc.arena, row.TileRange);
    }
    const cleared_count = clearedNormalCount(assets, state, cfg.Id);
    for (assets.tables.red_name_monster.items) |row| {
        const entry = RedNameState.find(state, cfg.Id, row.PlayId, false);
        try response.Monsters.append(alloc.arena, .{
            .Id = row.Id,
            .PlayId = row.PlayId,
            .AreaId = row.AreaId,
            .MarkId = row.MarkId,
            .FirstDropId = row.FirstDropId,
            .RecommendWeight = row.RecommendWeight,
            .KillCount = if (entry) |e| e.kill_count else 0,
            .Cleared = if (entry) |e| e.cleared else false,
            .Claimed = if (entry) |e| e.claimed else false,
        });
    }
    for (assets.tables.red_name_boss.items) |row| {
        const entry = RedNameState.find(state, cfg.Id, row.PlayId, true);
        try response.Bosses.append(alloc.arena, .{
            .Id = row.Id,
            .PlayId = row.PlayId,
            .InstanceId = row.InstanceId,
            .NeedCount = row.NeedCount,
            .FirstDropId = row.FirstDropId,
            .ClearedCount = cleared_count,
            .Unlocked = cleared_count >= row.NeedCount,
            .Claimed = if (entry) |e| e.claimed else false,
        });
    }
    return response;
}

pub fn applyClear(
    alloc: mem.Alloc,
    assets: *const Assets,
    state: RedNameState,
    req: pb.RedNameClearRequest,
    cond_ctx: condition_eval.Ctx,
) !ClearResult {
    var result: ClearResult = .{
        .response = .{
            .ActivityId = req.ActivityId,
            .PlayId = req.PlayId,
            .IsBoss = req.IsBoss,
        },
    };
    const cfg = findOpenActivity(assets, req.ActivityId, cond_ctx) orelse {
        result.response.ErrorCode = .ErrActivityNotOpenTip;
        return result;
    };
    const activity_id = cfg.Id;
    result.response.ActivityId = activity_id;

    const existing = RedNameState.find(state, activity_id, req.PlayId, req.IsBoss);
    if (req.IsBoss) {
        const row = findBossByPlayId(assets, req.PlayId) orelse {
            result.response.ErrorCode = .RequestParamError;
            return result;
        };
        const cleared_count = clearedNormalCount(assets, state, activity_id);
        if (cleared_count < row.NeedCount) {
            result.response.ErrorCode = .RequestParamError;
            result.response.ClearedCount = cleared_count;
            result.response.Unlocked = false;
            return result;
        }
        var entry: RedNameState.Entry = existing orelse .{
            .activity_id = activity_id,
            .play_id = req.PlayId,
            .is_boss = true,
        };
        entry.cleared = true;
        if (existing == null or !existing.?.cleared) {
            result.next_state = try withEntry(alloc.arena, state, entry);
        }
        result.response.ErrorCode = .Success;
        result.response.ClearedCount = cleared_count;
        result.response.Unlocked = true;
        result.response.Claimed = entry.claimed;
        return result;
    }

    if (findMonsterByPlayId(assets, req.PlayId) == null) {
        result.response.ErrorCode = .RequestParamError;
        return result;
    }
    var entry: RedNameState.Entry = existing orelse .{
        .activity_id = activity_id,
        .play_id = req.PlayId,
        .is_boss = false,
    };
    entry.cleared = true;
    entry.kill_count = entry.kill_count +| 1;
    const next = try withEntry(alloc.arena, state, entry);
    result.next_state = next;
    const cleared_count = clearedNormalCount(assets, next, activity_id);
    result.response.ErrorCode = .Success;
    result.response.ClearedCount = cleared_count;
    result.response.Unlocked = false;
    result.response.Claimed = entry.claimed;
    return result;
}

pub fn claimReward(
    alloc: mem.Alloc,
    fs: *FileSystem,
    conn: *Connection,
    io: std.Io,
    assets: *const Assets,
    inventory_comp: *PlayerInventoryComponent,
    basic_comp: *PlayerBasicComponent,
    state: RedNameState,
    req: pb.RedNameClaimRequest,
    cond_ctx: condition_eval.Ctx,
) !ClaimResult {
    var result: ClaimResult = .{};
    const cfg = findOpenActivity(assets, req.ActivityId, cond_ctx) orelse {
        result.code = .ErrActivityNotOpenTip;
        return result;
    };
    const activity_id = cfg.Id;
    const existing = RedNameState.find(state, activity_id, req.PlayId, req.IsBoss);
    var drop_id: i32 = 0;
    if (req.IsBoss) {
        const row = findBossByPlayId(assets, req.PlayId) orelse {
            result.code = .RequestParamError;
            return result;
        };
        const cleared_count = clearedNormalCount(assets, state, activity_id);
        if (cleared_count < row.NeedCount) {
            result.code = .RequestParamError;
            return result;
        }
        const entry = existing orelse {
            result.code = .RequestParamError;
            return result;
        };
        if (!entry.cleared) {
            result.code = .RequestParamError;
            return result;
        }
        if (entry.claimed) {
            result.code = .RequestParamError;
            result.claimed = true;
            return result;
        }
        drop_id = row.FirstDropId;
    } else {
        const row = findMonsterByPlayId(assets, req.PlayId) orelse {
            result.code = .RequestParamError;
            return result;
        };
        const entry = existing orelse {
            result.code = .RequestParamError;
            return result;
        };
        if (!entry.cleared) {
            result.code = .RequestParamError;
            return result;
        }
        if (entry.claimed) {
            result.code = .RequestParamError;
            result.claimed = true;
            return result;
        }
        drop_id = row.FirstDropId;
    }
    if (drop_id <= 0) {
        result.code = .InternalError;
        return result;
    }
    var resolved: std.ArrayList(reward.Item) = .empty;
    try reward.resolveReward(assets, drop_id, &resolved, alloc.arena);
    var grants: std.ArrayList(item_txn.Item) = .empty;
    for (resolved.items) |item| {
        if (item.id <= 0 or item.count <= 0) continue;
        try grants.append(alloc.arena, .{ .id = item.id, .count = item.count });
    }
    if (grants.items.len == 0) {
        log_capture.err(.red_name, "red name reward {d} resolved to no items", .{drop_id});
        result.code = .InternalError;
        return result;
    }

    var next_entry = existing.?;
    next_entry.claimed = true;
    const next_state = try withEntry(alloc.arena, state, next_entry);
    const save = try stateSave(alloc, basic_comp.player_id, next_state);
    const extra_saves = [_]FileSystem.Save{save};
    const txn_result = item_txn.transact(
        alloc,
        fs,
        conn,
        io,
        assets,
        inventory_comp,
        basic_comp,
        &.{},
        grants.items,
        extra_saves[0..],
    ) catch |err| {
        log_capture.err(.red_name, "red name claim failed for play {d}: {t}", .{ req.PlayId, err });
        result.code = .InternalError;
        return result;
    };
    result.code = .Success;
    result.claimed = true;
    result.item_map = txn_result.item_map;
    return result;
}
