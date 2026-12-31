const PlayerWorldComponent = @This();
const std = @import("std");
const common = @import("common");
const file_util = @import("../../../fs/file_util.zig");
const WorldState = @import("../../../fs/WorldState.zig");
const WorldIndex = @import("../../../data/WorldIndex.zig");
pub const Kind = WorldIndex.Kind;
pub const ChestFallback = WorldIndex.ChestFallback;

const Allocator = std.mem.Allocator;
const FileSystem = common.FileSystem;

pub const Spawned = struct {
    net_id: i64,
    config_id: i64,
    reward_id: i32,
    map_id: i32,
    area_id: i32 = 0,
    kind: Kind,
    persist_consumed: bool = false,
    reward_expected: bool = true,
    level_play_reward: bool = false,
    level_play_id: i32 = 0,
    level_play_first_reward_id: i32 = 0,
    level_play_repeat_reward_id: i32 = 0,
    chest_fallback: ChestFallback = .none,
    respawn_at_ms: i64 = 0,
    blueprint_type: []const u8 = "",
    capture_monster_id: i32 = 0,
    source_template_id: i32 = 0,
    is_boss: bool = false,
};

pub const CaptureEntity = struct {
    net_id: i64,
    source_entity_id: i32 = 0,
    monster_id: i32 = 0,
    expire_at_ms: i64 = 0,
};

player_id: i32,
info: WorldState,

last_center: [2]f32 = .{ 0, 0 },
has_center: bool = false,
next_tick_ms: i64 = 0,
spawned: std.ArrayListUnmanaged(Spawned) = .empty,
capture_entities: std.ArrayListUnmanaged(CaptureEntity) = .empty,
// The set of level plays the player is currently inside. Deliberately NOT part
// of WorldState (which is persisted): it mirrors the client's per-session
// LevelPlayModel.$pi set, and a persisted copy suppressed the first Enter
// notify on every login made inside a play.
level_play_inside_now: std.ArrayListUnmanaged(i32) = .empty,
// (tree, node) pairs the LevelPlay node driver already answered this session.
// Same lifetime rule as level_play_inside_now: session-scoped, not persisted,
// so a relog re-pushes the notifies the fresh client tree needs; the dedup key
// must NOT be the quest node history (the two node tables share id pairs).
level_play_nodes_answered: std.ArrayListUnmanaged(NodeAnswer) = .empty,

pub const NodeAnswer = struct { tree_id: i32 = 0, node_id: i32 = 0 };

pub fn init(gpa: Allocator, fs: *FileSystem, player_id: i32) !PlayerWorldComponent {
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const loaded = file_util.loadZon(
        WorldState,
        gpa,
        arena,
        fs,
        "player/{}/{s}",
        .{ player_id, WorldState.data_path },
    ) catch |err| blk: {
        std.log.scoped(.world).err("failed to load world state for {d}: {t}", .{ player_id, err });
        break :blk null;
    };

    return .{
        .player_id = player_id,
        .info = loaded orelse WorldState.default,
    };
}

pub fn deinit(comp: *PlayerWorldComponent, gpa: Allocator) void {
    comp.info.deinit(gpa);
    comp.spawned.deinit(gpa);
    comp.capture_entities.deinit(gpa);
    comp.level_play_inside_now.deinit(gpa);
    comp.level_play_nodes_answered.deinit(gpa);
}

pub fn save(comp: *const PlayerWorldComponent, fs: *FileSystem, arena: Allocator) !void {
    const path = try std.fmt.allocPrint(arena, "player/{}/{s}", .{ comp.player_id, WorldState.data_path });
    const serialized = try file_util.serializeZon(arena, comp.info);
    try fs.writeFile(path, serialized);
}

pub fn isConsumed(comp: *const PlayerWorldComponent, map_id: i32, entity_id: i64) bool {
    return comp.info.has(map_id, entity_id);
}

pub fn markConsumed(comp: *PlayerWorldComponent, gpa: Allocator, map_id: i32, entity_id: i64) !void {
    try comp.info.mark(gpa, map_id, entity_id);
}

