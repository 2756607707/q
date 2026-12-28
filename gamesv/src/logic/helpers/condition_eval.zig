const std = @import("std");
const Assets = @import("../../data/Assets.zig");
const PlayerBasicComponent = @import("../component/player/PlayerBasicComponent.zig");
const PlayerInventoryComponent = @import("../component/player/PlayerInventoryComponent.zig");
const PlayerQuestComponent = @import("../component/player/PlayerQuestComponent.zig");
const PlayerSideQuestComponent = @import("../component/player/PlayerSideQuestComponent.zig");
const PlayerEchoComponent = @import("../component/player/PlayerEchoComponent.zig");
const PlayerShopComponent = @import("../component/player/PlayerShopComponent.zig");
const PlayerDungeonComponent = @import("../component/player/PlayerDungeonComponent.zig");
const SlashAndTowerInfo = @import("../../fs/SlashAndTowerInfo.zig");
const TowerState = @import("../../fs/TowerState.zig");
const BuildingInfo = @import("../../fs/BuildingInfo.zig");

pub const Ctx = struct {
    assets: *const Assets,
    basic_comp: *const PlayerBasicComponent,
    inventory_comp: ?*const PlayerInventoryComponent = null,
    quest_comp: ?*const PlayerQuestComponent = null,
    side_quest_comp: ?*const PlayerSideQuestComponent = null,
    echo_comp: ?*const PlayerEchoComponent = null,
    shop_comp: ?*const PlayerShopComponent = null,
    slash_tower_info: ?*const SlashAndTowerInfo = null,
    tower_info: ?*const TowerState = null,
    dungeon_comp: ?*const PlayerDungeonComponent = null,
    // MoonChasing buildings, for CheckMoonBuilding / CheckMoonBuildingUp.
    // Callers that hold the loaded save fill it; when absent those two types
    // fail closed (a locked building, not an unlocked one).
    building_info: ?*const BuildingInfo = null,
};

pub fn hasConditionTables(ctx: Ctx) bool {
    return ctx.assets.tables.condition_group.items.len != 0 and
        ctx.assets.tables.condition.items.len != 0;
}

pub fn evaluateGroup(ctx: Ctx, group_id: i32) bool {
    return evaluateGroupDepth(ctx, group_id, 0);
}

fn evaluateGroupDepth(ctx: Ctx, group_id: i32, depth: u8) bool {
    if (group_id == 0) return true;
    // Missing condition data must not hard-lock every feature or world level.
    if (!hasConditionTables(ctx)) return true;
    if (depth > 8) return false;

    const group = ctx.assets.tables.condition_group.getDataById(group_id) orelse return false;
    if (group.GroupId.len == 0) return true;

    var satisfied_count: usize = 0;
    for (group.GroupId) |condition_id| {
        if (evaluateCondition(ctx, condition_id, depth)) satisfied_count += 1;
    }

    return switch (group.Relation) {
        0 => satisfied_count == group.GroupId.len,
        1 => satisfied_count > 0,
        else => false,
    };
}

