const std = @import("std");
const pb = @import("proto").pb;
const mem = @import("../../mem.zig");
const Scene = @import("../Scene.zig");
const Entity = Scene.Entity;
const Assets = @import("../../data/Assets.zig");
const FileSystem = @import("common").FileSystem;
const Connection = @import("../../network/Connection.zig");
const PlayerBasicComponent = @import("../component/player/PlayerBasicComponent.zig");
const entity_attributes = @import("entity_attributes.zig");
const gameplay_tags = @import("gameplay_tags.zig");
const ConfigComponent = @import("../component/entity/ConfigComponent.zig");

const LevelEntityConfig = Assets.DataTables.LevelEntityConfig;
const BlueprintConfig = Assets.DataTables.BlueprintConfig;
const TemplateConfig = Assets.DataTables.TemplateConfig;
const Components = @import("../../data/tables/entity_components/Components.zig");
const BaseInfo = @import("../../data/tables/entity_components/BaseInfo.zig");
const EntityLogic = @FieldType(BlueprintConfig, "EntityLogic");

const EntitySpawnBase = struct {
    config_type: ConfigComponent.ConfigType,
    entity_type: ConfigComponent.EntityType,
    entity_state: ConfigComponent.EntityState,
};

fn spawnBaseFromLogic(entity_logic: EntityLogic) ?EntitySpawnBase {
    return switch (entity_logic) {
        .Item => .{ .config_type = .level, .entity_type = .scene_item, .entity_state = .default },
        .Animal => .{ .config_type = .level, .entity_type = .animal, .entity_state = .default },
        .Monster => .{ .config_type = .level, .entity_type = .monster, .entity_state = .born },
        .Vehicle => .{ .config_type = .level, .entity_type = .vehicle, .entity_state = .default },
        .Npc => .{ .config_type = .level, .entity_type = .npc, .entity_state = .default },
        .Vision => .{ .config_type = .level, .entity_type = .vision, .entity_state = .default },
        .ClientOnly => .{ .config_type = .level, .entity_type = .client_only, .entity_state = .default },
        .Custom => .{ .config_type = .level, .entity_type = .custom, .entity_state = .default },
        .ServerOnly, .SimpleCombat => null,
    };
}

fn useAiRuntime(entity_type: ConfigComponent.EntityType) bool {
    return switch (entity_type) {
        .animal, .monster, .npc, .vision => true,
        else => false,
    };
}

fn findBlueprintConfig(assets: *const Assets, blueprint_type: []const u8) ?BlueprintConfig {
    if (assets.blueprint_by_type.get(blueprint_type)) |idx| {
        return assets.tables.blueprint_config.items[idx];
    }
    return null;
}

fn findTemplateConfig(assets: *const Assets, blueprint_type: []const u8) ?TemplateConfig {
    if (assets.template_by_type.get(blueprint_type)) |idx| {
        return assets.tables.template_config.items[idx];
    }
    return null;
}

fn selectEntityConfig(assets: *const Assets, entity_id: i64, map_id: i32) ?SpawnConfig {
    // EntityId is only unique within one map: 17,317 ids carry rows in more
    // than one map (310000001 is a Sundering Yuanwu in 68 and a Bailian slot in
    // 2502). Handing back another map's row spawns the wrong character at
    // another map's coordinates, so a miss is the safer answer -- the caller
    // logs it and the clip simply has one fewer prop.
    if (map_id == 4021 and entity_id >= 1901000000 and entity_id < 1901000100) {
        for (assets.prefab_monsters) |cfg| {
            if (cfg.EntityId != entity_id or cfg.MapId != map_id) continue;
            const blueprint_config = findBlueprintConfig(assets, cfg.BlueprintType) orelse continue;
            var template_config = findTemplateConfig(assets, cfg.BlueprintType) orelse continue;
            var entity_config = cfg;
            template_config.ComponentsData.mergeInto(&entity_config.ComponentsData);
            return .{
                .entity_config = entity_config,
                .blueprint_config = blueprint_config,
                .template_config = template_config,
            };
        }
        return null;
    }

    const idx = assets.lec_by_map_entity.get(.{ .map_id = map_id, .entity_id = entity_id }) orelse return null;
    const cfg = assets.tables.level_entity_config.items[idx];
    const blueprint_config = findBlueprintConfig(assets, cfg.BlueprintType) orelse return null;
    var template_config = findTemplateConfig(assets, cfg.BlueprintType) orelse return null;
    var entity_config = cfg;
    template_config.ComponentsData.mergeInto(&entity_config.ComponentsData);

    return .{
        .entity_config = entity_config,
        .blueprint_config = blueprint_config,
        .template_config = template_config,
    };
}

