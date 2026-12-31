const std = @import("std");
const pb = @import("proto").pb;
const Connection = @import("../../network/Connection.zig");
const Assets = @import("../../data/Assets.zig");
const Scene = @import("../Scene.zig");
const quest_spawn = @import("quest_spawn.zig");
const quest_vars = @import("quest_vars.zig");
const ElementalFoundationStateComponent = @import("../component/entity/ElementalFoundationStateComponent.zig");
const PlayerQuestComponent = @import("../component/player/PlayerQuestComponent.zig");

pub const Outcome = struct {
    core: ?pb.FoundationCoreInfo = null,
    error_code: pb.ErrorCode = .Success,
    changed: bool = false,
};

pub const Ctx = struct {
    scene: *Scene,
    assets: *const Assets,
    conn: *Connection,
    io: std.Io,
    gpa: std.mem.Allocator,
    arena: std.mem.Allocator,
    qc: *PlayerQuestComponent,
};

fn playerCarriedInfo(qc: *const PlayerQuestComponent) ?pb.FoundationCoreInfo {
    if (qc.info.held_elemental_box_id == 0) return null;
    return .{
        .SourceEntityId = qc.info.held_elemental_source_id,
        .ElementalBoxId = qc.info.held_elemental_box_id,
        .ElementalType = qc.info.held_elemental_type,
        .State = qc.info.held_elemental_state,
        .Priority = qc.info.held_elemental_priority,
    };
}

fn sceneNetIdByConfig(scene: *Scene, config_id: i64) ?i64 {
    const slice = scene.entities.slice();
    const configs = slice.items(.config);
    const ids = slice.items(.entity_id);
    const wanted = std.math.cast(i32, config_id) orelse return null;
    for (configs, 0..) |config, i| {
        if (config.config_id == wanted) return ids[i].net_id;
    }
    return null;
}

fn clearPlayerCarried(qc: *PlayerQuestComponent) void {
    qc.info.held_elemental_box_id = 0;
    qc.info.held_elemental_source_id = 0;
    qc.info.held_elemental_type = "";
    qc.info.held_elemental_state = "";
    qc.info.held_elemental_priority = 1;
}

fn setPlayerCarried(qc: *PlayerQuestComponent, info: pb.FoundationCoreInfo, arena: std.mem.Allocator) void {
    qc.info.held_elemental_box_id = info.ElementalBoxId;
    qc.info.held_elemental_source_id = info.SourceEntityId;
    qc.info.held_elemental_type = arena.dupe(u8, info.ElementalType) catch info.ElementalType;
    qc.info.held_elemental_state = arena.dupe(u8, info.State) catch info.State;
    qc.info.held_elemental_priority = info.Priority;
}

pub fn entityFoundation(scene: *Scene, entity_inc_id: i64) ?*ElementalFoundationStateComponent {
    const index = scene.net_id_map.get(entity_inc_id) orelse return null;
    const foundations = scene.entities.slice().items(.elemental_foundation);
    return if (foundations[index]) |*comp| comp else null;
}

fn boxRow(assets: *const Assets, box_id: i32) ?Assets.DataTables.ElementalBoxDefine {
    return assets.tables.elemental_box_define.getDataById(box_id);
}

// The core currently shaken out of this 底座, or null when the box still
// holds it while this entity has already been spawned (a spawned 底座 always
// carries its own state, so a zero here is a real "empty"). An unspawned 底座
// is read from its authored initial id instead.
fn spawnedCore(foundation: *const ElementalFoundationStateComponent) ?pb.FoundationCoreInfo {
    if (foundation.elemental_box_id == 0) return null;
    return .{
        .SourceEntityId = foundation.source_entity_id,
        .ElementalBoxId = foundation.elemental_box_id,
        .ElementalType = foundation.elemental_type,
        .State = foundation.state,
        .Priority = foundation.priority,
    };
}

fn authoredInitialCore(ctx: Ctx, entity_inc_id: i64) ?pb.FoundationCoreInfo {
    const entity_id = std.math.cast(i32, entity_inc_id) orelse return null;
    const map_id = quest_spawn.resolveMapId(ctx.assets, ctx.scene.instance_id);
    const merged = quest_spawn.findMergedEntityConfig(ctx.assets, entity_id, map_id) orelse return null;
    const foundation = merged.ComponentsData.ElementalBoxFoundationComponent orelse return null;
    const initial = foundation.InitialActiveElementalBoxId orelse return null;
    if (initial <= 0) return null;
    const row = boxRow(ctx.assets, initial) orelse return null;
    return .{
        .SourceEntityId = entity_id,
        .ElementalBoxId = initial,
        .ElementalType = row.ElementalType,
        .State = row.InitState,
        .Priority = row.Priority,
    };
}

// The entity's own truth: a spawned 底座 reads its persisted foundation state;
// an entity born without one is read from its authored initial box.
fn entityCore(ctx: Ctx, entity_inc_id: i64) ?pb.FoundationCoreInfo {
    const index = ctx.scene.net_id_map.get(entity_inc_id) orelse return authoredInitialCore(ctx, entity_inc_id);
    const foundations = ctx.scene.entities.slice().items(.elemental_foundation);
    if (foundations[index]) |*comp| {
        if (comp.elemental_box_id != 0 or comp.elemental_type.len != 0) {
            return spawnedCore(comp);
        }
    }
    return authoredInitialCore(ctx, entity_inc_id);
}

