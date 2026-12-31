const StoryPlan = @This();
const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const ArenaAllocator = std.heap.ArenaAllocator;

pub const path = "assets/StoryPlan.json";

pub const FlowRef = struct {
    ns: []const u8 = "",
    id: i32 = 0,
    state: i32 = 0,
    hud_dialogue: bool = false,
};

pub const Area = struct {
    x: f32 = 0,
    y: f32 = 0,
    z: f32 = 0,
    r: f32 = 0,
};

pub const Step = struct {
    node: i32 = 0,
    // Explicit side story route. Unmapped plans retain their home scene.
    scene_id: i32 = 0,
    arrival_id: i32 = 0,
    travel_anchor: ?i64 = null,
    next_step: ?i32 = null,
    kind: []const u8 = "other",
    cond_type: []const u8 = "",
    area: ?Area = null,
    kill: []const i64 = &.{},
    awake: []const i64 = &.{},
    spawn: []const i64 = &.{},
    destroy: []const i64 = &.{},
    flows: []const FlowRef = &.{},
    enter_flows: []const FlowRef = &.{},
    finish_flows: []const FlowRef = &.{},
    interact: []const i64 = &.{},
    timer: f32 = 0,
    dungeon_id: i32 = 0,
    dungeon_subtype: i32 = 0,
    dungeon_count: i32 = 0,
    is_exit_dungeon: bool = false,
    condition: std.json.Value = .null,
    enter_actions: []const std.json.Value = &.{},
    finish_actions: []const std.json.Value = &.{},
    actions: []const std.json.Value = &.{},
    post_actions: []const std.json.Value = &.{},
    save_config: std.json.Value = .null,
    failed_condition: std.json.Value = .null,
    reward_id: i32 = 0,
    node_count: i32 = 0,
    save_config_nodes: []const i32 = &.{},
};

pub const Quest = struct {
    id: i32 = 0,
    dungeon: i32 = 0,
    chapter: i32 = 0,
    first_step: i32 = 0,
    steps: []const Step = &.{},
    side: bool = false,
    type: i32 = 0,
    distribute: []const u8 = "",
    pre_quests: []const i32 = &.{},
    reward_id: i32 = 0,
    min_level: i32 = 0,
    provide: std.json.Value = .null,
    provide_conditions: []const std.json.Value = &.{},
    active_actions: []const std.json.Value = &.{},
    finish_actions: []const std.json.Value = &.{},
    accept_actions: []const std.json.Value = &.{},
    pre_step_actions: []const std.json.Value = &.{},
    giver_entity_id: i64 = 0,
    save_configs: []const std.json.Value = &.{},
};

const File = struct {
    version: i32 = 1,
    quests: []const Quest = &.{},
};

arena: ArenaAllocator,
quests: []const Quest = &.{},
index: std.AutoHashMapUnmanaged(i32, usize) = .empty,

pub fn load(gpa: Allocator, io: Io) !StoryPlan {
    const content = try Io.Dir.readFileAlloc(Io.Dir.cwd(), io, path, gpa, Io.Limit.unlimited);
    defer gpa.free(content);

    var arena = ArenaAllocator.init(gpa);
    errdefer arena.deinit();

    const parsed = try std.json.parseFromSliceLeaky(
        File,
        arena.allocator(),
        content,
        .{ .ignore_unknown_fields = true, .allocate = .alloc_always },
    );

    var index: std.AutoHashMapUnmanaged(i32, usize) = .empty;
    for (parsed.quests, 0..) |quest, i| {
        // The parsed slices are owned by this arena and have not been published yet.
        for (@constCast(quest.steps)) |*step| {
            const fields = @import("../logic/helpers/quest_vars.zig");
            if (std.mem.eql(u8, step.cond_type, "FinishDungeon")) {
                const sub = fields.field(step.condition, "Condition");
                if (step.dungeon_id == 0 and step.dungeon_subtype == 0) {
                    step.dungeon_id = std.math.cast(i32, fields.intField(sub, "DungeonId", 0)) orelse 0;
                }
                if (step.dungeon_count == 0) step.dungeon_count = std.math.cast(i32, fields.intField(sub, "Count", 1)) orelse 1;
                step.is_exit_dungeon = step.is_exit_dungeon or fields.boolField(sub, "IsExitDungeon", false);
            } else if (step.arrival_id == 0 and std.mem.eql(u8, step.cond_type, "EnterDungeon")) {
                const enter = fields.field(step.condition, "EnterType");
                step.arrival_id = std.math.cast(i32, fields.intField(enter, "DungeonId", 0)) orelse 0;
                if (step.dungeon_subtype == 0) step.dungeon_subtype = std.math.cast(i32, fields.intField(enter, "DungeonSubType", 0)) orelse 0;
            }
        }
        try index.put(arena.allocator(), quest.id, i);
    }

    return .{
        .arena = arena,
        .quests = parsed.quests,
        .index = index,
    };
}

pub fn initEmpty(gpa: Allocator) StoryPlan {
    return .{ .arena = ArenaAllocator.init(gpa) };
}

pub fn deinit(plan: *StoryPlan) void {
    plan.arena.deinit();
}

pub fn get(plan: *const StoryPlan, quest_id: i32) ?*const Quest {
    const i = plan.index.get(quest_id) orelse return null;
    return &plan.quests[i];
}

pub fn getByOrder(plan: *const StoryPlan, order: usize) ?*const Quest {
    if (order >= plan.quests.len) return null;
    return &plan.quests[order];
}

pub fn orderOf(plan: *const StoryPlan, quest_id: i32) ?usize {
    return plan.index.get(quest_id);
}

pub fn nextQuest(plan: *const StoryPlan, quest_id: i32) ?*const Quest {
    const i = plan.index.get(quest_id) orelse return null;
    if (i + 1 >= plan.quests.len) return null;
    return &plan.quests[i + 1];
}
