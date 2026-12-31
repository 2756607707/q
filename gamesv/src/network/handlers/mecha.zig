const std = @import("std");
const pb = @import("proto").pb;
const mem = @import("../../mem.zig");
const Transaction = @import("../handlers.zig").Transaction;
const MechaInfo = @import("../../fs/MechaInfo.zig");
const PlayerMechaComponent = @import("../../logic/component/player/PlayerMechaComponent.zig");
const PlayerInventoryComponent = @import("../../logic/component/player/PlayerInventoryComponent.zig");
const PlayerBasicComponent = @import("../../logic/component/player/PlayerBasicComponent.zig");
const file_util = @import("../../fs/file_util.zig");
const item_txn = @import("../../logic/helpers/item_txn.zig");
const log_capture = @import("../../log_capture.zig");
const PlayerRoleComponent = @import("../../logic/component/player/PlayerRoleComponent.zig");
const PlayerWeaponComponent = @import("../../logic/component/player/PlayerWeaponComponent.zig");
const PlayerEchoComponent = @import("../../logic/component/player/PlayerEchoComponent.zig");
const RoleStats = @import("../../logic/helpers/role_stats.zig");
const RoleAttributeSync = @import("../helpers/role_attribute_sync.zig");
const Allocator = std.mem.Allocator;
const Scene = @import("../../logic/Scene.zig");
const Assets = @import("../../data/Assets.zig");
const FileSystem = @import("common").FileSystem;

fn intList(arena: Allocator, items: []const i32) !std.ArrayList(i32) {
    var list: std.ArrayList(i32) = .empty;
    try list.appendSlice(arena, items);
    return list;
}

fn propList(arena: Allocator, items: MechaInfo.ArrayIntInt) !std.ArrayList(pb.ArrayIntInt) {
    var list: std.ArrayList(pb.ArrayIntInt) = .empty;
    for (items) |item| {
        const key, const value = item;
        try list.append(arena, .{
            .Key = key,
            .Value = value,
        });
    }
    return list;
}

fn buildGrowth(arena: Allocator, growth: MechaInfo.Growth) !pb.MechaGrowthPb {
    var levels: std.ArrayList(pb.MechaLevelPropPb) = .empty;
    for (growth.levels_prop) |level| {
        try levels.append(arena, .{
            .Level = level.level,
            .Prop = try propList(arena, level.props),
        });
    }

    var skill_levels: std.ArrayList(pb.MapEntry(i32, i32)) = .empty;
    for (growth.skill_levels) |skill| {
        const key, const value = skill;
        try skill_levels.append(arena, .{
            .key = key,
            .value = value,
        });
    }

    return .{
        .ModelId = growth.model_id,
        .Level = growth.level,
        .SkillLevels = skill_levels,
        .LevelsProp = levels,
        .AddProp = try propList(arena, growth.add_prop),
        .FreeStuntSlots = try intList(arena, growth.free_stunt_slots),
        .DynamicStunts = try intList(arena, growth.dynamic_stunts),
        .UnlockedFreeStunts = try intList(arena, growth.unlocked_free_stunts),
        .UnlockedDynamicStunts = try intList(arena, growth.unlocked_dynamic_stunts),
    };
}

fn buildPaints(arena: Allocator, paints: []const MechaInfo.PartPaint) !std.ArrayList(pb.MechaPartPaintPb) {
    var list: std.ArrayList(pb.MechaPartPaintPb) = .empty;
    for (paints) |entry| {
        var out: pb.MechaPartPaintPb = .{ .PartId = entry.part_id };
        switch (entry.paint) {
            .none => {},
            .dye => |colors| out.kzM = .{ .Dye = .{ .ZoneColors = try intList(arena, colors) } },
            .chroma => |id| out.kzM = .{ .Chroma = .{ .ChromaId = id } },
        }
        try list.append(arena, out);
    }
    return list;
}

fn buildDiy(arena: Allocator, info: MechaInfo) !pb.MechaDiyPb {
    var suits: std.ArrayList(pb.MechaSuitPb) = .empty;
    for (info.suits) |suit| {
        try suits.append(arena, try buildSuit(arena, suit));
    }

    return .{
        .ModelEquipped = info.equipped_model,
        .Suits = suits,
        .PresetPlans = try buildPresets(arena, info.presets),
        .Owned = .{
            .ModelOwned = try intList(arena, info.owned_models),
            .PartOwned = try intList(arena, info.owned_parts),
            .DyeColorOwned = try intList(arena, info.owned_dye_colors),
            .ChromaOwned = try intList(arena, info.owned_chromas),
        },
        .SceneUnlocked = try intList(arena, info.unlocked_scenes),
    };
}

pub fn onMechaGrowthInfoRequest(
    txn: *Transaction(pb.MechaGrowthInfoRequest),
    alloc: mem.Alloc,
    mecha_comp: *PlayerMechaComponent,
) !void {
    var growths: std.ArrayList(pb.MechaGrowthPb) = .empty;
    for (mecha_comp.info.growths) |growth| {
        try growths.append(alloc.arena, try buildGrowth(alloc.arena, growth));
    }

    txn.respond(.{
        .ErrorCode = .Success,
        .Growths = growths,
        .ExpItemGainDaily = mecha_comp.info.exp_item_gain_daily,
    });
}

