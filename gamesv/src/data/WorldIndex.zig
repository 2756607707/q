const WorldIndex = @This();
const std = @import("std");
const DataTables = @import("DataTables.zig");

const Allocator = std.mem.Allocator;
const BlueprintConfig = DataTables.BlueprintConfig;
const EntityType = @FieldType(BlueprintConfig, "EntityType");

pub const Kind = enum(u8) {
    monster,
    collectible,
    animal,
    npc,
    destructible,
    static_prop,
};

pub const ChestFallback = enum(u8) {
    none,
    basic,
    standard,
    advanced,
    premium,
    hook,
};

pub const Entry = struct {
    level_index: u32,
    blueprint_index: u32,
    template_index: u32,
    kind: Kind,
    persist_consumed: bool,
    reward_expected: bool = true,
    level_play_reward: bool = false,
    level_play_id: i32 = 0,
    level_play_first_reward_id: i32 = 0,
    level_play_repeat_reward_id: i32 = 0,
    chest_fallback: ChestFallback = .none,
    reward_id: i32,
    map_id: i32,
    area_id: i32 = 0,
    config_id: i32,
    /// Echo capture monster id resolved at build time: the entity/template
    /// VisionCaptureComponent when present, else the MonsterInfo ->
    /// MonsterHandBook bridge (most world monsters carry no capture id on
    /// their config). 0 means the entity has no capturable echo.
    capture_monster_id: i32 = 0,
    /// BaseInfo.Category.ExploratoryDegree (entity override, then template).
    /// Drives the per-type explore rows the client requests by name.
    explore_degree: i32 = 0,
    /// BaseInfo.Category.EntityPlotBindingType == "BOSS". Story/world bosses
    /// must always drop the capture entity; normal monsters roll a chance.
    is_boss: bool = false,
    /// LevelEntityConfig.InSleep entities are spawned last so nearby active
    /// monsters fill the per-kind caps first, but they are still indexed:
    /// skipping them made story bosses and quest kill targets that carry this
    /// flag permanently absent from the server scene.
    in_sleep: bool = false,
    x: f32,
    y: f32,
    z: f32,
    yaw: f32,
};

const cell_size: f32 = 30_000;

// LevelPlay anchors get their own 1km cells: authored EnterRadius reaches 5km
// (Quest) and 2km (Challenge/MonsterTreasure), so the 300m spawn buckets would
// need a 17-cell span in each direction to cover them.
const level_play_cell_size: f32 = 100_000;

/// One LevelPlayData.LevelPlayEntityId resolved to its authored map position.
/// The anchor index drives the range Enter/Leave notifies; when one anchor is
/// shared by several plays (163 ids carry up to 12) they all share this entry.
pub const LevelPlayAnchor = struct {
    x: f32,
    y: f32,
    map_id: i32,
    /// Start index into level_play_anchor_ids; play_count entries follow.
    first_play: u32 = 0,
    play_count: u16 = 0,
};

pub fn levelPlayAnchorPosition(anchor: LevelPlayAnchor) [2]f32 {
    return .{ anchor.x, anchor.y };
}

entries: []Entry = &.{},
buckets: std.AutoHashMapUnmanaged(u64, std.ArrayListUnmanaged(u32)) = .empty,
/// LevelEntityConfig.AreaId -> entry indices. Exploration counting asks per
/// area subtree on every progress request, and walking all ~217k rows per
/// request was too slow; area ids nest shallowly (<=6 levels), so a subtree
/// query only touches the ancestor chain's buckets.
area_buckets: std.AutoHashMapUnmanaged(i32, std.ArrayListUnmanaged(u32)) = .empty,
level_play_anchors: []LevelPlayAnchor = &.{},
level_play_anchor_ids: []const i32 = &.{},
level_play_anchor_buckets: std.AutoHashMapUnmanaged(u64, std.ArrayListUnmanaged(u32)) = .empty,

