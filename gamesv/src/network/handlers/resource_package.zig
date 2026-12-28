const pb = @import("proto").pb;
const std = @import("std");
const mem = @import("../../mem.zig");
const Transaction = @import("../handlers.zig").Transaction;
const PlayerQuestComponent = @import("../../logic/component/player/PlayerQuestComponent.zig");
const PlayerSideQuestComponent = @import("../../logic/component/player/PlayerSideQuestComponent.zig");

pub fn onClientPullResourcePackageRequest(
    txn: *Transaction(pb.ClientPullResourcePackageRequest),
    alloc: mem.Alloc,
    quest_comp: *const PlayerQuestComponent,
    side_quest: *const PlayerSideQuestComponent,
) !void {
    var finished: std.ArrayList(i32) = .empty;
    for (quest_comp.info.finished) |id| {
        if (!containsInt(finished.items, id)) try finished.append(alloc.arena, id);
    }
    for (side_quest.quest.info.finished) |id| {
        if (!containsInt(finished.items, id)) try finished.append(alloc.arena, id);
    }
    txn.respond(.{
        .ErrorId = .Success,
        .FinishMp4QuestIds = finished,
        .NeedConfirmQuestIds = std.ArrayList(i32).empty,
    });
}

fn containsInt(values: []const i32, needle: i32) bool {
    for (values) |value| {
        if (value == needle) return true;
    }
    return false;
}