pub fn onMechaDiyInfoRequest(
    txn: *Transaction(pb.MechaDiyInfoRequest),
    alloc: mem.Alloc,
    mecha_comp: *PlayerMechaComponent,
) !void {
    txn.respond(.{
        .ErrorCode = .Success,
        .MechaDiy = try buildDiy(alloc.arena, mecha_comp.info),
    });
}

fn append(comptime T: type, gpa: Allocator, slice: *[]T, item: T) !void {
    slice.* = try gpa.realloc(slice.*, slice.len + 1);
    slice.*[slice.len - 1] = item;
}

fn removeAt(comptime T: type, gpa: Allocator, slice: *[]T, index: usize) !void {
    std.mem.copyForwards(T, slice.*[index..], slice.*[index + 1 ..]);
    slice.* = try gpa.realloc(slice.*, slice.len - 1);
}

fn has(ids: []const i32, id: i32) bool {
    return std.mem.indexOfScalar(i32, ids, id) != null;
}

fn findSuit(info: *MechaInfo, model_id: i32) ?*MechaInfo.Suit {
    for (info.suits) |*suit| {
        if (suit.model_id == model_id) return suit;
    }
    return null;
}

fn findPreset(info: *MechaInfo, id: i32) ?*MechaInfo.Preset {
    for (info.presets) |*preset| {
        if (preset.id == id) return preset;
    }
    return null;
}

fn freePaint(gpa: Allocator, paint: MechaInfo.Paint) void {
    switch (paint) {
        .dye => |colors| gpa.free(colors),
        .none, .chroma => {},
    }
}

fn freeParts(gpa: Allocator, parts: []MechaInfo.PartPaint) void {
    for (parts) |entry| freePaint(gpa, entry.paint);
    gpa.free(parts);
}

fn dupePaint(gpa: Allocator, paint: MechaInfo.Paint) !MechaInfo.Paint {
    return switch (paint) {
        .dye => |colors| .{ .dye = try gpa.dupe(i32, colors) },
        else => paint,
    };
}

fn setPaint(gpa: Allocator, paints: *[]MechaInfo.PartPaint, part_id: i32, paint: MechaInfo.Paint) !void {
    for (paints.*) |*entry| {
        if (entry.part_id != part_id) continue;
        freePaint(gpa, entry.paint);
        entry.paint = paint;
        return;
    }
    try append(MechaInfo.PartPaint, gpa, paints, .{ .part_id = part_id, .paint = paint });
}

fn fromPbPaint(gpa: Allocator, entry: pb.MechaPartPaintPb) !MechaInfo.Paint {
    const kind = entry.kzM orelse return .none;
    return switch (kind) {
        .Dye => |dye| if (dye) |d| .{ .dye = try gpa.dupe(i32, d.ZoneColors.items) } else .none,
        .Chroma => |chroma| if (chroma) |c| .{ .chroma = c.ChromaId } else .none,
    };
}

fn parsePaints(gpa: Allocator, entries: []const pb.MechaPartPaintPb) ![]MechaInfo.PartPaint {
    const parts = try gpa.alloc(MechaInfo.PartPaint, entries.len);
    var count: usize = 0;
    errdefer {
        for (parts[0..count]) |entry| freePaint(gpa, entry.paint);
        gpa.free(parts);
    }
    for (parts, entries) |*out, entry| {
        out.* = .{ .part_id = entry.PartId, .paint = try fromPbPaint(gpa, entry) };
        count += 1;
    }
    return parts;
}

fn equipPart(gpa: Allocator, assets: *const Assets, suit: *MechaInfo.Suit, type_id: i32, part_id: i32) !void {
    for (suit.parts, 0..) |old_id, i| {
        const old = assets.tables.mecha_part.getDataById(old_id) orelse continue;
        if (old.PartTypeId != type_id) continue;
        if (old_id == part_id) return;
        for (suit.part_paints, 0..) |entry, j| {
            if (entry.part_id != old_id) continue;
            freePaint(gpa, entry.paint);
            try removeAt(MechaInfo.PartPaint, gpa, &suit.part_paints, j);
            break;
        }
        try removeAt(i32, gpa, &suit.parts, i);
        break;
    }
    if (part_id == 0) return;
    try append(i32, gpa, &suit.parts, part_id);
    const default = try MechaInfo.partPaint(gpa, assets, part_id);
    try setPaint(gpa, &suit.part_paints, part_id, default.paint);
}

fn buildSuit(arena: Allocator, suit: MechaInfo.Suit) !pb.MechaSuitPb {
    return .{
        .ModelId = suit.model_id,
        .Parts = try intList(arena, suit.parts),
        .PartPaints = try buildPaints(arena, suit.part_paints),
    };
}

