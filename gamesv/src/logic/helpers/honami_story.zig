const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const mem = @import("../../mem.zig");
const Assets = @import("../../data/Assets.zig");
const Connection = @import("../../network/Connection.zig");
const FileSystem = common.FileSystem;
const file_util = @import("../../fs/file_util.zig");
const HonamiStoryState = @import("../../fs/HonamiStoryState.zig");
const PlayerBasicComponent = @import("../component/player/PlayerBasicComponent.zig");
const PlayerInventoryComponent = @import("../component/player/PlayerInventoryComponent.zig");
const Reward = @import("reward.zig");
const item_txn = @import("item_txn.zig");
const simple_activity2 = @import("simple_activity2.zig");

const log = std.log.scoped(.honami_story);

/// Custom 4.0 protocol action codes. The 4.0 client only ships the init bundle
/// and scene components, so the write chain is defined here and documented in
/// 补表缺口判定-1222.md.
pub const Action = enum(i32) {
    collect_item = 1,
    claim_item_collection = 2,
    claim_mascot = 3,
    claim_score_reward = 4,
    claim_resident_task = 5,
    claim_limit_task = 6,
    activate_talent = 7,
    life_support_up = 8,
    enter_area = 9,
    clear_area = 10,
    claim_area_task = 11,
    tower_settle = 12,
    tower_danger = 13,
    area_danger = 14,
    claim_area_secret = 15,
    equip_role = 16,
    dress_weapon = 17,
    equip_item = 18,
    unlock_weapon = 19,
    unlock_slot = 20,
    sell_item = 21,
    pickup_item = 22,
    buy_shop = 23,
};

pub const Context = struct {
    alloc: mem.Alloc,
    fs: *FileSystem,
    conn: *Connection,
    io: std.Io,
    assets: *const Assets,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    player_id: i32,
    now: i64,
};

pub const Outcome = struct {
    code: pb.ErrorCode = .Success,
    error_params: i32 = 0,
    activity_id: i32 = 0,
};

pub fn loadState(arena: std.mem.Allocator, fs: *FileSystem, player_id: i32) !HonamiStoryState {
    const loaded = try file_util.loadZon(
        HonamiStoryState,
        arena,
        arena,
        fs,
        "player/{d}/{s}",
        .{ player_id, HonamiStoryState.data_path },
    );
    return loaded orelse HonamiStoryState{};
}

pub fn defaultActivityId(assets: *const Assets) i32 {
    if (assets.tables.honami_story_activity.items.len > 0) {
        return assets.tables.honami_story_activity.items[0].ActivityId;
    }
    return 106200001;
}

fn satAdd(value: i32, delta: i32) i32 {
    return std.math.add(i32, value, delta) catch std.math.maxInt(i32);
}

fn containsId(ids: []const i32, id: i32) bool {
    for (ids) |entry| {
        if (entry == id) return true;
    }
    return false;
}

fn appendId(arena: std.mem.Allocator, ids: []const i32, id: i32) ![]i32 {
    const next = try arena.alloc(i32, ids.len + 1);
    @memcpy(next[0..ids.len], ids);
    next[ids.len] = id;
    return next;
}

fn deepCopy(arena: std.mem.Allocator, state: HonamiStoryState) !HonamiStoryState {
    return .{
        .activity_id = state.activity_id,
        .areas = try arena.dupe(HonamiStoryState.AreaState, state.areas),
        .mascot_claimed = try arena.dupe(i32, state.mascot_claimed),
        .collection = try arena.dupe(HonamiStoryState.CountState, state.collection),
        .collection_claimed = try arena.dupe(i32, state.collection_claimed),
        .score_claimed = try arena.dupe(i32, state.score_claimed),
        .resident_claimed = try arena.dupe(i32, state.resident_claimed),
        .limit_claimed = try arena.dupe(i32, state.limit_claimed),
        .area_task_claimed = try arena.dupe(i32, state.area_task_claimed),
        .talents = try arena.dupe(i32, state.talents),
        .life_support_level = state.life_support_level,
        .tower = try arena.dupe(HonamiStoryState.TowerState, state.tower),
        .tower_danger_level = state.tower_danger_level,
        .initialized = state.initialized,
        .next_incr_id = state.next_incr_id,
        .bag_items = try copyBagItems(arena, state.bag_items),
        .roles = try copyRoles(arena, state.roles),
        .unlocked_weapons = try arena.dupe(i32, state.unlocked_weapons),
        .limit_shop_consumed = state.limit_shop_consumed,
        .total_revenue = state.total_revenue,
        .shop_bought = try arena.dupe(HonamiStoryState.ShopBuyState, state.shop_bought),
    };
}

fn copyBagItems(arena: std.mem.Allocator, items: []const HonamiStoryState.BagItemState) ![]HonamiStoryState.BagItemState {
    const copy = try arena.alloc(HonamiStoryState.BagItemState, items.len);
    for (items, 0..) |item, index| {
        copy[index] = item;
        copy[index].ori_buff_temp_ids = try arena.dupe(i32, item.ori_buff_temp_ids);
        copy[index].child_buff_temp_ids = try arena.dupe(i32, item.child_buff_temp_ids);
    }
    return copy;
}

fn copyRoles(arena: std.mem.Allocator, roles: []const HonamiStoryState.RoleState) ![]HonamiStoryState.RoleState {
    const copy = try arena.alloc(HonamiStoryState.RoleState, roles.len);
    for (roles, 0..) |role, index| {
        copy[index] = role;
        copy[index].unlocked_slots = try arena.dupe(i32, role.unlocked_slots);
    }
    return copy;
}

fn collectionCount(state: *const HonamiStoryState, item_id: i32) i32 {
    for (state.collection) |entry| {
        if (entry.id == item_id) return entry.count;
    }
    return 0;
}

fn setCollectionCount(arena: std.mem.Allocator, state: *HonamiStoryState, item_id: i32, count: i32) !void {
    for (state.collection) |*entry| {
        if (entry.id == item_id) {
            entry.count = count;
            return;
        }
    }
    const next = try arena.alloc(HonamiStoryState.CountState, state.collection.len + 1);
    @memcpy(next[0..state.collection.len], state.collection);
    next[state.collection.len] = .{ .id = item_id, .count = count };
    state.collection = next;
}

fn findAreaState(state: *const HonamiStoryState, area_id: i32) ?HonamiStoryState.AreaState {
    for (state.areas) |entry| {
        if (entry.id == area_id) return entry;
    }
    return null;
}

fn areaCleared(state: *const HonamiStoryState, area_id: i32) bool {
    const entry = findAreaState(state, area_id) orelse return false;
    return entry.cleared;
}

fn setAreaState(arena: std.mem.Allocator, state: *HonamiStoryState, entry: HonamiStoryState.AreaState) !void {
    const next = try arena.alloc(HonamiStoryState.AreaState, state.areas.len + 1);
    var copied: usize = 0;
    var replaced = false;
    for (state.areas) |existing| {
        if (existing.id == entry.id) {
            next[copied] = entry;
            replaced = true;
        } else {
            next[copied] = existing;
        }
        copied += 1;
    }
    if (!replaced) next[copied] = entry;
    state.areas = if (replaced) next[0..copied] else next[0 .. copied + 1];
}

fn areaUnlocked(assets: *const Assets, state: *const HonamiStoryState, activity_id: i32, row: Assets.DataTables.HonamiStoryArea) bool {
    var previous: ?Assets.DataTables.HonamiStoryArea = null;
    for (assets.tables.honami_story_area.items) |other| {
        if (other.ActivityId != activity_id) continue;
        if (other.Order >= row.Order) continue;
        if (previous == null or other.Order > previous.?.Order) previous = other;
    }
    if (previous) |prev| return areaCleared(state, prev.Id);
    return true;
}

fn findTowerState(state: *const HonamiStoryState, floor: i32) ?HonamiStoryState.TowerState {
    for (state.tower) |entry| {
        if (entry.floor == floor) return entry;
    }
    return null;
}

