const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const Assets = @import("../../data/Assets.zig");
const Scene = @import("../Scene.zig");
const Connection = @import("../../network/Connection.zig");
const mem = @import("../../mem.zig");
const PlayerWorldComponent = @import("../component/player/PlayerWorldComponent.zig");
const PlayerBasicComponent = @import("../component/player/PlayerBasicComponent.zig");
const PlayerInventoryComponent = @import("../component/player/PlayerInventoryComponent.zig");
const PlayerEchoComponent = @import("../component/player/PlayerEchoComponent.zig");
const echo_growth = @import("echo_growth.zig");
const quest_spawn = @import("quest_spawn.zig");
const world_reward = @import("world_reward.zig");
const WorldState = @import("../../fs/WorldState.zig");
const file_util = @import("../../fs/file_util.zig");
const daily_progress = @import("daily_progress.zig");
const EchoDropRegistry = @import("../../fs/EchoDropRegistry.zig");
const MonsterCaptureComponent = @import("../component/entity/MonsterCaptureComponent.zig");
const sliceToArrayList = @import("../component/entity/EntityComponentStorage.zig").sliceToArrayList;

const FileSystem = common.FileSystem;
const log = std.log.scoped(.world);

const spawn_radius: f32 = 30_000;
const despawn_radius: f32 = 50_000;
const move_threshold: f32 = 8_000;
const tick_interval_ms: i64 = 2_000;

const max_monsters: usize = 40;
const max_collectibles: usize = 200;
const max_animals: usize = 80;
const max_npcs: usize = 50;
const max_destructibles: usize = 50;
const max_static_props: usize = 500;
const max_capture_entities: usize = 64;

const respawn_ms: i64 = 300_000;
const capture_entity_template_id: i32 = 14000056;
const capture_entity_template_blueprint: []const u8 = "VisionItem001";
const capture_entity_lifetime_ms: i64 = respawn_ms;

pub const Ctx = struct {
    scene: *Scene,
    world_comp: *PlayerWorldComponent,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    conn: *Connection,
    fs: *FileSystem,
    assets: *const Assets,
    alloc: mem.Alloc,
    io: std.Io,
    echo_comp: ?*PlayerEchoComponent = null,
};

const Candidate = struct {
    entry_index: u32,
    dist_sq: f32,
    in_sleep: bool,
    infrastructure: bool,
};

fn nowMs(io: std.Io) i64 {
    return (std.Io.Clock.awake).now(io).toMilliseconds();
}

fn nowSeconds(io: std.Io) i64 {
    return @divTrunc(nowMs(io), 1000);
}

fn playerLocation(ctx: Ctx) ?[3]f32 {
    for (ctx.scene.instance.players) |player| {
        if (player.id == ctx.world_comp.player_id) return player.location;
    }
    if (ctx.scene.instance.players.len > 0) return ctx.scene.instance.players[0].location;
    return null;
}

fn worldMapId(assets: *const Assets, instance_id: i32) ?i32 {
    const dungeon = assets.tables.instance_dungeon.getDataById(instance_id) orelse return null;
    if (dungeon.InstType != 1) return null;
    if (dungeon.MapConfigId != dungeon.Id) return null;
    return dungeon.MapConfigId;
}

fn distanceSq(a: [3]f32, b: [3]f32) f32 {
    const dx = a[0] - b[0];
    const dy = a[1] - b[1];
    const dz = a[2] - b[2];
    return dx * dx + dy * dy + dz * dz;
}

fn playerWorldLevel(basic_comp: *const PlayerBasicComponent) i32 {
    const cur = basic_comp.info.attributes.cur_world_level;
    if (cur > 0) return cur;
    const origin = basic_comp.info.attributes.origin_world_level;
    if (origin > 0) return origin;
    return 1;
}

fn plotBossEntry(assets: *const Assets, entry: *const @import("../../data/WorldIndex.zig").Entry) bool {
    const level_config = &assets.tables.level_entity_config.items[entry.level_index];
    const base_info = level_config.ComponentsData.BaseInfoComponent orelse return false;
    const category = base_info.Category orelse return false;
    const plot = category.EntityPlotBindingType orelse return false;
    return std.mem.eql(u8, plot, "BOSS");
}

fn sceneHasConfig(scene: *Scene, config_id: i32) bool {
    const slice = scene.entities.slice();
    for (slice.items(.config)) |config| {
        if (config.config_id == config_id) return true;
    }
    return false;
}

pub fn onSceneJoin(ctx: Ctx) !void {
    ctx.world_comp.resetSpawned();
    const center = playerLocation(ctx) orelse return;
    try refresh(ctx, center);
}

pub fn tick(ctx: Ctx) !void {
    const now = nowMs(ctx.io);
    ctx.world_comp.next_tick_ms = now + tick_interval_ms;
    pruneExpiredCaptures(ctx, now) catch |err| {
        log.warn("failed to prune capture entities: {t}", .{err});
    };

    const center = playerLocation(ctx) orelse return;
    if (ctx.world_comp.has_center) {
        const dx = center[0] - ctx.world_comp.last_center[0];
        const dy = center[1] - ctx.world_comp.last_center[1];
        if (dx * dx + dy * dy < move_threshold * move_threshold) return;
    }
    try refresh(ctx, center);
}