fn applySuit(
    conn: anytype,
    alloc: mem.Alloc,
    fs: *FileSystem,
    scene: *Scene,
    mechas: Scene.Query(&.{ Scene.Entity, *Scene.Entity.MechaComponent, *Scene.Entity.PlayerIDComponent }),
    comp: *PlayerMechaComponent,
    suit: *const MechaInfo.Suit,
    io: std.Io,
) !void {
    try comp.save(fs, alloc.arena);
    try conn.push(alloc.gpa, io, pb.MechaDiyEquippedChangeNotify{
        .ModelEquipped = comp.info.equipped_model,
        .Suit = try buildSuit(alloc.arena, suit.*),
    });

    if (suit.model_id != comp.info.equipped_model) return;

    var it = mechas.iterator;
    while (it.next()) |comps| {
        const entity: Scene.Entity, const mecha: *Scene.Entity.MechaComponent, const player_id: *Scene.Entity.PlayerIDComponent = comps;
        if (player_id.id != comp.player_id) continue;

        const Paint = Scene.Entity.MechaComponent.MechaPartPaint;
        var paints: std.ArrayList(Paint) = .empty;
        errdefer for (paints.items) |entry| {
            if (entry.MechaPaint) |mp| switch (mp) {
                .Dye => |dye| if (dye) |d| alloc.gpa.free(d.ZoneColors),
                .Chroma => {},
            };
        };
        for (suit.part_paints) |entry| {
            switch (entry.paint) {
                .none => {},
                .dye => |colors| {
                    const duped_colors = try alloc.gpa.dupe(i32, colors);
                    errdefer alloc.gpa.free(duped_colors);
                    try paints.append(alloc.arena, .{
                        .PartId = entry.part_id,
                        .MechaPaint = .{ .Dye = .{ .ZoneColors = duped_colors } },
                    });
                },
                .chroma => |id| try paints.append(alloc.arena, .{
                    .PartId = entry.part_id,
                    .MechaPaint = .{ .Chroma = .{ .ChromaId = id } },
                }),
            }
        }

        const next_parts = try alloc.gpa.dupe(i32, suit.parts);
        errdefer alloc.gpa.free(next_parts);
        const next_paints = try alloc.gpa.dupe(Paint, paints.items);

        for (mecha.suit.PartPaints) |old| {
            if (old.MechaPaint == null) continue;
            switch (old.MechaPaint.?) {
                .Dye => |dye| if (dye) |d| alloc.gpa.free(d.ZoneColors),
                .Chroma => {},
            }
        }
        alloc.gpa.free(mecha.suit.PartPaints);
        alloc.gpa.free(mecha.suit.Parts);
        mecha.suit = .{
            .ModelId = suit.model_id,
            .Parts = next_parts,
            .PartPaints = next_paints,
        };

        try scene.saveComponents(fs, alloc.gpa, entity, &.{Scene.Entity.MechaComponent});
        try conn.push(alloc.gpa, io, pb.MechaChangeSuitNotify{
            .EntityId = entity.net_id,
            .Suit = try buildSuit(alloc.arena, suit.*),
        });
    }
}

