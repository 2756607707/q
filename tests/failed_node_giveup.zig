const std = @import("std");
const pb = @import("proto").pb;
const Assets = @import("data/Assets.zig");
const Scene = @import("logic/Scene.zig");
const QuestInfo = @import("fs/QuestInfo.zig");
const AssetsT = @import("data/Assets.zig");
const QuestComp = @import("logic/component/player/PlayerQuestComponent.zig");
const SideComp = @import("logic/component/player/PlayerSideQuestComponent.zig");
const basic_mod = @import("logic/component/player/PlayerBasicComponent.zig");
const inv_mod = @import("logic/component/player/PlayerInventoryComponent.zig");
const world_mod = @import("logic/component/player/PlayerWorldComponent.zig");
const scene_mod = @import("logic/component/player/PlayerSceneComponent.zig");
const dungeon_mod = @import("logic/component/player/PlayerDungeonComponent.zig");
const EventQueue = @import("logic/EventQueue.zig");
const bt_extra = @import("network/handlers/bt_extra.zig");
const quest_runner = @import("logic/quest_runner.zig");
const Tx = @import("network/handlers.zig").Transaction;
const expect = std.testing.expect;
const io = std.testing.io;

// 29936 must only record the failure, and 18051 must restart the failed step
// instead of completing it. Both are otherwise unreachable from the wire in
// this tree: no StoryPlan step node is a QuestFailed configuration node (all
// 104 give-up-able ones live under a dungeon/level-play behavior tree), so the
// only honest end-to-end state is "current story step". The injected case
// below drives exactly the states those handlers check, with no product hook.

fn findStoryStep(assets: *const Assets) ?struct { quest: i32, node: i32 } {
    for (assets.story.quests) |quest| {
        if (quest.side) continue;
        if (quest.steps.len < 2) continue;
        for (quest.steps) |step| {
            if (step.node <= 0) continue;
            // A plain condition step the give-up path can re-enter without a
            // flow; that is the shape the client restart produces.
            if (std.mem.eql(u8, step.kind, "flow")) continue;
            if (step.cond_type.len != 0 and std.mem.eql(u8, step.cond_type, "PlayFlow")) continue;
            return .{ .quest = quest.id, .node = step.node };
        }
    }
    return null;
}

test "29936 records the failed node and 18051 restarts the step without completing it" {
    const gpa = std.testing.allocator;
    var assets_value = try Assets.init(gpa, io);
    defer assets_value.deinit();
    const assets = &assets_value;

    var temp = std.testing.tmpDir(.{});
    defer temp.cleanup();
    var pool = std.heap.ArenaAllocator.init(gpa);
    defer pool.deinit();
    const a = pool.allocator();
    var fs = try @import("common").FileSystem.init(a, io, try std.fmt.allocPrint(a, ".zig-cache/tmp/{s}", .{temp.sub_path}));
    defer fs.deinit();

    const case = findStoryStep(assets) orelse return error.NoStoryStep;
    std.debug.print("GIVEUP fixture quest={d} node={d}\n", .{ case.quest, case.node });

    var quest = try QuestComp.init(a, &fs, 42);
    defer quest.deinit(a);
    var side = try SideComp.init(a, &fs, 42);
    defer side.deinit(a);
    var basic = try basic_mod.init(a, &fs, 42);
    defer basic.deinit(a);
    var inv = try inv_mod.init(a, &fs, assets, 42);
    defer inv.deinit(a);
    var scene_comp = try scene_mod.init(a, &fs, 42);
    defer scene_comp.deinit(a);
    var world = try world_mod.init(a, &fs, 42);
    defer world.deinit(a);
    var dungeon = try dungeon_mod.init(a, &fs, 42);
    defer dungeon.deinit(a);

    // Drive the component into "active on this step" without touching the
    // product's quest start (the test only needs the stored current step).
    quest.info.current = case.quest;
    quest.info.step = 0;
    if (assets.story.get(case.quest).?.steps.len < 1) return error.NoStep;
    quest.step_index = 0;
    quest.active = true;

    const scene: Scene = .{ .player_id = 42, .instance_id = 2502, .instance = .{}, .formation_info = .{}, .explore_tools_info = .{} };
    var scene_opt: ?Scene = scene;
    var events: EventQueue = .{ .arena = a };

    const Frame = @import("network.zig").OwnedFrame;
    var frames: [512]Frame = undefined;
    var out = std.Io.Queue(Frame).init(&frames);
    var work: std.Io.Event = .unset;
    var conn: @import("network/Connection.zig") = .{ .outbound = &out, .transport_work = &work };

    // The node the handler must accept is the one stored as the current step.
    const stored_node = assets.story.get(case.quest).?.steps[@intCast(quest.info.step)].node;

    // 29936 with the stored current node: accepted and recorded, no step
    // written (the quest must still be on the same step).
    var failed: Tx(pb.SubmitFailedNodeRequest) = .{ .conn = &conn, .rpc_id = 1, .message = .{
        .TreeIncId = case.quest,
        .NodeId = stored_node,
        .TreeOwnerId = 0,
    }, .response = null };
    try bt_extra.onSubmitFailedNodeRequest(&failed, &scene_opt, &quest, &side, assets);
    try expect(failed.response != null);
    try expect(failed.response.?.ErrorCode == .Success);
    try expect(quest.failed_node == stored_node);
    try expect(!quest.info.hasNodeHistory(case.quest, stored_node));
    try expect(quest.info.step == 0);

    // A stale/forged node id is refused and does not become a give-up point.
    var forged: Tx(pb.SubmitFailedNodeRequest) = .{ .conn = &conn, .rpc_id = 2, .message = .{
        .TreeIncId = case.quest,
        .NodeId = stored_node + 4242,
        .TreeOwnerId = 0,
    }, .response = null };
    try bt_extra.onSubmitFailedNodeRequest(&forged, &scene_opt, &quest, &side, assets);
    try expect(forged.response.?.ErrorCode != .Success);
    try expect(quest.failed_node == stored_node);

    // 18051 on the recorded node: success, step restarted, never completed.
    var give_up: Tx(pb.BehaviorTreeGiveUpRequest) = .{ .conn = &conn, .rpc_id = 3, .message = .{
        .NodeId = stored_node,
        .TreeIncId = case.quest,
        .TreeOwnerId = 0,
    }, .response = null };
    try bt_extra.onBehaviorTreeGiveUpRequest(
        &give_up, &scene_opt, &quest, &side, &scene_comp, &basic, &inv, &world, &dungeon,
        &conn, &fs, assets, &events, .{ .gpa = a, .arena = a }, io,
    );
    try expect(give_up.response != null);
    const code: ?pb.ErrorCode = give_up.response.?.ErrorCode;
    std.debug.print("GIVEUP 18051 code={s} step={d} history={} failed={d} active={}\n", .{
        if (code) |c| @tagName(c) else "null",
        quest.info.step,
        quest.info.hasNodeHistory(case.quest, stored_node),
        quest.failed_node,
        quest.active,
    });
    try expect(code == .Success);
    try expect(!quest.info.hasNodeHistory(case.quest, stored_node));
    try expect(quest.info.step == 0);
    try expect(quest.failed_node == 0);

    // The step restarted once; the give-up entry point did not write the step
    // as complete, so the condition can still be met on the retried attempt.
    var files: [512]Frame = undefined;
    while (true) {
        const n = try out.get(io, &files, 0);
        if (n == 0) break;
        for (files[0..n]) |frame| a.free(frame.bytes);
    }
}

