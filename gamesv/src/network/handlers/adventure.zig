const std = @import("std");
const pb = @import("proto").pb;
const mem = @import("../../mem.zig");
const Assets = @import("../../data/Assets.zig");
const Transaction = @import("../handlers.zig").Transaction;

const ManualPayload = struct {
    data: pb.AdventureManualData,
    targets: std.ArrayList(pb.DetectionTarget),
    rewards: std.ArrayList(pb.AdventureRewardData),
    unlocks: pb.DetectionUnlock,
    silent_map: std.ArrayList(pb.MapEntry(i32, pb.SlientFirstAwardState)),
    silence_cfg: std.ArrayList(pb.AdventureDetectionConfig),
    dungeon_cfg: std.ArrayList(pb.AdventureDetectionConfig),
};

fn buildManualPayload(assets: *const Assets, alloc: mem.Alloc) !ManualPayload {
    var tasks: std.ArrayList(pb.AdventreTask) = .empty;
    for (assets.tables.adventure_task.items) |task| {
        try tasks.append(alloc.arena, .{
            .Id = task.Id,
            .State = .UnFinish,
            .AdventreProgress = 0,
        });
    }

    var chapters: std.ArrayList(i32) = .empty;
    var rewards: std.ArrayList(pb.AdventureRewardData) = .empty;
    for (assets.tables.adventure_task_chapter.items) |chapter| {
        try chapters.append(alloc.arena, chapter.Id);
        try rewards.append(alloc.arena, .{ .DropId = chapter.DropIds, .Items = .empty });
    }

    var monster_ids: std.ArrayList(i32) = .empty;
    var dungeon_ids: std.ArrayList(i32) = .empty;
    var silent_ids: std.ArrayList(i32) = .empty;
    var targets: std.ArrayList(pb.DetectionTarget) = .empty;
    var silent_map: std.ArrayList(pb.MapEntry(i32, pb.SlientFirstAwardState)) = .empty;
    var silence_cfg: std.ArrayList(pb.AdventureDetectionConfig) = .empty;
    var dungeon_cfg: std.ArrayList(pb.AdventureDetectionConfig) = .empty;

    for (assets.tables.monster_detection.items) |monster| {
        try monster_ids.append(alloc.arena, monster.Id);
        try targets.append(alloc.arena, .{
            .Id = monster.Id,
            .Type = .NormalMonster,
            .UnlockState = true,
            .RefresherTime = 0,
            .DetectionId = monster.Id,
            .IsTrace = 0,
        });
    }
    for (assets.tables.dungeon_detection.items) |dungeon| {
        try dungeon_ids.append(alloc.arena, dungeon.Id);
        try targets.append(alloc.arena, .{
            .Id = dungeon.Id,
            .Type = .Dungeon,
            .UnlockState = true,
            .RefresherTime = 0,
            .DetectionId = dungeon.Id,
            .IsTrace = 0,
        });
        try dungeon_cfg.append(alloc.arena, .{
            .Id = dungeon.Id,
            .EffectBeginTime = 0,
            .EffectEndTime = 0,
        });
    }
    for (assets.tables.silent_area_detection.items) |area| {
        try silent_ids.append(alloc.arena, area.Id);
        try targets.append(alloc.arena, .{
            .Id = area.Id,
            .Type = .SilentArea,
            .UnlockState = true,
            .RefresherTime = 0,
            .DetectionId = area.Id,
            .IsTrace = 0,
        });
        try silent_map.append(alloc.arena, .{ .key = area.Id, .value = .NotUnlock });
        try silence_cfg.append(alloc.arena, .{
            .Id = area.Id,
            .EffectBeginTime = 0,
            .EffectEndTime = 0,
        });
    }

    return .{
        .data = .{
            .AdventreTask = tasks,
            .NowChapter = 1,
            .ReceivedChapter = 0,
            .UnlockChapters = chapters,
            .RewardChapters = .empty,
        },
        .targets = targets,
        .rewards = rewards,
        .unlocks = .{
            .MonsterDetectionIds = monster_ids,
            .DungeonDetectionIds = dungeon_ids,
            .SilentAreaDetectionIds = silent_ids,
        },
        .silent_map = silent_map,
        .silence_cfg = silence_cfg,
        .dungeon_cfg = dungeon_cfg,
    };
}

pub fn onAdventureManualRequest(
    txn: *Transaction(pb.AdventureManualRequest),
    assets: *const Assets,
    alloc: mem.Alloc,
) !void {
    const payload = try buildManualPayload(assets, alloc);
    txn.respond(.{
        .ErrorCode = .Success,
        .AdventureManualData = payload.data,
        .DetectionTarget = payload.targets,
        .AdventureRewardData = payload.rewards,
        .DetectionUnlocks = payload.unlocks,
        .SlientFirstAwardMap = payload.silent_map,
        .SilenceAreaConfigs = payload.silence_cfg,
        .DungeonDetections = payload.dungeon_cfg,
    });
}

pub fn onAdventureManualDataRequest(
    txn: *Transaction(pb.AdventureManualDataRequest),
    assets: *const Assets,
    alloc: mem.Alloc,
) !void {
    const payload = try buildManualPayload(assets, alloc);
    txn.respond(.{
        .ErrorCode = .Success,
        .AdventureManualData = payload.data,
    });
}

pub fn onGetDetectionLabelInfoRequest(
    txn: *Transaction(pb.GetDetectionLabelInfoRequest),
    assets: *const Assets,
    alloc: mem.Alloc,
) !void {
    var guide_ids: std.ArrayList(i32) = .empty;
    var text_ids: std.ArrayList(i32) = .empty;
    for (assets.tables.guide_group.items) |group| try guide_ids.append(alloc.arena, group.Id);
    for (assets.tables.detection_text.items) |text| try text_ids.append(alloc.arena, text.Id);
    txn.respond(.{
        .UnlockLabelInfo = .{
            .UnlockedGuideIds = guide_ids,
            .UnlockedDetectionTextIds = text_ids,
        },
    });
}

