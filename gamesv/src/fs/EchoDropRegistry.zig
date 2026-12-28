const EchoDropRegistry = @This();
const std = @import("std");
const common = @import("common");
const comp_util = @import("../logic/component/comp_util.zig");
const file_util = @import("file_util.zig");

const Allocator = std.mem.Allocator;
const FileSystem = common.FileSystem;
const log = std.log.scoped(.echo_drop_registry);

pub const data_path = "echo_drops";
pub const max_drops: usize = 256;

drops: []Drop = &.{},

pub const Drop = struct {
    creature_data_id: i64 = 0,
    instance_id: i32 = 0,
    monster_id: i32 = 0,
    template_id: i32 = 0,
    entity_config_id: i32 = 0,
    quality: i32 = 0,
    captured: bool = false,
};

pub fn deinit(info: EchoDropRegistry, gpa: Allocator) void {
    std.zon.parse.free(gpa, info);
}

fn loadArena(arena: Allocator, fs: *FileSystem, player_id: i32) !EchoDropRegistry {
    const loaded = try file_util.loadZon(
        EchoDropRegistry,
        arena,
        arena,
        fs,
        "player/{d}/{s}",
        .{ player_id, data_path },
    );
    return loaded orelse .{};
}

/// Registers a world phantom drop so capture requests can resolve the
/// creature data id back to the source monster.
pub fn record(gpa: Allocator, fs: *FileSystem, player_id: i32, drop: Drop) !void {
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const existing = loadArena(arena, fs, player_id) catch EchoDropRegistry{};
    var list: std.ArrayList(Drop) = .empty;
    for (existing.drops) |entry| {
        if (entry.creature_data_id == drop.creature_data_id) continue;
        try list.append(arena, entry);
    }
    try list.append(arena, drop);

    const start = if (list.items.len > max_drops) list.items.len - max_drops else 0;
    const next = EchoDropRegistry{ .drops = list.items[start..] };
    try saveArena(arena, fs, player_id, next);
}

pub fn find(
    gpa: Allocator,
    fs: *FileSystem,
    player_id: i32,
    creature_data_id: i64,
    instance_id: i32,
) !?Drop {
    if (creature_data_id == 0) return null;
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const registry = loadArena(arena, fs, player_id) catch |err| {
        log.warn("failed to load echo drop registry for player {d}: {t}", .{ player_id, err });
        return null;
    };
    for (registry.drops) |drop| {
        if (drop.creature_data_id != creature_data_id) continue;
        if (instance_id != 0 and drop.instance_id != 0 and drop.instance_id != instance_id) continue;
        return drop;
    }
    return null;
}

pub fn markCaptured(gpa: Allocator, fs: *FileSystem, player_id: i32, creature_data_id: i64) !void {
    if (creature_data_id == 0) return;
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const registry = loadArena(arena, fs, player_id) catch return;
    var changed = false;
    for (registry.drops) |*drop| {
        if (drop.creature_data_id == creature_data_id and !drop.captured) {
            drop.captured = true;
            changed = true;
        }
    }
    if (!changed) return;
    try saveArena(arena, fs, player_id, registry);
}

pub fn remove(gpa: Allocator, fs: *FileSystem, player_id: i32, creature_data_id: i64) !void {
    if (creature_data_id == 0) return;
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const existing = loadArena(arena, fs, player_id) catch return;
    var list: std.ArrayList(Drop) = .empty;
    var changed = false;
    for (existing.drops) |entry| {
        if (entry.creature_data_id == creature_data_id) {
            changed = true;
            continue;
        }
        try list.append(arena, entry);
    }
    if (!changed) return;
    try saveArena(arena, fs, player_id, .{ .drops = list.items });
}

fn saveArena(arena: Allocator, fs: *FileSystem, player_id: i32, registry: EchoDropRegistry) !void {
    const path = try std.fmt.allocPrint(arena, "player/{d}/{s}", .{ player_id, data_path });
    try comp_util.saveStruct(fs, registry, path, arena);
}