fn refresh(ctx: Ctx, center: [3]f32) !void {
    const map_id = worldMapId(ctx.assets, ctx.scene.instance_id) orelse return;

    ctx.world_comp.last_center = .{ center[0], center[1] };
    ctx.world_comp.has_center = true;
    ctx.world_comp.next_tick_ms = nowMs(ctx.io) + tick_interval_ms;

    try despawnFar(ctx, center);

    const now = nowMs(ctx.io);
    var prune_index = ctx.world_comp.spawned.items.len;
    while (prune_index > 0) {
        prune_index -= 1;
        const spawned = ctx.world_comp.spawned.items[prune_index];
        if (spawned.respawn_at_ms != 0 and spawned.respawn_at_ms <= now) {
            _ = ctx.world_comp.spawned.swapRemove(prune_index);
        }
    }

    var candidates: std.ArrayList(u32) = .empty;
    defer candidates.deinit(ctx.alloc.arena);
    try ctx.assets.world.collectNear(map_id, center[0], center[1], spawn_radius, &candidates, ctx.alloc.arena);
    if (candidates.items.len == 0) return;

    const sorted = try ctx.alloc.arena.alloc(Candidate, candidates.items.len);
    for (candidates.items, 0..) |entry_index, i| {
        const entry = &ctx.assets.world.entries[entry_index];
        const dx = entry.x - center[0];
        const dy = entry.y - center[1];
        const kind = ctx.assets.tables.blueprint_config.items[entry.blueprint_index].EntityType;
        const priority = kind == .Teleporter or kind == .Lift or kind == .Lift2 or kind == .SequenceLift;
        sorted[i] = .{ .infrastructure = priority, .entry_index = entry_index, .dist_sq = dx * dx + dy * dy, .in_sleep = entry.in_sleep };
    }
    std.mem.sort(Candidate, sorted, {}, struct {
        fn lessThan(_: void, a: Candidate, b: Candidate) bool {
            // Awake entities claim the per-kind caps first; sleep-flagged
            // story bosses still spawn when there is room.
            if (a.infrastructure != b.infrastructure) return a.infrastructure;
            if (a.in_sleep != b.in_sleep) return !a.in_sleep;
            return a.dist_sq < b.dist_sq;
        }
    }.lessThan);

    var monster_count: usize = 0;
    var collectible_count: usize = 0;
    var animal_count: usize = 0;
    var npc_count: usize = 0;
    var destructible_count: usize = 0;
    var static_prop_count: usize = 0;
    for (ctx.world_comp.spawned.items) |spawned| {
        if (spawned.respawn_at_ms != 0) continue;
        switch (spawned.kind) {
            .monster => monster_count += 1,
            .collectible => collectible_count += 1,
            .animal => animal_count += 1,
            .npc => npc_count += 1,
            .destructible => destructible_count += 1,
            .static_prop => static_prop_count += 1,
        }
    }

    var entity_pbs: std.ArrayList(pb.EntityPb) = .empty;
    defer entity_pbs.deinit(ctx.alloc.gpa);

    for (sorted) |candidate| {
        const entry = &ctx.assets.world.entries[candidate.entry_index];

        // InSleep=true marks an entity the story wakes on demand (93k rows,
        // 46k on the main world map alone). Ambient refresh runs only on world
        // maps (refresh() returns early unless worldMapId() qualifies), and must
        // not recreate a sleep-flagged NPC the story has not awakened; spawning
        // it here would show a character that should still be hidden or has
        // already been dismissed. Monsters keep their own plot handling below.
        if (entry.kind == .npc and entry.in_sleep) continue;
        const plot_boss = entry.kind == .monster and plotBossEntry(ctx.assets, entry);
        switch (entry.kind) {
            .monster => if (!plot_boss and monster_count >= max_monsters) continue,
            .collectible => if (collectible_count >= max_collectibles) continue,
            .animal => if (animal_count >= max_animals) continue,
            .npc => if (npc_count >= max_npcs) continue,
            .destructible => if (destructible_count >= max_destructibles) continue,
            .static_prop => if (!candidate.infrastructure and static_prop_count >= max_static_props) continue,
        }

        if (ctx.world_comp.findByConfig(@as(i64, entry.config_id)) != null) continue;
        if (sceneHasConfig(ctx.scene, entry.config_id)) continue;
        if (entry.persist_consumed and ctx.world_comp.isConsumed(map_id, @as(i64, entry.config_id))) continue;

        const level_config = &ctx.assets.tables.level_entity_config.items[entry.level_index];
        var entity_config = level_config.*;
        const template_config = ctx.assets.tables.template_config.items[entry.template_index];
        template_config.ComponentsData.mergeInto(&entity_config.ComponentsData);
        const blueprint_config = ctx.assets.tables.blueprint_config.items[entry.blueprint_index];

        const spawned_result = quest_spawn.spawnLevelEntityWithConfig(
            ctx.scene,
            ctx.fs,
            ctx.assets,
            ctx.conn,
            ctx.basic_comp,
            ctx.alloc,
            ctx.io,
            &entity_config,
            blueprint_config,
            template_config,
            .{ entry.x, entry.y, entry.z },
            .{ 0, 0, entry.yaw },
            false,
        ) catch |err| {
            log.warn("failed to spawn world entity {d}: {t}", .{ entry.config_id, err });
            continue;
        };
        const spawned = spawned_result orelse continue;

        // Resolved at index build time from the entity/template
        // VisionCaptureComponent, falling back to the MonsterInfo ->
        // MonsterHandBook bridge (most world monsters have no capture id on
        // their config).
        const capture_monster_id: i32 = entry.capture_monster_id;

        try ctx.world_comp.addSpawned(ctx.alloc.gpa, .{
            .net_id = spawned.entity.net_id,
            .config_id = @as(i64, entry.config_id),
            .reward_id = entry.reward_id,
            .map_id = map_id,
            .area_id = level_config.AreaId,
            .kind = entry.kind,
            .persist_consumed = entry.persist_consumed,
            .reward_expected = entry.reward_expected,
            .level_play_reward = entry.level_play_reward,
            .level_play_id = entry.level_play_id,
            .level_play_first_reward_id = entry.level_play_first_reward_id,
            .level_play_repeat_reward_id = entry.level_play_repeat_reward_id,
            .chest_fallback = entry.chest_fallback,
            .blueprint_type = level_config.BlueprintType,
            .capture_monster_id = capture_monster_id,
            .source_template_id = template_config.Id,
            .is_boss = entry.is_boss,
        });
        switch (entry.kind) {
            .monster => monster_count += 1,
            .collectible => collectible_count += 1,
            .animal => animal_count += 1,
            .npc => npc_count += 1,
            .destructible => destructible_count += 1,
            .static_prop => static_prop_count += 1,
        }

        const storage = ctx.scene.entities.get(spawned.entity.index);
        const entity_pb = try storage.entityToProto(spawned.entity.net_id, ctx.alloc, ctx.assets);
        if (candidate.infrastructure) {
            var single = [_]pb.EntityPb{entity_pb};
            try ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.EntityAddNotify{
                .EntityPbs = sliceToArrayList(pb.EntityPb, &single),
            });
        } else try entity_pbs.append(ctx.alloc.gpa, entity_pb);
    }

    if (entity_pbs.items.len != 0) {
        const chunk_size = 40;
        var offset: usize = 0;
        while (offset < entity_pbs.items.len) : (offset += chunk_size) {
            const end = @min(offset + chunk_size, entity_pbs.items.len);
            try ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.EntityAddNotify{
                .EntityPbs = sliceToArrayList(pb.EntityPb, entity_pbs.items[offset..end]),
            });
        }
        log.info("spawned {d} world entities around ({d:.0}, {d:.0})", .{
            entity_pbs.items.len,
            center[0],
            center[1],
        });
    }
}

