const std = @import("std");
const pb = @import("proto").pb;
const Assets = @import("../../data/Assets.zig");
const PlayerBasicComponent = @import("../component/player/PlayerBasicComponent.zig");
const PlayerInventoryComponent = @import("../component/player/PlayerInventoryComponent.zig");
const PlayerQuestComponent = @import("../component/player/PlayerQuestComponent.zig");
const PlayerSideQuestComponent = @import("../component/player/PlayerSideQuestComponent.zig");
const PlayerEchoComponent = @import("../component/player/PlayerEchoComponent.zig");
const PlayerWorldComponent = @import("../component/player/PlayerWorldComponent.zig");
const condition_eval = @import("condition_eval.zig");

pub const Context = struct {
    assets: *const Assets,
    basic_comp: *const PlayerBasicComponent,
    inventory_comp: ?*const PlayerInventoryComponent = null,
    quest_comp: ?*const PlayerQuestComponent = null,
    side_quest_comp: ?*const PlayerSideQuestComponent = null,
    echo_comp: ?*const PlayerEchoComponent = null,
    world_comp: ?*const PlayerWorldComponent = null,
    now_ms: i64 = 0,
};

fn evalCtx(ctx: *const Context) condition_eval.Ctx {
    return .{
        .assets = ctx.assets,
        .basic_comp = ctx.basic_comp,
        .inventory_comp = ctx.inventory_comp,
        .quest_comp = ctx.quest_comp,
        .side_quest_comp = ctx.side_quest_comp,
        .echo_comp = ctx.echo_comp,
        .world_comp = ctx.world_comp,
        .now_ms = ctx.now_ms,
    };
}

pub fn groupSatisfied(ctx: *const Context, group_id: i32) bool {
    if (group_id == 0) return true;
    return condition_eval.evaluateGroup(evalCtx(ctx), group_id);
}

fn contains(values: []const i32, needle: i32) bool {
    for (values) |value| {
        if (value == needle) return true;
    }
    return false;
}

pub fn finishedConditionIds(
    ctx: *const Context,
    alloc: std.mem.Allocator,
    group_id: i32,
) !std.ArrayList(i32) {
    var ids: std.ArrayList(i32) = .empty;
    if (group_id == 0) return ids;
    const eval_ctx = evalCtx(ctx);
    if (ctx.assets.tables.condition_group.getDataById(group_id)) |group| {
        for (group.GroupId) |condition_id| {
            if (contains(ids.items, condition_id)) continue;
            if (condition_eval.evaluateCondition(eval_ctx, condition_id, 0)) {
                try ids.append(alloc, condition_id);
            }
        }
    } else if (ctx.assets.tables.condition.getDataById(group_id) != null) {
        if (condition_eval.evaluateCondition(eval_ctx, group_id, 0)) {
            try ids.append(alloc, group_id);
        }
    }
    return ids;
}

pub fn questFinished(ctx: *const Context, quest_id: i32) bool {
    if (quest_id <= 0) return false;
    if (ctx.quest_comp) |comp| {
        if (comp.info.hasFinished(quest_id)) return true;
    }
    if (ctx.side_quest_comp) |comp| {
        if (comp.quest.info.hasFinished(quest_id)) return true;
    }
    // This helper only drives the trails panel's state display (zone/branch/
    // fun-fact completion); it never pays out. Quest ids with no StoryPlan entry
    // belong to systems the server does not drive, so they can never reach
    // `hasFinished`. Reporting them as "done" lets the 6 zones ever reach
    // Completed instead of showing Unlocked forever. (116 of the 192
    // WanderingTrailsBGroup QuestTreeNodeIds are absent from StoryPlan.)
    if (ctx.assets.story.get(quest_id) == null) return true;
    return false;
}

fn zoneCompleted(ctx: *const Context, zone_id: i32) bool {
    var total: usize = 0;
    for (ctx.assets.tables.wandering_trails_b_group.items) |group| {
        if (group.ZoneId != zone_id) continue;
        for (group.QuestTreeNodeIds) |branch_id| {
            total += 1;
            if (!questFinished(ctx, branch_id)) return false;
        }
    }
    return total > 0;
}

pub fn zoneState(ctx: *const Context, zone_id: i32, unlock_group: i32) pb.WanderingTrailsState {
    if (!groupSatisfied(ctx, unlock_group)) return .WanderingTrailsLocked;
    if (zoneCompleted(ctx, zone_id)) return .WanderingTrailsCompleted;
    return .WanderingTrailsUnlocked;
}

pub fn branchState(ctx: *const Context, branch_id: i32, unlock_group: i32) pb.WanderingTrailsState {
    if (!groupSatisfied(ctx, unlock_group)) return .WanderingTrailsLocked;
    if (questFinished(ctx, branch_id)) return .WanderingTrailsCompleted;
    return .WanderingTrailsUnlocked;
}

pub fn funFactState(
    ctx: *const Context,
    unlock_group: i32,
    finish_group: i32,
) pb.WanderingTrailsState {
    if (!groupSatisfied(ctx, unlock_group)) return .WanderingTrailsLocked;
    if (groupSatisfied(ctx, finish_group)) return .WanderingTrailsCompleted;
    return .WanderingTrailsUnlocked;
}