pub fn build(gpa: Allocator, tables: *const DataTables) !WorldIndex {
    var blueprint_map: std.StringArrayHashMapUnmanaged(u32) = .empty;
    defer blueprint_map.deinit(gpa);
    for (tables.blueprint_config.items, 0..) |row, i| {
        try blueprint_map.put(gpa, row.BlueprintType, @intCast(i));
    }

    var template_map: std.StringArrayHashMapUnmanaged(u32) = .empty;
    defer template_map.deinit(gpa);
    for (tables.template_config.items, 0..) |row, i| {
        try template_map.put(gpa, row.BlueprintType, @intCast(i));
    }

    var list: std.ArrayList(Entry) = .empty;
    errdefer list.deinit(gpa);
    var skipped_empty_chests: usize = 0;

    const LevelPlayReward = struct {
        level_play_id: i32 = 0,
        first_reward_id: i32 = 0,
        repeat_reward_id: i32 = 0,
        reward_id: i32 = 0,
    };
    var level_play_reward_ids: std.AutoHashMapUnmanaged(i64, LevelPlayReward) = .empty;
    defer level_play_reward_ids.deinit(gpa);
    var skipped_level_play_rewards: usize = 0;
    for (tables.level_play_data.items) |row| {
        const config = row.Data.LevelPlayRewardConfig orelse continue;
        const reward_entity_id = config.RewardEntityId orelse continue;
        if (reward_entity_id == 0) continue;

        const first_reward_id = config.FirstRewardId orelse 0;
        const repeat_reward_id = config.RewardId orelse 0;
        const first_resolvable = first_reward_id != 0 and rewardSourceHasItems(tables, first_reward_id);
        const repeat_resolvable = repeat_reward_id != 0 and rewardSourceHasItems(tables, repeat_reward_id);
        var reward_id: i32 = 0;
        if (first_resolvable) {
            reward_id = first_reward_id;
        } else if (repeat_resolvable) {
            reward_id = repeat_reward_id;
        }
        if (reward_id == 0) {
            skipped_level_play_rewards += 1;
            continue;
        }
        try level_play_reward_ids.put(gpa, @as(i64, reward_entity_id), .{
            .level_play_id = row.LevelPlayId,
            .first_reward_id = if (first_resolvable) first_reward_id else 0,
            .repeat_reward_id = if (repeat_resolvable) repeat_reward_id else 0,
            .reward_id = reward_id,
        });
    }

    var capture_bridge = CaptureBridge{};
    defer capture_bridge.deinit(gpa);
    if (tables.monster_info.items.len != 0 and tables.monster_handbook.items.len != 0) {
        capture_bridge.build(gpa, tables);
    }

    for (tables.level_entity_config.items, 0..) |row, i| {
        if (row.Transform.len < 3) continue;

        const blueprint_index = blueprint_map.get(row.BlueprintType) orelse continue;
        const blueprint = tables.blueprint_config.items[blueprint_index];
        const level_play_info = level_play_reward_ids.get(row.EntityId);
        const level_play_reward = level_play_info != null and
            (blueprint.EntityType == .LevelPlayReward or blueprint.EntityType == .TreasureBox);
        var kind: Kind = if (level_play_reward)
            .collectible
        else
            classify(blueprint) orelse continue;
        if (row.IsHidden and kind != .static_prop) continue;

        const template_index = template_map.get(row.BlueprintType) orelse continue;
        const template = tables.template_config.items[template_index];

        if (hasVisibleConditions(row.ComponentsData) or hasVisibleConditions(template.ComponentsData)) continue;
        if (row.ComponentsData.BaseInfoComponent == null and template.ComponentsData.BaseInfoComponent == null) continue;

        const reward_id = if (kind == .static_prop) 0 else blk: {
            if (level_play_reward) break :blk level_play_info.?.reward_id;
            if (explicitRewardId(row.ComponentsData)) |id| break :blk id;
            break :blk explicitRewardId(template.ComponentsData) orelse 0;
        };
        if (kind == .collectible and reward_id == 0) {
            // Some SoundBox rows are hook anchors whose template disables both
            // Reward and Collect (branch3.1_39_Gameplay13 量子钩锁 with no
            // reward row). They are scenery the player latches onto, not
            // pickups: keep them spawnable as static props instead of dropping
            // them or exposing an interaction that pays nothing.
            if (!isSoundBox(blueprint.EntityType)) continue;
            kind = .static_prop;
        }
        const name_fallback = chestFallback(row, template, blueprint);
        const reward_fallback = chestFallbackForRewardId(reward_id);
        const fallback = if (name_fallback != .none) name_fallback else reward_fallback;
        // Chests whose reward row resolves to an empty DropPreview used to be
        // dropped from the index entirely. Their ids still name a box (and the
        // client renders it), so dropping them removed both the reward and the
        // entity from every area's exploration denominator. Keep the entity and
        // mark it reward-less; it stays one-time consumable and pays the
        // band fallback when the id has one.
        const reward_expected = kind != .static_prop and
            !level_play_reward and
            kind != .animal and
            rewardExpected(blueprint.EntityType) and
            reward_id != 0;
        if (kind == .collectible and
            isTreasureBox(blueprint.EntityType) and
            !rewardHasItems(tables, reward_id) and
            !level_play_reward and
            fallback == .none)
        {
            skipped_empty_chests += 1;
        }

        const config_id = std.math.cast(i32, row.EntityId) orelse continue;
        if (config_id <= 0) continue;

        const capture_monster_id = captureIdForRow(tables, &capture_bridge, blueprint, template, row);
        const explore_degree = exploreDegreeFor(template, row);
        const is_boss = isBossRow(template, row);

        const position = row.Transform[0];
        const rotation = row.Transform[1];
        const scale = row.Transform[2];
        const sx = if (scale.X != 0) scale.X else 100.0;
        const sy = if (scale.Y != 0) scale.Y else 100.0;
        const sz = if (scale.Z != 0) scale.Z else 100.0;

        try list.append(gpa, .{
            .level_index = @intCast(i),
            .blueprint_index = blueprint_index,
            .template_index = template_index,
            .kind = kind,
            .persist_consumed = kind == .collectible and
                (isTreasureBox(blueprint.EntityType) or isSoundBox(blueprint.EntityType) or level_play_reward),
            .reward_expected = reward_expected,
            .level_play_reward = level_play_reward,
            .level_play_id = if (level_play_reward) level_play_info.?.level_play_id else 0,
            .level_play_first_reward_id = if (level_play_reward) level_play_info.?.first_reward_id else 0,
            .level_play_repeat_reward_id = if (level_play_reward) level_play_info.?.repeat_reward_id else 0,
            .chest_fallback = fallback,
            .reward_id = reward_id,
            .map_id = row.MapId,
            .area_id = row.AreaId,
            .config_id = config_id,
            .capture_monster_id = capture_monster_id,
            .explore_degree = explore_degree,
            .is_boss = is_boss,
            .in_sleep = row.InSleep,
            .x = position.X / sx,
            .y = position.Y / sy,
            .z = position.Z / sz,
            .yaw = rotation.Z / 100.0,
        });
    }

    const owned = try list.toOwnedSlice(gpa);
    errdefer gpa.free(owned);

    if (skipped_empty_chests != 0) {
        std.log.scoped(.world_index).info(
            "skipped {d} treasure boxes with empty reward packages",
            .{skipped_empty_chests},
        );
    }
    if (skipped_level_play_rewards != 0) {
        std.log.scoped(.world_index).info(
            "skipped {d} level play rewards without resolvable reward source",
            .{skipped_level_play_rewards},
        );
    }

    var buckets: std.AutoHashMapUnmanaged(u64, std.ArrayListUnmanaged(u32)) = .empty;
    errdefer {
        var iterator = buckets.iterator();
        while (iterator.next()) |bucket| bucket.value_ptr.deinit(gpa);
        buckets.deinit(gpa);
    }

    var area_buckets: std.AutoHashMapUnmanaged(i32, std.ArrayListUnmanaged(u32)) = .empty;
    errdefer {
        var iterator = area_buckets.iterator();
        while (iterator.next()) |bucket| bucket.value_ptr.deinit(gpa);
        area_buckets.deinit(gpa);
    }

    for (owned, 0..) |entry, i| {
        const key = cellKey(entry.map_id, cellIndex(entry.x), cellIndex(entry.y));
        const result = try buckets.getOrPut(gpa, key);
        if (!result.found_existing) result.value_ptr.* = .empty;
        try result.value_ptr.append(gpa, @intCast(i));

        if (entry.area_id > 0) {
            const area_result = try area_buckets.getOrPut(gpa, entry.area_id);
            if (!area_result.found_existing) area_result.value_ptr.* = .empty;
            try area_result.value_ptr.append(gpa, @intCast(i));
        }
    }

    var anchors: []LevelPlayAnchor = &.{};
    var anchor_ids: []const i32 = &.{};
    var anchor_buckets: std.AutoHashMapUnmanaged(u64, std.ArrayListUnmanaged(u32)) = .empty;
    {
        var ids_by_entity: std.AutoHashMapUnmanaged(i64, std.ArrayListUnmanaged(i32)) = .empty;
        defer {
            var id_it = ids_by_entity.valueIterator();
            while (id_it.next()) |id_list_entry| id_list_entry.deinit(gpa);
            ids_by_entity.deinit(gpa);
        }
        for (tables.level_play_data.items) |row| {
            const anchor_entity = row.Data.LevelPlayEntityId;
            if (anchor_entity == 0) continue;
            const gop = try ids_by_entity.getOrPut(gpa, anchor_entity);
            if (!gop.found_existing) gop.value_ptr.* = .empty;
            try gop.value_ptr.append(gpa, row.LevelPlayId);
        }

        var anchor_list: std.ArrayList(LevelPlayAnchor) = .empty;
        errdefer anchor_list.deinit(gpa);
        var id_list: std.ArrayList(i32) = .empty;
        errdefer id_list.deinit(gpa);
        var seen: std.AutoHashMapUnmanaged(AnchorKey, void) = .empty;
        defer seen.deinit(gpa);
        for (tables.level_entity_config.items) |cfg| {
            const ids = ids_by_entity.get(cfg.EntityId) orelse continue;
            // Mirror entityConfigPosition's rule exactly (first row per
            // (map, entity) with any authored transform, scale defaulting to
            // 100 per axis), or the range check and the ReachArea gate would
            // anchor the same play at different places: a duplicate row picked
            // here put the test anchor 3.2km off.
            if (cfg.Transform.len < 1) continue;
            const key: AnchorKey = .{ .map_id = cfg.MapId, .entity_id = cfg.EntityId };
            const seen_gop = try seen.getOrPut(gpa, key);
            if (seen_gop.found_existing) continue;

            const position = cfg.Transform[0];
            var sx: f32 = 100.0;
            var sy: f32 = 100.0;
            if (cfg.Transform.len >= 3) {
                const scale = cfg.Transform[2];
                if (scale.X != 0) sx = scale.X;
                if (scale.Y != 0) sy = scale.Y;
            }
            try anchor_list.append(gpa, .{
                .x = position.X / sx,
                .y = position.Y / sy,
                .map_id = cfg.MapId,
                .first_play = @intCast(id_list.items.len),
                .play_count = @intCast(ids.items.len),
            });
            try id_list.appendSlice(gpa, ids.items);
        }

        anchors = try anchor_list.toOwnedSlice(gpa);
        anchor_ids = try id_list.toOwnedSlice(gpa);
    }

    for (anchors, 0..) |anchor, i| {
        const key = cellKey(anchor.map_id, levelPlayCellIndex(anchor.x), levelPlayCellIndex(anchor.y));
        const result = try anchor_buckets.getOrPut(gpa, key);
        if (!result.found_existing) result.value_ptr.* = .empty;
        try result.value_ptr.append(gpa, @intCast(i));
    }

    return .{
        .entries = owned,
        .buckets = buckets,
        .area_buckets = area_buckets,
        .level_play_anchors = anchors,
        .level_play_anchor_ids = anchor_ids,
        .level_play_anchor_buckets = anchor_buckets,
    };
}

