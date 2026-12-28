const std = @import("std");
const pb = @import("proto").pb;
const Assets = @import("../../data/Assets.zig");
const ActivityExtraInfo = @import("../../fs/ActivityExtraInfo.zig");

const Allocator = std.mem.Allocator;

pub fn buildRoleTrialData(
    arena: Allocator,
    assets: *const Assets,
    info: ActivityExtraInfo,
    activity_id: i32,
) !pb.RoleTrialInfoActivity {
    var tasks: std.ArrayList(pb.RoleTrialTask) = .empty;
    const config = assets.tables.role_trial_activity.getDataById(activity_id) orelse {
        return .{ .RoleTrialTask = tasks };
    };

    for (config.RoleIdList) |role_trial_id| {
        if (assets.tables.role_trial_info.getDataById(role_trial_id) == null) continue;
        const claimed = ActivityExtraInfo.isRoleTrialClaimed(info, role_trial_id);
        try tasks.append(arena, .{
            .RoleId = role_trial_id,
            .ChallengeState = if (claimed) .Finish else .WaitTakeReward,
            .BeginOpenTime = 0,
            .EndOpenTime = 0,
        });
    }
    return .{ .RoleTrialTask = tasks };
}

pub fn buildRoleSkinTrialData(
    arena: Allocator,
    assets: *const Assets,
    info: ActivityExtraInfo,
    activity_id: i32,
) !pb.RoleSkinTrialActivity {
    var contents: std.ArrayList(pb.RoleSkinTrialContentData) = .empty;
    const config = assets.tables.role_skin_trial_activity.getDataById(activity_id) orelse {
        return .{ .RoleSkinTrialContentData = contents };
    };

    for (config.RoleIdList) |trial_id| {
        if (assets.tables.role_skin_trial_info.getDataById(trial_id) == null) continue;
        const claimed = ActivityExtraInfo.isRoleSkinTrialClaimed(info, trial_id);
        try contents.append(arena, .{
            .Id = trial_id,
            .ChallengeState = if (claimed) .Finish else .WaitTakeReward,
        });
    }
    return .{ .RoleSkinTrialContentData = contents };
}

pub fn hasRoleTrialContent(assets: *const Assets, activity_id: i32) bool {
    const config = assets.tables.role_trial_activity.getDataById(activity_id) orelse return false;
    for (config.RoleIdList) |role_trial_id| {
        if (assets.tables.role_trial_info.getDataById(role_trial_id) != null) return true;
    }
    return false;
}

pub fn hasRoleSkinTrialContent(assets: *const Assets, activity_id: i32) bool {
    const config = assets.tables.role_skin_trial_activity.getDataById(activity_id) orelse return false;
    for (config.RoleIdList) |trial_id| {
        if (assets.tables.role_skin_trial_info.getDataById(trial_id) != null) return true;
    }
    return false;
}

pub fn roleTrialActivityForId(assets: *const Assets, role_trial_id: i32) ?i32 {
    if (assets.tables.role_trial_info.getDataById(role_trial_id) == null) return null;
    const trial_type = @intFromEnum(pb.ActivityType.RoleTrialActivity);
    for (assets.tables.role_trial_activity.items) |row| {
        const cfg = assets.tables.activity.getDataById(row.Id) orelse continue;
        if (cfg.HideActivity or cfg.Type != trial_type) continue;
        if (ActivityExtraInfo.containsId(row.RoleIdList, role_trial_id)) return row.Id;
    }
    return null;
}

pub fn roleSkinTrialActivityForId(assets: *const Assets, trial_id: i32) ?i32 {
    if (assets.tables.role_skin_trial_info.getDataById(trial_id) == null) return null;
    const trial_type = @intFromEnum(pb.ActivityType.RoleSkinTrialActivity);
    for (assets.tables.role_skin_trial_activity.items) |row| {
        const cfg = assets.tables.activity.getDataById(row.Id) orelse continue;
        if (cfg.HideActivity or cfg.Type != trial_type) continue;
        if (ActivityExtraInfo.containsId(row.RoleIdList, trial_id)) return row.Id;
    }
    return null;
}