fn despawnFar(ctx: Ctx, center: [3]f32) !void {
    var removed: std.ArrayList(pb.EntityRemoveInfo) = .empty;

    var i = ctx.world_comp.spawned.items.len;
    while (i > 0) {
        i -= 1;
        const spawned = ctx.world_comp.spawned.items[i];

        const index = ctx.scene.net_id_map.get(spawned.net_id) orelse {
            if (spawned.respawn_at_ms == 0) _ = ctx.world_comp.spawned.swapRemove(i);
            continue;
        };
        const position = ctx.scene.entities.items(.position)[index] orelse {
            if (spawned.respawn_at_ms == 0) _ = ctx.world_comp.spawned.swapRemove(i);
            continue;
        };
        if (distanceSq(position.location, center) <= despawn_radius * despawn_radius) continue;

        ctx.scene.remove(ctx.alloc.gpa, ctx.fs, spawned.net_id) catch |err| {
            log.warn("failed to despawn world entity {d}: {t}", .{ spawned.config_id, err });
            continue;
        };
        try removed.append(ctx.alloc.arena, .{ .EntityId = spawned.net_id });
        _ = ctx.world_comp.spawned.swapRemove(i);
    }

    var j = ctx.world_comp.capture_entities.items.len;
    while (j > 0) {
        j -= 1;
        const capture = ctx.world_comp.capture_entities.items[j];

        const index = ctx.scene.net_id_map.get(capture.net_id) orelse {
            _ = ctx.world_comp.capture_entities.swapRemove(j);
            continue;
        };
        const position = ctx.scene.entities.items(.position)[index] orelse {
            _ = ctx.world_comp.capture_entities.swapRemove(j);
            continue;
        };
        if (distanceSq(position.location, center) <= despawn_radius * despawn_radius) continue;

        ctx.scene.remove(ctx.alloc.gpa, ctx.fs, capture.net_id) catch |err| {
            log.warn("failed to despawn capture entity {d}: {t}", .{ capture.net_id, err });
            continue;
        };
        try removed.append(ctx.alloc.arena, .{ .EntityId = capture.net_id });
        _ = ctx.world_comp.capture_entities.swapRemove(j);
    }

    if (removed.items.len != 0) {
        try ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.EntityRemoveNotify{
            .IsRemove = true,
            .RemoveInfos = removed,
        });
    }
}

