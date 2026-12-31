const std = @import("std");
const Assets = @import("../../data/Assets.zig");
const Components = @import("../../data/tables/entity_components/Components.zig");
const reward_helper = @import("reward.zig");
const PlayerInventoryComponent = @import("../component/player/PlayerInventoryComponent.zig");
const PlayerBasicComponent = @import("../component/player/PlayerBasicComponent.zig");
const Connection = @import("../../network/Connection.zig");
const mem = @import("../../mem.zig");
const common = @import("common");

const FileSystem = common.FileSystem;
const log = std.log.scoped(.world_reward);
const ExchangeReward = @import("../../data/tables/ExchangeReward.zig");
const WorldIndex = @import("../../data/WorldIndex.zig");

const basic_chest_items = [_]Item{
    .{ .id = 3, .count = 5 },
    .{ .id = 1, .count = 10 },
    .{ .id = 2, .count = 1000 },
    .{ .id = 43010001, .count = 1 },
    .{ .id = 36000001, .count = 1 },
};
const standard_chest_items = [_]Item{
    .{ .id = 3, .count = 10 },
    .{ .id = 1, .count = 20 },
    .{ .id = 2, .count = 2000 },
    .{ .id = 43010002, .count = 1 },
    .{ .id = 43020002, .count = 1 },
};
const advanced_chest_items = [_]Item{
    .{ .id = 3, .count = 20 },
    .{ .id = 1, .count = 30 },
    .{ .id = 2, .count = 3000 },
    .{ .id = 43010003, .count = 1 },
    .{ .id = 36000002, .count = 2 },
};
const premium_chest_items = [_]Item{
    .{ .id = 3, .count = 40 },
    .{ .id = 1, .count = 50 },
    .{ .id = 2, .count = 5000 },
    .{ .id = 43010003, .count = 2 },
    .{ .id = 36000003, .count = 2 },
};
const hook_chest_items = [_]Item{
    .{ .id = 3, .count = 10 },
    .{ .id = 1, .count = 20 },
    .{ .id = 2, .count = 2000 },
    .{ .id = 43010002, .count = 2 },
};

pub fn resolveChestFallback(
    fallback: WorldIndex.ChestFallback,
    items: *std.ArrayList(Item),
    arena: std.mem.Allocator,
) !void {
    const source: []const Item = switch (fallback) {
        .none => return,
        .basic => &basic_chest_items,
        .standard => &standard_chest_items,
        .advanced => &advanced_chest_items,
        .premium => &premium_chest_items,
        .hook => &hook_chest_items,
    };
    try items.appendSlice(arena, source);
}

pub fn grantChestFallback(
    fs: *FileSystem,
    conn: *Connection,
    io: std.Io,
    alloc: mem.Alloc,
    assets: *const Assets,
    inventory_comp: *PlayerInventoryComponent,
    basic_comp: *const PlayerBasicComponent,
    fallback: WorldIndex.ChestFallback,
) !void {
    return grantChestFallbackWithSave(fs, conn, io, alloc, assets, inventory_comp, basic_comp, fallback, null);
}

pub fn grantChestFallbackWithSave(
    fs: *FileSystem,
    conn: *Connection,
    io: std.Io,
    alloc: mem.Alloc,
    assets: *const Assets,
    inventory_comp: *PlayerInventoryComponent,
    basic_comp: *const PlayerBasicComponent,
    fallback: WorldIndex.ChestFallback,
    claim: ?FileSystem.Save,
) !void {
    if (fallback == .none) return;
    var items: std.ArrayList(Item) = .empty;
    try resolveChestFallback(fallback, &items, alloc.arena);
    try grantResolvedItemsWithSave(fs, conn, io, alloc, assets, inventory_comp, @constCast(basic_comp), 0, items.items, claim);
}

pub const Item = struct {
    id: i32,
    count: i32,
};

