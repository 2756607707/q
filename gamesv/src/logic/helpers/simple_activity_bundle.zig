const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const mem = @import("../../mem.zig");
const Assets = @import("../../data/Assets.zig");
const ActivityProgressInfo = @import("../../fs/ActivityProgressInfo.zig");
const InventoryInfo = @import("../../fs/InventoryInfo.zig");
const activity_progress = @import("activity_progress.zig");
const Reward = @import("reward.zig");
const Connection = @import("../../network/Connection.zig");
const quest_reward = @import("quest_reward.zig");
const EventQueue = @import("../EventQueue.zig");
const file_util = @import("../../fs/file_util.zig");
const PlayerBasicComponent = @import("../component/player/PlayerBasicComponent.zig");
const PlayerInventoryComponent = @import("../component/player/PlayerInventoryComponent.zig");
const PlayerQuestComponent = @import("../component/player/PlayerQuestComponent.zig");
const PlayerSideQuestComponent = @import("../component/player/PlayerSideQuestComponent.zig");
const PlayerRoleComponent = @import("../component/player/PlayerRoleComponent.zig");
const PlayerWeaponComponent = @import("../component/player/PlayerWeaponComponent.zig");
const PlayerEchoComponent = @import("../component/player/PlayerEchoComponent.zig");
const LinkageReward = @import("../../data/tables/LinkageReward.zig");
const NewbieCourseV2 = @import("../../data/tables/NewbieCourseV2.zig");
const NewbieMainActTab = @import("../../data/tables/NewbieMainActTab.zig");
const NewbieMainActTask = @import("../../data/tables/NewbieMainActTask.zig");
const NewbieMainActReward = @import("../../data/tables/NewbieMainActReward.zig");

const FileSystem = common.FileSystem;
const log = std.log.scoped(.simple_activity);

pub const group_role_gift: i32 = 31;
pub const group_role_give: i32 = 32;
pub const group_linkage_normal: i32 = 33;
pub const group_linkage_keep: i32 = 34;
pub const group_newbie_course: i32 = 35;
pub const group_newbie_course_v2: i32 = 36;
pub const group_newbie_main_score: i32 = 37;

fn loadInfo(fs: *FileSystem, allocator: std.mem.Allocator, player_id: i32) ActivityProgressInfo {
    return activity_progress.load(fs, allocator, player_id) catch |err| blk: {
        log.warn("failed to load activity progress for player {d}: {t}", .{ player_id, err });
        break :blk ActivityProgressInfo{};
    };
}

fn saveInfo(fs: *FileSystem, allocator: std.mem.Allocator, player_id: i32, info: ActivityProgressInfo) bool {
    activity_progress.save(fs, allocator, player_id, info) catch |err| {
        log.err("failed to save activity progress for player {d}: {t}", .{ player_id, err });
        return false;
    };
    return true;
}

pub fn resolveNewBieCourseActivityId(assets: *const Assets) i32 {
    for (assets.tables.activity.items) |cfg| {
        if (cfg.HideActivity) continue;
        if (cfg.Type == @intFromEnum(pb.ActivityType.NewBieCourse)) return cfg.Id;
    }
    return 0;
}

fn sortedTabRows(
    allocator: std.mem.Allocator,
    assets: *const Assets,
    activity_id: i32,
) !std.ArrayList(NewbieMainActTab) {
    var rows: std.ArrayList(NewbieMainActTab) = .empty;
    for (assets.tables.newbie_main_act_tab.items) |row| {
        if (row.ActivityId == activity_id) try rows.append(allocator, row);
    }
    std.mem.sort(NewbieMainActTab, rows.items, {}, struct {
        fn lessThan(_: void, a: NewbieMainActTab, b: NewbieMainActTab) bool {
            return a.Id < b.Id;
        }
    }.lessThan);
    return rows;
}

pub fn buildRoleGiftData(
    allocator: std.mem.Allocator,
    assets: *const Assets,
    fs: *FileSystem,
    player_id: i32,
    activity_id: i32,
) !pb.RoleGiftActivityData {
    const info = loadInfo(fs, allocator, player_id);
    for (assets.tables.role_gift_config.items) |row| {
        if (row.ActivityId != activity_id) continue;
        return .{
            .RewardHadGet = ActivityProgressInfo.get(
                info,
                activity_id,
                group_role_gift,
                row.Id,
                0,
            ) > 0,
        };
    }
    return .{};
}

