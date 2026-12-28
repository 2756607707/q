const std = @import("std");
const pb = @import("proto").pb;
const Assets = @import("../../data/Assets.zig");
const StoryPlan = Assets.StoryPlan;
const Scene = @import("../Scene.zig");
const PlayerBasicComponent = @import("../component/player/PlayerBasicComponent.zig");
const PlayerQuestComponent = @import("../component/player/PlayerQuestComponent.zig");
const PlayerInventoryComponent = @import("../component/player/PlayerInventoryComponent.zig");
const PlayerDungeonComponent = @import("../component/player/PlayerDungeonComponent.zig");
const PlayerWorldComponent = @import("../component/player/PlayerWorldComponent.zig");
const DungeonInfo = @import("../../fs/DungeonInfo.zig");
const InventoryInfo = @import("../../fs/InventoryInfo.zig");
const quest_vars = @import("quest_vars.zig");

pub const Result = enum {
    satisfied,
    pending,
    unsupported,
};

pub const Ctx = struct {
    assets: *const Assets,
    basic_comp: *const PlayerBasicComponent,
    qc: *const PlayerQuestComponent,
    sibling: ?*const PlayerQuestComponent = null,
    side: bool = false,
    scene: ?*const Scene = null,
    player_pos: ?[3]f32 = null,
    scene_id: i32 = 0,
    dungeon_comp: ?*const PlayerDungeonComponent = null,
    world_comp: ?*const PlayerWorldComponent = null,
    inventory_comp: ?*const PlayerInventoryComponent = null,
    now_ms: i64 = 0,
    real_ms: i64 = 0,
    step_elapsed_ms: i64 = 0,
    step_interacted: bool = false,

    pub fn store(self: Ctx) quest_vars.Store {
        return .{
            .qc = @constCast(self.qc),
            .sibling = if (self.sibling) |sib| @constCast(sib) else null,
            .side = self.side,
        };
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

// A range entity can be asleep (InSleep) or belong to a later phase and thus
// never be in the scene when the reach-area step runs. The level config still
// holds its authored world position, which is the point the player must reach.
fn entityConfigPosition(ctx: Ctx, entity_id: i64) ?[3]f32 {
    const scene_id = ctx.scene_id;
    const wanted = std.math.cast(i64, entity_id) orelse return null;
    var found: ?[3]f32 = null;
    for (ctx.assets.tables.level_entity_config.items) |cfg| {
        if (cfg.EntityId != wanted) continue;
        if (scene_id != 0 and cfg.MapId != scene_id) continue;
        if (cfg.Transform.len < 1) continue;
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
        const at: [3]f32 = .{ position.X / sx, position.Y / sy, position.Z / sz };
        if (scene_id != 0) return at;
        if (found == null) found = at;
    }
    return found;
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
        if (!eql(sharedInfoVarState(ctx, entity_id), state)) return .pending;
    }
    return .satisfied;
}

fn evalCompareEntityState(ctx: Ctx, cond: std.json.Value) Result {
    const entity_id = quest_vars.intField(cond, "EntityId", 0);
    const state = quest_vars.stringField(cond, "State") orelse return .unsupported;
    const compare = quest_vars.stringField(cond, "Compare") orelse "Eq";
    const actual = sharedInfoVarState(ctx, entity_id);
    const eq = eql(actual, state);
    return satisfiedIf(if (eql(compare, "Ne") or eql(compare, "NotEqual")) !eq else eq);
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
    const now = clockParts(ctx.now_ms) orelse return .pending;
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
    const now = clockParts(ctx.now_ms) orelse return .pending;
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
    if (!eql(dtype, "DungeonId")) return .pending;
    const dungeon_id = std.math.cast(i32, quest_vars.intField(enter, "DungeonId", 0)) orelse 0;
    if (dungeon_id <= 0) return .pending;
    return satisfiedIf(ctx.scene_id == dungeon_id);
}

fn evalLeaveDungeon(ctx: Ctx, cond: std.json.Value) Result {
    _ = cond;
    const row = ctx.assets.tables.instance_dungeon.getDataById(ctx.scene_id);
    if (row == null) return .satisfied;
    if (row.?.InstType == 1) return .satisfied;
    if (ctx.dungeon_comp) |dungeon_comp| {
        if (dungeon_comp.info.current_instance_id == 0) return .satisfied;
    }
    return .pending;
}

fn evalPreConditions(ctx: Ctx, cond: std.json.Value) Result {
    if (quest_vars.field(cond, "PreConditions") == .null) return .satisfied;
    return groupResult(ctx, quest_vars.field(cond, "PreConditions"));
}

fn evalInner(ctx: Ctx, cond: std.json.Value) Result {
    const ctype = quest_vars.stringField(cond, "Type") orelse return .unsupported;

    if (eql(ctype, "CompareVar")) return evalCompareVar(ctx, cond);
    if (eql(ctype, "CompareQuestState")) return evalCompareQuestState(ctx, cond);
    if (eql(ctype, "CompareDungeonId")) return evalCompareDungeonId(ctx, cond);
    if (eql(ctype, "CompareEntityState")) return evalCompareEntityState(ctx, cond);
    if (eql(ctype, "CheckEntityState")) return evalCheckEntityState(ctx, cond);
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
        const targets = quest_vars.asArray(quest_vars.field(cond, "RangeEntities")) orelse return .pending;
        const want_in = quest_vars.boolField(cond, "InRange", true);
        const loc = ctx.player_pos orelse return .pending;
        var any_unknown = false;
        var inside_any = false;
        var outside_all = true;
        for (targets) |value| {
            const id = quest_vars.asInt(value) orelse continue;
            const pos = entityPosition(ctx, id) orelse {
                any_unknown = true;
                continue;
            };
            const dx = loc[0] - pos[0];
            const dy = loc[1] - pos[1];
            const dz = loc[2] - pos[2];
            const in_range = dx * dx + dy * dy + dz * dz <= 5000.0 * 5000.0;
            if (in_range) {
                inside_any = true;
                outside_all = false;
            }
        }
        if (any_unknown and !inside_any) return .pending;
        return satisfiedIf(if (want_in) inside_any else outside_all);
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
        const entity_id = quest_vars.intField(cond, "EntityId", 0);
        const location = quest_vars.intField(cond, "Location", 0);
        const compare = quest_vars.stringField(cond, "Compare") orelse "Eq";
        var key_buf: [64]u8 = undefined;
        const key = std.fmt.bufPrint(&key_buf, "lift:{d}", .{entity_id}) catch return .pending;
        const state = actionVarValue(ctx, key) orelse return .pending;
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

pub fn evalSlot(ctx: Ctx, cond: std.json.Value) Result {
    if (cond != .object) return .unsupported;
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
    if (eql(ctype, "CheckConditionGroup")) return groupResult(ctx, quest_vars.field(cond, "Condition"));
    if (eql(ctype, "CheckClientConditionGroup")) return .pending;
    if (eql(ctype, "CheckLevelPlay")) return evalCheckLevelPlay(ctx, cond);
    if (eql(ctype, "CompareVar")) return evalCompareVar(ctx, cond);
    if (eql(ctype, "CheckTargetBattleAttribute")) return evalCheckTargetBattleAttribute(ctx, cond);
    if (eql(ctype, "HandInItems")) return satisfiedIf(ctx.step_interacted);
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
        if (eql(quest_vars.stringField(process, "Type") orelse "", "LowMemorySceneSwitch")) return .satisfied;
        return .pending;
    }
    if (eql(ctype, "UseSkill")) {
        if (evalPreConditions(ctx, cond) != .satisfied) return .pending;
        return .pending;
    }
    if (eql(ctype, "MonsterCreator")) return .pending;
    if (eql(ctype, "ReceiveTelecom") or eql(ctype, "ReadPhoneMessage") or eql(ctype, "ShowUi") or
        eql(ctype, "TakePhoto") or eql(ctype, "WaitUntilLevelSequenceReachMark") or
        eql(ctype, "DetectCombatState") or eql(ctype, "DetectCombatState2") or
        eql(ctype, "CheckUiGame") or eql(ctype, "InformationViewCheck") or
        eql(ctype, "WaitBattleCondition"))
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