pub fn deinit(index: *WorldIndex, gpa: Allocator) void {
    if (index.entries.len != 0) gpa.free(index.entries);
    var iterator = index.buckets.iterator();
    while (iterator.next()) |bucket| bucket.value_ptr.deinit(gpa);
    index.buckets.deinit(gpa);
    var area_iterator = index.area_buckets.iterator();
    while (area_iterator.next()) |bucket| bucket.value_ptr.deinit(gpa);
    index.area_buckets.deinit(gpa);
    if (index.level_play_anchors.len != 0) gpa.free(index.level_play_anchors);
    if (index.level_play_anchor_ids.len != 0) gpa.free(index.level_play_anchor_ids);
    var anchor_iterator = index.level_play_anchor_buckets.iterator();
    while (anchor_iterator.next()) |bucket| bucket.value_ptr.deinit(gpa);
    index.level_play_anchor_buckets.deinit(gpa);
}

const AnchorKey = struct {
    map_id: i32,
    entity_id: i64,
};

/// The plays bound to one anchor cell entry.
pub fn levelPlayIds(index: *const WorldIndex, anchor_index: u32) []const i32 {
    const anchor = index.level_play_anchors[anchor_index];
    const first: usize = anchor.first_play;
    return index.level_play_anchor_ids[first .. first + anchor.play_count];
}

