const std = @import("std");
const pb = @import("proto").pb;
const Assets = @import("../../data/Assets.zig");
const StoryPlan = Assets.StoryPlan;
const Scene = @import("../Scene.zig");
const BuildingInfo = @import("../../fs/BuildingInfo.zig");
const LivenessInfo = @import("../../fs/LivenessInfo.zig");
const moon_building = @import("moon_building.zig");
const PlayerBasicComponent = @import("../component/player/PlayerBasicComponent.zig");
const PlayerQuestComponent = @import("../component/player/PlayerQuestComponent.zig");
const PlayerInventoryComponent = @import("../component/player/PlayerInventoryComponent.zig");
const PlayerDungeonComponent = @import("../component/player/PlayerDungeonComponent.zig");
const PlayerWorldComponent = @import("../component/player/PlayerWorldComponent.zig");
const PlayerMailComponent = @import("../component/player/PlayerMailComponent.zig");
const PlayerPhoneComponent = @import("../component/player/PlayerPhoneComponent.zig");
const MailInfo = @import("../../fs/MailInfo.zig");
const PhoneInfo = @import("../../fs/PhoneInfo.zig");
const DungeonInfo = @import("../../fs/DungeonInfo.zig");
const condition_eval = @import("condition_eval.zig");
const InventoryInfo = @import("../../fs/InventoryInfo.zig");
const quest_vars = @import("quest_vars.zig");
const simple_activity2 = @import("simple_activity2.zig");
const gameplay_tags = @import("gameplay_tags.zig");
const quest_spawn = @import("quest_spawn.zig");
const activity_progress = @import("activity_progress.zig");
const honami_story = @import("honami_story.zig");
const ActivityProgressInfo = @import("../../fs/ActivityProgressInfo.zig");
const PlayerEntityTemplates = @import("../templates/PlayerEntityTemplates.zig");

pub const Result = enum {
    satisfied,
    pending,
    unsupported,
};

pub const BuildingRead = struct { arena: std.mem.Allocator, player_id: i32 };

pub const Ctx = struct {
    assets: *const Assets,
    basic_comp: *const PlayerBasicComponent,
    qc: *const PlayerQuestComponent,
    sibling: ?*const PlayerQuestComponent = null,
    side: bool = false,
    scene: ?*const Scene = null,
    player_pos: ?[3]f32 = null,
    scene_id: i32 = 0,
    self_entity: i64 = 0,
    dungeon_comp: ?*const PlayerDungeonComponent = null,
    world_comp: ?*const PlayerWorldComponent = null,
    inventory_comp: ?*const PlayerInventoryComponent = null,
    mail_comp: ?*const PlayerMailComponent = null,
    phone_comp: ?*const PlayerPhoneComponent = null,
    // MoonChasing building levels (BuildingInfo). CheckSystemState's
    // TrackMoonBuilding branch reads this; absent means fail closed.
    building_info: ?*const @import("../../fs/BuildingInfo.zig") = null,
    // Set by the per-tick caller: ReadInfo's disk read runs only when a
    // TrackMoonBuilding condition is actually evaluated, instead of on every
    // context construction (3089 listeners × 2/s previously all paid it).
    building_read: ?BuildingRead = null,
    // Player save access for activity progress (CompleteCertainFishingEntrust).
    // Read-only, owned by alloc_arena for the duration of one evaluation, so a
    // per-tick caller leaves nothing to free and never writes a save file.
    fs: ?*@import("common").FileSystem = null,
    alloc_arena: std.mem.Allocator = undefined,
    now_ms: i64 = 0,
    real_ms: i64 = 0,
    step_elapsed_ms: i64 = 0,
    step_interacted: bool = false,
    // True when the step that owns this context belongs to the local player; a
    // side quest's own state machine runs against the same scene as the main
    // one, so "player" still means this connection's player.
    self_is_player: bool = true,
    // LevelPlay / QuestNode tree whose node authored this condition; Self
    // variables are scoped to it, matching the client's one BlackBoard per tree.
    tree_id: i64 = 0,
    // Area percent / exploration progress. Backs ExploreProgressCompleted and
    // the Check( Mul)ExploreProgress gates; absent means fail closed.
    map_comp: ?*const @import("../component/player/PlayerMapComponent.zig") = null,
    // The activity-progress ledger backs PassLordGymDifficulty, CostItem-free
    // activity counters and Record; deferred like building_read because the
    // 500 ms listener sweep must not pay a file read for the few gates that use
    // it.
    activity_info: ?*const @import("../../fs/ActivityProgressInfo.zig") = null,
    activity_read: ?BuildingRead = null,
    // Durable daily counters (LivenessInfo) for CheckDailyCounter. Callers that
    // already loaded the liveness component fill `liveness_info`; per-tick call
    // sites use the same deferred read as building_read instead.
    liveness_info: ?*const @import("../../fs/LivenessInfo.zig") = null,
    liveness_read: ?BuildingRead = null,
    // Gacha pull ledger for GachaRuleGroupFinishCount. Read lazily like the
    // other building reads: most evaluations never touch it.
    gacha_info: ?*const @import("../../fs/GachaInfo.zig") = null,
    gacha_read: ?BuildingRead = null,

    pub fn store(self: Ctx) quest_vars.Store {
        return .{
            .qc = @constCast(self.qc),
            .sibling = if (self.sibling) |sib| @constCast(sib) else null,
            .side = self.side,
            .tree_id = self.tree_id,
        };
    }

    /// Read BuildingInfo on demand. Every listener evaluation would otherwise
    /// pay one file read + zon parse, while only TrackMoonBuilding needs it.
    /// The read is arena-owned and never writes, so a miss stays null (fail
    /// closed, same as the previous eager read).
    fn building_readBlk(self: Ctx) ?*const BuildingInfo {
        const route = self.building_read orelse return null;
        const info = moon_building.readInfo(route.arena, self.fs orelse return null, route.player_id) orelse return null;
        const slot = route.arena.create(BuildingInfo) catch return null;
        slot.* = info;
        return slot;
    }

    /// Same deferred-read contract as building_readBlk for the activity
    /// progress ledger. `activity_info` wins when a caller already holds the
    /// parsed save; otherwise the arena-owned read runs on first use.
    fn activityInfo(self: Ctx) ?*const @import("../../fs/ActivityProgressInfo.zig") {
        if (self.activity_info) |info| return info;
        const route = self.activity_read orelse return null;
        const fs = self.fs orelse return null;
        const info = activity_progress.read(route.arena, fs, route.player_id) catch return null;
        const slot = route.arena.create(@import("../../fs/ActivityProgressInfo.zig")) catch return null;
        slot.* = info;
        return slot;
    }

    fn livenessInfo(self: Ctx) ?*const @import("../../fs/LivenessInfo.zig") {
        if (self.liveness_info) |info| return info;
        const route = self.liveness_read orelse return null;
        const fs = self.fs orelse return null;
        const arena = route.arena;
        const life_util = @import("../../fs/file_util.zig");
        const path = std.fmt.allocPrint(arena, "player/{d}/{s}", .{ route.player_id, @import("../../fs/LivenessInfo.zig").data_path }) catch return null;
        const raw = fs.readFile(arena, path) catch return null;
        const data = raw orelse return null;
        const info = life_util.parseZon(@import("../../fs/LivenessInfo.zig"), arena, data, path) catch return null;
        const slot = arena.create(@import("../../fs/LivenessInfo.zig")) catch return null;
        slot.* = info;
        return slot;
    }

    fn gachaInfo(self: Ctx) ?*const @import("../../fs/GachaInfo.zig") {
        if (self.gacha_info) |info| return info;
        const route = self.gacha_read orelse return null;
        const fs = self.fs orelse return null;
        const arena = route.arena;
        const gacha_util = @import("../../fs/file_util.zig");
        const path = std.fmt.allocPrint(arena, "player/{d}/{s}", .{ route.player_id, @import("../../fs/GachaInfo.zig").data_path }) catch return null;
        const raw = fs.readFile(arena, path) catch return null;
        const data = raw orelse return null;
        const info = gacha_util.parseZon(@import("../../fs/GachaInfo.zig"), arena, data, path) catch return null;
        const slot = arena.create(@import("../../fs/GachaInfo.zig")) catch return null;
        slot.* = info;
        return slot;
    }
};

fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

fn compareInt(compare: []const u8, lhs: i64, rhs: i64) bool {
    return quest_vars.compareValues(compare, .{ .int = lhs }, .{ .int = rhs });
}

fn compareBool(compare: []const u8, actual: bool, expected: bool) bool {
    if (eql(compare, "Ne") or eql(compare, "NotEqual")) return actual != expected;
    return actual == expected;
}

fn satisfiedIf(ok: bool) Result {
    return if (ok) .satisfied else .pending;
}

fn hasInt(values: []const std.json.Value, wanted: i64) bool {
    for (values) |value| {
        if ((quest_vars.asInt(value) orelse continue) == wanted) return true;
    }
    return false;
}

fn entityIndex(ctx: Ctx, entity_id: i64) ?usize {
    const scene = ctx.scene orelse return null;
    const slice = scene.entities.slice();
    const configs = slice.items(.config);
    const ids = slice.items(.entity_id);
    const wanted = std.math.cast(i32, entity_id);
    for (configs, 0..) |cfg, i| {
        if (ids[i].net_id == entity_id) return i;
        if (wanted) |value| {
            if (cfg.config_id == value) return i;
        }
    }
    return null;
}

fn entityPosition(ctx: Ctx, entity_id: i64) ?[3]f32 {
    const scene = ctx.scene orelse return null;
    const index = entityIndex(ctx, entity_id) orelse return null;
    const slice = scene.entities.slice();
    const positions = slice.items(.position);
    if (positions[index]) |pos| return pos.location;
    return null;
}

fn transformPosition(cfg: anytype) ?[3]f32 {
    if (cfg.Transform.len < 1) return null;
    const position = cfg.Transform[0];
    var sx: f32 = 100.0;
    var sy: f32 = 100.0;
    var sz: f32 = 100.0;
    if (cfg.Transform.len >= 3) {
        const scale = cfg.Transform[2];
        if (scale.X != 0) sx = scale.X;
        if (scale.Y != 0) sy = scale.Y;
        if (scale.Z != 0) sz = scale.Z;
    }
    return .{ position.X / sx, position.Y / sy, position.Z / sz };
}

// A range entity can be asleep (InSleep) or belong to a later phase and thus
// never be in the scene when the reach-area step runs. The level config still
// holds its authored world position, which is the point the player must reach.
fn entityConfigPosition(ctx: Ctx, entity_id: i64) ?[3]f32 {
    const scene_id = ctx.scene_id;
    const map_id = if (scene_id != 0) quest_spawn.resolveMapId(ctx.assets, scene_id) else 0;
    const wanted = std.math.cast(i64, entity_id) orelse return null;
    // Assets.lec_by_map_entity stores the first blueprint-and-template-resolvable
    // row per (MapId, EntityId) key. It was verified to hold identical rows to
    // this scan's own first-match rule for all 237,847 level-entity rows, and this
    // runs per level-play candidate on every tick, so the index replaces the
    // linear walk over the whole table.
    const index = ctx.assets.lec_by_map_entity;
    if (scene_id != 0) {
        const row_index = index.get(.{ .map_id = map_id, .entity_id = wanted }) orelse return null;
        return transformPosition(ctx.assets.tables.level_entity_config.items[row_index]);
    }
    // scene_id == 0: the caller wants the first row across all maps, which the
    // per-map index cannot answer, so keep the full scan for that case only.
    for (ctx.assets.tables.level_entity_config.items) |cfg| {
        if (cfg.EntityId != wanted) continue;
        if (transformPosition(cfg)) |at| return at;
    }
    return null;
}

fn anyKilled(ctx: Ctx, entity_id: i64) bool {
    if (ctx.qc.isKilled(entity_id)) return true;
    if (ctx.sibling) |sib| {
        if (sib.isKilled(entity_id)) return true;
    }
    return false;
}

fn sharedInfoVarState(ctx: Ctx, entity_id: i64) []const u8 {
    if (ctx.qc.info.getEntityState(entity_id)) |state| return state;
    if (ctx.sibling) |sib| {
        if (sib.info.getEntityState(entity_id)) |state| return state;
    }
    return "";
}

fn liveStateMatches(ctx: Ctx, entity_id: i64, expected: []const u8) ?bool {
    const scene = ctx.scene orelse return null;
    const index = entityIndex(ctx, entity_id) orelse return null;
    const slice = scene.entities.slice();
    if (slice.items(.state_tag)[index]) |state| {
        if (state.state_tag_id != 0) {
            const expected_id = gameplay_tags.idFromName(&ctx.assets.tables.gameplay_tag_remap, expected) catch return null;
            return state.state_tag_id == expected_id or gameplay_tags.contains(
                &ctx.assets.tables.gameplay_tag_parent,
                state.state_tag_id,
                expected_id,
            );
        }
    }
    return null;
}

fn entityConfigDefaultState(ctx: Ctx, entity_id: i64) ?[]const u8 {
    if (ctx.scene_id == 0) return null;
    const map_id = quest_spawn.resolveMapId(ctx.assets, ctx.scene_id);
    const merged = quest_spawn.findMergedEntityConfig(ctx.assets, entity_id, map_id) orelse return null;
    if (merged.ComponentsData.EntityStateComponent) |state_comp| {
        if (state_comp.State) |state| {
            if (state.len != 0) return state;
        }
    }
    if (merged.ComponentsData.LiftComponent != null) return "关卡.电梯.停靠";
    return null;
}

fn entityStateMatches(ctx: Ctx, entity_id: i64, expected: []const u8) bool {
    const live = liveStateMatches(ctx, entity_id, expected);
    if (live) |matched| {
        if (matched) return true;
    }
    const saved = sharedInfoVarState(ctx, entity_id);
    if (saved.len != 0) return eql(saved, expected);
    if (entityConfigDefaultState(ctx, entity_id)) |state| return eql(state, expected);
    if (live) |matched| return matched;
    if (ctx.scene != null) {
        const expected_id = gameplay_tags.idFromName(&ctx.assets.tables.gameplay_tag_remap, expected) catch return false;
        if (entityGameplayTag(ctx, entity_id, expected_id)) |value| return value;
    }
    return false;
}

fn defaultLiftLocation(ctx: Ctx, entity_id: i64) ?i64 {
    if (ctx.scene_id != 0) {
        const map_id = quest_spawn.resolveMapId(ctx.assets, ctx.scene_id);
        if (quest_spawn.findMergedEntityConfig(ctx.assets, entity_id, map_id)) |merged| {
            if (merged.ComponentsData.LiftComponent) |lift| {
                if (lift.InitialFloor) |floor| {
                    if (floor > 0) return floor;
                }
                return 1;
            }
        }
    }
    // A few authored CompareLift targets are platform actors without a
    // LiftComponent row; the first stay position is the default floor.
    return 1;
}

