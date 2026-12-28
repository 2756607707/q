const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const mem = @import("../../mem.zig");
const Assets = @import("../../data/Assets.zig");
const Connection = @import("../../network/Connection.zig");
const PlayerBasicComponent = @import("../component/player/PlayerBasicComponent.zig");
const PlayerQuestComponent = @import("../component/player/PlayerQuestComponent.zig");
const PlayerSideQuestComponent = @import("../component/player/PlayerSideQuestComponent.zig");
const PlayerWeatherComponent = @import("../component/player/PlayerWeatherComponent.zig");
const condition_eval = @import("condition_eval.zig");

const Allocator = std.mem.Allocator;
const FileSystem = common.FileSystem;
const log = std.log.scoped(.weather);

pub fn buildCtx(
    assets: *const Assets,
    basic_comp: *const PlayerBasicComponent,
    quest_comp: ?*const PlayerQuestComponent,
    side_quest_comp: ?*const PlayerSideQuestComponent,
) condition_eval.Ctx {
    return .{
        .assets = assets,
        .basic_comp = basic_comp,
        .quest_comp = quest_comp,
        .side_quest_comp = side_quest_comp,
    };
}

pub fn switchUnlocked(ctx: condition_eval.Ctx, row: Assets.DataTables.WeatherSwitch) bool {
    if (row.UnlockCondition != 0 and !condition_eval.evaluateGroup(ctx, row.UnlockCondition)) return false;
    if (row.QuestId != 0) {
        var done = false;
        if (ctx.quest_comp) |comp| done = comp.info.hasFinished(row.QuestId);
        if (!done) {
            if (ctx.side_quest_comp) |side| {
                done = side.quest.info.hasFinished(row.QuestId);
            }
        }
        if (!done) return false;
    }
    return true;
}

pub fn collectUnlockedSwitches(
    alloc: mem.Alloc,
    assets: *const Assets,
    basic_comp: *const PlayerBasicComponent,
    quest_comp: ?*const PlayerQuestComponent,
    side_quest_comp: ?*const PlayerSideQuestComponent,
) !std.ArrayList(i32) {
    var unlocked: std.ArrayList(i32) = .empty;
    const ctx = buildCtx(assets, basic_comp, quest_comp, side_quest_comp);
    for (assets.tables.weather_switch.items) |row| {
        if (!switchUnlocked(ctx, row)) continue;
        try unlocked.append(alloc.arena, row.Id);
    }
    return unlocked;
}

pub fn syncUnlocked(
    weather_comp: *PlayerWeatherComponent,
    fs: *FileSystem,
    alloc: mem.Alloc,
    assets: *const Assets,
    basic_comp: *const PlayerBasicComponent,
    quest_comp: ?*const PlayerQuestComponent,
    side_quest_comp: ?*const PlayerSideQuestComponent,
) !std.ArrayList(i32) {
    var merged: std.ArrayList(i32) = .empty;
    for (weather_comp.info.unlocked_switch_ids) |id| {
        if (assets.tables.weather_switch.getDataById(id) == null) continue;
        try appendUnique(&merged, alloc.arena, id);
    }

    const computed = try collectUnlockedSwitches(alloc, assets, basic_comp, quest_comp, side_quest_comp);
    for (computed.items) |id| {
        try appendUnique(&merged, alloc.arena, id);
    }

    const changed = weather_comp.setUnlockedSwitches(alloc.gpa, merged.items) catch |err| blk: {
        log.err("failed to update weather unlock state: {t}", .{err});
        break :blk false;
    };
    if (changed) {
        weather_comp.save(fs, alloc.arena) catch |err| {
            log.err("failed to save weather state: {t}", .{err});
        };
    }
    return merged;
}

fn appendUnique(list: *std.ArrayList(i32), arena: Allocator, value: i32) !void {
    for (list.items) |existing| {
        if (existing == value) return;
    }
    try list.append(arena, value);
}

pub fn pushUnlockNotifies(conn: *Connection, alloc: mem.Alloc, io: std.Io, ids: []const i32) !void {
    for (ids) |switch_id| {
        try conn.push(alloc.gpa, io, pb.WeatherUnlockNotify{ .WeatherId = switch_id });
    }
}

pub fn pushCurrentWeatherIfSet(
    conn: *Connection,
    alloc: mem.Alloc,
    io: std.Io,
    weather_comp: *const PlayerWeatherComponent,
) !void {
    const weather_id = weather_comp.info.current_weather_id;
    if (weather_id <= 0) return;
    try conn.push(alloc.gpa, io, pb.WeatherChangeNotify{
        .WeatherId = weather_id,
        .Force = true,
    });
}

pub fn switchTargetWeather(row: Assets.DataTables.WeatherSwitch) i32 {
    var target = row.Id;
    var iterator = row.Weather.map.iterator();
    if (iterator.next()) |entry| target = entry.value_ptr.*;
    return target;
}