/// All plays whose anchor lies within `radius` (cm) of (x, y) on that map.
pub fn collectLevelPlayIdsNear(
    index: *const WorldIndex,
    map_id: i32,
    x: f32,
    y: f32,
    radius: f32,
    out: *std.ArrayList(u32),
    arena: Allocator,
) !void {
    const span: i32 = @intFromFloat(@ceil(radius / level_play_cell_size));
    const cx = levelPlayCellIndex(x);
    const cy = levelPlayCellIndex(y);
    var dy: i32 = -span;
    while (dy <= span) : (dy += 1) {
        var dx: i32 = -span;
        while (dx <= span) : (dx += 1) {
            const bucket = index.level_play_anchor_buckets.get(cellKey(map_id, cx + dx, cy + dy)) orelse continue;
            for (bucket.items) |anchor_index| {
                const anchor = &index.level_play_anchors[anchor_index];
                const position = levelPlayAnchorPosition(anchor.*);
                const ex = position[0] - x;
                const ey = position[1] - y;
                if (ex * ex + ey * ey > radius * radius) continue;
                for (levelPlayIds(index, anchor_index)) |level_play_id| {
                    try out.append(arena, @intCast(level_play_id));
                }
            }
        }
    }
}

pub const AreaTotals = struct {
    total: i32 = 0,
    chests: i32 = 0,
    collectibles: i32 = 0,
    monsters: i32 = 0,
};

/// One ExploreProgress row of an area: its type and how many of the area's
/// tracked entities of that type are done.
pub const ExploreTypeTotals = struct {
    progress_id: i32,
    explore_type: i32,
    done: i32,
    total: i32,
    percent: i32,
};

/// Walks the ancestor chain of `area_id` and returns each level's entry
/// bucket. Areas nest <=6 deep, so a subtree query only visits those buckets
/// instead of all 217k entities.
pub fn forEachAreaInSubtree(
    index: *const WorldIndex,
    tables: *const DataTables,
    area_id: i32,
    context: anytype,
    comptime func: fn (@TypeOf(context), *const Entry) void,
) void {
    var current = area_id;
    var guard: usize = 0;
    while (current > 0 and guard < 16) : (guard += 1) {
        if (index.area_buckets.get(current)) |bucket| {
            for (bucket.items) |entry_index| {
                func(context, &index.entries[entry_index]);
            }
        }
        // A missing Area row truncates the ancestor walk; it must not stop
        // the buckets already visited above.
        const area = tables.area.getDataById(current) orelse return;
        const father = area.Father;
        if (father == 0 or father == current) return;
        current = father;
    }
}

