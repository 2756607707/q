const std = @import("std");
const pb = @import("proto").pb;
const Assets = @import("../../data/Assets.zig");
const mem = @import("../../mem.zig");
const Connection = @import("../../network/Connection.zig");
const condition_eval = @import("condition_eval.zig");
const PlayerRoleComponent = @import("../component/player/PlayerRoleComponent.zig");
const PlayerQuestComponent = @import("../component/player/PlayerQuestComponent.zig");
const PlayerSideQuestComponent = @import("../component/player/PlayerSideQuestComponent.zig");
const RoleInfo = @import("../../fs/RoleInfo.zig");

// Builds the RoleFavor rows that both the RoleFavorList request handler and
// the post-login RoleFavorListNotify send.
//
// Level comes from the player's save: RoleInfo.favor is the favour level the
// client shows (fs/RoleInfo.zig, and pb.RoleInfo.Favor is the same field).
// Exp has no server-side storage anywhere in the 4.0 schema, so it is taken
// from the official FavorLevel curve: a fully-progressed save sits at the
// LevelUpExp of the current level, which is what the client renders against
// (`GetFavorLevelConfig(Level).LevelUpExp`).  The previous literal 16800 was a
// copy of FavorLevel[5].LevelUpExp and broke as soon as the save's level moved.
//
// Per-item unlock state comes from each row's CondGroupId.  Every condition
// reachable from FavorWord/FavorStory/FavorGoods is one of RoleFavorLevel,
// RoleBreach or NewQuestState, so those three are evaluated here against the
// same 0/2/3 quest-state ladder the rest of the server uses.
//
// FavorItem.Status: 0 locked, 1 can-unlock, 2 unlocked.
pub fn pushList(
    conn: *Connection,
    alloc: mem.Alloc,
    assets: *const Assets,
    role_comp: *PlayerRoleComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
    io: std.Io,
) !void {
    try conn.push(alloc.gpa, io, pb.RoleFavorListNotify{
        .FavorList = try buildList(alloc.arena, assets, role_comp, quest_comp, side_quest_comp),
    });
}

pub fn buildList(
    arena: std.mem.Allocator,
    assets: *const Assets,
    role_comp: *PlayerRoleComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
) !std.ArrayList(pb.RoleFavor) {
    var list: std.ArrayList(pb.RoleFavor) = .empty;

    var iterator = role_comp.role_map.iterator();
    while (iterator.next()) |entry| {
        try list.append(arena, try buildOnePersisted(
            arena,
            assets,
            entry.key_ptr.*,
            entry.value_ptr,
            quest_comp,
            side_quest_comp,
        ));
    }

    return list;
}

// Collects the favour ids this player already unlocked (scope 4, key
// "favor_unlock:<role>:<item_type>", ref_id = item id) so the list/notify shows
// the same state the client last had. Unlocks are stored per item type, so one
// call is made per FavorItemType and the results are concatenated by the caller;
// a single flat list would reintroduce the cross-type id collision the typed key
// exists to prevent.
pub fn unlockedIds(
    arena: std.mem.Allocator,
    quest_comp: *const PlayerQuestComponent,
    role_id: i32,
) !std.ArrayList(i32) {
    var out: std.ArrayList(i32) = .empty;
    for ([_]pb.FavorItemType{ .Word, .Story, .Goods }) |item_type| {
        const key = try unlockKey(arena, role_id, item_type);
        for (quest_comp.info.vars) |entry| {
            if (entry.scope != unlock_scope) continue;
            if (!std.mem.eql(u8, entry.key, key)) continue;
            if (entry.int_value == 0) continue;
            try out.append(arena, @intCast(entry.ref_id));
        }
    }
    return out;
}

fn unlockedForType(
    arena: std.mem.Allocator,
    quest_comp: *const PlayerQuestComponent,
    role_id: i32,
    item_type: pb.FavorItemType,
) !std.ArrayList(i32) {
    var out: std.ArrayList(i32) = .empty;
    const key = try unlockKey(arena, role_id, item_type);
    for (quest_comp.info.vars) |entry| {
        if (entry.scope != unlock_scope) continue;
        if (!std.mem.eql(u8, entry.key, key)) continue;
        if (entry.int_value == 0) continue;
        try out.append(arena, @intCast(entry.ref_id));
    }
    return out;
}