pub fn evaluateCondition(ctx: Ctx, condition_id: i32, depth: u8) bool {
    if (depth > 8) return false;
    if (!hasConditionTables(ctx)) return true;
    const condition = ctx.assets.tables.condition.getDataById(condition_id) orelse return false;
    const params = condition.LimitParams;
    const attrs = ctx.basic_comp.info.attributes;

    if (std.mem.eql(u8, condition.Type, "CheckLevel")) {
        const need = paramInt(params, "Level") orelse return false;
        if (need <= 0) return false;
        return attrs.level >= need;
    }

    if (std.mem.eql(u8, condition.Type, "CheckOriginWorldLevel")) {
        const need = paramInt(params, "Level") orelse return false;
        if (need <= 0) return false;
        return attrs.origin_world_level >= need;
    }

    if (std.mem.eql(u8, condition.Type, "CheckCurWorldLevel")) {
        const need = paramInt(params, "Level") orelse return false;
        if (need <= 0) return false;
        return attrs.cur_world_level >= need;
    }

    if (std.mem.eql(u8, condition.Type, "CheckFuncOpen")) {
        const function_id = paramInt(params, "Id") orelse return false;
        return isFunctionOpen(ctx, function_id, depth + 1);
    }

    if (std.mem.eql(u8, condition.Type, "ItemCheck") or
        std.mem.eql(u8, condition.Type, "GetItem"))
    {
        const item_id = paramInt(params, "ItemID") orelse
            paramInt(params, "ItemId") orelse return false;
        const need_count = @max(condition.NeedNum, 1);
        return itemCount(ctx, item_id) >= need_count;
    }

    if (std.mem.eql(u8, condition.Type, "PassSlashAndTowerScore")) {
        const stage_id = paramInt(params, "Id") orelse return false;
        const info = ctx.slash_tower_info orelse return false;
        const record = info.findRecordConst(stage_id) orelse return false;
        const first = @max(record.first_score, 0);
        const second = @max(record.second_score, 0);
        const total = std.math.add(i32, first, second) catch std.math.maxInt(i32);
        return total >= @max(condition.NeedNum, 1);
    }

    if (std.mem.eql(u8, condition.Type, "PassTowerStarCount")) {
        const season_id = paramInt(params, "Id") orelse return false;
        const difficulty = paramInt(params, "Difficulty") orelse return false;
        const state = ctx.tower_info orelse return false;
        var stars = state.seasonStarTotal(season_id, difficulty);
        if (stars == 0 and state.season > 0 and state.season != season_id) {
            stars = state.seasonStarTotal(state.season, difficulty);
        }
        return stars >= @max(condition.NeedNum, 1);
    }

    if (std.mem.eql(u8, condition.Type, "TowerUnlockDifficulty")) {
        const difficulty = paramInt(params, "Difficulty") orelse return false;
        const state = ctx.tower_info orelse return false;
        return state.max_unlock_difficulty >= difficulty;
    }

    if (std.mem.eql(u8, condition.Type, "TowerLimitedPass") or
        std.mem.eql(u8, condition.Type, "TowerNoHarmPass"))
    {
        const difficulty = paramInt(params, "Difficulty") orelse return false;
        const area = paramInt(params, "AreaId") orelse paramInt(params, "AreaNum") orelse return false;
        const floor_num = paramInt(params, "Floor") orelse return false;
        const state = ctx.tower_info orelse return false;
        const is_limited = std.mem.eql(u8, condition.Type, "TowerLimitedPass");
        const second = if (is_limited) paramInt(params, "Second") orelse return false else 0;
        var matched: usize = 0;
        for (ctx.assets.tables.tower_config.items) |config| {
            if (config.Difficulty != difficulty) continue;
            if (config.AreaNum != area or config.Floor != floor_num) continue;
            if (difficulty == 3 and state.season > 0 and config.Season != state.season) continue;
            if (difficulty != 3 and config.Season != 0 and config.Season != state.season) continue;
            const record = TowerState.findFloorConst(state, difficulty, state.season, config.Id) orelse continue;
            if (record.star <= 0) continue;
            if (is_limited) {
                if (record.clear_time > 0 and record.clear_time <= second) matched += 1;
            } else if (record.no_harm) {
                matched += 1;
            }
        }
        return matched >= @max(condition.NeedNum, 1);
    }

    if (std.mem.eql(u8, condition.Type, "TowerPerfectPass")) {
        const state = ctx.tower_info orelse return false;
        var full_star_floors: i32 = 0;
        for (state.groups) |group| {
            if (state.season > 0 and group.season != state.season) continue;
            for (group.floors) |floor| {
                if (floor.star >= 3) full_star_floors += 1;
            }
        }
        return full_star_floors >= @max(condition.NeedNum, 1);
    }

    if (std.mem.eql(u8, condition.Type, "CalabashLevel")) {
        const need = paramInt(params, "Level") orelse return false;
        if (need <= 0) return false;
        return calabashLevel(ctx) >= need;
    }

    if (std.mem.eql(u8, condition.Type, "NewQuestState")) {
        const quest_id = paramInt(params, "NewQuestId") orelse return false;
        const need_state = paramInt(params, "State") orelse return false;
        return bestQuestState(ctx, quest_id) >= need_state;
    }

    // The MoonChasing gate used by three tables: EntrustRole (20217),
    // TrackMoonEntrust (28535) and Building (26292). Every non-zero
    // UnlockCondition in those tables resolves to this type, and every shipped
    // row carries State = 3, i.e. the task must be FINISHED.
    //
    // The client evaluates it as `RecallQuestModel.TryGetRecallQuestIdByQuestId(
    // QuestId)` first; that returns the input unchanged when the player is NOT
    // inside a recall instance, and the shipped RecallQuestId values
    // (32750005/6/27 ...) are ordinary main-line task ids, so the mapping is
    // the identity in the normal flow.
    if (std.mem.eql(u8, condition.Type, "RecallQuestState")) {
        const quest_id = paramInt(params, "RecallQuestId") orelse
            paramInt(params, "QuestId") orelse return false;
        const need_state = paramInt(params, "State") orelse return false;
        // The clients pick `Eq` when the row omits Compare, and state is a 0/2/3
        // ladder with no levels in between, so `>=` and `==` agree on 3 while
        // `>=` also honours a row that asks for 2 (in progress).
        return bestQuestState(ctx, quest_id) >= need_state;
    }

    if (std.mem.eql(u8, condition.Type, "NewQuestStepState") or
        std.mem.eql(u8, condition.Type, "QuestNodeStatus"))
    {
        const quest_id = paramInt(params, "NewQuestId") orelse return false;
        const node_id = paramInt(params, "QuestNodeId") orelse return false;
        const need_state = paramInt(params, "State") orelse return false;
        return bestStepState(ctx, quest_id, node_id) >= need_state;
    }

    // MoonChasing building conditions. The client's own evaluator is
    //   LevelConditionCheckSystemState.CheckNew: case TrackMoonBuilding:
    //     data = MoonChasingBuildingModel.GetBuildingDataById(t.BuildingId);
    //     return t.IsBuilt === data.IsBuild
    // and `BuildingData.IsBuild` is `0 < this.Level`, so "built" means level>0.
    //
    //   CheckMoonBuilding{Id?, Count}
    //     with Id    -> that building must be built
    //     without Id -> at least `Count` buildings must be built
    //   CheckMoonBuildingUp{Level} (NeedNum)
    //     with Id    -> that building must be at or above `Level`
    //     without Id -> at least `NeedNum` buildings at or above `Level`
    if (std.mem.eql(u8, condition.Type, "CheckMoonBuilding") or
        std.mem.eql(u8, condition.Type, "CheckMoonBuildingUp"))
    {
        const info = ctx.building_info orelse return false;
        const is_up = std.mem.eql(u8, condition.Type, "CheckMoonBuildingUp");
        const need_level = if (is_up) paramInt(params, "Level") orelse return false else 1;
        const need_count = @max(condition.NeedNum, 1);
        if (paramInt(params, "Id")) |id| {
            return info.levelOf(id) >= need_level;
        }
        var matched: i32 = 0;
        for (ctx.assets.tables.building.items) |row| {
            if (info.levelOf(row.Id) >= need_level) matched += 1;
        }
        return matched >= need_count;
    }

    if (std.mem.eql(u8, condition.Type, "CheckShop")) {
        const shop_id = paramInt(params, "ShopId") orelse return false;
        const goods_id = paramInt(params, "ShopItemId") orelse
            paramInt(params, "GoodsId") orelse return false;
        const need_count = @max(condition.NeedNum, 1);
        const shop_comp = ctx.shop_comp orelse return false;
        return shop_comp.info.count(shop_id, goods_id) >= need_count;
    }

    if (std.mem.eql(u8, condition.Type, "CheckInstPlayNodeState")) {
        const instance_id = paramInt(params, "InstanceId") orelse return false;
        const node_id = paramInt(params, "NodeId") orelse return false;
        const need_state = paramInt(params, "State") orelse return false;
        const dungeon_comp = ctx.dungeon_comp orelse return false;
        // Only 6 of the 55 rows are server-evaluated; the rest are IsClient.
        // State 3 dominates the data, so compare >= rather than == to keep
        // both 1 and 2 style rows meaningful.
        return dungeon_comp.info.getNodeState(instance_id, node_id) >= need_state;
    }

    // Activity/minigame/event conditions (PhantomBattle, Fishing, Pinball,
    // HonamiStory, RecallQuest, ...) have no server-side progress source in
    // 3.8 yet. Fail closed so clients never see unearned unlocks.
    return false;
}