/// Counts the one-time, fully server-observable world content of an area's
/// subtree. Monsters are deliberately excluded: they respawn and repeat
/// killing them writes no consumed state, so including them put a part of the
/// denominator permanently out of reach (~39k rows), capping the percent
/// below 100 and making the 25/50/75/100 stage rewards unclaimable. What
/// remains is content consumed exactly once with persisted state: treasure
/// boxes, sonance caskets and level-play reward entities.
pub fn countInAreaSubtree(
    index: *const WorldIndex,
    tables: *const DataTables,
    area_id: i32,
) AreaTotals {
    const Counter = struct {
        totals: AreaTotals = .{},
        fn add(ctx: *@This(), entry: *const Entry) void {
            if (!isExploreDenominator(entry.*)) return;
            ctx.totals.total += 1;
            switch (entry.kind) {
                .collectible => {
                    ctx.totals.collectibles += 1;
                    ctx.totals.chests += 1;
                },
                .monster => ctx.totals.monsters += 1,
                else => {},
            }
        }
    };
    var counter: Counter = .{};
    if (area_id <= 0) return counter.totals;
    forEachAreaInSubtree(index, tables, area_id, &counter, Counter.add);
    return counter.totals;
}

fn isExploreDenominator(entry: Entry) bool {
    // Only kinds whose consumption PlayerWorldComponent persists: kind
    // collectible with persist_consumed is the treasure-box / sound-box /
    // level-play set. Destructibles and plain pickups respawn and never
    // write consumed state, so they would only stall the percent.
    return entry.kind == .collectible and entry.persist_consumed;
}

/// Per-ExploreType progress for an area subtree, keyed by the area's
/// ExploreProgress rows' SubTypeScore keys. The client's explore detail view
/// renders one row per ExploreType and asks the server for it by name; sending
/// no entries at all made every detail row read as 0%.
pub fn collectExploreTypeTotals(
    index: *const WorldIndex,
    tables: *const DataTables,
    world_comp: anytype,
    area_id: i32,
    out: *std.ArrayList(ExploreTypeTotals),
    arena: Allocator,
) !void {
    if (area_id <= 0) return;

    const Counter = struct {
        world_comp: @TypeOf(world_comp),
        area_id: i32,
        degrees: []const i32,
        done: []i32,
        total: []i32,

        fn add(ctx: *@This(), entry: *const Entry) void {
            // Only content whose activation is persisted can ever reach 100%:
            // chests, sonance caskets, collectibles and level-play rewards.
            // Teleporters, viewpoints, chairs and destructibles have no
            // consumed state, so counting them here left their detail row a
            // permanent 0%. Rows without countable content fall back to the
            // area percent below instead.
            if (!isExploreDenominator(entry.*)) return;
            for (ctx.degrees, 0..) |degree, i| {
                if (entry.explore_degree != degree) continue;
                ctx.total[i] += 1;
                if (ctx.world_comp.isConsumed(entry.map_id, entry.config_id)) ctx.done[i] += 1;
            }
        }
    };

    for (tables.explore_progress.items) |row| {
        if (row.Area != area_id) continue;

        var degrees: std.ArrayList(i32) = .empty;
        defer degrees.deinit(arena);
        var it = row.SubTypeScore.map.iterator();
        while (it.next()) |kv| try degrees.append(arena, kv.key_ptr.*);

        // A row with a single subtype keeps a single pair of counters; rows
        // with several subtypes (the chest tiers 1..4/12..14) aggregate them,
        // which is what the client shows as one bar.
        var done: i32 = 0;
        var total: i32 = 0;
        var percent: i32 = 0;
        if (degrees.items.len == 0) {
            // Nothing countable for this type (e.g. the weight-0 play-point
            // row): mirror the area percent so the bar is not a hard 0.
            percent = areaExplorePercent(index, tables, world_comp, area_id);
            total = 1;
            done = if (percent >= 100) 1 else 0;
        } else {
            const done_buf = try arena.alloc(i32, degrees.items.len);
            const total_buf = try arena.alloc(i32, degrees.items.len);
            @memset(done_buf, 0);
            @memset(total_buf, 0);
            var counter: Counter = .{
                .world_comp = world_comp,
                .area_id = area_id,
                .degrees = degrees.items,
                .done = done_buf,
                .total = total_buf,
            };
            forEachAreaInSubtree(index, tables, area_id, &counter, Counter.add);
            for (done_buf, total_buf) |d, t| {
                done += d;
                total += t;
            }
            if (total > 0) {
                done = @min(done, total);
                percent = @intCast(@min(@divTrunc(@as(i64, done) * 100 + @as(i64, total) - 1, @as(i64, total)), 100));
            } else {
                percent = areaExplorePercent(index, tables, world_comp, area_id);
                total = 1;
                done = if (percent >= 100) 1 else 0;
            }
        }

        try out.append(arena, .{
            .progress_id = row.Id,
            .explore_type = row.ExploreType,
            .done = done,
            .total = total,
            .percent = percent,
        });
    }
}

