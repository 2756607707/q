const std = @import("std");
const pb = @import("proto").pb;
const Assets = @import("../../data/Assets.zig");
const PlayerBasicComponent = @import("../component/player/PlayerBasicComponent.zig");
const PlayerQuestComponent = @import("../component/player/PlayerQuestComponent.zig");
const PlayerSideQuestComponent = @import("../component/player/PlayerSideQuestComponent.zig");
const PhotoMemoryInfo = @import("../../fs/PhotoMemoryInfo.zig");
const condition_eval = @import("condition_eval.zig");

const Allocator = std.mem.Allocator;

pub fn buildItems(
    arena: Allocator,
    assets: *const Assets,
    basic_comp: *const PlayerBasicComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: ?*const PlayerSideQuestComponent,
    photo_info: PhotoMemoryInfo,
) !std.ArrayList(pb.FragmentMemoryItem) {
    var items: std.ArrayList(pb.FragmentMemoryItem) = .empty;
    try items.ensureTotalCapacity(arena, assets.tables.photo_memory_topic.items.len);

    const ctx: condition_eval.Ctx = .{
        .assets = assets,
        .basic_comp = basic_comp,
        .quest_comp = quest_comp,
        .side_quest_comp = side_quest_comp,
    };

    for (assets.tables.photo_memory_topic.items) |topic| {
        const topic_unlocked = condition_eval.evaluateGroup(ctx, topic.ConditionGroupId);
        var data: std.ArrayList(pb.FragmentMemoryData) = .empty;
        for (assets.tables.photo_memory_collect.items) |collect| {
            if (collect.TopicID != topic.Id) continue;
            const rewarded = photo_info.isRewarded(collect.Id);
            // The panel judges a row exactly as claimRewards does, so what the
            // client shows as claimable is always claimable.
            const unlocked = rewarded or (topic_unlocked and collectUnlocked(ctx, collect));
            var flag: i32 = 0;
            if (unlocked) flag |= 1;
            if (rewarded) flag |= 2;
            try data.append(arena, .{
                .Id = collect.Id,
                .Flag = flag,
                .FinishTime = 0,
            });
        }
        std.mem.sort(pb.FragmentMemoryData, data.items, {}, dataLessThan);

        items.appendAssumeCapacity(.{
            .Id = topic.Id,
            .Data = data,
            .IsUnlock = topic_unlocked,
        });
    }

    return items;
}

pub fn collectUnlocked(ctx: condition_eval.Ctx, collect: Assets.DataTables.PhotoMemoryCollect) bool {
    if (collect.QuestId != 0) {
        return questFinished(ctx, collect.QuestId);
    }
    if (collect.QuestIdList.len != 0) {
        for (collect.QuestIdList) |quest_id| {
            if (!questFinished(ctx, quest_id)) return false;
        }
        return true;
    }
    return true;
}

fn questFinished(ctx: condition_eval.Ctx, quest_id: i32) bool {
    if (ctx.quest_comp) |comp| {
        if (comp.info.hasFinished(quest_id)) return true;
    }
    if (ctx.side_quest_comp) |side| {
        if (side.quest.info.hasFinished(quest_id)) return true;
    }
    // A quest outside StoryPlan can never be finished server-side, so these rows
    // stay locked rather than being unlocked "for display" and rejected on claim.
    return false;
}

pub const RewardClaim = struct { code: pb.ErrorCode, rewarded: []const i32, info: PhotoMemoryInfo };

