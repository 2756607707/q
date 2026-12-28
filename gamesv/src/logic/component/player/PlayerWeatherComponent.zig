const PlayerWeatherComponent = @This();
const std = @import("std");
const common = @import("common");
const file_util = @import("../../../fs/file_util.zig");

const WeatherInfo = @import("../../../fs/WeatherInfo.zig");
const Allocator = std.mem.Allocator;
const FileSystem = common.FileSystem;
const log = std.log.scoped(.weather);

player_id: i32,
info: WeatherInfo,

pub fn init(gpa: Allocator, fs: *FileSystem, player_id: i32) !PlayerWeatherComponent {
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const loaded = file_util.loadZon(
        WeatherInfo,
        gpa,
        arena,
        fs,
        "player/{}/{s}",
        .{ player_id, WeatherInfo.data_path },
    ) catch |err| blk: {
        log.err("failed to load weather state for {d}: {t}", .{ player_id, err });
        break :blk null;
    };

    return .{
        .player_id = player_id,
        .info = loaded orelse .{},
    };
}

pub fn deinit(comp: *PlayerWeatherComponent, gpa: Allocator) void {
    comp.info.deinit(gpa);
}

pub fn save(comp: *PlayerWeatherComponent, fs: *FileSystem, arena: Allocator) !void {
    const path = try std.fmt.allocPrint(arena, "player/{}/{s}", .{ comp.player_id, WeatherInfo.data_path });
    const serialized = try file_util.serializeZon(arena, comp.info);
    try fs.writeFile(path, serialized);
}

pub fn setCurrentWeather(comp: *PlayerWeatherComponent, fs: *FileSystem, arena: Allocator, weather_id: i32) !void {
    if (comp.info.current_weather_id == weather_id) return;

    const previous = comp.info.current_weather_id;
    comp.info.current_weather_id = weather_id;
    comp.save(fs, arena) catch |err| {
        comp.info.current_weather_id = previous;
        return err;
    };
}

pub fn setUnlockedSwitches(comp: *PlayerWeatherComponent, gpa: Allocator, ids: []const i32) !bool {
    if (eqlIntSlice(comp.info.unlocked_switch_ids, ids)) return false;

    var next: []const i32 = &.{};
    if (ids.len != 0) {
        const owned = try gpa.alloc(i32, ids.len);
        @memcpy(owned, ids);
        next = owned;
    }
    if (comp.info.unlocked_switch_ids.len != 0) {
        gpa.free(comp.info.unlocked_switch_ids);
    }
    comp.info.unlocked_switch_ids = next;
    return true;
}

fn eqlIntSlice(a: []const i32, b: []const i32) bool {
    if (a.len != b.len) return false;
    for (a, b) |left, right| {
        if (left != right) return false;
    }
    return true;
}
