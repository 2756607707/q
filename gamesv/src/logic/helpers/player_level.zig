const std = @import("std");
const pb = @import("proto").pb;
const Assets = @import("../../data/Assets.zig");
const Connection = @import("../../network/Connection.zig");
const mem = @import("../../mem.zig");
const PlayerBasicComponent = @import("../component/player/PlayerBasicComponent.zig");
const condition_eval = @import("condition_eval.zig");

pub const ChangeError = error{
    WorldLevelHadDown,
    WorldLevelNotDown,
    WorldLevelMin,
    WorldLevelCooldown,
};

pub const ChangeResult = struct {
    origin: i32,
    cur: i32,
    timestamp: i32,
};

/// Converts accumulated EXP into levels. Without player component context the
/// world level only advances across unconditional rows; gated breakthrough
/// rows wait for applyExpSynced/syncWorldLevel with the full player context.
pub fn applyExp(assets: *const Assets, basic_comp: *PlayerBasicComponent) bool {
    return applyExpInternal(assets, basic_comp, null, 0);
}

pub fn applyExpSynced(
    assets: *const Assets,
    basic_comp: *PlayerBasicComponent,
    ctx: condition_eval.Ctx,
    now: i64,
) bool {
    return applyExpInternal(assets, basic_comp, ctx, now);
}

fn applyExpInternal(
    assets: *const Assets,
    basic_comp: *PlayerBasicComponent,
    ctx: ?condition_eval.Ctx,
    now: i64,
) bool {
    const attrs = &basic_comp.info.attributes;
    const max_level = maxPlayerLevel(assets);
    var changed = false;

    while (attrs.level < max_level) {
        const row = assets.tables.player_exp.getDataById(attrs.level) orelse break;
        // A zero cost row still advances one level; stopping on it would
        // strand players whose table has gaps.
        const needed = if (row.LevelExp > 0) row.LevelExp else 0;
        if (attrs.exp < needed) break;
        attrs.exp -= needed;
        attrs.level += 1;
        changed = true;
    }

    if (attrs.level >= max_level) {
        if (assets.tables.player_exp.getDataById(max_level)) |row| {
            if (row.LevelExp > 0 and attrs.exp > row.LevelExp) {
                attrs.exp = row.LevelExp;
                changed = true;
            }
        }
    }

    const world_changed = ensureWorldLevelWithCtx(assets, basic_comp, ctx, now);
    return changed or world_changed;
}

pub fn ensureWorldLevel(assets: *const Assets, basic_comp: *PlayerBasicComponent) bool {
    return ensureWorldLevelWithCtx(assets, basic_comp, null, 0);
}

pub fn syncWorldLevel(
    assets: *const Assets,
    basic_comp: *PlayerBasicComponent,
    ctx: condition_eval.Ctx,
    now: i64,
) bool {
    return ensureWorldLevelWithCtx(assets, basic_comp, ctx, now);
}

fn ensureWorldLevelWithCtx(
    assets: *const Assets,
    basic_comp: *PlayerBasicComponent,
    ctx: ?condition_eval.Ctx,
    now: i64,
) bool {
    const attrs = &basic_comp.info.attributes;
    const want = worldLevelFor(assets, attrs.level, ctx);

    if (attrs.origin_world_level < want) {
        attrs.origin_world_level = want;
        attrs.cur_world_level = want;
        if (now > 0) attrs.world_level_time_stamp = clampTimestamp(now);
        return true;
    }

    // cur may legitimately sit one tier below origin after a down-tune;
    // only repair states the client can never produce.
    var changed = false;
    const min_world = worldLevelMinId(assets);
    if (attrs.cur_world_level > attrs.origin_world_level) {
        attrs.cur_world_level = attrs.origin_world_level;
        changed = true;
    }
    const floor = @max(min_world, attrs.origin_world_level - 1);
    if (attrs.cur_world_level < floor) {
        attrs.cur_world_level = floor;
        changed = true;
    }
    return changed;
}

pub fn worldLevelMinId(assets: *const Assets) i32 {
    var min_id: i32 = 0;
    for (assets.tables.world_level.items) |row| {
        if (min_id == 0 or row.Id < min_id) min_id = row.Id;
    }
    return if (min_id > 0) min_id else 1;
}

pub fn worldLevelMaxId(assets: *const Assets) i32 {
    var max_id: i32 = 0;
    for (assets.tables.world_level.items) |row| {
        if (row.Id > max_id) max_id = row.Id;
    }
    return if (max_id > 0) max_id else 8;
}

pub fn worldLevelFor(
    assets: *const Assets,
    player_level: i32,
    ctx: ?condition_eval.Ctx,
) i32 {
    const min_id = worldLevelMinId(assets);
    const max_id = worldLevelMaxId(assets);
    if (assets.tables.world_level.items.len == 0) return min_id;

    // PlayerLevelMax is the exit level of a world level: crossing it enters
    // the next tier. A row with ConditionGroupId is a breakthrough gate; its
    // condition must hold before the player can pass that tier.
    var current = min_id;
    while (current < max_id) {
        const row = assets.tables.world_level.getDataById(current) orelse break;
        if (row.PlayerLevelMax <= 0 or player_level < row.PlayerLevelMax) break;
        if (row.ConditionGroupId != 0) {
            const eval_ctx = ctx orelse break;
            if (!condition_eval.evaluateGroup(eval_ctx, row.ConditionGroupId)) {
                // The 2/4/6 gates point at breakthrough quests 880000001-3,
                // which exist only as Guide-type rows in QuestData and are
                // never run by this server's quest system (StoryPlan has no
                // entry for them). Waiting on them strands every player at
                // world level 2/4/6 for good, so the gate falls back to its
                // own level threshold once the player has reached it.
                if (!breakthroughGateSimulatable(assets, row.ConditionGroupId)) {
                    current += 1;
                    continue;
                }
                break;
            }
        }
        if (assets.tables.world_level.getDataById(current + 1) == null) break;
        current += 1;
    }
    return current;
}