pub fn isFunctionOpen(ctx: Ctx, function_id: i32, depth: u8) bool {
    if (depth > 8) return false;
    if (!hasConditionTables(ctx)) return true;
    const config = ctx.assets.tables.function_condition.getDataById(function_id) orelse return false;
    if (!config.IsOn) return false;
    if (config.OpenConditionId == 0) return true;
    return evaluateGroupDepth(ctx, config.OpenConditionId, depth + 1);
}

fn itemCount(ctx: Ctx, item_id: i32) i32 {
    const attrs = ctx.basic_comp.info.attributes;
    return switch (item_id) {
        1 => attrs.exp,
        2 => attrs.coin,
        3 => attrs.cash_coin,
        4 => attrs.rare_coin,
        else => if (ctx.inventory_comp) |inv| inv.info.normalItemCount(item_id) else 0,
    };
}

fn calabashLevel(ctx: Ctx) i32 {
    if (ctx.echo_comp) |echo_comp| return echo_comp.calabash_info.level;
    return 0;
}

fn bestQuestState(ctx: Ctx, quest_id: i32) i32 {
    var result: i32 = 0;
    if (ctx.quest_comp) |comp| result = @max(result, questState(comp, quest_id));
    if (ctx.side_quest_comp) |side| result = @max(result, questState(&side.quest, quest_id));
    return result;
}

