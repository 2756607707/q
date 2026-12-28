const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const mem = @import("../../mem.zig");
const EventQueue = @import("../EventQueue.zig");
const Connection = @import("../../network/Connection.zig");
const Assets = @import("../../data/Assets.zig");
const PlayerBasicComponent = @import("../component/player/PlayerBasicComponent.zig");
const PlayerInventoryComponent = @import("../component/player/PlayerInventoryComponent.zig");
const PlayerQuestComponent = @import("../component/player/PlayerQuestComponent.zig");
const PlayerSideQuestComponent = @import("../component/player/PlayerSideQuestComponent.zig");
const PlayerEchoComponent = @import("../component/player/PlayerEchoComponent.zig");
const PlayerResetComponent = @import("../component/player/PlayerResetComponent.zig");
const comp_util = @import("../component/comp_util.zig");
const player_level = @import("../helpers/player_level.zig");
const condition_eval = @import("../helpers/condition_eval.zig");
const function_unlock = @import("../helpers/function_unlock.zig");
const world_level_effects = @import("../helpers/world_level_effects.zig");
const Scene = @import("../Scene.zig");

const FileSystem = common.FileSystem;
const log = std.log.scoped(.world_level);

const AttrSnapshot = struct {
    level: i32,
    exp: i32,
    origin: i32,
    cur: i32,
    timestamp: i32,
};

fn snapshot(basic_comp: *const PlayerBasicComponent) AttrSnapshot {
    const attrs = basic_comp.info.attributes;
    return .{
        .level = attrs.level,
        .exp = attrs.exp,
        .origin = attrs.origin_world_level,
        .cur = attrs.cur_world_level,
        .timestamp = attrs.world_level_time_stamp,
    };
}

fn clampTimestamp(unix_seconds: i64) i32 {
    if (unix_seconds <= 0) return 0;
    return std.math.cast(i32, unix_seconds) orelse std.math.maxInt(i32);
}

pub fn onQuestTick(
    event: EventQueue.Dequeue(.quest_tick),
    conn: *Connection,
    alloc: mem.Alloc,
    io: std.Io,
    assets: *const Assets,
    scene: *Scene,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *const PlayerInventoryComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest: *const PlayerSideQuestComponent,
    echo_comp: *const PlayerEchoComponent,
    reset_comp: *PlayerResetComponent,
    fs: *FileSystem,
) !void {
    _ = event;
    const realtime_clock: std.Io.Clock = .real;
    const now = realtime_clock.now(io).toSeconds();

    const old = snapshot(basic_comp);
    const ctx: condition_eval.Ctx = .{
        .assets = assets,
        .basic_comp = basic_comp,
        .inventory_comp = inventory_comp,
        .quest_comp = quest_comp,
        .side_quest_comp = side_quest,
        .echo_comp = echo_comp,
    };

    _ = player_level.applyExpSynced(assets, basic_comp, ctx, now);
    const attrs = &basic_comp.info.attributes;

    var world_changed = attrs.origin_world_level != old.origin or
        attrs.cur_world_level != old.cur;
    const observed = reset_comp.last_observed_origin_level != 0 and
        (reset_comp.last_observed_origin_level != attrs.origin_world_level or
            reset_comp.last_observed_cur_level != attrs.cur_world_level);
    if (observed) {
        // World level was advanced by an exp-granting path outside this
        // handler; stamp the change now so the 12h cooldown is anchored.
        if (attrs.world_level_time_stamp == old.timestamp) {
            attrs.world_level_time_stamp = clampTimestamp(now);
        }
        world_changed = true;
    }

    const changed = attrs.level != old.level or
        attrs.exp != old.exp or
        attrs.origin_world_level != old.origin or
        attrs.cur_world_level != old.cur or
        attrs.world_level_time_stamp != old.timestamp;

    if (changed) {
        const path = try std.fmt.allocPrint(alloc.arena, "player/{}/basic_info", .{basic_comp.player_id});
        comp_util.saveStruct(fs, basic_comp.info, path, alloc.arena) catch |err| {
            log.err("failed to save basic info after world level sync: {t}", .{err});
        };
        try player_level.pushAttributes(conn, alloc, io, basic_comp.info.attributes, world_changed);
    }
    reset_comp.last_observed_origin_level = attrs.origin_world_level;
    reset_comp.last_observed_cur_level = attrs.cur_world_level;

    if (world_changed) {
        _ = world_level_effects.refreshSceneEntities(
            scene,
            fs,
            assets,
            basic_comp,
            conn,
            alloc,
            io,
        ) catch |err| {
            log.err("failed to refresh scene entities after world level change: {t}", .{err});
        };
    }

    _ = function_unlock.pushUpdateIfChanged(conn, alloc, io, ctx, reset_comp) catch |err| {
        log.err("failed to refresh function unlock state: {t}", .{err});
        return err;
    };
}