const SpawnConfig = struct {
    entity_config: LevelEntityConfig,
    blueprint_config: BlueprintConfig,
    template_config: TemplateConfig,
};

pub fn findMergedEntityConfig(assets: *const Assets, entity_id: i64, map_id: i32) ?LevelEntityConfig {
    const selected = selectEntityConfig(assets, entity_id, map_id) orelse return null;
    return selected.entity_config;
}

// The 底座 that authored this ElementalBoxDefine core on this map. Mirrors
// quest_runner.boxHolderConfigId, kept here so story/nucleus helpers that only
// know the box id can find the entity without importing quest_runner.
pub fn findFoundationByBoxId(assets: *const Assets, map_id: i32, box_id: i32) ?LevelEntityConfig {
    if (box_id <= 0) return null;
    var it = assets.lec_by_map_entity.iterator();
    while (it.next()) |entry| {
        if (entry.key_ptr.*.map_id != map_id) continue;
        const row = assets.tables.level_entity_config.items[entry.value_ptr.*];
        const foundation = row.ComponentsData.ElementalBoxFoundationComponent orelse continue;
        if (foundation.InitialActiveElementalBoxId == box_id) return findMergedEntityConfig(assets, row.EntityId, map_id);
    }
    return null;
}

fn templateCamp(template_config: *const TemplateConfig) ?i32 {
    if (template_config.ComponentsData.BaseInfoComponent) |base_info| return base_info.Camp;
    return null;
}

fn spawnCamp(base_info: BaseInfo, template_config: *const TemplateConfig, spawn_base: EntitySpawnBase) i32 {
    const base_camp = base_info.Camp;
    const tpl_camp = templateCamp(template_config);

    if (spawn_base.entity_type == .monster) {
        if (tpl_camp) |camp| {
            if (base_camp == null or base_camp.? == 0 or base_camp.? == 2) return camp;
        }
    }

    return base_camp orelse tpl_camp orelse 0;
}

fn transitionHasTag(transition: Assets.DataTables.AiStateMachineConfig.StateMachineTransition, tag_id: i32) bool {
    for (transition.Conditions) |condition| {
        if (condition.CondTag) |tag| {
            if (tag.TagId == tag_id) return true;
        }
    }
    return false;
}

fn initialTagComponent(
    components: *const Components,
    tag_remaps: *const Assets.DataTables.GameplayTagRemapTable,
    repeat_boss_startup: bool,
    gpa: std.mem.Allocator,
) !Entity.TagComponent {
    var result: Entity.TagComponent = .{};
    errdefer result.deinit(gpa);

    const monster = components.MonsterComponent orelse return result;
    const startup_tags = monster.InitGasTag orelse return result;
    for (startup_tags) |tag_name| {
        var tag_id = try gameplay_tags.idFromName(tag_remaps, tag_name);
        if (tag_id == 0) continue;
        if (repeat_boss_startup and tag_id == repeat_boss_tag_id) tag_id = repeat_boss_tag_id;
        _ = try result.adjustGameplayTagCount(gpa, tag_id, 1);
    }

    return result;
}

const repeat_boss_tag_id = 1639442014;
const story_boss_tag_id = -1276461747;

fn useRepeatBossStartup(ai_id: ?i32, assets: *const Assets) bool {
    const id = ai_id orelse return false;
    const ai_base = assets.tables.ai_base.getDataById(id) orelse return false;
    const config = assets.tables.ai_state_machine_config.getDataById(ai_base.StateMachine) orelse return false;

    for (config.StateMachineJson.Nodes) |node| {
        for (node.Transitions) |repeat_transition| {
            if (!transitionHasTag(repeat_transition, repeat_boss_tag_id)) continue;

            for (node.Transitions) |story_transition| {
                if (story_transition.From == repeat_transition.From and
                    transitionHasTag(story_transition, story_boss_tag_id)) return true;
            }
        }
    }

    return false;
}