fn removeEntity(ctx: Ctx, net_id: i64) void {
    ctx.scene.remove(ctx.alloc.gpa, ctx.fs, net_id) catch |err| {
        log.warn("failed to remove world entity {d}: {t}", .{ net_id, err });
        return;
    };

    var infos: std.ArrayList(pb.EntityRemoveInfo) = .empty;
    infos.append(ctx.alloc.arena, .{ .EntityId = net_id }) catch return;
    ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.EntityRemoveNotify{
        .IsRemove = true,
        .RemoveInfos = infos,
    }) catch {};
}

fn removeTrackedCapture(ctx: Ctx, net_id: i64) void {
    for (ctx.world_comp.capture_entities.items, 0..) |entry, i| {
        if (entry.net_id == net_id) {
            _ = ctx.world_comp.capture_entities.swapRemove(i);
            return;
        }
    }
}

fn pruneExpiredCaptures(ctx: Ctx, now: i64) !void {
    var removed: std.ArrayList(pb.EntityRemoveInfo) = .empty;

    var i = ctx.world_comp.capture_entities.items.len;
    while (i > 0) {
        i -= 1;
        const capture = ctx.world_comp.capture_entities.items[i];
        if (capture.expire_at_ms == 0 or capture.expire_at_ms > now) continue;

        ctx.scene.remove(ctx.alloc.gpa, ctx.fs, capture.net_id) catch |err| {
            log.warn("failed to remove capture entity {d}: {t}", .{ capture.net_id, err });
            continue;
        };
        try removed.append(ctx.alloc.arena, .{ .EntityId = capture.net_id });
        _ = ctx.world_comp.capture_entities.swapRemove(i);
    }

    if (removed.items.len != 0) {
        try ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.EntityRemoveNotify{
            .IsRemove = true,
            .RemoveInfos = removed,
        });
    }
}

fn findTemplateByBlueprint(assets: *const Assets, blueprint_type: []const u8) ?Assets.DataTables.TemplateConfig {
    if (blueprint_type.len == 0) return null;
    var found: ?Assets.DataTables.TemplateConfig = null;
    for (assets.tables.template_config.items) |row| {
        if (std.mem.eql(u8, row.BlueprintType, blueprint_type)) found = row;
    }
    return found;
}

fn findCaptureEntityTemplate(assets: *const Assets) ?Assets.DataTables.TemplateConfig {
    if (assets.tables.template_config.getDataById(capture_entity_template_id)) |row| {
        if (std.mem.eql(u8, row.BlueprintType, capture_entity_template_blueprint)) return row;
    }
    return findTemplateByBlueprint(assets, capture_entity_template_blueprint);
}

pub fn scheduleCaptureRemoval(ctx: Ctx, net_id: i64, delay_ms: i64) void {
    const capture = ctx.world_comp.findCaptureByNet(net_id) orelse return;
    const deadline = nowMs(ctx.io) + @max(delay_ms, 0);
    if (capture.expire_at_ms == 0 or deadline < capture.expire_at_ms) {
        capture.expire_at_ms = deadline;
    }
}

// Scene 8 overrides the capture ID with 391090005, which has no PhantomItem.
// Monster037's template maps to 390077021 (skill 200001). This scripted drop
// uses no world drop roll and never consumes the player's pity counter.
pub fn ensureRocksteadyEcho(ctx: Ctx) void {
    for (ctx.world_comp.capture_entities.items) |entry| {
        if (entry.source_entity_id == 139800002 and ctx.scene.net_id_map.contains(entry.net_id)) return;
    }
    const pos = playerLocation(ctx) orelse return;
    spawnCaptureDrop(ctx, .{
        .net_id = 0, .config_id = 139800002, .reward_id = 0, .map_id = 8,
        .kind = .monster, .source_template_id = 1000078, .capture_monster_id = 390077021,
    }, pos, .{ 0, 0, 0 });
}