/// True when every condition in the group can actually be evaluated from
/// server state. A group that only names quests absent from StoryPlan can
/// never become true here.
fn breakthroughGateSimulatable(assets: *const Assets, group_id: i32) bool {
    const group = assets.tables.condition_group.getDataById(group_id) orelse return false;
    if (group.GroupId.len == 0) return true;
    for (group.GroupId) |condition_id| {
        const condition = assets.tables.condition.getDataById(condition_id) orelse return false;
        const is_quest_gate =
            std.mem.eql(u8, condition.Type, "NewQuestState") or
            std.mem.eql(u8, condition.Type, "NewQuestStepState") or
            std.mem.eql(u8, condition.Type, "QuestNodeStatus");
        if (!is_quest_gate) return true;
        const quest_id = conditionParamInt(condition.LimitParams, "NewQuestId") orelse return false;
        if (assets.story.get(quest_id) == null) return false;
    }
    return true;
}

fn conditionParamInt(params: std.json.Value, key: []const u8) ?i32 {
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

fn worldChangeCooldown(assets: *const Assets) i64 {
    const value = assets.tables.common_params.world_level_change_cd;
    return if (value > 0) value else 43200;
}

fn worldChangeConditionLevel(assets: *const Assets) i32 {
    const value = assets.tables.common_params.world_level_change_conditon_level;
    return if (value > 0) value else 2;
}

fn checkCooldown(assets: *const Assets, attrs: anytype, now: i64) ?ChangeError {
    if (attrs.world_level_time_stamp <= 0) return null;
    const cd = worldChangeCooldown(assets);
    const stamp: i64 = attrs.world_level_time_stamp;
    if (now < stamp or now - stamp < cd) return error.WorldLevelCooldown;
    return null;
}

pub fn downWorldLevel(
    assets: *const Assets,
    basic_comp: *PlayerBasicComponent,
    now: i64,
) ChangeError!ChangeResult {
    const attrs = &basic_comp.info.attributes;
    const min_id = worldLevelMinId(assets);
    const origin = attrs.origin_world_level;
    const cur = attrs.cur_world_level;

    if (origin < worldChangeConditionLevel(assets)) return error.WorldLevelMin;
    if (cur < origin) return error.WorldLevelHadDown;
    if (cur <= min_id) return error.WorldLevelMin;
    if (checkCooldown(assets, attrs.*, now)) |err| return err;

    attrs.cur_world_level = cur - 1;
    if (now > 0) attrs.world_level_time_stamp = clampTimestamp(now);
    return .{
        .origin = attrs.origin_world_level,
        .cur = attrs.cur_world_level,
        .timestamp = attrs.world_level_time_stamp,
    };
}

pub fn regainWorldLevel(
    assets: *const Assets,
    basic_comp: *PlayerBasicComponent,
    now: i64,
) ChangeError!ChangeResult {
    const attrs = &basic_comp.info.attributes;
    const origin = attrs.origin_world_level;
    const cur = attrs.cur_world_level;

    if (cur >= origin) return error.WorldLevelNotDown;
    if (checkCooldown(assets, attrs.*, now)) |err| return err;

    attrs.cur_world_level = @min(origin, cur + 1);
    if (now > 0) attrs.world_level_time_stamp = clampTimestamp(now);
    return .{
        .origin = attrs.origin_world_level,
        .cur = attrs.cur_world_level,
        .timestamp = attrs.world_level_time_stamp,
    };
}

pub fn pushAttributes(
    conn: *Connection,
    alloc: mem.Alloc,
    io: std.Io,
    attrs: anytype,
    include_world: bool,
) !void {
    var list: std.ArrayList(pb.PlayerAttr) = .empty;
    try list.append(alloc.arena, .{
        .Key = .Level,
        .ValueType = .Int32,
        .Value = .{ .Int32Value = attrs.level },
    });
    try list.append(alloc.arena, .{
        .Key = .Exp,
        .ValueType = .Int32,
        .Value = .{ .Int32Value = attrs.exp },
    });
    if (include_world) {
        try list.append(alloc.arena, .{
            .Key = .OriginWorldLevel,
            .ValueType = .Int32,
            .Value = .{ .Int32Value = attrs.origin_world_level },
        });
        try list.append(alloc.arena, .{
            .Key = .CurWorldLevel,
            .ValueType = .Int32,
            .Value = .{ .Int32Value = attrs.cur_world_level },
        });
        try list.append(alloc.arena, .{
            .Key = .WorldLevelTimeStamp,
            .ValueType = .Int32,
            .Value = .{ .Int32Value = attrs.world_level_time_stamp },
        });
    }
    try conn.push(alloc.gpa, io, pb.PlayerAttrNotify{ .Attributes = list });
}

fn maxPlayerLevel(assets: *const Assets) i32 {
    if (assets.tables.common_params.player_max_level > 0) {
        return assets.tables.common_params.player_max_level;
    }
    var max: i32 = 0;
    for (assets.tables.player_exp.items) |row| {
        if (row.PlayerLevel > max) max = row.PlayerLevel;
    }
    return if (max > 0) max else 80;
}

fn clampTimestamp(unix_seconds: i64) i32 {
    if (unix_seconds <= 0) return 0;
    return std.math.cast(i32, unix_seconds) orelse std.math.maxInt(i32);
}
