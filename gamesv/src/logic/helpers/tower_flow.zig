const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const mem = @import("../../mem.zig");
const Scene = @import("../Scene.zig");
const Entity = Scene.Entity;
const Assets = @import("../../data/Assets.zig");
const FileSystem = common.FileSystem;
const Connection = @import("../../network/Connection.zig");
const PlayerBasicComponent = @import("../component/player/PlayerBasicComponent.zig");
const PlayerDungeonComponent = @import("../component/player/PlayerDungeonComponent.zig");
const entity_attributes = @import("entity_attributes.zig");
const gameplay_tags = @import("gameplay_tags.zig");
const BabelTowerInfo = @import("../../fs/BabelTowerInfo.zig");
const SlashAndTowerInfo = @import("../../fs/SlashAndTowerInfo.zig");
const BabelTowerLevel = @import("../../data/tables/BabelTowerLevel.zig");
const SlashAndTowerCfg = @import("../../data/tables/SlashAndTowerCfg.zig");
const SlashTowerStageInfo = @import("../../data/tables/SlashTowerStageInfo.zig");
const InstanceDungeon = @import("../../data/tables/InstanceDungeon.zig");
const Components = @import("../../data/tables/entity_components/Components.zig");
const LevelEntityConfig = Assets.DataTables.LevelEntityConfig;
const BlueprintConfig = Assets.DataTables.BlueprintConfig;
const TemplateConfig = Assets.DataTables.TemplateConfig;

const log = std.log.scoped(.tower_flow);

const repeat_boss_tag_id: i32 = 1639442014;
const story_boss_tag_id: i32 = -1276461747;

pub const BabelKillable = struct {
    config_id: i32,
    entity_config: LevelEntityConfig,
    blueprint_config: BlueprintConfig,
    template_config: TemplateConfig,
};

fn containsId(list: []const i32, id: i32) bool {
    for (list) |value| {
        if (value == id) return true;
    }
    return false;
}

fn findBlueprintConfig(assets: *const Assets, blueprint_type: []const u8) ?BlueprintConfig {
    for (assets.tables.blueprint_config.items) |bp_cfg| {
        if (std.mem.eql(u8, bp_cfg.BlueprintType, blueprint_type)) return bp_cfg;
    }
    return null;
}

fn findTemplateConfig(assets: *const Assets, blueprint_type: []const u8) ?TemplateConfig {
    for (assets.tables.template_config.items) |tp_cfg| {
        if (std.mem.eql(u8, tp_cfg.BlueprintType, blueprint_type)) return tp_cfg;
    }
    return null;
}

fn transitionHasTag(transition: Assets.DataTables.AiStateMachineConfig.StateMachineTransition, tag_id: i32) bool {
    for (transition.Conditions) |condition| {
        if (condition.CondTag) |tag| {
            if (tag.TagId == tag_id) return true;
        }
    }
    return false;
}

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

fn fallbackAttribute(level: i32) Entity.AttributeComponent {
    var comp: Entity.AttributeComponent = .{};
    const life_index: usize = @intCast(@intFromEnum(pb.EAttributeType.Life));
    const life_max_index: usize = @intCast(@intFromEnum(pb.EAttributeType.LifeMax));
    if (life_index < comp.attributes.len) comp.attributes[life_index] = .{ .base = 100, .increment = 0, .current = 100 };
    if (life_max_index < comp.attributes.len) comp.attributes[life_max_index] = .{ .base = 100, .increment = 0, .current = 100 };
    const lv_index: usize = @intCast(@intFromEnum(pb.EAttributeType.Lv));
    if (lv_index < comp.attributes.len) comp.attributes[lv_index] = .{ .base = level, .increment = 0, .current = level };
    return comp;
}

fn ensureKillableAttribute(attr: *Entity.AttributeComponent) void {
    const life_index: usize = @intCast(@intFromEnum(pb.EAttributeType.Life));
    const life_max_index: usize = @intCast(@intFromEnum(pb.EAttributeType.LifeMax));
    if (life_max_index >= attr.attributes.len or life_index >= attr.attributes.len) return;
    if (attr.attributes[life_max_index].current <= 0 or attr.attributes[life_index].current <= 0) {
        attr.attributes[life_max_index] = .{ .base = 100, .increment = 0, .current = 100 };
        attr.attributes[life_index] = .{ .base = 100, .increment = 0, .current = 100 };
    }
}