fn spawnCaptureDrop(ctx: Ctx, source: PlayerWorldComponent.Spawned, location: [3]f32, rotation: [3]f32) void {
    const monster_id = source.capture_monster_id;
    if (monster_id <= 0) return;
    const source_entity_id = std.math.cast(i32, source.config_id) orelse return;
    const source_template_id = source.source_template_id;
    if (source_template_id <= 0) return;

    // Bosses always drop their echo; normal monsters never did while the
    // calabash row was missing (nearly all world monsters fall here), so the
    // row only gates the flag now instead of the whole drop.
    const reward_row = ctx.assets.tables.calabash_develop_reward.getDataById(monster_id);
    if (reward_row) |row| {
        if (!row.AllowVision and !source.is_boss) return;
    } else if (!source.is_boss) {
        // Without a calabash row the capture path cannot identify the echo
        // reward, but the phantom item is still resolvable for the id.
        if (!echo_growth.captureHasPhantom(ctx.assets, monster_id)) return;
    }

    const capture_template = findCaptureEntityTemplate(ctx.assets) orelse {
        log.warn("capture entity template {s} is missing; echo drop for monster {d} skipped", .{
            capture_entity_template_blueprint,
            source.config_id,
        });
        return;
    };

    if (ctx.world_comp.capture_entities.items.len >= max_capture_entities) {
        pruneExpiredCaptures(ctx, nowMs(ctx.io)) catch {};
        if (ctx.world_comp.capture_entities.items.len >= max_capture_entities) {
            log.warn("capture entity limit reached; echo drop for monster {d} skipped", .{source.config_id});
            return;
        }
    }

    if (ctx.echo_comp) |echo_comp| {
        const outcome = echo_growth.rollCaptureDrop(
            ctx.alloc.gpa,
            ctx.assets,
            ctx.fs,
            ctx.io,
            echo_comp,
            monster_id,
            nowSeconds(ctx.io),
            source.is_boss,
        ) catch |err| {
            log.err("failed to roll capture drop for monster {d}: {t}", .{ monster_id, err });
            return;
        };
        if (outcome.state_changed) {
            echo_growth.pushState(ctx.conn, ctx.alloc, ctx.io, ctx.assets, echo_comp) catch |err| {
                log.warn("failed to push capture guarantee state: {t}", .{err});
            };
        }
        if (!outcome.drop) return;
    }

    var camp: i32 = 2;
    if (capture_template.ComponentsData.BaseInfoComponent) |base| {
        if (base.Camp) |value| camp = value;
    }
    const spawned_entity = ctx.scene.spawn(ctx.alloc.gpa, ctx.fs, .{
        Scene.Entity.ConfigComponent{
            .camp = camp,
            .config_id = capture_template.Id,
            .config_type = .template,
            .entity_type = .scene_item,
            .state = .default,
        },
        Scene.Entity.ActorVisibleMarker{},
        Scene.Entity.VisibleMarker{},
        Scene.Entity.PositionComponent{
            .location = location,
            .rotation = rotation,
        },
        Scene.Entity.FightBuffComponent{},
        MonsterCaptureComponent{
            .template_id = source_template_id,
            .entity_id = source_entity_id,
            .monster_id = monster_id,
        },
    }) catch |err| {
        log.warn("failed to spawn capture entity for monster {d}: {t}", .{ source.config_id, err });
        return;
    };

    EchoDropRegistry.record(ctx.alloc.gpa, ctx.fs, ctx.world_comp.player_id, .{
        .creature_data_id = spawned_entity.net_id,
        .instance_id = ctx.scene.instance_id,
        .monster_id = monster_id,
        .template_id = source_template_id,
        .entity_config_id = source_entity_id,
        .quality = 0,
    }) catch |err| {
        log.err("failed to record echo drop {d} for monster {d}: {t}", .{
            spawned_entity.net_id,
            source.config_id,
            err,
        });
        ctx.scene.remove(ctx.alloc.gpa, ctx.fs, spawned_entity.net_id) catch {};
        return;
    };

    ctx.world_comp.addCaptureEntity(ctx.alloc.gpa, .{
        .net_id = spawned_entity.net_id,
        .source_entity_id = source_entity_id,
        .monster_id = monster_id,
        .expire_at_ms = if (source_entity_id == 139800002) 0 else nowMs(ctx.io) + capture_entity_lifetime_ms,
    }) catch |err| {
        log.err("failed to track capture entity {d}: {t}", .{ spawned_entity.net_id, err });
        EchoDropRegistry.remove(ctx.alloc.gpa, ctx.fs, ctx.world_comp.player_id, spawned_entity.net_id) catch {};
        ctx.scene.remove(ctx.alloc.gpa, ctx.fs, spawned_entity.net_id) catch {};
        return;
    };

    const storage = ctx.scene.entities.get(spawned_entity.index);
    const entity_pb = storage.entityToProto(spawned_entity.net_id, ctx.alloc, ctx.assets) catch |err| {
        log.err("failed to build capture entity proto {d}: {t}", .{ spawned_entity.net_id, err });
        removeTrackedCapture(ctx, spawned_entity.net_id);
        EchoDropRegistry.remove(ctx.alloc.gpa, ctx.fs, ctx.world_comp.player_id, spawned_entity.net_id) catch {};
        ctx.scene.remove(ctx.alloc.gpa, ctx.fs, spawned_entity.net_id) catch {};
        return;
    };

    var entity_pbs: [1]pb.EntityPb = .{entity_pb};
    ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.EntityAddNotify{
        .EntityPbs = sliceToArrayList(pb.EntityPb, entity_pbs[0..]),
    }) catch |err| {
        log.err("failed to push capture entity {d}: {t}", .{ spawned_entity.net_id, err });
        removeTrackedCapture(ctx, spawned_entity.net_id);
        EchoDropRegistry.remove(ctx.alloc.gpa, ctx.fs, ctx.world_comp.player_id, spawned_entity.net_id) catch {};
        ctx.scene.remove(ctx.alloc.gpa, ctx.fs, spawned_entity.net_id) catch {};
        return;
    };

    log.info("spawned capture entity {d} for monster {d} (config {d})", .{
        spawned_entity.net_id,
        monster_id,
        source.config_id,
    });
}