test "18051 on a node that is not the current step is refused" {
    const gpa = std.testing.allocator;
    var assets_value = try Assets.init(gpa, io);
    defer assets_value.deinit();
    const assets = &assets_value;
    var temp = std.testing.tmpDir(.{});
    defer temp.cleanup();
    var pool = std.heap.ArenaAllocator.init(gpa);
    defer pool.deinit();
    const a = pool.allocator();
    var fs = try @import("common").FileSystem.init(a, io, try std.fmt.allocPrint(a, ".zig-cache/tmp/{s}", .{temp.sub_path}));
    defer fs.deinit();

    const case = findStoryStep(assets) orelse return error.NoStoryStep;
    var quest = try QuestComp.init(a, &fs, 42);
    defer quest.deinit(a);
    var side = try SideComp.init(a, &fs, 42);
    defer side.deinit(a);
    quest.info.current = case.quest;
    quest.active = true;

    const scene: Scene = .{ .player_id = 42, .instance_id = 2502, .instance = .{}, .formation_info = .{}, .explore_tools_info = .{} };
    var scene_opt: ?Scene = scene;

    const Frame = @import("network.zig").OwnedFrame;
    var frames: [512]Frame = undefined;
    var out = std.Io.Queue(Frame).init(&frames);
    var work: std.Io.Event = .unset;
    var conn: @import("network/Connection.zig") = .{ .outbound = &out, .transport_work = &work };
    var basic = try basic_mod.init(a, &fs, 42);
    defer basic.deinit(a);
    var inv = try inv_mod.init(a, &fs, assets, 42);
    defer inv.deinit(a);
    var scene_comp = try scene_mod.init(a, &fs, 42);
    defer scene_comp.deinit(a);
    var world = try world_mod.init(a, &fs, 42);
    defer world.deinit(a);
    var dungeon = try dungeon_mod.init(a, &fs, 42);
    defer dungeon.deinit(a);
    var events: EventQueue = .{ .arena = a };

    const stored_node = assets.story.get(case.quest).?.steps[@intCast(quest.info.step)].node;
    var give_up: Tx(pb.BehaviorTreeGiveUpRequest) = .{ .conn = &conn, .rpc_id = 4, .message = .{
        .NodeId = stored_node + 777,
        .TreeIncId = case.quest,
        .TreeOwnerId = 0,
    }, .response = null };
    try bt_extra.onBehaviorTreeGiveUpRequest(
        &give_up, &scene_opt, &quest, &side, &scene_comp, &basic, &inv, &world, &dungeon,
        &conn, &fs, assets, &events, .{ .gpa = a, .arena = a }, io,
    );
    try expect(give_up.response.?.ErrorCode != .Success);
    try expect(quest.info.step == 0);
}