pub fn findBabelLevelByInstId(assets: *const Assets, inst_id: i32) ?BabelTowerLevel {
    for (assets.tables.babel_tower_level.items) |row| {
        if (row.InstId == inst_id and inst_id != 0) return row;
    }
    return null;
}

pub fn activeSeason(assets: *const Assets, now_sec: i64) i32 {
    const scheduled = @import("season_schedule.zig").slashWindow(now_sec).season_id;
    if (scheduled > 0) return scheduled;
    var season: i32 = 0;
    for (assets.tables.slash_and_tower_cfg.items) |row| {
        if (row.Season > season) season = row.Season;
    }
    return season;
}

pub fn findActiveSlashStageForInstance(assets: *const Assets, inst_id: i32, now_sec: i64) ?SlashAndTowerCfg {
    const season = activeSeason(assets, now_sec);
    if (season <= 0) return null;
    for (assets.tables.slash_and_tower_cfg.items) |row| {
        if (row.Season != season) continue;
        if (containsId(row.InstIds, inst_id)) return row;
    }
    return null;
}

pub fn slashTeamIndex(row: SlashAndTowerCfg, inst_id: i32) ?usize {
    for (row.InstIds, 0..) |id, i| {
        if (id == inst_id and i < 2) return i;
    }
    return null;
}

pub fn findSlashStageInfo(assets: *const Assets, inst_id: i32, season_version: i32) ?SlashTowerStageInfo {
    var fallback: ?SlashTowerStageInfo = null;
    for (assets.tables.slash_tower_stage_info.items) |row| {
        if (row.InstId != inst_id) continue;
        if (row.SeasonVersion == season_version) return row;
        if (fallback == null) fallback = row;
    }
    return fallback;
}

pub fn findBabelKillable(assets: *const Assets, inst: InstanceDungeon, config_id: i32) ?BabelKillable {
    for (assets.tables.level_entity_config.items) |row| {
        if (row.MapId != inst.MapConfigId) continue;
        const row_config_id = std.math.cast(i32, row.EntityId) orelse continue;
        if (row_config_id != config_id) continue;
        const blueprint_config = findBlueprintConfig(assets, row.BlueprintType) orelse continue;
        const template_config = findTemplateConfig(assets, row.BlueprintType) orelse continue;
        var components = row.ComponentsData;
        template_config.ComponentsData.mergeInto(&components);
        const base_info = components.BaseInfoComponent orelse continue;
        const pack_id = base_info.PackId orelse continue;
        if (!containsId(inst.EntityLevelIds, pack_id)) continue;
        if (components.MonsterComponent == null) continue;
        return .{
            .config_id = config_id,
            .entity_config = row,
            .blueprint_config = blueprint_config,
            .template_config = template_config,
        };
    }
    return null;
}

pub fn collectBabelKillables(
    alloc: std.mem.Allocator,
    assets: *const Assets,
    inst: InstanceDungeon,
) !std.ArrayList(BabelKillable) {
    var result: std.ArrayList(BabelKillable) = .empty;
    for (assets.tables.level_entity_config.items) |row| {
        if (row.MapId != inst.MapConfigId) continue;
        const config_id = std.math.cast(i32, row.EntityId) orelse continue;
        if (config_id <= 0) continue;
        var duplicate = false;
        for (result.items) |existing| {
            if (existing.config_id == config_id) {
                duplicate = true;
                break;
            }
        }
        if (duplicate) continue;
        const blueprint_config = findBlueprintConfig(assets, row.BlueprintType) orelse continue;
        const template_config = findTemplateConfig(assets, row.BlueprintType) orelse continue;
        var components = row.ComponentsData;
        template_config.ComponentsData.mergeInto(&components);
        const base_info = components.BaseInfoComponent orelse continue;
        const pack_id = base_info.PackId orelse continue;
        if (!containsId(inst.EntityLevelIds, pack_id)) continue;
        if (components.MonsterComponent == null) continue;
        try result.append(alloc, .{
            .config_id = config_id,
            .entity_config = row,
            .blueprint_config = blueprint_config,
            .template_config = template_config,
        });
    }
    return result;
}