fn parseOptionalInt(value: ?std.json.Value) i32 {
    const raw = value orelse return 0;
    return switch (raw) {
        .integer => |v| std.math.cast(i32, v) orelse 0,
        .float => |v| if (std.math.isFinite(v) and v >= @as(f64, @floatFromInt(std.math.minInt(i32))) and v <= @as(f64, @floatFromInt(std.math.maxInt(i32)))) @as(i32, @intFromFloat(v)) else 0,
        .number_string => |v| std.fmt.parseInt(i32, v, 10) catch 0,
        .string => |v| std.fmt.parseInt(i32, v, 10) catch 0,
        else => 0,
    };
}

pub const SpawnResult = struct {
    entity: Entity,
    map_id: i32,
};

// CheckVehicleCondition compares a string VehicleType. The client's
// VehicleInfoDefines.ConvertToVehicleTypeInt defines the ten kinds; the
// authored config Name/BlueprintType is the only place the server can read
// which kind a scene entity is.
pub fn vehicleKind(config: *const LevelEntityConfig) []const u8 {
    const name: []const u8 = if (config.Name == .string) config.Name.string else "";
    const bp = config.BlueprintType;
    if (containsAny(name, bp, &.{ "Motorcycle", "摩托" })) return "Motorcycle";
    if (containsAny(name, bp, &.{"木牛流马"})) return "WoodenOxenAndFlowingHorses";
    if (containsAny(name, bp, &.{"缆车"})) return "CableCar";
    if (containsAny(name, bp, &.{"Thunderbird", "雷鸟"})) return "Thunderbird";
    if (containsAny(name, bp, &.{"声骸车", "共乘车"})) return "SceneItemAutoMoveVehicle";
    if (containsAny(name, bp, &.{ "FishingBoat", "渔船", "钓鱼船" })) return "FishingBoat";
    if (containsAny(name, bp, &.{ "Cyberpunk", "赛博朋克" })) return "CyberpunkShareEmptyVehicle";
    if (containsAny(name, bp, &.{"CoBathing"})) return "CoBathingEmptyVehicle";
    if (containsAny(name, bp, &.{ "Gongduola", "贡多拉" })) return "Gongduola";
    return "";
}

fn containsAny(a: []const u8, b: []const u8, needles: []const []const u8) bool {
    for (needles) |needle| {
        if (std.mem.indexOf(u8, a, needle) != null) return true;
        if (std.mem.indexOf(u8, b, needle) != null) return true;
    }
    return false;
}

// Instances whose MapConfigId != Id (e.g. story instance 1548 uses world map
// 8) store their LevelEntityConfig rows under MapConfigId, not under the
// instance id -- but only when they hold none of their own. 36 shipped
// instances hold rows under their OWN id and also redirect (8003 -> 8002, 1613
// -> 916, 8210 -> 8101); those are the authored home and must resolve to
// themselves, not to the parent map.
//
// Nor is jumping to the end of the chain right: 1617/1620/1621/1622/1623/1630
// chain 1617 -> 1613 -> 916, and their story gates resolve against 1613's 907
// rows, not 916's 248 different ones.
//
// Rule: own rows win; otherwise follow MapConfigId and stop at the first map
// that actually holds rows (17 -> 9 -> 8, since 9 holds none and 8 holds
// 129,537). Measured over all 2407 shipped instances this loses no rows at
// the map any caller would otherwise have used.
pub fn resolveMapId(assets: *const Assets, instance_id: i32) i32 {
    if (mapHasEntityRows(assets, instance_id)) return instance_id;
    var current = instance_id;
    var hops: usize = 0;
    while (hops < 8) : (hops += 1) {
        const dungeon = assets.tables.instance_dungeon.getDataById(current) orelse return current;
        if (dungeon.MapConfigId <= 0 or dungeon.MapConfigId == current) return current;
        current = dungeon.MapConfigId;
        if (mapHasEntityRows(assets, current)) return current;
    }
    return current;
}

/// O(1) per-map row presence (Assets builds maps_with_lec once at load).
/// resolveMapId runs once per spawn and level_play_range asks it every 2 s, so
/// a linear scan over 237,847 rows is not acceptable.
fn mapHasEntityRows(assets: *const Assets, map_id: i32) bool {
    return assets.maps_with_lec.contains(map_id);
}

pub fn spawnQuestEntity(
    scene: *Scene,
    fs: *FileSystem,
    assets: *const Assets,
    conn: *Connection,
    basic_comp: *const PlayerBasicComponent,
    alloc: mem.Alloc,
    io: std.Io,
    entity_id: i64,
) !?SpawnResult {
    return spawnQuestEntityAt(scene, fs, assets, conn, basic_comp, alloc, io, entity_id, null);
}

