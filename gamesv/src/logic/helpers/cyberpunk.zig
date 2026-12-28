const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const mem = @import("../../mem.zig");
const Assets = @import("../../data/Assets.zig");
const Connection = @import("../../network/Connection.zig");
const EventQueue = @import("../EventQueue.zig");
const Scene = @import("../Scene.zig");
const PlayerBasicComponent = @import("../component/player/PlayerBasicComponent.zig");
const PlayerInventoryComponent = @import("../component/player/PlayerInventoryComponent.zig");
const PlayerRoleComponent = @import("../component/player/PlayerRoleComponent.zig");
const PlayerWeaponComponent = @import("../component/player/PlayerWeaponComponent.zig");
const PlayerDungeonComponent = @import("../component/player/PlayerDungeonComponent.zig");
const activity_progress = @import("activity_progress.zig");
const activity_mid_m4 = @import("activity_mid_m4_logic.zig");
const simple_activity2 = @import("simple_activity2.zig");
const dungeon_reward = @import("dungeon_reward.zig");
const quest_spawn = @import("quest_spawn.zig");
const quest_reward = @import("quest_reward.zig");
const LevelEntityConfig = @import("../../data/tables/LevelEntityConfig.zig");
const InstanceDungeon = @import("../../data/tables/InstanceDungeon.zig");

const FileSystem = common.FileSystem;
const log = std.log.scoped(.cyberpunk);

// CyberPunk (ActivityType.EdgeRunnerActivity = 100) "亚当重锤挑战" (AdamSmasher).
// The six EdgeRunnerLordGym rows (1..6, activity 110000001) are six difficulties
// of the SAME instance 6090, so InstanceDungeon alone cannot tell them apart:
// the client picks one per run and sends {StageId} in
// InstPrewarEnterRequest.Param.p8p (wire 28), which the server used to drop.
// Everything below is keyed on that id:
//   - entering records the chosen stage on the session (PlayerDungeonComponent),
//   - killing the arena monsters settles the clear: writes group 2432 (which
//     both the activity panel and LordGymInfoResponse read) and unlocks the
//     next difficulty in group 2434,
//   - leaving early settles as a failure.

pub const group_id_gym_pass = activity_mid_m4.group_edge_gym_pass;
pub const group_id_pre_unlock = activity_mid_m4.group_edge_pre_unlock;

// Map 6090 holds the six arena spawn slots 244700010..244700015, all of
// blueprint `branch3.4_604_Monster_branch3.4_03` with InSleep=true.
// LevelPlayData 244700000 lists exactly those six under Children.
const stage_entity_first: i64 = 244700010;
const stage_entity_last: i64 = 244700015;

pub fn stageRowForId(assets: *const Assets, stage_id: i32) ?Assets.DataTables.EdgeRunnerLordGym {
    if (stage_id <= 0) return null;
    return assets.tables.edge_runner_lord_gym.getDataById(stage_id);
}

pub fn stageRowForInstance(assets: *const Assets, instance_id: i32) ?Assets.DataTables.EdgeRunnerLordGym {
    if (instance_id <= 0) return null;
    for (assets.tables.edge_runner_lord_gym.items) |row| {
        if (row.InstId == instance_id) return row;
    }
    return null;
}

// Next difficulty by Level order within the same activity. Levels are
// 80/90/100/100/100/100, so among equal levels the lower id comes first.
pub fn nextStageId(assets: *const Assets, stage_id: i32) i32 {
    const row = stageRowForId(assets, stage_id) orelse return 0;
    var best_id: i32 = 0;
    var best_level: i32 = std.math.maxInt(i32);
    var best_qualifies = false;
    for (assets.tables.edge_runner_lord_gym.items) |other| {
        if (other.ActivityId != row.ActivityId) continue;
        if (other.Id == row.Id) continue;
        const ahead = other.Level > row.Level or (other.Level == row.Level and other.Id > row.Id);
        if (!ahead) continue;
        if (!best_qualifies or other.Level < best_level or
            (other.Level == best_level and (best_id == 0 or other.Id < best_id)))
        {
            best_level = other.Level;
            best_id = other.Id;
            best_qualifies = true;
        }
    }
    return best_id;
}

pub fn passTimeFor(
    fs: *FileSystem,
    alloc: std.mem.Allocator,
    assets: *const Assets,
    player_id: i32,
    stage_id: i32,
) i64 {
    const row = stageRowForId(assets, stage_id) orelse return 0;
    if (row.ActivityId <= 0) return 0;
    const info = simple_activity2.loadInfo(fs, alloc, player_id);
    return activity_progress.get(info, row.ActivityId, group_id_gym_pass, row.Id, 0);
}