pub fn spawnBabelKillable(
    scene: *Scene,
    fs: *FileSystem,
    assets: *const Assets,
    basic_comp: *const PlayerBasicComponent,
    alloc: mem.Alloc,
    killable: *const BabelKillable,
    inst_level: i32,
    sender_id: i32,
) !Scene.Entity {
    const row = killable.entity_config;
    var components = row.ComponentsData;
    killable.template_config.ComponentsData.mergeInto(&components);
    if (components.AttributeComponent) |attr| {
        var adjusted = attr;
        adjusted.Level = inst_level;
        components.AttributeComponent = adjusted;
    } else {
        components.AttributeComponent = .{ .Level = inst_level };
    }
    const camp = if (components.BaseInfoComponent) |base| blk: {
        const value = base.Camp orelse 1;
        break :blk if (value == 0) 1 else value;
    } else 1;
    const location: [3]f32 = if (row.Transform.len > 0)
        .{ row.Transform[0].X, row.Transform[0].Y, row.Transform[0].Z }
    else
        .{ -10000.0, -10000.0, -10000.0 };
    var attribute = try entity_attributes.createCombatAttributes(
        assets,
        &components,
        killable.blueprint_config.EntityLogic,
        row.AreaId,
        basic_comp.info.attributes.cur_world_level,
        alloc,
    ) orelse fallbackAttribute(inst_level);
    ensureKillableAttribute(&attribute);
    return try scene.spawn(alloc.gpa, fs, .{
        Scene.Entity.ConfigComponent{
            .camp = camp,
            .config_id = killable.config_id,
            .config_type = .level,
            .entity_type = .monster,
            .state = .born,
        },
        Scene.Entity.ActorVisibleMarker{},
        Scene.Entity.VisibleMarker{},
        Scene.Entity.PositionComponent{
            .location = location,
            .rotation = .{ 0.0, 0.0, 0.0 },
        },
        Scene.Entity.PlayerIDComponent{ .id = sender_id },
        Scene.Entity.FightBuffComponent{},
        attribute,
    });
}

