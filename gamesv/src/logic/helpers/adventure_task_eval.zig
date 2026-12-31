const std = @import("std");
const Assets = @import("../../data/Assets.zig");
const WorldIndex = @import("../../data/WorldIndex.zig");
const PlayerBasicComponent = @import("../component/player/PlayerBasicComponent.zig");
const PlayerInventoryComponent = @import("../component/player/PlayerInventoryComponent.zig");
const PlayerRoleComponent = @import("../component/player/PlayerRoleComponent.zig");
const PlayerWeaponComponent = @import("../component/player/PlayerWeaponComponent.zig");
const PlayerEchoComponent = @import("../component/player/PlayerEchoComponent.zig");
const PlayerQuestComponent = @import("../component/player/PlayerQuestComponent.zig");
const PlayerSideQuestComponent = @import("../component/player/PlayerSideQuestComponent.zig");
const PlayerDungeonComponent = @import("../component/player/PlayerDungeonComponent.zig");
const PlayerMapComponent = @import("../component/player/PlayerMapComponent.zig");
const PlayerWorldComponent = @import("../component/player/PlayerWorldComponent.zig");
const DungeonInfo = @import("../../fs/DungeonInfo.zig");
const TowerState = @import("../../fs/TowerState.zig");
const TeleportState = @import("../../fs/TeleportState.zig");
const ActivityProgressInfo = @import("../../fs/ActivityProgressInfo.zig");
const activity_progress = @import("activity_progress.zig");

const grp_lord_gym_pass_time: i32 = 4811;

pub const Env = struct {
    assets: *const Assets,
    alloc: std.mem.Allocator,
    basic_comp: *const PlayerBasicComponent,
    inventory_comp: *const PlayerInventoryComponent,
    role_comp: *const PlayerRoleComponent,
    weapon_comp: *const PlayerWeaponComponent,
    echo_comp: *const PlayerEchoComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
    dungeon_comp: *const PlayerDungeonComponent,
    map_comp: *const PlayerMapComponent,
    world_comp: *const PlayerWorldComponent,
    tower_state: ?*const TowerState = null,
    teleport_state: ?*const TeleportState = null,
    activity_info: ?ActivityProgressInfo = null,
};

fn paramValue(params: std.json.Value, key: []const u8) ?std.json.Value {
    if (params != .object) return null;
    return params.object.get(key);
}

fn jsonInt(value: std.json.Value) ?i32 {
    return switch (value) {
        .integer => |n| std.math.cast(i32, n),
        .float => |f| blk: {
            if (!std.math.isFinite(f)) break :blk null;
            if (f < @as(f64, @floatFromInt(std.math.minInt(i32))) or f > @as(f64, @floatFromInt(std.math.maxInt(i32)))) break :blk null;
            break :blk @as(i32, @intFromFloat(f));
        },
        .number_string => |s| std.fmt.parseInt(i32, s, 10) catch null,
        .string => |s| std.fmt.parseInt(i32, s, 10) catch null,
        else => null,
    };
}

fn paramInt(params: std.json.Value, key: []const u8) ?i32 {
    const value = paramValue(params, key) orelse return null;
    return jsonInt(value);
}

fn hasKey(params: std.json.Value, key: []const u8) bool {
    return paramValue(params, key) != null;
}

fn paramToken(buf: []u8, params: std.json.Value, key: []const u8) ?[]const u8 {
    const value = paramValue(params, key) orelse return null;
    return switch (value) {
        .string => |s| s,
        .integer => |n| std.fmt.bufPrint(buf, "{d}", .{n}) catch null,
        else => null,
    };
}

fn calabashLevel(echo_comp: *const PlayerEchoComponent) i32 {
    var best: i32 = 0;
    for (echo_comp.calabash_info.rewarded_levels) |level| {
        if (level > best) best = level;
    }
    return best;
}

fn isQuestFinished(env: *const Env, quest_id: i32) bool {
    if (quest_id <= 0) return false;
    if (env.quest_comp.info.hasFinished(quest_id)) return true;
    return env.side_quest_comp.quest.info.hasFinished(quest_id);
}

fn countRolesAtLevel(env: *const Env, need_level: i32) i32 {
    var count: i32 = 0;
    var it = env.role_comp.role_map.iterator();
    while (it.next()) |kv| {
        if (kv.value_ptr.level >= need_level) count += 1;
    }
    return count;
}