pub fn spawnQuestEntityAt(
    scene: *Scene,
    fs: *FileSystem,
    assets: *const Assets,
    conn: *Connection,
    basic_comp: *const PlayerBasicComponent,
    alloc: mem.Alloc,
    io: std.Io,
    entity_id: i64,
    spawn_pos: ?[3]f32,
) !?SpawnResult {
    const log = std.log.scoped(.quest_spawn);

    const map_id = resolveMapId(assets, scene.instance_id);
    const selected = selectEntityConfig(assets, entity_id, map_id) orelse {
        log.warn("quest entity {d} has no level config in map {d}", .{ entity_id, map_id });
        return null;
    };

    // LevelEntityConfig.Transform is [position, rotation, scale]; positions are
    // authored in centimetres, so divide by the row's scale (100 unless the row
    // says otherwise). Without this a quest-spawned boss lands on top of the
    // player instead of where the level actually placed it.
    var location: [3]f32 = .{ 0, 0, 0 };
    var rotation: [3]f32 = .{ 0, 0, 0 };
    if (selected.entity_config.Transform.len >= 3) {
        const position = selected.entity_config.Transform[0];
        const rotator = selected.entity_config.Transform[1];
        const scale = selected.entity_config.Transform[2];
        const sx = if (scale.X != 0) scale.X else 100.0;
        const sy = if (scale.Y != 0) scale.Y else 100.0;
        const sz = if (scale.Z != 0) scale.Z else 100.0;
        location = .{ position.X / sx, position.Y / sy, position.Z / sz };
        // Rotator components are authored ×100 like the position, matching
        // WorldIndex (yaw = rotation.Z / 100).
        rotation = .{ rotator.X / 100.0, rotator.Y / 100.0, rotator.Z / 100.0 };
    } else if (scene.instance.players.len > 0) {
        location = scene.instance.players[0].location;
        rotation = scene.instance.players[0].rotation;
    }

    return spawnLevelEntityWithConfig(
        scene,
        fs,
        assets,
        conn,
        basic_comp,
        alloc,
        io,
        &selected.entity_config,
        selected.blueprint_config,
        selected.template_config,
        spawn_pos orelse location,
        rotation,
        true,
    );
}