// Local progression. All 37 MoraleArea chests are on map 8. At 8200 XP
// each they cover the full 300000 XP curve even without stronghold drops.
// Read existing save data only, so revisits and reconnects award no extra XP.
fn moraleLevel(ctx: Ctx) ?i32 {
    const world = ctx.world_comp orelse return null;
    if (ctx.inventory_comp == null) return null;
    var xp = @as(i64, itemCount(ctx, 47)) * 200 + @as(i64, itemCount(ctx, 48)) * 1000;
    for (ctx.assets.tables.morale_area.items) |area| {
        for (area.ExploreBox) |id| {
            if (world.isConsumed(8, id)) xp += 8200;
        }
    }
    var level: i32 = 1;
    for (ctx.assets.tables.morale_keep_level.items) |row| {
        if (row.Experience <= xp) level = @max(level, row.Level);
    }
    return level;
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

fn systemFunctionOpen(ctx: Ctx, system_id: i32) bool {
    const config = ctx.assets.tables.function_condition.getDataById(system_id) orelse return false;
    if (!config.IsOn) return false;
    if (config.OpenConditionId == 0) return true;
    // Reuse the same evaluator function_unlock.buildFlags uses; the components
    // it can't reach from here (echo/shop) simply don't appear in the condition
    // chain for a system-open gate, which is level/quest driven.
    const eval_ctx: condition_eval.Ctx = .{
        .assets = ctx.assets,
        .basic_comp = ctx.basic_comp,
        .inventory_comp = ctx.inventory_comp,
        .quest_comp = ctx.qc,
        .dungeon_comp = ctx.dungeon_comp,
        .world_comp = ctx.world_comp,
        .activity_info = ctx.activityInfo(),
        .map_comp = ctx.map_comp,
    };
    return condition_eval.evaluateGroup(eval_ctx, config.OpenConditionId);
}

fn worldConsumedEntity(ctx: Ctx, entity_id: i64) bool {
    const world = ctx.world_comp orelse return false;
    for (world.info.consumed) |entry| {
        if (entry.entity_id == entity_id) return true;
    }
    return false;
}

fn actionVarValue(ctx: Ctx, key: []const u8) ?i64 {
    if (ctx.qc.info.findVar(3, key, 0)) |entry| return entry.int_value;
    if (ctx.sibling) |sib| {
        if (sib.info.findVar(3, key, 0)) |entry| return entry.int_value;
    }
    return null;
}

pub fn levelPlayCompleted(ctx: Ctx, level_play_id: i32) bool {
    if (level_play_id <= 0) return false;
    if (ctx.qc.info.hasLevelPlay(level_play_id)) return true;
    if (ctx.sibling) |sib| {
        if (sib.info.hasLevelPlay(level_play_id)) return true;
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

fn clockParts(now_ms: i64) ?struct { hour: i64, minute: i64 } {
    if (now_ms <= 0) return null;
    const seconds = @divFloor(now_ms, 1000) + 8 * 3600;
    const day = @mod(seconds, 86400);
    return .{
        .hour = @divTrunc(day, 3600),
        .minute = @divTrunc(@mod(day, 3600), 60),
    };
}

fn minuteOfDay(hour: i64, minute: i64) i64 {
    return @mod(hour, 24) * 60 + @mod(minute, 60);
}

fn inTimeRange(now_min: i64, start_min: i64, end_min: i64) bool {
    if (start_min <= end_min) return now_min >= start_min and now_min <= end_min;
    return now_min >= start_min or now_min <= end_min;
}

fn groupResult(ctx: Ctx, group: std.json.Value) Result {
    const gtype = quest_vars.intField(group, "Type", 0);
    const conditions = quest_vars.asArray(quest_vars.field(group, "Conditions")) orelse return .satisfied;
    if (conditions.len == 0) return .satisfied;

    var satisfied: usize = 0;
    var pending: usize = 0;
    var unsupported: usize = 0;
    for (conditions) |cond| {
        switch (evalInner(ctx, cond)) {
            .satisfied => satisfied += 1,
            .pending => pending += 1,
            .unsupported => unsupported += 1,
        }
    }

    if (gtype == 1) {
        if (satisfied > 0) return .satisfied;
        if (pending > 0) return .pending;
        return .unsupported;
    }
    // Type 0 (and the single Type 2 example in 3.8 data) behaves as AND.
    if (unsupported == conditions.len) return .unsupported;
    if (satisfied == conditions.len) return .satisfied;
    return .pending;
}

// CheckClientConditionGroup: the scene client evaluates this group too, so a
// member the server cannot see (GameplayTag, preload state, client vehicle
// flags) keeps the whole group pending -- that half is the client's truth.
// Excluding client types lets the server decide the group exactly as the
// client's own half would, instead of stalling on any client-only member.
fn clientGroupResult(ctx: Ctx, group: std.json.Value) Result {
    const gtype = quest_vars.intField(group, "Type", 0);
    const conditions = quest_vars.asArray(quest_vars.field(group, "Conditions")) orelse return .satisfied;
    if (conditions.len == 0) return .satisfied;

    var satisfied: usize = 0;
    var pending: usize = 0;
    var unsupported: usize = 0;
    for (conditions) |cond| {
        const ctype = quest_vars.stringField(cond, "Type") orelse {
            unsupported += 1;
            continue;
        };
        if (clientOnlyCondition(ctype)) {
            pending += 1;
            continue;
        }
        switch (evalInner(ctx, cond)) {
            .satisfied => satisfied += 1,
            .pending => pending += 1,
            .unsupported => unsupported += 1,
        }
    }

    if (gtype == 1) {
        if (satisfied > 0) return .satisfied;
        if (pending > 0) return .pending;
        return .unsupported;
    }
    if (unsupported == conditions.len) return .unsupported;
    if (satisfied == conditions.len) return .satisfied;
    return .pending;
}

// Conditions whose truth only a client scene owns: none of these can be read
// from the server's scene or player state, so a CheckClientConditionGroup that
// contains them must stay pending instead of being satisfied on the server's
// half alone.
fn clientOnlyCondition(ctype: []const u8) bool {
    const names = [_][]const u8{
        "CheckGameplayTag",
        "CheckIsInRideFlyingCarGameplay",
        "CheckPreloadComplete",
        "CheckIsInDragActorPlay",
        "CheckIsInFrequencyManifest",
        // Sub-level load state lives in the client's Level Streaming
        // (LevelEventSwitchSubLevels -> SubLevelController.ChangeSubLevel).
        // 4.0 only adds SceneSubLevelsNotify 17495 (server->client): the client
        // never reports it, so the gateway cannot observe it. Any group holding
        // one member is already judged by the client half; treating this as
        // pending (not unsupported) lets a server-decidable sibling decide.
        "CheckSubLevelState",
    };
    for (names) |name| {
        if (eql(ctype, name)) return true;
    }
    return false;
}

fn evalReachArea(ctx: Ctx, cond: std.json.Value) Result {
    const pos = quest_vars.field(cond, "Pos");
    const x = quest_vars.asFloat(quest_vars.field(pos, "X")) orelse return .pending;
    const y = quest_vars.asFloat(quest_vars.field(pos, "Y")) orelse return .pending;
    const z = quest_vars.asFloat(quest_vars.field(pos, "Z")) orelse 0;
    const range = @max(quest_vars.asFloat(quest_vars.field(cond, "Range")) orelse 100.0, 1.0);
    const loc = ctx.player_pos orelse return .pending;

    // Some nodes carry Pos=(0,0,0) and point at the target through
    // RangeEntityId/RangeEntities instead. Area steps have no deadline in
    // quest_runner, so judging them against the origin would stall the
    // story forever; use the referenced entities' positions as the center.
    if (x == 0 and y == 0) {
        var ids: [8]i64 = undefined;
        var count: usize = 0;
        const single = quest_vars.intField(cond, "RangeEntityId", 0);
        if (single > 0) {
            ids[0] = single;
            count = 1;
        } else if (quest_vars.asArray(quest_vars.field(cond, "RangeEntities"))) |values| {
            for (values) |value| {
                const id = quest_vars.asInt(value) orelse continue;
                if (id <= 0 or count == ids.len) continue;
                ids[count] = id;
                count += 1;
            }
        }
        if (count > 0) {
            for (ids[0..count]) |id| {
                if (entityPosition(ctx, id)) |target| {
                    if (withinRange(ctx, target, range)) return .satisfied;
                } else if (entityConfigPosition(ctx, id)) |target| {
                    if (withinRange(ctx, target, range)) return .satisfied;
                } else return .pending;
            }
            return .pending;
        }
    }

    if (withinRangeAt(loc, x, y, z, range)) return .satisfied;
    return .pending;
}

fn withinRange(ctx: Ctx, at: [3]f32, range: f32) bool {
    const loc = ctx.player_pos orelse return false;
    return withinRangeAt(loc, at[0], at[1], at[2], range);
}

fn withinRangeAt(loc: [3]f32, x: f32, y: f32, z: f32, range: f32) bool {
    const dx = loc[0] - x;
    const dy = loc[1] - y;
    const dz = loc[2] - z;
    const limit = range * 1.5;
    const horiz = dx * dx + dy * dy;
    return horiz <= limit * limit or horiz + dz * dz <= limit * limit;
}

fn evalKill(ctx: Ctx, cond: std.json.Value) Result {
    if (quest_vars.asArray(quest_vars.field(cond, "ExistTargets"))) |targets| {
        for (targets) |target| {
            const id = quest_vars.asInt(target) orelse continue;
            if (!anyKilled(ctx, id)) return .pending;
        }
    }
    if (quest_vars.asArray(quest_vars.field(cond, "TargetsToAwake"))) |targets| {
        for (targets) |target| {
            const id = quest_vars.asInt(target) orelse continue;
            if (!anyKilled(ctx, id)) return .pending;
        }
    }
    return .satisfied;
}

fn evalCheckEntityState(ctx: Ctx, cond: std.json.Value) Result {
    const list = quest_vars.asArray(quest_vars.field(cond, "Conditions")) orelse return .unsupported;
    if (list.len == 0) return .satisfied;
    for (list) |item| {
        const entity_id = quest_vars.intField(item, "EntityId", 0);
        const state = quest_vars.stringField(item, "State") orelse continue;
        if (!entityStateMatches(ctx, entity_id, state)) return .pending;
    }
    return .satisfied;
}

fn evalCompareEntityState(ctx: Ctx, cond: std.json.Value) Result {
    const entity_id = quest_vars.intField(cond, "EntityId", 0);
    const state = quest_vars.stringField(cond, "State") orelse return .unsupported;
    const compare = quest_vars.stringField(cond, "Compare") orelse "Eq";
    const eq = entityStateMatches(ctx, entity_id, state);
    return satisfiedIf(if (eql(compare, "Ne") or eql(compare, "NotEqual")) !eq else eq);
}

// CheckElementalBoxState {Target:{Type:"Foundation", EntityId, State}} asks
// for the *core's* state, not the 底座 entity's own state tag: LevelEntityConfig
// seeds these 底座 as EntityStateComponent=封锁 while the core's authored
// InitState is 常态/激活 and quest steps move it to 完成 with
// ChangeElementalBoxState, and the predicate fires off the 完成 transition.
fn evalCheckElementalBoxState(ctx: Ctx, cond: std.json.Value) Result {
    const target = quest_vars.field(cond, "Target");
    const entity_id = quest_vars.intField(target, "EntityId", 0);
    const state = quest_vars.stringField(target, "State") orelse return .pending;
    const compare = quest_vars.stringField(target, "Compare") orelse
        quest_vars.stringField(cond, "Compare") orelse "Eq";
    const eq = coreStateMatches(ctx, entity_id, state);
    return satisfiedIf(if (eql(compare, "Ne") or eql(compare, "NotEqual")) !eq else eq);
}

// The 底座's current core state: live foundation first (its `state` is seeded
// from ElementalBoxDefine.InitState at spawn and rewritten by
// ChangeElementalBoxState / putBack), else the authored row for an entity the
// scene has not spawned.
fn coreStateMatches(ctx: Ctx, entity_id: i64, expected: []const u8) bool {
    if (ctx.scene) |scene| {
        if (entityIndex(ctx, entity_id)) |index| {
            const foundations = scene.entities.slice().items(.elemental_foundation);
            if (foundations[index]) |*f| {
                if (f.elemental_box_id != 0) return eql(f.state, expected);
                return false;
            }
        }
    }
    if (ctx.scene_id == 0) return false;
    const map_id = quest_spawn.resolveMapId(ctx.assets, ctx.scene_id);
    const merged = quest_spawn.findMergedEntityConfig(ctx.assets, entity_id, map_id) orelse return false;
    const foundation = merged.ComponentsData.ElementalBoxFoundationComponent orelse return false;
    const initial = foundation.InitialActiveElementalBoxId orelse return false;
    if (initial <= 0) return false;
    const row = ctx.assets.tables.elemental_box_define.getDataById(initial) orelse return false;
    return eql(row.InitState, expected);
}

// A "held" core is two different truths depending on the target: the local
// player's carried core lives on this connection, while a scene actor's own
// carried core lives on that actor's entity. An unspawned actor's core still
// sits in its 底座, which is the authored initial state, not an unknown.
fn evalCheckIsTargetHoldElementalBox(ctx: Ctx, cond: std.json.Value) Result {
    const target = quest_vars.field(cond, "Target");
    const target_type = quest_vars.stringField(target, "Type") orelse "Player";
    const want_held = quest_vars.boolField(cond, "IsHolding", true);
    const want_box = quest_vars.intField(cond, "ElementalBoxId", 0);
    const want_type = quest_vars.stringField(cond, "TargetElementalType") orelse "";

    if (eql(target_type, "Player")) {
        if (!ctx.self_is_player) return .unsupported;
        const info = playerCarriedInfo(ctx);
        var held = info != null;
        if (held and want_box > 0 and info.?.ElementalBoxId != want_box) held = false;
        if (held and want_type.len != 0 and !eql(info.?.ElementalType, want_type)) held = false;
        return satisfiedIf(if (want_held) held else !held);
    }

    const actor_id = quest_vars.intField(target, "EntityId", 0);
    const info = actorHeldInfo(ctx, actor_id);
    var held = info != null;
    if (held and want_box > 0 and info.?.ElementalBoxId != want_box) held = false;
    if (held and want_type.len != 0 and !eql(info.?.ElementalType, want_type)) held = false;
    return satisfiedIf(if (want_held) held else !held);
}

// The core this scene entity is carrying right now. A spawned 底座 with its
// own persisted foundation state is authoritative — including "empty" after a
// take-out, because the spawn seeds the state and a take-out keeps the type
// string. An entity the scene never spawned still carries its authored initial
// core, which is what the client renders for it too.
fn actorHeldInfo(ctx: Ctx, actor_id: i64) ?pb.FoundationCoreInfo {
    const scene = ctx.scene orelse return authoredCoreFromConfig(ctx, actor_id);
    const index = entityIndex(ctx, actor_id) orelse return authoredCoreFromConfig(ctx, actor_id);
    const foundations = scene.entities.slice().items(.elemental_foundation);
    if (foundations[index]) |*f| {
        if (f.elemental_box_id != 0 or f.elemental_type.len != 0) {
            if (f.elemental_box_id == 0) return null;
            return .{
                .SourceEntityId = f.source_entity_id,
                .ElementalBoxId = f.elemental_box_id,
                .State = f.state,
                .ElementalType = f.elemental_type,
                .Priority = f.priority,
                .EntityId = f.source_entity_id,
            };
        }
    }
    const holders = scene.entities.slice().items(.elemental_holder);
    if (holders[index]) |*holder| {
        return if (holder.box_id == 0) null else .{
            .SourceEntityId = std.math.cast(i32, actor_id) orelse 0,
            .ElementalBoxId = holder.box_id,
        };
    }
    return authoredCoreFromConfig(ctx, actor_id);
}

fn authoredCoreFromConfig(ctx: Ctx, actor_id: i64) ?pb.FoundationCoreInfo {
    if (ctx.scene_id == 0) return null;
    const map_id = quest_spawn.resolveMapId(ctx.assets, ctx.scene_id);
    const merged = quest_spawn.findMergedEntityConfig(ctx.assets, actor_id, map_id) orelse return null;
    const foundation = merged.ComponentsData.ElementalBoxFoundationComponent orelse return null;
    const initial = foundation.InitialActiveElementalBoxId orelse return null;
    if (initial <= 0) return null;
    const row = ctx.assets.tables.elemental_box_define.getDataById(initial) orelse return null;
    return .{
        .SourceEntityId = std.math.cast(i32, actor_id) orelse 0,
        .ElementalBoxId = initial,
        .ElementalType = row.ElementalType,
        .State = row.InitState,
        .Priority = row.Priority,
        .EntityId = std.math.cast(i32, actor_id) orelse 0,
    };
}

// CheckEntityHasSceneItemAttributeTag {CheckType, EntityId, Tags}. 3.8's
// LevelConditionCheckEntityHasSceneItemAttributeTag reads the same set the
// client keeps in AttributesIdsComponentPb: 0 = HasAllTag, 1 = HasAnyTag,
// 2 = !HasAnyTag. EntityId == -10000 means "the step's target entity".
fn evalCheckEntityHasSceneItemAttributeTag(ctx: Ctx, cond: std.json.Value) Result {
    var entity_id = quest_vars.intField(cond, "EntityId", 0);
    if (entity_id == -10000) entity_id = ctx.self_entity;
    if (entity_id <= 0) return .unsupported;
    const tags = quest_vars.asArray(quest_vars.field(cond, "Tags")) orelse return .unsupported;
    if (tags.len == 0) return .unsupported;

    const check_type = std.math.cast(u8, quest_vars.intField(cond, "CheckType", 0)) orelse 0;
    var present: usize = 0;
    var known: usize = 0;
    for (tags) |value| {
        const tag = std.math.cast(i32, quest_vars.asInt(value) orelse continue) orelse continue;
        if (tag == 0) continue;
        known += 1;
        if (sceneItemAttributeHas(ctx, entity_id, tag)) present += 1;
    }
    if (known == 0) return .unsupported;

    const satisfied = switch (check_type) {
        0 => present == known,
        1 => present > 0,
        2 => present == 0,
        else => return .unsupported,
    };
    return satisfiedIf(satisfied);
}

// The attribute set for one entity: the live scene component when the entity
// is spawned, otherwise its authored config. A never-spawned entity with no
// authored attribute ids has an empty set (that is the authored truth, not an
// unknown: the client renders it with no attribute tags either).
// Holding hands (3.8 / 4.0): the client's component 339 carries the truth,
// but the binding only exists after HoldHandRequest answered Success, so this
// relation is what the server has already allowed. `Target` names the subject:
// Player means this connection's own scene entity, Entity means EntityId.
fn evalCheckIsCharacterHoldingHands(ctx: Ctx, cond: std.json.Value) Result {
    const target = quest_vars.field(cond, "Target");
    const target_type = quest_vars.stringField(target, "Type") orelse "Player";
    var entity_id: i64 = if (ctx.self_is_player) ctx.self_entity else 0;
    if (eql(target_type, "Entity")) {
        entity_id = quest_vars.intField(target, "EntityId", 0);
    } else if (!eql(target_type, "Player")) {
        return .unsupported;
    }

    if (entity_id <= 0) {
        const scene = ctx.scene orelse return .pending;
        const own = PlayerEntityTemplates.findPlayerSceneEntity(@constCast(scene), ctx.qc.player_id) orelse return .pending;
        entity_id = own.net_id;
    } else {
        entity_id = netIdOf(ctx, entity_id);
    }

    const scene = ctx.scene orelse return .pending;
    const wanted = quest_vars.boolField(cond, "IsHoldingHands", true);
    return satisfiedIf(ctx.qc.isHoldingHands(scene.instance_id, entity_id) == wanted);
}

// The relation stores live net ids; a condition may name a config id instead.
fn netIdOf(ctx: Ctx, entity_id: i64) i64 {
    const scene = ctx.scene orelse return entity_id;
    const slice = scene.entities.slice();
    const ids = slice.items(.entity_id);
    const configs = slice.items(.config);
    const wanted = std.math.cast(i32, entity_id) orelse return entity_id;
    for (configs, 0..) |cfg, i| {
        if (cfg.config_id == wanted) return ids[i].net_id;
    }
    return entity_id;
}

fn sceneItemAttributeHas(ctx: Ctx, entity_id: i64, tag: i32) bool {
    if (ctx.scene) |scene| {
        if (entityIndex(ctx, entity_id)) |index| {
            const attrs = scene.entities.slice().items(.attribute_ids);
            if (attrs[index]) |*comp| return comp.has(tag);
        }
    }
    // Detail tags live in the gameplay tag table; an authored DefaultTags list
    // is on the SceneItemAttributeComponent itself.
    const map_id = quest_spawn.resolveMapId(ctx.assets, ctx.scene_id);
    const merged = quest_spawn.findMergedEntityConfig(ctx.assets, entity_id, map_id) orelse return false;
    const cfg = merged.ComponentsData.SceneItemAttributeComponent orelse return false;
    if (cfg.DefaultTags) |defaults| {
        for (defaults) |id| {
            if (id == tag) return true;
        }
    }
    return false;
}

// The core the local player is carrying, persisted in QuestInfo so a reconnect
// does not read an empty-handed player.
fn playerCarriedInfo(ctx: Ctx) ?pb.FoundationCoreInfo {
    if (ctx.qc.info.held_elemental_box_id == 0) return null;
    return .{
        .SourceEntityId = ctx.qc.info.held_elemental_source_id,
        .ElementalBoxId = ctx.qc.info.held_elemental_box_id,
        .ElementalType = ctx.qc.info.held_elemental_type,
        .State = ctx.qc.info.held_elemental_state,
        .Priority = ctx.qc.info.held_elemental_priority,
    };
}

fn evalCompareEntitySelfState(ctx: Ctx, cond: std.json.Value) Result {
    if (ctx.self_entity <= 0) return .pending;
    const state = quest_vars.stringField(cond, "State") orelse return .unsupported;
    const compare = quest_vars.stringField(cond, "Compare") orelse "Eq";
    const eq = entityStateMatches(ctx, ctx.self_entity, state);
    return satisfiedIf(if (eql(compare, "Ne") or eql(compare, "NotEqual")) !eq else eq);
}

fn evalListenEntitySelfEvent(ctx: Ctx, cond: std.json.Value) Result {
    const key = quest_vars.stringField(cond, "EventKey") orelse return .pending;
    if (key.len == 0) return .pending;
    var entity = ctx.self_entity;
    if (entity <= 0) entity = quest_vars.intField(cond, "EntityId", 0);
    if (entity <= 0) return .pending;
    const hash = std.hash.Wyhash.hash(0, key);
    if (quest_vars.boolField(cond, "ResetAfterConditionMet", false)) {
        return satisfiedIf(@constCast(ctx.qc).consumeEntityEvent(ctx.scene_id, entity, hash));
    }
    return satisfiedIf(ctx.qc.hasEntityEvent(ctx.scene_id, entity, hash));
}

fn evalCompareVar(ctx: Ctx, cond: std.json.Value) Result {
    const list = quest_vars.asArray(quest_vars.field(cond, "Conditions")) orelse return .unsupported;
    if (list.len == 0) return .satisfied;
    const required = quest_vars.intField(cond, "Count", 0);
    const store = ctx.store();
    var matches: usize = 0;
    for (list) |item| {
        const lhs = quest_vars.readVar(store, quest_vars.field(item, "Var1"));
        const rhs = quest_vars.readVar(store, quest_vars.field(item, "Var2"));
        const compare = quest_vars.stringField(item, "Compare") orelse "Eq";
        if (quest_vars.compareValues(compare, lhs, rhs)) matches += 1;
    }
    if (required > 0) return satisfiedIf(matches >= @as(usize, @intCast(required)));
    return satisfiedIf(matches == list.len);
}

fn evalCompareQuestState(ctx: Ctx, cond: std.json.Value) Result {
    const quest_id = quest_vars.intField(cond, "QuestId", 0);
    const compare = quest_vars.stringField(cond, "Compare") orelse "Eq";
    const wanted = quest_vars.intField(cond, "State", 0);
    const state: i64 = quest_vars.questState(ctx.assets, ctx.qc, ctx.sibling, @intCast(quest_id));
    return satisfiedIf(compareInt(compare, state, wanted));
}

fn evalCompareDungeonId(ctx: Ctx, cond: std.json.Value) Result {
    const dungeon_id = quest_vars.intField(cond, "DungeonId", 0);
    const compare = quest_vars.stringField(cond, "Compare") orelse "Eq";
    return satisfiedIf(compareInt(compare, ctx.scene_id, dungeon_id));
}

fn evalCheckEntitiesExist(ctx: Ctx, cond: std.json.Value) Result {
    const ids = quest_vars.asArray(quest_vars.field(cond, "EntityIds")) orelse return .unsupported;
    const want_exist = quest_vars.boolField(cond, "IsExist", true);
    if (ctx.scene == null) return .pending;
    var matched: usize = 0;
    for (ids) |value| {
        const id = quest_vars.asInt(value) orelse continue;
        if (entityIndex(ctx, id) != null) matched += 1;
    }
    if (want_exist) return satisfiedIf(matched == ids.len);
    return satisfiedIf(matched == 0);
}

fn evalCheckChildQuestFinished(ctx: Ctx, cond: std.json.Value) Result {
    const quest_id = std.math.cast(i32, quest_vars.intField(cond, "QuestId", 0)) orelse 0;
    const child_id = std.math.cast(i32, quest_vars.intField(cond, "ChildQuestId", 0)) orelse 0;
    const compare = quest_vars.stringField(cond, "Compare") orelse "Eq";
    const done = quest_vars.nodeFinished(ctx.assets, ctx.qc, ctx.sibling, quest_id, child_id);
    if (eql(compare, "Ne") or eql(compare, "NotEqual")) return satisfiedIf(!done);
    return satisfiedIf(done);
}

fn evalCheckDungeonFinish(ctx: Ctx, cond: std.json.Value) Result {
    const dungeon_id = std.math.cast(i32, quest_vars.intField(cond, "DungeonId", 0)) orelse 0;
    const want_finished = quest_vars.boolField(cond, "IsFinished", true);
    const dungeon_comp = ctx.dungeon_comp orelse return .pending;
    const count = DungeonInfo.getCount(dungeon_comp.info.finish_counts, dungeon_id);
    return satisfiedIf((count > 0) == want_finished);
}

// CheckDangoCultivationProgress {CheckType: CountDangoOverTargetLevel
// {Type, TargetNumber, TargetLevel}} asks whether at least TargetNumber
// DangoAbyss little roles have been trained to TargetLevel. That is the same
// question the Condition table spells as AbyssLittleRoleLevel {NeedNum, Level}
// — both read the Abyss activity ledger's per-role level group (5123) — so
// this branch delegates to the same counter instead of re-deriving it.
//
// The 221800001 (团子深渊) tree gates its whole middle section on it
// (node 20: 1 role @2, node 94: 3 @4, node 98: 5 @10). Without a branch here
// those nodes could never advance, which is one of the two locks on that tree.
fn evalCheckDangoCultivationProgress(ctx: Ctx, cond: std.json.Value) Result {
    const info = ctx.activity_info orelse return .pending;
    const check = quest_vars.field(cond, "CheckType");
    const h2 = @import("activity_heavy_h2.zig");
    const activity_id = h2.resolveActivityId(ctx.assets, 0, .Abyss);
    if (activity_id == 0) return .pending;
    // TargetLevel is the authored stair; a row that omits it can never be met.
    const need_level = std.math.cast(i32, quest_vars.intField(check, "TargetLevel", 0)) orelse return .pending;
    if (need_level <= 0) return .pending;
    const need_count = std.math.cast(i32, quest_vars.intField(check, "TargetNumber", 1)) orelse 1;
    const reached = h2.abyssRoleCountAtLeast(info.*, ctx.assets, activity_id, need_level);
    return satisfiedIf(reached >= @max(need_count, 1));
}

fn evalCheckLevelPlay(ctx: Ctx, cond: std.json.Value) Result {
    const ids = quest_vars.asArray(quest_vars.field(cond, "LevelPlayIds")) orelse return .unsupported;
    const required = quest_vars.intField(cond, "CompleteNumber", 1);
    var done: i64 = 0;
    for (ids) |value| {
        const id = std.math.cast(i32, quest_vars.asInt(value) orelse continue) orelse continue;
        if (levelPlayCompleted(ctx, id)) done += 1;
    }
    return satisfiedIf(done >= @max(required, 0));
}

// Authored State is ELevelPlayState{Close=0, Running=1, Complete=2}
// (3.8 js38 Game/World/EntityReadCode/Interface/ICondition.js). The client's
// LevelPlayModel.CheckLevelPlayState maps that enum onto the runtime
// PlayState union: authored Close holds when play state is undefined/0/1,
// Running when 2, Complete when 3. Comparing the authored number to the
// runtime number directly (0/2/3) read every authored Running as Close and
// every authored Complete as Running.
fn evalCheckLevelPlayState(ctx: Ctx, cond: std.json.Value) Result {
    const level_id = std.math.cast(i32, quest_vars.intField(cond, "LevelId", 0)) orelse 0;
    if (level_id <= 0) return .unsupported;
    const authored = std.math.cast(i32, quest_vars.intField(cond, "State", 0)) orelse return .unsupported;
    const compare = quest_vars.stringField(cond, "Compare") orelse "Eq";
    const finished = levelPlayFinished(ctx, level_id);
    const reached = finished or levelPlayClaimCount(ctx, level_id) > 0;
    const actual: i32 = if (finished) 3 else if (reached) 2 else 0;
    const equal = switch (authored) {
        0 => actual == 0 or actual == 1,
        1 => actual == 2,
        2 => actual == 3,
        else => return .unsupported,
    };
    return satisfiedIf(if (eql(compare, "Eq")) equal else !equal);
}

fn levelPlayFinished(ctx: Ctx, level_play_id: i32) bool {
    if (ctx.qc.info.hasLevelPlay(level_play_id)) return true;
    if (ctx.sibling) |sib| {
        if (sib.info.hasLevelPlay(level_play_id)) return true;
    }
    return false;
}

fn levelPlayClaimCount(ctx: Ctx, level_play_id: i32) i32 {
    const world = ctx.world_comp orelse return 0;
    const claim = world.info.findLevelPlayClaim(level_play_id) orelse return 0;
    return claim.claim_count;
}

fn evalCheckLevelPlayCompleteNumber(ctx: Ctx, cond: std.json.Value) Result {
    const level_id = std.math.cast(i32, quest_vars.intField(cond, "LevelId", 0)) orelse return .unsupported;
    const want = quest_vars.intField(cond, "Number", 1);
    const compare = quest_vars.stringField(cond, "Compare") orelse "Eq";
    const have: i64 = levelPlayClaimCount(ctx, level_id);
    const equal = have == want;
    return satisfiedIf(if (eql(compare, "Eq")) equal else !equal);
}

// CheckActivityState {ActivityId, Compare, ActivityState} mirrors the client's
// ActivityBaseData.GetActivityOpenStatus:
//   0 = unlocked and every PreShowGuideQuest finished (activity open)
//   1 = unlocked but a PreShowGuideQuest is incomplete (pre-guide card)
//   2 = not unlocked, yet PreOpenCondition passes (pre-open teaser)
//   3 = not unlocked (hidden)
// Every input is server-owned data (Activity table + the same condition
// groups login evaluates), so the tree condition can be judged here instead
// of falling through to .pending.
fn evalCheckActivityState(ctx: Ctx, cond: std.json.Value) Result {
    const activity_id = std.math.cast(i32, quest_vars.intField(cond, "ActivityId", 0)) orelse return .pending;
    if (activity_id <= 0) return .pending;
    const row = ctx.assets.tables.activity.getDataById(activity_id) orelse return .pending;
    const want = quest_vars.intField(cond, "ActivityState", 0);
    const compare = quest_vars.stringField(cond, "Compare") orelse "Eq";
    const status = activityOpenStatus(ctx, row);
    return satisfiedIf(compareInt(compare, status, want));
}

fn activityOpenStatus(ctx: Ctx, row: Assets.DataTables.Activity) i32 {
    const ce_ctx: condition_eval.Ctx = .{
        .assets = ctx.assets,
        .basic_comp = ctx.basic_comp,
        .inventory_comp = ctx.inventory_comp,
        .quest_comp = ctx.qc,
        .world_comp = ctx.world_comp,
        .dungeon_comp = ctx.dungeon_comp,
        .building_info = ctx.building_info,
        .activity_info = ctx.activityInfo(),
        .map_comp = ctx.map_comp,
        .now_ms = ctx.now_ms,
    };
    const is_unlock = if (row.PreConditionGroupId > 0)
        condition_eval.evaluateGroup(ce_ctx, row.PreConditionGroupId)
    else
        true;
    if (is_unlock) {
        for (row.PreShowGuideQuest) |quest_id| {
            if (ctx.qc.info.hasFinished(quest_id)) continue;
            if (ctx.sibling) |sib| {
                if (sib.info.hasFinished(quest_id)) continue;
            }
            return 1;
        }
        return 0;
    }
    const can_pre_open = row.PreOpenCondition > 0 and
        condition_eval.evaluateGroup(ce_ctx, row.PreOpenCondition);
    return if (can_pre_open) 2 else 3;
}

// CompleteCertainFishingEntrust{Id, Count}: 52 instances in 2.1's航海岛 main
// trees (880000034/880000036), all as ChildQuest gates. NodeTypeDefine has no
// entry for it, so the client builds a ServerAchieveChildQuestNode -- the
// client expects this verdict from the server. The completion record is
// ActivityProgressInfo{group 3108, key=entrust_id} > 0, written by
// fishingEntrustHandIn; it is read-only here, arena-owned per tick.
const fishing_entrust: i32 = 1; // pb.ActivityType.FishingActivity
const fishing_entrust_meta_group: i32 = 3108;
const fishing_entrust_activity_fallback: i32 = 103700001;

// RoleInfo.RoleType of the mecha suit role (the only MechaModel row, 90700009,
// binds RoleInfo 7101, whose RoleType is 7; no playable role shares it).
const mecha_role_type: u32 = 7;

fn evalCompleteCertainFishingEntrust(ctx: Ctx, cond: std.json.Value) Result {
    const entrust_id = std.math.cast(i32, quest_vars.intField(cond, "Id", 0)) orelse {
        return .pending;
    };
    if (entrust_id <= 0) return .pending;
    // Authoring uses Count:0 as "not yet done" (880000036_123: {1003:1, 1004:0}
    // auto-accepts 1004); any positive Count means "completed at least once",
    // because the save only keeps a nonzero completion flag.
    const want_positive = quest_vars.intField(cond, "Count", 0) > 0;
    const fs = ctx.fs orelse return .pending;
    const activity_id = fishingActivityId(ctx.assets);
    const info = activity_progress.read(ctx.alloc_arena, fs, ctx.qc.player_id) catch return .pending;
    const completed = ActivityProgressInfo.get(info, activity_id, fishing_entrust_meta_group, entrust_id, 0) > 0;
    return satisfiedIf(completed == want_positive);
}

fn fishingActivityId(assets: *const Assets) i32 {
    // Same resolution as activity_heavy_h1_logic.fishingActivityConfigId +
    // findActivityIdByType, inlined to keep this helper free of a helper-module
    // import cycle. The Activity table's only Type=1 row is 101, which is not in
    // the FishingActivity table, so the activity actually saved against is
    // 103700001 -- skipping that second step would read the wrong save rows.
    var requested: i32 = 0;
    for (assets.tables.activity.items) |cfg| {
        if (cfg.HideActivity) continue;
        if (cfg.Type == fishing_entrust) {
            requested = cfg.Id;
            break;
        }
    }
    if (requested <= 0) requested = fishing_entrust_activity_fallback;
    if (assets.tables.fishing_activity.getDataById(requested) != null) return requested;
    for (assets.tables.fishing_activity.items) |row| {
        return row.ActivityId;
    }
    return requested;
}

// Same shape as CheckItems but a single row: {Id, Compare, Count}. 10 instances
// in 2.1's航海岛 trees (880000038, 910700000), all against fishing_items ids
// (80121304/80121404/80121401/80120003) held in the normal inventory, so
// itemCount answers it directly.
fn evalCheckCertainFishingItemCount(ctx: Ctx, cond: std.json.Value) Result {
    const item_id = std.math.cast(i32, quest_vars.intField(cond, "Id", 0)) orelse return .pending;
    if (item_id <= 0) return .pending;
    const wanted = quest_vars.intField(cond, "Count", 0);
    const compare = quest_vars.stringField(cond, "Compare") orelse "Eq";
    return satisfiedIf(compareInt(compare, itemCount(ctx, item_id), wanted));
}

// CheckHonamiStoryActivateTalent{TalentId, IsActivated}: 17 instances, one of
// which gates StoryPlan quest 880000044 step 59 together with CheckDataLayer
// (a real server-driven step). The talent list lives in the Honami save
// (HonamiStoryState.talents), appended by activate_talent; loadState is
// already arena-owned and read-only, so a per-tick call writes nothing.
fn evalCheckHonamiStoryActivateTalent(ctx: Ctx, cond: std.json.Value) Result {
    const talent_id = std.math.cast(i32, quest_vars.intField(cond, "TalentId", 0)) orelse return .pending;
    if (talent_id <= 0) return .pending;
    const fs = ctx.fs orelse return .pending;
    const want = quest_vars.boolField(cond, "IsActivated", true);
    const state = honami_story.loadState(ctx.alloc_arena, fs, ctx.qc.player_id) catch return .pending;
    var activated = false;
    for (state.talents) |id| {
        if (id == talent_id) {
            activated = true;
            break;
        }
    }
    return satisfiedIf(activated == want);
}

fn evalCheckTargetBattleAttribute(ctx: Ctx, cond: std.json.Value) Result {
    const options = quest_vars.asArray(quest_vars.field(cond, "Option")) orelse return .unsupported;
    if (options.len == 0) return .satisfied;
    const required = quest_vars.intField(cond, "Count", 0);
    var matched: usize = 0;
    var pending: usize = 0;
    for (options) |option| {
        const inner = quest_vars.field(option, "Option");
        const attr_name = quest_vars.stringField(inner, "Type") orelse "Health";
        const min_value = quest_vars.asFloat(quest_vars.field(inner, "Min")) orelse 0;
        const max_value = quest_vars.asFloat(quest_vars.field(inner, "Max")) orelse 100;
        const entity_ids = quest_vars.asArray(quest_vars.field(option, "EntityIds")) orelse continue;
        var option_ok = false;
        var option_known = false;
        for (entity_ids) |value| {
            const id = quest_vars.asInt(value) orelse continue;
            const scene = ctx.scene orelse continue;
            const index = entityIndex(ctx, id) orelse continue;
            const slice = scene.entities.slice();
            const attrs = slice.items(.attribute);
            const attr_ptr = attrs[index] orelse continue;
            option_known = true;
            const value_now: f32 = if (eql(attr_name, "Health")) blk: {
                const life = attr_ptr.attributes[@intFromEnum(pb.EAttributeType.Life)].current;
                const max_life = attr_ptr.attributes[@intFromEnum(pb.EAttributeType.LifeMax)].current;
                break :blk if (max_life > 0) (@as(f32, @floatFromInt(life)) * 100.0) / @as(f32, @floatFromInt(max_life)) else 0;
            } else blk: {
                const current = attr_ptr.attributes[@intFromEnum(pb.EAttributeType.Atk)].current;
                break :blk @as(f32, @floatFromInt(current));
            };
            if (value_now >= min_value and value_now <= max_value) {
                option_ok = true;
                break;
            }
        }
        if (option_ok) {
            matched += 1;
        } else if (!option_known) {
            pending += 1;
        }
    }
    if (required > 0) {
        if (matched >= @as(usize, @intCast(required))) return .satisfied;
        return .pending;
    }
    if (matched == options.len) return .satisfied;
    if (pending == options.len) return .unsupported;
    return .pending;
}

fn evalTimer(ctx: Ctx, cond: std.json.Value) Result {
    const seconds = quest_vars.asFloat(quest_vars.field(cond, "Time")) orelse 1;
    const need_ms: i64 = @intFromFloat(@max(seconds, 0.0) * 1000.0);
    return satisfiedIf(ctx.step_elapsed_ms >= need_ms);
}

// WaitTime counts game-clock minutes, like ScheduleTime: TimeOfDay.Rate is
// expressed in ten-thousandths, so rate 600000 means 1 real second = 1 game
// minute and a "2 day" wait is 48 real minutes instead of 48 hours.
//
// The cap only breaks a stuck step: it sits past the requested wait (plus a
// margin), never short of it, so a normal wait keeps its authored pacing. The
// requested duration is capped too, because step_entered_ms is session state
// and a reconnect restarts the counter.
const waittime_fallback_ms: i64 = 10 * 60 * 1000;
const waittime_max_ms: i64 = 80 * 60 * 1000;
const waittime_margin_ms: i64 = 2 * 60 * 1000;

fn evalWaitTime(ctx: Ctx, cond: std.json.Value) Result {
    const days = quest_vars.intField(cond, "Days", 0);
    const hours = quest_vars.intField(cond, "Hours", 0);
    const minutes = quest_vars.intField(cond, "Minutes", 0);
    const seconds = quest_vars.intField(cond, "Seconds", 0);
    const need_game_min: i64 = days * 1440 + hours * 60 + minutes + @divTrunc(seconds, 60);
    const row = ctx.assets.tables.time_of_day.getDataById(1) orelse
        return satisfiedIf(ctx.step_elapsed_ms >= waittime_fallback_ms);
    // Mirror SceneInstance.MapTime.gameMinutes so both stay on one scale.
    const elapsed_game_min = @divTrunc(ctx.step_elapsed_ms * @as(i64, row.Rate), 60_000 * 10_000);
    if (elapsed_game_min >= need_game_min) return .satisfied;
    // One game minute is one real second at the shipped rate; the margin covers
    // the rate conversion and the tick granularity.
    const need_real_ms = need_game_min * 60 * 1000;
    const cap_ms = @min(need_real_ms + waittime_margin_ms, waittime_max_ms);
    return satisfiedIf(ctx.step_elapsed_ms >= cap_ms);
}

fn evalScheduleTime(ctx: Ctx, cond: std.json.Value) Result {
    const scene = ctx.scene orelse return .pending;
    const row = ctx.assets.tables.time_of_day.getDataById(1) orelse return .pending;
    const minutes = scene.instance.map_time.gameMinutes(ctx.real_ms, row.Rate);
    if (@divTrunc(minutes, 1440) < ctx.qc.schedule_day) return .pending;
    const now_min = @mod(minutes, 1440);
    const start = quest_vars.field(cond, "StartTime");
    const start_hour = quest_vars.intField(start, "Hour", 0);
    const start_minute = quest_vars.intField(start, "Minute", 0);
    const start_min = minuteOfDay(start_hour, start_minute);
    if (quest_vars.field(cond, "EndTime") != .null) {
        const end = quest_vars.field(cond, "EndTime");
        const end_min = minuteOfDay(quest_vars.intField(end, "Hour", 0), quest_vars.intField(end, "Minute", 0));
        return satisfiedIf(inTimeRange(now_min, start_min, end_min));
    }
    return satisfiedIf(now_min >= start_min);
}

fn evalHourToHour(ctx: Ctx, cond: std.json.Value) Result {
    const wall_ms = if (ctx.real_ms > 0) ctx.real_ms else ctx.now_ms;
    const now = clockParts(wall_ms) orelse return .pending;
    const now_min = minuteOfDay(now.hour, now.minute);
    const start = quest_vars.field(cond, "Start");
    const end = quest_vars.field(cond, "End");
    const start_min = minuteOfDay(quest_vars.intField(start, "Hour", 0), quest_vars.intField(start, "Min", 0));
    const end_min = minuteOfDay(quest_vars.intField(end, "Hour", 0), quest_vars.intField(end, "Min", 0));
    const inside = inTimeRange(now_min, start_min, end_min);
    const compare = quest_vars.stringField(cond, "Compare") orelse "Eq";
    return satisfiedIf(if (eql(compare, "Ne")) !inside else inside);
}

fn evalCompareTimePeriod(ctx: Ctx, cond: std.json.Value) Result {
    const wall_ms = if (ctx.real_ms > 0) ctx.real_ms else ctx.now_ms;
    const now = clockParts(wall_ms) orelse return .pending;
    const hour = now.hour;
    const period = quest_vars.stringField(cond, "TimePeriod") orelse return .unsupported;
    const is_night = hour >= 19 or hour < 6;
    const is_day = hour >= 6 and hour < 19;
    const actual = if (eql(period, "Night")) is_night else if (eql(period, "Day")) is_day else return .unsupported;
    const compare = quest_vars.stringField(cond, "Compare") orelse "Eq";
    return satisfiedIf(if (eql(compare, "Ne")) !actual else actual);
}

fn evalCheckPlayerGender(ctx: Ctx, cond: std.json.Value) Result {
    const gender = quest_vars.stringField(cond, "Gender") orelse return .unsupported;
    const sex = ctx.basic_comp.info.attributes.sex;
    const is_male = sex == 1;
    if (eql(gender, "男")) return satisfiedIf(is_male);
    if (eql(gender, "女")) return satisfiedIf(!is_male);
    return .unsupported;
}

fn evalFinishDungeon(ctx: Ctx, cond: std.json.Value) Result {
    const sub = quest_vars.field(cond, "Condition");
    const dungeon_id = std.math.cast(i32, quest_vars.intField(sub, "DungeonId", 0)) orelse 0;
    if (quest_vars.boolField(sub, "IsExitDungeon", false) and !outsideDungeon(ctx) and
        (dungeon_id <= 0 or ctx.scene_id == dungeon_id)) return .pending;
    const count = std.math.cast(i32, @max(quest_vars.intField(sub, "Count", 1), 1)) orelse 1;
    const dungeon_comp = ctx.dungeon_comp orelse return .pending;
    if (dungeon_id > 0) {
        return satisfiedIf(DungeonInfo.getCount(dungeon_comp.info.finish_counts, dungeon_id) >= count);
    }
    return .pending;
}

fn evalEnterDungeon(ctx: Ctx, cond: std.json.Value) Result {
    const enter = quest_vars.field(cond, "EnterType");
    const dtype = quest_vars.stringField(enter, "Type") orelse "DungeonId";
    if (eql(dtype, "DungeonSubType")) {
        const subtype = quest_vars.intField(enter, "DungeonSubType", 0);
        const row = ctx.assets.tables.instance_dungeon.getDataById(ctx.scene_id) orelse return .pending;
        return satisfiedIf(subtype > 0 and row.InstSubType == subtype);
    }
    if (!eql(dtype, "DungeonId")) return .pending;
    const dungeon_id = std.math.cast(i32, quest_vars.intField(enter, "DungeonId", 0)) orelse 0;
    if (dungeon_id <= 0) return .pending;
    return satisfiedIf(ctx.scene_id == dungeon_id);
}

fn evalLeaveDungeon(ctx: Ctx, cond: std.json.Value) Result {
    _ = cond;
    return satisfiedIf(outsideDungeon(ctx));
}

pub fn outsideDungeon(ctx: Ctx) bool {
    const row = ctx.assets.tables.instance_dungeon.getDataById(ctx.scene_id) orelse return false;
    return row.InstType == 1;
}

fn evalPreConditions(ctx: Ctx, cond: std.json.Value) Result {
    if (quest_vars.field(cond, "PreConditions") == .null) return .satisfied;
    return groupResult(ctx, quest_vars.field(cond, "PreConditions"));
}

fn evalInner(ctx: Ctx, cond: std.json.Value) Result {
    const ctype = quest_vars.stringField(cond, "Type") orelse return .unsupported;

    // The mirrored evaluators answer the same names for a bare condition
    // (eval -> evalMirrored) and for a grouped one (groupResult -> evalInner).
    // Both paths must agree or a step whose condition sits inside a
    // CheckConditionGroup can never advance while the identical bare condition
    // does. Dispatch through the same table instead of keeping two lists.
    if (evalMirrored(ctx, ctype, cond)) |result| return result;

    if (eql(ctype, "CheckPlayerMoraleLevelRange") or eql(ctype, "CheckDartLevelComplete")) return eval(ctx, cond);
    if (eql(ctype, "CheckIsTargetHoldElementalBox")) return evalCheckIsTargetHoldElementalBox(ctx, cond);
    if (eql(ctype, "CheckEntityHasSceneItemAttributeTag")) return evalCheckEntityHasSceneItemAttributeTag(ctx, cond);
    if (eql(ctype, "CheckIsCharacterHoldingHands")) return evalCheckIsCharacterHoldingHands(ctx, cond);
    if (eql(ctype, "CompareVar")) return evalCompareVar(ctx, cond);
    if (eql(ctype, "CompareQuestState")) return evalCompareQuestState(ctx, cond);
    if (eql(ctype, "CompareDungeonId")) return evalCompareDungeonId(ctx, cond);
    if (eql(ctype, "CompareEntityState")) return evalCompareEntityState(ctx, cond);
    if (eql(ctype, "CheckElementalBoxState")) return evalCheckElementalBoxState(ctx, cond);
    if (eql(ctype, "CompareEntitySelfState")) return evalCompareEntitySelfState(ctx, cond);
    if (eql(ctype, "ListenEntitySelfEvent")) return evalListenEntitySelfEvent(ctx, cond);
    if (eql(ctype, "CheckVehicleCondition")) return evalCheckVehicleCondition(ctx, cond);
    if (eql(ctype, "CheckActivityState")) return evalCheckActivityState(ctx, cond);
    if (eql(ctype, "CompleteCertainFishingEntrust")) return evalCompleteCertainFishingEntrust(ctx, cond);
    if (eql(ctype, "CheckCertainFishingItemCount")) return evalCheckCertainFishingItemCount(ctx, cond);
    if (eql(ctype, "CheckHonamiStoryActivateTalent")) return evalCheckHonamiStoryActivateTalent(ctx, cond);
    if (eql(ctype, "CheckMechState")) return evalCheckMechState(ctx, cond);
    if (eql(ctype, "CheckEntityState")) return evalCheckEntityState(ctx, cond);
    if (eql(ctype, "CheckCurrentRole")) return evalCheckCurrentRole(ctx, cond);
    if (eql(ctype, "CheckEntitesExist")) return evalCheckEntitiesExist(ctx, cond);
    if (eql(ctype, "CheckChildQuestFinished")) return evalCheckChildQuestFinished(ctx, cond);
    if (eql(ctype, "CheckDungeonFinish")) return evalCheckDungeonFinish(ctx, cond);
    if (eql(ctype, "HourToHour")) return evalHourToHour(ctx, cond);
    if (eql(ctype, "CompareTimePeriod")) return evalCompareTimePeriod(ctx, cond);
    if (eql(ctype, "CheckPlayerGender")) return evalCheckPlayerGender(ctx, cond);
    if (eql(ctype, "CheckConditionGroup")) return groupResult(ctx, quest_vars.field(cond, "Condition"));
    if (eql(ctype, "CheckInCombat")) {
        const scene = ctx.scene orelse return .pending;
        const want = quest_vars.boolField(cond, "InCombat", true);
        return satisfiedIf(scene.player_in_battle == want);
    }
    if (eql(ctype, "CheckTreasureBeenClaimed")) {
        const entity_id = quest_vars.intField(cond, "EntityId", 0);
        return satisfiedIf(worldConsumedEntity(ctx, entity_id));
    }
    if (eql(ctype, "CheckInRange") or eql(ctype, "CheckInRangeProperly")) {
        return evalCheckInRange(ctx, cond);
    }
    if (eql(ctype, "RangeSphere")) {
        const center = quest_vars.field(cond, "Center");
        const x = quest_vars.asFloat(quest_vars.field(center, "X")) orelse return .pending;
        const y = quest_vars.asFloat(quest_vars.field(center, "Y")) orelse return .pending;
        const z = quest_vars.asFloat(quest_vars.field(center, "Z")) orelse 0;
        const radius = @max(quest_vars.asFloat(quest_vars.field(cond, "Radius")) orelse 100.0, 1.0);
        const loc = ctx.player_pos orelse return .pending;
        const dx = loc[0] - x;
        const dy = loc[1] - y;
        const dz = loc[2] - z;
        return satisfiedIf(dx * dx + dy * dy + dz * dz <= radius * radius);
    }
    if (eql(ctype, "DungeonId")) {
        const dungeon_id = quest_vars.intField(cond, "DungeonId", 0);
        return satisfiedIf(ctx.scene_id == dungeon_id);
    }
    if (eql(ctype, "CheckDataLayer")) {
        const layer_id = quest_vars.intField(cond, "DataLayerId", 0);
        const want_loaded = quest_vars.boolField(cond, "IsLoad", true);
        var key_buf: [64]u8 = undefined;
        const key = std.fmt.bufPrint(&key_buf, "data_layer:{d}", .{layer_id}) catch return .pending;
        const state = actionVarValue(ctx, key) orelse return .pending;
        return satisfiedIf((state != 0) == want_loaded);
    }
    if (eql(ctype, "CompareLift")) {
        var entity_id = quest_vars.intField(cond, "EntityId", 0);
        if (entity_id <= 0 and quest_vars.boolField(cond, "IsSelf", false)) entity_id = ctx.self_entity;
        if (entity_id <= 0) return .pending;
        const location = quest_vars.intField(cond, "Location", 0);
        const compare = quest_vars.stringField(cond, "Compare") orelse "Eq";
        var key_buf: [64]u8 = undefined;
        const key = std.fmt.bufPrint(&key_buf, "lift:{d}", .{entity_id}) catch return .pending;
        const state = actionVarValue(ctx, key) orelse defaultLiftLocation(ctx, entity_id) orelse return .pending;
        return satisfiedIf(compareInt(compare, state, location));
    }
    if (eql(ctype, "CheckEntityGravityDirection")) {
        const dir = quest_vars.field(cond, "GravityDirection");
        if (eql(quest_vars.stringField(dir, "Type") orelse "", "WorldAxis")) {
            const axis = quest_vars.stringField(dir, "WorldAxis") orelse return .pending;
            return satisfiedIf(eql(axis, "NegativeZ"));
        }
        return .pending;
    }

    // Client-driven dynamic states (vehicles, motion, elemental boxes, buffs,
    // data layers on the client, ...) have no standalone server event source
    // in 3.8; the enclosing CheckConditionGroup stays pending and the step's
    // existing timeout fallback keeps the story moving.
    return .pending;
}

fn evalCheckCurrentRole(ctx: Ctx, cond: std.json.Value) Result {
    const role_id = quest_vars.intField(cond, "RoleId", 0);
    if (role_id <= 0) return .pending;
    const scene = ctx.scene orelse return .pending;
    const formation_index = std.math.cast(usize, scene.formation_info.cur_formation) orelse return .pending;
    if (formation_index >= scene.formation_info.formations.len) return .pending;
    const formation = scene.formation_info.formations[formation_index];
    const current_role = if (formation.cur_role != 0) formation.cur_role else blk: {
        for (formation.roles) |maybe_role| {
            const role = maybe_role orelse continue;
            break :blk role.role_id;
        }
        return .pending;
    };
    const compare = quest_vars.stringField(cond, "Compare") orelse "Eq";
    const matches = current_role == role_id;
    return satisfiedIf(if (eql(compare, "Ne") or eql(compare, "NotEqual")) !matches else matches);
}

// CheckTargetAttribute: the float-attribute sibling of
// CheckTargetBattleAttribute. All 4 authored rows ask the player's own team
// (Option.Type Player, Option AnyRole/Team) and compare a named attribute
// against a bound. The server mirrors team health through the controlled
// role's AttributeComponent (the same component LevelConditionCheckPlayer-
// Attribute reads), so the comparison is decidable once that entity exists.
fn evalCheckTargetAttribute(ctx: Ctx, cond: std.json.Value) Result {
    const option = quest_vars.field(cond, "Option");
    const target_type = quest_vars.stringField(option, "Type") orelse "";
    if (!eql(target_type, "Player")) return .unsupported;
    const attrs = quest_vars.asArray(quest_vars.field(option, "AttributeTypes")) orelse return .unsupported;
    if (attrs.len == 0) return .satisfied;
    const entity_id = controlledRoleEntityId(ctx) orelse return .pending;
    const scene = ctx.scene orelse return .pending;
    const index = entityIndex(ctx, entity_id) orelse return .pending;
    const attr_opt = scene.entities.slice().items(.attribute)[index] orelse return .pending;
    for (attrs) |item| {
        const name = quest_vars.stringField(item, "Type") orelse return .unsupported;
        const compare = quest_vars.stringField(item, "Compare") orelse "Ge";
        const want = quest_vars.asFloat(quest_vars.field(item, "Value")) orelse return .unsupported;
        const actual: f32 = blk: {
            if (eql(name, "Health")) {
                const life = attr_opt.attributes[@intFromEnum(pb.EAttributeType.Life)].current;
                const max_life = attr_opt.attributes[@intFromEnum(pb.EAttributeType.LifeMax)].current;
                // Authored Value is a percentage of max (Lt 50 / Lt 10 / Le 1).
                break :blk if (max_life > 0) (@as(f32, @floatFromInt(life)) * 100.0) / @as(f32, @floatFromInt(max_life)) else 0;
            }
            if (eql(name, "StabilityPoint")) {
                const tough = attr_opt.attributes[@intFromEnum(pb.EAttributeType.Tough)].current;
                break :blk @as(f32, @floatFromInt(tough));
            }
            return .unsupported;
        };
        if (!compareFloat(compare, actual, want)) return .pending;
    }
    return .satisfied;
}

fn compareFloat(compare: []const u8, actual: f32, want: f32) bool {
    if (eql(compare, "Lt")) return actual < want;
    if (eql(compare, "Le")) return actual <= want;
    if (eql(compare, "Gt")) return actual > want;
    if (eql(compare, "Ge")) return actual >= want;
    return actual == want;
}

fn controlledRoleEntityId(ctx: Ctx) ?i64 {
    const scene = ctx.scene orelse return null;
    const formation_index = std.math.cast(usize, scene.formation_info.cur_formation) orelse return null;
    if (formation_index >= scene.formation_info.formations.len) return null;
    const formation = scene.formation_info.formations[formation_index];
    for (formation.roles) |maybe_role| {
        const role = maybe_role orelse continue;
        if (role.role_id == formation.cur_role) return role.entity_id;
    }
    return if (formation.cur_role != 0) formation.cur_role else null;
}

// CheckMechState{Condition:{Type:"PlayerInMech",IsInMech}} and its
// SprintMove sibling: 79 authored gates (71 PlayerInMech, 8 SprintMove), all
// ChildQuest/route conditions. The controlled role's cur_role is a client
// CombatCommon mirror (combat_pushes.zig): the mecha suit is a RoleType=7
// role (the only MechaModel row binds 7101), so "is the controlled role a
// mecha role" is the server-side truth. SprintMove is pure client movement
// state and stays unsupported rather than guessed.
fn evalCheckMechState(ctx: Ctx, cond: std.json.Value) Result {
    const inner = quest_vars.field(cond, "Condition");
    const inner_type = quest_vars.stringField(inner, "Type") orelse return .unsupported;
    if (eql(inner_type, "SprintMove")) return .unsupported;
    if (!eql(inner_type, "PlayerInMech")) return .unsupported;
    const want = quest_vars.boolField(inner, "IsInMech", true);
    const scene = ctx.scene orelse return .pending;
    const formation_index = std.math.cast(usize, scene.formation_info.cur_formation) orelse return .pending;
    if (formation_index >= scene.formation_info.formations.len) return .pending;
    const current_role = scene.formation_info.formations[formation_index].cur_role;
    if (current_role == 0) return .pending;
    const is_mech = isMechaRole(ctx.assets, current_role);
    return satisfiedIf(is_mech == want);
}

fn isMechaRole(assets: *const Assets, role_id: i32) bool {
    const row = assets.tables.role_info.getDataById(role_id) orelse return false;
    return row.RoleType == mecha_role_type;
}

fn resolveTargetEntity(ctx: Ctx, entity_id: i64, detect_target: []const u8) ?i64 {
    if (eql(detect_target, "ControlledRole") or entity_id == 0) return controlledRoleEntityId(ctx);
    return entity_id;
}

pub fn entityGameplayTag(ctx: Ctx, entity_id: i64, tag_id: i64) ?bool {
    const scene = ctx.scene orelse return null;
    const index = entityIndex(ctx, entity_id) orelse return null;
    const slice = scene.entities.slice();
    if (slice.items(.tag)[index]) |*tag_comp| {
        if (tag_comp.hasTag(&ctx.assets.tables.gameplay_tag_parent, tag_id)) return true;
    }
    if (slice.items(.fsm)[index]) |*fsm| {
        for (fsm.tags) |tag| {
            if (tag.count > 0 and gameplay_tags.contains(&ctx.assets.tables.gameplay_tag_parent, tag.id, tag_id)) return true;
        }
    }
    if (slice.items(.state_tag)[index]) |*state_tag| {
        if (state_tag.state_tag_id != 0 and gameplay_tags.contains(&ctx.assets.tables.gameplay_tag_parent, state_tag.state_tag_id, tag_id)) return true;
    }
    return false;
}

fn evalTagCondition(ctx: Ctx, entity_id: i64, state_name: []const u8, compare: []const u8, missing_satisfies: bool) Result {
    if (state_name.len == 0) return .pending;
    if (ctx.scene == null) return .pending;
    const is_ne = eql(compare, "Ne") or eql(compare, "NotEqual");
    const tag_id = gameplay_tags.idFromName(&ctx.assets.tables.gameplay_tag_remap, state_name) catch return .pending;
    const present: ?bool = blk: {
        if (entityGameplayTag(ctx, entity_id, tag_id)) |value| break :blk value;
        if (eql(sharedInfoVarState(ctx, entity_id), state_name)) break :blk true;
        if (missing_satisfies) return .satisfied;
        break :blk null;
    };
    if (present) |value| return satisfiedIf(if (is_ne) !value else value);
    return if (is_ne) .satisfied else .pending;
}

fn evalDetectCombatState(ctx: Ctx, cond: std.json.Value) Result {
    const entity_id = quest_vars.intField(cond, "EntityId", 0);
    const state_name = quest_vars.stringField(cond, "State") orelse return .pending;
    const compare = quest_vars.stringField(cond, "Compare") orelse "Eq";
    const detect_target = quest_vars.stringField(cond, "DetectTarget") orelse "";
    if (ctx.scene == null) return .pending;
    const resolved = resolveTargetEntity(ctx, entity_id, detect_target) orelse
        return if (eql(compare, "Ne") or eql(compare, "NotEqual")) .satisfied else .pending;
    return evalTagCondition(ctx, resolved, state_name, compare, false);
}

fn evalDetectCombatState2(ctx: Ctx, cond: std.json.Value) Result {
    const conditions = quest_vars.asArray(quest_vars.field(cond, "Conditions")) orelse return .pending;
    if (conditions.len == 0) return .pending;
    if (ctx.scene == null) return .pending;
    // Count 0 means every condition; Count N>0 means at least N satisfied.
    const count_value = quest_vars.intField(cond, "Count", 0);
    const required: usize = if (count_value <= 0)
        conditions.len
    else
        @min(@as(usize, @intCast(count_value)), conditions.len);
    var satisfied_count: usize = 0;
    for (conditions) |item| {
        if (item != .object) continue;
        const state_name = quest_vars.stringField(item, "State") orelse continue;
        const compare = quest_vars.stringField(item, "Compare") orelse "Eq";
        const detect_target = quest_vars.stringField(item, "DetectTarget") orelse "";
        const entity_id = quest_vars.intField(item, "EntityId", 0);
        const resolved = resolveTargetEntity(ctx, entity_id, detect_target) orelse continue;
        if (evalTagCondition(ctx, resolved, state_name, compare, false) == .satisfied) satisfied_count += 1;
    }
    return satisfiedIf(satisfied_count >= required);
}

fn battleTagName(ctx: Ctx, config_id: i64) ?[]const u8 {
    const id = std.math.cast(i32, config_id) orelse return null;
    const row = ctx.assets.tables.battle_tag.getDataById(id) orelse return null;
    if (row.AddTag.len != 0) return row.AddTag;
    if (row.FinishTag.len != 0) return row.FinishTag;
    return null;
}

fn evalWaitBattleCondition(ctx: Ctx, cond: std.json.Value) Result {
    const options = quest_vars.asArray(quest_vars.field(cond, "Option")) orelse return .pending;
    if (options.len == 0) return .pending;
    if (ctx.scene == null) return .pending;
    const count_value = quest_vars.intField(cond, "Count", 0);
    const required: usize = if (count_value <= 0)
        options.len
    else
        @min(@as(usize, @intCast(count_value)), options.len);
    var satisfied_count: usize = 0;
    for (options) |item| {
        if (item != .object) continue;
        const option_type = quest_vars.stringField(item, "Type") orelse "BattleTag";
        if (!eql(option_type, "BattleTag")) continue;
        const tag_config_id = quest_vars.intField(item, "TagConfigId", 0);
        const state_name = battleTagName(ctx, tag_config_id) orelse continue;
        const entity_id = quest_vars.intField(item, "EntityId", 0);
        if (entity_id == 0) continue;
        // Client LevelEventCheckBattleState treats a missing target entity as success.
        if (evalTagCondition(ctx, entity_id, state_name, "Eq", true) == .satisfied) satisfied_count += 1;
    }
    return satisfiedIf(satisfied_count >= required);
}

fn evalInformationViewCheck(ctx: Ctx, cond: std.json.Value) Result {
    const view_id = std.math.cast(i32, quest_vars.intField(cond, "InformationViewId", 0)) orelse return .pending;
    if (view_id <= 0) return .pending;
    const world = ctx.world_comp orelse return .pending;
    return satisfiedIf(world.hasReadDisplay(view_id));
}

// CheckInRange: the authored RangeComponent.Shape (Sphere/Cylinder Radius) is
// the real footprint the client's RangeCheck uses, so judge the player against
// it. Only an entity carrying no range shape falls back to a point test.
fn evalCheckInRange(ctx: Ctx, cond: std.json.Value) Result {
    const targets = quest_vars.asArray(quest_vars.field(cond, "RangeEntities")) orelse return .pending;
    const want_in = quest_vars.boolField(cond, "InRange", true);
    const loc = ctx.player_pos orelse return .pending;
    var any_unknown = false;
    var inside_any = false;
    var outside_all = true;
    for (targets) |value| {
        const id = quest_vars.asInt(value) orelse continue;
        var in_range: bool = false;
        var known = false;
        if (rangeShapeReached(ctx, @intCast(id))) |r| {
            in_range = r;
            known = true;
        }
        if (!known) {
            const pos = entityPosition(ctx, id) orelse entityConfigPosition(ctx, id) orelse {
                any_unknown = true;
                continue;
            };
            const dx = loc[0] - pos[0];
            const dy = loc[1] - pos[1];
            const dz = loc[2] - pos[2];
            in_range = dx * dx + dy * dy + dz * dz <= 5000.0 * 5000.0;
        }
        if (in_range) {
            inside_any = true;
            outside_all = false;
        }
    }
    if (any_unknown and !inside_any) return .pending;
    return satisfiedIf(if (want_in) inside_any else outside_all);
}


// The client-side dynamic-state conditions. `evalSlot` reaches this for a bare
// condition (route gates included), while `evalInner` answers the same names for
// grouped conditions; both paths must agree or a gate can never advance.
fn evalMirrored(ctx: Ctx, ctype: []const u8, cond: std.json.Value) ?Result {
if (eql(ctype, "CheckIsTrackingCurrentQuest")) return evalTrackingCurrentQuest(ctx);
if (eql(ctype, "CheckPlayerPosition")) return evalPlayerPositionRange(ctx, cond);
if (eql(ctype, "CheckEntityPosition")) return evalEntityPositionRange(ctx, cond);
if (eql(ctype, "CheckDungeonHasSaveConfig")) return evalDungeonHasSaveConfig(ctx, cond);
if (eql(ctype, "CheckHonamiStoryEquipItem")) return evalHonamiHasItem(ctx, cond, false);
if (eql(ctype, "CheckHonamiStoryGetItem")) return evalHonamiHasItem(ctx, cond, true);
if (eql(ctype, "CheckNodeStatus") or eql(ctype, "CheckChildQuestStatus")) return evalNodeStatus(ctx, cond);
if (eql(ctype, "CompareFishingTechLevel")) return evalFishingTechLevel(ctx, cond);
if (eql(ctype, "CheckEntityLocked")) return evalEntityLocked(ctx, cond);
if (eql(ctype, "CheckTargetAttribute")) return evalCheckTargetAttribute(ctx, cond);
if (eql(ctype, "HasBuff")) {
    // Client: BaseCharacter's buff stack count > 0, mirrored here by the
    // player_buff:N flag AddBuffToPlayer already writes (quest_runner).
    const buff_id = quest_vars.intField(cond, "BuffId", 0);
    if (buff_id == 0) return .unsupported;
    var key_buf: [40]u8 = undefined;
    const key = std.fmt.bufPrint(&key_buf, "player_buff:{d}", .{buff_id}) catch return .pending;
    const state = actionVarValue(ctx, key) orelse 0;
    const has = state != 0;
    const want = !eql(quest_vars.stringField(cond, "Compare") orelse "Eq", "Ne");
    return satisfiedIf(has == want);
}
if (eql(ctype, "CheckEntityHasBuff")) {
    const target = quest_vars.field(cond, "Target");
    const target_type = quest_vars.stringField(target, "Type") orelse "";
    const buff_id = quest_vars.intField(cond, "BuffId", 0);
    const want = quest_vars.boolField(cond, "HasBuff", true);
    var key_buf: [96]u8 = undefined;
    const key: []const u8 = if (eql(target_type, "Player"))
        std.fmt.bufPrint(&key_buf, "player_buff:{d}", .{buff_id}) catch return .pending
    else blk: {
        const entity_id = quest_vars.intField(target, "MonsterEntityId", quest_vars.intField(target, "EntityId", 0));
        if (entity_id == 0) return .pending;
        break :blk std.fmt.bufPrint(&key_buf, "entity_buff:{d}:{d}", .{ entity_id, buff_id }) catch return .pending;
    };
    const state = actionVarValue(ctx, key) orelse return .pending;
    return satisfiedIf((state != 0) == want);
}
if (eql(ctype, "CheckDataLayer")) {
    const layer_id = quest_vars.intField(cond, "DataLayerId", 0);
    const want_loaded = quest_vars.boolField(cond, "IsLoad", true);
    var key_buf: [64]u8 = undefined;
    const key = std.fmt.bufPrint(&key_buf, "data_layer:{d}", .{layer_id}) catch return .pending;
    const state = actionVarValue(ctx, key) orelse return .pending;
    return satisfiedIf((state != 0) == want_loaded);
}
if (eql(ctype, "CompareLift")) {
    var entity_id = quest_vars.intField(cond, "EntityId", 0);
    if (entity_id <= 0 and quest_vars.boolField(cond, "IsSelf", false)) entity_id = ctx.self_entity;
    if (entity_id <= 0) return .pending;
    const location = quest_vars.intField(cond, "Location", 0);
    const compare = quest_vars.stringField(cond, "Compare") orelse "Eq";
    var key_buf: [64]u8 = undefined;
    const key = std.fmt.bufPrint(&key_buf, "lift:{d}", .{entity_id}) catch return .pending;
    const state = actionVarValue(ctx, key) orelse defaultLiftLocation(ctx, entity_id) orelse return .pending;
    return satisfiedIf(compareInt(compare, state, location));
}
if (eql(ctype, "CheckEntityGravityDirection")) {
    const dir = quest_vars.field(cond, "GravityDirection");
    if (eql(quest_vars.stringField(dir, "Type") orelse "", "WorldAxis")) {
        const axis = quest_vars.stringField(dir, "WorldAxis") orelse return .pending;
        return satisfiedIf(eql(axis, "NegativeZ"));
    }
    return .pending;
}
if (eql(ctype, "RangeSphere")) {
    const center = quest_vars.field(cond, "Center");
    const x = quest_vars.asFloat(quest_vars.field(center, "X")) orelse return .pending;
    const y = quest_vars.asFloat(quest_vars.field(center, "Y")) orelse return .pending;
    const z = quest_vars.asFloat(quest_vars.field(center, "Z")) orelse 0;
    const radius = @max(quest_vars.asFloat(quest_vars.field(cond, "Radius")) orelse 100.0, 1.0);
    const loc = ctx.player_pos orelse return .pending;
    const dx = loc[0] - x;
    const dy = loc[1] - y;
    const dz = loc[2] - z;
    return satisfiedIf(dx * dx + dy * dy + dz * dz <= radius * radius);
}
if (eql(ctype, "DungeonId")) {
    const dungeon_id = quest_vars.intField(cond, "DungeonId", 0);
    return satisfiedIf(ctx.scene_id == dungeon_id);
}
if (eql(ctype, "CheckInRange") or eql(ctype, "CheckInRangeProperly")) {
    return evalCheckInRange(ctx, cond);
}
if (eql(ctype, "CheckInCombat")) {
    const scene = ctx.scene orelse return .pending;
    const want = quest_vars.boolField(cond, "InCombat", true);
    return satisfiedIf(scene.player_in_battle == want);
}
if (eql(ctype, "CheckTreasureBeenClaimed")) {
    const entity_id = quest_vars.intField(cond, "EntityId", 0);
    return satisfiedIf(worldConsumedEntity(ctx, entity_id));
}
if (eql(ctype, "CheckEntitesExist")) return evalCheckEntitiesExist(ctx, cond);
if (eql(ctype, "CheckChildQuestFinished")) return evalCheckChildQuestFinished(ctx, cond);
if (eql(ctype, "CheckDungeonFinish")) return evalCheckDungeonFinish(ctx, cond);
if (eql(ctype, "CheckDangoCultivationProgress")) return evalCheckDangoCultivationProgress(ctx, cond);
if (eql(ctype, "HourToHour")) return evalHourToHour(ctx, cond);
if (eql(ctype, "CompareTimePeriod")) return evalCompareTimePeriod(ctx, cond);
if (eql(ctype, "CheckPlayerGender")) return evalCheckPlayerGender(ctx, cond);
if (eql(ctype, "CompareQuestState")) return evalCompareQuestState(ctx, cond);
if (eql(ctype, "CompareDungeonId")) return evalCompareDungeonId(ctx, cond);
if (eql(ctype, "CompareEntitySelfState")) return evalCompareEntitySelfState(ctx, cond);
if (eql(ctype, "ListenEntitySelfEvent")) return evalListenEntitySelfEvent(ctx, cond);
if (eql(ctype, "CheckMechState")) return evalCheckMechState(ctx, cond);
    if (eql(ctype, "NewTowerKillWaveInSeason")) return evalNewTowerKillWave(ctx, cond);
    if (eql(ctype, "CheckDailyCounter")) return evalDailyCounter(ctx, cond);
    if (eql(ctype, "RhythmRankReach")) return evalRhythmRankReach(ctx, cond);
    if (eql(ctype, "RoverRogueCondition")) return evalRoverRogueCondition(ctx, cond);
    if (eql(ctype, "SurvivorsLevelFinish")) return evalSurvivorsLevelFinish(ctx, cond);
    if (eql(ctype, "DangoBrawlPassChallenge")) return evalDangoBrawlPass(ctx, cond);
    if (eql(ctype, "GachaRuleGroupFinishCount")) return evalGachaRuleGroupFinish(ctx, cond);
    if (eql(ctype, "DiceGameStageClear")) return evalDiceStageClear(ctx, cond);
    if (eql(ctype, "PhantomBattleCompleteChallenge")) return evalPhantomChallenge(ctx, cond);
    return null;
}

/// CheckDailyCounter {CounterType, ExtraParam}: the server-side daily tally a
/// live-liveness task reads. CounterType 1..23 maps 1:1 onto LivenessInfo's
/// counters in declaration order; values past that name a counter this build
/// does not track yet, so they fail closed instead of silently passing.
fn evalDailyCounter(ctx: Ctx, cond: std.json.Value) Result {
    const counter_type = std.math.cast(i32, quest_vars.intField(cond, "CounterType", 0)) orelse return .unsupported;
    if (counter_type <= 0) return .unsupported;
    const info = ctx.livenessInfo() orelse return .pending;
    const value = dailyCounterValue(info.*, counter_type) orelse return .pending;
    const need: i32 = std.math.cast(i32, quest_vars.intField(cond, "NeedNum", 1)) orelse 1;
    return satisfiedIf(value >= @max(need, 1));
}

/// NewTowerKillWaveInSeason {SeasonId|Id, Difficulty}: total cleared waves
/// across one authored season (or one cycle, keyed by CycleId), optionally on
/// one difficulty. Per-level waves live in activity group 5188.
fn evalNewTowerKillWave(ctx: Ctx, cond: std.json.Value) Result {
    const info = ctx.activityInfo() orelse return .pending;
    var season = quest_vars.intField(cond, "SeasonId", 0);
    if (season == 0) season = quest_vars.intField(cond, "Id", 0);
    if (season == 0) return .unsupported;
    const difficulty = quest_vars.intField(cond, "Difficulty", 0);
    const h2 = @import("activity_heavy_h2.zig");
    const total = h2.newTowerKillWaveInSeason(ctx.assets, info.*, @intCast(season), @intCast(difficulty));
    const need = quest_vars.intField(cond, "NeedNum", 1);
    return satisfiedIf(total >= @max(need, 1));
}

/// DiceGameStageClear {ActivityId, InsId, NeedNum}: finishing the stage's
/// own dungeon instance is the clear proof.
fn evalDiceStageClear(ctx: Ctx, cond: std.json.Value) Result {
    const inst_id = std.math.cast(i32, quest_vars.intField(cond, "InsId", 0)) orelse return .unsupported;
    if (inst_id <= 0) return .unsupported;
    const comp = ctx.dungeon_comp orelse return .pending;
    const need = quest_vars.intField(cond, "NeedNum", 1);
    return satisfiedIf(DungeonInfo.getCount(comp.info.finish_counts, inst_id) >= @max(need, 1));
}

/// PhantomBattleCompleteChallenge {ActivityId, ChallengeId}: each
/// PhantomBattleChallenge row carries its own InstId.
fn evalPhantomChallenge(ctx: Ctx, cond: std.json.Value) Result {
    const challenge_id = std.math.cast(i32, quest_vars.intField(cond, "ChallengeId", 0)) orelse return .unsupported;
    if (challenge_id <= 0) return .unsupported;
    const comp = ctx.dungeon_comp orelse return .pending;
    for (ctx.assets.tables.phantom_battle_challenge.items) |row| {
        if (row.Id != challenge_id) continue;
        if (row.InstId <= 0) return .unsupported;
        return satisfiedIf(DungeonInfo.getCount(comp.info.finish_counts, row.InstId) > 0);
    }
    return .unsupported;
}

/// GachaRuleGroupFinishCount {GachaRuleGroup}: pulls already made on any
/// banner whose Gacha.RuleGroupId matches (Banner.total_pulls is cumulative
/// per banner), compared against NeedNum.
fn evalGachaRuleGroupFinish(ctx: Ctx, cond: std.json.Value) Result {
    const rule_group = quest_vars.intField(cond, "GachaRuleGroup", 0);
    if (rule_group <= 0) return .unsupported;
    const info = ctx.gachaInfo() orelse return .pending;
    var total: i64 = 0;
    for (ctx.assets.tables.gacha.items) |row| {
        if (row.RuleGroupId != rule_group) continue;
        for (info.banners) |banner| {
            if (banner.id == row.Id) total += banner.total_pulls;
        }
    }
    const need = quest_vars.intField(cond, "NeedNum", 1);
    return satisfiedIf(total >= @max(need, 1));
}

/// DangoBrawlPassChallenge {Id, NeedNum}: Id is a DangoBrawlChallenge row and
/// Id=0 means "any"; the passed ledger is activity group 5141.
fn evalDangoBrawlPass(ctx: Ctx, cond: std.json.Value) Result {
    const challenge_id = quest_vars.intField(cond, "Id", 0);
    const info = ctx.activityInfo() orelse return .pending;
    const h2 = @import("activity_heavy_h2.zig");
    const activity_id = h2.resolveActivityId(ctx.assets, 0, .DangoBrawl);
    if (activity_id == 0) return .unsupported;
    const need = quest_vars.intField(cond, "NeedNum", 1);
    if (challenge_id > 0) {
        const passed = simple_activity2.getValue(info.*, activity_id, h2.grp_db_challenge, @intCast(challenge_id)) > 0;
        return satisfiedIf(passed);
    }
    var matched: i64 = 0;
    for (ctx.assets.tables.dango_brawl_challenge.items) |row| {
        if (simple_activity2.getValue(info.*, activity_id, h2.grp_db_challenge, row.Id) > 0) matched += 1;
    }
    return satisfiedIf(matched >= @max(need, 1));
}

/// SurvivorsLevelFinish {Level, Result, ...}: SurvivorsLevel rows carry the
/// run's own InstId, so any finished count proves a played-through level.
/// Non-clear results and wave/count detail stay unsupported (never reported).
fn evalSurvivorsLevelFinish(ctx: Ctx, cond: std.json.Value) Result {
    const level_id = std.math.cast(i32, quest_vars.intField(cond, "Level", 0)) orelse return .unsupported;
    if (level_id <= 0) return .unsupported;
    const result = quest_vars.intField(cond, "Result", 1);
    if (result != 1) return .unsupported;
    const comp = ctx.dungeon_comp orelse return .pending;
    for (ctx.assets.tables.survivors_level.items) |row| {
        if (row.Id != level_id) continue;
        if (row.InstId <= 0) return .unsupported;
        return satisfiedIf(DungeonInfo.getCount(comp.info.finish_counts, row.InstId) > 0);
    }
    return .unsupported;
}

/// RoverRogueCondition {ActivityId, InsId}: RoverRogueIns.InstId is the
/// extraction dungeon itself, so any finished count proves the clear.
fn evalRoverRogueCondition(ctx: Ctx, cond: std.json.Value) Result {
    const inst_id = std.math.cast(i32, quest_vars.intField(cond, "InsId", 0)) orelse return .unsupported;
    if (inst_id <= 0) return .unsupported;
    const comp = ctx.dungeon_comp orelse return .pending;
    const cleared = DungeonInfo.getCount(comp.info.finish_counts, inst_id) > 0;
    return satisfiedIf(cleared);
}

/// RhythmRankReach {Id}: Id is RhythmSubLevel.Id and the client only asks
/// whether that sub level has any rating (GetSubLevelHasRank: XZg > 0).
/// RhythmSettleRequest's own Payload carries the rank; grp_ry_rank keeps it.
fn evalRhythmRankReach(ctx: Ctx, cond: std.json.Value) Result {
    const sub_level_id = std.math.cast(i32, quest_vars.intField(cond, "Id", 0)) orelse return .unsupported;
    if (sub_level_id <= 0) return .unsupported;
    const info = ctx.activityInfo() orelse return .pending;
    const h3 = @import("activity_heavy_h3.zig");
    const activity_id = h3.resolveActivityId(ctx.assets, 0, .Rhythm);
    if (activity_id == 0) return .unsupported;
    const rank = h3.rhythmSubLevelRankValue(info.*, activity_id, sub_level_id);
    return satisfiedIf(rank > 0);
}

fn dailyCounterValue(info: LivenessInfo, counter_type: i32) ?i32 {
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

/// CheckIsTrackingCurrentQuest: the client compares its own tracked quest id
/// against the tree it belongs to. The server persists that same id in
/// player/<id>/quest_ui_info (onQuestTraceRequest), so the condition is
/// decidable. A tracked id of 0 means "nothing tracked", never "this quest".
fn evalTrackingCurrentQuest(ctx: Ctx) Result {
    const fs = ctx.fs orelse return .pending;
    // A scratch arena bounds every allocation this read makes, including the
    // parsed QuestUiInfo copy, so the per-tick caller leaks nothing while the
    // own-arena path still costs one short-lived block per evaluation.
    var scratch_state = std.heap.ArenaAllocator.init(ctx.alloc_arena);
    defer scratch_state.deinit();
    const scratch = scratch_state.allocator();
    const track = @import("quest_track.zig").readTracked(scratch, scratch, fs, ctx.qc.player_id);
    var current_id: i32 = track orelse 0;
    if (current_id == 0) {
        const tree = std.math.cast(i32, ctx.tree_id) orelse return satisfiedIf(false);
        current_id = tree;
    }
    const matches = ctx.qc.info.current == current_id or
        (ctx.sibling != null and ctx.sibling.?.info.current == current_id);
    return satisfiedIf(matches);
}

/// CheckPlayerPosition: the authored Range is one of CircleRange / BoxRange /
/// Cylinder (3.8 UnionRange). CircleRange uses Radius, BoxRange Size
/// (full extents, rotated about Z by Rotator.Z), Cylinder height is half
/// either side. IsOnRange says which side the authored gate wants.
fn evalPlayerPositionRange(ctx: Ctx, cond: std.json.Value) Result {
    const loc = ctx.player_pos orelse return .pending;
    const range = quest_vars.field(cond, "Range");
    const rtype = quest_vars.stringField(range, "Type") orelse return .unsupported;
    const inside = rangeContains(range, rtype, loc) orelse return .unsupported;
    const want_on = quest_vars.boolField(cond, "IsOnRange", true);
    return satisfiedIf(inside == want_on);
}

/// CheckEntityPosition: same Range test, but the point is a live scene entity
/// rather than the player.
fn evalEntityPositionRange(ctx: Ctx, cond: std.json.Value) Result {
    const entity_id = quest_vars.intField(cond, "EntityId", 0);
    if (entity_id == 0) return .unsupported;
    const loc = entityPosition(ctx, entity_id) orelse entityConfigPosition(ctx, entity_id) orelse return .pending;
    const range = quest_vars.field(cond, "Range");
    const rtype = quest_vars.stringField(range, "Type") orelse return .unsupported;
    const inside = rangeContains(range, rtype, loc) orelse return .unsupported;
    const want_on = quest_vars.boolField(cond, "IsOnRange", true);
    return satisfiedIf(inside == want_on);
}

fn evalDungeonHasSaveConfig(ctx: Ctx, cond: std.json.Value) Result {
    const dungeon_id = std.math.cast(i32, quest_vars.intField(cond, "DungeonId", 0)) orelse return .unsupported;
    const wanted = quest_vars.boolField(cond, "IsHasSaveConfig", true);
    const row = ctx.assets.tables.instance_dungeon.getDataById(dungeon_id) orelse return .unsupported;
    // InstanceDungeon.SaveDays is what the client's FbCheckDungeonHasSaveConfig
    // reads as "this dungeon keeps a save"; a zero stays live-only.
    const has_save = row.SaveDays > 0;
    return satisfiedIf(has_save == wanted);
}

fn evalHonamiHasItem(ctx: Ctx, cond: std.json.Value, count_collection: bool) Result {
    const item_id = std.math.cast(i32, quest_vars.intField(cond, "ItemId", 0)) orelse return .unsupported;
    if (item_id <= 0) return .unsupported;
    const fs = ctx.fs orelse return .pending;
    const honami = @import("honami_story.zig");
    const state = honami.loadState(ctx.alloc_arena, fs, ctx.qc.player_id) catch return .pending;
    // The client checks the activity warehouse/equip rack; the save keeps every
    // held plugin item in bag_items, so possession is the same predicate.
    const need = @max(quest_vars.intField(cond, "Count", 1), 1);
    var have: i64 = 0;
    for (state.bag_items) |slot| {
        if (slot.item_id == item_id) have += 1;
    }
    if (count_collection) {
        // GetItem asks "has it ever been obtained"; collection counts every
        // distinct pick-up even after the item was consumed.
        for (state.collection) |entry| {
            if (entry.id == item_id) have += entry.count;
        }
    }
    return satisfiedIf(have > 0 and have >= need);
}

// CheckNodeStatus / CheckChildQuestStatus: both carry a NodeId and an
// EChildQuestNodeStatus (NotActive 0 / Enter 1 / EnterAction 2 / Progress 3 /
// Finished 4 / FinishAction 5 / Fail 6) and are authored inside the same tree
// they inspect. The server persists finished nodes in QuestInfo.node_history
// (and nodeFinished also covers "the machine moved past it") plus the step it
// is on, so Finished/FinishAction and NotActive are decidable. Enter/Progress
// need a live child state the save does not record, so they stay pending
// rather than being guessed from the fact that the step was entered.
fn evalNodeStatus(ctx: Ctx, cond: std.json.Value) Result {
    const node_id = std.math.cast(i32, quest_vars.intField(cond, "NodeId", 0)) orelse return .unsupported;
    const want = std.math.cast(i32, quest_vars.intField(cond, "Status", 0)) orelse return .unsupported;
    if (node_id <= 0) return .unsupported;
    // All 21 authored rows live in the tree that owns the inspecting node
    // (verified against the Key prefixes: every NodeId exists in the same tree).
    const tree_id = std.math.cast(i32, ctx.tree_id) orelse 0;
    if (tree_id <= 0) return .pending;
    const finished = quest_vars.nodeFinished(ctx.assets, ctx.qc, ctx.sibling, tree_id, node_id);
    const running = nodeIsCurrent(ctx.assets, ctx.qc, tree_id, node_id) or
        (ctx.sibling != null and nodeIsCurrent(ctx.assets, ctx.sibling.?, tree_id, node_id));
    const decided: ?bool = switch (want) {
        4, 5 => finished,
        // Enter/Progress hold only while the node is live: a node already in
        // the history can no longer be Entering or Progressing.
        1, 2, 3 => if (finished) false else if (running) true else null,
        0 => if (finished or running) false else null,
        6 => false,
        else => return .unsupported,
    };
    const value = decided orelse return .pending;
    return satisfiedIf(value);
}

fn nodeIsCurrent(assets: *const Assets, qc: *const PlayerQuestComponent, tree_id: i32, node_id: i32) bool {
    if (qc.info.current != tree_id) return false;
    const quest = assets.story.get(tree_id) orelse return false;
    // info.step is a direct index into quest.steps (nextStoryStep increments it,
    // currentStep indexes with it), so the node at that index is the live step.
    const index = std.math.cast(usize, qc.info.step) orelse return false;
    if (index >= quest.steps.len) return false;
    return quest.steps[index].node == node_id;
}



fn evalFishingTechLevel(ctx: Ctx, cond: std.json.Value) Result {
    const tech_id = std.math.cast(i32, quest_vars.intField(cond, "TechId", 0)) orelse return .unsupported;
    const compare = quest_vars.stringField(cond, "Compare") orelse "Ge";
    const want = quest_vars.intField(cond, "TechLevel", 1);
    if (tech_id <= 0) return .unsupported;
    const fs = ctx.fs orelse return .pending;
    const activity = @import("activity_heavy_h1_logic.zig");
    const simple = @import("simple_activity2.zig");
    // Same source the fishing tech level-up path writes: activity 103700001,
    // group 3104, key = tech id. A node whose PreNode is 0 starts at level 1,
    // which is the effective level before any upgrade was bought.
    const act_id = activity.fishingActivityForCondition(ctx.assets);
    const info = simple.loadInfo(fs, ctx.alloc_arena, ctx.qc.player_id);
    const stored: i64 = simple.getValue(info, act_id, activity.group_tech_level, tech_id);
    const is_root = if (ctx.assets.tables.fishing_tech.getDataById(tech_id)) |row| row.PreNode == 0 else false;
    const level: i64 = if (stored > 0) stored else if (is_root) 1 else 0;
    return satisfiedIf(compareInt(compare, level, want));
}

// CheckEntityLocked: the client tests the entity's BaseTagComponent for the
// authored "locked" gameplay tag (-662723379). The server's scene entities
// carry the same tag set (entityGameplayTag reads tags/fsm/state_tag), so an
// all-entities-matching list is decidable; a missing entity or an unknown tag
// stays pending rather than guessing.
fn evalEntityLocked(ctx: Ctx, cond: std.json.Value) Result {
    const ids = quest_vars.asArray(quest_vars.field(cond, "Entities")) orelse return .unsupported;
    if (ids.len == 0) return .satisfied;
    const want_locked = quest_vars.boolField(cond, "IsLocked", true);
    const locked_tag: i64 = -662723379;
    for (ids) |value| {
        const id = quest_vars.asInt(value) orelse return .unsupported;
        const locked = entityGameplayTag(ctx, id, locked_tag) orelse return .pending;
        if (locked != want_locked) return satisfiedIf(false);
    }
    return satisfiedIf(true);
}

fn rangeContains(range: std.json.Value, rtype: []const u8, point: [3]f32) ?bool {
    const pos = quest_vars.field(range, "Pos");
    const px = quest_vars.asFloat(quest_vars.field(pos, "X")) orelse return null;
    const py = quest_vars.asFloat(quest_vars.field(pos, "Y")) orelse return null;
    const pz = quest_vars.asFloat(quest_vars.field(pos, "Z")) orelse 0;
    const dx = point[0] - px;
    const dy = point[1] - py;
    const dz = point[2] - pz;
    if (eql(rtype, "CircleRange")) {
        const radius = @max(quest_vars.asFloat(quest_vars.field(range, "Radius")) orelse 100.0, 1.0);
        // Ground-plane circle: UE Z is height, so a 2-D X/Y test.
        return dx * dx + dy * dy <= radius * radius;
    }
    if (eql(rtype, "BoxRange")) {
        const size = quest_vars.field(range, "Size");
        const sx = @max(quest_vars.asFloat(quest_vars.field(size, "X")) orelse 100.0, 1.0);
        const sy = @max(quest_vars.asFloat(quest_vars.field(size, "Y")) orelse 100.0, 1.0);
        const sz = @max(quest_vars.asFloat(quest_vars.field(size, "Z")) orelse 100.0, 1.0);
        var lx = dx;
        var ly = dy;
        const rot = quest_vars.field(range, "Rotator");
        const deg = quest_vars.asFloat(quest_vars.field(rot, "Z")) orelse 0.0;
        if (deg != 0) {
            const rad = deg * std.math.pi / 180.0;
            const c = @cos(rad);
            const s = @sin(rad);
            lx = dx * c + dy * s;
            ly = -dx * s + dy * c;
        }
        return @abs(lx) <= sx / 2 and @abs(ly) <= sy / 2 and @abs(dz) <= sz / 2;
    }
    if (eql(rtype, "Cylinder")) {
        const radius = @max(quest_vars.asFloat(quest_vars.field(range, "Radius")) orelse 100.0, 1.0);
        const height = quest_vars.asFloat(quest_vars.field(range, "Height")) orelse 200.0;
        const bottom = quest_vars.asFloat(quest_vars.field(range, "Bottom")) orelse 0.0;
        return dx * dx + dy * dy <= radius * radius and dz >= bottom and dz <= bottom + height;
    }
    return null;
}

pub fn evalSlot(ctx: Ctx, cond: std.json.Value) Result {
    if (cond != .object) return .unsupported;
    if (clientOnlyCondition(quest_vars.stringField(cond, "Type") orelse "")) return .pending;
    if (quest_vars.asArray(quest_vars.field(cond, "Conditions")) != null) {
        return groupResult(ctx, cond);
    }
    return eval(ctx, cond);
}

pub fn eval(ctx: Ctx, cond: std.json.Value) Result {
    if (cond != .object) return .unsupported;
    const ctype = quest_vars.stringField(cond, "Type") orelse return .unsupported;

    if (eql(ctype, "ReachArea")) {
        if (evalPreConditions(ctx, cond) != .satisfied) return .pending;
        return evalReachArea(ctx, cond);
    }
    if (eql(ctype, "Kill")) return evalKill(ctx, cond);
    if (eql(ctype, "DoInteract")) return satisfiedIf(ctx.step_interacted);
    if (eql(ctype, "PlayFlow")) return .pending;
    if (eql(ctype, "Timer")) return evalTimer(ctx, cond);
    if (eql(ctype, "WaitTime")) return evalWaitTime(ctx, cond);
    if (eql(ctype, "ScheduleTime")) return evalScheduleTime(ctx, cond);
    if (eql(ctype, "FinishDungeon")) return evalFinishDungeon(ctx, cond);
    if (eql(ctype, "EnterDungeon")) return evalEnterDungeon(ctx, cond);
    if (eql(ctype, "LeaveDungeon")) return evalLeaveDungeon(ctx, cond);
    if (eql(ctype, "CheckEntityState")) return evalCheckEntityState(ctx, cond);
    if (eql(ctype, "CompareEntityState")) return evalCompareEntityState(ctx, cond);
    if (eql(ctype, "CheckElementalBoxState")) return evalCheckElementalBoxState(ctx, cond);
    if (eql(ctype, "CheckCurrentRole")) return evalCheckCurrentRole(ctx, cond);
    if (eql(ctype, "CheckConditionGroup")) return groupResult(ctx, quest_vars.field(cond, "Condition"));
    if (eql(ctype, "CheckIsTargetHoldElementalBox")) return evalCheckIsTargetHoldElementalBox(ctx, cond);
    if (eql(ctype, "CheckEntityHasSceneItemAttributeTag")) return evalCheckEntityHasSceneItemAttributeTag(ctx, cond);
    if (eql(ctype, "CheckIsCharacterHoldingHands")) return evalCheckIsCharacterHoldingHands(ctx, cond);
    if (eql(ctype, "CheckClientConditionGroup")) {
        // The wrapper only says the client also evaluates the same group; a
        // group made solely of server-decidable members must still decide here
        // or a route gate reading it would wait forever (683000001 etc.).
        return clientGroupResult(ctx, quest_vars.field(cond, "Condition"));
    }
    if (eql(ctype, "CheckLevelPlay")) return evalCheckLevelPlay(ctx, cond);
    if (eql(ctype, "CheckLevelPlayState")) return evalCheckLevelPlayState(ctx, cond);
    if (eql(ctype, "CheckLevelPlayCompleteNumber")) return evalCheckLevelPlayCompleteNumber(ctx, cond);
    if (eql(ctype, "CompareVar")) return evalCompareVar(ctx, cond);
    if (eql(ctype, "CheckTargetBattleAttribute")) return evalCheckTargetBattleAttribute(ctx, cond);
    if (eql(ctype, "CheckItems")) {
        const items = quest_vars.asArray(quest_vars.field(cond, "Items")) orelse return .unsupported;
        const compare = quest_vars.stringField(cond, "Compare") orelse "Eq";
        for (items) |value| {
            if (value != .object) continue;
            const item_id_raw = quest_vars.intField(value, "ItemId", 0);
            const wanted = quest_vars.intField(value, "Count", 0);
            if (item_id_raw <= 0) continue;
            const item_id = std.math.cast(i32, item_id_raw) orelse continue;
            if (!compareInt(compare, itemCount(ctx, item_id), wanted)) return .pending;
        }
        return .satisfied;
    }
    if (eql(ctype, "CheckCertainFishingItemCount")) return evalCheckCertainFishingItemCount(ctx, cond);
    if (eql(ctype, "HandInItems")) return satisfiedIf(ctx.step_interacted);
    // evalSlot falls through to this dispatcher for every single condition, and
    // route gates (DungeonRoutes + StoryPlan FinishDungeon) are judged here, so
    // the client-state conditions that only `evalInner` used to answer must be
    // reachable too. They live in evalMirrored so their many format buffers
    // cannot inflate this dispatcher's stack frame.
    if (evalMirrored(ctx, ctype, cond)) |result| return result;
    if (eql(ctype, "AwakeAndLoadEntity")) {
        const ids = quest_vars.asArray(quest_vars.field(cond, "EntityIds")) orelse return .unsupported;
        if (ctx.scene == null) return .pending;
        for (ids) |value| {
            const id = quest_vars.asInt(value) orelse continue;
            if (entityIndex(ctx, id) == null) return .pending;
        }
        return .satisfied;
    }
    if (eql(ctype, "ProgramSpecialProcess")) {
        const process = quest_vars.field(cond, "SpecialProcess");
        const ptype = quest_vars.stringField(process, "Type") orelse "";
        // Both authored kinds are presentation only: LowMemorySceneSwitch swaps
        // the loading background, DisableURO turns off Update Rate Optimization
        // for a few entities. Status never gates play, so the server answers them.
        if (eql(ptype, "LowMemorySceneSwitch") or eql(ptype, "DisableURO")) return .satisfied;
        return .pending;
    }
    if (eql(ctype, "UseSkill")) {
        if (evalPreConditions(ctx, cond) != .satisfied) return .pending;
        return .pending;
    }
    // The tutorial gates on the character already owning a skill
    // (GetSkill{SkillType:"NormalSkill", SkillId:N}). Nothing in the save
    // records "learned skills" — the client reads them off the live character —
    // but CommonSkillPreload marks the ones every character carries from
    // creation (IsCommon=true: 100001 move, 200001 vision shift, 210004 scan).
    // Those are unconditionally held, so the step passes; any other id stays
    // pending rather than being guessed.
    if (eql(ctype, "GetSkill")) {
        const skill_id = quest_vars.intField(cond, "SkillId", 0);
        if (skill_id <= 0) return .unsupported;
        const wanted = std.math.cast(i32, skill_id) orelse return .unsupported;
        const row = ctx.assets.tables.common_skill_preload.getDataById(wanted) orelse return .pending;
        return satisfiedIf(row.IsCommon);
    }
    if (eql(ctype, "MonsterCreator")) return .pending;
    // Possession conditions were the last server-decidable types still falling
    // to .unsupported, so a step that only waits for them hard-stuck even when
    // the bag already met it (mainline 150000000 step3 GetItem{71260002}). The
    // client's ItemCheck compares each Items[].ItemId count against Count.
    if (eql(ctype, "GetItem")) {
        const items = quest_vars.asArray(quest_vars.field(cond, "Items")) orelse return .unsupported;
        for (items) |value| {
            if (value != .object) continue;
            const item_id_raw = quest_vars.intField(value, "ItemId", 0);
            const need = quest_vars.intField(value, "Count", 1);
            if (item_id_raw <= 0) continue;
            const item_id = std.math.cast(i32, item_id_raw) orelse continue;
            const need_i32: i32 = std.math.cast(i32, @max(need, 0)) orelse std.math.maxInt(i32);
            if (itemCount(ctx, item_id) < need_i32) return .pending;
        }
        return .satisfied;
    }
    if (eql(ctype, "CheckItems")) {
        const items = quest_vars.asArray(quest_vars.field(cond, "Items")) orelse return .unsupported;
        const compare = quest_vars.stringField(cond, "Compare") orelse "Eq";
        for (items) |value| {
            if (value != .object) continue;
            const item_id_raw = quest_vars.intField(value, "ItemId", 0);
            const wanted = quest_vars.intField(value, "Count", 0);
            if (item_id_raw <= 0) continue;
            const item_id = std.math.cast(i32, item_id_raw) orelse continue;
            if (!compareInt(compare, itemCount(ctx, item_id), wanted)) return .pending;
        }
        return .satisfied;
    }
    if (eql(ctype, "CheckCertainFishingItemCount")) return evalCheckCertainFishingItemCount(ctx, cond);
    if (eql(ctype, "CheckHonamiStoryActivateTalent")) return evalCheckHonamiStoryActivateTalent(ctx, cond);
    if (eql(ctype, "CheckMechState")) return evalCheckMechState(ctx, cond);
    if (eql(ctype, "CompareExploreLevel")) {
        // Same player-level ladder the client's LevelCondictionCheckExploreLevel
        // reads (FunctionModel.GetPlayerLevel), not the world level.
        const level = quest_vars.intField(cond, "Level", 0);
        const compare = quest_vars.stringField(cond, "Compare") orelse "Ge";
        return satisfiedIf(compareInt(compare, ctx.basic_comp.info.attributes.level, level));
    }
    if (eql(ctype, "CheckSystemFunction")) {
        const system_id = std.math.cast(i32, quest_vars.intField(cond, "SystemId", 0)) orelse return .unsupported;
        const compare = quest_vars.stringField(cond, "Compare") orelse "Eq";
        // Read the same source function_unlock.buildFlags uses (IsOn + its
        // OpenConditionId), not the login roster that blanket-sends Flag=2.
        const open = systemFunctionOpen(ctx, system_id);
        return satisfiedIf(compareBool(compare, open, true));
    }
    if (eql(ctype, "CheckDartLevelComplete")) {
        const id = std.math.cast(i32, quest_vars.intField(cond, "LevelId", 0)) orelse return .unsupported;
        if (ctx.assets.tables.dart_level.getDataById(id) == null) return .unsupported;
        const fs = ctx.fs orelse return .pending;
        const dart = @import("dart.zig");
        const state = dart.loadState(ctx.alloc_arena, fs, ctx.qc.player_id) catch return .pending;
        return satisfiedIf(dart.hasFinished(&state, id) == quest_vars.boolField(cond, "IsCompleted", true));
    }
    if (eql(ctype, "CheckPlayerMoraleLevelRange")) {
        const low = quest_vars.intField(cond, "MinMoraleLevel", -1);
        const high = quest_vars.intField(cond, "MaxMoraleLevel", -1);
        if (low < 0 or high < low) return .unsupported;
        const level = moraleLevel(ctx) orelse return .pending;
        return satisfiedIf(low <= level and level <= high);
    }
    if (eql(ctype, "CheckSystemState")) return satisfiedIf(systemStateSatisfied(ctx, quest_vars.field(cond, "Config")));
    if (eql(ctype, "CheckVehicleCondition")) return evalCheckVehicleCondition(ctx, cond);
    if (eql(ctype, "CheckActivityState")) return evalCheckActivityState(ctx, cond);
    if (eql(ctype, "CompleteCertainFishingEntrust")) return evalCompleteCertainFishingEntrust(ctx, cond);
    if (eql(ctype, "ReadMail")) {
        const mail_id = quest_vars.intField(cond, "MailId", 0);
        const mail_comp = ctx.mail_comp orelse return .pending;
        const wanted = std.math.cast(i32, mail_id) orelse return .unsupported;
        const mail = MailInfo.findByConfigId(&mail_comp.info, wanted) orelse return .pending;
        return satisfiedIf(mail.isRead());
    }
    if (eql(ctype, "ReadPhoneMessage")) {
        const msg_id = quest_vars.intField(cond, "PhoneMessageId", 0);
        const phone_comp = ctx.phone_comp orelse return .pending;
        const wanted = std.math.cast(i32, msg_id) orelse return .unsupported;
        const message = PhoneInfo.find(@constCast(&phone_comp.info), wanted) orelse return .pending;
        return satisfiedIf(message.is_finish);
    }
    if (eql(ctype, "DetectCombatState")) return evalDetectCombatState(ctx, cond);
    if (eql(ctype, "DetectCombatState2")) return evalDetectCombatState2(ctx, cond);
    if (eql(ctype, "WaitBattleCondition")) return evalWaitBattleCondition(ctx, cond);
    if (eql(ctype, "InformationViewCheck")) return evalInformationViewCheck(ctx, cond);
    if (eql(ctype, "ReceiveTelecom") or eql(ctype, "ShowUi") or
        eql(ctype, "TakePhoto") or eql(ctype, "TakePhoto2") or
        eql(ctype, "WaitUntilLevelSequenceReachMark") or eql(ctype, "CheckUiGame") or
        eql(ctype, "AtomicProcess") or eql(ctype, "FinishArcadeGameplay"))
    {
        return .pending;
    }
    return .unsupported;
}

pub fn prereqFinished(ctx: Ctx, quest_id: i32) bool {
    if (ctx.qc.info.hasFinished(quest_id)) return true;
    if (ctx.sibling) |sib| {
        if (sib.info.hasFinished(quest_id)) return true;
    }
    return false;
}

pub fn provideConditionDone(ctx: Ctx, cond: std.json.Value) bool {
    if (cond != .object) return true;
    const ctype = quest_vars.stringField(cond, "Type") orelse return true;

    if (eql(ctype, "PreQuest")) {
        const quest_id = std.math.cast(i32, quest_vars.intField(cond, "PreQuest", 0)) orelse 0;
        if (quest_id <= 0) return true;
        // Quests outside StoryPlan belong to systems not driven by this server.
        if (ctx.assets.story.get(quest_id) == null) return true;
        return prereqFinished(ctx, quest_id);
    }
    if (eql(ctype, "ExploreLevel")) {
        const need = std.math.cast(i32, quest_vars.intField(cond, "ExploreLevel", 0)) orelse 0;
        if (need <= 0) return true;
        return ctx.basic_comp.info.attributes.level >= need;
    }
    if (eql(ctype, "PreLevelPlay")) {
        const id = std.math.cast(i32, quest_vars.intField(cond, "PreLevelPlay", 0)) orelse 0;
        if (id <= 0) return true;
        if (ctx.world_comp == null) return true;
        return levelPlayCompleted(ctx, id);
    }
    if (eql(ctype, "PreChildQuest")) {
        const inner = quest_vars.field(cond, "PreChildQuest");
        const quest_id = std.math.cast(i32, quest_vars.intField(inner, "QuestId", 0)) orelse 0;
        const child_id = std.math.cast(i32, quest_vars.intField(inner, "ChildQuestId", 0)) orelse 0;
        if (quest_id == 0 and child_id == 0) return true;
        if (ctx.assets.story.get(quest_id) == null) return true;
        return quest_vars.nodeFinished(ctx.assets, ctx.qc, ctx.sibling, quest_id, child_id);
    }
    if (eql(ctype, "PreDungeon")) {
        const inner = quest_vars.field(cond, "Dungeon");
        const dungeon_id = std.math.cast(i32, quest_vars.intField(inner, "DungeonId", 0)) orelse 0;
        if (dungeon_id <= 0) return true;
        const dungeon_comp = ctx.dungeon_comp orelse return true;
        return DungeonInfo.getCount(dungeon_comp.info.finish_counts, dungeon_id) > 0;
    }
    if (eql(ctype, "OpenDate")) {
        // Private server has no live-service calendar; date-gated quests open immediately.
        return true;
    }
    if (eql(ctype, "SystemState")) {
        const config = quest_vars.field(cond, "Config");
        if (eql(quest_vars.stringField(config, "Type") orelse "", "RoadBuildState")) {
            const road_id = std.math.cast(i32, quest_vars.intField(config, "RoadId", 0)) orelse 0;
            const want_built = quest_vars.boolField(config, "IsBuilt", true);
            if (ctx.assets.tables.infr_road_build.items.len == 0) return true;
            const built = ctx.assets.tables.infr_road_build.getDataById(road_id) != null;
            return built == want_built;
        }
        return true;
    }
    if (eql(ctype, "CheckSystemState")) return systemStateSatisfied(ctx, quest_vars.field(cond, "Config"));
    // Unknown provide condition types are owned by systems outside this scope;
    // fail open so they cannot permanently lock the story line.
    return true;
}

pub fn provideDone(ctx: Ctx, quest: *const StoryPlan.Quest) bool {
    if (quest.min_level > 0 and ctx.basic_comp.info.attributes.level < quest.min_level) return false;
    for (quest.pre_quests) |pre_id| {
        if (ctx.assets.story.get(pre_id) == null) continue;
        if (!prereqFinished(ctx, pre_id)) return false;
    }
    for (quest.provide_conditions) |cond| {
        if (!provideConditionDone(ctx, cond)) return false;
    }
    return true;
}

pub fn conditionAddOptionEntity(cond: std.json.Value) i64 {
    const add = quest_vars.field(cond, "AddOption");
    const id = quest_vars.intField(add, "EntityId", 0);
    if (id > 0) return id;
    const options = quest_vars.asArray(quest_vars.field(cond, "AddOptions")) orelse return 0;
    for (options) |item| {
        const entity_id = quest_vars.intField(item, "EntityId", 0);
        if (entity_id > 0) return entity_id;
    }
    return 0;
}

pub fn playerInRange(ctx: Ctx, x: f32, y: f32, z: f32, range: f32) bool {
    const loc = ctx.player_pos orelse return false;
    const dx = loc[0] - x;
    const dy = loc[1] - y;
    const dz = loc[2] - z;
    const r = @max(range, 1.0);
    return dx * dx + dy * dy + dz * dz <= r * r;
}

pub fn handInRequirementCount(cond: std.json.Value) i32 {
    const hand = quest_vars.field(cond, "HandInItems");
    const items = quest_vars.asArray(quest_vars.field(hand, "Items")) orelse return 0;
    var total: i64 = 0;
    for (items) |item| total += @max(quest_vars.intField(item, "Count", 1), 0);
    return std.math.cast(i32, total) orelse 0;
}

pub fn hasHandInItems(ctx: Ctx, cond: std.json.Value) bool {
    const hand = quest_vars.field(cond, "HandInItems");
    const items = quest_vars.asArray(quest_vars.field(hand, "Items")) orelse return false;
    for (items) |item| {
        const count = @max(quest_vars.intField(item, "Count", 1), 0);
        if (count <= 0) continue;
        const ids = quest_vars.asArray(quest_vars.field(item, "ItemIds")) orelse return false;
        var available: i64 = 0;
        for (ids) |value| {
            const id = std.math.cast(i32, quest_vars.asInt(value) orelse continue) orelse continue;
            available += @as(i64, itemCount(ctx, id));
        }
        if (available < count) return false;
    }
    return true;
}

pub fn consumeHandInItems(ctx: Ctx, gpa: std.mem.Allocator, cond: std.json.Value) bool {
    if (!hasHandInItems(ctx, cond)) return false;
    const hand = quest_vars.field(cond, "HandInItems");
    const items = quest_vars.asArray(quest_vars.field(hand, "Items")) orelse return false;
    const basic_mut: *PlayerBasicComponent = @constCast(ctx.basic_comp);
    const inv_mut: ?*PlayerInventoryComponent = if (ctx.inventory_comp) |inv| @constCast(inv) else null;
    for (items) |item| {
        const need_total = @max(quest_vars.intField(item, "Count", 1), 0);
        var need: i32 = std.math.cast(i32, need_total) orelse std.math.maxInt(i32);
        if (need <= 0) continue;
        const ids = quest_vars.asArray(quest_vars.field(item, "ItemIds")) orelse return false;
        for (ids) |value| {
            if (need <= 0) break;
            const item_id = std.math.cast(i32, quest_vars.asInt(value) orelse continue) orelse continue;
            const attrs = &basic_mut.info.attributes;
            const currency: ?*i32 = switch (item_id) {
                1 => &attrs.exp,
                2 => &attrs.coin,
                3 => &attrs.cash_coin,
                4 => &attrs.rare_coin,
                else => null,
            };
            if (currency) |value_ptr| {
                const take: i32 = @intCast(@min(@as(i64, value_ptr.*), @as(i64, need)));
                value_ptr.* -= take;
                need -= take;
                continue;
            }
            const inv = inv_mut orelse continue;
            const have = inv.info.normalItemCount(item_id);
            const take: i32 = @intCast(@min(@as(i64, have), @as(i64, need)));
            if (take <= 0) continue;
            const consumed = InventoryInfo.consumeNormalItem(&inv.info, gpa, item_id, take) catch return false;
            if (!consumed) return false;
            need -= take;
        }
        if (need > 0) return false;
    }
    return true;
}

// CheckVehicleCondition wraps one union member. The client's evaluator reads
// it straight off its own runtime objects; the server only knows what the
// enter-vehicle requests told it (VehicleComponent.seats) plus the player's
// own position, so that is where every branch resolves from.
fn evalCheckVehicleCondition(ctx: Ctx, cond: std.json.Value) Result {
    const sub = quest_vars.field(cond, "Condition");
    const kind = quest_vars.stringField(sub, "Type") orelse return .pending;
    const scene = ctx.scene orelse return .pending;

    if (eql(kind, "UsingVehicle")) {
        const seat = std.math.cast(i32, quest_vars.intField(sub, "Seat", 0)) orelse 0;
        const want = quest_vars.boolField(sub, "CheckIsBeingUsed", false);
        // Client: a TargetVehicle names the vehicle; otherwise the context
        // entity is the vehicle (interact/listener owner on the server).
        const named = quest_vars.intField(sub, "TargetVehicle", 0);
        const config_id: i64 = if (named > 0) named else ctx.self_entity;
        if (config_id <= 0) return .pending;
        const net = findEntityByConfig(ctx, config_id) orelse return .pending;
        const idx = scene.net_id_map.get(net) orelse return .pending;
        const comp = scene.entities.items(.vehicle)[idx] orelse return .pending;
        const occupied = comp.seatInUse(seat);
        return satisfiedIf(if (want) occupied else !occupied);
    }

    if (eql(kind, "PlayerInVehicle")) {
        // The client checks the local controlled character's vehicle
        // component type. Seat writes record the controlled role's net id
        // (scene.zig roleOccupantId); older saves and NPC requests can still
        // carry a raw player id, so match either form against the seat ledger.
        const want = quest_vars.boolField(sub, "CheckType", false);
        const vehicle_type = quest_vars.stringField(sub, "VehicleType");
        const occupant = currentRoleNetId(scene);
        const player_id: i64 = if (ctx.qc.player_id != 0) ctx.qc.player_id else occupant;
        var any = false;
        if (occupant != 0 or player_id != 0) {
            const vehicles = scene.entities.slice().items(.vehicle);
            for (vehicles) |maybe| {
                const comp = maybe orelse continue;
                if (vehicle_type) |type_name| {
                    if (!eql(comp.kind, type_name)) continue;
                }
                if (occupant != 0 and comp.hasOccupant(occupant, -1)) any = true;
                if (!any and player_id != 0 and comp.hasOccupant(player_id, -1)) any = true;
            }
        }
        return satisfiedIf(if (want) any else !any);
    }

    // Speed and trigger angle come from the client's physics each frame; the
    // server never sees them, so these stay pending rather than guessing.
    if (eql(kind, "CheckVehicleSpeed")) return .pending;
    if (eql(kind, "CheckVehicleTriggerAngle")) return .pending;
    return .pending;
}

// The live net id of the character this player currently controls. The
// formation stores a role entity per slot; cur_formation picks the active one,
// and cur_role picks the character inside it. 0 means the character is not
// spawned in this scene yet, which cannot stand for "in a vehicle".
fn currentRoleNetId(scene: *const Scene) i64 {
    const formation_idx = std.math.cast(usize, scene.formation_info.cur_formation) orelse return 0;
    if (formation_idx >= scene.formation_info.formations.len) return 0;
    const formation = scene.formation_info.formations[formation_idx];
    const net_id = blk: {
        for (formation.roles) |maybe_role| {
            const role = maybe_role orelse continue;
            if (formation.cur_role != 0 and role.role_id != formation.cur_role) continue;
            if (role.entity_id > 0) break :blk role.entity_id;
        }
        break :blk @as(i64, 0);
    };
    if (net_id == 0) return 0;
    return if (scene.net_id_map.get(net_id) != null) net_id else 0;
}

// A Named TargetVehicle names an entity config id; the entity may be live or
// only authored, so look through the scene.
fn findEntityByConfig(ctx: Ctx, config_id: i64) ?i64 {
    const wanted = std.math.cast(i32, config_id) orelse return null;
    const scene = ctx.scene orelse return null;
    const slice = scene.entities.slice();
    const configs = slice.items(.config);
    const ids = slice.items(.entity_id);
    for (configs, 0..) |config, i| {
        if (config.config_id == wanted) return ids[i].net_id;
    }
    return null;
}

pub const LevelPlayGate = struct {
    satisfied: bool,
    // "eq"/"ge"/... from the authored Compare; empty means "Eq".
    compare: []const u8 = "",
    // The condition branch that gated (no compare authored).
    type: []const u8 = "",
    // The instance the condition is anchored in (RangeEntityId's map).
    entity_anchor: i32 = 0,
    // Distance from the player to the anchor the range check uses. Null means
    // unknown, which the range check reads as outside the enter radius.
    anchor_dist: ?f32 = null,
    // The ReachArea visit anchor (RangeEntityId) and whether the player is
    // inside its authored RangeComponent shape. The client's ReachArea gate is
    // exactly that shape test (ReachAreaBehaviorNode / RangeCheck), not the
    // play's own EnterRadius, so the range tick consumes `arrived` directly.
    arrival_anchor: i32 = 0,
    arrived: ?bool = null,
};

/// Player-to-anchor distance. entityConfigPosition divides by Transform[2]
/// scale; a raw Transform[0] read would be off by the scale and let a player
/// "reach" the same point from km away.
fn anchorDistance(ctx: Ctx, anchor: i32) ?f32 {
    const player = ctx.player_pos orelse return null;
    const at = entityConfigPosition(ctx, anchor) orelse return null;
    const dx = player[0] - at[0];
    const dy = player[1] - at[1];
    const dz = player[2] - at[2];
    return @sqrt(dx * dx + dy * dy + dz * dz);
}

/// The authored world position of one entity config row on the current scene's
/// map, for tests and diagnostics. Same scale rule the gates use.
pub fn entityConfigPositionForTest(ctx: Ctx, entity_id: i64) ?[3]f32 {
    return entityConfigPosition(ctx, entity_id);
}

/// The 3.8 client's RangeCheck.CheckPositionReached for the shapes the
/// ReachArea anchors author: Sphere = distance < Radius; Cylinder =
/// horizontal distance <= Radius AND |dz| <= Height/2. Templates supply the
/// Type for Gameplay292's Radius-only rows, so the merged component is read.
/// A Box or missing component stays unknown rather than guessing entered.
fn rangeShapeReached(ctx: Ctx, anchor: i32) ?bool {
    const player = ctx.player_pos orelse return null;
    const at = entityConfigPosition(ctx, anchor) orelse return null;
    const map_id = if (ctx.scene_id != 0) quest_spawn.resolveMapId(ctx.assets, ctx.scene_id) else 0;
    const merged = quest_spawn.findMergedEntityConfig(ctx.assets, anchor, map_id) orelse return null;
    const shape = (merged.ComponentsData.RangeComponent orelse return null).Shape orelse return null;
    if (merged.ComponentsData.RangeComponent.?.Disabled orelse false) return null;
    const radius = shape.Radius orelse return null;
    const kind = shape.Type orelse return null;
    const center = [3]f32{
        at[0] + (if (shape.Center) |c| c.X orelse 0 else 0),
        at[1] + (if (shape.Center) |c| c.Y orelse 0 else 0),
        at[2] + (if (shape.Center) |c| c.Z orelse 0 else 0),
    };
    const dx = player[0] - center[0];
    const dy = player[1] - center[1];
    const dz = player[2] - center[2];
    if (std.mem.eql(u8, kind, "Sphere")) {
        return dx * dx + dy * dy + dz * dz < radius * radius;
    }
    if (std.mem.eql(u8, kind, "Cylinder")) {
        const half = (shape.Height orelse 0) / 2.0;
        return dx * dx + dy * dy <= radius * radius and @abs(dz) <= half;
    }
    return null;
}

/// Judges a level play's LevelPlayOpenCondition.Conditions list. Every authored
/// condition must be met (AND). A condition whose Compare field is authored
/// instead reports which one it is, so the caller can point the client at it.
pub fn levelPlayGate(ctx: Ctx, row: anytype) LevelPlayGate {
    const condition = row.Data.LevelPlayOpenCondition orelse return .{
        .satisfied = true,
        .anchor_dist = playEntityDistance(ctx, row),
    };
    const list = condition.Conditions orelse return .{
        .satisfied = true,
        .anchor_dist = playEntityDistance(ctx, row),
    };
    // A ReachArea condition is a shape test around the anchor entity, which
    // only a live player position can judge. All 103 authored ReachArea plays
    // carry it alone or beside server-decidable partners (ExploreLevel /
    // PreQuest / PreChildQuest).
    var arrival_anchor: i32 = 0;
    var arrived: ?bool = null;
    for (list) |cond| {
        if (cond.PreQuest) |qid| {
            if (qid > 0 and !ctx.qc.info.hasFinished(qid) and !finishedAny(ctx, qid)) {
                return .{ .satisfied = false, .type = cond.Type };
            }
        }
        if (cond.PreChildQuest) |child| {
            if (child.QuestId > 0 and !ctx.qc.info.hasNodeHistory(child.QuestId, child.ChildQuestId) and
                !nodeHistoryAny(ctx, child.QuestId, child.ChildQuestId))
            {
                return .{ .satisfied = false, .type = cond.Type };
            }
        }
        if (cond.PreLevelPlay > 0 and !levelPlayCompleted(ctx, cond.PreLevelPlay)) {
            return .{ .satisfied = false, .type = cond.Type };
        }
        if (cond.ExploreLevel > 0 and
            !compareInt("Ge", ctx.basic_comp.info.attributes.level, cond.ExploreLevel))
        {
            return .{ .satisfied = false, .type = cond.Type };
        }
        if (cond.Gender) |want| {
            if (!genderMatches(ctx, want)) return .{ .satisfied = false, .type = cond.Type };
        }
        if (cond.RangeEntityId) |anchor| {
            if (anchor > 0) {
                arrival_anchor = anchor;
                arrived = rangeShapeReached(ctx, anchor);
            }
        }
        if (cond.Config) |config| {
            if (!systemStateSatisfied(ctx, config)) return .{ .satisfied = false, .type = cond.Type };
        }
        if (cond.TargetRank) |rank| {
            // MapThemedActivityReachRank reads a themed-activity leaderboard rank
            // the server does not compute; a guessed rank would open a reward the
            // player never earned, so it stays closed until that source is wired.
            if (rank > 0) return .{ .satisfied = false, .type = cond.Type };
        }
    }
    // The ReachArea term is judged by the shape test above; when it has a live
    // answer and the player is outside the shape, the play stays closed.
    // Without a player position the answer is unknown, so the gate reports it
    // as such and the range tick never treats it as entered.
    if (arrived) |inside| {
        if (!inside) return .{ .satisfied = false, .type = "ReachArea", .arrival_anchor = arrival_anchor, .arrived = false };
    }
    // An open play still carries its own range anchor (LevelPlayEntityId); the
    // range tick needs that distance to decide entry.
    return .{
        .satisfied = true,
        .anchor_dist = playEntityDistance(ctx, row),
        .arrival_anchor = arrival_anchor,
        .arrived = arrived,
    };
}

/// Distance from the player to a play's own LevelPlayEntityId anchor. Reads
/// through the same entity table path as the ReachArea gate, so the scale
/// fix applies here too.
fn playEntityDistance(ctx: Ctx, row: anytype) ?f32 {
    const anchor = @field(row.Data, "LevelPlayEntityId");
    if (anchor <= 0) return null;
    return anchorDistance(ctx, anchor);
}

fn finishedAny(ctx: Ctx, quest_id: i32) bool {
    if (ctx.sibling) |sib| {
        if (sib.info.hasFinished(quest_id)) return true;
    }
    return false;
}

fn nodeHistoryAny(ctx: Ctx, quest_id: i32, node_id: i32) bool {
    if (ctx.sibling) |sib| {
        if (sib.info.hasNodeHistory(quest_id, node_id)) return true;
    }
    return false;
}

fn genderMatches(ctx: Ctx, want: []const u8) bool {
    const sex = ctx.basic_comp.info.attributes.sex;
    if (std.ascii.eqlIgnoreCase(want, "male") or std.mem.eql(u8, want, "男") or std.mem.eql(u8, want, "1")) return sex == 1;
    if (std.ascii.eqlIgnoreCase(want, "female") or std.mem.eql(u8, want, "女") or std.mem.eql(u8, want, "2")) return sex == 2;
    return true;
}

fn systemStateSatisfied(ctx: Ctx, config: std.json.Value) bool {
    // CheckSystemState (client LevelConditionCheckSystemState). The only type
    // with a server-side source is TrackMoonBuilding: IsBuilt compares against
    // MoonChasing BuildingData.IsBuild, i.e. level > 0. Encircle / SpringFestival
    // / DropCatch / VillageInfr read activity progress the server does not keep.
    const kind = quest_vars.stringField(config, "Type") orelse return false;
    if (eql(kind, "TrackMoonBuilding")) {
        const info = ctx.building_info orelse (ctx.building_readBlk() orelse return false);
        const building_id = std.math.cast(i32, quest_vars.intField(config, "BuildingId", 0)) orelse return false;
        const want_built = quest_vars.boolField(config, "IsBuilt", true);
        return (info.levelOf(building_id) > 0) == want_built;
    }
    return false;
}
