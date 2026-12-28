const std = @import("std");
const pb = @import("proto").pb;
const mem = @import("../../mem.zig");
const Assets = @import("../../data/Assets.zig");
const FightPhotoInfo = @import("../../fs/FightPhotoInfo.zig");

pub fn isLevelFinished(info: FightPhotoInfo, level_id: i32) bool {
    return info.isLevelFinished(level_id);
}

pub fn isLevelUnlocked(
    info: FightPhotoInfo,
    cfg: Assets.DataTables.PhotoFightActivity,
) bool {
    if (info.isLevelFinished(cfg.Id)) return true;
    if (cfg.PreInstId == 0) return true;
    return info.isLevelFinished(cfg.PreInstId);
}

pub fn buildLevelData(
    info: FightPhotoInfo,
    cfg: Assets.DataTables.PhotoFightActivity,
) pb.LevelData {
    return .{
        .LevelId = cfg.Id,
        .InstId = cfg.InstId,
        .Roles = .empty,
        // Wire field 4 is the client's finished indicator (qLd > 0 means finished).
        .GroupId = if (info.isLevelFinished(cfg.Id)) 1 else 0,
        .IsUnlocked = isLevelUnlocked(info, cfg),
    };
}

pub fn buildLevelsForActivity(
    alloc: mem.Alloc,
    assets: *const Assets,
    info: FightPhotoInfo,
    activity_id: i32,
) !std.ArrayList(pb.LevelData) {
    var levels: std.ArrayList(pb.LevelData) = .empty;
    for (assets.tables.photo_fight_activity_group.items) |group| {
        if (group.ActivityId != activity_id) continue;
        for (group.Difficulty) |level_id| {
            const cfg = assets.tables.photo_fight_activity.getDataById(level_id) orelse continue;
            try levels.append(alloc.arena, buildLevelData(info, cfg));
        }
    }
    return levels;
}

pub fn buildLevelGroups(
    alloc: mem.Alloc,
    assets: *const Assets,
    info: FightPhotoInfo,
    activity_id: i32,
) !std.ArrayList(pb.LevelGroupData) {
    var groups: std.ArrayList(pb.LevelGroupData) = .empty;
    for (assets.tables.photo_fight_activity_group.items) |group| {
        if (group.ActivityId != activity_id) continue;
        var level_data: std.ArrayList(pb.LevelData) = .empty;
        for (group.Difficulty) |level_id| {
            const cfg = assets.tables.photo_fight_activity.getDataById(level_id) orelse continue;
            try level_data.append(alloc.arena, buildLevelData(info, cfg));
        }
        try groups.append(alloc.arena, .{
            .GroupId = group.Id,
            .OpenTime = 0,
            .EndTime = 0,
            .levels = level_data,
        });
    }
    return groups;
}

pub fn taskStateForLevel(info: FightPhotoInfo, task_id: i32, target_level_id: i32) pb.ActivityTaskState {
    if (info.isTaskRewarded(task_id)) return .ActivityTaskTaken;
    if (info.isLevelFinished(target_level_id)) return .ActivityTaskFinish;
    return .ActivityTaskRunning;
}

pub fn buildTaskData(
    alloc: mem.Alloc,
    assets: *const Assets,
    info: FightPhotoInfo,
    activity_id: i32,
) !std.ArrayList(pb.TaskData) {
    var tasks: std.ArrayList(pb.TaskData) = .empty;
    for (assets.tables.photo_fight_reward.items) |row| {
        if (row.ActivityId != activity_id) continue;
        try tasks.append(alloc.arena, .{
            .Id = row.Id,
            .Status = taskStateForLevel(info, row.Id, row.Target),
            .Progress = .empty,
        });
    }
    return tasks;
}

pub fn buildTaskStatuses(
    alloc: mem.Alloc,
    assets: *const Assets,
    info: FightPhotoInfo,
    activity_id: i32,
) !std.ArrayList(pb.FightPhotoTaskStatus) {
    var statuses: std.ArrayList(pb.FightPhotoTaskStatus) = .empty;
    for (assets.tables.photo_fight_reward.items) |row| {
        if (row.ActivityId != activity_id) continue;
        const state = taskStateForLevel(info, row.Id, row.Target);
        try statuses.append(alloc.arena, .{
            .s5n = row.Id,
            .H6n = @intFromEnum(state),
            .IE_ = .empty,
        });
    }
    return statuses;
}

pub fn buildActivityData(
    alloc: mem.Alloc,
    assets: *const Assets,
    info: FightPhotoInfo,
    activity_id: i32,
) !pb.FightPhotoActivityData {
    return .{
        .ActivityId = activity_id,
        .LevelGroups = try buildLevelGroups(alloc, assets, info, activity_id),
        .Tasks = try buildTaskData(alloc, assets, info, activity_id),
    };
}

pub fn findLevelByInstId(
    assets: *const Assets,
    inst_id: i32,
) ?Assets.DataTables.PhotoFightActivity {
    if (inst_id == 0) return null;
    for (assets.tables.photo_fight_activity.items) |cfg| {
        if (cfg.InstId == inst_id) return cfg;
    }
    return null;
}

pub fn findActivityIdForLevel(assets: *const Assets, level_id: i32) i32 {
    for (assets.tables.photo_fight_activity_group.items) |group| {
        for (group.Difficulty) |id| {
            if (id == level_id) return group.ActivityId;
        }
    }
    return 0;
}

pub fn findGroupIdForLevel(assets: *const Assets, level_id: i32) i32 {
    for (assets.tables.photo_fight_activity_group.items) |group| {
        for (group.Difficulty) |id| {
            if (id == level_id) return group.Id;
        }
    }
    return 0;
}