pub fn buildRoleGiveData(
    allocator: std.mem.Allocator,
    assets: *const Assets,
    fs: *FileSystem,
    player_id: i32,
    activity_id: i32,
) !pb.ActivityRoleGiveData {
    if (assets.tables.track_moon_phase_activity.getDataById(activity_id) == null) return .{};
    const info = loadInfo(fs, allocator, player_id);
    return .{
        .IsGetReward = ActivityProgressInfo.get(
            info,
            activity_id,
            group_role_give,
            activity_id,
            0,
        ) > 0,
    };
}

pub fn buildLinkageCheckInData(
    allocator: std.mem.Allocator,
    assets: *const Assets,
    fs: *FileSystem,
    player_id: i32,
    activity_id: i32,
) !pb.LinkageCheckInActivityData {
    const info = loadInfo(fs, allocator, player_id);
    var data: pb.LinkageCheckInActivityData = .{};
    var max_id: i32 = 0;
    for (assets.tables.linkage_reward.items) |row| {
        if (row.ActivityId != activity_id) continue;
        if (row.Id > max_id) max_id = row.Id;
        if (ActivityProgressInfo.get(info, activity_id, group_linkage_normal, row.Id, 0) > 0) {
            try data.NormalReward.append(allocator, row.Id);
        }
        if (row.KeepDropId > 0 and
            ActivityProgressInfo.get(info, activity_id, group_linkage_keep, row.Id, 0) > 0)
        {
            try data.KeepReward.append(allocator, row.Id);
        }
    }
    data.CheckInDay = max_id;
    return data;
}

pub fn buildNewBieCourseData(
    allocator: std.mem.Allocator,
    assets: *const Assets,
    fs: *FileSystem,
    player_id: i32,
    activity_id: i32,
) !pb.NewBieCourseActivity {
    const info = loadInfo(fs, allocator, player_id);
    var data: pb.NewBieCourseActivity = .{};
    for (assets.tables.newbie_course.items) |row| {
        if (ActivityProgressInfo.get(info, activity_id, group_newbie_course, row.Id, 0) > 0) {
            try data.HadTakeReward.append(allocator, row.Id);
        }
    }
    return data;
}

pub fn buildNewbieCourseV2Data(
    allocator: std.mem.Allocator,
    assets: *const Assets,
    fs: *FileSystem,
    player_id: i32,
    activity_id: i32,
    now: i64,
) !pb.NewbieCourseV2ActivityPb {
    const info = loadInfo(fs, allocator, player_id);
    var data: pb.NewbieCourseV2ActivityPb = .{
        .BeginOpenTime = now - 24 * 60 * 60,
    };
    for (assets.tables.newbie_course_v2.items) |row| {
        if (row.ActivityId != activity_id) continue;
        if (ActivityProgressInfo.get(info, activity_id, group_newbie_course_v2, row.TargetLevel, 0) > 0) {
            try data.HadTakeReward.append(allocator, row.TargetLevel);
        }
    }
    return data;
}

fn questFinished(
    quest_comp: *const PlayerQuestComponent,
    side_quest: *const PlayerSideQuestComponent,
    quest_id: i32,
) bool {
    if (quest_id <= 0) return false;
    if (quest_comp.info.hasFinished(quest_id)) return true;
    return side_quest.quest.info.hasFinished(quest_id);
}

fn newbieTaskCompleted(
    row: NewbieMainActTask,
    quest_comp: *const PlayerQuestComponent,
    side_quest: *const PlayerSideQuestComponent,
) bool {
    if (row.Quest.len > 0) {
        for (row.Quest) |quest_id| {
            if (!questFinished(quest_comp, side_quest, quest_id)) return false;
        }
        return true;
    }
    return questFinished(quest_comp, side_quest, row.QuestId);
}

pub const NewbieMainProgress = struct {
    tabs: std.ArrayList(pb.NewbieMainTabPb) = .empty,
    score: i32 = 0,
};