/// Percent of an area subtree by its one-time content only.
pub fn areaExplorePercent(
    index: *const WorldIndex,
    tables: *const DataTables,
    world_comp: anytype,
    area_id: i32,
) i32 {
    const totals = countInAreaSubtree(index, tables, area_id);
    if (totals.total <= 0) return 0;
    const done = countConsumedInArea(index, tables, world_comp, area_id);
    const percent = @divTrunc(@as(i64, done) * 100 + @as(i64, totals.total) - 1, @as(i64, totals.total));
    return @intCast(@min(percent, 100));
}

/// Consumed entities of the same subtree, read through PlayerWorldComponent.
pub fn countConsumedInArea(
    index: *const WorldIndex,
    tables: *const DataTables,
    world_comp: anytype,
    area_id: i32,
) i32 {
    if (area_id <= 0) return 0;

    const Counter = struct {
        world_comp: @TypeOf(world_comp),
        done: i32 = 0,

        fn add(ctx: *@This(), entry: *const Entry) void {
            if (!isExploreDenominator(entry.*)) return;
            if (ctx.world_comp.isConsumed(entry.map_id, entry.config_id)) ctx.done += 1;
        }
    };
    var counter: Counter = .{ .world_comp = world_comp };
    forEachAreaInSubtree(index, tables, area_id, &counter, Counter.add);
    return counter.done;
}

pub fn areaInSubtree(tables: *const DataTables, area_id: i32, ancestor_id: i32) bool {
    var current = area_id;
    var guard: usize = 0;
    while (current > 0 and guard < 16) : (guard += 1) {
        if (current == ancestor_id) return true;
        const area = tables.area.getDataById(current) orelse return false;
        const father = area.Father;
        if (father == 0 or father == current) return false;
        current = father;
    }
    return false;
}

pub fn collectNear(
    index: *const WorldIndex,
    map_id: i32,
    x: f32,
    y: f32,
    radius: f32,
    out: *std.ArrayList(u32),
    arena: Allocator,
) !void {
    const cx = cellIndex(x);
    const cy = cellIndex(y);
    const radius_sq = radius * radius;

    var dy: i32 = -1;
    while (dy <= 1) : (dy += 1) {
        var dx: i32 = -1;
        while (dx <= 1) : (dx += 1) {
            const bucket = index.buckets.get(cellKey(map_id, cx + dx, cy + dy)) orelse continue;
            for (bucket.items) |entry_index| {
                const entry = &index.entries[entry_index];
                const ex = entry.x - x;
                const ey = entry.y - y;
                if (ex * ex + ey * ey > radius_sq) continue;
                try out.append(arena, entry_index);
            }
        }
    }
}

fn classify(blueprint: BlueprintConfig) ?Kind {
    return switch (blueprint.EntityLogic) {
        .Monster => switch (blueprint.EntityType) {
            .Monster, .CombatAnimal, .CombatAnimal2, .CombatAnimal3, .CollectAnimal, .NpcMonster => .monster,
            else => null,
        },
        .Animal => switch (blueprint.EntityType) {
            .Animal, .Animal2 => .animal,
            else => null,
        },
        .Npc => .npc,
        .Item => switch (blueprint.EntityType) {
            .Collect,
            .Collect2,
            .Collect3,
            .CollectWithHook,
            .CollectWithListener,
            .WaterCollection,
            .TreasureBox,
            .HookTreasureBox,
            .VisionTreasureBox,
            // Sonance caskets (声匣/定风铎) are one-time pickups with a Collect
            // action in their template. They used to fall into static_prop,
            // which meant they were never spawned as interactable and never
            // paid the reward their template points at.
            .SoundBox,
            .HookSoundBox,
            .HookPullSoundBox,
            .HookPullSoundBoxWithSplineMove,
            => .collectible,
            .DestructibleWithHook, .DestructibleExploreInteractor => .destructible,
            else => .static_prop,
        },
        else => null,
    };
}

fn isSoundBox(entity_type: EntityType) bool {
    return switch (entity_type) {
        .SoundBox, .HookSoundBox, .HookPullSoundBox, .HookPullSoundBoxWithSplineMove => true,
        else => false,
    };
}

fn isBossRow(template: @import("tables/TemplateConfig.zig"), row: DataTables.LevelEntityConfig) bool {
    if (row.ComponentsData.BaseInfoComponent) |base| {
        if (base.Category) |category| {
            if (category.EntityPlotBindingType) |plot| {
                if (std.mem.eql(u8, plot, "BOSS")) return true;
            }
        }
    }
    if (template.ComponentsData.BaseInfoComponent) |base| {
        if (base.Category) |category| {
            if (category.EntityPlotBindingType) |plot| {
                return std.mem.eql(u8, plot, "BOSS");
            }
        }
    }
    return false;
}