pub fn buildOnePersisted(
    arena: std.mem.Allocator,
    assets: *const Assets,
    role_id: i32,
    info: *const RoleInfo,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
) !pb.RoleFavor {
    const buckets: UnlockBuckets = .{
        .word = (try unlockedForType(arena, quest_comp, role_id, .Word)).items,
        .story = (try unlockedForType(arena, quest_comp, role_id, .Story)).items,
        .goods = (try unlockedForType(arena, quest_comp, role_id, .Goods)).items,
    };
    return buildOneWithUnlocked(arena, assets, role_id, info, quest_comp, side_quest_comp, buckets);
}

pub fn buildOne(
    arena: std.mem.Allocator,
    assets: *const Assets,
    role_id: i32,
    info: *const RoleInfo,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
) !pb.RoleFavor {
    return buildOneWithUnlocked(arena, assets, role_id, info, quest_comp, side_quest_comp, .{});
}

pub const UnlockBuckets = struct {
    word: []const i32 = &.{},
    story: []const i32 = &.{},
    goods: []const i32 = &.{},
};

pub fn buildOneWithUnlocked(
    arena: std.mem.Allocator,
    assets: *const Assets,
    role_id: i32,
    info: *const RoleInfo,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
    unlocked: UnlockBuckets,
) !pb.RoleFavor {
    var out: pb.RoleFavor = .{
        .RoleId = role_id,
        .Level = info.favor,
        .Exp = levelUpExp(assets, info.favor),
    };

    for (assets.tables.favor_word.items) |word| {
        if (word.RoleId != role_id) continue;
        try out.WordIds.append(arena, .{
            .Id = word.Id,
            .Status = wordStatus(assets, role_id, info, word.Id, word.CondGroupId, quest_comp, side_quest_comp, unlocked.word),
        });
    }

    for (assets.tables.favor_story.items) |story| {
        if (story.RoleId != role_id) continue;
        try out.StoryIds.append(arena, .{
            .Id = story.Id,
            .Status = wordStatus(assets, role_id, info, story.Id, story.CondGroupId, quest_comp, side_quest_comp, unlocked.story),
        });
    }

    for (assets.tables.favor_goods.items) |goods| {
        if (goods.RoleId != role_id) continue;
        try out.GoodsIds.append(arena, .{
            .Id = goods.Id,
            .Status = goodsStatus(assets, role_id, info, goods.Id, goods.CondGroupId, quest_comp, side_quest_comp, unlocked.goods),
        });
    }

    return out;
}

// The favour items the player already unlocked are stored in the quest save as
//   scope 4, key "favor_unlock:<role>:<item_type>", ref_id <item id>, int_value 1
// so a reconnect keeps the "已解锁" state the client only ever learns by push.
// The item type must be part of the key: FavorWord / FavorStory / FavorGoods
// reuse the same item ids for different rows (59 of the shipped roles carry a
// Story row whose Goods row shares the id but should stay quest-locked), so a
// key without the type would mark an unlocked Story item as an owned Goods one.
pub const unlock_scope: u8 = 4;

pub fn unlockKey(arena: std.mem.Allocator, role_id: i32, item_type: pb.FavorItemType) ![]const u8 {
    return std.fmt.allocPrint(arena, "favor_unlock:{d}:{d}", .{ role_id, @intFromEnum(item_type) });
}

pub fn isUnlocked(
    quest_comp: *const PlayerQuestComponent,
    arena: std.mem.Allocator,
    role_id: i32,
    item_type: pb.FavorItemType,
    item_id: i32,
) bool {
    const key = unlockKey(arena, role_id, item_type) catch return false;
    const entry = quest_comp.info.findVar(unlock_scope, key, item_id) orelse return false;
    return entry.int_value != 0;
}

fn inUnlocked(unlocked: []const i32, id: i32) bool {
    for (unlocked) |entry| {
        if (entry == id) return true;
    }
    return false;
}

// FavorWord and FavorStory rows without a condition group are the baseline
// entries every owner of the character already has.