pub fn computeNewbieMainProgress(
    allocator: std.mem.Allocator,
    assets: *const Assets,
    activity_id: i32,
    quest_comp: *const PlayerQuestComponent,
    side_quest: *const PlayerSideQuestComponent,
) !NewbieMainProgress {
    var progress: NewbieMainProgress = .{};
    const tab_rows = try sortedTabRows(allocator, assets, activity_id);
    for (tab_rows.items) |tab| {
        var pb_tab: pb.NewbieMainTabPb = .{ .TabId = tab.Id };
        for (assets.tables.newbie_main_act_task.items) |task| {
            if (task.TabId != tab.Id) continue;
            if (!newbieTaskCompleted(task, quest_comp, side_quest)) continue;
            try pb_tab.CompletedTaskIds.append(allocator, task.Id);
            progress.score += 1;
        }
        try progress.tabs.append(allocator, pb_tab);
    }
    return progress;
}

pub fn buildNewbieMainData(
    allocator: std.mem.Allocator,
    assets: *const Assets,
    fs: *FileSystem,
    player_id: i32,
    activity_id: i32,
    quest_comp: *const PlayerQuestComponent,
    side_quest: *const PlayerSideQuestComponent,
) !pb.NewbieMainActivityPb {
    const info = loadInfo(fs, allocator, player_id);
    const progress = try computeNewbieMainProgress(
        allocator,
        assets,
        activity_id,
        quest_comp,
        side_quest,
    );
    var data: pb.NewbieMainActivityPb = .{
        .NewbieMainTabs = progress.tabs,
        .ProgressScore = progress.score,
    };
    for (assets.tables.newbie_main_act_reward.items) |row| {
        if (row.ActivityId != activity_id) continue;
        if (ActivityProgressInfo.get(info, activity_id, group_newbie_main_score, row.Id, 0) > 0) {
            try data.TakenScoreRewardIds.append(allocator, row.Id);
        }
    }
    return data;
}

pub fn claimRoleGift(
    fs: *FileSystem,
    alloc: mem.Alloc,
    assets: *const Assets,
    conn: *Connection,
    io: std.Io,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    player_id: i32,
    config_id: i32,
) !pb.ErrorCode {
    const row = assets.tables.role_gift_config.getDataById(config_id) orelse {
        return .ActivityConfigNotFind;
    };
    if (row.ActivityId <= 0 or assets.tables.activity.getDataById(row.ActivityId) == null) {
        return .ActivityConfigNotFind;
    }
    if (row.DropId <= 0) return .ActivityConfigNotFind;

    var info = loadInfo(fs, alloc.arena, player_id);
    if (ActivityProgressInfo.get(info, row.ActivityId, group_role_gift, row.Id, 0) > 0) {
        return .ActivityRewardHasTake;
    }
    info = try activity_progress.set(
        alloc.arena,
        info,
        row.ActivityId,
        group_role_gift,
        row.Id,
        1,
    );
    if (!saveInfo(fs, alloc.arena, player_id, info)) return .InternalError;
    _ = conn;
    _ = io;
    _ = basic_comp;
    _ = inventory_comp;
    return .Success;
}