pub fn findLevelPlayClaim(comp: *const PlayerWorldComponent, level_play_id: i32) ?WorldState.LevelPlayClaim {
    return comp.info.findLevelPlayClaim(level_play_id);
}

pub fn levelPlayClaimed(comp: *const PlayerWorldComponent, level_play_id: i32) bool {
    return comp.info.levelPlayClaimed(level_play_id);
}

pub fn hasReadDisplay(comp: *const PlayerWorldComponent, display_id: i32) bool {
    return comp.info.hasReadDisplay(display_id);
}

pub fn markReadDisplay(comp: *PlayerWorldComponent, gpa: Allocator, display_id: i32) !bool {
    return comp.info.markReadDisplay(gpa, display_id);
}

pub fn markLevelPlayClaim(comp: *PlayerWorldComponent, gpa: Allocator, level_play_id: i32, now: i64) !WorldState.LevelPlayClaim {
    return comp.info.markLevelPlayClaim(gpa, level_play_id, now);
}

pub fn levelPlayInside(comp: *const PlayerWorldComponent, level_play_id: i32) bool {
    return std.mem.indexOfScalar(i32, comp.level_play_inside_now.items, level_play_id) != null;
}

pub fn setLevelPlayInside(comp: *PlayerWorldComponent, gpa: Allocator, level_play_id: i32, inside: bool) !bool {
    if (level_play_id <= 0) return false;
    const present = levelPlayInside(comp, level_play_id);
    if (present == inside) return false;
    if (inside) {
        try comp.level_play_inside_now.append(gpa, level_play_id);
        return true;
    }
    const index = std.mem.indexOfScalar(i32, comp.level_play_inside_now.items, level_play_id) orelse return false;
    _ = comp.level_play_inside_now.swapRemove(index);
    // Leaving drops the driver's answered marks for that tree: the client tore
    // its tree down (LeaveLevelPlayNotify -> LevelPlayModel.LeaveLevelPlayRange)
    // and a re-entry builds a fresh one whose nodes start NotActive again.
    var i: usize = 0;
    while (i < comp.level_play_nodes_answered.items.len) {
        if (comp.level_play_nodes_answered.items[i].tree_id == level_play_id) {
            _ = comp.level_play_nodes_answered.swapRemove(i);
        } else i += 1;
    }
    return true;
}

pub fn findByNet(comp: *PlayerWorldComponent, net_id: i64) ?*Spawned {
    for (comp.spawned.items) |*entry| {
        if (entry.net_id == net_id) return entry;
    }
    return null;
}

pub fn findByConfig(comp: *PlayerWorldComponent, config_id: i64) ?*Spawned {
    for (comp.spawned.items) |*entry| {
        if (entry.config_id == config_id) return entry;
    }
    return null;
}

pub fn resetSpawned(comp: *PlayerWorldComponent) void {
    comp.spawned.clearRetainingCapacity();
    comp.capture_entities.clearRetainingCapacity();
    comp.has_center = false;
    comp.next_tick_ms = 0;
}

pub fn addSpawned(comp: *PlayerWorldComponent, gpa: Allocator, entry: Spawned) !void {
    try comp.spawned.append(gpa, entry);
}

pub fn removeByNet(comp: *PlayerWorldComponent, net_id: i64) void {
    for (comp.spawned.items, 0..) |entry, index| {
        if (entry.net_id == net_id) {
            _ = comp.spawned.swapRemove(index);
            return;
        }
    }
}

pub fn addCaptureEntity(comp: *PlayerWorldComponent, gpa: Allocator, entry: CaptureEntity) !void {
    try comp.capture_entities.append(gpa, entry);
}

pub fn findCaptureByNet(comp: *PlayerWorldComponent, net_id: i64) ?*CaptureEntity {
    for (comp.capture_entities.items) |*entry| {
        if (entry.net_id == net_id) return entry;
    }
    return null;
}