fn setTowerState(arena: std.mem.Allocator, state: *HonamiStoryState, entry: HonamiStoryState.TowerState) !void {
    const next = try arena.alloc(HonamiStoryState.TowerState, state.tower.len + 1);
    var copied: usize = 0;
    var replaced = false;
    for (state.tower) |existing| {
        if (existing.floor == entry.floor) {
            next[copied] = entry;
            replaced = true;
        } else {
            next[copied] = existing;
        }
        copied += 1;
    }
    if (!replaced) next[copied] = entry;
    state.tower = if (replaced) next[0..copied] else next[0 .. copied + 1];
}

fn towerFloorUnlocked(assets: *const Assets, state: *const HonamiStoryState, activity_id: i32, floor: i32) bool {
    var previous: i32 = 0;
    for (assets.tables.honami_story_top_tower.items) |other| {
        if (other.ActivityId != activity_id) continue;
        if (other.Floor >= floor) continue;
        if (other.Floor > previous) previous = other.Floor;
    }
    if (previous == 0) return true;
    const entry = findTowerState(state, previous) orelse return false;
    return entry.cleared;
}

pub fn effectiveTowerDanger(state: *const HonamiStoryState, activity: Assets.DataTables.HonamiStoryActivity) i32 {
    if (state.tower_danger_level > 0) return state.tower_danger_level;
    return activity.OriTopTowerDangerLevel;
}

pub fn maxClearedTowerFloor(assets: *const Assets, state: *const HonamiStoryState, activity_id: i32) i32 {
    var max_floor: i32 = 0;
    for (assets.tables.honami_story_top_tower.items) |row| {
        if (row.ActivityId != activity_id) continue;
        const entry = findTowerState(state, row.Floor) orelse continue;
        if (entry.cleared and row.Floor > max_floor) max_floor = row.Floor;
    }
    return max_floor;
}


const STARTER_SLOTS = [_]i32{ 1, 2 };
const WAREHOUSE_CELLS = 385;
const WAREHOUSE_WIDTH = 7;

fn defaultSlots(arena: std.mem.Allocator) ![]i32 {
    return arena.dupe(i32, &STARTER_SLOTS);
}

fn slotUnlocked(role: *const HonamiStoryState.RoleState, slot: i32) bool {
    return containsId(role.unlocked_slots, slot);
}

fn itemRow(assets: *const Assets, item_id: i32) ?Assets.DataTables.HonamiStoryItem {
    return assets.tables.honami_story_item.getDataById(item_id);
}

fn equipRow(assets: *const Assets, item_id: i32) ?Assets.DataTables.HonamiStoryEquip {
    return assets.tables.honami_story_equip.getDataById(item_id);
}

fn weaponRow(assets: *const Assets, activity_id: i32, weapon_id: i32) ?Assets.DataTables.HonamiStoryWeapon {
    const row = assets.tables.honami_story_weapon.getDataById(weapon_id) orelse return null;
    if (row.ActivityId != activity_id) return null;
    return row;
}

fn appendBagItem(arena: std.mem.Allocator, state: *HonamiStoryState, item: HonamiStoryState.BagItemState) !void {
    const next = try arena.alloc(HonamiStoryState.BagItemState, state.bag_items.len + 1);
    @memcpy(next[0..state.bag_items.len], state.bag_items);
    next[state.bag_items.len] = item;
    state.bag_items = next;
}

fn nextBagItem(arena: std.mem.Allocator, state: *HonamiStoryState, item_id: i32, pos: i32) !void {
    const entry: HonamiStoryState.BagItemState = .{
        .incr_id = state.next_incr_id,
        .item_id = item_id,
        .pos = pos,
    };
    state.next_incr_id = satAdd(state.next_incr_id, 1);
    try appendBagItem(arena, state, entry);
}

fn appendSortedId(arena: std.mem.Allocator, ids: []const i32, id: i32) ![]i32 {
    var count: usize = 0;
    for (ids) |existing| {
        if (existing == id) return arena.dupe(i32, ids);
        if (existing < id) count += 1;
    }
    const next = try arena.alloc(i32, ids.len + 1);
    @memcpy(next[0..count], ids[0..count]);
    next[count] = id;
    @memcpy(next[count + 1 ..], ids[count..]);
    return next;
}

fn markOccupied(occupied: *[WAREHOUSE_CELLS]bool, occupy: []const i32, pos: i32) void {
    const w: i32 = if (occupy.len > 0 and occupy[0] > 0) occupy[0] else 1;
    const h: i32 = if (occupy.len > 1 and occupy[1] > 0) occupy[1] else 1;
    var row: i32 = 0;
    while (row < h) : (row += 1) {
        var col: i32 = 0;
        while (col < w) : (col += 1) {
            const idx = pos + col + row * WAREHOUSE_WIDTH;
            if (idx >= 0 and idx < WAREHOUSE_CELLS) occupied[@intCast(idx)] = true;
        }
    }
}

fn findFreePos(occupied: *const [WAREHOUSE_CELLS]bool, occupy: []const i32) ?i32 {
    const w: i32 = if (occupy.len > 0 and occupy[0] > 0) occupy[0] else 1;
    const h: i32 = if (occupy.len > 1 and occupy[1] > 0) occupy[1] else 1;
    var pos: i32 = 0;
    while (pos < WAREHOUSE_CELLS) : (pos += 1) {
        if (@mod(pos, WAREHOUSE_WIDTH) + w > WAREHOUSE_WIDTH) continue;
        var fits = true;
        var row: i32 = 0;
        while (row < h and fits) : (row += 1) {
            var col: i32 = 0;
            while (col < w) : (col += 1) {
                const idx = pos + col + row * WAREHOUSE_WIDTH;
                if (idx >= WAREHOUSE_CELLS or occupied[@intCast(idx)]) {
                    fits = false;
                    break;
                }
            }
        }
        if (fits) return pos;
    }
    return null;
}

fn ensureInitialized(
    assets: *const Assets,
    activity_id: i32,
    arena: std.mem.Allocator,
    state: *HonamiStoryState,
) !void {
    if (state.initialized) return;
    state.initialized = true;
    state.activity_id = activity_id;

    var role_ids = [_]i32{ 0, 0, 0 };
    var role_count: usize = 0;
    for (assets.tables.honami_story_equip.items) |row| {
        if (row.RoleId <= 0) continue;
        if (containsId(role_ids[0..role_count], row.RoleId)) continue;
        role_ids[role_count] = row.RoleId;
        role_count += 1;
        if (role_count == role_ids.len) break;
    }
    state.roles = try arena.alloc(HonamiStoryState.RoleState, 3);
    for (0..3) |index| {
        if (index < role_count) {
            state.roles[index] = .{
                .role_id = role_ids[index],
                .unlocked_slots = try defaultSlots(arena),
                .dress_weapon = 0,
            };
        } else {
            state.roles[index] = .{};
        }
    }

    var unlocked: std.ArrayList(i32) = .empty;
    var seen_types: std.ArrayList(i32) = .empty;
    for (assets.tables.honami_story_weapon.items) |row| {
        if (row.ActivityId != activity_id) continue;
        if (containsId(seen_types.items, row.Type)) continue;
        try seen_types.append(arena, row.Type);
        try unlocked.append(arena, row.Id);
    }
    if (unlocked.items.len == 0) {
        for (assets.tables.honami_story_weapon.items) |row| {
            if (row.ActivityId != activity_id) continue;
            try unlocked.append(arena, row.Id);
        }
    }
    state.unlocked_weapons = try unlocked.toOwnedSlice(arena);
    if (state.roles[0].role_id != 0 and state.unlocked_weapons.len > 0) {
        state.roles[0].dress_weapon = state.unlocked_weapons[0];
    }

    for (state.roles, 0..) |*role, position| {
        if (role.role_id == 0) continue;
        var chosen: usize = 0;
        var chosen_ids: [STARTER_SLOTS.len]i32 = undefined;
        for (assets.tables.honami_story_equip.items) |eq| {
            if (eq.RoleId != role.role_id) continue;
            if (containsId(chosen_ids[0..chosen], eq.Id)) continue;
            const item = itemRow(assets, eq.Id) orelse continue;
            if (item.ItemType != 1) continue;
            const slot = STARTER_SLOTS[chosen];
            const pos: i32 = @as(i32, @intCast(position + 1)) * 100 + slot;
            try nextBagItem(arena, state, eq.Id, pos);
            chosen_ids[chosen] = eq.Id;
            chosen += 1;
            if (chosen == STARTER_SLOTS.len) break;
        }
    }

    var occupied = [_]bool{false} ** WAREHOUSE_CELLS;
    var placed: usize = 0;
    for (assets.tables.honami_story_item.items) |item| {
        if (item.ActivityId != activity_id) continue;
        if (item.ItemType != 2) continue;
        if (placed >= 2) break;
        const pos = findFreePos(&occupied, item.GridOccupy) orelse break;
        markOccupied(&occupied, item.GridOccupy, pos);
        try nextBagItem(arena, state, item.Id, pos);
        placed += 1;
    }
}

