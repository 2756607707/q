const std = @import("std");
const Assets = @import("../../data/Assets.zig");
const PlayerBasicComponent = @import("../component/player/PlayerBasicComponent.zig");
const PlayerInventoryComponent = @import("../component/player/PlayerInventoryComponent.zig");
const PlayerQuestComponent = @import("../component/player/PlayerQuestComponent.zig");
const PlayerSideQuestComponent = @import("../component/player/PlayerSideQuestComponent.zig");
const PlayerEchoComponent = @import("../component/player/PlayerEchoComponent.zig");
const PlayerShopComponent = @import("../component/player/PlayerShopComponent.zig");
const PlayerDungeonComponent = @import("../component/player/PlayerDungeonComponent.zig");
const PlayerWorldComponent = @import("../component/player/PlayerWorldComponent.zig");
const PlayerRoleComponent = @import("../component/player/PlayerRoleComponent.zig");
const PlayerGuideComponent = @import("../component/player/PlayerGuideComponent.zig");
const SlashAndTowerInfo = @import("../../fs/SlashAndTowerInfo.zig");
const TowerState = @import("../../fs/TowerState.zig");
const BuildingInfo = @import("../../fs/BuildingInfo.zig");
const AdventureInfo = @import("../../fs/AdventureInfo.zig");
const MechaSyncInfo = @import("../../fs/MechaSyncInfo.zig");
const DungeonInfo = @import("../../fs/DungeonInfo.zig");
const simple_activity2 = @import("simple_activity2.zig");

// Map CheckPeopleLikeCount's Level onto TrackMoonEntrust.Star (Stufe 1..5 =
// E/C/A/S/SS). From the localized hints: Level 2->E(1), 4->C(2), 6->A(3),
// 7->S(4), 8->SS(5). Anything else falls back to 1 (lowest grade).
fn peopleLikeGrade(level: i32) i32 {
    return switch (level) {
        2 => 1,
        4 => 2,
        6 => 3,
        7 => 4,
        8 => 5,
        else => 1,
    };
}

/// MoonChasing tables address a team as `Type-Id` (e.g. "1-2" = EntrustRole
/// row 2, the female stand-in). Both columns live on the EntrustRole row, so
/// the pair resolves by matching Type first, then Id.
pub fn moonRoleByPair(assets: *const Assets, raw: []const u8) ?Assets.DataTables.EntrustRole {
    const dash = std.mem.indexOfScalar(u8, raw, '-') orelse return null;
    const want_type = std.fmt.parseInt(i32, raw[0..dash], 10) catch return null;
    const want_id = std.fmt.parseInt(i32, raw[dash + 1 ..], 10) catch return null;
    for (assets.tables.entrust_role.items) |row| {
        if (row.Id == want_id and row.Type == want_type) return row;
    }
    for (assets.tables.entrust_role.items) |row| {
        if (row.Id == want_id) return row;
    }
    return null;
}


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
    // MoonChasing team training store, for CheckMoonRoleLikeLevel /
    // CheckMoonRoleAttribute (the F6n level / three property values the
    // training RPC writes). Absent -> those rows fail closed.
    moon_team_info: ?*const @import("../../fs/MoonTeamInfo.zig") = null,
    // Completed TrackMoon entrusts (the delegation_done ledger), for
    // CheckMoonEntrust. A null slice means "no entrust finished".
    entrust_done: ?[]const i32 = null,
    world_comp: ?*const PlayerWorldComponent = null,
    guide_comp: ?*const PlayerGuideComponent = null,
    adventure_info: ?*const AdventureInfo = null,
    mecha_sync_info: ?*const MechaSyncInfo = null,
    // Favour conditions.  The world tables mostly do not use these, but
    // RoleFavorLevel / RoleBreach are shared condition types, so a call site
    // that fills nothing would silently fail them closed.
    role_comp: ?*const PlayerRoleComponent = null,
    // The activity progress ledger (activity_progress_info). Several world gate
    // types read it directly: PassLordGymDifficulty (group 4810/4811),
    // NewTowerTotalScore / 团本类分数, FloroRanchCounter, DailyQuestGroupCompleteTimes
    // and BossRushScore all key off activity_id + group + key entries here.
    activity_info: ?*const @import("../../fs/ActivityProgressInfo.zig") = null,
    // Area percent / exploration progress (ExploreProgressCompleted and the
    // Check( Mul)ExploreProgress gates read map_comp.info.areaPercent plus the
    // world-explore share).
    map_comp: ?*const @import("../component/player/PlayerMapComponent.zig") = null,
    // Per-role skill ids -> level (RoleInfo.skills), for SkillLevelAdd.
    // The role component holds the live copy; absent means fail-closed.
    // mecha_info: the Calabash module ladder, for MechaLevel.
    mecha_info: ?*const @import("../../fs/MechaInfo.zig") = null,
    // Daily counters (LivenessInfo) for CheckDailyCounter. Callers that own the
    // liveness component fill it; others leave it null and those rows fail closed.
    liveness_info: ?*const @import("../../fs/LivenessInfo.zig") = null,
    now_ms: i64 = 0,
    // Card/feature UNLOCK gates (Activity PreConditionGroup, and any preview
    // unlock that is not a reward claim) set this true: a quest the server does
    // not drive (no StoryPlan entry) can never reach `finished`, so gating on it
    // would hard-lock the card forever. Reward/claim gates leave it false so a
    // stray non-StoryPlan reference cannot leak a payout. Mirrors the
    // PreQuest/PreChildQuest mouth in quest_conditions.zig.
    unlock_gate_lenient: bool = false,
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

// QuestType in the condition is either a single int or an "N-M" range, while
// the quest table's own column is an int.
// QuestType in the condition is an "N-M" range string (or a bare int as text);
// the quest table's own column is an int.
fn questTypeMatches(txt: []const u8, want: i32) bool {
    if (std.mem.indexOfScalar(u8, txt, '-')) |dash| {
        const lo = std.fmt.parseInt(i32, txt[0..dash], 10) catch return false;
        const hi = std.fmt.parseInt(i32, txt[dash + 1 ..], 10) catch return false;
        return want >= lo and want <= hi;
    }
    const one = std.fmt.parseInt(i32, txt, 10) catch return false;
    return one == want;
}