pub fn spawnLevelEntityWithConfig(
    scene: *Scene,
    fs: *FileSystem,
    assets: *const Assets,
    conn: *Connection,
    basic_comp: *const PlayerBasicComponent,
    alloc: mem.Alloc,
    io: std.Io,
    entity_config: *const LevelEntityConfig,
    blueprint_config: BlueprintConfig,
    template_config: TemplateConfig,
    location: [3]f32,
    rotation: [3]f32,
    push_notify: bool,
) !?SpawnResult {
    const log = std.log.scoped(.world_spawn);

    const spawn_base = spawnBaseFromLogic(blueprint_config.EntityLogic) orelse return null;

    // Most of the entity definition lives only on the TemplateConfig row: 68k
    // level rows carry no BaseInfoComponent, 54k no AiComponent, 29k no
    // AttributeComponent, and nearly all no ModelComponent. Merging the
    // template into the level row must happen BEFORE any component is read,
    // otherwise those rows are rejected outright or spawn inert.
    var merged = entity_config.*;
    template_config.ComponentsData.mergeInto(&merged.ComponentsData);

    const base_info = merged.ComponentsData.BaseInfoComponent orelse {
        log.warn("level entity {d} has no base info on either layer", .{entity_config.EntityId});
        return null;
    };

    const components_data = merged.ComponentsData;
    const ai_comp = components_data.AiComponent;
    const ai_id = if (ai_comp) |comp| comp.AiId else null;
    const repeat_boss_startup = useRepeatBossStartup(ai_id, assets);
    const weapon_id = if (ai_comp) |comp| parseOptionalInt(comp.WeaponId) else 0;
    const final_camp = spawnCamp(base_info, &template_config, spawn_base);
    const model_id = if (components_data.ModelComponent) |model| model.ModelType.ModelId else 0;

    const use_ai_runtime = useAiRuntime(spawn_base.entity_type);
    var fsm_component: ?Entity.FsmComponent = null;
    var attribute_component: ?Entity.AttributeComponent = null;
    var tag_component: ?Entity.TagComponent = null;
    var part_component: ?Entity.PartComponent = null;
    var state_tag_component: ?Entity.StateTagComponent = null;

    if (use_ai_runtime) {
        fsm_component = Entity.FsmComponent.fromAiBaseIdWithFallback(ai_id, assets);
        attribute_component = (try entity_attributes.createCombatAttributes(
            assets,
            &components_data,
            blueprint_config.EntityLogic,
            entity_config.AreaId,
            basic_comp.info.attributes.cur_world_level,
            alloc,
        ) orelse Entity.AttributeComponent{});
        tag_component = try initialTagComponent(
            &components_data,
            &assets.tables.gameplay_tag_remap,
            repeat_boss_startup,
            alloc.gpa,
        );
        const life_max_index = @intFromEnum(pb.EAttributeType.LifeMax);
        const life_max = if (attribute_component) |attribute|
            if (life_max_index < attribute.attributes.len) attribute.attributes[life_max_index].current else 0
        else
            0;
        part_component = if (assets.tables.character_part_config.getDataById(model_id)) |config|
            try Entity.PartComponent.init(config, life_max, alloc.gpa)
        else
            null;
    }

    if (template_config.ComponentsData.EntityStateComponent != null or components_data.EntityStateComponent != null) {
        var initial_state_id: i32 = 0;
        if (template_config.ComponentsData.EntityStateComponent) |state_component| {
            if (state_component.State) |state_name| {
                initial_state_id = gameplay_tags.idFromName(&assets.tables.gameplay_tag_remap, state_name) catch 0;
            }
        }
        if (initial_state_id == 0) {
            if (components_data.EntityStateComponent) |state_component| {
                if (state_component.State) |state_name| {
                    initial_state_id = gameplay_tags.idFromName(&assets.tables.gameplay_tag_remap, state_name) catch 0;
                }
            }
        }
        var state: Entity.StateTagComponent = .{ .state_tag_id = initial_state_id };
        // 4.0's StateTagComponent carries only the state id. Teleporter
        // activation is persisted in TeleportState (see teleport_unlock.zig);
        // the visual "activated" tag is applied from that save below, and the
        // client drives its own elevator floors.
        if (blueprint_config.EntityType == .Teleporter) {
            const teleport = @import("teleport_unlock.zig");
            if (teleport.findTeleporterByConfig(assets, entity_config.EntityId, entity_config.MapId)) |tp| {
                const saved = try teleport.loadState(alloc.gpa, alloc.arena, fs, basic_comp.player_id);
                defer saved.deinit(alloc.gpa);
                if (saved.has(tp.Id)) state.state_tag_id = try gameplay_tags.idFromName(&assets.tables.gameplay_tag_remap, "关卡.Common.状态.激活");
            }
        }
        state_tag_component = state;
        if (tag_component == null) {
            tag_component = try initialTagComponent(
                &components_data,
                &assets.tables.gameplay_tag_remap,
                repeat_boss_startup,
                alloc.gpa,
            );
        }
    }

    errdefer if (fsm_component) |*fsm| fsm.deinit(alloc.gpa);
    errdefer if (tag_component) |*tags| tags.deinit(alloc.gpa);
    errdefer if (part_component) |*part| part.deinit(alloc.gpa);
    if (part_component) |*part| {
        const tags = if (tag_component) |*component| component else null;
        try part.syncActiveTags(tags, alloc.gpa);
    }

    const destructible_component: ?Entity.DestructibleComponent = blk: {
        const item = components_data.DestructibleItem orelse break :blk null;
        if (item.Disabled orelse false) break :blk null;
        const max_durability: i32 = @max(0, item.Durability orelse 0);
        break :blk .{ .durability = max_durability, .max_durability = max_durability };
    };

    // A box's core is an authored starting state: the 底座 begins holding
    // InitialActiveElementalBoxId, so the first CheckIsTargetHoldElementalBox on
    // its own "still held" branch is already true before anyone interacts.
    var elemental_foundation_component: ?Entity.ElementalFoundationStateComponent = null;
    if (components_data.ElementalBoxFoundationComponent) |foundation| {
        if (foundation.InitialActiveElementalBoxId) |initial| {
            if (initial > 0) {
                const box_row = assets.tables.elemental_box_define.getDataById(initial);
                elemental_foundation_component = .{
                    .elemental_box_id = initial,
                    .source_entity_id = std.math.cast(i32, entity_config.EntityId) orelse 0,
                    .state = if (box_row) |row| row.InitState else "",
                    .elemental_type = if (box_row) |row| row.ElementalType else "",
                    .priority = if (box_row) |row| row.Priority else 1,
                };
            }
        }
    }

    var elemental_holder_component: ?Entity.ElementalHolderStateComponent = null;
    if (components_data.ElementalHolderComponent) |holder| {
        const nested_active = if (holder.AbilityConfig) |ability| ability.IsInitialActive orelse false else false;
        if ((holder.IsInitialActive orelse false) or nested_active) {
            elemental_holder_component = .{ .box_id = 0 };
        }
    }

    // Scene-item attribute tags start from the entity's authored DefaultTags.
    // Mechanics that raise/lower one tag at story time
    // (ModifySceneItemAttributeTag) write through the same component once the
    // entity exists.
    var attribute_ids_component: ?Entity.AttributeIdsComponent = null;
    if (components_data.SceneItemAttributeComponent) |attr| {
        if (attr.DefaultTags) |defaults| {
            if (defaults.len > 0) {
                var comp: Entity.AttributeIdsComponent = .{};
                for (defaults) |tag| {
                    _ = comp.add(alloc.gpa, tag) catch continue;
                }
                if (comp.attribute_ids.items.len > 0) attribute_ids_component = comp else comp.deinit(alloc.gpa);
            }
        }
    }

    const entity = try scene.spawn(alloc.gpa, fs, .{
        Entity.ConfigComponent{
            .camp = final_camp,
            .config_id = std.math.cast(i32, entity_config.EntityId) orelse return null,
            .config_type = spawn_base.config_type,
            .entity_type = spawn_base.entity_type,
            .state = spawn_base.entity_state,
            .has_condition_listener = components_data.ConditionListenerComponent != null,
        },
        if (spawn_base.entity_type == .vehicle) Entity.VehicleComponent{ .kind = vehicleKind(entity_config) } else null,
        Entity.ActorVisibleMarker{},
        Entity.VisibleMarker{},
        Entity.PositionComponent{
            .location = location,
            .rotation = rotation,
        },
        Entity.FightBuffComponent{},
        attribute_component,
        if (use_ai_runtime) Entity.LogicStateComponent{} else null,
        if (use_ai_runtime) Entity.MonsterAiComponent{
            .weapon_id = weapon_id,
            .hatred_group_id = 0,
            .ai_team_init_id = 100,
            .combat_message_id = 0,
        } else null,
        if (use_ai_runtime) Entity.CharacterAttachComponent{} else null,
        tag_component,
        part_component,
        fsm_component,
        state_tag_component,
        destructible_component,
        elemental_foundation_component,
        elemental_holder_component,
        attribute_ids_component,
    });
    fsm_component = null;
    attribute_component = null;
    tag_component = null;
    part_component = null;
    attribute_ids_component = null;

    var entity_pbs: std.ArrayList(pb.EntityPb) = try .initCapacity(alloc.gpa, 1);
    defer entity_pbs.deinit(alloc.gpa);
    const storage = scene.entities.get(entity.index);
    // AiBase rows with an empty StateMachine are normal for NPCs, animals and
    // summons: they are driven by BehaviorTree/AiController, not by an FSM.
    // Only an entity whose AiBase names a state machine that resolves to no
    // runnable node really stands still, and that is what the fallback above
    // is for. Keep this at warn: spawn of a graph-less prop is expected, and
    // error-level logs are what the test harness counts as failures.
    if (use_ai_runtime and ai_id != null) {
        if (Entity.FsmComponent.diagnoseAiBaseId(ai_id.?, assets)) |miss| {
            log.warn("entity {d} (ai {d}) AiBase unusable ({s}); spawned on the common fallback graph", .{
                entity_config.EntityId,
                ai_id.?,
                @tagName(miss),
            });
        } else if (storage.fsm != null and storage.fsm.?.runtime_nodes.len == 0) {
            log.warn("entity {d} (ai {d}) graph resolved but built no initial state; every spawn of this id stands still", .{
                entity_config.EntityId,
                ai_id.?,
            });
        }
    }
    entity_pbs.appendAssumeCapacity(try storage.entityToProto(entity.net_id, alloc, assets));

    if (push_notify) {
        conn.push(alloc.gpa, io, pb.EntityAddNotify{ .EntityPbs = entity_pbs }) catch |err| {
            scene.rollbackSpawn(alloc.gpa, fs, entity.net_id) catch {};
            return err;
        };
    }

    log.debug("spawned level entity {d} (map {d}, net {d})", .{ entity_config.EntityId, entity_config.MapId, entity.net_id });
    return .{ .entity = entity, .map_id = entity_config.MapId };
}