fn bestStepState(ctx: Ctx, quest_id: i32, node_id: i32) i32 {
    var result: i32 = 0;
    if (ctx.quest_comp) |comp| result = @max(result, stepState(ctx.assets, comp, quest_id, node_id));
    if (ctx.side_quest_comp) |side| result = @max(result, stepState(ctx.assets, &side.quest, quest_id, node_id));
    return result;
}

/// Same 0/2/3 ladder the client's RecallQuestState evaluator reads:
/// 0 = not started, 2 = in progress (`current`), 3 = finished.
pub fn questState(comp: *const PlayerQuestComponent, quest_id: i32) i32 {
    if (comp.info.hasFinished(quest_id)) return 3;
    if (comp.info.current == quest_id) return 2;
    return 0;
}

fn stepState(assets: *const Assets, comp: *const PlayerQuestComponent, quest_id: i32, node_id: i32) i32 {
    if (comp.info.hasFinished(quest_id)) return 3;
    if (comp.info.current != quest_id) return 0;

    const quest = assets.story.get(quest_id) orelse return 2;
    var node_index: ?usize = null;
    for (quest.steps, 0..) |step, index| {
        if (step.node == node_id) {
            node_index = index;
            break;
        }
    }

    const index = node_index orelse return 2;
    const current_step: usize = if (comp.info.step < 0) 0 else @intCast(comp.info.step);
    if (current_step > index) return 3;
    if (current_step == index) return 2;
    return 0;
}

fn paramInt(params: std.json.Value, key: []const u8) ?i32 {
    if (params != .object) return null;
    const value = params.object.get(key) orelse return null;
    return switch (value) {
        .string => |text| std.fmt.parseInt(i32, text, 10) catch null,
        .integer => |number| std.math.cast(i32, number),
        .float => |number| @intFromFloat(number),
        .number_string => |text| std.fmt.parseInt(i32, text, 10) catch null,
        else => null,
    };
}