// Drop packages in these id bands ship with an empty DropPreview (verified
// against DropPackage.json: all 83 rows are blank). Rather than hide the chest
// entirely, fall back to the band's documented tier reward.
const range_basic_items = [_]Item{
    .{ .id = 3, .count = 10 },
    .{ .id = 1, .count = 20 },
    .{ .id = 2, .count = 2000 },
};
const range_mid_items = [_]Item{
    .{ .id = 3, .count = 10 },
    .{ .id = 1, .count = 20 },
    .{ .id = 2, .count = 3000 },
};
const range_high_items = [_]Item{
    .{ .id = 3, .count = 20 },
    .{ .id = 1, .count = 30 },
    .{ .id = 2, .count = 5000 },
};

pub fn emptyPackageFallback(package_id: i32) []const Item {
    // 1001-1009 name the chest tier directly; the scattered-supply packs
    // (2105/2201-2204/2602/4016) and the sonance-casket packs (1096-1100)
    // pay the standard band. 6010-6067 and 7010-7032 already ship previews,
    // so they are not listed here.
    return switch (package_id) {
        1001 => &range_basic_items,
        1002 => &standard_chest_items,
        1003 => &advanced_chest_items,
        1004 => &premium_chest_items,
        1005, 1006, 1007, 1008, 1009 => &range_mid_items,
        1096, 1097, 1098, 1099, 1100 => &range_mid_items,
        2105, 2201, 2202, 2203, 2204, 2602, 4016 => &range_basic_items,
        else => &.{},
    };
}

pub fn hasEmptyPackageFallback(package_id: i32) bool {
    return emptyPackageFallback(package_id).len != 0;
}

// 4.0 ships several id bands whose drop rows exist but whose DropPreview was
// stripped when the client was packaged (animals 2604/2605/2777, the Map 906
// monster pack 52001011, boss repeat packs 201-220/301/10100-10240, silent-area
// rewards 14001001-14001141, standard world chests). Those rows resolve to
// nothing, so the chest/animal opens and pays no items. This is the last tier
// after the official DropPreview lookup: a band table, i.e. project rules
// derived from the 4.0 plan documents, NOT official numbers. Items 1-4 are
// currencies (exp/coin/cash_coin/rare_coin) paid through basic_info; the rest
// go to the inventory.
const band_animal_light_items = [_]Item{
    .{ .id = 42300010, .count = 2 },
};
const band_animal_heavy_items = [_]Item{
    .{ .id = 42300010, .count = 3 },
};
const band_animal_armored_items = [_]Item{
    .{ .id = 42300010, .count = 2 },
    .{ .id = 2, .count = 50 },
};
const band_monster_items = [_]Item{
    .{ .id = 2, .count = 200 },
    .{ .id = 41100011, .count = 1 },
};
const band_boss_normal_items = [_]Item{
    .{ .id = 1, .count = 450 },
    .{ .id = 2, .count = 20000 },
    .{ .id = 43010002, .count = 4 },
    .{ .id = 43020002, .count = 4 },
};
const band_boss_first_items = [_]Item{
    .{ .id = 1, .count = 450 },
    .{ .id = 2, .count = 20000 },
    .{ .id = 3, .count = 20 },
    .{ .id = 43010002, .count = 4 },
    .{ .id = 43020002, .count = 4 },
};
const band_silent_items = [_]Item{
    .{ .id = 1, .count = 450 },
    .{ .id = 2, .count = 16000 },
    .{ .id = 36000004, .count = 4 },
    .{ .id = 36000014, .count = 20 },
};
const band_silent_first_items = [_]Item{
    .{ .id = 1, .count = 650 },
    .{ .id = 2, .count = 20000 },
    .{ .id = 3, .count = 20 },
    .{ .id = 36000004, .count = 4 },
    .{ .id = 36000014, .count = 20 },
};
const band_chest_items = [_]Item{
    .{ .id = 3, .count = 10 },
    .{ .id = 1, .count = 20 },
    .{ .id = 2, .count = 4000 },
};

