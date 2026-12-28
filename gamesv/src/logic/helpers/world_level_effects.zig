const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const mem = @import("../../mem.zig");
const Scene = @import("../Scene.zig");
const Entity = Scene.Entity;
const Assets = @import("../../data/Assets.zig");
const Connection = @import("../../network/Connection.zig");
const PlayerBasicComponent = @import("../component/player/PlayerBasicComponent.zig");
const entity_attributes = @import("entity_attributes.zig");
const attributes_helper = @import("attributes.zig");

const FileSystem = common.FileSystem;
const log = std.log.scoped(.world_level_effects);

const LevelEntityConfig = Assets.DataTables.LevelEntityConfig;
const BlueprintConfig = Assets.DataTables.BlueprintConfig;
const TemplateConfig = Assets.DataTables.TemplateConfig;
const Components = @import("../../data/tables/entity_components/Components.zig");

const SelectedConfig = struct {
    entity_config: LevelEntityConfig,
    blueprint_config: BlueprintConfig,
    template_config: TemplateConfig,
};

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

fn selectEntityConfig(assets: *const Assets, entity_id: i64, map_id: i32) ?SelectedConfig {
    var fallback: ?SelectedConfig = null;

    for (assets.tables.level_entity_config.items) |cfg| {
        if (cfg.EntityId != entity_id) continue;

        const blueprint_config = findBlueprintConfig(assets, cfg.BlueprintType) orelse continue;
        const template_config = findTemplateConfig(assets, cfg.BlueprintType) orelse continue;
        var entity_config = cfg;
        template_config.ComponentsData.mergeInto(&entity_config.ComponentsData);

        const candidate: SelectedConfig = .{
            .entity_config = entity_config,
            .blueprint_config = blueprint_config,
            .template_config = template_config,
        };

        if (cfg.MapId == map_id) return candidate;
        if (fallback == null) fallback = candidate;
    }

    return fallback;
}

fn clampI32(value: i64) i32 {
    if (value <= std.math.minInt(i32)) return std.math.minInt(i32);
    if (value >= std.math.maxInt(i32)) return std.math.maxInt(i32);
    return @intCast(value);
}

fn sameAttribute(a: Entity.AttributeComponent.Attribute, b: Entity.AttributeComponent.Attribute) bool {
    return a.base == b.base and a.increment == b.increment and a.current == b.current;
}

fn refreshPartLife(
    part_comp: *Entity.PartComponent,
    old_life_max: i32,
    new_life_max: i32,
) void {
    if (old_life_max <= 0 or new_life_max <= 0) return;

    const old_max_f: f32 = @floatFromInt(old_life_max);
    const new_max_f: f32 = @floatFromInt(new_life_max);
    for (part_comp.parts) |*part| {
        if (part.max_life <= 0) continue;
        const was_full = part.life >= part.max_life;
        const ratio = if (part.max_life > 0) part.life / part.max_life else 1.0;
        part.max_life = part.max_life * (new_max_f / old_max_f);
        part.life = if (was_full) part.max_life else @max(part.max_life * @max(ratio, 0.0), 0.0);
    }
}