pub fn claimRoleGive(
    fs: *FileSystem,
    alloc: mem.Alloc,
    assets: *const Assets,
    conn: *Connection,
    io: std.Io,
    events: *EventQueue,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    role_comp: *PlayerRoleComponent,
    weapon_comp: *PlayerWeaponComponent,
    echo_comp: *PlayerEchoComponent,
    player_id: i32,
    activity_id: i32,
) !pb.ErrorCode {
    const row = assets.tables.track_moon_phase_activity.getDataById(activity_id) orelse {
        return .TrackMoonPhaseNoConfig;
    };
    if (assets.tables.activity.getDataById(activity_id) == null) {
        return .TrackMoonPhaseActivityNoOpen;
    }
    if (row.DropId <= 0) return .TrackMoonPhaseDataNoConfig;
    // HD-06: PopularityNeed is a threshold check and is never deducted.
    if (row.PopularityNeed > 0 and InventoryInfo.normalItemCount(inventory_comp.info, 17) < row.PopularityNeed) {
        return .TrackMoonPhaseNoPolulary;
    }

    const info = loadInfo(fs, alloc.arena, player_id);
    if (ActivityProgressInfo.get(info, activity_id, group_role_give, activity_id, 0) > 0) {
        return .TrackMoonPhaseRewarded;
    }
    const next_info = try activity_progress.set(
        alloc.arena,
        info,
        activity_id,
        group_role_give,
        activity_id,
        1,
    );

    const package = assets.tables.drop_package.getDataById(row.DropId) orelse {
        return .TrackMoonPhaseDataNoConfig;
    };
    var stage = try quest_reward.initStaged(alloc.gpa, inventory_comp, basic_comp);
    defer quest_reward.deinitStage(&stage, alloc.gpa);

    var granted = false;
    var iterator = package.DropPreview.map.iterator();
    while (iterator.next()) |entry| {
        const item_id = entry.key_ptr.*;
        if (item_id <= 0) continue;
        const raw = entry.value_ptr.*;
        const is_role = assets.tables.role_info.getDataById(item_id) != null;
        if (!is_role and raw <= 0) continue;
        const count: i32 = if (raw > 0) raw else 1;
        try quest_reward.grantStagedItem(
            alloc,
            fs,
            assets,
            events,
            role_comp,
            weapon_comp,
            &stage,
            item_id,
            count,
        );
        granted = true;
    }
    if (!granted) {
        return .TrackMoonPhaseDataNoConfig;
    }

    const save = FileSystem.Save{
        .path = try std.fmt.allocPrint(alloc.arena, "player/{d}/{s}", .{ player_id, ActivityProgressInfo.data_path }),
        .content = try file_util.serializeZon(alloc.arena, next_info),
    };
    try quest_reward.commitStage(
        alloc,
        fs,
        assets,
        events,
        inventory_comp,
        basic_comp,
        role_comp,
        weapon_comp,
        &stage,
        &.{save},
    );
    try quest_reward.pushOutcome(&stage.out, conn, alloc, io, basic_comp);
    quest_reward.pushNewRoles(
        alloc,
        conn,
        io,
        assets,
        role_comp,
        weapon_comp,
        echo_comp,
        stage.out.new_roles.items,
    );
    return .Success;
}

pub fn claimLinkageCheckIn(
    fs: *FileSystem,
    alloc: mem.Alloc,
    assets: *const Assets,
    conn: *Connection,
    io: std.Io,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    player_id: i32,
    reward_ids: []const i32,
    check_in_type: i32,
) !pb.ErrorCode {
    if (reward_ids.len == 0) return .ActivityLinkageRewardErr;
    if (check_in_type != 0 and check_in_type != 1) return .ActivityLinkageConfErr;

    const first = assets.tables.linkage_reward.getDataById(reward_ids[0]) orelse {
        return .ActivityLinkageRewardErr;
    };
    const activity_id = first.ActivityId;
    if (activity_id <= 0 or assets.tables.activity.getDataById(activity_id) == null) {
        return .ActivityLinkageActivityIdConfErr;
    }

    var info = loadInfo(fs, alloc.arena, player_id);
    var rows: std.ArrayList(LinkageReward) = .empty;
    const group = if (check_in_type == 1) group_linkage_keep else group_linkage_normal;
    for (reward_ids) |reward_id| {
        const row = assets.tables.linkage_reward.getDataById(reward_id) orelse {
            return .ActivityLinkageRewardErr;
        };
        if (row.ActivityId != activity_id) return .ActivityLinkageActivityIdConfErr;
        for (rows.items) |existing| {
            if (existing.Id == reward_id) return .ActivityLinkageDataErr;
        }
        const drop_id = if (check_in_type == 1) row.KeepDropId else row.DropId;
        if (drop_id <= 0) return .ActivityLinkageConfErr;
        if (ActivityProgressInfo.get(info, activity_id, group, row.Id, 0) > 0) {
            return .ActivityLinkageRewardStatusErr;
        }
        try rows.append(alloc.arena, row);
    }

    var items: std.ArrayList(Reward.Item) = .empty;
    for (rows.items) |row| {
        info = try activity_progress.set(
            alloc.arena,
            info,
            activity_id,
            group,
            row.Id,
            1,
        );
        const drop_id = if (check_in_type == 1) row.KeepDropId else row.DropId;
        var resolved: std.ArrayList(Reward.Item) = .empty;
        try Reward.resolveRewardAtWorldLevel(assets, drop_id, basic_comp.info.attributes.cur_world_level, &resolved, alloc.arena);
        for (resolved.items) |it| {
            if (it.id > 0 and it.count > 0) try items.append(alloc.arena, it);
        }
    }
    if (items.items.len == 0) {
        if (!saveInfo(fs, alloc.arena, player_id, info)) return .InternalError;
        return .Success;
    }
    const save = activity_progress.prepareSave(alloc.arena, player_id, info) catch return .InternalError;
    Reward.grantItems(fs, conn, io, alloc, assets, inventory_comp, basic_comp, activity_id, items.items, save) catch |err| {
        log.err("failed to commit linkage check-in rewards: {t}", .{err});
        return .InternalError;
    };
    return .Success;
}

