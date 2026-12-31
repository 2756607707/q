const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const mem = @import("../../mem.zig");
const Assets = @import("../../data/Assets.zig");
const Connection = @import("../../network/Connection.zig");
const file_util = @import("../../fs/file_util.zig");
const comp_util = @import("../component/comp_util.zig");
const teleport_unlock_achievement = @import("achievement.zig");
const daily_progress = @import("daily_progress.zig");
const TeleportState = @import("../../fs/TeleportState.zig");
const AchievementInfo = @import("../../fs/AchievementInfo.zig");
const reward = @import("reward.zig");
const PlayerBasicComponent = @import("../component/player/PlayerBasicComponent.zig");
const PlayerInventoryComponent = @import("../component/player/PlayerInventoryComponent.zig");

const FileSystem = common.FileSystem;
const log = std.log.scoped(.teleport);

pub fn loadState(
    gpa: std.mem.Allocator,
    arena: std.mem.Allocator,
    fs: *FileSystem,
    player_id: i32,
) !TeleportState {
    const loaded = try file_util.loadZon(
        TeleportState,
        gpa,
        arena,
        fs,
        "player/{d}/{s}",
        .{ player_id, TeleportState.data_path },
    );
    return loaded orelse .{};
}

pub fn saveState(
    fs: *FileSystem,
    player_id: i32,
    state: TeleportState,
    arena: std.mem.Allocator,
) !void {
    const path = try std.fmt.allocPrint(arena, "player/{d}/{s}", .{ player_id, TeleportState.data_path });
    try comp_util.saveStruct(fs, state, path, arena);
}

pub fn findTeleporterByConfig(
    assets: *const Assets,
    config_id: i64,
    map_id: i32,
) ?Assets.DataTables.Teleporter {
    var fallback: ?Assets.DataTables.Teleporter = null;
    for (assets.tables.teleporter.items) |tp| {
        if (tp.TeleportEntityConfigId != config_id) continue;
        if (tp.MapId == map_id) return tp;
        if (fallback == null) fallback = tp;
    }
    return fallback;
}

pub fn unlock(
    fs: *FileSystem,
    conn: *Connection,
    io: std.Io,
    alloc: mem.Alloc,
    assets: *const Assets,
    player_id: i32,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: ?*PlayerInventoryComponent,
    teleport_id: i32,
) !bool {
    if (teleport_id <= 0) return false;
    if (assets.tables.teleporter.getDataById(teleport_id) == null) return false;

    var state = loadState(alloc.gpa, alloc.arena, fs, player_id) catch |err| blk: {
        log.warn("failed to load teleport state for {d}: {t}", .{ player_id, err });
        break :blk TeleportState{};
    };
    defer state.deinit(alloc.gpa);

    if (state.has(teleport_id)) return false;
    if (!try state.unlock(alloc.gpa, teleport_id)) return false;

    if (inventory_comp) |inv| {
        const teleport_save: FileSystem.Save = .{
            .path = try std.fmt.allocPrint(alloc.arena, "player/{d}/{s}", .{ player_id, TeleportState.data_path }),
            .content = try file_util.serializeZon(alloc.arena, state),
        };
        const items = [_]reward.Item{.{ .id = 3, .count = 5 }};
        reward.grantItems(fs, conn, io, alloc, assets, inv, basic_comp, 0, &items, teleport_save) catch |err| {
            log.err("failed to commit teleport activation {d} with reward: {t}", .{ teleport_id, err });
            return err;
        };
    } else {
        saveState(fs, player_id, state, alloc.arena) catch |err| {
            log.err("failed to save teleport state for {d}: {t}", .{ player_id, err });
            return err;
        };
    }

    var ids: std.ArrayList(i32) = .empty;
    try ids.append(alloc.arena, teleport_id);
    try conn.push(alloc.gpa, io, pb.TeleportUpdateNotify{ .Ids = ids });
    daily_progress.bump(.{
        .gpa = alloc.gpa,
        .arena = alloc.arena,
        .fs = fs,
        .player_id = player_id,
    }, .beacon, 1);

    if (inventory_comp) |inv| {
        var scratch_state = std.heap.ArenaAllocator.init(alloc.gpa);
        defer scratch_state.deinit();
        const scratch = scratch_state.allocator();
        var ach_info = teleport_unlock_achievement.loadInfo(scratch, fs, player_id) catch |err| blk: {
            log.warn("failed to load achievement info for teleport {d}: {t}", .{ teleport_id, err });
            break :blk AchievementInfo{};
        };
        const ach_ctx: teleport_unlock_achievement.Context = .{
            .alloc = alloc,
            .fs = fs,
            .assets = assets,
            .conn = conn,
            .io = io,
            .inventory_comp = inv,
            .basic_comp = basic_comp,
            .player_id = player_id,
            .scratch = scratch,
        };
        teleport_unlock_achievement.reportBeaconUnlock(
            &ach_ctx,
            &ach_info,
            state.unlocked,
            teleport_unlock_achievement.nowSeconds(io),
        ) catch |err| {
            log.err("failed to report beacon achievement progress {d}: {t}", .{ teleport_id, err });
        };
    } else {
        log.warn("teleport {d} unlocked without inventory component; reward skipped", .{teleport_id});
    }

    log.info("teleport {d} activated for player {d}", .{ teleport_id, player_id });
    return true;
}
