const std = @import("std");
const pb = @import("proto").pb;
const mem = @import("../../mem.zig");
const Assets = @import("../../data/Assets.zig");
const Components = @import("../../data/tables/entity_components/Components.zig");
const AreaTable = @FieldType(Assets.DataTables, "area");
const Entity = @import("../Scene.zig").Entity;

const SCALE = 10000;
const EntityLogic = @FieldType(Assets.DataTables.BlueprintConfig, "EntityLogic");

fn attrIndex(attr_type: pb.EAttributeType) usize {
    return @intCast(@intFromEnum(attr_type));
}

fn scaleProperty(value: *i32, ratio: i32) void {
    value.* = @intCast(@divTrunc(@as(i64, value.*) * @as(i64, ratio), SCALE));
}

fn scaleIfPresent(props: []i32, attr_type: pb.EAttributeType, ratio: i32) void {
    const idx = attrIndex(attr_type);
    if (idx < props.len) scaleProperty(&props[idx], ratio);
}

fn setIfPresent(props: []i32, attr_type: pb.EAttributeType, value: i32) void {
    const idx = attrIndex(attr_type);
    if (idx < props.len) props[idx] = value;
}

fn valueIfPresent(props: []const i32, attr_type: pb.EAttributeType) i32 {
    const idx = attrIndex(attr_type);
    return if (idx < props.len) props[idx] else 0;
}

fn clampLevel(level: i32) i32 {
    return std.math.clamp(level, 1, 120);
}

fn propertyId(components: *const Components, entity_logic: EntityLogic) ?i32 {
    if (components.AttributeComponent) |attr| {
        if (!(attr.Disabled orelse false)) {
            if (attr.PropertyId) |id| if (id > 0) return id;
        }
    }

    if (components.BaseInfoComponent) |base_info| {
        if (base_info.EntityPropertyId) |id| if (id > 0) return id;
    }

    return switch (entity_logic) {
        .Animal, .Monster, .Npc, .Vision => 2,
        else => null,
    };
}

fn configuredLevel(components: *const Components) i32 {
    if (components.AttributeComponent) |attr| {
        if (attr.Level) |level| return clampLevel(level);
    }

    return 1;
}

fn areaMonsterLevel(area_table: *const AreaTable, area_id: i32, world_level: i32) ?i32 {
    var current_area_id = area_id;
    var remaining = area_table.items.len;

    while (current_area_id > 0 and remaining > 0) : (remaining -= 1) {
        const area = area_table.getDataById(current_area_id) orelse return null;
        if (area.WorldMonsterLevelMax.map.get(world_level)) |level| return clampLevel(level);
        if (area.Father <= 0 or area.Father == current_area_id) return null;
        current_area_id = area.Father;
    }

    return null;
}

fn fallbackMonsterLevel(world_level: i32) ?i32 {
    return switch (world_level) {
        1 => 10,
        2 => 21,
        3 => 32,
        4 => 43,
        5 => 54,
        6 => 65,
        7 => 76,
        8 => 85,
        else => null,
    };
}

// TemplateConfig carries 13 distinct WorldLevelBonusId values. SOL3 phase ids
// (1/101/3001/10011/10120/201001/201004/201007/203001/301001 paused) act as the
// baseline tier; the 9001xxxx / 9002xxxx ids are the field-boss and area
// bonuses. The doc maps the baseline tier to +0 levels / 1.00x and the five
// area tiers to escalating offsets and ratios, applied to the base level and
// attribute values after the normal growth curve.
const WorldLevelBonus = struct {
    level_offset: i32,
    stat_mult_bp: i32,
};

fn worldLevelBonusTier(bonus_id: i32) ?u8 {
    return switch (bonus_id) {
        // SOL3 phase 1-8 and their season ids: baseline, no offset.
        1, 101, 3001, 10011, 10120, 201001, 201004, 201007, 203001, 301001 => null,
        // Area bonus ids, ascending = tier 0..4.
        90010001 => 0,
        90020001 => 4,
        else => null,
    };
}

fn worldLevelBonus(bonus_id: i32) ?WorldLevelBonus {
    const tier = worldLevelBonusTier(bonus_id) orelse return null;
    return switch (tier) {
        0 => .{ .level_offset = 1, .stat_mult_bp = 10300 },
        1 => .{ .level_offset = 2, .stat_mult_bp = 10600 },
        2 => .{ .level_offset = 3, .stat_mult_bp = 11000 },
        3 => .{ .level_offset = 4, .stat_mult_bp = 11200 },
        else => .{ .level_offset = 5, .stat_mult_bp = 11500 },
    };
}

fn configuredWorldLevelBonusId(components: *const Components) i32 {
    if (components.AttributeComponent) |attr| {
        if (attr.WorldLevelBonusId) |id| if (id > 0) return id;
    }
    return 0;
}

fn applyWorldLevelBonus(props: []i32, components: *const Components, configured_level: i32) void {
    const bonus = worldLevelBonus(configuredWorldLevelBonusId(components)) orelse return;
    const base_level = if (configured_level > 0) configured_level else valueIfPresent(props, .Lv);
    if (base_level > 0) setIfPresent(props, .Lv, base_level + bonus.level_offset);
    scaleIfPresent(props, .LifeMax, bonus.stat_mult_bp);
    scaleIfPresent(props, .Life, bonus.stat_mult_bp);
    scaleIfPresent(props, .Atk, bonus.stat_mult_bp);
    scaleIfPresent(props, .Def, bonus.stat_mult_bp);
}