fn countWeaponsAtLevel(env: *const Env, need_level: i32, min_quality: ?i32) i32 {
    var count: i32 = 0;
    var it = env.weapon_comp.weapon_map.iterator();
    while (it.next()) |kv| {
        const weapon = kv.value_ptr.*;
        if (weapon.level < need_level) continue;
        if (min_quality) |quality| {
            if (quality > 0) {
                const cfg = env.assets.tables.weapon_conf.getDataById(weapon.id) orelse continue;
                if (cfg.QualityId < quality) continue;
            }
        }
        count += 1;
    }
    return count;
}

fn countEquippedWeaponsAtQuality(env: *const Env, min_quality: i32) i32 {
    var count: i32 = 0;
    var it = env.weapon_comp.weapon_map.iterator();
    while (it.next()) |kv| {
        const weapon = kv.value_ptr.*;
        if (weapon.role_id == null or weapon.role_id.? <= 0) continue;
        const cfg = env.assets.tables.weapon_conf.getDataById(weapon.id) orelse continue;
        if (cfg.QualityId >= min_quality) count += 1;
    }
    return count;
}

fn countEchoesAtLevel(env: *const Env, min_quality: i32, need_level: i32) i32 {
    var count: i32 = 0;
    var it = env.echo_comp.echo_map.iterator();
    while (it.next()) |kv| {
        const echo = kv.value_ptr.*;
        if (echo.level < need_level) continue;
        const cfg = env.assets.tables.phantom_item.getDataById(echo.id) orelse continue;
        if (cfg.QualityId < min_quality) continue;
        count += 1;
    }
    return count;
}

fn countRolesWithEchoes(env: *const Env, num: i32, min_quality: i32, suit: i32) i32 {
    var roles_matching: i32 = 0;
    var role_it = env.role_comp.role_map.iterator();
    while (role_it.next()) |role_kv| {
        const role_id = role_kv.key_ptr.*;
        var equipped: i32 = 0;
        var echo_it = env.echo_comp.echo_map.iterator();
        while (echo_it.next()) |echo_kv| {
            const echo = echo_kv.value_ptr.*;
            if (echo.role_id == null or echo.role_id.? != role_id) continue;
            const cfg = env.assets.tables.phantom_item.getDataById(echo.id) orelse continue;
            if (cfg.QualityId < min_quality) continue;
            if (suit != 0 and echo.fetter_group_id != suit) continue;
            equipped += 1;
        }
        if (equipped >= num) roles_matching += 1;
    }
    return roles_matching;
}

fn countRolesWithSkills(env: *const Env, num: i32, need_level: i32) i32 {
    var count: i32 = 0;
    var it = env.role_comp.role_map.iterator();
    while (it.next()) |kv| {
        const role = kv.value_ptr.*;
        var matching: i32 = 0;
        for (role.skills) |entry| {
            if (entry[1] >= need_level) matching += 1;
        }
        if (matching >= num) count += 1;
    }
    return count;
}

fn countInstanceCustomType(env: *const Env, custom_type: i32) i32 {
    var total: i32 = 0;
    for (env.assets.tables.instance_dungeon.items) |inst| {
        var matches = false;
        for (inst.CustomTypes) |value| {
            if (value == custom_type) {
                matches = true;
                break;
            }
        }
        if (!matches) continue;
        total += DungeonInfo.getCount(env.dungeon_comp.info.finish_counts, inst.Id);
    }
    return total;
}

fn towerStarCount(env: *const Env, difficulty: i32, area_num: i32) i32 {
    const state = env.tower_state orelse return 0;
    var stars: i32 = 0;
    for (state.groups) |group| {
        for (group.floors) |floor| {
            const cfg = env.assets.tables.tower_config.getDataById(floor.tower_config_id) orelse continue;
            if (cfg.Difficulty != difficulty or cfg.AreaNum != area_num) continue;
            if (cfg.Season != 0 and cfg.Season != group.season) continue;
            stars += floor.star;
        }
    }
    return stars;
}

const AreaPct = struct { area_id: i32, percent: i32 };

fn areaPercentOf(items: []const AreaPct, area_id: i32) i32 {
    for (items) |item| {
        if (item.area_id == area_id) return item.percent;
    }
    return 0;
}

fn countFinishedQuests(
    assets: *const Assets,
    quest_comp: *const PlayerQuestComponent,
    side_comp: *const PlayerSideQuestComponent,
    dungeon: i32,
    total: *i32,
) i32 {
    var done: i32 = 0;
    total.* = 0;
    for (assets.story.quests) |quest| {
        if (quest.side and !std.mem.eql(u8, quest.distribute, "System") and
            !std.mem.eql(u8, quest.distribute, "Interact")) continue;
        if (dungeon != 0 and quest.dungeon != dungeon) continue;
        total.* += 1;
        const finished = if (quest.side)
            side_comp.quest.info.hasFinished(quest.id)
        else
            quest_comp.info.hasFinished(quest.id);
        if (finished) done += 1;
    }
    return done;
}