// The Abyss layer-gate family 129005xx: every member is a single
// NewQuestStepState on the 221800001 tutorial tree (nodes 20/135/141...), and
// that tree is NOT in the server's StoryPlan. No step can ever advance, so
// evaluating the compare as false turns those gates into permanent locks -
// which is exactly what happened the moment the entry path began checking
// AbyssInst.ConditionId (all of layers 1-15 became unenterable).
// These groups guard an entitlement only (may this layer open?), never a
// reward, so treating an undrivable one as open costs no payout.
// Deliberately narrow: scoped to the 129005xx family and to the group being a
// single quest-step condition, so reward-bearing gates everywhere else
// (MoonChasing's RecallQuestState reward groups among them) keep failing closed.
pub fn questEntitlementUndrivable(ctx: Ctx, group_id: i32) bool {
    if (group_id < 12900501 or group_id > 12900599) return false;
    const group = ctx.assets.tables.condition_group.getDataById(group_id) orelse return false;
    if (group.GroupId.len != 1) return false;
    const condition = ctx.assets.tables.condition.getDataById(group.GroupId[0]) orelse return false;
    if (!std.mem.eql(u8, condition.Type, "NewQuestStepState") and
        !std.mem.eql(u8, condition.Type, "QuestNodeStatus")) return false;
    const quest_id = paramInt(condition.LimitParams, "NewQuestId") orelse return false;
    return quest_id > 0 and ctx.assets.story.get(quest_id) == null;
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

    // Pinball (ActivityType 94) reward gates. Both ledgers already exist in
    // activity_heavy_h3 and are written by the pinball handlers, but no
    // evaluator read them, so these gates were dead:
    //   PinballCowScore {SubInsId}: best CowLevel score of that level, group
    //     5324 keyed by level id, compared to NeedNum.
    //   PinballRoleLevel {Level, NeedNum}: at least NeedNum owned pinball roles
    //     are at level >= Level. A role's live level is InitLevelId (its
    //     authored start) plus the upgrades accumulated in group 5322 keyed by
    //     PinballRoleConfig.Id (the client adds AddLv straight onto the level).
    if (std.mem.eql(u8, condition.Type, "PinballCowScore")) {
        const info = ctx.activity_info orelse return false;
        const level_id = paramInt(params, "SubInsId") orelse return false;
        if (level_id <= 0) return false;
        const h2 = @import("activity_heavy_h2.zig");
        const activity_id = h2.resolveActivityId(ctx.assets, 0, .PinballActivity);
        if (activity_id == 0) return false;
        const best = @import("activity_heavy_h3.zig").pinballCowScore(info.*, activity_id, level_id);
        return best >= @max(condition.NeedNum, 1);
    }
    if (std.mem.eql(u8, condition.Type, "PinballRoleLevel")) {
        const info = ctx.activity_info orelse return false;
        const need_level = paramInt(params, "Level") orelse return false;
        if (need_level <= 0) return false;
        const h2 = @import("activity_heavy_h2.zig");
        const activity_id = h2.resolveActivityId(ctx.assets, 0, .PinballActivity);
        if (activity_id == 0) return false;
        var matched: i32 = 0;
        for (ctx.assets.tables.pinball_role_config.items) |row| {
            if (row.ActivityId != activity_id and row.ActivityId != 0) continue;
            const level = @import("activity_heavy_h3.zig").pinballRoleLevel(info.*, activity_id, row);
            if (level >= need_level) matched += 1;
        }
        return matched >= @max(condition.NeedNum, 1);
    }

    // EdgeRunnerLordGymSuccess {Id, [RoleId]} / EdgeRunnerLordGymComplete {Id, Num}:
    // that Cyberpunk-collab Lord Gym trial was cleared. The clear ledger already
    // exists (activity_mid_m4 group 2432 keyed by EdgeRunnerLordGym.Id, written
    // on entry completion and surfaced as EdgeRunnerLordGymPassRecords), but no
    // evaluator read it, so 7 of EdgeRunner's 19 reward rows could never open.
    // The RoleId variant asks "was it cleared with THAT up-role" — the ledger
    // attributes clears per gym, not per role, so the RoleId form keeps the
    // stricter "gym cleared" reading rather than inventing a mapping.
    if (std.mem.eql(u8, condition.Type, "EdgeRunnerLordGymSuccess") or
        std.mem.eql(u8, condition.Type, "EdgeRunnerLordGymComplete"))
    {
        const info = ctx.activity_info orelse return false;
        const gym_id = paramInt(params, "Id") orelse return false;
        if (gym_id <= 0) return false;
        const m4 = @import("activity_mid_m4_logic.zig");
        const activity_id = m4.edgeRunnerActivityId(ctx.assets);
        if (activity_id == 0) return false;
        return m4.edgeRunnerGymPassTime(info.*, activity_id, gym_id) > 0;
    }

    // RoleLevel {RoleId, Level}: that owned role's own level. Server-observable
    // from the role save (fs/RoleInfo.level), and gates EdgeRunner's Cyberpunk
    // collab rewards 16/17 (roles 1511/1308 at 60 and 80). Without it those two
    // rows could never unlock.
    if (std.mem.eql(u8, condition.Type, "RoleLevel")) {
        const role_comp = ctx.role_comp orelse return false;
        const role_id = paramInt(params, "RoleId") orelse return false;
        const need = paramInt(params, "Level") orelse 0;
        if (role_id <= 0 or need <= 0) return false;
        const roll = role_comp.role_map.get(role_id) orelse return false;
        return roll.level >= need;
    }

    if (std.mem.eql(u8, condition.Type, "RoleFavorLevel") or
        std.mem.eql(u8, condition.Type, "RoleBreach"))
    {
        const role_comp = ctx.role_comp orelse return false;
        const role_id = paramInt(params, "RoleId") orelse return false;
        const roll = role_comp.role_map.get(role_id) orelse return false;
        // RoleFavorLevel asks for the saved favour level; RoleBreach asks for
        // the breakthrough step (the same ladder RoleBreach rows index).
        if (std.mem.eql(u8, condition.Type, "RoleFavorLevel")) {
            const need = paramInt(params, "Level") orelse return false;
            return roll.favor >= need;
        }
        const need = paramInt(params, "Breach") orelse return false;
        return roll.breakthrough >= need;
    }

    if (std.mem.eql(u8, condition.Type, "CalabashLevel")) {
        const need = paramInt(params, "Level") orelse return false;
        if (need <= 0) return false;
        return calabashLevel(ctx) >= need;
    }

    if (std.mem.eql(u8, condition.Type, "NewQuestState")) {
        const quest_id = paramInt(params, "NewQuestId") orelse return false;
        const need_state = paramInt(params, "State") orelse return false;
        if (ctx.unlock_gate_lenient and ctx.assets.story.get(quest_id) == null) return true;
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
        // Deliberately NOT fail-open on a missing tree: MoonChasing reward
        // groups gate on RecallQuestState, and a reward must never open just
        // because its quest data is absent.
        if (ctx.unlock_gate_lenient and ctx.assets.story.get(quest_id) == null) return true;
        return bestQuestState(ctx, quest_id) >= need_state;
    }

    if (std.mem.eql(u8, condition.Type, "NewQuestStepState") or
        std.mem.eql(u8, condition.Type, "QuestNodeStatus"))
    {
        const quest_id = paramInt(params, "NewQuestId") orelse return false;
        const node_id = paramInt(params, "QuestNodeId") orelse return false;
        const need_state = paramInt(params, "State") orelse return false;
        if (ctx.unlock_gate_lenient and ctx.assets.story.get(quest_id) == null) return true;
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

    //   CheckPeopleLikeCount{Level, Count}
    //     From the official localization (lang_multi_text.db MultiText):
    //     "Beliebige <Count> Wuensche erreichen Stufe <E|C|A|S|SS> oder hoeher"
    //     i.e. "Count finished entrusts reached grade <X> or higher". It has
    //     NOTHING to do with the popularity item (17); reading it as an item-17
    //     amount was wrong. Level is the grade ordinal (2->E, 4->C, 6->A,
    //     7->S, 8->SS, matching Stufe 1..5 = TrackMoonEntrust.Star 1..5), and
    //     Count is how many finished entrusts must be at or above that grade.
    //     The ledger (ctx.entrust_done) holds finished TrackMoonEntrust ids.
    if (std.mem.eql(u8, condition.Type, "CheckPeopleLikeCount")) {
        const done = ctx.entrust_done orelse return false;
        const need_count = @max(paramInt(params, "Count") orelse @max(condition.NeedNum, 1), 1);
        const grade = peopleLikeGrade(paramInt(params, "Level") orelse 0);
        var reached: i32 = 0;
        for (done) |entrust_id| {
            for (ctx.assets.tables.track_moon_entrust.items) |row| {
                if (row.Id != entrust_id) continue;
                if (row.Star >= grade) reached += 1;
                break;
            }
        }
        return reached >= need_count;
    }

    //   CheckMoonEntrust{Level}
    //     On the entrust ladder (TrackMoonEntrust.Star is the official
    //     difficulty step 1/2/3), a finished entrust whose Star >= Level
    //     satisfies it. The ledger holds finished entrust ids only.
    if (std.mem.eql(u8, condition.Type, "CheckMoonEntrust")) {
        const need_level = paramInt(params, "Level") orelse @max(condition.NeedNum, 1);
        const done = ctx.entrust_done orelse return false;
        for (done) |entrust_id| {
            const row = ctx.assets.tables.track_moon_entrust.getDataById(entrust_id) orelse continue;
            if (row.Star >= need_level) return true;
        }
        return false;
    }

    //   CheckMoonRoleLikeLevel{Level?, Count, RoleId}
    //     Localized hints (MultiText): 12100205 "1 Gefaehrte erreicht
    //     Bindungsstufe 2", 12100206 "3 Gefaehrten erreichen Bindungsstufe 4",
    //     12100209 "6 ... Bindungsstufe 10", 12100201 "Lade 1 Gefaehrte ein".
    //     => Level is the per-role level each must reach; Count is HOW MANY
    //     team members must reach it (Level absent = any one member, i.e. the
    //     "invite one companion" row). Count is a number of roles, NOT a level
    //     floor - the earlier @max(Count,Level) misread conflated the two.
    //     RoleId ("1-2") is fixed across all rows and the text says "any N
    //     companions", so it does not restrict to a single role.
    if (std.mem.eql(u8, condition.Type, "CheckMoonRoleLikeLevel")) {
        const team = ctx.moon_team_info orelse return false;
        const need_count = @max(paramInt(params, "Count") orelse @max(condition.NeedNum, 1), 1);
        const need_level = paramInt(params, "Level") orelse 1;
        var reached: i32 = 0;
        for (team.entries) |entry| {
            if (entry.level >= need_level) reached += 1;
        }
        return reached >= need_count;
    }

    //   CheckMoonRoleAttribute{Type 1..3, Count, RoleId}
    //     Localized hints: 12100210 "1 Gefaehrte erreicht 150 Wissen",
    //     12100211 "150 Aktionen", 12100212 "150 Teamarbeit", 12100213 "any
    //     property of 1 Gefaehrte reaches 210". => any one team member whose
    //     attribute Type (0/1/2 = A/B/C) reaches Count. RoleId ("1-2") is
    //     fixed and the text says "one companion", so it is not a single-role
    //     restriction. Type mapped to attr index Type-1.
    if (std.mem.eql(u8, condition.Type, "CheckMoonRoleAttribute")) {
        const team = ctx.moon_team_info orelse return false;
        const which = (paramInt(params, "Type") orelse return false) - 1;
        if (which < 0 or which > 2) return false;
        const need = paramInt(params, "Count") orelse @max(condition.NeedNum, 1);
        for (team.entries) |entry| {
            if (entry.attr[@intCast(which)] >= need) return true;
        }
        return false;
    }

    if (std.mem.eql(u8, condition.Type, "CheckShop")) {
        const shop_id = paramInt(params, "ShopId") orelse return false;
        const goods_id = paramInt(params, "ShopItemId") orelse
            paramInt(params, "GoodsId") orelse return false;
        const need_count = @max(condition.NeedNum, 1);
        const shop_comp = ctx.shop_comp orelse return false;
        return shop_comp.info.count(shop_id, goods_id) >= need_count;
    }

    if (std.mem.eql(u8, condition.Type, "CheckGuideStatus")) {
        const guide_comp = ctx.guide_comp orelse return false;
        const group_id = paramInt(params, "GuideGroupId") orelse return false;
        const target = paramInt(params, "Status") orelse return false;
        if (ctx.assets.tables.guide_group.getDataById(group_id) == null) return false;
        // The client's GuideModel only exposes two statuses to the server:
        // finished groups read 4, groups without a live state machine read 0.
        const status: i32 = if (guide_comp.info.hasFinished(group_id)) 4 else 0;
        const operator = paramString(condition.LimitParamsOpe, "Status") orelse "";
        if (operator.len == 0) return status == target;
        if (std.mem.eql(u8, operator, "!=")) return status != target;
        if (std.mem.eql(u8, operator, ">")) return target < status;
        if (std.mem.eql(u8, operator, ">=")) return target <= status;
        if (std.mem.eql(u8, operator, "<")) return status < target;
        if (std.mem.eql(u8, operator, "<=")) return status <= target;
        return false;
    }

    if (std.mem.eql(u8, condition.Type, "EntityDieByType")) {
        const blueprint = paramString(params, "BpType") orelse return false;
        const info = ctx.adventure_info orelse return false;
        return info.killCount(blueprint) >= @max(condition.NeedNum, 1);
    }

    if (std.mem.eql(u8, condition.Type, "MechaSyncBestScore")) {
        const level_id = paramInt(params, "Id") orelse return false;
        const info = ctx.mecha_sync_info orelse return false;
        return info.bestScore(level_id) >= @max(condition.NeedNum, 1);
    }

    if (std.mem.eql(u8, condition.Type, "MechaSyncTotalScore")) {
        const activity_id = paramInt(params, "ActivityId") orelse 0;
        const info = ctx.mecha_sync_info orelse return false;
        var total: i64 = 0;
        for (ctx.assets.tables.mecha_sync_levels.items) |level| {
            if (activity_id != 0 and level.ActivityId != activity_id) continue;
            total += info.bestScore(level.Id);
        }
        return total >= @max(condition.NeedNum, 1);
    }

    if (std.mem.eql(u8, condition.Type, "NewCheckInstanceState")) {
        const instance_id = paramInt(params, "InstanceId") orelse return false;
        const dungeon_comp = ctx.dungeon_comp orelse return false;
        return DungeonInfo.getCount(dungeon_comp.info.finish_counts, instance_id) >= @max(condition.NeedNum, 1);
    }

    if (std.mem.eql(u8, condition.Type, "CheckInstPlayNodeState")) {
        const instance_id = paramInt(params, "InstanceId") orelse
            paramInt(params, "LevelPlayId") orelse return false;
        const node_id = paramInt(params, "NodeId") orelse return false;
        const need_state = paramInt(params, "State") orelse return false;
        const dungeon_comp = ctx.dungeon_comp orelse return false;
        // Only 6 of the 55 rows are server-evaluated; the rest are IsClient.
        // State 3 dominates the data, so compare >= rather than == to keep
        // both 1 and 2 style rows meaningful.
        return dungeon_comp.info.getNodeState(instance_id, node_id) >= need_state;
    }

    if (std.mem.eql(u8, condition.Type, "LevelPlayComplete")) {
        return levelPlayCompleteSatisfied(ctx, condition.NeedNum, params);
    }

    if (std.mem.eql(u8, condition.Type, "CheckInTodTimeSpan")) {
        return timeOfDaySatisfied(ctx, params);
    }

    if (std.mem.eql(u8, condition.Type, "EntityInteractById")) {
        return entityInteracted(ctx, params);
    }

    // PassInst {InstanceId, RoleId}: 667 authored, 65 with IsClient=false.
    // Same source as NewCheckInstanceState above — the dungeon finish ledger.
    // RoleId != 0 asks for "this role cleared it", which the save does not
    // record per-role; those rows fail closed rather than silently pass.
    if (std.mem.eql(u8, condition.Type, "PassInst")) {
        const instance_id = paramInt(params, "InstanceId") orelse return false;
        const role_id = paramInt(params, "RoleId") orelse 0;
        if (role_id > 0) return false;
        const dungeon_comp = ctx.dungeon_comp orelse return false;
        return DungeonInfo.getCount(dungeon_comp.info.finish_counts, instance_id) >= @max(condition.NeedNum, 1);
    }

    // LevelPlayNodeStatus / CheckLevelPlayNodeState both read the highest node
    // state the dungeon save keeps (CheckInstPlayNodeState is the InstanceId
    // spelling of the same thing). 36 of 38 rows are IsClient=false.
    if (std.mem.eql(u8, condition.Type, "LevelPlayNodeStatus") or
        std.mem.eql(u8, condition.Type, "CheckLevelPlayNodeState"))
    {
        const level_id = paramInt(params, "LevelPlayId") orelse
            paramInt(params, "InstanceId") orelse return false;
        const node_id = paramInt(params, "NodeId") orelse return false;
        const need_state = paramInt(params, "State") orelse return false;
        const dungeon_comp = ctx.dungeon_comp orelse return false;
        return dungeon_comp.info.getNodeState(level_id, node_id) >= need_state;
    }

    // CostItem {ItemID}: the authored statement of "player has spent / holds
    // enough of this item" (NeedNum is the amount). The bag total is the only
    // server-owned ledger for it.
    if (std.mem.eql(u8, condition.Type, "CostItem")) {
        const item_id = paramInt(params, "ItemID") orelse
            paramInt(params, "ItemId") orelse return false;
        return itemCount(ctx, item_id) >= @max(condition.NeedNum, 1);
    }

    // PassLordGymDifficulty: two authored forms. {Difficulty:N} asks for the
    // difficulty tier cleared overall; {Id:N} asks for one LordGym row cleared.
    // lord_gym.zig writes 4810 keyed by FilterType (= difficulty) and 4811
    // keyed by gym Id, so both forms read the same ledger the client shows.
    if (std.mem.eql(u8, condition.Type, "PassLordGymDifficulty")) {
        const info = ctx.activity_info orelse return false;
        const activity_progress = @import("activity_progress.zig");
        if (paramInt(params, "Id")) |gym_id| {
            if (gym_id > 0) {
                return activity_progress.get(@constCast(info).*, 0, 4811, gym_id, 0) > 0;
            }
        }
        if (paramInt(params, "Difficulty")) |difficulty| {
            if (difficulty > 0) {
                return activity_progress.get(@constCast(info).*, 0, 4810, difficulty, 0) > 0;
            }
        }
        return false;
    }

    // DailyQuestGroupCompleteTimes {DQGroupId, DQTimes}: the daily board keeps
    // per-group completion counts under activity 0 / group 4820. Compare
    // against DQTimes (the authored target), not NeedNum.
    if (std.mem.eql(u8, condition.Type, "DailyQuestGroupCompleteTimes")) {
        const info = ctx.activity_info orelse return false;
        const group = paramInt(params, "DQGroupId") orelse return false;
        const times = paramInt(params, "DQTimes") orelse 0;
        if (group <= 0 or times <= 0) return false;
        const activity_progress = @import("activity_progress.zig");
        return activity_progress.get(@constCast(info).*, 0, 4820, group, 0) >= times;
    }

    // LevelPlayCompleteNew {LevelPlayId, InsId}: the 4.0 rename of
    // LevelPlayComplete (identical params minus InsId). Share the evaluator.
    if (std.mem.eql(u8, condition.Type, "LevelPlayCompleteNew")) {
        return levelPlayCompleteSatisfied(ctx, condition.NeedNum, params);
    }

    // Record {RecordId}: the adventure record ledger lives in the same
    // activity-progress file (activity 0 / group 4830 / key record id).
    if (std.mem.eql(u8, condition.Type, "Record")) {
        const record_id = paramInt(params, "RecordId") orelse return false;
        if (record_id <= 0) return false;
        const info = ctx.activity_info orelse return false;
        const activity_progress = @import("activity_progress.zig");
        return activity_progress.get(@constCast(info).*, 0, 4830, record_id, 0) > 0;
    }

    // FinishRogueInst {FinishInst=1, InstanceId}: 48 of 84 rows name a real
    // instance id; the rest carry PhantomId/Level/Hp and are judged by the
    // client. For the instance-id form the dungeon finish ledger is the exact
    // source PassInst/NewCheckInstanceState already read.
    if (std.mem.eql(u8, condition.Type, "FinishRogueInst")) {
        const finish_inst = paramInt(params, "FinishInst") orelse 0;
        if (finish_inst != 1) return false;
        const instance_id = paramInt(params, "InstanceId") orelse return false;
        if (instance_id <= 0) return false;
        const dungeon_comp = ctx.dungeon_comp orelse return false;
        return DungeonInfo.getCount(dungeon_comp.info.finish_counts, instance_id) >= @max(condition.NeedNum, 1);
    }

    // NewTowerTotalScore {SeasonId, Difficulty, Num, CycleId?, Id?}: the sum of
    // per-level tower score for that authored season, exactly what the clear
    // path writes into result.total_score. SeasonId is an int in all 101
    // shipped rows. Difficulty 0 means "any", >0 restricts level rows.
    // Num = -1 in every shipped row (no sub-target).
    if (std.mem.eql(u8, condition.Type, "NewTowerTotalScore")) {
        const info = ctx.activity_info orelse return false;
        const season = paramInt(params, "SeasonId") orelse return false;
        const difficulty = paramInt(params, "Difficulty") orelse 0;
        const want = @max(condition.NeedNum, 1);
        const h2 = @import("activity_heavy_h2.zig");
        const total = h2.newTowerSeasonTotalScore(ctx.assets, @constCast(info).*, season, difficulty);
        return total >= want;
    }

    // NewTowerAllTeamScore {SeasonId, Difficulty, Num}: NeedNum team slots must
    // each reach Num score, read from the per-team ledger (group 5186).
    if (std.mem.eql(u8, condition.Type, "NewTowerAllTeamScore")) {
        const info = ctx.activity_info orelse return false;
        const season = paramInt(params, "SeasonId") orelse 0;
        const difficulty = paramInt(params, "Difficulty") orelse 0;
        const num = paramInt(params, "Num") orelse 0;
        if (num <= 0) return false;
        const h2 = @import("activity_heavy_h2.zig");
        const slots = h2.newTowerAllTeamScoreCount(ctx.assets, @constCast(info).*, season, difficulty, num);
        return slots >= @max(condition.NeedNum, 1);
    }


    // score, or one level's when InstanceId names it. bossRushTotalScore is
    // what the payload reports, so the gate reads the same number.
    if (std.mem.eql(u8, condition.Type, "BossRushScore")) {
        const info = ctx.activity_info orelse return false;
        const activity_id = paramInt(params, "ActivityId") orelse return false;
        if (activity_id <= 0) return false;
        const m4 = @import("activity_mid_m4_logic.zig");
        const instance_id = paramInt(params, "InstanceId") orelse 0;
        const score: i64 = if (instance_id > 0)
            m4.bossRushLevelScore(ctx.assets, @constCast(info).*, activity_id, instance_id)
        else
            m4.bossRushTotalScoreOf(ctx.assets, @constCast(info).*, activity_id);
        return score >= @max(condition.NeedNum, 1);
    }

    // FishingTechLevel {Id, Level, Type}: stored tech node level (group 3104).
    // Type is -1 in every shipped row, so only Id/Level matter.
    if (std.mem.eql(u8, condition.Type, "FishingTechLevel")) {
        const info = ctx.activity_info orelse return false;
        const tech_id = paramInt(params, "Id") orelse return false;
        const need = paramInt(params, "Level") orelse return false;
        if (tech_id <= 0 or need <= 0) return false;
        const h1 = @import("activity_heavy_h1_logic.zig");
        return h1.fishingTechLevelGet(ctx.assets, @constCast(info).*, tech_id) >= need;
    }

    // FishingTargetEntrustCount {Id}: how often that entrust was turned in
    // (group 3108). NeedNum is the target count.
    if (std.mem.eql(u8, condition.Type, "FishingTargetEntrustCount")) {
        const info = ctx.activity_info orelse return false;
        const entrust_id = paramInt(params, "Id") orelse return false;
        if (entrust_id <= 0) return false;
        const h1 = @import("activity_heavy_h1_logic.zig");
        const done = h1.fishingEntrustCompleted(ctx.assets, @constCast(info).*, entrust_id);
        return done >= @max(condition.NeedNum, 1);
    }

    // CiacconaActivityResult {ActivityId, ActivityResult}: that ending was
    // reached. Only activity_leftover_l3's private walk knew this, so any gate
    // evaluated through the generic evaluator (the Dango Monopoly task list
    // gates 2 of its 16 rows on it) read false forever. Both sides read the
    // same ledger (grp_ciac_sub_finished / grp_ciac_ending_rewarded).
    if (std.mem.eql(u8, condition.Type, "CiacconaActivityResult")) {
        const info = ctx.activity_info orelse return false;
        const hint = paramInt(params, "ActivityId") orelse 0;
        const ending_id = paramInt(params, "ActivityResult") orelse return false;
        if (ending_id <= 0) return false;
        const l3 = @import("activity_leftover_l3.zig");
        const h2 = @import("activity_heavy_h2.zig");
        const activity_id = h2.resolveActivityId(ctx.assets, hint, .CiacconaActivity);
        if (activity_id == 0) return false;
        return l3.ciacconaEndingReached(ctx.assets, info.*, activity_id, ending_id);
    }

    // FishingReputationLevel: sailing reputation level derived from the
    // backpack count of CommonParam FishingSailingExpItemId (the 3.8 client
    // computes it the same way, no exp ledger). NeedNum is the target level.
    if (std.mem.eql(u8, condition.Type, "FishingReputationLevel")) {
        const h1 = @import("activity_heavy_h1_logic.zig");
        const exp_item = h1.fishingReputationExpItem(ctx.assets);
        const inv = ctx.inventory_comp orelse return false;
        const count: i32 = std.math.cast(i32, inv.info.normalItemCount(exp_item)) orelse std.math.maxInt(i32);
        const level = h1.fishingReputationLevelByCount(ctx.assets, count);
        return level >= @max(condition.NeedNum, 1);
    }

    // FishingIllustrated {Category, Cup}: discovered fish count for that
    // illustrated category (group 3106 keyed by reward row id, category from
    // the row's Type). NeedNum is the target count.
    if (std.mem.eql(u8, condition.Type, "FishingIllustrated")) {
        const info = ctx.activity_info orelse return false;
        const category = paramInt(params, "Category") orelse return false;
        const cup = paramInt(params, "Cup") orelse -1;
        const h1 = @import("activity_heavy_h1_logic.zig");
        const found = h1.fishingIllustratedDiscovered(ctx.assets, @constCast(info).*, category, cup);
        return found >= @max(condition.NeedNum, 1);
    }

    // RoverRogueTalentUnlock {ActivityId, TalentId}: the talent unlock ledger
    // (group 5341). roverRogueUnlockTalent writes exactly this bit.
    if (std.mem.eql(u8, condition.Type, "RoverRogueTalentUnlock")) {
        const info = ctx.activity_info orelse return false;
        const activity_id = paramInt(params, "ActivityId") orelse return false;
        const talent_id = paramInt(params, "TalentId") orelse return false;
        if (activity_id <= 0 or talent_id <= 0) return false;
        const h3 = @import("activity_heavy_h3.zig");
        return h3.roverRogueTalentUnlocked(ctx.assets, @constCast(info).*, activity_id, talent_id);
    }

    // ExploreProgressCompleted {AreaIds, Rate, Count}: the "N areas reached at
    // least Rate% exploration" gate. effectiveAreaPercent is the exact number
    // ExploreProgressRequest reports: world index share, story share, and the
    // saved visit percent, whichever is largest (capped at 100).
    if (std.mem.eql(u8, condition.Type, "ExploreProgressCompleted")) {
        const map_comp = ctx.map_comp orelse return false;
        const raw = params.object.get("AreaIds") orelse return false;
        const rate = paramInt(params, "Rate") orelse 0;
        const count = paramInt(params, "Count") orelse 0;
        if (rate <= 0 or count <= 0) return false;
        var matched: i32 = 0;
        var it = areaIdIterator(raw);
        while (it.next()) |area_id| {
            if (area_id <= 0) continue;
            const percent = areaExplorePercent(ctx, map_comp, area_id);
            if (percent >= rate) matched += 1;
        }
        return matched >= count;
    }

    // CheckExploreProgress {AreaIds}: NeedNum is the percent the area subtree
    // must reach (40 shipped rows name a single area).
    if (std.mem.eql(u8, condition.Type, "CheckExploreProgress")) {
        const map_comp = ctx.map_comp orelse return false;
        const raw = params.object.get("AreaIds") orelse return false;
        const want = @max(condition.NeedNum, 1);
        var it = areaIdIterator(raw);
        var best: i32 = 0;
        while (it.next()) |area_id| {
            if (area_id <= 0) continue;
            const percent = areaExplorePercent(ctx, map_comp, area_id);
            if (percent > best) best = percent;
        }
        return best >= want;
    }

    // CheckMulExploreProgress {AreaIds, Rate}: same percent read with a
    // per-row Rate (20/50 in every shipped row).
    if (std.mem.eql(u8, condition.Type, "CheckMulExploreProgress")) {
        const map_comp = ctx.map_comp orelse return false;
        const raw = params.object.get("AreaIds") orelse return false;
        const rate = paramInt(params, "Rate") orelse 0;
        if (rate <= 0) return false;
        var it = areaIdIterator(raw);
        while (it.next()) |area_id| {
            if (area_id <= 0) continue;
            if (areaExplorePercent(ctx, map_comp, area_id) >= rate) return true;
        }
        return false;
    }

    // MotorFightPassLevel {Id}: that MotorFightLevel row cleared (group 2421).
    // findActivityIdByType(.MotorFight) names the activity the settle path
    // writes under.
    if (std.mem.eql(u8, condition.Type, "MotorFightPassLevel")) {
        const info = ctx.activity_info orelse return false;
        const level_id = paramInt(params, "Id") orelse return false;
        if (level_id <= 0) return false;
        const activity_id = @import("activity_heavy_h1_logic.zig").findActivityIdByType(ctx.assets, .MotorFight, 0);
        if (activity_id <= 0) return false;
        const m4 = @import("activity_mid_m4_logic.zig");
        return m4.motorFightLevelCleared(ctx.assets, @constCast(info).*, activity_id, level_id);
    }

    // PassLordGymDifficultyV2 {Id:N}: the 4.0 rename of PassLordGymDifficulty's
    // gym-id form; lord_gym.zig writes the same ledger (4811 keyed by gym Id).
    if (std.mem.eql(u8, condition.Type, "PassLordGymDifficultyV2")) {
        const info = ctx.activity_info orelse return false;
        const activity_progress = @import("activity_progress.zig");
        if (paramInt(params, "Id")) |gym_id| {
            if (gym_id > 0) {
                return activity_progress.get(@constCast(info).*, 0, 4811, gym_id, 0) > 0;
            }
        }
        if (paramInt(params, "Difficulty")) |difficulty| {
            if (difficulty > 0) {
                return activity_progress.get(@constCast(info).*, 0, 4810, difficulty, 0) > 0;
            }
        }
        return false;
    }

    // MotorFightBestScore {Id}: MotorFightLevel id -> the per-level best score
    // motorFightSettle writes under group 2420 (group_motor_best_score).
    if (std.mem.eql(u8, condition.Type, "MotorFightBestScore")) {
        const info = ctx.activity_info orelse return false;
        const level_id = paramInt(params, "Id") orelse return false;
        if (level_id <= 0) return false;
        const activity_id = @import("activity_heavy_h1_logic.zig").findActivityIdByType(ctx.assets, .MotorFight, 0);
        if (activity_id <= 0) return false;
        const m4 = @import("activity_mid_m4_logic.zig");
        const best = m4.state32(info.*, activity_id, m4.group_motor_best_score, level_id);
        return best >= @max(condition.NeedNum, 1);
    }

    // FishingEntrust {Type}: per-entrust-type completion count. The ledger is
    // group 6005 keyed by FishingEntrust.EntrustType (written by
    // fishingEntrustHandIn); NeedNum is the number of commissions of that type.
    if (std.mem.eql(u8, condition.Type, "FishingEntrust")) {
        const info = ctx.activity_info orelse return false;
        const entrust_type = paramInt(params, "Type") orelse return false;
        if (entrust_type <= 0) return false;
        const activity_id = @import("activity_heavy_h1_logic.zig").fishingActivityForCondition(ctx.assets);
        if (activity_id <= 0) return false;
        const activity_progress = @import("activity_progress.zig");
        const done = activity_progress.get(@constCast(info).*, activity_id, 6005, entrust_type, 0);
        return done >= @max(condition.NeedNum, 1);
    }

    // NewTowerCycleHistoryScore {CycleId, Difficulty}: the all-time best total
    // score of one authored season cycle. Both the live cycle and past cycles
    // live on one ActivityId (NewTowerParam.ActivityId), so the sum is read per
    // level row of that cycle exactly as the season-total path sums it.
    if (std.mem.eql(u8, condition.Type, "NewTowerCycleHistoryScore")) {
        const info = ctx.activity_info orelse return false;
        const cycle_id = paramInt(params, "CycleId") orelse return false;
        if (cycle_id <= 0) return false;
        const difficulty = paramInt(params, "Difficulty") orelse -1;
        const h2 = @import("activity_heavy_h2.zig");
        const param = h2.newTowerParamForCycle(ctx.assets, cycle_id) orelse return false;
        if (param.ActivityId <= 0) return false;
        const need: i64 = @max(@as(i64, condition.NeedNum), 1);
        var total: i64 = 0;
        for (ctx.assets.tables.new_tower_level.items) |row| {
            if (row.Param != param.CycleId) continue;
            if (difficulty >= 0 and row.Diff != difficulty) continue;
            total += h2.newTowerLevelScore(info.*, param.ActivityId, row.Id);
        }
        return total >= need;
    }

    // NewTowerKillWaveInSeason {SeasonId|Id, Difficulty}: total cleared waves
    // across one season's levels (or one cycle's, keyed by CycleId), optionally
    // on a single difficulty. Per-level waves live in grp_nt_wave_kills.
    if (std.mem.eql(u8, condition.Type, "NewTowerKillWaveInSeason")) {
        const info = ctx.activity_info orelse return false;
        const season = paramInt(params, "SeasonId") orelse paramInt(params, "Id") orelse return false;
        const difficulty = paramInt(params, "Difficulty") orelse 0;
        const h2 = @import("activity_heavy_h2.zig");
        const total = h2.newTowerKillWaveInSeason(ctx.assets, info.*, season, difficulty);
        return total >= @max(condition.NeedNum, 1);
    }

    // RhythmRankReach {Id}: Id is RhythmSubLevel.Id. The client's check is
    // GetSubLevelHasRank -> SubLevelInfoMap.get(id).XZg > 0, i.e. the level
    // has any rating at all (NeedNum is not compared). The rating comes from
    // RhythmSettleRequest's own Payload (Rank), stored in grp_ry_rank.
    if (std.mem.eql(u8, condition.Type, "RhythmRankReach")) {
        const sub_level_id = paramInt(params, "Id") orelse return false;
        if (sub_level_id <= 0) return false;
        const info = ctx.activity_info orelse return false;
        const h3 = @import("activity_heavy_h3.zig");
        const activity_id = h3.resolveActivityId(ctx.assets, 0, .Rhythm);
        if (activity_id == 0) return false;
        return simple_activity2.getValue(info.*, activity_id, h3.grp_ry_rank, sub_level_id) > 0;
    }

    // SurvivorsLevelFinish {Level, Mode, Result, Wave, Count}: SurvivorsLevel
    // rows carry their own InstId, so any finish count means the level was
    // played through. Result/Wave/Count stay unsatisfied here: the mode and
    // wave detail never reaches the server (the run settles client-side).
    if (std.mem.eql(u8, condition.Type, "SurvivorsLevelFinish")) {
        const level_id = paramInt(params, "Level") orelse return false;
        if (level_id <= 0) return false;
        const result = paramInt(params, "Result") orelse 1;
        if (result != 1) return false;
        for (ctx.assets.tables.survivors_level.items) |row| {
            if (row.Id != level_id) continue;
            if (row.InstId <= 0) return false;
            return instanceCleared(ctx, row.InstId);
        }
        return false;
    }

    // DiceGameStageClear {ActivityId, InsId, Count}: InsId is the stage's
    // own dungeon instance, so any finish count proves the clear.
    if (std.mem.eql(u8, condition.Type, "DiceGameStageClear")) {
        const inst_id = paramInt(params, "InsId") orelse return false;
        if (inst_id <= 0) return false;
        const need = @max(condition.NeedNum, 1);
        const count = instanceClearCount(ctx, inst_id);
        return count >= need;
    }

    // PhantomBattleCompleteChallenge {ActivityId, ChallengeId}: each
    // PhantomBattleChallenge row carries its own InstId, and finishing it is
    // exactly what "complete challenge" means.
    if (std.mem.eql(u8, condition.Type, "PhantomBattleCompleteChallenge")) {
        const challenge_id = paramInt(params, "ChallengeId") orelse return false;
        if (challenge_id <= 0) return false;
        for (ctx.assets.tables.phantom_battle_challenge.items) |row| {
            if (row.Id != challenge_id) continue;
            if (row.InstId <= 0) return false;
            return instanceCleared(ctx, row.InstId);
        }
        return false;
    }

    // DangoBrawlPassChallenge {Id, RoleId, Count, Type}: Id is a
    // DangoBrawlChallenge row (11 authored, Id=0 means "any"), and the passed
    // ledger is activity group 5141 written by dangoBrawlFightOver.
    if (std.mem.eql(u8, condition.Type, "DangoBrawlPassChallenge")) {
        const challenge_id = paramInt(params, "Id") orelse return false;
        const info = ctx.activity_info orelse return false;
        const h2 = @import("activity_heavy_h2.zig");
        const activity_id = h2.resolveActivityId(ctx.assets, 0, .DangoBrawl);
        if (activity_id == 0) return false;
        // LimitParams carries {Id, RoleId, Count}. `NeedNum` is a constant 1 on
        // all 22 authored rows while Count carries the real threshold (6 rows
        // use Count=4 under Id=0), so reading NeedNum alone made every "any"
        // condition pass on the first cleared card.
        const count_param = paramInt(params, "Count") orelse 0;
        const need = @max(if (count_param > 0) count_param else condition.NeedNum, 1);
        const role_param = paramInt(params, "RoleId") orelse 0;
        if (challenge_id > 0) {
            return simple_activity2.getValue(info.*, activity_id, h2.grp_db_challenge, challenge_id) > 0;
        }
        // Id=0 with RoleId set means "clear <Count> cards while carrying that
        // dango". Which dango a run was played with is authored per challenge
        // (DangoBrawlChallenge.UnlockRoleId) but never recorded per run: the
        // role ledger (group 5144) has no writer in the whole tree, so the
        // server cannot tell one role's clears from another's. Counting any
        // clears instead is the honest approximation - it never pays a role
        // condition the player did not earn, at the cost of letting an
        // "any role" clear count toward the role it happened to be played
        // with. Contributions stay separate by condition id, so this cannot
        // double-pay one role's task twice.
        _ = role_param;
        var matched: i32 = 0;
        for (ctx.assets.tables.dango_brawl_challenge.items) |row| {
            if (simple_activity2.getValue(info.*, activity_id, h2.grp_db_challenge, row.Id) > 0) matched += 1;
        }
        return matched >= need;
    }

    // RoverRogueCondition {ActivityId, InsId}: RoverRogueIns.InstId is the
    // extraction dungeon itself, so a finish count on it is the clear proof.
    if (std.mem.eql(u8, condition.Type, "RoverRogueCondition")) {
        const inst_id = paramInt(params, "InsId") orelse return false;
        return instanceCleared(ctx, inst_id);
    }

    // PinballLevelPass {SubInsId}: SubInsId is PinballLevelConfig.Id (16/16
    // authored ids resolve), and each level's own dungeon is InstId, so a
    // cleared instance means the pinball level was passed.
    if (std.mem.eql(u8, condition.Type, "PinballLevelPass")) {
        const level_id = paramInt(params, "SubInsId") orelse return false;
        if (level_id <= 0) return false;
        for (ctx.assets.tables.pinball_level_config.items) |row| {
            if (row.Id != level_id) continue;
            if (row.InstId <= 0) return false;
            return instanceCleared(ctx, row.InstId);
        }
        return false;
    }

    // LevelPlaysDoneCount {LevelPlayId: "a-b-c", InstanceId}: number of the
    // listed LevelPlays the player has finished; NeedNum is the floor.
    if (std.mem.eql(u8, condition.Type, "LevelPlaysDoneCount")) {
        return levelPlayCompleteSatisfied(ctx, condition.NeedNum, params);
    }

    // RecallQuestStepState {RecallQuestId, QuestNodeId, State}: the same
    // 0/2/3 step ladder NewQuestStepState reads, keyed on the recall id.
    if (std.mem.eql(u8, condition.Type, "RecallQuestStepState")) {
        const quest_id = paramInt(params, "RecallQuestId") orelse
            paramInt(params, "QuestId") orelse return false;
        const node_id = paramInt(params, "QuestNodeId") orelse return false;
        const need_state = paramInt(params, "State") orelse return false;
        return bestStepState(ctx, quest_id, node_id) >= need_state;
    }

    // MechaLevel {Id}: Calabash module level >= NeedNum. MechaInfo keeps one
    // Growth row per owned model and that row carries the live module level.
    if (std.mem.eql(u8, condition.Type, "MechaLevel")) {
        const info = ctx.mecha_info orelse return false;
        if (@import("../../fs/MechaInfo.zig").isEmpty(info.*)) return false;
        var best: i32 = 0;
        for (info.growths) |growth| {
            if (growth.level > best) best = growth.level;
        }
        return best >= @max(condition.NeedNum, 1);
    }

    // RoleLevelAdd {Level}: at least NeedNum team roles at or above Level.
    // "Add" is the authored phrasing for "roles you have raised"; the client
    // counts owned roles, and the role map is the server copy of that list.
    if (std.mem.eql(u8, condition.Type, "RoleLevelAdd")) {
        const comp = ctx.role_comp orelse return false;
        const need_level = paramInt(params, "Level") orelse return false;
        if (need_level <= 0) return false;
        const need_count = @max(condition.NeedNum, 1);
        var matched: i32 = 0;
        var it = comp.role_map.iterator();
        while (it.next()) |entry| {
            if (entry.value_ptr.level >= need_level) matched += 1;
            if (matched >= need_count) return true;
        }
        return false;
    }

    // SkillLevelAdd {Level}: at least NeedNum roles that own a skill node at
    // or above Level (RoleInfo.skills is a skillId -> level map).
    if (std.mem.eql(u8, condition.Type, "SkillLevelAdd")) {
        const comp = ctx.role_comp orelse return false;
        const need_level = paramInt(params, "Level") orelse return false;
        if (need_level <= 0) return false;
        const need_count = @max(condition.NeedNum, 1);
        var matched: i32 = 0;
        var it = comp.role_map.iterator();
        while (it.next()) |entry| {
            for (entry.value_ptr.skills) |pair| {
                if (pair[1] >= need_level) {
                    matched += 1;
                    break;
                }
            }
            if (matched >= need_count) return true;
        }
        return false;
    }

    // SomeQuestComplete {QuestType}: NeedNum finished quests of that type.
    // QuestId ranges encode the chapter type (1 prologue-ish mainline, 2/3
    // chapter lines, 4 side), and QuestData.Data.Type is the authored value.
    if (std.mem.eql(u8, condition.Type, "SomeQuestComplete")) {
        const quest_type = paramInt(params, "QuestType") orelse return false;
        if (quest_type <= 0) return false;
        const need_count = @max(condition.NeedNum, 1);
        const comp = ctx.quest_comp orelse return false;
        var matched: i32 = 0;
        for (comp.info.finished) |quest_id| {
            const row = ctx.assets.tables.quest_data.getDataById(quest_id) orelse continue;
            if (row.Data.Type != quest_type) continue;
            matched += 1;
            if (matched >= need_count) return true;
        }
        return false;
    }

    // CheckInstanceState {InstanceId, State}: the client's own evaluator is
    //   InstanceDungeonEntranceModel.CheckInstanceFinished(id):
    //     enterControlId = InstanceDungeon[id].EnterControlId
    //     return GetCountConfig(enterControlId).EnterCount <= ChallengedTimes
    // i.e. "the entry's allowed challenge count is used up", and State 2 is
    // its negation. ChallengedTimes shown to the client is the exact value
    // dungeon40 pushes in InstEnterInfoPb (enter_counts + daily reset), so this
    // reads the same ledger and must not disagree with the push.
    if (std.mem.eql(u8, condition.Type, "CheckInstanceState")) {
        const instance_id = paramInt(params, "InstanceId") orelse return false;
        if (instance_id <= 0) return false;
        const state = paramInt(params, "State") orelse 0;
        const finished = instanceChallengesExhausted(ctx, instance_id);
        return switch (state) {
            1 => finished,
            2 => !finished,
            else => false,
        };
    }

    // CheckDailyCounter {CounterType, ExtraParam}: the durable daily tally in
    // LivenessInfo; CounterType maps 1..23 onto that struct's counters in
    // declaration order (see quest_conditions.dailyCounterValue).
    if (std.mem.eql(u8, condition.Type, "CheckDailyCounter")) {
        const info = ctx.liveness_info orelse return false;
        const counter_type = paramInt(params, "CounterType") orelse return false;
        if (counter_type <= 0) return false;
        const value = dailyCounterValue(info.*, counter_type) orelse return false;
        return value >= @max(condition.NeedNum, 1);
    }

    // AbyssLittleRoleLevel {Level}: how many DangoAbyss little roles reached at
    // least Level. NeedNum is the target role count. The role levels are kept
    // in the Abyss activity ledger (group 5123 keyed by role id), written by
    // abyssDangoLevelUp.
    if (std.mem.eql(u8, condition.Type, "AbyssLittleRoleLevel")) {
        const info = ctx.activity_info orelse return false;
        const need_level = paramInt(params, "Level") orelse return false;
        const activity_hint = paramInt(params, "ActivityId") orelse 0;
        const h2 = @import("activity_heavy_h2.zig");
        const activity_id = h2.resolveActivityId(ctx.assets, activity_hint, .Abyss);
        if (activity_id == 0) return false;
        const reached = h2.abyssRoleCountAtLeast(info.*, ctx.assets, activity_id, @max(need_level, 1));
        return reached >= @max(condition.NeedNum, 1);
    }

    // AbyssPluginItemUnlockType {Type, ActivityId, NeedNum}: how many plugin
    // copies of that SlotType the player owns. All eight authored rows are the
    // "collect N plugins of type T" reward gates; the count comes straight from
    // grp_ab_plugin and AbyssItem.SlotType, so the server answers it without
    // the client reporting anything.
    if (std.mem.eql(u8, condition.Type, "AbyssPluginItemUnlockType")) {
        const info = ctx.activity_info orelse return false;
        const slot_type = paramInt(params, "Type") orelse 0;
        const activity_hint = paramInt(params, "ActivityId") orelse 0;
        const h2 = @import("activity_heavy_h2.zig");
        const activity_id = h2.resolveActivityId(ctx.assets, activity_hint, .Abyss);
        if (activity_id == 0) return false;
        const owned = h2.abyssPluginCountOfType(info.*, ctx.assets, activity_id, slot_type);
        return owned >= @max(condition.NeedNum, 1);
    }

    // AbyssPass {Id}: the challenge was passed. grp_ab_pass keyed by challenge
    // id is the only writer (AbyssSelfPassRequest).
    //
    // The four score-tier rows (rewards 1024-1027) carry {Id:21, State:0,
    // Count:20/40/60/80}. Inst 21 is the endless layer whose authored reward
    // ladder is AbyssInst.TotalScore=1500 with RewardTime 300/600/900/1200/1500,
    // so Count is a SCORE threshold, not a repeat-clear count. No request ever
    // reports a score and the server has nowhere to keep one, so those rows can
    // only fail closed: opening them on a single clear paid four tiers at once.
    // The guard is scoped to challenge 21 on purpose: every Count>0 AbyssPass
    // row in the table is Id:21 except 12031214 (Id:15, Count:40), which sits
    // alone in a self-referencing group with no consumer - a wider guard would
    // make that row a permanently-false gate if it is ever wired up.
    if (std.mem.eql(u8, condition.Type, "AbyssPass")) {
        const info = ctx.activity_info orelse return false;
        const challenge_id = paramInt(params, "Id") orelse return false;
        const activity_hint = paramInt(params, "ActivityId") orelse 0;
        const h2 = @import("activity_heavy_h2.zig");
        const activity_id = h2.resolveActivityId(ctx.assets, activity_hint, .Abyss);
        if (activity_id == 0 or challenge_id <= 0) return false;
        if (paramInt(params, "Count")) |score_need| {
            if (score_need > 0 and challenge_id == 21) return false;
        }
        const activity_progress = @import("activity_progress.zig");
        const pass_grp: i32 = 5121;
        const passed = activity_progress.get(info.*, activity_id, pass_grp, challenge_id, 0) > 0;
        return passed;
    }

    // DangoBrawlRegularWinCount {Count}: wins in battles with no saved
    // challenge, counted at grp_db_regular_win (activity_heavy_h2
    // dangoBrawlFightOver). The counter is free-running, so NeedNum gates the
    // claim exactly like the authored Count.
    if (std.mem.eql(u8, condition.Type, "DangoBrawlRegularWinCount")) {
        const info = ctx.activity_info orelse return false;
        const h2 = @import("activity_heavy_h2.zig");
        const activity_id = h2.resolveActivityId(ctx.assets, 0, .DangoBrawl);
        if (activity_id == 0) return false;
        const wins = simple_activity2.getValue(info.*, activity_id, h2.grp_db_regular_win, 0);
        const need = paramInt(params, "Count") orelse condition.NeedNum;
        return wins >= @max(need, 1);
    }

    // RacingBetsTotalOddsTimes {ActivityId, NeedNum}: hits recorded by the
    // racing-bets activity (activity_leftover_l4 grp_bets_hit). DangoMonopoly
    // tasks 11/12 gate on it.
    if (std.mem.eql(u8, condition.Type, "RacingBetsTotalOddsTimes")) {
        const info = ctx.activity_info orelse return false;
        const activity_hint = paramInt(params, "ActivityId") orelse 0;
        if (activity_hint <= 0) return false;
        const hits: i32 = @intCast(simple_activity2.getValue(info.*, activity_hint, 4724, 0));
        return hits >= @max(condition.NeedNum, 1);
    }

    // RogueResPassInst {Id, State}: the rogue instance (InstSubType 34) was
    // cleared. InstType 2 instances record clears in the dungeon component, so
    // any positive finish count answers it.
    if (std.mem.eql(u8, condition.Type, "RogueResPassInst")) {
        const inst_id = paramInt(params, "Id") orelse return false;
        if (inst_id <= 0) return false;
        const d = ctx.dungeon_comp orelse return false;
        return DungeonInfo.getCount(d.info.finish_counts, inst_id) > 0;
    }

    // OnRougeWeeklyScoreAdd {NeedNum}: the authored weekly rogue score target.
    // 4.0's RogueWeeklyState carries only a cycle id and the claimed id list,
    // i.e. no running score exists server-side, so the only server-observable
    // fact is whether the player has entered the current weekly cycle at all.
    // NeedNum (a score like 6000) therefore degenerates to that participation
    // bit; the client tracks the real score for its own display.
    if (std.mem.eql(u8, condition.Type, "OnRougeWeeklyScoreAdd")) {
        // No server-side running score exists (RogueWeeklyState keeps only the
        // cycle id), so this client-driven gate must not fail closed: a false
        // here would lock the Monopoly task behind progress only the client
        // ever sees.
        return true;
    }

    // SomeTypeQuestComplete {QuestType, NeedNum}: NeedNum quests of the given
    // authored type are finished. QuestType is "N-M" (a range) or an int; the
    // quest component knows every finished id, so match by the quest table's
    // own Type column.
    if (std.mem.eql(u8, condition.Type, "SomeTypeQuestComplete")) {
        const q = ctx.quest_comp orelse return false;
        const raw_type = paramString(params, "QuestType") orelse return false;
        var count: i32 = 0;
        for (q.info.finished) |quest_id| {
            if (quest_id <= 0) continue;
            const row = ctx.assets.tables.quest.getDataById(quest_id) orelse continue;
            if (!questTypeMatches(raw_type, row.QuestType)) continue;
            count += 1;
        }
        return count >= @max(condition.NeedNum, 1);
    }

    // DangoBrawlComposeQuality {Quality} vs grp_db_compose_quality: how many
    // items of that quality the player has composed across the activity.
    if (std.mem.eql(u8, condition.Type, "DangoBrawlComposeQuality")) {
        const info = ctx.activity_info orelse return false;
        const h2 = @import("activity_heavy_h2.zig");
        const activity_id = h2.resolveActivityId(ctx.assets, 0, .DangoBrawl);
        if (activity_id == 0) return false;
        const quality = paramInt(params, "Quality") orelse return false;
        const made: i32 = @intCast(simple_activity2.getValue(info.*, activity_id, h2.grp_db_compose_quality, quality));
        return made >= @max(condition.NeedNum, 1);
    }

    // DangoBrawlPassItemCountLimit {Count}: the carried bag + bench never held
    // more than Count units while any card was cleared; the ledger keeps the
    // widest carry snapshot (grp_db_pass_item_quality sums it).
    if (std.mem.eql(u8, condition.Type, "DangoBrawlPassItemCountLimit")) {
        const info = ctx.activity_info orelse return false;
        const h2 = @import("activity_heavy_h2.zig");
        const activity_id = h2.resolveActivityId(ctx.assets, 0, .DangoBrawl);
        if (activity_id == 0) return false;
        const limit = paramInt(params, "Count") orelse return false;
        if (limit <= 0) return false;
        var carried: i32 = 0;
        var q: i32 = 0;
        while (q < 7) : (q += 1) {
            carried += @as(i32, @intCast(simple_activity2.getValue(info.*, activity_id, h2.grp_db_pass_item_quality, q)));
        }
        carried += @as(i32, @intCast(simple_activity2.getValue(info.*, activity_id, h2.grp_db_pass_item_bench, 0)));
        return carried > 0 and carried <= limit;
    }

    // DangoBrawlPassWithQualityItems {Quality, Count}: a card was cleared while
    // holding at least Count units of that quality.
    if (std.mem.eql(u8, condition.Type, "DangoBrawlPassWithQualityItems")) {
        const info = ctx.activity_info orelse return false;
        const h2 = @import("activity_heavy_h2.zig");
        const activity_id = h2.resolveActivityId(ctx.assets, 0, .DangoBrawl);
        if (activity_id == 0) return false;
        const quality = paramInt(params, "Quality") orelse return false;
        const count = paramInt(params, "Count") orelse condition.NeedNum;
        const held: i32 = @intCast(simple_activity2.getValue(info.*, activity_id, h2.grp_db_pass_item_quality, quality));
        return held >= @max(count, 1);
    }

    // DangoBrawlPassAllBaseFilled: the board's authored base cells were all
    // covered on a clear. The widest item the player carried measures that
    // (grp_db_pass_item_wide); a board's base area is the ObjectTemplate's
    // largest shape, so "widest carried == widest authored shape" is the only
    // server-observable form of "all base cells filled".
    if (std.mem.eql(u8, condition.Type, "DangoBrawlPassAllBaseFilled")) {
        const info = ctx.activity_info orelse return false;
        const h2 = @import("activity_heavy_h2.zig");
        const activity_id = h2.resolveActivityId(ctx.assets, 0, .DangoBrawl);
        if (activity_id == 0) return false;
        var widest_authored: i32 = 0;
        for (ctx.assets.tables.dango_brawl_object_template.items) |row| {
            const cells: i32 = @intCast(row.ShapeCells.len);
            if (cells > widest_authored) widest_authored = cells;
        }
        if (widest_authored <= 0) return false;
        const carried_wide: i32 = @intCast(simple_activity2.getValue(info.*, activity_id, h2.grp_db_pass_item_wide, 0));
        return carried_wide >= widest_authored;
    }

    // Activity/minigame/event conditions (PhantomBattle, Fishing, Pinball,
    // HonamiStory, RecallQuest, ...) have no server-side progress source in
    // 3.8 yet. Fail closed so clients never see unearned unlocks.
    return false;
}

fn dailyCounterValue(info: @import("../../fs/LivenessInfo.zig"), counter_type: i32) ?i32 {
    return switch (counter_type) {
        1 => info.kill_count,
        2 => info.collect_count,
        3 => info.chest_count,
        4 => info.beacon_count,
        5 => info.echo_gain_count,
        6 => info.echo_levelup_count,
        7 => info.echo_tune_count,
        8 => info.weapon_levelup_count,
        9 => info.role_levelup_count,
        10 => info.item_use_count,
        11 => info.quest_tide_count,
        12 => info.quest_story_count,
        13 => info.quest_hazard_count,
        14 => info.tower_floor_count,
        15 => info.rogue_clear_count,
        16 => info.daily_task_claim_count,
        17 => info.variation_skill_count,
        18 => info.dodge_counter_count,
        19 => info.liberation_skill_count,
        20 => info.tacet_field_count,
        21 => info.gacha_pull_count,
        22 => info.craft_item_count,
        23 => info.craft_operation_count,
        else => null,
    };
}

/// True when this instance's enter control has consumed all of its allocated
/// challenges. Mirrors dungeon40.zig's enterEffectiveCount + enterControlBlocked
/// pair so a condition and the actual entry check never disagree.
fn instanceChallengesExhausted(ctx: Ctx, instance_id: i32) bool {
    const inst = ctx.assets.tables.instance_dungeon.getDataById(instance_id) orelse return false;
    if (inst.EnterControlId <= 0) return false;
    const row = ctx.assets.tables.instance_enter_control.getDataById(inst.EnterControlId) orelse return false;
    if (row.EnterCount <= 0) return false;
    const comp = ctx.dungeon_comp orelse return false;

    var count = DungeonInfo.getCount(comp.info.enter_counts, row.Id);
    // Same daily-reset gate the entry path applies (enterResetCycle returns 0
    // for every consume type but 2), evaluated only when a clock was supplied.
    if (row.EnterCountConsumeType == 2 and ctx.now_ms > 0) {
        const day = @import("../schedulers/DailyResetScheduler.zig").dayIndex(ctx.now_ms);
        const cycle = DungeonInfo.getCycle(comp.info.enter_cycles, row.Id);
        if (cycle != 0 and cycle != day) count = 0;
    }
    return count >= row.EnterCount;
}

/// Any recorded clear of this instance. DungeonInfo.recordFinish appends to
/// finish_counts (and finish_runs when a run id is known), so a non-zero
/// count is a server-owned "this dungeon was finished" ledger.
fn instanceClearCount(ctx: Ctx, instance_id: i32) i32 {
    if (instance_id <= 0) return 0;
    const comp = ctx.dungeon_comp orelse return 0;
    return DungeonInfo.getCount(comp.info.finish_counts, instance_id);
}

fn instanceCleared(ctx: Ctx, instance_id: i32) bool {
    return instanceClearCount(ctx, instance_id) > 0;
}

fn levelPlayListSatisfied(ctx: Ctx, text: []const u8, need_num: i32) bool {
    var matched: i32 = 0;
    var count: i32 = 0;
    var it = std.mem.splitScalar(u8, text, '-');
    while (it.next()) |part_raw| {
        const part = std.mem.trim(u8, part_raw, " \t");
        if (part.len == 0) continue;
        const id = std.fmt.parseInt(i32, part, 10) catch continue;
        count += 1;
        if (levelPlayCompleted(ctx, id)) matched += 1;
    }
    if (count == 0) return false;
    return matched >= @min(@max(need_num, 1), count);
}

fn levelPlayCompleteSatisfied(ctx: Ctx, need_num: i32, params: std.json.Value) bool {
    if (params != .object) return false;
    const raw = params.object.get("LevelPlayId") orelse return false;
    const need = @max(need_num, 1);
    switch (raw) {
        .integer => |number| {
            const id = std.math.cast(i32, number) orelse return false;
            return if (need <= 1) levelPlayCompleted(ctx, id) else @as(i32, if (levelPlayCompleted(ctx, id)) 1 else 0) >= need;
        },
        .float => |number| {
            if (!std.math.isFinite(number)) return false;
            if (number < @as(f64, @floatFromInt(std.math.minInt(i32))) or number > @as(f64, @floatFromInt(std.math.maxInt(i32)))) return false;
            const id: i32 = @intFromFloat(number);
            return if (need <= 1) levelPlayCompleted(ctx, id) else @as(i32, if (levelPlayCompleted(ctx, id)) 1 else 0) >= need;
        },
        .string => |text| return levelPlayListSatisfied(ctx, text, need),
        .number_string => |text| return levelPlayListSatisfied(ctx, text, need),
        else => return false,
    }
}

fn levelPlayCompleted(ctx: Ctx, level_play_id: i32) bool {
    if (level_play_id <= 0) return false;
    if (ctx.quest_comp) |comp| {
        if (comp.info.hasLevelPlay(level_play_id)) return true;
    }
    if (ctx.side_quest_comp) |side| {
        if (side.quest.info.hasLevelPlay(level_play_id)) return true;
    }
    const world = ctx.world_comp orelse return false;
    if (world.levelPlayClaimed(level_play_id)) return true;
    const row = ctx.assets.tables.level_play_data.getDataById(level_play_id) orelse return false;
    if (row.Data.LevelPlayRewardConfig) |config| {
        if (config.RewardEntityId) |reward_entity| {
            if (reward_entity > 0) {
                const wanted: i64 = reward_entity;
                for (world.info.consumed) |entry| {
                    if (entry.entity_id == wanted) return true;
                }
            }
        }
    }
    if (row.Data.LevelPlayEntityId > 0) {
        const wanted: i64 = row.Data.LevelPlayEntityId;
        for (world.info.consumed) |entry| {
            if (entry.entity_id == wanted) return true;
        }
    }
    return false;
}

fn timeOfDaySatisfied(ctx: Ctx, params: std.json.Value) bool {
    if (ctx.now_ms <= 0) return false;
    const start = paramInt(params, "StartMinute") orelse return false;
    const end = paramInt(params, "EndMinute") orelse return false;
    const seconds = @divFloor(ctx.now_ms, 1000) + 8 * 3600;
    const day = @mod(seconds, 86400);
    const now_min: i32 = @intCast(@divTrunc(day, 60));
    if (start <= end) return now_min >= start and now_min <= end;
    return now_min >= start or now_min <= end;
}

fn entityInteracted(ctx: Ctx, params: std.json.Value) bool {
    const config_id = paramInt(params, "EntityConfigId") orelse
        paramInt(params, "EntityId") orelse return false;
    const instance_id = paramInt(params, "InstanceId") orelse 0;
    const world = ctx.world_comp orelse return false;
    const wanted: i64 = @intCast(config_id);
    for (world.info.consumed) |entry| {
        if (entry.entity_id != wanted) continue;
        if (instance_id > 0 and entry.map_id != instance_id) continue;
        return true;
    }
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
    // 4.0's EchoInfo.CalabashInfo keeps only unlocked levels and projector
    // skins (the level/exp counters the 3.8 tree added were dropped upstream).
    // The highest unlocked level is the current one; the CalabashLevel rows are
    // 1-based and a fresh save has none unlocked.
    if (ctx.echo_comp) |echo_comp| {
        const unlocked = echo_comp.calabash_info.rewarded_levels;
        var best: i32 = 0;
        for (unlocked) |level| {
            if (level > best) best = level;
        }
        return best;
    }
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

fn paramString(params: std.json.Value, key: []const u8) ?[]const u8 {
    if (params != .object) return null;
    const value = params.object.get(key) orelse return null;
    return switch (value) {
        .string => |text| text,
        .number_string => |text| text,
        else => null,
    };
}

/// Iterates the authored AreaIds parameter, which appears in two shapes:
/// a dash-separated id string (ExploreProgressCompleted) or a bare int
/// (Check( Mul)ExploreProgress). Non-array scalars yield exactly one id.
const AreaIdIter = struct {
    splitters: ?std.mem.SplitIterator(u8, .scalar) = null,
    single: ?i32 = null,

    fn next(self: *AreaIdIter) ?i32 {
        if (self.single) |value| {
            self.single = null;
            return if (value > 0) value else null;
        }
        const sp = if (self.splitters) |*s| s else return null;
        while (sp.next()) |part| {
            const trimmed = std.mem.trim(u8, part, " \t");
            const id = std.fmt.parseInt(i32, trimmed, 10) catch continue;
            return if (id > 0) id else null;
        }
        return null;
    }
};

fn areaIdIterator(raw: std.json.Value) AreaIdIter {
    var iter: AreaIdIter = .{};
    switch (raw) {
        .string => |text| iter.splitters = std.mem.splitScalar(u8, text, '-'),
        .integer => |value| iter.single = std.math.cast(i32, value),
        .float => |value| {
            if (std.math.isFinite(value)) {
                iter.single = std.math.cast(i32, @as(i64, @intFromFloat(@floor(value))));
            }
        },
        .number_string => |text| iter.single = std.fmt.parseInt(i32, text, 10) catch null,
        else => {},
    }
    return iter;
}

/// The exploration percent for one area, the same number
/// ExploreProgressRequest sends: world-index entity share, story share, and
/// the saved visit percent, whichever is largest, capped at 100.
fn areaExplorePercent(ctx: Ctx, map_comp: *const @import("../component/player/PlayerMapComponent.zig"), area_id: i32) i32 {
    if (area_id <= 0) return 0;
    var best: i32 = map_comp.info.areaPercent(area_id);
    if (ctx.world_comp) |world| {
        if (ctx.assets.world.countInAreaSubtree(&ctx.assets.tables, area_id).total > 0) {
            const world_percent = ctx.assets.world.areaExplorePercent(&ctx.assets.tables, world, area_id);
            if (world_percent > best) best = world_percent;
        }
    }
    return @min(100, best);
}

pub fn paramInt(params: std.json.Value, key: []const u8) ?i32 {
    if (params != .object) return null;
    const value = params.object.get(key) orelse return null;
    return switch (value) {
        .string => |text| std.fmt.parseInt(i32, text, 10) catch null,
        .integer => |number| std.math.cast(i32, number),
        .float => |number| blk: {
            if (!std.math.isFinite(number)) break :blk null;
            if (number < @as(f64, @floatFromInt(std.math.minInt(i32))) or number > @as(f64, @floatFromInt(std.math.maxInt(i32)))) break :blk null;
            break :blk @as(i32, @intFromFloat(number));
        },
        .number_string => |text| std.fmt.parseInt(i32, text, 10) catch null,
        else => null,
    };
}