/// Claims each requested collect's authored DropId when the collect is
/// unlocked (topic gate strict + quest gate strict) and not yet rewarded. The
/// inventory grant and the photo_info "rewarded" ledger commit in one
/// transaction. The new ledger slice is allocated from Gpa (NOT the per-message
/// arena) so it survives arena.reset; on Success the caller must deinit the
/// previous component slice and take `.info`. Uplink PhotoMemoryRewardRequest.
pub fn claimRewards(astro_ctx: @import("simple_activity2.zig").Ctx, photo_info: PhotoMemoryInfo, requested: []const i32) !RewardClaim {
    const ctx = astro_ctx;
    if (requested.len == 0) return .{ .code = .RequestParamError, .rewarded = &.{}, .info = photo_info };
    // Topic gate stays STRICT. A lenient topic gate looks harmless but opens
    // real payouts: topics 101/103 are single-member `[NewQuestState 11900018]`
    // groups, and a lenient gate short-circuits their member to true; their
    // collects 10101-10109 have NO own-quest refs, so a fresh account could
    // claim nine rows (~180k cash) with zero progress. (11900018 itself is now
    // a planned System side quest, so a freshly built StoryPlan can finish it -
    // the hole is the lenient shortcut, not the quest's absence.) Do not
    // reintroduce leniency on any path that pays out.
    const cond = @import("simple_activity2.zig").buildConditionCtx(
        ctx.assets,
        ctx.basic_comp,
        ctx.inventory_comp,
        ctx.quest_comp,
        ctx.side_quest_comp,
        ctx.echo_comp,
    );
    // Work on a Gpa-owned copy of the ledger so we never hand the component an
    // arena slice that dies at the next arena.reset.
    var rewarded_list: std.ArrayList(i32) = .empty;
    for (photo_info.rewarded) |id| try rewarded_list.append(ctx.alloc.gpa, id);
    // NB: the early returns below return a *value* (not an error), so errdefer
    // would not fire - each one must free the list explicitly.
    var pending_drops: std.ArrayList(i32) = .empty;
    var claimed: std.ArrayList(i32) = .empty;
    for (requested) |collect_id| {
        if (containsI32(rewarded_list.items, collect_id)) continue;
        var collect: ?Assets.DataTables.PhotoMemoryCollect = null;
        for (ctx.assets.tables.photo_memory_collect.items) |row| {
            if (row.Id == collect_id) { collect = row; break; }
        }
        const row = collect orelse {
            rewarded_list.deinit(ctx.alloc.gpa);
            return .{ .code = .RequestParamError, .rewarded = &.{}, .info = photo_info };
        };
        const topic_locked = blk: {
            for (ctx.assets.tables.photo_memory_topic.items) |topic| {
                if (topic.Id != row.TopicID) continue;
                break :blk !condition_eval.evaluateGroup(cond, topic.ConditionGroupId);
            }
            break :blk true;
        };
        if (topic_locked or !collectUnlocked(cond, row)) {
            rewarded_list.deinit(ctx.alloc.gpa);
            return .{ .code = .RequestParamError, .rewarded = &.{}, .info = photo_info };
        }
        try rewarded_list.append(ctx.alloc.gpa, collect_id);
        if (row.DropId > 0) try pending_drops.append(ctx.alloc.arena, row.DropId);
        try claimed.append(ctx.alloc.arena, collect_id);
    }
    if (claimed.items.len == 0) {
        rewarded_list.deinit(ctx.alloc.gpa);
        return .{ .code = .Success, .rewarded = &.{}, .info = photo_info };
    }
    // PhotoMemoryInfo.deinit frees via zon.parse.free, which frees exactly
    // len(elem)*len - so the stored ledger must be an exact-size Gpa allocation,
    // not an ArrayList buffer (that one has capacity>len and dies on "Invalid
    // free").
    const ledger = ctx.alloc.gpa.dupe(i32, rewarded_list.items) catch {
        rewarded_list.deinit(ctx.alloc.gpa);
        return .{ .code = .InternalError, .rewarded = &.{}, .info = photo_info };
    };
    rewarded_list.deinit(ctx.alloc.gpa);
    var new_info = photo_info;
    new_info.rewarded = ledger;
    const save = photoMemorySave(ctx.alloc.arena, ctx.player_id, new_info) catch {
        ctx.alloc.gpa.free(ledger);
        return .{ .code = .InternalError, .rewarded = &.{}, .info = photo_info };
    };
    _ = @import("activity_reward.zig").grantDropsWithSaves(ctx.reward(), pending_drops.items, &.{save}) catch |err| {
        log.err("photo memory reward failed: {t}", .{err});
        ctx.alloc.gpa.free(ledger);
        return .{ .code = .InternalError, .rewarded = &.{}, .info = photo_info };
    };
    return .{ .code = .Success, .rewarded = claimed.items, .info = new_info };
}

fn containsI32(items: []const i32, v: i32) bool {
    for (items) |x| if (x == v) return true;
    return false;
}

fn photoMemorySave(arena: Allocator, player_id: i32, info: PhotoMemoryInfo) !@import("common").FileSystem.Save {
    return .{
        .path = try std.fmt.allocPrint(arena, "player/{d}/{s}", .{ player_id, PhotoMemoryInfo.data_path }),
        .content = try @import("../../fs/file_util.zig").serializeZon(arena, info),
    };
}

const log = std.log.scoped(.photo_memory);

fn dataLessThan(_: void, a: pb.FragmentMemoryData, b: pb.FragmentMemoryData) bool {
    return a.Id < b.Id;
}