fn spawnSlashMonster(
    scene: *Scene,
    fs: *FileSystem,
    assets: *const Assets,
    basic_comp: *const PlayerBasicComponent,
    alloc: mem.Alloc,
    inst_level: i32,
    template_config: TemplateConfig,
    blueprint_config: BlueprintConfig,
    location: [3]f32,
) !?Scene.Entity {
    const original_components = template_config.ComponentsData;
    const base_info = original_components.BaseInfoComponent orelse {
        log.warn("slash monster template {d} has no base info", .{template_config.Id});
        return null;
    };
    var components = original_components;
    if (components.AttributeComponent) |attr| {
        var adjusted = attr;
        adjusted.Level = inst_level;
        components.AttributeComponent = adjusted;
    } else {
        components.AttributeComponent = .{ .Level = inst_level };
    }

    const ai_comp = components.AiComponent;
    const ai_id = if (ai_comp) |comp| comp.AiId else null;
    const repeat_boss_startup = useRepeatBossStartup(ai_id, assets);
    const weapon_id = if (ai_comp) |comp| parseOptionalInt(comp.WeaponId) else 0;
    const base_camp = base_info.Camp orelse 1;
    const camp = if (base_camp == 0) 1 else base_camp;
    const model_id = if (components.ModelComponent) |model| model.ModelType.ModelId else 0;

    var fsm_component: ?Entity.FsmComponent = Entity.FsmComponent.fromAiBaseId(ai_id, assets);
    var tag_component: ?Entity.TagComponent = null;
    var part_component: ?Entity.PartComponent = null;
    var state_tag_component: ?Entity.StateTagComponent = null;

    var attribute_value = try entity_attributes.createCombatAttributes(
        assets,
        &components,
        blueprint_config.EntityLogic,
        0,
        basic_comp.info.attributes.cur_world_level,
        alloc,
    ) orelse fallbackAttribute(inst_level);
    ensureKillableAttribute(&attribute_value);
    tag_component = try initialTagComponent(
        &components,
        &assets.tables.gameplay_tag_remap,
        repeat_boss_startup,
        alloc.gpa,
    );
    const life_max_index: usize = @intCast(@intFromEnum(pb.EAttributeType.LifeMax));
    const life_max = if (life_max_index < attribute_value.attributes.len)
        attribute_value.attributes[life_max_index].current
    else
        0;
    part_component = if (assets.tables.character_part_config.getDataById(model_id)) |config|
        try Entity.PartComponent.init(config, life_max, alloc.gpa)
    else
        null;
    if (original_components.EntityStateComponent != null) {
        state_tag_component = Entity.StateTagComponent{};
    }

    errdefer if (fsm_component) |*fsm| fsm.deinit(alloc.gpa);
    errdefer if (tag_component) |*tags| tags.deinit(alloc.gpa);
    errdefer if (part_component) |*part| part.deinit(alloc.gpa);
    if (part_component) |*part| {
        const tags: ?*Entity.TagComponent = if (tag_component) |*component| component else null;
        try part.syncActiveTags(tags, alloc.gpa);
    }

    const entity = try scene.spawn(alloc.gpa, fs, .{
        Entity.ConfigComponent{
            .camp = camp,
            .config_id = template_config.Id,
            .config_type = .template,
            .entity_type = .monster,
            .state = .born,
        },
        Entity.ActorVisibleMarker{},
        Entity.VisibleMarker{},
        Entity.PositionComponent{
            .location = location,
            .rotation = .{ 0.0, 0.0, 0.0 },
        },
        Entity.FightBuffComponent{},
        attribute_value,
        Entity.LogicStateComponent{},
        Entity.MonsterAiComponent{
            .weapon_id = weapon_id,
            .hatred_group_id = 0,
            .ai_team_init_id = 100,
            .combat_message_id = 0,
        },
        Entity.CharacterAttachComponent{},
        tag_component,
        part_component,
        fsm_component,
        state_tag_component,
    });
    fsm_component = null;
    tag_component = null;
    part_component = null;
    state_tag_component = null;
    return entity;
}

fn stageLocation(base: [3]f32, angle: f32, radius: f32) [3]f32 {
    return .{ base[0] + @cos(angle) * radius, base[1] + @sin(angle) * radius, base[2] };
}

test "stage spawns stay in the player XY plane" {
    const point = stageLocation(.{ 10, 20, 30 }, std.math.pi / 2.0, 500);
    try std.testing.expectApproxEqAbs(@as(f32, 520), point[1], 0.001);
    try std.testing.expectEqual(30, point[2]);
}