pub const PassResult = struct {
    new_record: bool = false,
    first_clear: bool = false,
    prev_time: i64 = 0,
    // ExchangeReward id of the stage; the caller resolves the drop package at
    // the player's world level.
    exchange_reward_id: i32 = 0,
};

// Writes the pass record and unlocks the next difficulty. Best-time semantics:
// the recorded value is the fastest clear.
pub fn recordPass(
    arena: std.mem.Allocator,
    fs: *FileSystem,
    assets: *const Assets,
    player_id: i32,
    stage_id: i32,
    pass_time: i32,
    now_sec: i64,
) !PassResult {
    var result = PassResult{};
    const row = stageRowForId(assets, stage_id) orelse return result;
    if (row.ActivityId <= 0) return result;

    var info = simple_activity2.loadInfo(fs, arena, player_id);
    const stamp: i64 = if (pass_time > 0) @as(i64, pass_time) else now_sec;
    result.prev_time = activity_progress.get(info, row.ActivityId, group_id_gym_pass, row.Id, 0);
    result.first_clear = result.prev_time <= 0;

    var changed = false;
    if (result.first_clear or stamp < result.prev_time) {
        info = try activity_progress.set(arena, info, row.ActivityId, group_id_gym_pass, row.Id, stamp);
        result.new_record = true;
        changed = true;
    }

    const next = nextStageId(assets, row.Id);
    if (next > 0) {
        if (stageRowForId(assets, next)) |next_row| {
            if (next_row.ActivityId > 0) {
                const already = activity_progress.get(info, next_row.ActivityId, group_id_pre_unlock, next_row.Id, 0);
                if (already <= 0) {
                    info = try activity_progress.set(arena, info, next_row.ActivityId, group_id_pre_unlock, next_row.Id, 1);
                    changed = true;
                }
            }
        }
    }

    if (changed and !simple_activity2.saveInfo(fs, arena, player_id, info)) return error.SaveFailed;
    if (result.first_clear) result.exchange_reward_id = row.RewardId;
    return result;
}

// ---------------------------------------------------------------------------
// Arena spawning / clear detection
// ---------------------------------------------------------------------------

pub fn spawnArenaMonsters(
    scene: *Scene,
    fs: *FileSystem,
    assets: *const Assets,
    conn: *Connection,
    basic_comp: *const PlayerBasicComponent,
    alloc: mem.Alloc,
    io: std.Io,
    inst: InstanceDungeon,
) !i32 {
    const map_id = inst.MapConfigId;
    var entity_pbs: std.ArrayList(pb.EntityPb) = .empty;
    defer entity_pbs.deinit(alloc.gpa);
    var spawned: i32 = 0;

    for (assets.tables.level_entity_config.items) |row| {
        if (row.MapId != map_id) continue;
        if (row.EntityId < stage_entity_first or row.EntityId > stage_entity_last) continue;
        const config_id: i32 = @intCast(row.EntityId);
        if (sceneHasConfig(scene, config_id)) continue;

        const template_config = findTemplateByBlueprint(assets, row.BlueprintType) orelse {
            log.warn("arena monster {d} blueprint {s} has no template", .{ row.EntityId, row.BlueprintType });
            continue;
        };
        const blueprint_config = findBlueprintByType(assets, row.BlueprintType) orelse {
            log.warn("arena monster {d} blueprint {s} has no config", .{ row.EntityId, row.BlueprintType });
            continue;
        };

        var location: [3]f32 = .{ 0, 0, 0 };
        var rotation: [3]f32 = .{ 0, 0, 0 };
        if (row.Transform.len >= 3) {
            const position = row.Transform[0];
            const rotator = row.Transform[1];
            const scale = row.Transform[2];
            const sx = if (scale.X != 0) scale.X else 100.0;
            const sy = if (scale.Y != 0) scale.Y else 100.0;
            const sz = if (scale.Z != 0) scale.Z else 100.0;
            location = .{ position.X / sx, position.Y / sy, position.Z / sz };
            rotation = .{ rotator.X / 100.0, rotator.Y / 100.0, rotator.Z / 100.0 };
        } else if (scene.instance.players.len > 0) {
            location = scene.instance.players[0].location;
            rotation = scene.instance.players[0].rotation;
        }

        const entity_config: LevelEntityConfig = row;
        const result = try quest_spawn.spawnLevelEntityWithConfig(
            scene,
            fs,
            assets,
            conn,
            basic_comp,
            alloc,
            io,
            &entity_config,
            blueprint_config,
            template_config,
            location,
            rotation,
            false,
        ) orelse continue;

        const storage = scene.entities.get(result.entity.index);
        const entity_pb = storage.entityToProto(result.entity.net_id, alloc, assets) catch |err| {
            log.warn("arena monster {d} proto failed: {t}", .{ row.EntityId, err });
            scene.rollbackSpawn(alloc.gpa, fs, result.entity.net_id) catch {};
            continue;
        };
        try entity_pbs.append(alloc.gpa, entity_pb);
        spawned += 1;
    }

    if (entity_pbs.items.len > 0) {
        try conn.push(alloc.gpa, io, pb.EntityAddNotify{ .EntityPbs = entity_pbs });
    }
    return spawned;
}

