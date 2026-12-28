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
    return false;
}

fn dataLessThan(_: void, a: pb.FragmentMemoryData, b: pb.FragmentMemoryData) bool {
    return a.Id < b.Id;
}