pub fn bandFallback(reward_id: i32) []const Item {
    return switch (reward_id) {
        2604 => &band_animal_light_items,
        2605 => &band_animal_heavy_items,
        2777 => &band_animal_armored_items,
        52001011 => &band_monster_items,
        201...210, 301, 10100, 10110, 10120, 10150, 10160, 10170, 10190, 10200, 10230, 10240 => &band_boss_normal_items,
        211...220, 10101, 10111, 10121, 10151, 10161, 10171, 10191, 10201, 10231, 10241 => &band_boss_first_items,
        14001001...14001029 => &band_silent_items,
        14001101...14001141 => &band_silent_first_items,
        1004 => &premium_chest_items,
        1408, 1409, 145000100 => &band_chest_items,
        else => &.{},
    };
}

fn resolvePackage(
    assets: *const Assets,
    package_id: i32,
    world_level: i32,
    items: *std.ArrayList(Item),
    arena: std.mem.Allocator,
) !void {
    if (package_id <= 0) return;
    const package = assets.tables.drop_package.getDataById(package_id) orelse return;

    var preview_count: usize = 0;
    const before_len = items.items.len;
    var iterator = package.DropPreview.map.iterator();
    while (iterator.next()) |entry| {
        const id = entry.key_ptr.*;
        if (id <= 0) continue;
        preview_count += 1;
        if (reward_helper.isRoleUnlockPreview(assets, id)) continue;
        const raw = entry.value_ptr.*;
        if (raw > 0) {
            try items.append(arena, .{ .id = id, .count = raw });
        } else if (reward_helper.isValidDropItem(assets, id)) {
            try items.append(arena, .{
                .id = id,
                .count = reward_helper.resolveZeroCountItem(id, world_level),
            });
        }
    }
    if (preview_count == 0 or items.items.len == before_len) {
        try items.appendSlice(arena, emptyPackageFallback(package_id));
    }
}

pub fn resolveReward(
    assets: *const Assets,
    reward_id: i32,
    items: *std.ArrayList(Item),
    arena: std.mem.Allocator,
) !void {
    return resolveRewardAtWorldLevel(assets, reward_id, 1, items, arena);
}

pub fn resolveRewardAtWorldLevel(
    assets: *const Assets,
    reward_id: i32,
    world_level: i32,
    items: *std.ArrayList(Item),
    arena: std.mem.Allocator,
) !void {
    if (reward_id == 0) return;

    var package_id = reward_id;
    if (assets.tables.reward_config.getDataById(reward_id)) |config| {
        package_id = config.Reward;
    }
    try resolvePackage(assets, package_id, world_level, items, arena);
    if (items.items.len == 0) {
        // The band is keyed by the reward id the caller named; reward_config
        // mappings to an empty package stay covered by emptyPackageFallback.
        try items.appendSlice(arena, bandFallback(reward_id));
    }
}

fn selectFromTierMap(map: anytype, world_level: i32) ?i32 {
    var best_key: i32 = 0;
    var best_value: i32 = 0;
    var min_key: i32 = 0;
    var min_value: i32 = 0;

    var iterator = map.map.iterator();
    while (iterator.next()) |entry| {
        const key = entry.key_ptr.*;
        const value = entry.value_ptr.*;
        if (key <= 0 or value <= 0) continue;
        if (min_key == 0 or key < min_key) {
            min_key = key;
            min_value = value;
        }
        if (key <= world_level and (best_key == 0 or key > best_key)) {
            best_key = key;
            best_value = value;
        }
    }
    if (best_key != 0) return best_value;
    if (min_key != 0) return min_value;
    return null;
}

pub fn selectExchangePackage(row: ExchangeReward, world_level: i32) ?i32 {
    const wl = if (world_level > 0) world_level else 1;
    if (selectFromTierMap(row.RewardId, wl)) |package_id| return package_id;
    if (selectFromTierMap(row.RewardIdCalabash, wl)) |package_id| return package_id;
    return null;
}

