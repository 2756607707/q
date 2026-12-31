const Assets = @This();
const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;

pub const DataTables = @import("DataTables.zig");
pub const FsmGraphRegistry = @import("FsmGraphRegistry.zig");
pub const StoryPlan = @import("StoryPlan.zig");
pub const PlotCues = @import("PlotCues.zig");
pub const WorldIndex = @import("WorldIndex.zig");

pub const MapEntityKey = struct {
    map_id: i32,
    entity_id: i64,
};

tables: DataTables,
fsm_graphs: FsmGraphRegistry,
story: StoryPlan,
prefab_monsters: []const DataTables.LevelEntityConfig = &.{},
world: WorldIndex,
blueprint_by_type: std.StringHashMapUnmanaged(usize) = .empty,
template_by_type: std.StringHashMapUnmanaged(usize) = .empty,
lec_by_map_entity: std.AutoHashMapUnmanaged(MapEntityKey, usize) = .empty,
lec_maps_by_entity: std.AutoHashMapUnmanaged(i64, []const i32) = .empty,
// Map ids that hold at least one LevelEntityConfig row. resolveMapId asks this
// once per hop (and level_play_range asks it every 2 s), so it must not be a
// linear scan over 237,847 rows.
maps_with_lec: std.AutoHashMapUnmanaged(i32, void) = .empty,
// "<tree>_" -> row indices of LevelPlayNodeData. The LevelPlay node driver
// walks one tree per entered play every 2 s; scanning all 95,510 rows each
// time would be tens of thousands of string compares per tick.
level_play_nodes_by_tree: std.StringArrayHashMapUnmanaged(std.ArrayListUnmanaged(usize)) = .empty,

pub fn init(gpa: Allocator, io: Io) !Assets {
    var tables = try DataTables.load(gpa, io);
    errdefer tables.deinit();
    var story = StoryPlan.load(gpa, io) catch |err| switch (err) {
        // A server without a plan still boots: quest content is simply
        // unavailable, and the quest component answers "not found" rather
        // than crashing every connection.
        error.FileNotFound => StoryPlan.initEmpty(gpa),
        else => return err,
    };
    errdefer story.deinit();
    var fsm_graphs = try FsmGraphRegistry.init(gpa, &tables);
    errdefer fsm_graphs.deinit();
    const ta = tables.arena.allocator();
    var world = try WorldIndex.build(ta, &tables);
    errdefer world.deinit(ta);

    var blueprint_by_type: std.StringHashMapUnmanaged(usize) = .empty;
    for (tables.blueprint_config.items, 0..) |bp, idx| {
        const gop = try blueprint_by_type.getOrPut(ta, bp.BlueprintType);
        if (!gop.found_existing) gop.value_ptr.* = idx;
    }

    var template_by_type: std.StringHashMapUnmanaged(usize) = .empty;
    for (tables.template_config.items, 0..) |tpl, idx| {
        const gop = try template_by_type.getOrPut(ta, tpl.BlueprintType);
        if (!gop.found_existing) gop.value_ptr.* = idx;
    }

    // Store the first matching row that resolves both blueprint and template
    // so O(1) lookups match the historical linear scan semantics.
    var lec_by_map_entity: std.AutoHashMapUnmanaged(MapEntityKey, usize) = .empty;
    var maps_with_lec: std.AutoHashMapUnmanaged(i32, void) = .empty;
    var tmp_maps: std.AutoHashMapUnmanaged(i64, std.ArrayListUnmanaged(i32)) = .empty;
    defer {
        var it = tmp_maps.valueIterator();
        while (it.next()) |list| list.deinit(gpa);
        tmp_maps.deinit(gpa);
    }
    for (tables.level_entity_config.items, 0..) |cfg, idx| {
        try maps_with_lec.put(ta, cfg.MapId, {});
        const map_gop = try tmp_maps.getOrPut(gpa, cfg.EntityId);
        if (!map_gop.found_existing) map_gop.value_ptr.* = .empty;
        if (std.mem.indexOfScalar(i32, map_gop.value_ptr.items, cfg.MapId) == null) {
            try map_gop.value_ptr.append(gpa, cfg.MapId);
        }
        if (blueprint_by_type.contains(cfg.BlueprintType) and template_by_type.contains(cfg.BlueprintType)) {
            const key: MapEntityKey = .{ .map_id = cfg.MapId, .entity_id = cfg.EntityId };
            const gop = try lec_by_map_entity.getOrPut(ta, key);
            if (!gop.found_existing) gop.value_ptr.* = idx;
        }
    }
    var lec_maps_by_entity: std.AutoHashMapUnmanaged(i64, []const i32) = .empty;
    var mit = tmp_maps.iterator();
    while (mit.next()) |entry| {
        try lec_maps_by_entity.put(ta, entry.key_ptr.*, try ta.dupe(i32, entry.value_ptr.items));
    }

    var lp_nodes_by_tree: std.StringArrayHashMapUnmanaged(std.ArrayListUnmanaged(usize)) = .empty;
    for (tables.level_play_nodes.items, 0..) |row, idx| {
        const cut = std.mem.indexOfScalar(u8, row.Key, '_') orelse continue;
        const gop = try lp_nodes_by_tree.getOrPut(ta, row.Key[0 .. cut + 1]);
        if (!gop.found_existing) gop.value_ptr.* = .empty;
        try gop.value_ptr.append(ta, idx);
    }

    return .{
        .fsm_graphs = fsm_graphs,
        .tables = tables,
        .story = story,
        .prefab_monsters = try std.json.parseFromSliceLeaky([]DataTables.LevelEntityConfig, ta, @embedFile("StoryPrefab.json"), .{ .ignore_unknown_fields = true }),
        .world = world,
        .blueprint_by_type = blueprint_by_type,
        .template_by_type = template_by_type,
        .lec_by_map_entity = lec_by_map_entity,
        .lec_maps_by_entity = lec_maps_by_entity,
        .maps_with_lec = maps_with_lec,
        .level_play_nodes_by_tree = lp_nodes_by_tree,
    };
}

pub fn deinit(assets: *Assets) void {
    assets.story.deinit();
    assets.world.deinit(assets.tables.arena.allocator());
    assets.fsm_graphs.deinit();
    assets.tables.deinit();
}
