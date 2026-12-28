const Assets = @This();
const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;

pub const DataTables = @import("DataTables.zig");
pub const FsmGraphRegistry = @import("FsmGraphRegistry.zig");
pub const StoryPlan = @import("StoryPlan.zig");
pub const WorldIndex = @import("WorldIndex.zig");

tables: DataTables,
fsm_graphs: FsmGraphRegistry,
story: StoryPlan,
world: WorldIndex,

pub fn init(gpa: Allocator, io: Io) !Assets {
    var tables = try DataTables.load(gpa, io);
    errdefer tables.deinit();
    var story = StoryPlan.load(gpa, io) catch |err| blk: {
        std.log.warn("failed to load story plan: {t}", .{err});
        break :blk StoryPlan.initEmpty(gpa);
    };
    errdefer story.deinit();
    var fsm_graphs = try FsmGraphRegistry.init(gpa, &tables);
    errdefer fsm_graphs.deinit();
    var world = try WorldIndex.build(tables.arena.allocator(), &tables);
    errdefer world.deinit(tables.arena.allocator());
    return .{
        .fsm_graphs = fsm_graphs,
        .tables = tables,
        .story = story,
        .world = world,
    };
}

pub fn deinit(assets: *Assets) void {
    assets.story.deinit();
    assets.world.deinit(assets.tables.arena.allocator());
    assets.fsm_graphs.deinit();
    assets.tables.deinit();
}