fn sceneHasConfig(scene: *Scene, config_id: i32) bool {
    const slice = scene.entities.slice();
    for (slice.items(.config)) |config| {
        if (config.config_id == config_id) return true;
    }
    return false;
}

fn findTemplateByBlueprint(assets: *const Assets, blueprint_type: []const u8) ?Assets.DataTables.TemplateConfig {
    for (assets.tables.template_config.items) |row| {
        if (std.mem.eql(u8, row.BlueprintType, blueprint_type)) return row;
    }
    return null;
}

fn findBlueprintByType(assets: *const Assets, blueprint_type: []const u8) ?Assets.DataTables.BlueprintConfig {
    for (assets.tables.blueprint_config.items) |row| {
        if (std.mem.eql(u8, row.BlueprintType, blueprint_type)) return row;
    }
    return null;
}

pub const ArenaQuery = Scene.Query(&.{
    Scene.Entity,
    *Scene.Entity.ConfigComponent,
    *Scene.Entity.AttributeComponent,
});

pub fn stageEntityFirst() i64 {
    return stage_entity_first;
}

pub fn stageEntityLast() i64 {
    return stage_entity_last;
}

pub fn arenaLiveCount(scene: *Scene) i32 {
    const slice = scene.entities.slice();
    var live: i32 = 0;
    for (slice.items(.config)) |config| {
        if (config.config_id < stage_entity_first or config.config_id > stage_entity_last) continue;
        live += 1;
    }
    return live;
}

pub fn arenaEntitiesPresent(targets: ArenaQuery) bool {
    var it = targets.iterator;
    while (it.next()) |comps| {
        const config = comps[1];
        if (config.config_id >= stage_entity_first and config.config_id <= stage_entity_last) return true;
    }
    return false;
}

pub fn arenaCleared(targets: ArenaQuery) bool {
    var found = false;
    var it = targets.iterator;
    while (it.next()) |comps| {
        const config = comps[1];
        if (config.config_id < stage_entity_first or config.config_id > stage_entity_last) continue;
        found = true;
        if (entityLife(comps[2]) > 0) return false;
    }
    return found;
}

fn entityLife(attr: *const Scene.Entity.AttributeComponent) i32 {
    const index: usize = @intCast(@intFromEnum(pb.EAttributeType.Life));
    if (index >= attr.attributes.len) return 0;
    return attr.attributes[index].current;
}

// ---------------------------------------------------------------------------
// Rewards and result push
// ---------------------------------------------------------------------------

pub const RewardContext = struct {
    conn: *Connection,
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    events: *EventQueue,
    inventory_comp: *PlayerInventoryComponent,
    basic_comp: *PlayerBasicComponent,
    role_comp: *PlayerRoleComponent,
    weapon_comp: *PlayerWeaponComponent,
};

pub fn worldLevelOf(basic_comp: *const PlayerBasicComponent) i32 {
    var world_level = basic_comp.info.attributes.cur_world_level;
    if (world_level <= 0) world_level = basic_comp.info.attributes.origin_world_level;
    if (world_level <= 0) world_level = 1;
    return world_level;
}

pub const GrantedReward = struct {
    items: std.ArrayList(dungeon_reward.RawItem) = .empty,
};