pub fn claimNewBieCourse(
    fs: *FileSystem,
    alloc: mem.Alloc,
    assets: *const Assets,
    conn: *Connection,
    io: std.Io,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    player_id: i32,
    level: i32,
) !pb.ErrorCode {
    const row = assets.tables.newbie_course.getDataById(level) orelse {
        return .ErrNewBieCourseConfig;
    };
    const activity_id = resolveNewBieCourseActivityId(assets);
    if (activity_id <= 0) return .ErrNewBieCourseConfig;
    if (basic_comp.info.attributes.level < level) return .ErrNewBieCourseLevel;

    var info = loadInfo(fs, alloc.arena, player_id);
    if (ActivityProgressInfo.get(info, activity_id, group_newbie_course, level, 0) > 0) {
        return .ErrNewBieCourseRewardHad;
    }
    info = try activity_progress.set(
        alloc.arena,
        info,
        activity_id,
        group_newbie_course,
        level,
        1,
    );
    var items: std.ArrayList(Reward.Item) = .empty;
    var resolved: std.ArrayList(Reward.Item) = .empty;
    try Reward.resolveRewardAtWorldLevel(assets, row.Reward, basic_comp.info.attributes.cur_world_level, &resolved, alloc.arena);
    for (resolved.items) |it| {
        if (it.id > 0 and it.count > 0) try items.append(alloc.arena, it);
    }
    if (items.items.len == 0) {
        if (!saveInfo(fs, alloc.arena, player_id, info)) return .InternalError;
        return .Success;
    }
    const save = activity_progress.prepareSave(alloc.arena, player_id, info) catch return .InternalError;
    Reward.grantItems(fs, conn, io, alloc, assets, inventory_comp, basic_comp, row.Reward, items.items, save) catch |err| {
        log.err("failed to commit newbie course reward {d}: {t}", .{ row.Reward, err });
        return .InternalError;
    };
    return .Success;
}

pub fn claimNewbieCourseV2(
    fs: *FileSystem,
    alloc: mem.Alloc,
    assets: *const Assets,
    conn: *Connection,
    io: std.Io,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    player_id: i32,
    activity_id: i32,
    target_levels: []const i32,
) !pb.ErrorCode {
    if (activity_id <= 0 or assets.tables.activity.getDataById(activity_id) == null) {
        return .NewBieCourseV2ActivityCfgNotFound;
    }
    if (target_levels.len == 0) return .NewBieCourseV2InvalidInput;

    var info = loadInfo(fs, alloc.arena, player_id);
    var rows: std.ArrayList(NewbieCourseV2) = .empty;
    for (target_levels) |target_level| {
        if (target_level <= 0) return .NewBieCourseV2InvalidInput;
        var row_opt: ?NewbieCourseV2 = null;
        for (assets.tables.newbie_course_v2.items) |row| {
            if (row.ActivityId == activity_id and row.TargetLevel == target_level) {
                row_opt = row;
                break;
            }
        }
        const row = row_opt orelse return .NewBieCourseV2CfgNotFound;
        for (rows.items) |existing| {
            if (existing.TargetLevel == target_level) return .NewBieCourseV2InvalidInput;
        }
        if (ActivityProgressInfo.get(
            info,
            activity_id,
            group_newbie_course_v2,
            target_level,
            0,
        ) > 0) {
            return .NewBieCourseV2RewardAlreadyTaken;
        }
        if (basic_comp.info.attributes.level < target_level) {
            return .NewBieCourseV2LevelNotEnough;
        }
        try rows.append(alloc.arena, row);
    }

    var items: std.ArrayList(Reward.Item) = .empty;
    for (rows.items) |row| {
        info = try activity_progress.set(
            alloc.arena,
            info,
            activity_id,
            group_newbie_course_v2,
            row.TargetLevel,
            1,
        );
        var resolved: std.ArrayList(Reward.Item) = .empty;
        try Reward.resolveRewardAtWorldLevel(assets, row.Reward, basic_comp.info.attributes.cur_world_level, &resolved, alloc.arena);
        for (resolved.items) |it| {
            if (it.id > 0 and it.count > 0) try items.append(alloc.arena, it);
        }
    }
    if (items.items.len == 0) {
        if (!saveInfo(fs, alloc.arena, player_id, info)) return .InternalError;
        return .Success;
    }
    const save = activity_progress.prepareSave(alloc.arena, player_id, info) catch return .InternalError;
    Reward.grantItems(fs, conn, io, alloc, assets, inventory_comp, basic_comp, activity_id, items.items, save) catch |err| {
        log.err("failed to commit newbie course v2 rewards: {t}", .{err});
        return .InternalError;
    };
    return .Success;
}