// The top of the current level's bar.  A level the table does not carry (past
// the shipped ceiling) keeps the last row's value, which is also how the 3.8
// UI branch handles it.
fn levelUpExp(assets: *const Assets, level: i32) i32 {
    var row: ?Assets.DataTables.FavorLevel = null;
    for (assets.tables.favor_level.items) |entry| {
        if (entry.Level == level) return entry.LevelUpExp;
        if (row == null or entry.Level > row.?.Level) row = entry;
    }
    return if (row) |top| top.LevelUpExp else 0;
}

// Word/Story: rows without a condition group are the baseline every owner of
// the character already has.  Goods rows without a group are the favour-quest
// hand-ins, which only the quest itself hands over.
fn wordStatus(
    assets: *const Assets,
    role_id: i32,
    info: *const RoleInfo,
    item_id: i32,
    cond_group_id: i32,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
    unlocked: []const i32,
) pb.FavorItemStatus {
    if (inUnlocked(unlocked, item_id)) return .ItemUnLocked;
    if (cond_group_id == 0) return .ItemUnLocked;
    return groupStatus(assets, role_id, info, cond_group_id, quest_comp, side_quest_comp);
}

fn goodsStatus(
    assets: *const Assets,
    role_id: i32,
    info: *const RoleInfo,
    item_id: i32,
    cond_group_id: i32,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
    unlocked: []const i32,
) pb.FavorItemStatus {
    if (inUnlocked(unlocked, item_id)) return .ItemUnLocked;
    if (cond_group_id == 0) return .ItemLocked;
    return groupStatus(assets, role_id, info, cond_group_id, quest_comp, side_quest_comp);
}

fn groupStatus(
    assets: *const Assets,
    role_id: i32,
    info: *const RoleInfo,
    cond_group_id: i32,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
) pb.FavorItemStatus {
    const group = assets.tables.condition_group.getDataById(cond_group_id) orelse return .ItemLocked;
    if (group.GroupId.len == 0) return .ItemUnLocked;

    var met: usize = 0;
    for (group.GroupId) |condition_id| {
        if (conditionMet(assets, role_id, info, condition_id, quest_comp, side_quest_comp)) met += 1;
    }

    const all_met: bool = switch (group.Relation) {
        0 => met == group.GroupId.len,
        1 => met > 0,
        else => return .ItemLocked,
    };
    return if (all_met) .ItemCanUnLock else .ItemLocked;
}

fn conditionMet(
    assets: *const Assets,
    role_id: i32,
    info: *const RoleInfo,
    condition_id: i32,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
) bool {
    const condition = assets.tables.condition.getDataById(condition_id) orelse return false;
    const params = condition.LimitParams;

    if (std.mem.eql(u8, condition.Type, "RoleFavorLevel")) {
        const need_role = paramInt(params, "RoleId");
        if (need_role) |id| if (id != role_id) return false;
        const need = paramInt(params, "Level") orelse return false;
        return info.favor >= need;
    }

    if (std.mem.eql(u8, condition.Type, "RoleBreach")) {
        const need_role = paramInt(params, "RoleId");
        if (need_role) |id| if (id != role_id) return false;
        const need = paramInt(params, "Breach") orelse return false;
        return info.breakthrough >= need;
    }

    if (std.mem.eql(u8, condition.Type, "NewQuestState")) {
        const quest_id = paramInt(params, "NewQuestId") orelse return false;
        const need_state = paramInt(params, "State") orelse return false;
        return @max(
            condition_eval.questState(quest_comp, quest_id),
            condition_eval.questState(&side_quest_comp.quest, quest_id),
        ) >= need_state;
    }

    return false;
}

fn paramInt(params: std.json.Value, key: []const u8) ?i32 {
    if (params != .object) return null;
    const value = params.object.get(key) orelse return null;
    return switch (value) {
        .integer => |n| std.math.cast(i32, n),
        .float => |n| blk: {
            if (n != @trunc(n)) break :blk null;
            break :blk std.math.cast(i32, @as(i64, @intFromFloat(n)));
        },
        .string => |s| std.fmt.parseInt(i32, s, 10) catch null,
        else => null,
    };
}
