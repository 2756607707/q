const std = @import("std");
const pb = @import("proto").pb;
const Assets = @import("../../data/Assets.zig");
const IllustratedInfo = @import("../../fs/IllustratedInfo.zig");
const PlayerInventoryComponent = @import("../component/player/PlayerInventoryComponent.zig");

const Allocator = std.mem.Allocator;

pub const seed_create_time: u32 = 1_700_000_000;

pub fn photoSubTypeForId(assets: *const Assets, id: i32) ?pb.PhotographSubType {
    const row = assets.tables.photograph_handbook.getDataById(id) orelse return null;
    const plot = assets.tables.plot_type.getDataById(row.Type) orelse return null;
    return std.enums.fromInt(pb.PhotographSubType, plot.Type);
}

pub fn isCatalogId(type_value: i32, id: i32, assets: *const Assets) bool {
    if (id <= 0) return false;
    const illustrated_type = IllustratedInfo.validType(type_value) orelse return false;
    return switch (illustrated_type) {
        .Monster => blk: {
            const row = assets.tables.monster_handbook.getDataById(id) orelse break :blk false;
            break :blk !row.IsSkin;
        },
        .VocalCorpse => assets.tables.phantom_handbook.getDataById(id) != null,
        .ViewPoint => assets.tables.geography_handbook.getDataById(id) != null,
        .Weapon => blk: {
            if (assets.tables.weapon_conf.getDataById(id)) |row| {
                if (row.IsShow) break :blk true;
            }
            if (assets.tables.weapon_skin.getDataById(id)) |row| {
                if (row.IsShow) break :blk true;
            }
            break :blk false;
        },
        .Animal => assets.tables.animal_handbook.getDataById(id) != null,
        .Item => assets.tables.item_handbook.getDataById(id) != null,
        .Chip => assets.tables.chip_handbook.getDataById(id) != null,
        .Photograph => assets.tables.photograph_handbook.getDataById(id) != null,
        .Noun => assets.tables.noun_handbook.getDataById(id) != null,
    };
}

fn applyPhotoSubType(entry: *pb.IllustratedEntry, type_value: i32, id: i32, assets: *const Assets) void {
    if (type_value != @intFromEnum(pb.IllustratedType.Photograph)) return;
    const subtype = photoSubTypeForId(assets, id) orelse pb.PhotographSubType.PhotographSub;
    entry.SubType = .{ .PhotographSubType = subtype };
}

pub fn toPbEntry(
    assets: *const Assets,
    type_value: i32,
    record: IllustratedInfo.Record,
) pb.IllustratedEntry {
    var entry = IllustratedInfo.toPbEntry(record);
    applyPhotoSubType(&entry, type_value, record.id, assets);
    return entry;
}

fn itemNum(inventory_comp: *const PlayerInventoryComponent, id: i32) i32 {
    const count = inventory_comp.info.normalItemCount(id);
    return if (count > 0) count else 1;
}

fn makeSeedEntry(
    type_value: i32,
    id: i32,
    assets: *const Assets,
    inventory_comp: *const PlayerInventoryComponent,
) pb.IllustratedEntry {
    const illustrated_type = IllustratedInfo.validType(type_value);
    const is_item = if (illustrated_type) |t| t == .Item else false;
    const num: i32 = if (is_item)
        itemNum(inventory_comp, id)
    else
        1;
    var entry: pb.IllustratedEntry = .{
        .Id = id,
        .CreateTime = seed_create_time,
        .Num = num,
        .IsRead = true,
    };
    applyPhotoSubType(&entry, type_value, id, assets);
    return entry;
}

pub fn catalogEntryForId(
    type_value: i32,
    id: i32,
    assets: *const Assets,
    inventory_comp: *const PlayerInventoryComponent,
) ?pb.IllustratedEntry {
    if (!isCatalogId(type_value, id, assets)) return null;
    return makeSeedEntry(type_value, id, assets, inventory_comp);
}

pub fn seedEntriesForType(
    type_value: i32,
    arena: Allocator,
    assets: *const Assets,
    inventory_comp: *const PlayerInventoryComponent,
) !std.ArrayList(pb.IllustratedEntry) {
    var entries: std.ArrayList(pb.IllustratedEntry) = .empty;
    const illustrated_type = IllustratedInfo.validType(type_value) orelse return entries;

    switch (illustrated_type) {
        .Monster => {
            for (assets.tables.monster_handbook.items) |row| {
                if (row.IsSkin) continue;
                try entries.append(arena, makeSeedEntry(type_value, row.Id, assets, inventory_comp));
            }
        },
        .VocalCorpse => {
            for (assets.tables.phantom_handbook.items) |row| {
                try entries.append(arena, makeSeedEntry(type_value, row.Id, assets, inventory_comp));
            }
        },
        .ViewPoint => {
            for (assets.tables.geography_handbook.items) |row| {
                try entries.append(arena, makeSeedEntry(type_value, row.Id, assets, inventory_comp));
            }
        },
        .Weapon => {
            for (assets.tables.weapon_conf.items) |row| {
                if (!row.IsShow) continue;
                try entries.append(arena, makeSeedEntry(type_value, row.ItemId, assets, inventory_comp));
            }
            for (assets.tables.weapon_skin.items) |row| {
                if (!row.IsShow) continue;
                try entries.append(arena, makeSeedEntry(type_value, row.Id, assets, inventory_comp));
            }
        },
        .Animal => {
            for (assets.tables.animal_handbook.items) |row| {
                try entries.append(arena, makeSeedEntry(type_value, row.Id, assets, inventory_comp));
            }
        },
        .Item => {
            for (assets.tables.item_handbook.items) |row| {
                try entries.append(arena, makeSeedEntry(type_value, row.Id, assets, inventory_comp));
            }
        },
        .Chip => {
            for (assets.tables.chip_handbook.items) |row| {
                try entries.append(arena, makeSeedEntry(type_value, row.Id, assets, inventory_comp));
            }
        },
        .Photograph => {
            for (assets.tables.photograph_handbook.items) |row| {
                try entries.append(arena, makeSeedEntry(type_value, row.Id, assets, inventory_comp));
            }
        },
        .Noun => {
            for (assets.tables.noun_handbook.items) |row| {
                try entries.append(arena, makeSeedEntry(type_value, row.Id, assets, inventory_comp));
            }
        },
    }
    return entries;
}