fn targetsFromRequest(arena: std.mem.Allocator, req: pb.HonamiStoryActionRequest) !?[]const i32 {
    if (req.Ids.items.len > 0) {
        for (req.Ids.items, 0..) |id, index| {
            if (id <= 0) return null;
            if (std.mem.indexOfScalar(i32, req.Ids.items[0..index], id) != null) return null;
        }
        return req.Ids.items;
    }
    if (req.Id > 0) {
        const single = try arena.alloc(i32, 1);
        single[0] = req.Id;
        return single;
    }
    return null;
}

fn appendDrop(
    assets: *const Assets,
    drop_id: i32,
    grants: *std.ArrayList(item_txn.Item),
    arena: std.mem.Allocator,
) !void {
    if (drop_id <= 0) return;
    var resolved: std.ArrayList(Reward.Item) = .empty;
    try Reward.resolveReward(assets, drop_id, &resolved, arena);
    for (resolved.items) |item| {
        if (item.id <= 0 or item.count <= 0) continue;
        try grants.append(arena, .{ .id = item.id, .count = item.count });
    }
}

fn appendConsumeMap(
    map: anytype,
    consumes: *std.ArrayList(item_txn.Item),
    arena: std.mem.Allocator,
) !void {
    var it = map.map.iterator();
    while (it.next()) |entry| {
        const id = entry.key_ptr.*;
        const count = entry.value_ptr.*;
        if (id <= 0 or count <= 0) continue;
        try consumes.append(arena, .{ .id = id, .count = count });
    }
}

fn stateSavePath(arena: std.mem.Allocator, player_id: i32) ![]const u8 {
    return std.fmt.allocPrint(arena, "player/{d}/{s}", .{ player_id, HonamiStoryState.data_path });
}

fn commitState(
    ctx: *const Context,
    next_state: HonamiStoryState,
    consumes: []const item_txn.Item,
    grants: []const item_txn.Item,
) !void {
    const save: FileSystem.Save = .{
        .path = try stateSavePath(ctx.alloc.arena, ctx.player_id),
        .content = try file_util.serializeZon(ctx.alloc.arena, next_state),
    };
    const extras = [_]FileSystem.Save{save};
    _ = try item_txn.transact(
        ctx.alloc,
        ctx.fs,
        ctx.conn,
        ctx.io,
        ctx.assets,
        ctx.inventory_comp,
        ctx.basic_comp,
        consumes,
        grants,
        &extras,
    );
}

fn commitSimple(ctx: *const Context, next_state: HonamiStoryState) !void {
    const save: FileSystem.Save = .{
        .path = try stateSavePath(ctx.alloc.arena, ctx.player_id),
        .content = try file_util.serializeZon(ctx.alloc.arena, next_state),
    };
    try ctx.fs.writeRewards(&.{save});
}

fn resolveActivity(ctx: *const Context, requested: i32) ?Assets.DataTables.HonamiStoryActivity {
    if (requested > 0) return ctx.assets.tables.honami_story_activity.getDataById(requested);
    return ctx.assets.tables.honami_story_activity.getDataById(defaultActivityId(ctx.assets));
}

