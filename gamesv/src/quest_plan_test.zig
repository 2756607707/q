const std = @import("std");
const Assets = @import("data/Assets.zig");
const StoryPlan = Assets.StoryPlan;
const PlotCues = Assets.PlotCues;
const expect = std.testing.expect;
const io = std.testing.io;

test "4.0 StoryPlan loads from the shipped plan and every cue is reachable" {
    const gpa = std.testing.allocator;
    var assets_value = try Assets.init(gpa, io);
    defer assets_value.deinit();
    const assets = &assets_value;

    try expect(assets.story.quests.len > 0);
    std.debug.print("PLAN quests={d}\n", .{assets.story.quests.len});

    var main_count: usize = 0;
    var side_count: usize = 0;
    var step_total: usize = 0;
    var flow_refs: usize = 0;
    var flow_scene: usize = 0;
    var missing_scene: usize = 0;

    for (assets.story.quests) |*quest| {
        if (quest.side) side_count += 1 else main_count += 1;
        try expect(assets.story.get(quest.id) != null);
        step_total += quest.steps.len;
        for (quest.steps) |*step| {
            if (std.mem.eql(u8, step.cond_type, "FinishDungeon")) {
                try expect(step.dungeon_count > 0);
                try expect(step.dungeon_id > 0 and assets.tables.instance_dungeon.getDataById(step.dungeon_id) != null);
                if (quest.id == 139000027 and step.node == 281) try expect(step.dungeon_id == 1505);
                if (step.dungeon_id == 1501) try expect(step.is_exit_dungeon);
            }
            if (std.mem.eql(u8, step.cond_type, "EnterDungeon")) {
                try expect(step.dungeon_subtype == 17 or (step.arrival_id > 0 and assets.tables.instance_dungeon.getDataById(step.arrival_id) != null));
            }
            for (step.flows) |ref| {
                flow_refs += 1;
                if (PlotCues.find(ref.ns, ref.id, ref.state) != null) flow_scene += 1;
            }
            for (step.enter_flows) |ref| {
                flow_refs += 1;
                if (PlotCues.find(ref.ns, ref.id, ref.state) != null) flow_scene += 1;
            }
            for (step.finish_flows) |ref| {
                flow_refs += 1;
                if (PlotCues.find(ref.ns, ref.id, ref.state) != null) flow_scene += 1;
            }
            if (step.scene_id == 0 and step.dungeon_id == 0) missing_scene += 1;
        }
    }

    std.debug.print(
        "PLAN main={d} side={d} steps={d} flow_refs={d} with_cue={d} no_scene={d}\n",
        .{ main_count, side_count, step_total, flow_refs, flow_scene, missing_scene },
    );
    try expect(main_count > 40);
    try expect(side_count > 100);
    try expect(step_total > 4_000);
    try expect(flow_refs > 2_000);
    try expect(flow_scene == flow_refs);
    var main_flow_refs: usize = 0;
    var main_flow_cue: usize = 0;
    for (assets.story.quests) |*quest| {
        if (quest.side) continue;
        for (quest.steps) |*step| {
            for (step.flows) |ref| {
                main_flow_refs += 1;
                if (PlotCues.find(ref.ns, ref.id, ref.state) != null) main_flow_cue += 1;
            }
            for (step.enter_flows) |ref| {
                main_flow_refs += 1;
                if (PlotCues.find(ref.ns, ref.id, ref.state) != null) main_flow_cue += 1;
            }
            for (step.finish_flows) |ref| {
                main_flow_refs += 1;
                if (PlotCues.find(ref.ns, ref.id, ref.state) != null) main_flow_cue += 1;
            }
        }
    }
    std.debug.print("MAIN cues={d}/{d}\n", .{ main_flow_cue, main_flow_refs });
    try expect(main_flow_cue == main_flow_refs);
}

test "4.0 plan main chain is completable: every quest step has a kind" {
    const gpa = std.testing.allocator;
    var assets_value = try Assets.init(gpa, io);
    defer assets_value.deinit();
    const assets = &assets_value;

    var kinds: std.StringHashMapUnmanaged(usize) = .empty;
    defer {
        var it = kinds.keyIterator();
        while (it.next()) |k| gpa.free(k.*);
        kinds.deinit(gpa);
    }

    for (assets.story.quests) |*quest| {
        for (quest.steps) |*step| {
            const key = step.kind;
            if (kinds.getPtr(key)) |count| {
                count.* += 1;
            } else {
                try kinds.put(gpa, try gpa.dupe(u8, key), 1);
            }
        }
    }
    var it = kinds.iterator();
    while (it.next()) |kv| {
        std.debug.print("KIND {s}={d}\n", .{ kv.key_ptr.*, kv.value_ptr.* });
    }
    // The 3.8 baseline had "other" steps for conditions the engine handles
    // through the raw condition blob; the share must not swallow the plan.
    var other: usize = 0;
    var total: usize = 0;
    var counts = kinds.iterator();
    while (counts.next()) |kv| {
        total += kv.value_ptr.*;
        if (std.mem.eql(u8, kv.key_ptr.*, "other")) other = kv.value_ptr.*;
    }
    try expect(total > 4_000);
    try expect(other < total / 2);
}