pub fn spawnSlashStage(
    scene: *Scene,
    fs: *FileSystem,
    assets: *const Assets,
    conn: *Connection,
    basic_comp: *const PlayerBasicComponent,
    alloc: mem.Alloc,
    io: std.Io,
    inst_level: i32,
    stage_info: SlashTowerStageInfo,
    dungeon: *PlayerDungeonComponent,
    base_location: [3]f32,
) !i32 {
    const total = stage_info.MonsterId.len;
    if (total > dungeon.tower_expected_net_ids.len) return error.TooManyTowerMonsters;
    var spawned: i32 = 0;
    var entity_pbs: std.ArrayList(pb.EntityPb) = .empty;
    defer entity_pbs.deinit(alloc.gpa);

    for (stage_info.MonsterId, 0..) |monster_id, index| {
        const monster_info = assets.tables.monster_info.getDataById(monster_id) orelse {
            log.warn("slash stage {} monster {} has no monster info", .{ stage_info.Id, monster_id });
            continue;
        };
        if (monster_info.MonsterEntityID.len == 0) {
            log.warn("slash stage {} monster {} has empty entity id", .{ stage_info.Id, monster_id });
            continue;
        }
        const template_config = findTemplateConfig(assets, monster_info.MonsterEntityID) orelse {
            log.warn("slash stage {} monster {} blueprint {s} has no template", .{ stage_info.Id, monster_id, monster_info.MonsterEntityID });
            continue;
        };
        const blueprint_config = findBlueprintConfig(assets, monster_info.MonsterEntityID) orelse {
            log.warn("slash stage {} monster {} blueprint {s} has no blueprint config", .{ stage_info.Id, monster_id, monster_info.MonsterEntityID });
            continue;
        };
        const two_pi: f32 = 2.0 * 3.141592653589793;
        const angle: f32 = if (total > 0) two_pi * @as(f32, @floatFromInt(index)) / @as(f32, @floatFromInt(total)) else 0.0;
        const radius_fraction: f32 = if (total > 1)
            @as(f32, @floatFromInt(index)) / @as(f32, @floatFromInt(total - 1))
        else
            0.5;
        const radius: f32 = 450.0 + radius_fraction * 250.0;
        const location = stageLocation(base_location, angle, radius);
        const entity = try spawnSlashMonster(
            scene,
            fs,
            assets,
            basic_comp,
            alloc,
            inst_level,
            template_config,
            blueprint_config,
            location,
        ) orelse continue;
        const storage = scene.entities.get(entity.index);
        const entity_pb = storage.entityToProto(entity.net_id, alloc, assets) catch |err| {
            log.warn("slash stage {} failed to build proto for monster {}: {t}", .{ stage_info.Id, monster_id, err });
            scene.rollbackSpawn(alloc.gpa, fs, entity.net_id) catch {};
            continue;
        };
        try entity_pbs.append(alloc.gpa, entity_pb);
        dungeon.tower_expected_net_ids[@intCast(spawned)] = entity.net_id;
        dungeon.tower_expected_configs[@intCast(spawned)] = monster_id;
        spawned += 1;
    }

    if (entity_pbs.items.len > 0) {
        conn.push(alloc.gpa, io, pb.EntityAddNotify{ .EntityPbs = entity_pbs }) catch |err| {
            log.err("failed to push slash stage {d} entities: {t}", .{ stage_info.Id, err });
            return err;
        };
    }
    dungeon.tower_expected_config_count = @intCast(spawned);
    return spawned;
}

fn findNewTowerWaveRow(assets: *const Assets, wave_id: i32) ?Assets.DataTables.NewTowerWave {
    for (assets.tables.new_tower_wave.items) |row| {
        if (row.Id == wave_id) return row;
    }
    return null;
}