fn effectiveLevel(area_table: *const AreaTable, components: *const Components, area_id: i32, world_level: i32) i32 {
    const level = configuredLevel(components);
    if (level >= 10) return level;

    _ = components.AttributeComponent orelse return level;

    return areaMonsterLevel(area_table, area_id, world_level) orelse
        fallbackMonsterLevel(world_level) orelse
        level;
}

fn configuredCurveId(components: *const Components) i32 {
    if (components.AttributeComponent) |attr| {
        if (attr.MonsterPropGrowthId) |curve_id| if (curve_id > 0) return curve_id;
    }

    return 0;
}

fn hardnessModeId(components: *const Components) i32 {
    if (components.AttributeComponent) |attr| {
        if (attr.HardnessModeId) |id| return id;
    }

    return 0;
}

fn rageModeId(components: *const Components) i32 {
    if (components.AttributeComponent) |attr| {
        if (attr.RageModeId) |id| return id;
    }

    return 0;
}

fn monsterGrowthAt(tables: *const Assets.DataTables, level: i32, curve_id: i32) ?*const Assets.DataTables.MonsterPropertyGrowth {
    const growth = if (curve_id != 0)
        tables.getMonsterPropertyGrowth(level, curve_id) orelse tables.getMonsterPropertyGrowth(level, 0)
    else
        tables.getMonsterPropertyGrowth(level, 0);
    return growth;
}

fn applyMonsterGrowthConfig(props: []i32, config: *const Assets.DataTables.MonsterPropertyGrowth) void {
    scaleIfPresent(props, .LifeMax, config.LifeMaxRatio);
    scaleIfPresent(props, .Life, config.LifeMaxRatio);
    scaleIfPresent(props, .Atk, config.AtkRatio);
    scaleIfPresent(props, .Def, config.DefRatio);
    scaleIfPresent(props, .HardnessMax, config.HardnessMaxRatio);
    scaleIfPresent(props, .Hardness, config.HardnessRatio);
    scaleIfPresent(props, .HardnessRecover, config.HardnessRecoverRatio);
    scaleIfPresent(props, .RageMax, config.RageMaxRatio);
    scaleIfPresent(props, .Rage, config.RageRatio);
    scaleIfPresent(props, .RageRecover, config.RageRecoverRatio);
    scaleIfPresent(props, .WeaknessBuildUpMax, config.WeaknessBuildUpMaxRatio);
}

fn applyMonsterGrowth(tables: *const Assets.DataTables, props: []i32, components: *const Components, level: i32) void {
    const config = monsterGrowthAt(tables, level, configuredCurveId(components)) orelse return;
    applyMonsterGrowthConfig(props, config);
}

fn normalizeLife(props: []i32) void {
    const life_max = valueIfPresent(props, .LifeMax);
    const life = valueIfPresent(props, .Life);
    if (life_max <= 0) return;

    if (life <= 0 or life > life_max) {
        setIfPresent(props, .Life, life_max);
    }
}

/// BaseProperty rows author Hardness/Rage/Tough as 0 and rely on the max value
/// for the starting amount (see client BaseProperty: Hardness is always 0, only
/// HardnessMax carries a number). The white bar therefore starts full — and on
/// rage-bar monsters (无冠者 et al) the white bar is Proto_Rage, so Rage has to
/// be seeded the same way or the bar reads 0/RageMax from the first frame.
fn normalizeHardnessAndTough(props: []i32) void {
    const hardness_max = valueIfPresent(props, .HardnessMax);
    if (hardness_max > 0 and valueIfPresent(props, .Hardness) <= 0) {
        setIfPresent(props, .Hardness, hardness_max);
    }
    const rage_max = valueIfPresent(props, .RageMax);
    if (rage_max > 0 and valueIfPresent(props, .Rage) <= 0) {
        setIfPresent(props, .Rage, rage_max);
    }
    const tough_max = valueIfPresent(props, .ToughMax);
    const tough = valueIfPresent(props, .Tough);
    if (tough_max > 0 and (tough <= 0 or tough > tough_max)) {
        setIfPresent(props, .Tough, tough_max);
    }
}

pub fn createCombatAttributes(
    assets: *const Assets,
    components: *const Components,
    entity_logic: EntityLogic,
    area_id: i32,
    world_level: i32,
    alloc: mem.Alloc,
) !?Entity.AttributeComponent {
    const prop_id = propertyId(components, entity_logic) orelse return null;
    const level = effectiveLevel(&assets.tables.area, components, area_id, world_level);
    const props = try assets.tables.getProps(prop_id, alloc.arena);
    if (props.len == 0) return null;

    setIfPresent(props, .Lv, level);
    applyMonsterGrowth(&assets.tables, props, components, level);
    applyWorldLevelBonus(props, components, level);
    normalizeLife(props);
    normalizeHardnessAndTough(props);

    return try Entity.AttributeComponent.createWithModes(
        props,
        hardnessModeId(components),
        rageModeId(components),
    );
}