pub fn onMechaUseModelRequest(
    txn: *Transaction(pb.MechaUseModelRequest),
    alloc: mem.Alloc,
    fs: *FileSystem,
    scene: *Scene,
    mechas: Scene.Query(&.{ Scene.Entity, *Scene.Entity.MechaComponent, *Scene.Entity.PlayerIDComponent }),
    mecha_comp: *PlayerMechaComponent,
    io: std.Io,
) !void {
    const model_id = txn.message.ModelId;
    const suit = findSuit(&mecha_comp.info, model_id);
    if (suit == null or !has(mecha_comp.info.owned_models, model_id)) {
        txn.respond(.{ .ErrorCode = .MechaModelNotOwned });
        return;
    }

    mecha_comp.info.equipped_model = model_id;
    try applySuit(txn.conn, alloc, fs, scene, mechas, mecha_comp, suit.?, io);
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn onMechaChangePartRequest(
    txn: *Transaction(pb.MechaChangePartRequest),
    alloc: mem.Alloc,
    fs: *FileSystem,
    scene: *Scene,
    mechas: Scene.Query(&.{ Scene.Entity, *Scene.Entity.MechaComponent, *Scene.Entity.PlayerIDComponent }),
    assets: *const Assets,
    mecha_comp: *PlayerMechaComponent,
    io: std.Io,
) !void {
    const req = txn.message;
    const suit = findSuit(&mecha_comp.info, req.ModelId) orelse {
        txn.respond(.{ .ErrorCode = .MechaModelCfgNotFound });
        return;
    };

    if (req.PartId != 0) {
        const part = assets.tables.mecha_part.getDataById(req.PartId);
        const valid = if (part) |p|
            p.PartTypeId == req.PartTypeId and
                (p.LimitModels.len == 0 or has(p.LimitModels, req.ModelId)) and
                has(mecha_comp.info.owned_parts, req.PartId)
        else
            false;
        if (!valid) {
            txn.respond(.{ .ErrorCode = .MechaPartConflict });
            return;
        }
    }

    try equipPart(alloc.gpa, assets, suit, req.PartTypeId, req.PartId);
    try applySuit(txn.conn, alloc, fs, scene, mechas, mecha_comp, suit, io);
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn onMechaPaintPartRequest(
    txn: *Transaction(pb.MechaPaintPartRequest),
    alloc: mem.Alloc,
    fs: *FileSystem,
    scene: *Scene,
    mechas: Scene.Query(&.{ Scene.Entity, *Scene.Entity.MechaComponent, *Scene.Entity.PlayerIDComponent }),
    mecha_comp: *PlayerMechaComponent,
    io: std.Io,
) !void {
    const req = txn.message;
    const suit = findSuit(&mecha_comp.info, req.ModelId) orelse {
        txn.respond(.{ .ErrorCode = .MechaModelCfgNotFound });
        return;
    };

    for (req.Paints.items) |entry| {
        const part_id = if (entry.PartId != 0) entry.PartId else req.PartId;
        if (!has(suit.parts, part_id)) continue;
        try setPaint(alloc.gpa, &suit.part_paints, part_id, try fromPbPaint(alloc.gpa, entry));
    }

    try applySuit(txn.conn, alloc, fs, scene, mechas, mecha_comp, suit, io);
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn onMechaSaveSuitRequest(
    txn: *Transaction(pb.MechaSaveSuitRequest),
    alloc: mem.Alloc,
    fs: *FileSystem,
    scene: *Scene,
    mechas: Scene.Query(&.{ Scene.Entity, *Scene.Entity.MechaComponent, *Scene.Entity.PlayerIDComponent }),
    assets: *const Assets,
    mecha_comp: *PlayerMechaComponent,
    io: std.Io,
) !void {
    const req = txn.message;
    const info = &mecha_comp.info;

    const suit = findSuit(info, req.ModelId) orelse {
        txn.respond(.{ .ErrorCode = .MechaModelCfgNotFound });
        return;
    };

    if (!has(info.owned_models, req.ModelId)) {
        txn.respond(.{ .ErrorCode = .MechaModelNotOwned });
        return;
    }

    for (req.Parts.items) |part_id| {
        if (part_id == 0) continue;

        const part = assets.tables.mecha_part.getDataById(part_id) orelse {
            txn.respond(.{ .ErrorCode = .MechaPartCfgNotFound });
            return;
        };

        if ((part.LimitModels.len != 0 and !has(part.LimitModels, req.ModelId)) or
            !has(info.owned_parts, part_id))
        {
            txn.respond(.{ .ErrorCode = .MechaPartNotOwned });
            return;
        }
    }

    for (req.Parts.items) |part_id| {
        if (part_id == 0) continue;
        const part = assets.tables.mecha_part.getDataById(part_id).?;
        try equipPart(alloc.gpa, assets, suit, part.PartTypeId, part_id);
    }

    for (req.PartPaints.items) |entry| {
        if (!has(suit.parts, entry.PartId)) continue;

        const paint = try fromPbPaint(alloc.gpa, entry);
        try setPaint(alloc.gpa, &suit.part_paints, entry.PartId, paint);
    }

    try applySuit(txn.conn, alloc, fs, scene, mechas, mecha_comp, suit, io);
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn onMechaPaintZoneMultiRequest(
    txn: *Transaction(pb.MechaPaintZoneMultiRequest),
    alloc: mem.Alloc,
    fs: *FileSystem,
    scene: *Scene,
    mechas: Scene.Query(&.{ Scene.Entity, *Scene.Entity.MechaComponent, *Scene.Entity.PlayerIDComponent }),
    assets: *const Assets,
    mecha_comp: *PlayerMechaComponent,
    io: std.Io,
) !void {
    const req = txn.message;
    const suit = findSuit(&mecha_comp.info, req.ModelId);
    if (suit == null or req.ZoneId < 1 or req.ZoneId > assets.tables.mecha_dye_zone.items.len) {
        txn.respond(.{ .ErrorCode = .MechaPaintConflict });
        return;
    }
    const zone: usize = @intCast(req.ZoneId - 1);

    for (req.Paints.items) |paint| {
        if (!has(suit.?.parts, paint.PartId) or !has(mecha_comp.info.owned_dye_colors, paint.ColorId)) continue;
        const part = assets.tables.mecha_part.getDataById(paint.PartId) orelse continue;

        var colors: []const i32 = part.DefaultDyeColors;
        for (suit.?.part_paints) |entry| {
            if (entry.part_id == paint.PartId and entry.paint == .dye) colors = entry.paint.dye;
        }

        const next = try alloc.gpa.alloc(i32, @max(colors.len, zone + 1));
        errdefer alloc.gpa.free(next);
        @memset(next, 0);
        @memcpy(next[0..colors.len], colors);
        next[zone] = paint.ColorId;
        try setPaint(alloc.gpa, &suit.?.part_paints, paint.PartId, .{ .dye = next });
    }

    try applySuit(txn.conn, alloc, fs, scene, mechas, mecha_comp, suit.?, io);
    txn.respond(.{ .ErrorCode = .Success });
}

fn buildPresets(arena: Allocator, presets: []const MechaInfo.Preset) !std.ArrayList(pb.MechaPresetPlanPb) {
    var list: std.ArrayList(pb.MechaPresetPlanPb) = .empty;
    for (presets) |preset| {
        try list.append(arena, .{
            .Id = preset.id,
            .Name = preset.name,
            .ModelId = preset.model_id,
            .Parts = try buildPaints(arena, preset.parts),
        });
    }
    return list;
}

pub fn onMechaCreatePresetRequest(
    txn: *Transaction(pb.MechaCreatePresetRequest),
    alloc: mem.Alloc,
    fs: *FileSystem,
    mecha_comp: *PlayerMechaComponent,
) !void {
    const plan = txn.message.PresetPlan orelse {
        txn.respond(.{ .ErrorCode = .MechaPresetCfgNotFound });
        return;
    };
    if (plan.Name.len > 64 or plan.Parts.items.len > 64) {
        txn.respond(.{ .ErrorCode = .RequestParamError });
        return;
    }

    const name = try alloc.gpa.dupe(u8, plan.Name);
    errdefer alloc.gpa.free(name);
    const parts = try parsePaints(alloc.gpa, plan.Parts.items);
    errdefer freeParts(alloc.gpa, parts);

    try append(MechaInfo.Preset, alloc.gpa, &mecha_comp.info.presets, .{
        .id = mecha_comp.info.next_preset_id,
        .name = name,
        .model_id = plan.ModelId,
        .parts = parts,
    });
    mecha_comp.info.next_preset_id += 1;
    try mecha_comp.save(fs, alloc.arena);

    txn.respond(.{
        .ErrorCode = .Success,
        .PresetPlans = try buildPresets(alloc.arena, mecha_comp.info.presets),
    });
}

pub fn onMechaEditPresetRequest(
    txn: *Transaction(pb.MechaEditPresetRequest),
    alloc: mem.Alloc,
    fs: *FileSystem,
    mecha_comp: *PlayerMechaComponent,
) !void {
    const plan = txn.message.PresetPlan orelse {
        txn.respond(.{ .ErrorCode = .MechaPresetCfgNotFound });
        return;
    };
    const preset = findPreset(&mecha_comp.info, plan.Id) orelse {
        txn.respond(.{ .ErrorCode = .MechaPresetNotFound });
        return;
    };
    if (plan.Name.len > 64 or plan.Parts.items.len > 64) {
        txn.respond(.{ .ErrorCode = .RequestParamError });
        return;
    }

    const name = try alloc.gpa.dupe(u8, plan.Name);
    errdefer alloc.gpa.free(name);
    const parts = try parsePaints(alloc.gpa, plan.Parts.items);

    freeParts(alloc.gpa, preset.parts);
    alloc.gpa.free(preset.name);
    preset.name = name;
    preset.parts = parts;
    preset.model_id = plan.ModelId;

    try mecha_comp.save(fs, alloc.arena);
    txn.respond(.{
        .ErrorCode = .Success,
        .PresetPlans = try buildPresets(alloc.arena, mecha_comp.info.presets),
    });
}

pub fn onMechaDeletePresetRequest(
    txn: *Transaction(pb.MechaDeletePresetRequest),
    alloc: mem.Alloc,
    fs: *FileSystem,
    mecha_comp: *PlayerMechaComponent,
) !void {
    for (mecha_comp.info.presets, 0..) |preset, i| {
        if (preset.id != txn.message.Id) continue;
        freeParts(alloc.gpa, preset.parts);
        alloc.gpa.free(preset.name);
        try removeAt(MechaInfo.Preset, alloc.gpa, &mecha_comp.info.presets, i);
        try mecha_comp.save(fs, alloc.arena);
        txn.respond(.{
            .ErrorCode = .Success,
            .PresetPlans = try buildPresets(alloc.arena, mecha_comp.info.presets),
        });
        return;
    }
    txn.respond(.{ .ErrorCode = .MechaPresetNotFound });
}

pub fn onMechaApplyPresetRequest(
    txn: *Transaction(pb.MechaApplyPresetRequest),
    alloc: mem.Alloc,
    fs: *FileSystem,
    scene: *Scene,
    mechas: Scene.Query(&.{ Scene.Entity, *Scene.Entity.MechaComponent, *Scene.Entity.PlayerIDComponent }),
    assets: *const Assets,
    mecha_comp: *PlayerMechaComponent,
    io: std.Io,
) !void {
    const req = txn.message;
    const info = &mecha_comp.info;
    var missing: std.ArrayList(i32) = .empty;
    var target: ?*MechaInfo.Suit = null;

    if (req.PlayerPresetId != 0) {
        const preset = findPreset(info, req.PlayerPresetId) orelse {
            txn.respond(.{ .ErrorCode = .MechaPresetNotFound });
            return;
        };
        const suit = findSuit(info, preset.model_id) orelse {
            txn.respond(.{ .ErrorCode = .MechaModelNotOwned });
            return;
        };

        for (preset.parts) |entry| {
            const part = assets.tables.mecha_part.getDataById(entry.part_id) orelse continue;
            if (!has(info.owned_parts, entry.part_id)) {
                try missing.append(alloc.arena, entry.part_id);
                continue;
            }

            try equipPart(alloc.gpa, assets, suit, part.PartTypeId, entry.part_id);
            try setPaint(alloc.gpa, &suit.part_paints, entry.part_id, try dupePaint(alloc.gpa, entry.paint));
        }
        target = suit;
    } else if (assets.tables.mecha_preset.getDataById(req.OfficialPresetId)) |preset| {
        const suit = findSuit(info, preset.ModelId) orelse {
            txn.respond(.{ .ErrorCode = .MechaModelNotOwned });
            return;
        };
        for (assets.tables.mecha_preset_part.items) |row| {
            if (row.PresetId != preset.Id) continue;

            var part_id = row.PartId;
            if (part_id == 0) {
                for (suit.parts) |id| {
                    const part = assets.tables.mecha_part.getDataById(id) orelse continue;
                    if (part.PartTypeId == row.PartTypeId) part_id = id;
                }
            } else if (!has(info.owned_parts, part_id)) {
                try missing.append(alloc.arena, part_id);
                continue;
            } else {
                try equipPart(alloc.gpa, assets, suit, row.PartTypeId, part_id);
            }
            if (part_id == 0) continue;

            if (row.ChromaId != 0) {
                try setPaint(alloc.gpa, &suit.part_paints, part_id, .{ .chroma = row.ChromaId });
                continue;
            }
            const colors = try alloc.gpa.alloc(i32, row.DyeZoneColors.map.count());
            for (colors, 1..) |*color, zone| {
                var buf: [20]u8 = undefined;
                const key = try std.fmt.bufPrint(&buf, "{d}", .{zone});
                color.* = row.DyeZoneColors.map.get(key) orelse 0;
            }
            try setPaint(alloc.gpa, &suit.part_paints, part_id, .{ .dye = colors });
        }
        target = suit;
    }

    const suit = target orelse {
        txn.respond(.{ .ErrorCode = .MechaModelCfgNotFound });
        return;
    };
    try applySuit(txn.conn, alloc, fs, scene, mechas, mecha_comp, suit, io);
    txn.respond(.{ .ErrorCode = .Success, .MissingIds = missing });
}

/// Cost rule from 4.0's own tables: Skill.json gives the stunt its
/// SkillLevelGroupId; SkillLevel.json holds one row per level whose Consume map
/// is the price of that level (mecha stunts use {"88": N}, the skill-point item
/// named by CommonParam.MechaSkillPointItemId).
fn skillLevelRow(assets: *const Assets, skill_id: i32, target_level: i32) ?Assets.DataTables.SkillLevel {
    const skill = assets.tables.skill.getDataById(skill_id) orelse return null;
    for (assets.tables.skill_level.items) |row| {
        if (row.SkillLevelGroupId != skill.SkillLevelGroupId) continue;
        if (row.SkillId != target_level) continue;
        return row;
    }
    return null;
}

fn jsonIntParam(params: std.json.Value, key: []const u8) ?i32 {
    switch (params) {
        .object => |object| {
            const value = object.get(key) orelse return null;
            return switch (value) {
                .integer => |number| std.math.cast(i32, number) orelse null,
                .float => |number| blk: {
                    if (!std.math.isFinite(number)) break :blk null;
                    if (number < @as(f64, @floatFromInt(std.math.minInt(i32))) or number > @as(f64, @floatFromInt(std.math.maxInt(i32)))) break :blk null;
                    break :blk @as(i32, @intFromFloat(number));
                },
                else => null,
            };
        },
        else => return null,
    }
}

/// Mecha skill levels 2..5 are gated by SkillLevel.Condition rows of type
/// MechaLevel ({Id: model, Level: 5/10/15/18}) against the saved mecha level.
fn skillConditionMet(assets: *const Assets, condition_id: i32, model_id: i32, mecha_level: i32) bool {
    if (condition_id == 0) return true;
    const condition = assets.tables.condition.getDataById(condition_id) orelse return false;
    if (!std.mem.eql(u8, condition.Type, "MechaLevel")) return true;
    const required_model = jsonIntParam(condition.LimitParams, "Id") orelse 0;
    if (required_model != 0 and required_model != model_id) return false;
    const required_level = jsonIntParam(condition.LimitParams, "Level") orelse 1;
    return mecha_level >= required_level;
}

pub fn onMechaSkillUpRequest(
    txn: *Transaction(pb.MechaSkillUpRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    mecha_comp: *PlayerMechaComponent,
    inventory_comp: *PlayerInventoryComponent,
    basic_comp: *PlayerBasicComponent,
) !void {
    const req = txn.message;

    const skill = assets.tables.skill.getDataById(req.SkillId) orelse {
        txn.respond(.{ .ErrorCode = .MechaSkillCfgNotFound });
        return;
    };

    for (mecha_comp.info.growths) |*growth| {
        if (growth.model_id != req.ModelId) continue;

        for (growth.skill_levels) |*skill_level| {
            if (skill_level.@"0" != req.SkillId) continue;

            if (skill_level.@"1" >= skill.MaxSkillLevel) {
                txn.respond(.{ .ErrorCode = .MechaSkillLevelMax });
                return;
            }
            const next_level = skill_level.@"1" + 1;
            const level_row = skillLevelRow(assets, req.SkillId, next_level) orelse {
                txn.respond(.{ .ErrorCode = .MechaSkillLevelCfgNotFound });
                return;
            };
            if (!skillConditionMet(assets, level_row.Condition, growth.model_id, growth.level)) {
                txn.respond(.{ .ErrorCode = .MechaLevelNotEnough });
                return;
            }
            const consume = level_row.Consume;

            var consumes: std.ArrayList(item_txn.Item) = .empty;
            var iterator = consume.map.iterator();
            while (iterator.next()) |entry| {
                const item_id = entry.key_ptr.*;
                const count = entry.value_ptr.*;
                if (count <= 0) continue;
                if (inventory_comp.info.normalItemCount(item_id) < count) {
                    txn.respond(.{ .ErrorCode = .ErrRoleItemListNoEnough });
                    return;
                }
                try consumes.append(alloc.arena, .{ .id = item_id, .count = count });
            }

            const prev_level = skill_level.@"1";
            skill_level.@"1" = next_level;
            const save: FileSystem.Save = .{
                .path = try std.fmt.allocPrint(alloc.arena, "player/{d}/{s}", .{ mecha_comp.player_id, MechaInfo.data_path }),
                .content = try file_util.serializeZon(alloc.arena, mecha_comp.info),
            };
            const extras = [_]FileSystem.Save{save};
            _ = item_txn.transact(
                alloc,
                fs,
                txn.conn,
                io,
                assets,
                inventory_comp,
                basic_comp,
                consumes.items,
                &.{},
                &extras,
            ) catch |err| {
                skill_level.@"1" = prev_level;
                if (err == error.ConsumeNotEnough) {
                    txn.respond(.{ .ErrorCode = .ErrRoleItemListNoEnough });
                    return;
                }
                log_capture.err(.mecha_handler, "failed to commit mecha skill up for player {d}: {t}", .{ mecha_comp.player_id, err });
                txn.respond(.{ .ErrorCode = .InternalError });
                return;
            };
            txn.respond(.{
                .ErrorCode = .Success,
                .SkillId = req.SkillId,
                .Level = next_level,
            });
            return;
        }

        txn.respond(.{ .ErrorCode = .MechaSkillNotFound });
        return;
    }

    txn.respond(.{ .ErrorCode = .MechaModelCfgNotFound });
}

/// MechaLevel.json is the whole ladder: Exp is the price of reaching Level.
/// The client sends the level it wants; we climb from the saved level to it and
/// charge the sum in CommonParam.MechaExpItemId.
pub fn onMechaLevelUpRequest(
    txn: *Transaction(pb.MechaLevelUpRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    mecha_comp: *PlayerMechaComponent,
    inventory_comp: *PlayerInventoryComponent,
    basic_comp: *PlayerBasicComponent,
) !void {
    const req = txn.message;
    if (!has(mecha_comp.info.owned_models, req.ModelId)) {
        txn.respond(.{ .ErrorCode = .MechaModelNotOwned });
        return;
    }

    for (mecha_comp.info.growths) |*growth| {
        if (growth.model_id != req.ModelId) continue;

        if (req.TargetLevel <= growth.level) {
            txn.respond(.{ .ErrorCode = .MechaLevelNotEnough });
            return;
        }

        var need: i64 = 0;
        var level = growth.level;
        while (level < req.TargetLevel) : (level += 1) {
            const next = level + 1;
            var found = false;
            for (assets.tables.mecha_level.items) |row| {
                if (row.ModelId != req.ModelId or row.Level != next) continue;
                need += row.Exp;
                found = true;
                break;
            }
            if (!found) {
                txn.respond(.{ .ErrorCode = .MechaLevelCfgNotFound });
                return;
            }
        }

        const exp_item_id = assets.tables.common_params.MechaExpItemId;
        if (exp_item_id == 0 or need > std.math.maxInt(i32) or inventory_comp.info.normalItemCount(exp_item_id) < need) {
            txn.respond(.{ .ErrorCode = .ErrRoleItemListNoEnough });
            return;
        }
        const need_i32: i32 = @intCast(need);

        const prev_level = growth.level;
        const prev_exp = growth.exp;
        growth.level = req.TargetLevel;
        growth.exp = 0;
        const save: FileSystem.Save = .{
            .path = try std.fmt.allocPrint(alloc.arena, "player/{d}/{s}", .{ mecha_comp.player_id, MechaInfo.data_path }),
            .content = try file_util.serializeZon(alloc.arena, mecha_comp.info),
        };
        const extras = [_]FileSystem.Save{save};
        const consumes = [_]item_txn.Item{.{ .id = exp_item_id, .count = need_i32 }};
        _ = item_txn.transact(
            alloc,
            fs,
            txn.conn,
            io,
            assets,
            inventory_comp,
            basic_comp,
            &consumes,
            &.{},
            &extras,
        ) catch |err| {
            growth.level = prev_level;
            growth.exp = prev_exp;
            if (err == error.ConsumeNotEnough) {
                txn.respond(.{ .ErrorCode = .ErrRoleItemListNoEnough });
                return;
            }
            log_capture.err(.mecha_handler, "failed to commit mecha level up for player {d}: {t}", .{ mecha_comp.player_id, err });
            txn.respond(.{ .ErrorCode = .InternalError });
            return;
        };

        var prop: std.ArrayList(pb.ArrayIntInt) = .empty;
        for (assets.tables.mecha_level.items) |row| {
            if (row.ModelId != req.ModelId or row.Level != req.TargetLevel) continue;
            for (row.GrowthProp) |entry| {
                const rounded = @round(entry.Value);
                const clamped: i32 = if (!std.math.isFinite(rounded))
                    0
                else
                    @intFromFloat(std.math.clamp(rounded, @as(f64, @floatFromInt(std.math.minInt(i32))), @as(f64, @floatFromInt(std.math.maxInt(i32)))));
                try prop.append(alloc.arena, .{ .Key = entry.Id, .Value = clamped });
            }
            break;
        }

        txn.respond(.{
            .ErrorCode = .Success,
            .Level = growth.level,
            .ExpItemCost = need_i32,
            .Prop = prop,
        });
        return;
    }

    txn.respond(.{ .ErrorCode = .MechaModelCfgNotFound });
}

/// 4.0-only request (no 3.8 counterpart and none upstream). The default save
/// already grants the model with a level-1 growth and stock suit, so this is
/// an idempotent ensure: create whatever a partial save is missing and never
/// answer an error for a model the player already owns.
pub fn onMechaCreateRequest(
    txn: *Transaction(pb.MechaCreateRequest),
    alloc: mem.Alloc,
    fs: *FileSystem,
    assets: *const Assets,
    mecha_comp: *PlayerMechaComponent,
) !void {
    if (assets.tables.mecha_model.items.len == 0) {
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    }
    const model = assets.tables.mecha_model.items[0];
    var changed = false;

    if (!has(mecha_comp.info.owned_models, model.Id)) {
        try append(i32, alloc.gpa, &mecha_comp.info.owned_models, model.Id);
        changed = true;
    }

    var found_growth = false;
    for (mecha_comp.info.growths) |growth| {
        if (growth.model_id == model.Id) {
            found_growth = true;
            break;
        }
    }
    if (!found_growth) {
        try append(MechaInfo.Growth, alloc.gpa, &mecha_comp.info.growths, try MechaInfo.growthFor(alloc.gpa, assets, model.Id));
        changed = true;
    }

    var found_suit = false;
    for (mecha_comp.info.suits) |suit| {
        if (suit.model_id == model.Id) {
            found_suit = true;
            break;
        }
    }
    if (!found_suit) {
        try append(MechaInfo.Suit, alloc.gpa, &mecha_comp.info.suits, try MechaInfo.suitFor(alloc.gpa, assets, model));
        changed = true;
    }

    if (mecha_comp.info.equipped_model == 0) {
        mecha_comp.info.equipped_model = model.Id;
        changed = true;
    }

    if (changed) try mecha_comp.save(fs, alloc.arena);
    txn.respond(.{ .ErrorCode = .Success });
}

/// 4.0-only request (no 3.8 counterpart and none upstream). In 4.0 the driver
/// is the role the on-field mecha entity represents, not a persisted per-model
/// choice: the client names the mecha entity and the role that should drive it.
/// We retarget that entity's config/attributes/equipment/internal id to the role
/// and answer with MechaSwitchDriverNotify, which is how the client learns the
/// new driver id. The suit keeps the player's chosen model, so it is re-cleared
/// to the bound role's FSM but not rebuilt.
pub fn onMechaSwitchDriverRequest(
    txn: *Transaction(pb.MechaSwitchDriverRequest),
    alloc: mem.Alloc,
    fs: *FileSystem,
    scene: *Scene,
    assets: *const Assets,
    role_comp: *PlayerRoleComponent,
    weapon_comp: *PlayerWeaponComponent,
    echo_comp: *PlayerEchoComponent,
    mechas: Scene.Query(&.{
        Scene.Entity,
        *Scene.Entity.ConfigComponent,
        *Scene.Entity.MechaComponent,
        *Scene.Entity.AttributeComponent,
        *Scene.Entity.EquipComponent,
        *Scene.Entity.PlayerIDComponent,
    }),
    io: std.Io,
) !void {
    const req = txn.message;

    const role_info = role_comp.role_map.getPtr(req.RoleId) orelse {
        txn.respond(.{ .ErrorCode = .ErrMechaInvalidDriverId });
        return;
    };
    if (role_info.weapon == 0 or weapon_comp.weapon_map.get(role_info.weapon) == null) {
        txn.respond(.{ .ErrorCode = .ErrMechaCanNotBeDriver });
        return;
    }

    const item = mechas.byNetId(req.EntityId) orelse {
        txn.respond(.{ .ErrorCode = .ErrInvalidMecha });
        return;
    };
    const entity, const config, const mecha, const attr_comp, const equip, const pid = item;
    // The mecha entity must belong to this player and still be the mecha the
    // client sees; RoleId must not already be its driver.
    if (pid.id != scene.player_id or mecha.driver == req.RoleId) {
        txn.respond(.{ .ErrorCode = .ErrMechaAlreadyExist });
        return;
    }

    const weapon = weapon_comp.weapon_map.get(role_info.weapon) orelse {
        txn.respond(.{ .ErrorCode = .ErrInvalidMecha });
        return;
    };
    config.config_id = req.RoleId;
    mecha.driver = req.RoleId;
    equip.weapon_id = weapon.id;
    equip.weapon_breach_level = weapon.breach;

    try RoleStats.refreshAttributeComponent(alloc.gpa, assets, role_comp, req.RoleId, weapon_comp, echo_comp, attr_comp);

    try scene.saveComponents(fs, alloc.gpa, entity, &.{
        Scene.Entity.ConfigComponent,
        Scene.Entity.MechaComponent,
        Scene.Entity.AttributeComponent,
        Scene.Entity.EquipComponent,
    });
    try RoleAttributeSync.pushAttributeChange(txn, alloc, entity.net_id, attr_comp, io);

    txn.respond(.{ .ErrorCode = .Success });
    try txn.conn.push(alloc.gpa, io, pb.MechaSwitchDriverNotify{
        .EntityId = req.EntityId,
        .RoleId = req.RoleId,
    });
}

pub fn onMechaEquipFreeStuntRequest(
    txn: *Transaction(pb.MechaEquipFreeStuntRequest),
    alloc: mem.Alloc,
    fs: *FileSystem,
    mecha_comp: *PlayerMechaComponent,
) !void {
    const req = txn.message;

    for (mecha_comp.info.growths) |*growth| {
        if (growth.model_id != req.ModelId) continue;
        if (req.SlotIndex <= 0 or req.SlotIndex > growth.free_stunt_slots.len) {
            txn.respond(.{ .ErrorCode = .RequestParamError });
            return;
        }
        if (req.StuntId != 0 and !has(growth.unlocked_free_stunts, req.StuntId)) {
            txn.respond(.{ .ErrorCode = .MechaStuntNotOwned });
            return;
        }

        const target_slot: usize = @intCast(req.SlotIndex - 1);
        if (req.StuntId != 0) {
            for (growth.free_stunt_slots, 0..) |*stunt_id, index| {
                if (index != target_slot and stunt_id.* == req.StuntId) {
                    growth.free_stunt_slots[index] = growth.free_stunt_slots[target_slot];
                    break;
                }
            }
        }

        growth.free_stunt_slots[target_slot] = req.StuntId;
        try mecha_comp.save(fs, alloc.arena);
        txn.respond(.{
            .ErrorCode = .Success,
            .FreeStuntSlots = try intList(alloc.arena, growth.free_stunt_slots),
        });
        return;
    }

    txn.respond(.{ .ErrorCode = .MechaModelCfgNotFound });
}