fn exploreDegreeFor(
    template: @import("tables/TemplateConfig.zig"),
    row: DataTables.LevelEntityConfig,
) i32 {
    if (row.ComponentsData.BaseInfoComponent) |base| {
        if (base.Category) |category| {
            if (category.ExploratoryDegree) |degree| {
                if (degree > 0) return degree;
            }
        }
    }
    if (template.ComponentsData.BaseInfoComponent) |base| {
        if (base.Category) |category| {
            if (category.ExploratoryDegree) |degree| return degree;
        }
    }
    return 0;
}

/// MonsterInfo.MonsterEntityID (the blueprint name) -> MonsterHandBook.MonsterId
/// is the only path from a world monster entity to its phantom/capture id:
/// most LevelEntityConfig rows carry no VisionCaptureComponent at all.
const CaptureBridge = struct {
    map: std.StringHashMapUnmanaged(i32) = .empty,

    fn deinit(bridge: *CaptureBridge, gpa: Allocator) void {
        bridge.map.deinit(gpa);
    }

    fn build(bridge: *CaptureBridge, gpa: Allocator, tables: *const DataTables) void {
        var handbook_by_info: std.AutoHashMapUnmanaged(i32, i32) = .empty;
        defer handbook_by_info.deinit(gpa);
        for (tables.monster_handbook.items) |row| {
            if (row.MonsterId <= 0) continue;
            if (row.IsSkin) continue;

            const existing = handbook_by_info.get(row.Id);
            if (existing == null) {
                handbook_by_info.put(gpa, row.Id, row.MonsterId) catch continue;
            } else if (!captureHasPhantom(tables, existing.?)) {
                // Some info ids list a skin row first; prefer a capturable one.
                if (captureHasPhantom(tables, row.MonsterId)) {
                    tryPut(gpa, &handbook_by_info, row.Id, row.MonsterId) catch continue;
                }
            }
        }

        for (tables.monster_info.items) |info| {
            if (info.MonsterEntityID.len == 0) continue;
            const capture_id = handbook_by_info.get(info.Id) orelse continue;
            if (!captureHasPhantom(tables, capture_id)) continue;
            const gop = bridge.map.getOrPut(gpa, info.MonsterEntityID) catch continue;
            if (!gop.found_existing) gop.value_ptr.* = capture_id;
        }
    }
};

fn tryPut(
    gpa: Allocator,
    map: *std.AutoHashMapUnmanaged(i32, i32),
    key: i32,
    value: i32,
) !void {
    if (map.getPtr(key)) |ptr| {
        ptr.* = value;
        return;
    }
    try map.put(gpa, key, value);
}

fn captureIdForRow(
    tables: *const DataTables,
    bridge: *const CaptureBridge,
    blueprint: BlueprintConfig,
    template: @import("tables/TemplateConfig.zig"),
    row: DataTables.LevelEntityConfig,
) i32 {
    // A Disabled capture component still names a real echo: several world
    // bosses (Monster130, Monster_Branch2.7_011) ship `Disabled: true` with a
    // valid VisionCaptureId that has full PhantomItem/Calabash rows. Only a
    // missing id counts as "no echo", so Disabled is not disqualifying here.
    if (row.ComponentsData.VisionCaptureComponent) |capture| {
        const id = capture.VisionCaptureId orelse 0;
        if (id > 0 and captureHasPhantom(tables, id)) return id;
    }
    if (template.ComponentsData.VisionCaptureComponent) |capture| {
        const id = capture.VisionCaptureId orelse 0;
        if (id > 0 and captureHasPhantom(tables, id)) return id;
    }
    return bridge.map.get(blueprint.BlueprintType) orelse 0;
}

fn captureHasPhantom(tables: *const DataTables, capture_id: i32) bool {
    for (tables.phantom_item.items) |item| {
        if (item.MonsterId == capture_id and item.PhantomType == 1) return true;
    }
    return false;
}

fn dropPackageHasPreview(tables: *const DataTables, package_id: i32) bool {
    if (package_id <= 0) return false;
    const package = tables.drop_package.getDataById(package_id) orelse return false;
    var preview = package.DropPreview.map.iterator();
    while (preview.next()) |entry| {
        if (entry.key_ptr.* != 0) return true;
    }
    return false;
}

fn exchangeRewardHasItems(tables: *const DataTables, exchange_id: i32) bool {
    if (exchange_id <= 0) return false;
    const row = tables.exchange_reward.getDataById(exchange_id) orelse return false;
    var iterator = row.RewardId.map.iterator();
    while (iterator.next()) |entry| {
        if (dropPackageHasPreview(tables, entry.value_ptr.*)) return true;
    }
    var calabash_iterator = row.RewardIdCalabash.map.iterator();
    while (calabash_iterator.next()) |entry| {
        if (dropPackageHasPreview(tables, entry.value_ptr.*)) return true;
    }
    return false;
}

const world_reward = @import("../logic/helpers/world_reward.zig");