/// Applies a client Honami action. Validates everything before writing; state
/// and inventory changes are committed together through writeRewards.
pub fn applyAction(ctx: *const Context, state: *HonamiStoryState, req: pb.HonamiStoryActionRequest) !Outcome {
    const activity = resolveActivity(ctx, req.ActivityId) orelse {
        return .{ .code = if (req.ActivityId > 0) .HonamiStoryActivityIdErr else .HonamiStoryNoConfig };
    };
    if (req.ActivityId != 0 and req.ActivityId != activity.ActivityId) {
        return .{ .code = .HonamiStoryActivityIdErr };
    }
    const action = std.enums.fromInt(Action, req.Action) orelse {
        return .{ .code = .RequestParamError };
    };
    if (state.activity_id != 0 and state.activity_id != activity.ActivityId) {
        // A different activity run starts fresh; only one Honami activity is
        // shipped in 4.0, so old state simply does not match.
        state.* = .{ .activity_id = activity.ActivityId };
    }

    var next = try deepCopy(ctx.alloc.arena, state.*);
    next.activity_id = activity.ActivityId;
    try ensureInitialized(ctx.assets, activity.ActivityId, ctx.alloc.arena, &next);
    var consumes: std.ArrayList(item_txn.Item) = .empty;
    var grants: std.ArrayList(item_txn.Item) = .empty;

    switch (action) {
        .collect_item => {
            const row = findCollectionRow(ctx.assets, activity.ActivityId, req.Id) orelse
                return .{ .code = .HonamiStoryNoConfig, .error_params = req.Id };
            if (req.Count <= 0) return .{ .code = .RequestParamError };
            const current = collectionCount(&next, row.ItemId);
            try setCollectionCount(ctx.alloc.arena, &next, row.ItemId, satAdd(current, req.Count));
            try commitSimple(ctx, next);
            state.* = next;
            return .{ .code = .Success, .activity_id = activity.ActivityId };
        },
        .claim_item_collection => {
            const ids = try targetsFromRequest(ctx.alloc.arena, req) orelse
                return .{ .code = .RequestParamError };
            for (ids) |id| {
                const row = findCollectionRow(ctx.assets, activity.ActivityId, id) orelse
                    return .{ .code = .HonamiStoryNoConfig, .error_params = id };
                if (containsId(next.collection_claimed, id))
                    return .{ .code = .HonamiStoryIsRewarded, .error_params = id };
                if (row.DropNum > 0 and collectionCount(&next, id) < row.DropNum)
                    return .{ .code = .HonamiStoryNoFinish, .error_params = id };
                try appendDrop(ctx.assets, row.DropId, &grants, ctx.alloc.arena);
                next.collection_claimed = try appendId(ctx.alloc.arena, next.collection_claimed, id);
            }
        },
        .claim_mascot => {
            const ids = try targetsFromRequest(ctx.alloc.arena, req) orelse
                return .{ .code = .RequestParamError };
            for (ids) |id| {
                const row = findMascotRow(ctx.assets, activity.ActivityId, id) orelse
                    return .{ .code = .HonamiStoryNoConfig, .error_params = id };
                if (containsId(next.mascot_claimed, id))
                    return .{ .code = .HonamiStoryIsRewarded, .error_params = id };
                if (row.AreaId > 0) {
                    const area_row = ctx.assets.tables.honami_story_area.getDataById(row.AreaId) orelse
                        return .{ .code = .HonamiStoryNoConfig, .error_params = row.AreaId };
                    if (!areaUnlocked(ctx.assets, &next, activity.ActivityId, area_row))
                        return .{ .code = .HonamiStoryAreaNoUnlock, .error_params = row.AreaId };
                }
                try appendDrop(ctx.assets, row.DropId, &grants, ctx.alloc.arena);
                next.mascot_claimed = try appendId(ctx.alloc.arena, next.mascot_claimed, id);
            }
        },
        .claim_score_reward => {
            const ids = try targetsFromRequest(ctx.alloc.arena, req) orelse
                return .{ .code = .RequestParamError };
            const score: i32 = if (activity.ScoreItemId > 0) ctx.inventory_comp.info.normalItemCount(activity.ScoreItemId) else 0;
            for (ids) |id| {
                const row = findScoreRow(ctx.assets, activity.ActivityId, id) orelse
                    return .{ .code = .HonamiStoryNoConfig, .error_params = id };
                if (containsId(next.score_claimed, id))
                    return .{ .code = .HonamiStoryIsRewarded, .error_params = id };
                if (score < row.Score)
                    return .{ .code = .HonamiStoryNoFinish, .error_params = id };
                try appendDrop(ctx.assets, row.DropId, &grants, ctx.alloc.arena);
                next.score_claimed = try appendId(ctx.alloc.arena, next.score_claimed, id);
            }
        },
        .claim_resident_task => {
            const ids = try targetsFromRequest(ctx.alloc.arena, req) orelse
                return .{ .code = .RequestParamError };
            for (ids) |id| {
                const row = findResidentRow(ctx.assets, activity.ActivityId, id) orelse
                    return .{ .code = .HonamiStoryNoConfig, .error_params = id };
                if (containsId(next.resident_claimed, id))
                    return .{ .code = .HonamiStoryIsRewarded, .error_params = id };
                try appendDrop(ctx.assets, row.DropId, &grants, ctx.alloc.arena);
                next.resident_claimed = try appendId(ctx.alloc.arena, next.resident_claimed, id);
            }
        },
        .claim_limit_task => {
            const ids = try targetsFromRequest(ctx.alloc.arena, req) orelse
                return .{ .code = .RequestParamError };
            for (ids) |id| {
                const row = findLimitRow(ctx.assets, activity.ActivityId, id) orelse
                    return .{ .code = .HonamiStoryNoConfig, .error_params = id };
                if (containsId(next.limit_claimed, id))
                    return .{ .code = .HonamiStoryIsRewarded, .error_params = id };
                try appendDrop(ctx.assets, row.DropId, &grants, ctx.alloc.arena);
                next.limit_claimed = try appendId(ctx.alloc.arena, next.limit_claimed, id);
            }
        },
        .activate_talent => {
            if (req.Id <= 0) return .{ .code = .RequestParamError };
            const row = ctx.assets.tables.honami_story_talent.getDataById(req.Id) orelse
                return .{ .code = .HonamiStoryNoConfig, .error_params = req.Id };
            if (row.ActivityId != activity.ActivityId)
                return .{ .code = .HonamiStoryNoConfig, .error_params = req.Id };
            if (containsId(next.talents, req.Id))
                return .{ .code = .HonamiStoryHadActivateTalent, .error_params = req.Id };
            for (row.PreId) |pre_id| {
                if (!containsId(next.talents, pre_id))
                    return .{ .code = .HonamiStoryPreSlotUnlock, .error_params = pre_id };
            }
            if (row.Area > 0) {
                if (findAreaRowByOrder(ctx.assets, activity.ActivityId, row.Area)) |area_row| {
                    if (!areaUnlocked(ctx.assets, &next, activity.ActivityId, area_row))
                        return .{ .code = .HonamiStoryAreaNoUnlock, .error_params = row.Area };
                }
            }
            try appendConsumeMap(row.ConsumeItems, &consumes, ctx.alloc.arena);
            next.talents = try appendId(ctx.alloc.arena, next.talents, req.Id);
        },
        .life_support_up => {
            const target_level = next.life_support_level + 1;
            var next_row: ?Assets.DataTables.HonamiStoryLifeSupport = null;
            for (ctx.assets.tables.honami_story_life_support.items) |row| {
                if (row.ActivityId == activity.ActivityId and row.Level == target_level) {
                    next_row = row;
                    break;
                }
            }
            const row = next_row orelse return .{ .code = .HonamiStoryLifeSupportFullLevel };
            try appendConsumeMap(row.ConsumeItems, &consumes, ctx.alloc.arena);
            next.life_support_level = target_level;
        },
        .enter_area => {
            if (req.Id <= 0) return .{ .code = .RequestParamError };
            const row = ctx.assets.tables.honami_story_area.getDataById(req.Id) orelse
                return .{ .code = .HonamiStoryNoConfig, .error_params = req.Id };
            if (row.ActivityId != activity.ActivityId)
                return .{ .code = .HonamiStoryNoConfig, .error_params = req.Id };
            if (!areaUnlocked(ctx.assets, &next, activity.ActivityId, row))
                return .{ .code = .HonamiStoryAreaNoUnlock, .error_params = req.Id };
            var entry = findAreaState(&next, row.Id) orelse HonamiStoryState.AreaState{ .id = row.Id, .danger_level = row.DangerLevel };
            if (entry.danger_level <= 0) entry.danger_level = row.DangerLevel;
            try setAreaState(ctx.alloc.arena, &next, entry);
            try commitSimple(ctx, next);
            state.* = next;
            return .{ .code = .Success, .activity_id = activity.ActivityId };
        },
        .clear_area => {
            if (req.Id <= 0) return .{ .code = .RequestParamError };
            const row = ctx.assets.tables.honami_story_area.getDataById(req.Id) orelse
                return .{ .code = .HonamiStoryNoConfig, .error_params = req.Id };
            if (row.ActivityId != activity.ActivityId)
                return .{ .code = .HonamiStoryNoConfig, .error_params = req.Id };
            if (!areaUnlocked(ctx.assets, &next, activity.ActivityId, row))
                return .{ .code = .HonamiStoryAreaNoUnlock, .error_params = req.Id };
            var entry = findAreaState(&next, row.Id) orelse HonamiStoryState.AreaState{ .id = row.Id, .danger_level = row.DangerLevel };
            if (entry.cleared) return .{ .code = .HonamiStoryRewardRepeat, .error_params = req.Id };
            entry.cleared = true;
            if (entry.danger_level <= 0) entry.danger_level = row.DangerLevel;
            try setAreaState(ctx.alloc.arena, &next, entry);
            try commitSimple(ctx, next);
            state.* = next;
            return .{ .code = .Success, .activity_id = activity.ActivityId };
        },
        .claim_area_task => {
            if (req.Id <= 0) return .{ .code = .RequestParamError };
            const row = ctx.assets.tables.honami_story_area_task.getDataById(req.Id) orelse
                return .{ .code = .HonamiStoryNoConfig, .error_params = req.Id };
            if (row.ActivityId != activity.ActivityId)
                return .{ .code = .HonamiStoryNoConfig, .error_params = req.Id };
            if (!areaCleared(&next, row.AreaId))
                return .{ .code = .HonamiStoryNoFinish, .error_params = row.Id };
            if (containsId(next.area_task_claimed, req.Id))
                return .{ .code = .HonamiStoryRewardRepeat, .error_params = req.Id };
            // Several AreaTask rows share one DropId per area; the reward is
            // once per area so claiming a second row cannot duplicate the pack.
            for (next.area_task_claimed) |claimed_id| {
                const claimed_row = ctx.assets.tables.honami_story_area_task.getDataById(claimed_id) orelse continue;
                if (claimed_row.AreaId == row.AreaId)
                    return .{ .code = .HonamiStoryRewardRepeat, .error_params = req.Id };
            }
            try appendDrop(ctx.assets, row.DropId, &grants, ctx.alloc.arena);
            next.area_task_claimed = try appendId(ctx.alloc.arena, next.area_task_claimed, req.Id);
        },
        .claim_area_secret => {
            if (req.Id <= 0) return .{ .code = .RequestParamError };
            const row = ctx.assets.tables.honami_story_area.getDataById(req.Id) orelse
                return .{ .code = .HonamiStoryNoConfig, .error_params = req.Id };
            if (row.ActivityId != activity.ActivityId)
                return .{ .code = .HonamiStoryNoConfig, .error_params = req.Id };
            if (!areaCleared(&next, row.Id))
                return .{ .code = .HonamiStoryNoFinish, .error_params = req.Id };
            var entry = findAreaState(&next, row.Id) orelse HonamiStoryState.AreaState{ .id = row.Id };
            if (entry.secret_claimed) return .{ .code = .HonamiStoryRewardRepeat, .error_params = req.Id };
            entry.secret_claimed = true;
            try setAreaState(ctx.alloc.arena, &next, entry);
            try appendDrop(ctx.assets, row.DropId, &grants, ctx.alloc.arena);
        },
        .tower_settle => {
            if (req.Id <= 0) return .{ .code = .RequestParamError };
            const row = ctx.assets.tables.honami_story_top_tower.getDataById(req.Id) orelse
                return .{ .code = .HonamiStoryNoConfig, .error_params = req.Id };
            if (row.ActivityId != activity.ActivityId)
                return .{ .code = .HonamiStoryNoConfig, .error_params = req.Id };
            if (!towerFloorUnlocked(ctx.assets, &next, activity.ActivityId, row.Floor))
                return .{ .code = .HonamiStoryPreSlotUnlock, .error_params = row.Floor };
            var entry = findTowerState(&next, row.Floor) orelse HonamiStoryState.TowerState{ .floor = row.Floor };
            if (entry.cleared) return .{ .code = .HonamiStoryRewardRepeat, .error_params = row.Id };
            const danger = effectiveTowerDanger(&next, activity);
            if (danger < activity.OriTopTowerDangerLevel or (activity.MaxTopTowerDangerLevel > 0 and danger > activity.MaxTopTowerDangerLevel))
                return .{ .code = .HonamiStoryDangerLevelIllegal, .error_params = danger };
            entry.cleared = true;
            entry.danger_level = danger;
            try setTowerState(ctx.alloc.arena, &next, entry);
            try appendDrop(ctx.assets, row.DropId, &grants, ctx.alloc.arena);
        },
        .tower_danger => {
            const level = req.Id;
            if (level < activity.OriTopTowerDangerLevel or (activity.MaxTopTowerDangerLevel > 0 and level > activity.MaxTopTowerDangerLevel))
                return .{ .code = .HonamiStoryDangerLevelIllegal, .error_params = level };
            // A danger level higher than the starting tier costs the
            // HonamiStoryDangerLevel ConsumeItems configured for that level.
            var configured = false;
            for (ctx.assets.tables.honami_story_danger_level.items) |row| {
                if (row.ActivityId != activity.ActivityId or row.Level != level) continue;
                configured = true;
                try appendConsumeMap(row.ConsumeItems, &consumes, ctx.alloc.arena);
                break;
            }
            if (!configured) return .{ .code = .HonamiStoryNoConfig, .error_params = level };
            next.tower_danger_level = level;
        },
        .area_danger => {
            if (req.Id <= 0 or req.Count <= 0) return .{ .code = .RequestParamError };
            const row = ctx.assets.tables.honami_story_area.getDataById(req.Id) orelse
                return .{ .code = .HonamiStoryNoConfig, .error_params = req.Id };
            if (row.ActivityId != activity.ActivityId)
                return .{ .code = .HonamiStoryNoConfig, .error_params = req.Id };
            if (!areaUnlocked(ctx.assets, &next, activity.ActivityId, row))
                return .{ .code = .HonamiStoryAreaNoUnlock, .error_params = req.Id };
            if (req.Count < activity.OriAreaDangerLevel or (activity.MaxAreaDangerLevel > 0 and req.Count > activity.MaxAreaDangerLevel))
                return .{ .code = .HonamiStoryDangerLevelIllegal, .error_params = req.Count };
            var entry = findAreaState(&next, row.Id) orelse HonamiStoryState.AreaState{ .id = row.Id };
            entry.danger_level = req.Count;
            try setAreaState(ctx.alloc.arena, &next, entry);
            try commitSimple(ctx, next);
            state.* = next;
            return .{ .code = .Success, .activity_id = activity.ActivityId };
        },
        .equip_role => {
            const provided = req.Ids.items;
            if (provided.len == 0 or provided.len > 3) return .{ .code = .RequestParamError };
            var role_ids = [_]i32{ 0, 0, 0 };
            var seen = [_]i32{ 0, 0, 0 };
            for (provided, 0..) |id, index| {
                if (id < 0) return .{ .code = .RequestParamError };
                role_ids[index] = id;
                if (id == 0) continue;
                if (ctx.assets.tables.role_info.getDataById(id) == null)
                    return .{ .code = .HonamiStoryRoleNoValid, .error_params = id };
                if (containsId(seen[0..], id)) return .{ .code = .RequestParamError, .error_params = id };
                for (&seen) |*entry| {
                    if (entry.* == 0) {
                        entry.* = id;
                        break;
                    }
                }
            }
            const new_roles = try ctx.alloc.arena.alloc(HonamiStoryState.RoleState, 3);
            for (0..3) |position| {
                const role_id = role_ids[position];
                if (role_id == 0) {
                    new_roles[position] = .{};
                    continue;
                }
                var existing: ?HonamiStoryState.RoleState = null;
                for (next.roles, 0..) |role, old_position| {
                    if (role.role_id != role_id) continue;
                    existing = role;
                    if (old_position != position) {
                        const old_base: i32 = @as(i32, @intCast(old_position + 1)) * 100;
                        const new_base: i32 = @as(i32, @intCast(position + 1)) * 100;
                        for (next.bag_items) |*item| {
                            if (item.pos > old_base and item.pos < old_base + 100) {
                                item.pos = new_base + (item.pos - old_base);
                            }
                        }
                    }
                    break;
                }
                if (existing) |role| {
                    new_roles[position] = .{
                        .role_id = role_id,
                        .unlocked_slots = try ctx.alloc.arena.dupe(i32, role.unlocked_slots),
                        .dress_weapon = role.dress_weapon,
                    };
                } else {
                    new_roles[position] = .{
                        .role_id = role_id,
                        .unlocked_slots = try defaultSlots(ctx.alloc.arena),
                        .dress_weapon = 0,
                    };
                }
            }
            for (next.bag_items) |*item| {
                if (item.pos < 101 or item.pos >= 400) continue;
                const pos_index = @divTrunc(item.pos, 100) - 1;
                if (pos_index < 0 or pos_index >= 3) {
                    item.pos = -1;
                    continue;
                }
                const role = new_roles[@intCast(pos_index)];
                const slot = @mod(item.pos, 100);
                if (role.role_id == 0 or slot < 1 or slot > 6 or !slotUnlocked(&role, slot)) {
                    item.pos = -1;
                    continue;
                }
                const eq = equipRow(ctx.assets, item.item_id) orelse {
                    item.pos = -1;
                    continue;
                };
                if (eq.RoleId != 0 and eq.RoleId != role.role_id) item.pos = -1;
            }
            for (new_roles) |*role| {
                if (role.dress_weapon == 0) continue;
                if (role.role_id == 0 or !containsId(next.unlocked_weapons, role.dress_weapon)) {
                    role.dress_weapon = 0;
                }
            }
            var index: usize = 0;
            while (index < new_roles.len) : (index += 1) {
                if (new_roles[index].dress_weapon == 0) continue;
                var other: usize = 0;
                while (other < index) : (other += 1) {
                    if (new_roles[other].dress_weapon == new_roles[index].dress_weapon) {
                        new_roles[index].dress_weapon = 0;
                        break;
                    }
                }
            }
            next.roles = new_roles;
            try commitSimple(ctx, next);
            state.* = next;
            return .{ .code = .Success, .activity_id = activity.ActivityId };
        },
        .dress_weapon => {
            if (req.Id < 0 or req.Id > 2) return .{ .code = .RequestParamError };
            const position: usize = @intCast(req.Id);
            const weapon_id = req.Count;
            if (next.roles[position].role_id == 0)
                return .{ .code = .HonamiStoryRoleNoValid, .error_params = req.Id };
            if (weapon_id < 0) return .{ .code = .RequestParamError };
            if (weapon_id != 0) {
                _ = weaponRow(ctx.assets, activity.ActivityId, weapon_id) orelse
                    return .{ .code = .HonamiStoryNoWeaponConfig, .error_params = weapon_id };
                if (!containsId(next.unlocked_weapons, weapon_id))
                    return .{ .code = .HonamiStoryNoDressWeapon, .error_params = weapon_id };
            }
            if (next.roles[position].dress_weapon == weapon_id) {
                return .{ .code = .Success, .activity_id = activity.ActivityId };
            }
            const old_weapon = next.roles[position].dress_weapon;
            if (weapon_id != 0) {
                for (next.roles, 0..) |*role, index| {
                    if (index != position and role.dress_weapon == weapon_id) {
                        role.dress_weapon = old_weapon;
                        break;
                    }
                }
            }
            next.roles[position].dress_weapon = weapon_id;
            try commitSimple(ctx, next);
            state.* = next;
            return .{ .code = .Success, .activity_id = activity.ActivityId };
        },
        .equip_item => {
            const item_id = req.Id;
            const target_pos = req.Count;
            if (item_id <= 0 or target_pos < 101 or target_pos >= 400)
                return .{ .code = .RequestParamError };
            _ = equipRow(ctx.assets, item_id) orelse
                return .{ .code = .HonamiStoryNoEquipConfig, .error_params = item_id };
            const item_def = itemRow(ctx.assets, item_id) orelse
                return .{ .code = .HonamiStoryNoItemConfig, .error_params = item_id };
            if (item_def.ItemType != 1)
                return .{ .code = .HonamiStoryNoEquipTypeNoMatch, .error_params = item_id };
            const pos_index = @divTrunc(target_pos, 100) - 1;
            const slot = @mod(target_pos, 100);
            if (pos_index < 0 or pos_index >= 3 or slot < 1 or slot > 6)
                return .{ .code = .HonamiStoryEquipPosError, .error_params = target_pos };
            const role = next.roles[@intCast(pos_index)];
            if (role.role_id == 0)
                return .{ .code = .HonamiStoryRoleNoValid, .error_params = @intCast(pos_index) };
            if (!slotUnlocked(&role, slot))
                return .{ .code = .HonamiStoryEquipPosError, .error_params = target_pos };
            const eq = equipRow(ctx.assets, item_id) orelse
                return .{ .code = .HonamiStoryNoEquipConfig, .error_params = item_id };
            if (eq.RoleId != 0 and eq.RoleId != role.role_id)
                return .{ .code = .HonamiStoryNoEquipTypeNoMatch, .error_params = item_id };

            var incoming: ?*HonamiStoryState.BagItemState = null;
            var same_pos = false;
            for (next.bag_items) |*entry| {
                if (entry.item_id != item_id) continue;
                if (entry.pos == target_pos) {
                    same_pos = true;
                    continue;
                }
                if (incoming == null) incoming = entry;
            }
            if (incoming == null) {
                if (same_pos) return .{ .code = .HonamiStoryChangeItemPosSame, .error_params = item_id };
                return .{ .code = .HonamiStoryBagNoHadItem, .error_params = item_id };
            }
            const incoming_item = incoming.?;
            var displaced: ?*HonamiStoryState.BagItemState = null;
            for (next.bag_items) |*entry| {
                if (entry.pos == target_pos and entry.incr_id != incoming_item.incr_id) {
                    displaced = entry;
                    break;
                }
            }
            const old_pos = incoming_item.pos;
            if (displaced) |other| {
                other.pos = if (old_pos >= 101 and old_pos < 400) old_pos else -1;
                other.is_cross = false;
            }
            incoming_item.pos = target_pos;
            incoming_item.is_cross = false;
            try commitSimple(ctx, next);
            state.* = next;
            return .{ .code = .Success, .activity_id = activity.ActivityId };
        },
        .unlock_weapon => {
            if (req.Id <= 0) return .{ .code = .RequestParamError };
            _ = weaponRow(ctx.assets, activity.ActivityId, req.Id) orelse
                return .{ .code = .HonamiStoryNoWeaponConfig, .error_params = req.Id };
            if (containsId(next.unlocked_weapons, req.Id))
                return .{ .code = .HonamiStoryIsUnlocked, .error_params = req.Id };
            next.unlocked_weapons = try appendId(ctx.alloc.arena, next.unlocked_weapons, req.Id);
            try commitSimple(ctx, next);
            state.* = next;
            return .{ .code = .Success, .activity_id = activity.ActivityId };
        },
        .unlock_slot => {
            if (req.Id < 1 or req.Id > 6 or req.Count < 0 or req.Count > 2)
                return .{ .code = .RequestParamError };
            const position: usize = @intCast(req.Count);
            const slot = req.Id;
            const role = next.roles[position];
            if (role.role_id == 0)
                return .{ .code = .HonamiStoryRoleNoValid, .error_params = @intCast(position) };
            if (slotUnlocked(&role, slot))
                return .{ .code = .HonamiStoryIsUnlocked, .error_params = slot };
            for (ctx.assets.tables.honami_story_plugin_slot.items) |row| {
                if (row.ActivityId != activity.ActivityId or row.SlotPos != slot) continue;
                try appendConsumeMap(row.ConsumeItems, &consumes, ctx.alloc.arena);
                break;
            }
            next.roles[position].unlocked_slots = try appendSortedId(ctx.alloc.arena, role.unlocked_slots, slot);
        },
        .sell_item => {
            const ids = try targetsFromRequest(ctx.alloc.arena, req) orelse
                return .{ .code = .RequestParamError };
            var total: i64 = 0;
            for (ids, 0..) |incr_id, idx| {
                for (ids[0..idx]) |prior| {
                    if (prior == incr_id) return .{ .code = .RequestParamError };
                }
                var found: ?HonamiStoryState.BagItemState = null;
                for (next.bag_items) |entry| {
                    if (entry.incr_id == incr_id) {
                        found = entry;
                        break;
                    }
                }
                const entry = found orelse
                    return .{ .code = .HonamiStoryBagNoHadItem, .error_params = incr_id };
                if ((entry.func_value & 1) != 0)
                    return .{ .code = .HonamiStoryItemIsLock, .error_params = incr_id };
                const def = itemRow(ctx.assets, entry.item_id) orelse
                    return .{ .code = .HonamiStoryNoItemConfig, .error_params = entry.item_id };
                if (def.ItemType != 2)
                    return .{ .code = .HonamiStoryItemCanNoSell, .error_params = incr_id };
                total += @max(def.SellPrice, 0);
            }
            var remaining: std.ArrayList(HonamiStoryState.BagItemState) = .empty;
            for (next.bag_items) |entry| {
                if (containsId(ids, entry.incr_id)) continue;
                try remaining.append(ctx.alloc.arena, entry);
            }
            next.bag_items = try remaining.toOwnedSlice(ctx.alloc.arena);
            const earned: i32 = @intCast(@min(total, std.math.maxInt(i32)));
            next.total_revenue = satAdd(next.total_revenue, earned);
            if (earned > 0 and activity.OutCoinItemId > 0) {
                try grants.append(ctx.alloc.arena, .{ .id = activity.OutCoinItemId, .count = earned });
            }
        },
        .buy_shop => {
            if (req.Id <= 0 or req.Count <= 0 or req.Count > 99)
                return .{ .code = .RequestParamError };
            const goods = ctx.assets.tables.shop_fixed.getDataById(req.Id) orelse
                return .{ .code = .HonamiStoryNoItemConfig, .error_params = req.Id };
            if (goods.ShopId != activity.LimitShopId and goods.ShopId != activity.ShopId)
                return .{ .code = .HonamiStoryNoConfig, .error_params = req.Id };
            var bought_count: i32 = 0;
            for (next.shop_bought) |entry| {
                if (entry.id == goods.Id) {
                    bought_count = entry.count;
                    break;
                }
            }
            const limit: i32 = if (goods.LimitNum >= 0) goods.LimitNum else blk: {
                for (ctx.assets.tables.honami_story_plugin_box_item.items) |box| {
                    if (box.ActivityId == activity.ActivityId and box.Id == goods.ItemId) break :blk box.BuyLimit;
                }
                break :blk -1;
            };
            if (limit >= 0 and @as(i64, bought_count) + @as(i64, req.Count) > @as(i64, limit))
                return .{ .code = .HonamiStoryIsRewarded, .error_params = goods.Id };
            var price_it = goods.Price.map.iterator();
            while (price_it.next()) |entry| {
                const cid = std.fmt.parseInt(i32, entry.key_ptr.*, 10) catch continue;
                const unit_cost = entry.value_ptr.*;
                if (cid <= 0 or unit_cost <= 0) continue;
                const total_cost_i64 = @as(i64, unit_cost) * @as(i64, req.Count);
                if (total_cost_i64 > std.math.maxInt(i32)) return .{ .code = .HonamiStoryItemNoBalance, .error_params = goods.Id };
                const total_cost: i32 = @intCast(total_cost_i64);
                if (goods.ShopId == activity.LimitShopId and cid == activity.LimitShopItemId and activity.LimitShopItemMax > 0) {
                    if (@as(i64, next.limit_shop_consumed) + total_cost_i64 > @as(i64, activity.LimitShopItemMax))
                        return .{ .code = .HonamiStoryItemNoBalance, .error_params = goods.Id };
                    next.limit_shop_consumed = satAdd(next.limit_shop_consumed, total_cost);
                }
                try consumes.append(ctx.alloc.arena, .{ .id = cid, .count = total_cost });
            }
            const gain_i64 = @as(i64, @max(goods.ItemNum, 1)) * @as(i64, req.Count);
            if (goods.ItemId <= 0 or gain_i64 > std.math.maxInt(i32))
                return .{ .code = .RequestParamError };
            try grants.append(ctx.alloc.arena, .{ .id = goods.ItemId, .count = @intCast(gain_i64) });
            var updated = false;
            for (next.shop_bought) |*entry| {
                if (entry.id == goods.Id) {
                    entry.count = satAdd(entry.count, req.Count);
                    updated = true;
                    break;
                }
            }
            if (!updated) {
                var list: std.ArrayList(HonamiStoryState.ShopBuyState) = .empty;
                try list.appendSlice(ctx.alloc.arena, next.shop_bought);
                try list.append(ctx.alloc.arena, .{ .id = goods.Id, .count = req.Count });
                next.shop_bought = try list.toOwnedSlice(ctx.alloc.arena);
            }
        },
        .pickup_item => {
            if (req.Id <= 0 or req.Count <= 0 or req.Count > 99)
                return .{ .code = .RequestParamError };
            const def = itemRow(ctx.assets, req.Id) orelse
                return .{ .code = .HonamiStoryNoItemConfig, .error_params = req.Id };
            if (def.ActivityId != activity.ActivityId)
                return .{ .code = .HonamiStoryNoItemConfig, .error_params = req.Id };
            if (def.ItemType != 1 and def.ItemType != 2)
                return .{ .code = .HonamiStoryNoItemConfig, .error_params = req.Id };
            var occupied = [_]bool{false} ** WAREHOUSE_CELLS;
            if (def.ItemType == 2) {
                for (next.bag_items) |entry| {
                    if (entry.pos < 0 or entry.pos >= 100) continue;
                    const other_def = itemRow(ctx.assets, entry.item_id) orelse continue;
                    if (other_def.ItemType != 2) continue;
                    markOccupied(&occupied, other_def.GridOccupy, entry.pos);
                }
            }
            var created: i32 = 0;
            while (created < req.Count) : (created += 1) {
                if (def.ItemType == 2) {
                    const free = findFreePos(&occupied, def.GridOccupy) orelse
                        return .{ .code = .HonamiStoryWareHouseOverSize, .error_params = req.Id };
                    markOccupied(&occupied, def.GridOccupy, free);
                    try nextBagItem(ctx.alloc.arena, &next, req.Id, free);
                } else {
                    try nextBagItem(ctx.alloc.arena, &next, req.Id, -1);
                }
            }
            try commitSimple(ctx, next);
            state.* = next;
            return .{ .code = .Success, .activity_id = activity.ActivityId };
        },
    }

    commitState(ctx, next, consumes.items, grants.items) catch |err| {
        if (err == error.ConsumeNotEnough) {
            return .{ .code = .HonamiStoryItemNoBalance, .error_params = req.Id };
        }
        return err;
    };
    state.* = next;
    return .{ .code = .Success, .activity_id = activity.ActivityId };
}