/// 4.0 NewTowerWave.MonsterId is a TemplateConfig.Id ("爬塔专用" boss
/// templates), not a MonsterInfo.Id. Spawn it through the same template /
/// blueprint path as slash monsters and report the initial HP (4.0-only
/// NewTowerMonsterHpInfoNotify) alongside EntityAddNotify.
pub fn spawnNewTowerWave(
    scene: *Scene,
    fs: *FileSystem,
    assets: *const Assets,
    conn: *Connection,
    basic_comp: *const PlayerBasicComponent,
    alloc: mem.Alloc,
    io: std.Io,
    inst_level: i32,
    wave_id: i32,
    dungeon: *PlayerDungeonComponent,
    base_location: [3]f32,
) !i32 {
    const wave = findNewTowerWaveRow(assets, wave_id) orelse {
        log.warn("new tower wave {d} has no config", .{wave_id});
        return 0;
    };
    const template_config = assets.tables.template_config.getDataById(wave.MonsterId) orelse {
        log.warn("new tower wave {d} template {d} missing", .{ wave.Id, wave.MonsterId });
        return 0;
    };
    const blueprint_config = findBlueprintConfig(assets, template_config.BlueprintType) orelse {
        log.warn("new tower wave {d} blueprint {s} missing", .{ wave.Id, template_config.BlueprintType });
        return 0;
    };
    const entity = try spawnSlashMonster(
        scene,
        fs,
        assets,
        basic_comp,
        alloc,
        inst_level,
        template_config,
        blueprint_config,
        base_location,
    ) orelse return 0;
    const storage = scene.entities.get(entity.index);
    const entity_pb = storage.entityToProto(entity.net_id, alloc, assets) catch |err| {
        log.warn("new tower wave {d} failed to build proto for monster {d}: {t}", .{ wave.Id, wave.MonsterId, err });
        scene.rollbackSpawn(alloc.gpa, fs, entity.net_id) catch {};
        return 0;
    };
    var entity_pbs: std.ArrayList(pb.EntityPb) = .empty;
    defer entity_pbs.deinit(alloc.gpa);
    try entity_pbs.append(alloc.gpa, entity_pb);
    conn.push(alloc.gpa, io, pb.EntityAddNotify{ .EntityPbs = entity_pbs }) catch |err| {
        log.err("failed to push new tower wave {d} entity: {t}", .{ wave.Id, err });
        return err;
    };
    if (dungeon.tower_expected_net_ids.len > 0) {
        dungeon.tower_expected_net_ids[0] = entity.net_id;
        dungeon.tower_expected_configs[0] = wave.MonsterId;
    }
    dungeon.tower_expected_config_count = 1;

    const AttrQuery = Scene.Query(&.{ Scene.Entity, *Scene.Entity.AttributeComponent });
    const attrs: AttrQuery = .{ .iterator = .{ .entities = &scene.entities } };
    if (attrs.byNetId(entity.net_id)) |item| {
        const attr = item[1];
        const life_index: usize = @intCast(@intFromEnum(pb.EAttributeType.Life));
        const life_max_index: usize = @intCast(@intFromEnum(pb.EAttributeType.LifeMax));
        var max_hp: i64 = 0;
        var cur_hp: i64 = 0;
        if (life_index < attr.attributes.len) cur_hp = attr.attributes[life_index].current;
        if (life_max_index < attr.attributes.len) max_hp = attr.attributes[life_max_index].current;
        if (max_hp <= 0) max_hp = cur_hp;
        var hp_infos: std.ArrayList(pb.NewTowerMonsterHpInfo) = .empty;
        defer hp_infos.deinit(alloc.gpa);
        try hp_infos.append(alloc.gpa, .{
            .WaveConfigId = wave.Id,
            .IncId = entity.net_id,
            .MaxHp = max_hp,
            .CurHp = cur_hp,
        });
        conn.push(alloc.gpa, io, pb.NewTowerMonsterHpInfoNotify{ .MonsterHpInfos = hp_infos }) catch |err| {
            log.warn("failed to push new tower wave {d} hp info: {t}", .{ wave.Id, err });
        };
    }
    return 1;
}

pub fn collectBabelRunBuffs(
    alloc: std.mem.Allocator,
    dungeon_comp: *const PlayerDungeonComponent,
    level_id: i32,
    progress: ?*const BabelTowerInfo.LevelProgress,
) !std.ArrayList(i32) {
    var result: std.ArrayList(i32) = .empty;
    if (dungeon_comp.tower_babel_selection_valid and dungeon_comp.tower_babel_level_id == level_id) {
        for (dungeon_comp.towerBuffSlice()) |id| {
            if (id > 0) try result.append(alloc, id);
        }
        return result;
    }
    if (progress) |p| {
        for (p.buff_ids) |id| {
            if (id > 0) try result.append(alloc, id);
        }
    }
    return result;
}

pub fn collectBabelRunSkillBranches(
    alloc: std.mem.Allocator,
    dungeon_comp: *const PlayerDungeonComponent,
    level_id: i32,
    progress: ?*const BabelTowerInfo.LevelProgress,
) !std.ArrayList(i32) {
    var result: std.ArrayList(i32) = .empty;
    if (dungeon_comp.tower_babel_selection_valid and dungeon_comp.tower_babel_level_id == level_id) {
        for (dungeon_comp.towerSkillBranchSlice()) |id| {
            if (id > 0) try result.append(alloc, id);
        }
        return result;
    }
    if (progress) |p| {
        for (p.skill_branch_ids) |id| {
            if (id > 0) try result.append(alloc, id);
        }
    }
    return result;
}

pub fn collectForcedDeTerms(
    alloc: std.mem.Allocator,
    level: BabelTowerLevel,
    progress: ?*const BabelTowerInfo.LevelProgress,
) !std.ArrayList(i32) {
    var result: std.ArrayList(i32) = .empty;
    for (level.FixBabelDeTermds) |id| {
        if (id <= 0 or containsId(result.items, id)) continue;
        try result.append(alloc, id);
    }
    if (progress) |p| {
        for (p.de_term_ids) |id| {
            if (id <= 0 or containsId(result.items, id)) continue;
            try result.append(alloc, id);
        }
    }
    return result;
}