fn rewardSourceHasItems(tables: *const DataTables, reward_id: i32) bool {
    if (exchangeRewardHasItems(tables, reward_id) or rewardHasItems(tables, reward_id)) return true;
    // 4.0 ships reward ids whose package row exists with a stripped DropPreview
    // (animals, silent areas, boss repeat packs, Map 906 monsters, chests).
    // The resolver pays those through its id-band table, so they must not be
    // dropped from the index as "no reward source".
    return world_reward.bandFallback(reward_id).len != 0 and
        tables.drop_package.getDataById(reward_id) != null;
}

fn rewardHasItems(tables: *const DataTables, reward_id: i32) bool {
    if (reward_id == 0) return false;

    var package_id = reward_id;
    if (tables.reward_config.getDataById(reward_id)) |config| {
        package_id = config.Reward;
    }

    return dropPackageHasPreview(tables, package_id);
}

fn rewardExpected(entity_type: EntityType) bool {
    return switch (entity_type) {
        .CombatAnimal, .CombatAnimal2, .CombatAnimal3, .CollectAnimal, .CollectAnimalPart => false,
        else => true,
    };
}

fn isTreasureBox(entity_type: EntityType) bool {
    return switch (entity_type) {
        .TreasureBox, .HookTreasureBox, .VisionTreasureBox => true,
        else => false,
    };
}

fn nameContains(name: []const u8, needle: []const u8) bool {
    return std.mem.indexOf(u8, name, needle) != null;
}

fn chestFallback(row: DataTables.LevelEntityConfig, template: DataTables.TemplateConfig, blueprint: BlueprintConfig) ChestFallback {
    if (!isTreasureBox(blueprint.EntityType)) return .none;
    // The tier word sits on the template ("TsEntity_标准物资箱") for the shipped
    // boxes and on the level row ("TsEntity_3_0_精密物资箱") for map-placed ones.
    // Either names the DropPackage band the reward row should pay out of.
    return chestFallbackForName(row.Name) orelse chestFallbackForName(template.Name) orelse blk: {
        if (blueprint.EntityType == .HookTreasureBox) break :blk .hook;
        break :blk .none;
    };
}

fn chestFallbackForName(name: std.json.Value) ?ChestFallback {
    const text = switch (name) {
        .string => |s| s,
        else => return null,
    };
    if (nameContains(text, "简易") or nameContains(text, "朴素")) return .basic;
    if (nameContains(text, "标准") or nameContains(text, "基准")) return .standard;
    if (nameContains(text, "精密") or nameContains(text, "丰厚")) return .advanced;
    if (nameContains(text, "豪华") or nameContains(text, "辉光")) return .premium;
    if (nameContains(text, "钩锁") or nameContains(text, "潮汐")) return .hook;
    return null;
}

/// Reward ids whose DropPackage ships an empty DropPreview (verified: 1001-1009,
/// the scattered-supply 2105/2201-2204/2602/4016, and the caskets' 1096-1100
/// all have zero preview entries). The id itself names the tier, so chests and
/// caskets pointing at them still pay out instead of being skipped. Rows
/// outside these bands keep .none.
fn chestFallbackForRewardId(reward_id: i32) ChestFallback {
    if (reward_id <= 0) return .none;
    return switch (reward_id) {
        1001 => .basic,
        1002, 1005, 1006, 1007, 1008, 1009 => .standard,
        1003 => .advanced,
        1004 => .premium,
        // Sonance caskets (Gameplay3/021/7, branch2.4/3.0/3.5): same empty
        // DropPreview family as 4016, which already falls back.
        1096, 1097, 1098, 1099, 1100 => .standard,
        2105, 2201, 2202, 2203, 2204, 2602, 4016 => .standard,
        else => .none,
    };
}

fn explicitRewardId(components: @import("tables/entity_components/Components.zig")) ?i32 {
    const reward = components.RewardComponent orelse return null;
    if (reward.Disabled orelse false) return 0;
    return reward.RewardId orelse 0;
}

fn hasVisibleConditions(components: @import("tables/entity_components/Components.zig")) bool {
    const visible = components.EntityVisibleComponent orelse return false;
    if (visible.Disabled orelse false) return false;
    const conditions = visible.VisibleConditions orelse return false;
    return conditions.len != 0;
}

fn cellIndex(value: f32) i32 {
    const scaled = value / cell_size;
    if (!std.math.isFinite(scaled)) return 0;
    return @intFromFloat(@max(@min(scaled, 1_000_000.0), -1_000_000.0));
}

fn levelPlayCellIndex(value: f32) i32 {
    const scaled = value / level_play_cell_size;
    if (!std.math.isFinite(scaled)) return 0;
    return @intFromFloat(@max(@min(scaled, 1_000_000.0), -1_000_000.0));
}

fn cellKey(map_id: i32, cx: i32, cy: i32) u64 {
    const mx: u64 = @as(u32, @bitCast(map_id));
    const xx: u64 = @as(u32, @bitCast(cx));
    const yy: u64 = @as(u32, @bitCast(cy));
    return (mx & 0xFFFF) | ((xx & 0xFFFFFF) << 16) | ((yy & 0xFFFFFF) << 40);
}