/// Recomputes attributes of living scene combat entities after the player's
/// world level changes so existing quest/world monsters use the new tier.
pub fn refreshSceneEntities(
    scene: *Scene,
    fs: *FileSystem,
    assets: *const Assets,
    basic_comp: *const PlayerBasicComponent,
    conn: *Connection,
    alloc: mem.Alloc,
    io: std.Io,
) !usize {
    const world_level = basic_comp.info.attributes.cur_world_level;
    if (world_level <= 0) return 0;

    var combat_data: std.ArrayList(pb.CombatReceiveData) = .empty;
    var refreshed: usize = 0;

    var query: Scene.Query(&.{
        Scene.Entity,
        *Entity.ConfigComponent,
        *Entity.AttributeComponent,
        ?*Entity.PartComponent,
    }) = .{ .iterator = .{ .entities = &scene.entities, .net_id_map = &scene.net_id_map } };

    while (query.iterator.next()) |comps| {
        const entity: Scene.Entity = comps[0];
        const config_comp: *Entity.ConfigComponent = comps[1];
        const attr_comp: *Entity.AttributeComponent = comps[2];
        const part_comp: ?*Entity.PartComponent = comps[3];

        if (config_comp.config_type != .level) continue;
        if (config_comp.entity_type != .monster and config_comp.entity_type != .animal) continue;
        if (config_comp.config_id <= 0) continue;

        const selected = selectEntityConfig(assets, @as(i64, config_comp.config_id), scene.instance_id) orelse continue;

        const new_comp = (entity_attributes.createCombatAttributes(
            assets,
            &selected.entity_config.ComponentsData,
            selected.blueprint_config.EntityLogic,
            selected.entity_config.AreaId,
            world_level,
            alloc,
        ) catch |err| {
            log.warn("failed to recompute attributes for entity {d}: {t}", .{ config_comp.config_id, err });
            continue;
        }) orelse continue;

        const life_idx: usize = @intFromEnum(pb.EAttributeType.Life);
        const life_max_idx: usize = @intFromEnum(pb.EAttributeType.LifeMax);

        const old_attrs = attr_comp.attributes;
        const old_life_max = old_attrs[life_max_idx].current;
        const old_life = old_attrs[life_idx].current;

        const new_life_max_current: i32 = clampI32(
            @as(i64, new_comp.attributes[life_max_idx].base) +
                @as(i64, old_attrs[life_max_idx].increment),
        );
        const new_life_current: i32 = blk: {
            if (old_life <= 0) break :blk 0;
            if (old_life_max <= 0 or new_life_max_current <= 0) break :blk @max(new_comp.attributes[life_idx].base, 0);
            const scaled = @divTrunc(
                @as(i64, old_life) * @as(i64, new_life_max_current) + @divTrunc(@as(i64, old_life_max), 2),
                @as(i64, old_life_max),
            );
            const clamped = std.math.clamp(scaled, 0, @as(i64, @max(new_life_max_current, 0)));
            break :blk @intCast(clamped);
        };

        var changed_types: std.ArrayList(pb.EAttributeType) = .empty;

        for (0..old_attrs.len) |i| {
            if (i == life_idx) {
                var updated = old_attrs[i];
                updated.base = new_life_current;
                updated.current = new_life_current;
                if (!sameAttribute(old_attrs[i], updated)) {
                    attr_comp.attributes[i] = updated;
                    try changed_types.append(alloc.arena, @as(pb.EAttributeType, @enumFromInt(@as(i32, @intCast(i)))));
                }
                continue;
            }

            const old = old_attrs[i];
            const new_base = new_comp.attributes[i].base;
            if (new_base == old.base) continue;

            var updated = old;
            updated.base = new_base;
            if (i == life_max_idx) {
                updated.current = new_life_max_current;
            } else {
                updated.current = clampI32(@as(i64, new_base) + @as(i64, old.increment));
            }
            if (!sameAttribute(old, updated)) {
                attr_comp.attributes[i] = updated;
                try changed_types.append(alloc.arena, @as(pb.EAttributeType, @enumFromInt(i)));
            }
        }

        if (changed_types.items.len == 0) continue;

        attr_comp.hardness_mode_id = new_comp.hardness_mode_id;
        attr_comp.rage_mode_id = new_comp.rage_mode_id;
        if (part_comp) |part| {
            refreshPartLife(part, old_life_max, new_life_max_current);
        }

        try attributes_helper.generate_attr_messages(
            &combat_data,
            entity.net_id,
            attr_comp,
            &changed_types,
            alloc,
            io,
        );
        try scene.saveComponents(fs, alloc.gpa, entity, &.{Entity.AttributeComponent});
        refreshed += 1;
    }

    if (combat_data.items.len != 0) {
        try conn.push(alloc.gpa, io, pb.CombatReceivePackNotify{ .Data = combat_data });
    }
    if (refreshed != 0) {
        log.info("refreshed attributes for {d} scene entities at world level {d}", .{ refreshed, world_level });
    }
    return refreshed;
}
