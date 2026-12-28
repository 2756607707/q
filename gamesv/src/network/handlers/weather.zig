const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const mem = @import("../../mem.zig");
const Transaction = @import("../handlers.zig").Transaction;
const Assets = @import("../../data/Assets.zig");
const PlayerBasicComponent = @import("../../logic/component/player/PlayerBasicComponent.zig");
const PlayerQuestComponent = @import("../../logic/component/player/PlayerQuestComponent.zig");
const PlayerSideQuestComponent = @import("../../logic/component/player/PlayerSideQuestComponent.zig");
const PlayerWeatherComponent = @import("../../logic/component/player/PlayerWeatherComponent.zig");
const weather = @import("../../logic/helpers/weather.zig");

const FileSystem = common.FileSystem;
const log = std.log.scoped(.weather);

pub fn onWeatherControlInfoWithoutCheckAsyncRequest(
    txn: *Transaction(pb.WeatherControlInfoWithoutCheckAsyncRequest),
    alloc: mem.Alloc,
    assets: *const Assets,
) !void {
    var unlocked: std.ArrayList(i32) = .empty;
    for (assets.tables.weather_switch.items) |row| {
        if (row.UnlockCondition != 0) continue;
        try unlocked.append(alloc.arena, row.Id);
    }

    txn.respond(.{
        .UnlockedWeatherSwitchConfigIdList = unlocked,
    });
}

pub fn onWeatherControlInfoRequest(
    txn: *Transaction(pb.WeatherControlInfoRequest),
    alloc: mem.Alloc,
    io: std.Io,
    assets: *const Assets,
    basic_comp: *const PlayerBasicComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
    weather_comp: *PlayerWeatherComponent,
    fs: *FileSystem,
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
        log.warn("failed to persist weather unlock state: {t}", .{err});
        break :blk try weather.collectUnlockedSwitches(alloc, assets, basic_comp, quest_comp, side_quest_comp);
    };

    const realtime_clock: std.Io.Clock = .real;
    txn.respond(.{
        .UnlockedWeatherIds = unlocked,
        .ServerTime = realtime_clock.now(io).toMilliseconds(),
        .ErrorCode = .Success,
    });
}

pub fn onWeatherSwitchRequest(
    txn: *Transaction(pb.WeatherSwitchRequest),
    alloc: mem.Alloc,
    io: std.Io,
    assets: *const Assets,
    basic_comp: *const PlayerBasicComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
    weather_comp: *PlayerWeatherComponent,
    fs: *FileSystem,
) !void {
    const row = assets.tables.weather_switch.getDataById(txn.message.WeatherId) orelse {
        txn.respond(.{
            .ErrorCode = .WeatherCtlSwitchCfgNotFound,
            .WeatherId = txn.message.WeatherId,
        });
        return;
    };
    const ctx = weather.buildCtx(assets, basic_comp, quest_comp, side_quest_comp);
    if (!weather.switchUnlocked(ctx, row)) {
        txn.respond(.{
            .ErrorCode = .WeatherCtlSwitchLocked,
            .WeatherId = txn.message.WeatherId,
        });
        return;
    }

    const target_weather = weather.switchTargetWeather(row);
    weather_comp.setCurrentWeather(fs, alloc.arena, target_weather) catch |err| {
        log.err("failed to persist current weather {d}: {t}", .{ target_weather, err });
    };
    const unlocked = weather.syncUnlocked(
        weather_comp,
        fs,
        alloc,
        assets,
        basic_comp,
        quest_comp,
        side_quest_comp,
    ) catch |err| blk: {
        log.err("failed to sync weather unlock state: {t}", .{err});
        const empty: std.ArrayList(i32) = .empty;
        break :blk empty;
    };

    txn.respond(.{
        .ErrorCode = .Success,
        .WeatherId = target_weather,
    });
    weather.pushUnlockNotifies(txn.conn, alloc, io, unlocked.items) catch |err| {
        log.err("failed to push weather unlock notify: {t}", .{err});
    };
    txn.conn.push(alloc.gpa, io, pb.WeatherChangeNotify{
        .WeatherId = target_weather,
        .Force = true,
    }) catch |err| {
        log.err("failed to push weather change notify {d}: {t}", .{ target_weather, err });
    };
}

pub fn onWeatherChangeRequest(
    txn: *Transaction(pb.WeatherChangeRequest),
    alloc: mem.Alloc,
    io: std.Io,
    weather_comp: *PlayerWeatherComponent,
    fs: *FileSystem,
) !void {
    const weather_id = txn.message.WeatherId;
    if (weather_id <= 0) {
        txn.respond(.{
            .ErrorCode = .RequestParamError,
            .WeatherId = weather_id,
        });
        return;
    }
    weather_comp.setCurrentWeather(fs, alloc.arena, weather_id) catch |err| {
        log.err("failed to persist current weather {d}: {t}", .{ weather_id, err });
    };
    txn.respond(.{
        .ErrorCode = .Success,
        .WeatherId = weather_id,
    });
    txn.conn.push(alloc.gpa, io, pb.WeatherChangeNotify{
        .WeatherId = weather_id,
        .Force = false,
    }) catch |err| {
        log.err("failed to push weather change notify {d}: {t}", .{ weather_id, err });
    };
}