fn findCollectionRow(assets: *const Assets, activity_id: i32, item_id: i32) ?Assets.DataTables.HonamiStoryItemCollection {
    for (assets.tables.honami_story_item_collection.items) |row| {
        if (row.ActivityId == activity_id and row.ItemId == item_id) return row;
    }
    return null;
}

fn findMascotRow(assets: *const Assets, activity_id: i32, mascot_id: i32) ?Assets.DataTables.HonamiStoryMascot {
    for (assets.tables.honami_story_mascot.items) |row| {
        if (row.ActivityId == activity_id and row.Id == mascot_id) return row;
    }
    return null;
}

fn findScoreRow(assets: *const Assets, activity_id: i32, reward_id: i32) ?Assets.DataTables.HonamiStoryScoreReward {
    for (assets.tables.honami_story_score_reward.items) |row| {
        if (row.ActivityId == activity_id and row.Id == reward_id) return row;
    }
    return null;
}

fn findResidentRow(assets: *const Assets, activity_id: i32, task_id: i32) ?Assets.DataTables.HonamiStoryResidentTask {
    for (assets.tables.honami_story_resident_task.items) |row| {
        if (row.ActivityId == activity_id and row.Id == task_id) return row;
    }
    return null;
}

fn findLimitRow(assets: *const Assets, activity_id: i32, task_id: i32) ?Assets.DataTables.HonamiStoryLimitTask {
    for (assets.tables.honami_story_limit_task.items) |row| {
        if (row.ActivityId == activity_id and row.Id == task_id) return row;
    }
    return null;
}