pub fn resolveExchangeReward(
    assets: *const Assets,
    exchange_id: i32,
    world_level: i32,
    items: *std.ArrayList(Item),
    arena: std.mem.Allocator,
) !void {
    if (exchange_id <= 0) return;
    // HD-02: both no-sound exchange rows (14001011/14001027) map to packages
    // whose preview is a placeholder; the verified base reward is the silent
    // band fallback (SOL3-8 base + tuner/tube items).
    if (exchange_id == 14001011 or exchange_id == 14001027) {
        try items.appendSlice(arena, bandFallback(exchange_id));
        return;
    }
    if (assets.tables.exchange_reward.getDataById(exchange_id)) |row| {
        const package_id = selectExchangePackage(row, world_level) orelse return;
        const before_len = items.items.len;
        try resolvePackage(assets, package_id, world_level, items, arena);
        if (items.items.len == before_len) try items.appendSlice(arena, bandFallback(exchange_id));
        return;
    }
    try resolveRewardAtWorldLevel(assets, exchange_id, world_level, items, arena);
}

pub fn hasResolvableSource(assets: *const Assets, reward_id: i32) bool {
    if (reward_id == 0) return false;

    var package_id = reward_id;
    if (assets.tables.reward_config.getDataById(reward_id)) |config| {
        package_id = config.Reward;
    }

    if (assets.tables.drop_package.getDataById(package_id)) |package| {
        var iterator = package.DropPreview.map.iterator();
        while (iterator.next()) |entry| {
            const id = entry.key_ptr.*;
            if (id <= 0) continue;
            // Role unlocks count as a source (see reward.hasResolvableItems);
            // the item list itself skips them in resolvePackage.
            if (entry.value_ptr.* > 0 or reward_helper.isValidDropItem(assets, id)) return true;
        }
    }

    // Packs without a preview still pay their band fallback, so a monster or
    // chest bound to one of them must not be skipped as "no reward source".
    if (hasEmptyPackageFallback(package_id)) return true;
    return bandFallback(reward_id).len != 0;
}

fn grantResolvedItemsWithSave(
    fs: *FileSystem,
    conn: *Connection,
    io: std.Io,
    alloc: mem.Alloc,
    assets: *const Assets,
    inventory_comp: *PlayerInventoryComponent,
    basic_comp: *PlayerBasicComponent,
    reward_id: i32,
    items: []const Item,
    claim: ?FileSystem.Save,
) !void {
    if (items.len == 0) {
        log.warn("reward {d} resolved to no items", .{reward_id});
        if (claim) |save| try fs.writeRewards(&.{save});
        return;
    }

    var valid: std.ArrayList(reward_helper.Item) = .empty;
    for (items) |item| {
        if (item.id <= 0 or item.count <= 0) continue;
        try valid.append(alloc.arena, .{ .id = item.id, .count = item.count });
    }
    if (valid.items.len == 0) {
        log.warn("reward {d} resolved to no valid items", .{reward_id});
        if (claim) |save| try fs.writeRewards(&.{save});
        return;
    }

    reward_helper.grantItems(
        fs,
        conn,
        io,
        alloc,
        assets,
        inventory_comp,
        basic_comp,
        reward_id,
        valid.items,
        claim,
    ) catch |err| {
        log.err("failed to grant reward {d} items: {t}", .{ reward_id, err });
        return err;
    };
}

pub fn grantReward(
    fs: *FileSystem,
    conn: *Connection,
    io: std.Io,
    alloc: mem.Alloc,
    assets: *const Assets,
    inventory_comp: *PlayerInventoryComponent,
    basic_comp: *PlayerBasicComponent,
    reward_id: i32,
) !void {
    return grantRewardWithSave(fs, conn, io, alloc, assets, inventory_comp, basic_comp, reward_id, null);
}

pub fn grantRewardWithSave(
    fs: *FileSystem,
    conn: *Connection,
    io: std.Io,
    alloc: mem.Alloc,
    assets: *const Assets,
    inventory_comp: *PlayerInventoryComponent,
    basic_comp: *PlayerBasicComponent,
    reward_id: i32,
    claim: ?FileSystem.Save,
) !void {
    var items: std.ArrayList(Item) = .empty;
    try resolveRewardAtWorldLevel(
        assets,
        reward_id,
        basic_comp.info.attributes.cur_world_level,
        &items,
        alloc.arena,
    );
    try grantResolvedItemsWithSave(fs, conn, io, alloc, assets, inventory_comp, basic_comp, reward_id, items.items, claim);
}