fn findSpawnedIndex(ctx: Ctx, entity_id: i64) ?usize {
    for (ctx.world_comp.spawned.items, 0..) |spawned, i| {
        if (spawned.net_id == entity_id) return i;
    }
    for (ctx.world_comp.spawned.items, 0..) |spawned, i| {
        if (spawned.config_id == entity_id) return i;
    }
    return null;
}

const LevelPlayRewardChoice = struct {
    level_play_id: i32 = 0,
    reward_id: i32 = 0,
    first_claim: bool = false,
};

fn selectLevelPlayReward(ctx: Ctx, spawned: PlayerWorldComponent.Spawned) LevelPlayRewardChoice {
    if (!spawned.level_play_reward or spawned.level_play_id <= 0) return .{};
    const first_claimed = ctx.world_comp.levelPlayClaimed(spawned.level_play_id);
    if (!first_claimed) {
        if (spawned.level_play_first_reward_id != 0) {
            return .{
                .level_play_id = spawned.level_play_id,
                .reward_id = spawned.level_play_first_reward_id,
                .first_claim = true,
            };
        }
        if (spawned.level_play_repeat_reward_id != 0) {
            return .{
                .level_play_id = spawned.level_play_id,
                .reward_id = spawned.level_play_repeat_reward_id,
            };
        }
        return .{ .level_play_id = spawned.level_play_id, .reward_id = spawned.reward_id };
    }
    if (spawned.level_play_repeat_reward_id != 0) {
        return .{
            .level_play_id = spawned.level_play_id,
            .reward_id = spawned.level_play_repeat_reward_id,
        };
    }
    return .{ .level_play_id = spawned.level_play_id, .reward_id = 0 };
}

const StagedConsumed = struct {
    save: ?FileSystem.Save = null,
    pending: ?[]WorldState.Consumed = null,
};

fn prepareConsumedWorldSave(
    ctx: Ctx,
    map_id: i32,
    entity_id: i64,
) !StagedConsumed {
    if (ctx.world_comp.isConsumed(map_id, entity_id)) return .{};
    const old = ctx.world_comp.info.consumed;
    const next = try ctx.alloc.gpa.alloc(WorldState.Consumed, old.len + 1);
    errdefer ctx.alloc.gpa.free(next);
    @memcpy(next[0..old.len], old);
    next[old.len] = .{ .map_id = map_id, .entity_id = entity_id };
    var view = ctx.world_comp.info;
    view.consumed = next;
    const save: FileSystem.Save = .{
        .path = try std.fmt.allocPrint(ctx.alloc.arena, "player/{d}/{s}", .{ ctx.world_comp.player_id, WorldState.data_path }),
        .content = try file_util.serializeZon(ctx.alloc.arena, view),
    };
    return .{ .save = save, .pending = next };
}

fn commitConsumedWorld(ctx: Ctx, pending: ?[]WorldState.Consumed) void {
    const next = pending orelse return;
    if (ctx.world_comp.info.consumed.len != 0) ctx.alloc.gpa.free(ctx.world_comp.info.consumed);
    ctx.world_comp.info.consumed = next;
}

fn grantSpawnedReward(ctx: Ctx, spawned: PlayerWorldComponent.Spawned, granted_reward_id: i32) !void {
    const reward_id = if (granted_reward_id != 0) granted_reward_id else spawned.reward_id;
    const staged: StagedConsumed = if (spawned.persist_consumed)
        try prepareConsumedWorldSave(ctx, spawned.map_id, spawned.config_id)
    else
        .{};
    var committed = false;
    defer if (!committed) {
        if (staged.pending) |p| ctx.alloc.gpa.free(p);
    };

    var granted = false;
    if (reward_id != 0) {
        if (spawned.level_play_reward) {
            try world_reward.grantExchangeRewardWithSave(
                ctx.fs,
                ctx.conn,
                ctx.io,
                ctx.alloc,
                ctx.assets,
                ctx.inventory_comp,
                ctx.basic_comp,
                reward_id,
                playerWorldLevel(ctx.basic_comp),
                staged.save,
            );
            granted = true;
        } else if (world_reward.hasResolvableSource(ctx.assets, reward_id)) {
            try world_reward.grantRewardWithSave(
                ctx.fs,
                ctx.conn,
                ctx.io,
                ctx.alloc,
                ctx.assets,
                ctx.inventory_comp,
                ctx.basic_comp,
                reward_id,
                staged.save,
            );
            granted = true;
        } else if (spawned.chest_fallback != .none) {
            try world_reward.grantChestFallbackWithSave(
                ctx.fs,
                ctx.conn,
                ctx.io,
                ctx.alloc,
                ctx.assets,
                ctx.inventory_comp,
                ctx.basic_comp,
                spawned.chest_fallback,
                staged.save,
            );
            granted = true;
        } else if (spawned.reward_expected) {
            log.warn(
                "world entity {d} reward {d} has no resolvable drop_package row; drop skipped",
                .{ spawned.config_id, reward_id },
            );
        }
    } else if (spawned.chest_fallback != .none) {
        try world_reward.grantChestFallbackWithSave(
            ctx.fs,
            ctx.conn,
            ctx.io,
            ctx.alloc,
            ctx.assets,
            ctx.inventory_comp,
            ctx.basic_comp,
            spawned.chest_fallback,
            staged.save,
        );
        granted = true;
    }

    if (staged.save) |save| {
        if (!granted) try ctx.fs.writeRewards(&.{save});
    }
    commitConsumedWorld(ctx, staged.pending);
    committed = true;
}