pub fn babelStar(assets: *const Assets, de_term_ids: []const i32) i32 {
    var star: i32 = 0;
    for (de_term_ids) |id| {
        const row = assets.tables.babel_tower_de_term.getDataById(id) orelse continue;
        star = std.math.add(i32, star, @max(row.Star, 0)) catch std.math.maxInt(i32);
    }
    return star;
}

pub fn collectRoles(
    scene: *const Scene,
    dungeon_comp: *const PlayerDungeonComponent,
    out: *[8]i32,
    max_roles: usize,
) usize {
    var count: usize = 0;
    const captured = dungeon_comp.towerRoleSlice();
    const limit = @min(max_roles, out.len);
    for (captured) |role_id| {
        if (role_id <= 0) continue;
        out[count] = role_id;
        count += 1;
        if (count >= limit) return count;
    }
    if (count > 0) return count;

    const idx = std.math.cast(usize, scene.formation_info.cur_formation) orelse 0;
    if (idx >= scene.formation_info.formations.len) return 0;
    const formation = scene.formation_info.formations[idx];
    for (formation.roles) |maybe_role| {
        const role = maybe_role orelse continue;
        if (role.role_id <= 0) continue;
        out[count] = role.role_id;
        count += 1;
        if (count >= limit) break;
    }
    return count;
}

pub fn applyWheelLoadout(
    comp: *PlayerDungeonComponent,
    param: pb.NewTowerCycleStartParam,
    fallback_role_ids: []const i32,
) void {
    var role_buf: [8]i32 = [_]i32{0} ** 8;
    var role_n: usize = 0;
    for (param.RoleSaveInfos.items) |save| {
        if (save.RoleId <= 0 or role_n >= role_buf.len) continue;
        role_buf[role_n] = save.RoleId;
        role_n += 1;
    }
    if (role_n == 0) {
        for (fallback_role_ids) |role_id| {
            if (role_id <= 0 or role_n >= role_buf.len) continue;
            role_buf[role_n] = role_id;
            role_n += 1;
        }
    }
    comp.setWheelLoadout(role_buf[0..role_n], param.BuffIds.items, param.BurnRoleIds.items);
}

pub fn slashClearScore(row: SlashAndTowerCfg, monster_count: i32) i32 {
    var max_target: i32 = 0;
    for (row.TargetScore) |target| {
        if (target > max_target) max_target = target;
    }
    if (max_target <= 0) {
        return @max(monster_count, 0) * 100;
    }
    const half = @divTrunc(max_target, 2);
    if (row.EndLess) return @max(half, 1);
    return @max(row.PassScore, half);
}

pub const SlashRating = enum(u8) {
    none,
    b,
    a,
    s,
    ss,
    sss,
};

// Doc thresholds: B 1500 / A 2500 / S 3500 / SS 4500 / SSS 5500. Applied to the
// run's total score once both halves are summed.
const slash_rating_thresholds = [_]struct { score: i32, rating: SlashRating }{
    .{ .score = 1500, .rating = .b },
    .{ .score = 2500, .rating = .a },
    .{ .score = 3500, .rating = .s },
    .{ .score = 4500, .rating = .ss },
    .{ .score = 5500, .rating = .sss },
};

pub fn calcSlashRating(total_score: i32) SlashRating {
    var rating: SlashRating = .none;
    for (slash_rating_thresholds) |entry| {
        if (total_score >= entry.score) rating = entry.rating;
    }
    return rating;
}

pub const slash_kill_score_mob: i32 = 50;
pub const slash_kill_score_elite: i32 = 200;
pub const slash_wave_clear_bonus: i32 = 150;
/// >= 3-cost monsters count as elite for scoring.
pub const slash_elite_cost_threshold: i32 = 3;
/// Burning Waves: 30s window, +60% vulnerability for 5s per hit, refilled by
/// ember accumulated from kills and damage.
pub const burning_waves_duration_seconds: i32 = 30;
pub const burning_waves_vulnerability_bp: i32 = 6000;
pub const burning_waves_vulnerability_seconds: i32 = 5;
pub const burning_waves_ember_threshold: i32 = 100;
pub const slash_battle_score_legacy: i32 = 2;
pub const slash_battle_score_burning: i32 = 26;