fn pushFoundation(ctx: Ctx, entity_inc_id: i64, core: ?pb.FoundationCoreInfo) !void {
    const entity_id = std.math.cast(i32, entity_inc_id) orelse return;
    try ctx.conn.push(ctx.gpa, ctx.io, pb.EntityFoundationCoreChangeNotify{
        .HasFoundationCore = core != null,
        .FoundationEntityId = entity_id,
        .FoundationCoreInfo = core,
    });
}

fn pushPlayerHand(ctx: Ctx, source_entity_id: i32, core: ?pb.FoundationCoreInfo) !void {
    try ctx.conn.push(ctx.gpa, ctx.io, pb.PlayerHandFoundationCoreChangeNotify{
        .FromFoundationEntityId = source_entity_id,
        .FoundationCoreInfo = core,
    });
}

pub fn takeOut(ctx: Ctx, entity_inc_id: i64) !Outcome {
    const entity_id = std.math.cast(i32, entity_inc_id) orelse return .{ .error_code = .UnKnownError };
    if (playerCarriedInfo(ctx.qc) != null) return .{ .error_code = .UnKnownError };
    const core = entityCore(ctx, entity_inc_id) orelse return .{ .error_code = .UnKnownError };

    if (entityFoundation(ctx.scene, entity_inc_id)) |foundation| {
        foundation.elemental_box_id = 0;
    }
    setPlayerCarried(ctx.qc, core, ctx.arena);
    try pushFoundation(ctx, entity_inc_id, null);
    try pushPlayerHand(ctx, entity_id, core);
    return .{ .core = core, .changed = true };
}

pub fn putBack(ctx: Ctx, entity_inc_id: i64) !Outcome {
    const entity_id = std.math.cast(i32, entity_inc_id) orelse return .{ .error_code = .UnKnownError };
    const carried = playerCarriedInfo(ctx.qc) orelse return .{ .error_code = .UnKnownError };
    if (entityFoundation(ctx.scene, entity_inc_id)) |foundation| {
        if (foundation.elemental_box_id != 0) return .{ .error_code = .UnKnownError };
        foundation.elemental_box_id = carried.ElementalBoxId;
        foundation.source_entity_id = entity_id;
        foundation.state = ctx.arena.dupe(u8, carried.State) catch carried.State;
        foundation.elemental_type = ctx.arena.dupe(u8, carried.ElementalType) catch carried.ElementalType;
        foundation.priority = carried.Priority;
    }
    clearPlayerCarried(ctx.qc);
    try pushFoundation(ctx, entity_inc_id, carried);
    try pushPlayerHand(ctx, entity_id, null);
    return .{ .core = carried, .changed = true };
}

pub fn operate(ctx: Ctx, entity_inc_id: i64, is_take_out: bool) !Outcome {
    return if (is_take_out) takeOut(ctx, entity_inc_id) else putBack(ctx, entity_inc_id);
}

// SetElementalBoxToTarget {Target:{Type:"Player"}, ElementalBoxId}: the story
// hands a specific authored core to the player. Unlike FoundationCoreOperate,
// this is not the client's take-out; it writes the hand straight from the
// authored row (the 1596 水匣 chain and 272850000's 850094). The matching
// 底座, when it is already in the scene, clears its own core so a later
// put-back returns into it; a 底座 not yet spawned keeps its authored initial
// core, which is exactly what the client renders.
pub fn giveToPlayer(ctx: Ctx, box_id: i32, target: std.json.Value) !Outcome {
    if (box_id <= 0) return .{ .error_code = .UnKnownError };
    const target_type = quest_vars.stringField(target, "Type") orelse "Player";
    if (!std.mem.eql(u8, target_type, "Player")) {
        // A target actor's own hand is the entity's foundation slot; only the
        // local player has a QuestInfo hand, so an actor target is refused
        // rather than silently dropped.
        return .{ .error_code = .UnKnownError };
    }
    const row = boxRow(ctx.assets, box_id) orelse return .{ .error_code = .UnKnownError };
    const core: pb.FoundationCoreInfo = .{
        .SourceEntityId = 0,
        .ElementalBoxId = box_id,
        .ElementalType = row.ElementalType,
        .State = row.InitState,
        .Priority = row.Priority,
    };
    if (ctx.qc.info.held_elemental_box_id != 0) return .{ .error_code = .UnKnownError };
    // The 底座 that authored this core loses it when the story hands it over,
    // so the client stops rendering the core in its home slot too.
    const map_id = quest_spawn.resolveMapId(ctx.assets, ctx.scene.instance_id);
    var it = ctx.assets.lec_by_map_entity.iterator();
    while (it.next()) |entry| {
        if (entry.key_ptr.*.map_id != map_id) continue;
        const entity_row = ctx.assets.tables.level_entity_config.items[entry.value_ptr.*];
        const foundation_cfg = entity_row.ComponentsData.ElementalBoxFoundationComponent orelse continue;
        if (foundation_cfg.InitialActiveElementalBoxId != box_id) continue;
        // LevelEntityConfig rows carry the *config* id, while net_id_map is
        // keyed by the runtime net id the scene assigned at spawn; a direct
        // lookup therefore never matched and the base kept its core.
        const net_id = sceneNetIdByConfig(ctx.scene, entity_row.EntityId) orelse break;
        if (ctx.scene.net_id_map.get(net_id)) |index| {
            const foundations = ctx.scene.entities.slice().items(.elemental_foundation);
            if (foundations[index]) |*foundation| {
                foundation.elemental_box_id = 0;
                pushFoundation(ctx, net_id, null) catch {};
            }
        }
        break;
    }
    setPlayerCarried(ctx.qc, core, ctx.arena);
    try pushPlayerHand(ctx, 0, core);
    return .{ .core = core, .changed = true };
}