fn consumeSpawned(ctx: Ctx, entity_id: i64, kinds: []const PlayerWorldComponent.Kind) bool {
    const index = findSpawnedIndex(ctx, entity_id) orelse return false;
    const spawned = ctx.world_comp.spawned.items[index];
    if (spawned.respawn_at_ms != 0) return false;

    var kind_allowed = false;
    for (kinds) |kind| {
        if (kind == spawned.kind) kind_allowed = true;
    }
    if (!kind_allowed) return false;

    var chosen_reward_id: i32 = spawned.reward_id;
    var level_play_choice: LevelPlayRewardChoice = .{};
    if (spawned.persist_consumed) {
        var resolved: std.ArrayList(world_reward.Item) = .empty;
        defer resolved.deinit(ctx.alloc.arena);
        if (spawned.level_play_reward) {
            level_play_choice = selectLevelPlayReward(ctx, spawned);
            chosen_reward_id = level_play_choice.reward_id;
            if (chosen_reward_id == 0) {
                log.warn(
                    "level play {d} reward entity {d} has no remaining reward; leaving it unconsumed",
                    .{ spawned.level_play_id, spawned.config_id },
                );
                return false;
            }
            world_reward.resolveExchangeReward(
                ctx.assets,
                chosen_reward_id,
                playerWorldLevel(ctx.basic_comp),
                &resolved,
                ctx.alloc.arena,
            ) catch |err| {
                log.err(
                    "failed to resolve level play reward {d} for entity {d}: {t}",
                    .{ chosen_reward_id, spawned.config_id, err },
                );
                return false;
            };
        } else {
            if (world_reward.hasResolvableSource(ctx.assets, spawned.reward_id)) {
                world_reward.resolveRewardAtWorldLevel(
                    ctx.assets,
                    spawned.reward_id,
                    playerWorldLevel(ctx.basic_comp),
                    &resolved,
                    ctx.alloc.arena,
                ) catch |err| {
                    log.err(
                        "failed to resolve reward {d} for one-time world entity {d}: {t}",
                        .{ spawned.reward_id, spawned.config_id, err },
                    );
                    return false;
                };
            }
            if (resolved.items.len == 0 and spawned.chest_fallback != .none) {
                world_reward.resolveChestFallback(spawned.chest_fallback, &resolved, ctx.alloc.arena) catch |err| {
                    log.err(
                        "failed to resolve chest fallback for one-time world entity {d}: {t}",
                        .{ spawned.config_id, err },
                    );
                    return false;
                };
            }
            // An empty-preview reward row (phantom chests, 虹光 interactables,
            // flag drops) has no items to pay, but refusing the consume left
            // the box unopenable and its area percent stuck. Consume it and
            // record progress; the client still plays the open.
            if (resolved.items.len == 0 and spawned.reward_expected) {
                log.warn(
                    "one-time world entity {d} reward {d} resolves to no items; consuming anyway",
                    .{ spawned.config_id, spawned.reward_id },
                );
            }
        }
    }

    if (level_play_choice.level_play_id > 0) {
        const now_sec = nowSeconds(ctx.io);
        if (ctx.world_comp.markLevelPlayClaim(ctx.alloc.gpa, level_play_choice.level_play_id, now_sec)) |claim| {
            ctx.world_comp.save(ctx.fs, ctx.alloc.arena) catch |err| {
                log.err("failed to save level play ledger: {t}", .{err});
            };
            var infos: std.ArrayList(pb.LevelPlayInfo) = .empty;
            infos.append(ctx.alloc.arena, .{
                .Id = spawned.level_play_id,
                .IsFirst = claim.first_claimed,
                .State = 2,
                .UpdateTime = now_sec,
                .GetRewardCount = claim.claim_count,
            }) catch {};
            ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.LevelPlayInfoNotify{ .LevelPlayInfo = infos }) catch |err| {
                log.warn("failed to push level play info after claim: {t}", .{err});
            };
            ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.LevelPlayStateNotify{
                .Id = spawned.level_play_id,
                .CompleteNumber = claim.claim_count,
                .State = 3,
            }) catch |err| {
                log.warn("failed to push level play state after claim: {t}", .{err});
            };
        } else |err| {
            log.err("failed to record level play claim {d}: {t}", .{ level_play_choice.level_play_id, err });
            return false;
        }
    }

    grantSpawnedReward(ctx, spawned, chosen_reward_id) catch |err| {
        log.err("failed to grant world reward {d}: {t}", .{ chosen_reward_id, err });
    };
    switch (spawned.kind) {
        .collectible => daily_progress.bump(.{
            .gpa = ctx.alloc.gpa,
            .arena = ctx.alloc.arena,
            .fs = ctx.fs,
            .player_id = ctx.basic_comp.player_id,
        }, if (isTreasureBlueprint(spawned.blueprint_type)) .chest else .collect, 1),
        .destructible => daily_progress.bump(.{
            .gpa = ctx.alloc.gpa,
            .arena = ctx.alloc.arena,
            .fs = ctx.fs,
            .player_id = ctx.basic_comp.player_id,
        }, .collect, 1),
        else => {},
    }
    removeEntity(ctx, spawned.net_id);
    if (spawned.persist_consumed) {
        _ = ctx.world_comp.spawned.swapRemove(index);
    } else {
        ctx.world_comp.spawned.items[index].respawn_at_ms = nowMs(ctx.io) + respawn_ms;
    }
    return true;
}

