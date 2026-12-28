const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const mem = @import("../../mem.zig");
const Transaction = @import("../handlers.zig").Transaction;
const Assets = @import("../../data/Assets.zig");
const PlayerBasicComponent = @import("../../logic/component/player/PlayerBasicComponent.zig");
const PlayerInventoryComponent = @import("../../logic/component/player/PlayerInventoryComponent.zig");
const PlayerQuestComponent = @import("../../logic/component/player/PlayerQuestComponent.zig");
const PlayerSideQuestComponent = @import("../../logic/component/player/PlayerSideQuestComponent.zig");
const PlayerEchoComponent = @import("../../logic/component/player/PlayerEchoComponent.zig");
const PlayerResetComponent = @import("../../logic/component/player/PlayerResetComponent.zig");
const comp_util = @import("../../logic/component/comp_util.zig");
const player_level = @import("../../logic/helpers/player_level.zig");
const condition_eval = @import("../../logic/helpers/condition_eval.zig");
const function_unlock = @import("../../logic/helpers/function_unlock.zig");
const world_level_effects = @import("../../logic/helpers/world_level_effects.zig");
const Scene = @import("../../logic/Scene.zig");

const FileSystem = common.FileSystem;
const log = std.log.scoped(.world_level_handler);

fn nowSeconds(io: std.Io) i64 {
    const realtime_clock: std.Io.Clock = .real;
    return realtime_clock.now(io).toSeconds();
}

fn changeErrorCode(err: player_level.ChangeError) pb.ErrorCode {
    return switch (err) {
        error.WorldLevelHadDown => .ErrWorldLevelHadDown,
        error.WorldLevelNotDown => .ErrWorldLevelNotDown,
        error.WorldLevelMin => .ErrWorldLevelMin,
        error.WorldLevelCooldown => .ErrWorldLevelCd,
    };
}

fn buildCtx(
    assets: *const Assets,
    basic_comp: *const PlayerBasicComponent,
    inventory_comp: *const PlayerInventoryComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest: *const PlayerSideQuestComponent,
    echo_comp: *const PlayerEchoComponent,
) condition_eval.Ctx {
    return .{
        .assets = assets,
        .basic_comp = basic_comp,
        .inventory_comp = inventory_comp,
        .quest_comp = quest_comp,
        .side_quest_comp = side_quest,
        .echo_comp = echo_comp,
    };
}

fn persistAndNotify(
    conn: *@import("../../network/Connection.zig"),
    alloc: mem.Alloc,
    io: std.Io,
    assets: *const Assets,
    fs: *FileSystem,
    maybe_scene: *?Scene,
    basic_comp: *const PlayerBasicComponent,
    inventory_comp: *const PlayerInventoryComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest: *const PlayerSideQuestComponent,
    echo_comp: *const PlayerEchoComponent,
    reset_comp: *PlayerResetComponent,
) !void {
    const path = try std.fmt.allocPrint(alloc.arena, "player/{}/basic_info", .{basic_comp.player_id});
    comp_util.saveStruct(fs, basic_comp.info, path, alloc.arena) catch |err| {
        log.err("failed to save basic info after world level change: {t}", .{err});
    };
    try player_level.pushAttributes(conn, alloc, io, basic_comp.info.attributes, true);
    if (maybe_scene.*) |*scene| {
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
    const ctx = buildCtx(assets, basic_comp, inventory_comp, quest_comp, side_quest, echo_comp);
    _ = try function_unlock.pushUpdateIfChanged(conn, alloc, io, ctx, reset_comp);
}

pub fn onWorldLevelDowngradeRequest(
    txn: *Transaction(pb.WorldLevelDowngradeRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    maybe_scene: *?Scene,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    quest_comp: *PlayerQuestComponent,
    side_quest: *PlayerSideQuestComponent,
    echo_comp: *PlayerEchoComponent,
    reset_comp: *PlayerResetComponent,
) !void {
    const now = nowSeconds(io);
    const result = player_level.downWorldLevel(assets, basic_comp, now) catch |err| {
        const attrs = basic_comp.info.attributes;
        txn.respond(.{
            .CurrentWorldLevel = attrs.cur_world_level,
            .ErrorCode = changeErrorCode(err),
            .Timestamp = attrs.world_level_time_stamp,
            .OriginWorldLevel = attrs.origin_world_level,
        });
        return;
    };

    persistAndNotify(
        txn.conn,
        alloc,
        io,
        assets,
        fs,
        maybe_scene,
        basic_comp,
        inventory_comp,
        quest_comp,
        side_quest,
        echo_comp,
        reset_comp,
    ) catch |err| {
        log.err("failed to propagate world level downgrade: {t}", .{err});
    };

    txn.respond(.{
        .CurrentWorldLevel = result.cur,
        .ErrorCode = .Success,
        .Timestamp = result.timestamp,
        .OriginWorldLevel = result.origin,
    });
}

pub fn onWorldLevelRestoreRequest(
    txn: *Transaction(pb.WorldLevelRestoreRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    maybe_scene: *?Scene,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    quest_comp: *PlayerQuestComponent,
    side_quest: *PlayerSideQuestComponent,
    echo_comp: *PlayerEchoComponent,
    reset_comp: *PlayerResetComponent,
) !void {
    const now = nowSeconds(io);
    const result = player_level.regainWorldLevel(assets, basic_comp, now) catch |err| {
        const attrs = basic_comp.info.attributes;
        txn.respond(.{
            .Timestamp = attrs.world_level_time_stamp,
            .OriginWorldLevel = attrs.origin_world_level,
            .CurrentWorldLevel = attrs.cur_world_level,
            .ErrorCode = changeErrorCode(err),
        });
        return;
    };

    persistAndNotify(
        txn.conn,
        alloc,
        io,
        assets,
        fs,
        maybe_scene,
        basic_comp,
        inventory_comp,
        quest_comp,
        side_quest,
        echo_comp,
        reset_comp,
    ) catch |err| {
        log.err("failed to propagate world level restore: {t}", .{err});
    };

    txn.respond(.{
        .Timestamp = result.timestamp,
        .OriginWorldLevel = result.origin,
        .CurrentWorldLevel = result.cur,
        .ErrorCode = .Success,
    });
}
