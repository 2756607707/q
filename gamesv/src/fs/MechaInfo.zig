const MechaInfo = @This();
const std = @import("std");
const Assets = @import("../data/Assets.zig");

const Allocator = std.mem.Allocator;

pub const data_path = "mecha_info";

pub const IntInt = struct { i32, i32 };
pub const ArrayIntInt = []struct { i32, i32 };

pub const LevelProp = struct {
    level: i32,
    props: ArrayIntInt = &.{},
};

pub const SkillNode = struct {
    node_id: i32,
    active: bool,
    skill_id: i32,
};

pub const Growth = struct {
    model_id: i32,
    level: i32 = 1,
    exp: i32 = 0,
    skill_levels: ArrayIntInt = &.{},
    levels_prop: []LevelProp = &.{},
    add_prop: ArrayIntInt = &.{},
    free_stunt_slots: []i32 = &.{},
    dynamic_stunts: []i32 = &.{},
    unlocked_free_stunts: []i32 = &.{},
    unlocked_dynamic_stunts: []i32 = &.{},
};

pub const Paint = union(enum) {
    none,
    dye: []i32,
    chroma: i32,
};

pub const PartPaint = struct {
    part_id: i32,
    paint: Paint = .none,
};

pub const Suit = struct {
    model_id: i32,
    parts: []i32 = &.{},
    part_paints: []PartPaint = &.{},
};

pub const Preset = struct {
    id: i32,
    name: []const u8,
    model_id: i32,
    parts: []PartPaint = &.{},
};

exp_item_gain_daily: i32 = 0,
growths: []Growth = &.{},
equipped_model: i32 = 0,
suits: []Suit = &.{},
presets: []Preset = &.{},
next_preset_id: i32 = 1,
owned_models: []i32 = &.{},
owned_parts: []i32 = &.{},
owned_dye_colors: []i32 = &.{},
owned_chromas: []i32 = &.{},
unlocked_scenes: []i32 = &.{},

pub fn isEmpty(info: MechaInfo) bool {
    return info.growths.len == 0 and
        info.suits.len == 0 and
        info.owned_models.len == 0 and
        info.owned_parts.len == 0 and
        info.owned_dye_colors.len == 0 and
        info.owned_chromas.len == 0 and
        info.unlocked_scenes.len == 0;
}

pub fn partPaint(gpa: Allocator, assets: *const Assets, part_id: i32) !PartPaint {
    for (assets.tables.mecha_part.items) |part| {
        if (part.Id != part_id) continue;
        if (part.DefaultChroma != 0) return .{ .part_id = part_id, .paint = .{ .chroma = part.DefaultChroma } };
        return .{ .part_id = part_id, .paint = .{ .dye = try gpa.dupe(i32, part.DefaultDyeColors) } };
    }
    return .{ .part_id = part_id };
}

fn defaultMechaSkills(
    gpa: Allocator,
    assets: *const Assets,
) !ArrayIntInt {
    var skills: std.ArrayList(IntInt) = .empty;
    errdefer skills.deinit(gpa);

    for (assets.tables.skill.items) |skill| {
        if (skill.SkillGroupId != 7101) continue;

        try skills.append(gpa, .{ skill.Id, 1 });
    }

    return skills.toOwnedSlice(gpa);
}

pub fn growthFor(gpa: Allocator, assets: *const Assets, model_id: i32) !Growth {
    var growth: Growth = .{ .model_id = model_id };
    growth.skill_levels = try defaultMechaSkills(gpa, assets);
    var levels: std.ArrayListUnmanaged(LevelProp) = .empty;
    var min_level: i32 = 0;

    for (assets.tables.mecha_level.items) |lvl| {
        if (lvl.ModelId != model_id) continue;
        if (min_level == 0 or lvl.Level < min_level) min_level = lvl.Level;

        const props = try gpa.alloc(IntInt, lvl.GrowthProp.len);
        for (props, lvl.GrowthProp) |*out, prop| {
            const rounded = @round(prop.Value);
            const clamped: i32 = if (!std.math.isFinite(rounded))
                0
            else
                @intFromFloat(std.math.clamp(rounded, @as(f64, @floatFromInt(std.math.minInt(i32))), @as(f64, @floatFromInt(std.math.maxInt(i32)))));
            out.* = .{ prop.Id, clamped };
        }
        try levels.append(gpa, .{ .level = lvl.Level, .props = props });
    }
    growth.level = if (min_level > 0) min_level else 1;
    growth.levels_prop = try levels.toOwnedSlice(gpa);

    for (assets.tables.mecha_model_stunt_info.items) |info| {
        if (info.Id != model_id) continue;

        var dynamic: std.ArrayListUnmanaged(i32) = .empty;
        var slot: usize = 1;
        while (slot <= info.DefaultDynamicStunts.map.count()) : (slot += 1) {
            var buf: [20]u8 = undefined;
            const key = try std.fmt.bufPrint(&buf, "{d}", .{slot});
            try dynamic.append(gpa, info.DefaultDynamicStunts.map.get(key) orelse 0);
        }

        growth.free_stunt_slots = try gpa.dupe(i32, info.DefaultFreeStunts);
        growth.dynamic_stunts = try dynamic.toOwnedSlice(gpa);
        growth.unlocked_free_stunts = try gpa.dupe(i32, info.FreeStunts);
        growth.unlocked_dynamic_stunts = try gpa.dupe(i32, info.DynamicStunts);
        break;
    }

    return growth;
}

pub fn suitFor(gpa: Allocator, assets: *const Assets, model: Assets.DataTables.MechaModel) !Suit {
    var parts: std.ArrayListUnmanaged(i32) = .empty;
    var paints: std.ArrayListUnmanaged(PartPaint) = .empty;

    for (assets.tables.mecha_part_type.items) |part_type| {
        var buf: [20]u8 = undefined;
        const key = try std.fmt.bufPrint(&buf, "{d}", .{part_type.Id});
        const part_id = model.DefaultPartItem.map.get(key) orelse continue;
        try parts.append(gpa, part_id);
        try paints.append(gpa, try partPaint(gpa, assets, part_id));
    }

    return .{
        .model_id = model.Id,
        .parts = try parts.toOwnedSlice(gpa),
        .part_paints = try paints.toOwnedSlice(gpa),
    };
}

fn collectIds(gpa: Allocator, items: anytype) ![]i32 {
    const ids = try gpa.alloc(i32, items.len);
    for (ids, items) |*id, item| id.* = item.Id;
    return ids;
}

pub fn addDefaults(info: *MechaInfo, gpa: Allocator, assets: *const Assets) !void {
    const models = assets.tables.mecha_model.items;

    const growths = try gpa.alloc(Growth, models.len);
    const suits = try gpa.alloc(Suit, models.len);
    for (models, growths, suits) |model, *growth, *suit| {
        growth.* = try growthFor(gpa, assets, model.Id);
        suit.* = try suitFor(gpa, assets, model);
    }

    info.growths = growths;
    info.suits = suits;
    info.equipped_model = if (models.len == 0) 0 else models[0].Id;
    info.owned_models = try collectIds(gpa, models);
    info.owned_parts = try collectIds(gpa, assets.tables.mecha_part.items);
    info.owned_dye_colors = try collectIds(gpa, assets.tables.mecha_dye_color.items);
    info.unlocked_scenes = try collectIds(gpa, assets.tables.mecha_scene.items);
}

pub fn deinit(info: MechaInfo, gpa: Allocator) void {
    std.zon.parse.free(gpa, info);
}