pub fn grantExchangeReward(
    fs: *FileSystem,
    conn: *Connection,
    io: std.Io,
    alloc: mem.Alloc,
    assets: *const Assets,
    inventory_comp: *PlayerInventoryComponent,
    basic_comp: *PlayerBasicComponent,
    reward_id: i32,
    world_level: i32,
) !void {
    return grantExchangeRewardWithSave(fs, conn, io, alloc, assets, inventory_comp, basic_comp, reward_id, world_level, null);
}

pub fn grantExchangeRewardWithSave(
    fs: *FileSystem,
    conn: *Connection,
    io: std.Io,
    alloc: mem.Alloc,
    assets: *const Assets,
    inventory_comp: *PlayerInventoryComponent,
    basic_comp: *PlayerBasicComponent,
    reward_id: i32,
    world_level: i32,
    claim: ?FileSystem.Save,
) !void {
    var items: std.ArrayList(Item) = .empty;
    try resolveExchangeReward(assets, reward_id, world_level, &items, alloc.arena);
    try grantResolvedItemsWithSave(fs, conn, io, alloc, assets, inventory_comp, basic_comp, reward_id, items.items, claim);
}

pub const EntityReward = struct {
    reward_id: i32,
    map_id: i32,
    area_id: i32,
    blueprint_type: []const u8,
    exact: bool = false,
};

pub fn findEntityReward(
    assets: *const Assets,
    map_hint: i32,
    entity_id: i64,
) ?EntityReward {
    var exact_match: ?EntityReward = null;
    var fallback: ?EntityReward = null;
    var fallback_count: usize = 0;

    for (assets.tables.level_entity_config.items) |row| {
        if (row.EntityId != entity_id) continue;

        const reward_id = entityRewardId(assets, row.ComponentsData, row.BlueprintType);
        const candidate = EntityReward{
            .reward_id = reward_id,
            .map_id = row.MapId,
            .area_id = row.AreaId,
            .blueprint_type = row.BlueprintType,
            .exact = row.MapId == map_hint,
        };

        if (row.MapId == map_hint) {
            if (reward_id != 0) return candidate;
            if (exact_match == null) exact_match = candidate;
            continue;
        }

        fallback_count += 1;
        if (fallback == null or
            (isRewardEntityBlueprint(assets, candidate.blueprint_type) and
                !isRewardEntityBlueprint(assets, fallback.?.blueprint_type)))
        {
            fallback = candidate;
        }
    }

    if (exact_match) |value| return value;
    if (fallback_count == 1) return fallback;
    return null;
}

fn isRewardEntityBlueprint(assets: *const Assets, blueprint_type: []const u8) bool {
    for (assets.tables.blueprint_config.items) |blueprint| {
        if (!std.mem.eql(u8, blueprint.BlueprintType, blueprint_type)) continue;
        return switch (blueprint.EntityType) {
            .TreasureBox, .HookTreasureBox, .VisionTreasureBox, .LevelPlayReward => true,
            else => false,
        };
    }
    return false;
}

fn entityRewardId(
    assets: *const Assets,
    components: Components,
    blueprint_type: []const u8,
) i32 {
    if (componentRewardId(components)) |reward_id| return reward_id;

    for (assets.tables.template_config.items) |template| {
        if (!std.mem.eql(u8, template.BlueprintType, blueprint_type)) continue;
        return componentRewardId(template.ComponentsData) orelse 0;
    }
    return 0;
}

fn componentRewardId(components: Components) ?i32 {
    const reward = components.RewardComponent orelse return null;
    if (reward.Disabled orelse false) return 0;
    return reward.RewardId orelse 0;
}