pub const CollectOutcome = enum {
    not_managed,
    consumed,
    rejected,
};

fn isTreasureBlueprint(blueprint_type: []const u8) bool {
    return std.mem.indexOf(u8, blueprint_type, "Treasure") != null or
        std.mem.indexOf(u8, blueprint_type, "Chest") != null;
}

pub fn collectEntity(ctx: Ctx, entity_id: i64) CollectOutcome {
    const index = findSpawnedIndex(ctx, entity_id) orelse return .not_managed;
    _ = index;
    if (consumeSpawned(ctx, entity_id, &.{ .collectible, .destructible })) return .consumed;
    return .rejected;
}

pub fn onInteractOption(ctx: Ctx, entity_id: i64, option_index: i32) bool {

    if (findSpawnedIndex(ctx, entity_id)) |index| {
        const spawned = ctx.world_comp.spawned.items[index];
        if (spawned.level_play_reward and option_index != 0) return false;
    }
    return consumeSpawned(ctx, entity_id, &.{ .collectible, .destructible });
}

pub fn onInteract(ctx: Ctx, entity_id: i64) bool {
    return onInteractOption(ctx, entity_id, 0);
}

pub fn onTreasureBox(ctx: Ctx, entity_id: i64) bool {
    return consumeSpawned(ctx, entity_id, &.{ .collectible, .destructible });
}

// The interactive level-play reward entity (a bound chest the client identifies
// by its own id) pays only when it is actually a spawned level-play reward;
// any other entity id is refused so a stray report cannot mint loot.
pub fn onLevelPlayReward(ctx: Ctx, entity_id: i64) bool {
    const index = findSpawnedIndex(ctx, entity_id) orelse return false;
    if (!ctx.world_comp.spawned.items[index].level_play_reward) return false;
    return consumeSpawned(ctx, entity_id, &.{ .collectible });
}

pub fn onAnimalDrop(ctx: Ctx, entity_id: i64) bool {
    return consumeSpawned(ctx, entity_id, &.{ .animal, .monster });
}

pub fn grantEntityRewardFallback(ctx: Ctx, entity_id: i64) !bool {
    const map_id = ctx.scene.instance_id;
    if (ctx.world_comp.isConsumed(map_id, entity_id)) return true;

    const info = world_reward.findEntityReward(ctx.assets, map_id, entity_id) orelse return false;
    if (info.reward_id == 0 or !world_reward.hasResolvableSource(ctx.assets, info.reward_id)) return false;

    const staged = try prepareConsumedWorldSave(ctx, map_id, entity_id);
    var committed = false;
    defer if (!committed) {
        if (staged.pending) |p| ctx.alloc.gpa.free(p);
    };

    try world_reward.grantRewardWithSave(
        ctx.fs,
        ctx.conn,
        ctx.io,
        ctx.alloc,
        ctx.assets,
        ctx.inventory_comp,
        ctx.basic_comp,
        info.reward_id,
        staged.save,
    );
    commitConsumedWorld(ctx, staged.pending);
    committed = true;
    log.info("granted entity reward {d} for entity {d}", .{ info.reward_id, entity_id });
    return true;
}

pub fn onEntityDead(ctx: Ctx, net_id: i64) void {
    const index = findSpawnedIndex(ctx, net_id) orelse return;
    const spawned = ctx.world_comp.spawned.items[index];
    if (spawned.kind != .monster) return;
    if (spawned.respawn_at_ms != 0) return;

    var capture_location: ?[3]f32 = null;
    var capture_rotation: [3]f32 = .{ 0, 0, 0 };
    if (ctx.scene.net_id_map.get(spawned.net_id)) |scene_index| {
        if (ctx.scene.entities.items(.position)[scene_index]) |pos| {
            capture_location = pos.location;
            capture_rotation = pos.rotation;
        }
    }

    grantSpawnedReward(ctx, spawned, spawned.reward_id) catch |err| {
        log.err("failed to grant monster reward {d}: {t}", .{ spawned.reward_id, err });
    };
    removeEntity(ctx, spawned.net_id);
    ctx.world_comp.spawned.items[index].respawn_at_ms = nowMs(ctx.io) + respawn_ms;

    if (capture_location) |location| {
        spawnCaptureDrop(ctx, spawned, location, capture_rotation);
    }
}