// Pays one ExchangeReward at the player's world level and returns the items for
// the result payload. The client renders exactly what 24470 carries.
pub fn grantExchangeReward(
    ctx: RewardContext,
    exchange_reward_id: i32,
) !GrantedReward {
    var out = GrantedReward{};
    if (exchange_reward_id <= 0) return out;
    const er = ctx.assets.tables.exchange_reward.getDataById(exchange_reward_id) orelse return out;
    const package_id = dungeon_reward.selectRewardPackage(er, worldLevelOf(ctx.basic_comp));
    if (package_id <= 0) return out;

    var raw: std.ArrayList(dungeon_reward.RawItem) = .empty;
    defer raw.deinit(ctx.alloc.gpa);
    try dungeon_reward.collectFixedItems(ctx.assets, package_id, 1, &raw, ctx.alloc.arena);
    if (raw.items.len == 0) return out;

    var reward_out: quest_reward.Outcome = .{};
    for (raw.items) |item| {
        if (item.id <= 0 or item.count <= 0) continue;
        quest_reward.grantItem(
            ctx.alloc,
            ctx.fs,
            ctx.assets,
            ctx.events,
            ctx.inventory_comp,
            ctx.basic_comp,
            ctx.role_comp,
            ctx.weapon_comp,
            item.id,
            item.count,
            &reward_out,
        ) catch |err| {
            log.err("arena reward item {d} grant failed: {t}", .{ item.id, err });
            continue;
        };
        try out.items.append(ctx.alloc.arena, item);
    }
    quest_reward.pushOutcome(&reward_out, ctx.conn, ctx.alloc, ctx.io, ctx.basic_comp) catch |err| {
        log.err("arena reward push failed: {t}", .{err});
    };
    if (reward_out.mutated) {
        quest_reward.saveInventory(ctx.alloc, ctx.fs, ctx.inventory_comp) catch |err| {
            log.err("arena reward inventory save failed: {t}", .{err});
        };
    }
    if (reward_out.basic_mutated) {
        quest_reward.saveBasic(ctx.alloc, ctx.fs, ctx.basic_comp) catch |err| {
            log.err("arena reward basic save failed: {t}", .{err});
        };
    }
    return out;
}

pub fn pushResult(
    conn: *Connection,
    alloc: mem.Alloc,
    io: std.Io,
    stage_id: i32,
    passed: bool,
    pass_time: i32,
    is_new_record: bool,
    is_bag_full: bool,
    rewards: []const dungeon_reward.RawItem,
) !void {
    var notify: pb.Act24470Notify = .{
        // wire12 (client u8p.Mws) - cleared
        .F12 = passed,
        // wire13 (client u8p.Yxs) - new record
        .F13 = is_new_record,
        // wire14 (client u8p.E7_ on failure, Jxs.y7n otherwise) - stage id
        .F14 = stage_id,
        // wire8 (client u8p.Qxs) - clear time in seconds
        .F8 = pass_time,
        // wire4 (client u8p.vlc) - bag full
        .F4 = is_bag_full,
    };
    if (stage_id > 0) {
        notify.F3 = .{ .F1 = stage_id, .F2 = pass_time };
    }
    for (rewards) |item| {
        try notify.F2.append(alloc.arena, .{ .F1 = item.id, .F2 = item.count, .F3 = 0 });
    }
    try conn.push(alloc.gpa, io, notify);
}

// ---------------------------------------------------------------------------
// Session state
// ---------------------------------------------------------------------------

// The chosen stage and the wall clock of entry. Both are session-only: a clear
// is settled inside the run, so nothing needs to survive a reconnect (and a
// reconnect that lands back in 6090 simply re-enters without a stage id).
pub fn beginRun(dungeon_comp: *PlayerDungeonComponent, stage_id: i32, now_sec: i64) void {
    dungeon_comp.cyberpunk_stage_id = stage_id;
    dungeon_comp.cyberpunk_started_sec = now_sec;
    dungeon_comp.cyberpunk_result_sent = false;
    dungeon_comp.cyberpunk_expected_monsters = 0;
    dungeon_comp.cyberpunk_kills = 0;
}

// A clear is detected by counting kills, not by re-reading the scene: the
// corpse entities can be removed (despawn/destroy) before the next kill event,
// and re-entry stages nothing. `expected` comes from the spawn pass.
pub fn clearRun(dungeon_comp: *PlayerDungeonComponent) void {
    dungeon_comp.cyberpunk_stage_id = 0;
    dungeon_comp.cyberpunk_started_sec = 0;
    dungeon_comp.cyberpunk_result_sent = false;
    dungeon_comp.cyberpunk_expected_monsters = 0;
    dungeon_comp.cyberpunk_kills = 0;
}

pub fn activeStageId(dungeon_comp: *const PlayerDungeonComponent, scene_instance_id: i32, assets: *const Assets) i32 {
    if (dungeon_comp.cyberpunk_stage_id > 0) return dungeon_comp.cyberpunk_stage_id;
    // A reconnect lands in 6090 without a recorded stage. The row lookup cannot
    // tell the difficulties apart, so fall back to the lowest id of the
    // activity: it is the only difficulty a fresh player can enter anyway.
    const row = stageRowForInstance(assets, scene_instance_id) orelse return 0;
    if (row.ActivityId <= 0) return 0;
    var lowest: i32 = 0;
    for (assets.tables.edge_runner_lord_gym.items) |other| {
        if (other.ActivityId != row.ActivityId) continue;
        if (lowest == 0 or other.Id < lowest) lowest = other.Id;
    }
    return lowest;
}