fn findAreaRowByOrder(assets: *const Assets, activity_id: i32, order: i32) ?Assets.DataTables.HonamiStoryArea {
    for (assets.tables.honami_story_area.items) |row| {
        if (row.ActivityId == activity_id and row.Order == order) return row;
    }
    return null;
}

pub fn lockBagItem(
    ctx: *const Context,
    state: *HonamiStoryState,
    back_pack_id: i32,
    item_uid: i32,
    is_lock: bool,
) !Outcome {
    const activity = resolveActivity(ctx, 0) orelse return .{ .code = .HonamiStoryNoConfig };
    if (item_uid <= 0) return .{ .code = .RequestParamError };
    const pack = ctx.assets.tables.honami_story_back_pack.getDataById(back_pack_id) orelse
        return .{ .code = .HonamiStoryNoBagDb, .error_params = back_pack_id };
    if (pack.ActivityId != activity.ActivityId)
        return .{ .code = .HonamiStoryNoBagDb, .error_params = back_pack_id };
    var next = try deepCopy(ctx.alloc.arena, state.*);
    next.activity_id = activity.ActivityId;
    try ensureInitialized(ctx.assets, activity.ActivityId, ctx.alloc.arena, &next);
    var target: ?*HonamiStoryState.BagItemState = null;
    for (next.bag_items) |*entry| {
        if (entry.incr_id == item_uid) {
            target = entry;
            break;
        }
    }
    const item = target orelse return .{ .code = .HonamiStoryBagNoHadItem, .error_params = item_uid };
    const def = itemRow(ctx.assets, item.item_id) orelse
        return .{ .code = .HonamiStoryNoItemConfig, .error_params = item.item_id };
    const membership_ok = switch (pack.Type) {
        0 => def.ItemType == 2 and item.pos >= 0 and item.pos < 100,
        1 => def.ItemType == 1 and item.pos >= 100,
        else => false,
    };
    if (!membership_ok) return .{ .code = .HonamiStoryBagTypeNoMatch, .error_params = back_pack_id };
    if (is_lock) {
        item.func_value |= 1;
    } else {
        item.func_value &= ~@as(i32, 1);
    }
    try commitSimple(ctx, next);
    state.* = next;
    return .{ .code = .Success, .activity_id = activity.ActivityId };
}

