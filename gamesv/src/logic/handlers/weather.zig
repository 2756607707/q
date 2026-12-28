const std = @import("std");
const common = @import("common");
const mem = @import("../../mem.zig");
const EventQueue = @import("../EventQueue.zig");
const Connection = @import("../../network/Connection.zig");
const Assets = @import("../../data/Assets.zig");
const PlayerBasicComponent = @import("../component/player/PlayerBasicComponent.zig");
const PlayerQuestComponent = @import("../component/player/PlayerQuestComponent.zig");
const PlayerSideQuestComponent = @import("../component/player/PlayerSideQuestComponent.zig");
const PlayerWeatherComponent = @import("../component/player/PlayerWeatherComponent.zig");
const weather = @import("../helpers/weather.zig");

const FileSystem = common.FileSystem;
const log = std.log.scoped(.weather);

pub fn pushData(
    _: EventQueue.Dequeue(.push_data),
    conn: *Connection,
    alloc: mem.Alloc,
    assets: *const Assets,
    basic_comp: *const PlayerBasicComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
    weather_comp: *PlayerWeatherComponent,
    fs: *FileSystem,
    io: std.Io,
) !void {
    const unlocked = weather.syncUnlocked(
        weather_comp,
        fs,
        alloc,
        assets,
        basic_comp,
        quest_comp,
        side_quest_comp,
    ) catch |err| blk: {
        log.err("failed to sync weather unlock state at login: {t}", .{err});
        const empty: std.ArrayList(i32) = .empty;
        break :blk empty;
    };

    weather.pushUnlockNotifies(conn, alloc, io, unlocked.items) catch |err| {
        log.err("failed to push weather unlock notify at login: {t}", .{err});
    };
    weather.pushCurrentWeatherIfSet(conn, alloc, io, weather_comp) catch |err| {
        log.err("failed to push weather change notify at login: {t}", .{err});
    };
}