fn storyExplorePercent(
    assets: *const Assets,
    quest_comp: *const PlayerQuestComponent,
    side_comp: *const PlayerSideQuestComponent,
    area_id: i32,
) i32 {
    const dungeon = if (assets.tables.area.getDataById(area_id)) |area| area.DungeonId else 0;
    var total: i32 = 0;
    var done = countFinishedQuests(assets, quest_comp, side_comp, dungeon, &total);
    if (total == 0) done = countFinishedQuests(assets, quest_comp, side_comp, 0, &total);
    if (total == 0) return 0;
    const percent = @divTrunc(@as(i64, done) * 100 + @as(i64, total) - 1, @as(i64, total));
    return @intCast(@min(percent, 100));
}

fn effectiveAreaPercent(env: *const Env, area_id: i32) i32 {
    var world_percent: ?i32 = null;
    if (area_id > 0) {
        const totals = env.assets.world.countInAreaSubtree(&env.assets.tables, area_id);
        if (totals.total > 0) {
            world_percent = env.assets.world.areaExplorePercent(&env.assets.tables, env.world_comp, area_id);
        }
    }
    const story_percent = storyExplorePercent(env.assets, env.quest_comp, env.side_quest_comp, area_id);
    const visit_percent = env.map_comp.info.areaPercent(area_id);
    var best = @max(story_percent, visit_percent);
    if (world_percent) |percent| best = @max(best, percent);
    return @min(100, best);
}

fn countryExploreScore(env: *const Env, country: i32) i32 {
    var areas: std.ArrayList(i32) = .empty;
    for (env.assets.tables.area.items) |area| {
        if (area.CountryId != country) continue;
        areas.append(env.alloc, area.AreaId) catch return 0;
    }
    var percents: std.ArrayList(AreaPct) = .empty;
    for (areas.items) |area_id| {
        percents.append(env.alloc, .{ .area_id = area_id, .percent = effectiveAreaPercent(env, area_id) }) catch return 0;
    }
    var total: i32 = 0;
    for (env.assets.tables.explore_score.items) |score_cfg| {
        const percent = areaPercentOf(percents.items, score_cfg.Area);
        if (percent == 0) continue;
        var it = score_cfg.Score.map.iterator();
        while (it.next()) |entry| {
            if (entry.key_ptr.* > percent) continue;
            total += entry.value_ptr.*;
        }
    }
    return total;
}

fn exploreLevel(env: *const Env, country: i32) i32 {
    const score = countryExploreScore(env, country);
    var best: i32 = 0;
    for (env.assets.tables.explore_reward.items) |row| {
        if (row.Country != country) continue;
        if (row.NeedScore <= 0) continue;
        if (row.NeedScore > score) continue;
        if (row.ExploreLevel > best) best = row.ExploreLevel;
    }
    return best;
}

fn parseProgressIds(arena: std.mem.Allocator, token: []const u8) ![]const i32 {
    var ids: std.ArrayList(i32) = .empty;
    var it = std.mem.tokenizeScalar(u8, token, '|');
    while (it.next()) |part| {
        const id = std.fmt.parseInt(i32, part, 10) catch continue;
        try ids.append(arena, id);
    }
    return ids.items;
}

fn exploreProgressDone(env: *const Env, id_token: []const u8) i32 {
    const ids = parseProgressIds(env.alloc, id_token) catch return 0;
    if (ids.len == 0) return 0;
    var total: i32 = 0;
    var last_area: i32 = 0;
    var last_totals: std.ArrayList(WorldIndex.ExploreTypeTotals) = .empty;
    for (env.assets.tables.explore_progress.items) |row| {
        var wanted = false;
        for (ids) |id| {
            if (id == row.Id) {
                wanted = true;
                break;
            }
        }
        if (!wanted) continue;
        if (row.Area != last_area) {
            last_area = row.Area;
            last_totals = .empty;
            WorldIndex.collectExploreTypeTotals(
                &env.assets.world,
                &env.assets.tables,
                env.world_comp,
                row.Area,
                &last_totals,
                env.alloc,
            ) catch continue;
        }
        for (last_totals.items) |entry| {
            if (entry.progress_id == row.Id) {
                total += entry.done;
                break;
            }
        }
    }
    return total;
}

fn lordGymPassed(env: *const Env, gym_id: i32) bool {
    const info = env.activity_info orelse return false;
    return activity_progress.get(info, 0, grp_lord_gym_pass_time, gym_id, 0) > 0;
}

