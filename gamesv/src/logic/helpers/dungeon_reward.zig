const std = @import("std");
const Assets = @import("../../data/Assets.zig");
const ExchangeReward = @import("../../data/tables/ExchangeReward.zig");
const IntMap = @import("../../data/tables/int_map.zig").IntMap;
const world_reward = @import("world_reward.zig");

pub const RawItem = struct {
    id: i32,
    count: i32,
};

fn selectFromMap(map: IntMap(i32, i32), world_level: i32) ?i32 {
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

/// Picks the world-level reward tier (largest key <= world level, else the
/// smallest configured key). Falls back to the Calabash tier map only when
/// the normal tier map is empty.
pub fn selectRewardPackage(er: ExchangeReward, world_level: i32) i32 {
    const wl = if (world_level > 0) world_level else 1;
    if (selectFromMap(er.RewardId, wl)) |package_id| return package_id;
    if (selectFromMap(er.RewardIdCalabash, wl)) |package_id| return package_id;
    return 0;
}

fn addClamped(a: i32, b: i32) i32 {
    const sum = @as(i64, a) + @as(i64, b);
    return @intCast(@min(sum, std.math.maxInt(i32)));
}

/// Only fixed preview entries with count > 0 whose id exists in ItemInfo are
/// granted. Random/zero-count placeholders and preview pseudo ids are skipped.
pub fn collectFixedItems(
    assets: *const Assets,
    package_id: i32,
    multiplier: i32,
    out: *std.ArrayList(RawItem),
    arena: std.mem.Allocator,
) !void {
    return collectFixedItemsFromTables(
        assets.tables.drop_package,
        assets.tables.item_info,
        package_id,
        multiplier,
        out,
        arena,
    );
}

pub fn collectFixedItemsFromTables(
    drop_packages: anytype,
    item_infos: anytype,
    package_id: i32,
    multiplier: i32,
    out: *std.ArrayList(RawItem),
    arena: std.mem.Allocator,
) !void {
    if (package_id <= 0) return;
    const package = drop_packages.getDataById(package_id) orelse return;
    const mult = if (multiplier > 0) multiplier else 1;

    var added = false;
    var iterator = package.DropPreview.map.iterator();
    while (iterator.next()) |entry| {
        const item_id = entry.key_ptr.*;
        const raw_count = entry.value_ptr.*;
        if (item_id <= 0 or raw_count <= 0) continue;
        if (item_infos.getDataById(item_id) == null) continue;

        const scaled = @as(i64, raw_count) * @as(i64, mult);
        if (scaled <= 0) continue;
        const count: i32 = @intCast(@min(scaled, std.math.maxInt(i32)));

        var merged = false;
        for (out.items) |*item| {
            if (item.id == item_id) {
                item.count = addClamped(item.count, count);
                merged = true;
                break;
            }
        }
        if (!merged) try out.append(arena, .{ .id = item_id, .count = count });
        added = true;
    }
    if (!added) {
        // Empty-preview dungeon/tower packages pay the same author band
        // fallback the world chests use instead of resolving to nothing.
        for (world_reward.emptyPackageFallback(package_id)) |item| {
            if (item_infos.getDataById(item.id) == null) continue;
            const scaled = @as(i64, item.count) * @as(i64, mult);
            if (scaled <= 0) continue;
            const count: i32 = @intCast(@min(scaled, std.math.maxInt(i32)));
            var merged = false;
            for (out.items) |*existing| {
                if (existing.id == item.id) {
                    existing.count = addClamped(existing.count, count);
                    merged = true;
                    break;
                }
            }
            if (!merged) try out.append(arena, .{ .id = item.id, .count = count });
        }
    }
}