/// Builds the persisted Honami bundle for the init response and activity list.
pub fn buildHonamiStoryWithState(
    ctx: simple_activity2.BuildContext,
) !pb.HonamiStoryActivityInfo {
    const state = loadState(ctx.allocator, ctx.fs, ctx.player_id) catch |err| blk: {
        log.warn("failed to load honami state for player {d}: {t}", .{ ctx.player_id, err });
        break :blk HonamiStoryState{};
    };
    return buildFromState(ctx, state);
}

pub fn buildFromState(
    ctx: simple_activity2.BuildContext,
    state: HonamiStoryState,
) !pb.HonamiStoryActivityInfo {
    const a = ctx.allocator;
    const assets = ctx.assets;
    const activity_id = ctx.activity_id;
    var effective = state;
    if (activity_id > 0) {
        ensureInitialized(assets, activity_id, a, &effective) catch {};
    }
    var data: pb.HonamiStoryActivityInfo = .{};

    var warehouse_row: ?Assets.DataTables.HonamiStoryBackPack = null;
    var equip_row: ?Assets.DataTables.HonamiStoryBackPack = null;
    for (assets.tables.honami_story_back_pack.items) |row| {
        if (row.ActivityId != activity_id) continue;
        if (row.Type == 0 and warehouse_row == null) warehouse_row = row;
        if (row.Type == 1 and equip_row == null) equip_row = row;
    }

    var warehouse_items: std.ArrayList(pb.HonamiStoryBagItemInfo) = .empty;
    var equip_items: std.ArrayList(pb.HonamiStoryBagItemInfo) = .empty;
    for (effective.bag_items) |entry| {
        const def = itemRow(assets, entry.item_id) orelse continue;
        if (def.ItemType == 2) {
            if (entry.pos < 0 or entry.pos >= 100) continue;
            try warehouse_items.append(a, .{
                .HonamiStoryItemInfo = .{
                    .IncrId = entry.incr_id,
                    .HonamiStoryItemId = entry.item_id,
                    .FuncValue = entry.func_value,
                    .HonamiStoryItemInfoContext = .{ .HonamiStoryNormalItemInfo = .{} },
                },
                .HonamiStoryPosInfo = .{ .IsCross = entry.is_cross, .Position = entry.pos },
            });
        } else if (def.ItemType == 1) {
            if (entry.pos < 100) continue;
            var ori: std.ArrayList(i32) = .empty;
            try ori.appendSlice(a, entry.ori_buff_temp_ids);
            var child: std.ArrayList(i32) = .empty;
            try child.appendSlice(a, entry.child_buff_temp_ids);
            try equip_items.append(a, .{
                .HonamiStoryItemInfo = .{
                    .IncrId = entry.incr_id,
                    .HonamiStoryItemId = entry.item_id,
                    .FuncValue = entry.func_value,
                    .HonamiStoryItemInfoContext = .{ .HonamiStoryEquipItemInfo = .{
                        .MainPropLibraryId = entry.main_prop_library_id,
                        .OriBuffTempId = ori,
                        .ChildBuffTempId = child,
                    } },
                },
                .HonamiStoryPosInfo = .{ .IsCross = entry.is_cross, .Position = entry.pos },
            });
        }
    }
    var warehouse: ?pb.HonamiStoryBagInfo = null;
    if (warehouse_row) |row| {
        warehouse = .{
            .BagConfigId = row.Id,
            .Width = row.Wide,
            .BagSize = if (row.Size.len > 0) row.Size[0] else 0,
            .HonamiStoryBagItemInfos = warehouse_items,
        };
    }
    var equip_rack: ?pb.HonamiStoryBagInfo = null;
    if (equip_row) |row| {
        equip_rack = .{
            .BagConfigId = row.Id,
            .Width = row.Wide,
            .BagSize = if (row.Size.len > 0) row.Size[0] else 0,
            .HonamiStoryBagItemInfos = equip_items,
        };
    }
    var rack_list: std.ArrayList(pb.HonamiStoryRackInfo) = .empty;
    for (0..3) |index| {
        const role: HonamiStoryState.RoleState = if (index < effective.roles.len) effective.roles[index] else .{};
        var slots: std.ArrayList(pb.HonamiStorySlotInfo) = .empty;
        for (1..7) |slot_index| {
            const slot: i32 = @intCast(slot_index);
            const unlocked = role.role_id != 0 and containsId(role.unlocked_slots, slot);
            try slots.append(a, .{ .SlotId = slot, .IsUnlock = unlocked });
        }
        try rack_list.append(a, .{
            .RoleId = role.role_id,
            .HonamiStorySlotInfos = slots,
            .DressWeapon = role.dress_weapon,
        });
    }
    var weapon_list: std.ArrayList(i32) = .empty;
    try weapon_list.appendSlice(a, effective.unlocked_weapons);
    data.HonamiStoryPlayerBagInfo = .{
        .Warehouse = warehouse,
        .EquipRack = equip_rack,
        .HonamiStoryRackInfos = rack_list,
        .UnlockWeapon = weapon_list,
    };
    data.LimitShopConsumeItemNum = effective.limit_shop_consumed;
    data.TotalRevenue = effective.total_revenue;

    for (assets.tables.honami_story_item_collection.items) |row| {
        if (row.ActivityId != activity_id) continue;
        const claimed = containsId(effective.collection_claimed, row.ItemId);
        try data.HonamiStoryItemCollectionInfos.append(a, .{
            .HonamiStoryItemId = row.ItemId,
            .Status = if (claimed) 1 else 0,
        });
    }
    for (assets.tables.honami_story_mascot.items) |row| {
        if (row.ActivityId != activity_id) continue;
        try data.HonamiStoryMascotInfos.append(a, .{
            .HonamiStoryMascotId = row.Id,
            .Status = if (containsId(effective.mascot_claimed, row.Id)) 1 else 0,
        });
    }
    for (assets.tables.honami_story_area.items) |row| {
        if (row.ActivityId != activity_id) continue;
        const area_state = findAreaState(&effective, row.Id);
        const unlocked = areaUnlocked(assets, &effective, activity_id, row);
        const status: i32 = if (area_state != null and area_state.?.cleared) 2 else if (unlocked) 1 else 0;
        try data.HonamiStoryAreaInfos.append(a, .{
            .HonamiStoryAreaId = row.Id,
            .Status = status,
            .SecreteStatus = if (area_state != null and area_state.?.secret_claimed) 1 else 0,
        });
    }
    for (assets.tables.honami_story_limit_task.items) |row| {
        if (row.ActivityId != activity_id) continue;
        const claimed = containsId(effective.limit_claimed, row.Id);
        try data.HonamiStoryLimitTask.append(a, .{
            .Id = row.Id,
            .Current = if (claimed) 1 else 0,
            .Target = 1,
            .Status = if (claimed) .ConditionTaskTaken else .ConditionTaskRunning,
        });
    }
    for (assets.tables.honami_story_area_task.items) |row| {
        if (row.ActivityId != activity_id) continue;
        const cleared = areaCleared(&effective, row.AreaId);
        const claimed = containsId(effective.area_task_claimed, row.Id);
        try data.AreaTask.append(a, .{
            .Id = row.Id,
            .Current = if (cleared) 1 else 0,
            .Target = 1,
            .Status = if (!cleared) .ConditionTaskRunning else if (claimed) .ConditionTaskTaken else .ConditionTaskFinish,
        });
    }
    for (assets.tables.honami_story_resident_task.items) |row| {
        if (row.ActivityId != activity_id) continue;
        const claimed = containsId(effective.resident_claimed, row.Id);
        try data.HonamiStoryResidentTask.append(a, .{
            .Id = row.Id,
            .Current = if (claimed) 1 else 0,
            .Target = 1,
            .Status = if (claimed) .ConditionTaskTaken else .ConditionTaskRunning,
        });
    }
    for (assets.tables.honami_story_score_reward.items) |row| {
        if (row.ActivityId != activity_id) continue;
        try data.HonamiStoryScoreRewardInfos.append(a, .{
            .ScoreRewardId = row.Id,
            .Status = if (containsId(effective.score_claimed, row.Id)) 1 else 0,
        });
    }
    for (assets.tables.honami_story_talent.items) |row| {
        if (row.ActivityId != activity_id) continue;
        try data.HonamiStoryTalentInfos.append(a, .{
            .TalentId = row.Id,
            .Status = if (containsId(effective.talents, row.Id)) 1 else 0,
        });
    }
    try data.ActivatedTalentId.appendSlice(a, effective.talents);
    data.LifeSupportLevel = effective.life_support_level;

    if (assets.tables.honami_story_activity.getDataById(activity_id)) |activity| {
        try data.HonamiStoryTopInfos.append(a, .{
            .DangerLevel = effectiveTowerDanger(&effective, activity),
            .MaxFloor = maxClearedTowerFloor(assets, &effective, activity_id),
        });
    }
    return data;
}