fn taskRecord(env: *const Env, task: Assets.DataTables.AdventureTask) ?Assets.DataTables.RecordConfig {
    for (task.RecordId) |record_id| {
        if (env.assets.tables.record_config.getDataById(record_id)) |row| return row;
    }
    return null;
}

fn jumpViewIs(assets: *const Assets, task: Assets.DataTables.AdventureTask, key: i32, view_name: []const u8) bool {
    _ = assets;
    const value = task.JumpTo.map.get(key) orelse return false;
    return switch (value) {
        .string => |s| std.mem.eql(u8, s, view_name),
        else => false,
    };
}

/// Progress for one AdventureTask row, derived from persistent player state.
/// Returns 0 for record shapes whose semantics are not decodable yet.
pub fn taskProgress(env: *const Env, task: Assets.DataTables.AdventureTask) i32 {
    const record = taskRecord(env, task) orelse return 0;
    const params = record.LimitParams;
    if (params != .object) return 0;

    if (hasKey(params, "type") and hasKey(params, "level")) {
        const level = paramInt(params, "level") orelse return 0;
        return countRolesAtLevel(env, level);
    }
    if (hasKey(params, "num") and hasKey(params, "quality") and hasKey(params, "suit")) {
        const num = paramInt(params, "num") orelse return 0;
        const quality = paramInt(params, "quality") orelse 0;
        const suit = paramInt(params, "suit") orelse 0;
        return countRolesWithEchoes(env, num, quality, suit);
    }
    if (hasKey(params, "num") and hasKey(params, "level")) {
        const num = paramInt(params, "num") orelse return 0;
        const level = paramInt(params, "level") orelse return 0;
        return countRolesWithSkills(env, num, level);
    }
    if (hasKey(params, "quality") and hasKey(params, "level")) {
        const quality_value = paramValue(params, "quality").?;
        const level = paramInt(params, "level") orelse return 0;
        if (quality_value == .null) return countWeaponsAtLevel(env, level, null);
        const quality = paramInt(params, "quality") orelse 0;
        return countEchoesAtLevel(env, quality, level);
    }
    if (hasKey(params, "quality") and !hasKey(params, "level")) {
        const quality = paramInt(params, "quality") orelse return 0;
        return countEquippedWeaponsAtQuality(env, quality);
    }
    if (hasKey(params, "Difficulty") and hasKey(params, "AreaNum") and hasKey(params, "Star")) {
        const difficulty = paramInt(params, "Difficulty") orelse return 0;
        const area_num = paramInt(params, "AreaNum") orelse return 0;
        return towerStarCount(env, difficulty, area_num);
    }
    if (hasKey(params, "Country") and hasKey(params, "Level")) {
        const country = paramInt(params, "Country") orelse return 0;
        return exploreLevel(env, country);
    }
    if (hasKey(params, "CustomTypes")) {
        const custom_type = paramInt(params, "CustomTypes") orelse return 0;
        return countInstanceCustomType(env, custom_type);
    }
    if (hasKey(params, "LevelType") or hasKey(params, "DragonPoolId") or hasKey(params, "Id2")) return 0;
    if (hasKey(params, "Id") and hasKey(params, "Num")) {
        var buf: [64]u8 = undefined;
        const token = paramToken(&buf, params, "Id") orelse return 0;
        // The token may point into the table's JSON storage; copy before reuse.
        var copy_buf: [128]u8 = undefined;
        if (token.len > copy_buf.len) return 0;
        @memcpy(copy_buf[0..token.len], token);
        return exploreProgressDone(env, copy_buf[0..token.len]);
    }
    if (hasKey(params, "Quality")) {
        const quality = paramInt(params, "Quality") orelse return 0;
        return countEchoesAtLevel(env, quality, 0);
    }
    if (hasKey(params, "Id")) {
        const id = paramInt(params, "Id") orelse return 0;
        if (id <= 0) return 0;
        if (env.assets.tables.teleporter.getDataById(id) != null) {
            const state = env.teleport_state orelse return 0;
            return if (state.has(id)) 1 else 0;
        }
        if (env.assets.story.get(id) != null) return if (isQuestFinished(env, id)) 1 else 0;
        if (env.assets.tables.lord_gym.getDataById(id) != null) return if (lordGymPassed(env, id)) 1 else 0;
        if (env.assets.tables.item_info.getDataById(id) != null) return env.inventory_comp.info.normalItemCount(id);
        return 0;
    }
    if (params.object.count() == 0) {
        if (jumpViewIs(env.assets, task, 5, "CalabashLevelUpTabView")) return calabashLevel(env.echo_comp);
        return 0;
    }
    return 0;
}