/// Per-monster score from the season rule: 1-cost mobs pay 50, elite (3-cost+)
/// pay 200; a full wave clear adds 150 on top.
pub fn slashMonsterScore(cost: i32) i32 {
    if (cost >= slash_elite_cost_threshold) return slash_kill_score_elite;
    return slash_kill_score_mob;
}

pub fn slashWaveClearScore(monster_count: i32) i32 {
    if (monster_count <= 0) return 0;
    return slash_wave_clear_bonus;
}

/// Burning Waves is active only for the new-rules seasons (BattleScoreId 26)
/// whose season row opens the mechanic.
pub fn slashBurningWavesOpen(battle_score_id: i32, is_open_hot: bool) bool {
    return battle_score_id == slash_battle_score_burning and is_open_hot;
}

fn dupeIds(gpa: std.mem.Allocator, values: []const i32) ![]i32 {
    if (values.len == 0) return &.{};
    const out = try gpa.alloc(i32, values.len);
    @memcpy(out, values);
    return out;
}

fn freeIf(gpa: std.mem.Allocator, values: []i32) void {
    if (values.len != 0) gpa.free(values);
}

fn freeSlashSlices(gpa: std.mem.Allocator, record: SlashAndTowerInfo.StageRecord) void {
    freeIf(gpa, record.first_roles);
    freeIf(gpa, record.first_skills);
    freeIf(gpa, record.second_roles);
    freeIf(gpa, record.second_skills);
}

fn copySlashRecord(gpa: std.mem.Allocator, old: ?*const SlashAndTowerInfo.StageRecord) !SlashAndTowerInfo.StageRecord {
    const src = old orelse return .{};
    var record = src.*;
    record.first_roles = try dupeIds(gpa, src.first_roles);
    errdefer freeIf(gpa, record.first_roles);
    record.first_skills = try dupeIds(gpa, src.first_skills);
    errdefer freeIf(gpa, record.first_skills);
    record.second_roles = try dupeIds(gpa, src.second_roles);
    errdefer freeIf(gpa, record.second_roles);
    record.second_skills = try dupeIds(gpa, src.second_skills);
    return record;
}

pub fn recordSlashClear(
    gpa: std.mem.Allocator,
    info: *SlashAndTowerInfo,
    row: SlashAndTowerCfg,
    team_index: usize,
    team_score: i32,
    role_ids: []const i32,
    now_seconds: i64,
) !SlashAndTowerInfo.StageRecord {
    const existing = info.findRecordConst(row.Id);
    var record = try copySlashRecord(gpa, existing);
    errdefer freeSlashSlices(gpa, record);

    if (record.stage_id == 0) record.stage_id = row.Id;
    if (roles_len_nonempty(role_ids)) {
        const new_roles = try dupeIds(gpa, role_ids);
        if (team_index == 0) {
            freeIf(gpa, record.first_roles);
            record.first_roles = new_roles;
        } else {
            freeIf(gpa, record.second_roles);
            record.second_roles = new_roles;
        }
    }
    const clamped_score = @max(team_score, 0);
    if (team_index == 0) {
        record.first_score = @max(record.first_score, clamped_score);
    } else {
        record.second_score = @max(record.second_score, clamped_score);
    }
    if (!row.EndLess) {
        const first = @max(record.first_score, 0);
        const second = @max(record.second_score, 0);
        const total = std.math.add(i32, first, second) catch std.math.maxInt(i32);
        if (row.PassScore <= 0 or total >= row.PassScore) record.passed = true;
    }
    record.updated_at = now_seconds;
    try info.putRecord(gpa, record);
    return record;
}

fn roles_len_nonempty(roles: []const i32) bool {
    for (roles) |role_id| {
        if (role_id > 0) return true;
    }
    return false;
}