pub fn claimNewbieMainScore(
    fs: *FileSystem,
    alloc: mem.Alloc,
    assets: *const Assets,
    conn: *Connection,
    io: std.Io,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    player_id: i32,
    activity_id: i32,
    reward_ids: []const i32,
    quest_comp: *const PlayerQuestComponent,
    side_quest: *const PlayerSideQuestComponent,
) !pb.ErrorCode {
    if (activity_id <= 0 or assets.tables.activity.getDataById(activity_id) == null) {
        return .NewBieMainlineActivityNotOpen;
    }
    if (reward_ids.len == 0) return .NewBieMainlineInvalidInput;

    const progress = try computeNewbieMainProgress(
        alloc.arena,
        assets,
        activity_id,
        quest_comp,
        side_quest,
    );
    var info = loadInfo(fs, alloc.arena, player_id);
    var rows: std.ArrayList(NewbieMainActReward) = .empty;
    for (reward_ids) |reward_id| {
        const row = assets.tables.newbie_main_act_reward.getDataById(reward_id) orelse {
            return .NewBieMainlineTabRewardCfgNotFound;
        };
        if (row.ActivityId != activity_id) return .NewBieMainlineRewardActivityMismatch;
        for (rows.items) |existing| {
            if (existing.Id == reward_id) return .NewBieMainlineInvalidInput;
        }
        if (ActivityProgressInfo.get(
            info,
            activity_id,
            group_newbie_main_score,
            row.Id,
            0,
        ) > 0) {
            return .NewBieMainlineRewardAlreadyTaken;
        }
        if (progress.score < row.Score) return .NewBieMainlineScoreNotEnough;
        try rows.append(alloc.arena, row);
    }

    var items: std.ArrayList(Reward.Item) = .empty;
    for (rows.items) |row| {
        info = try activity_progress.set(
            alloc.arena,
            info,
            activity_id,
            group_newbie_main_score,
            row.Id,
            1,
        );
        var resolved: std.ArrayList(Reward.Item) = .empty;
        try Reward.resolveRewardAtWorldLevel(assets, row.DropId, basic_comp.info.attributes.cur_world_level, &resolved, alloc.arena);
        for (resolved.items) |it| {
            if (it.id > 0 and it.count > 0) try items.append(alloc.arena, it);
        }
    }
    if (items.items.len == 0) {
        if (!saveInfo(fs, alloc.arena, player_id, info)) return .InternalError;
        return .Success;
    }
    const save = activity_progress.prepareSave(alloc.arena, player_id, info) catch return .InternalError;
    Reward.grantItems(fs, conn, io, alloc, assets, inventory_comp, basic_comp, activity_id, items.items, save) catch |err| {
        log.err("failed to commit newbie main score rewards: {t}", .{err});
        return .NewBieMainlineRewardDropFail;
    };
    return .Success;
}
