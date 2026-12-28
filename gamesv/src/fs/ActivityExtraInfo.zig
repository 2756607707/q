const ActivityExtraInfo = @This();
const std = @import("std");

const Allocator = std.mem.Allocator;

pub const default: ActivityExtraInfo = .{};
pub const data_path = "activity_extra_info";

pub const ChallengeProgress = struct {
    play_id: i32 = 0,
    history_score: i32 = 0,
    receive_ids: []const i32 = &.{},
};

pub const ThemeTravelState = struct {
    activity_id: i32 = 0,
    level: i32 = 0,
    full_reward_received: bool = false,
    claimed_tasks: []const i32 = &.{},
    challenges: []const ChallengeProgress = &.{},
};

pub const MoonSignInSelection = struct {
    moon_id: i32 = 0,
    label_top_id: i32 = 0,
    label_bottom_id: i32 = 0,
};

pub const MoonSignInState = struct {
    activity_id: i32 = 0,
    selected: []const MoonSignInSelection = &.{},
    grand_reward: bool = false,
    current_moon_id: i32 = 0,
};

pub const DailyAdventureSnapshot = struct {
    day_key: i64 = 0,
    claimed_task_ids: []const i32 = &.{},
    claimed_point_ids: []const i32 = &.{},
};

pub const MatchThreeLevelProgress = struct {
    level_id: i32 = 0,
    first_pass: bool = false,
    score: i32 = 0,
};

pub const TurntableState = struct {
    activity_id: i32 = 0,
    group_id: i32 = 0,
    claimed_ids: []const i32 = &.{},
    is_all_finish: bool = false,
    // Doc item 12: the three daily turntable tasks auto-pay once each per
    // daily reset (04:00). Bit 0 login, bit 1 waveplate 120, bit 2 liveness
    // 100; the day key clears the mask when the daily index rolls over.
    daily_claimed_mask: i32 = 0,
    daily_claimed_day: i64 = 0,
};

theme_travels: []const ThemeTravelState = &.{},
role_trial_claimed_ids: []const i32 = &.{},
role_skin_trial_claimed_ids: []const i32 = &.{},
read_activity_ids: []const i32 = &.{},
preopen_activity_ids: []const i32 = &.{},
moon_signin_states: []const MoonSignInState = &.{},
wuwu_claimed_task_ids: []const i32 = &.{},
wuwu_claimed_package_ids: []const i32 = &.{},
daily_adventure_day_key: i64 = 0,
daily_adventure_claimed_task_ids: []const i32 = &.{},
daily_adventure_claimed_point_ids: []const i32 = &.{},
match_three_levels: []const MatchThreeLevelProgress = &.{},
match_three_session_id: []const u8 = "",
match_three_session_level: i32 = 0,
match_three_session_role: i32 = 0,
map_explore_claimed_task_ids: []const i32 = &.{},
turntable_states: []const TurntableState = &.{},
spring_sign_photo_rewarded: bool = false,
spring_sign_invited_ids: []const i32 = &.{},
spring_sign_rewarded_task_ids: []const i32 = &.{},
spring_sign_skin_rewarded: bool = false,
projection_photo_handins: []const i32 = &.{},

pub fn containsId(ids: []const i32, id: i32) bool {
    for (ids) |existing| {
        if (existing == id) return true;
    }
    return false;
}

pub fn appendUnique(arena: Allocator, old: []const i32, id: i32) ![]const i32 {
    if (containsId(old, id)) return old;
    const out = try arena.alloc(i32, old.len + 1);
    @memcpy(out[0..old.len], old);
    out[old.len] = id;
    return out;
}

pub fn appendUniqueSlice(arena: Allocator, old: []const i32, additions: []const i32) ![]const i32 {
    var current = old;
    for (additions) |id| {
        current = try appendUnique(arena, current, id);
    }
    return current;
}

pub fn findThemeTravelIndex(info: ActivityExtraInfo, activity_id: i32) ?usize {
    for (info.theme_travels, 0..) |state, index| {
        if (state.activity_id == activity_id) return index;
    }
    return null;
}

pub fn themeTravelState(info: ActivityExtraInfo, activity_id: i32) ThemeTravelState {
    if (findThemeTravelIndex(info, activity_id)) |index| return info.theme_travels[index];
    return .{ .activity_id = activity_id };
}

pub fn isRoleTrialClaimed(info: ActivityExtraInfo, id: i32) bool {
    return containsId(info.role_trial_claimed_ids, id);
}

pub fn isRoleSkinTrialClaimed(info: ActivityExtraInfo, id: i32) bool {
    return containsId(info.role_skin_trial_claimed_ids, id);
}

pub fn isActivityRead(info: ActivityExtraInfo, activity_id: i32) bool {
    return containsId(info.read_activity_ids, activity_id);
}

pub fn isActivityPreOpen(info: ActivityExtraInfo, activity_id: i32) bool {
    return containsId(info.preopen_activity_ids, activity_id);
}

pub fn withThemeTravel(
    arena: Allocator,
    info: ActivityExtraInfo,
    new_state: ThemeTravelState,
    existing_index: ?usize,
) !ActivityExtraInfo {
    var next = info;
    const new_len = info.theme_travels.len + if (existing_index == null) @as(usize, 1) else 0;
    const travels = try arena.alloc(ThemeTravelState, new_len);
    if (info.theme_travels.len != 0) {
        @memcpy(travels[0..info.theme_travels.len], info.theme_travels);
    }
    if (existing_index) |index| {
        travels[index] = new_state;
    } else {
        travels[new_len - 1] = new_state;
    }
    next.theme_travels = travels;
    return next;
}

pub fn withRoleTrialClaimed(arena: Allocator, info: ActivityExtraInfo, id: i32) !ActivityExtraInfo {
    var next = info;
    next.role_trial_claimed_ids = try appendUnique(arena, info.role_trial_claimed_ids, id);
    return next;
}

pub fn withRoleSkinTrialClaimed(arena: Allocator, info: ActivityExtraInfo, id: i32) !ActivityExtraInfo {
    var next = info;
    next.role_skin_trial_claimed_ids = try appendUnique(arena, info.role_skin_trial_claimed_ids, id);
    return next;
}

pub fn withReadActivity(arena: Allocator, info: ActivityExtraInfo, activity_id: i32) !ActivityExtraInfo {
    var next = info;
    next.read_activity_ids = try appendUnique(arena, info.read_activity_ids, activity_id);
    return next;
}

pub fn withPreopenActivity(arena: Allocator, info: ActivityExtraInfo, activity_id: i32) !ActivityExtraInfo {
    var next = info;
    next.preopen_activity_ids = try appendUnique(arena, info.preopen_activity_ids, activity_id);
    return next;
}

fn upsertActivityState(comptime T: type, arena: Allocator, old: []const T, new_state: T) ![]const T {
    var found = false;
    for (old) |entry| {
        if (entry.activity_id == new_state.activity_id) {
            found = true;
            break;
        }
    }
    const extra: usize = if (found) 0 else 1;
    const out = try arena.alloc(T, old.len + extra);
    if (old.len != 0) @memcpy(out[0..old.len], old);
    if (found) {
        for (out) |*entry| {
            if (entry.activity_id == new_state.activity_id) {
                entry.* = new_state;
                break;
            }
        }
    } else {
        out[old.len] = new_state;
    }
    return out;
}

pub fn moonSignInState(info: ActivityExtraInfo, activity_id: i32) MoonSignInState {
    for (info.moon_signin_states) |state| {
        if (state.activity_id == activity_id) return state;
    }
    return .{ .activity_id = activity_id };
}

pub fn withMoonSignInSelection(
    arena: Allocator,
    info: ActivityExtraInfo,
    activity_id: i32,
    selection: MoonSignInSelection,
) !ActivityExtraInfo {
    var state = moonSignInState(info, activity_id);
    const selected = try arena.alloc(MoonSignInSelection, state.selected.len + 1);
    if (state.selected.len != 0) @memcpy(selected[0..state.selected.len], state.selected);
    selected[state.selected.len] = selection;
    state.selected = selected;
    state.current_moon_id = selection.moon_id;
    var next = info;
    next.moon_signin_states = try upsertActivityState(MoonSignInState, arena, info.moon_signin_states, state);
    return next;
}

pub fn withMoonSignInGrandReward(
    arena: Allocator,
    info: ActivityExtraInfo,
    activity_id: i32,
) !ActivityExtraInfo {
    var state = moonSignInState(info, activity_id);
    state.grand_reward = true;
    var next = info;
    next.moon_signin_states = try upsertActivityState(MoonSignInState, arena, info.moon_signin_states, state);
    return next;
}

pub fn dailyAdventureState(info: ActivityExtraInfo, day_key: i64) DailyAdventureSnapshot {
    if (info.daily_adventure_day_key == day_key) {
        return .{
            .day_key = day_key,
            .claimed_task_ids = info.daily_adventure_claimed_task_ids,
            .claimed_point_ids = info.daily_adventure_claimed_point_ids,
        };
    }
    return .{ .day_key = day_key };
}

pub fn withDailyAdventureTaskClaimed(
    arena: Allocator,
    info: ActivityExtraInfo,
    day_key: i64,
    task_id: i32,
) !ActivityExtraInfo {
    var next = info;
    if (info.daily_adventure_day_key != day_key) {
        next.daily_adventure_day_key = day_key;
        next.daily_adventure_claimed_task_ids = &.{};
        next.daily_adventure_claimed_point_ids = &.{};
    }
    const base: []const i32 = if (info.daily_adventure_day_key == day_key) info.daily_adventure_claimed_task_ids else &.{};
    next.daily_adventure_claimed_task_ids = try appendUnique(arena, base, task_id);
    return next;
}

pub fn withDailyAdventurePointClaimed(
    arena: Allocator,
    info: ActivityExtraInfo,
    day_key: i64,
    reward_id: i32,
) !ActivityExtraInfo {
    var next = info;
    if (info.daily_adventure_day_key != day_key) {
        next.daily_adventure_day_key = day_key;
        next.daily_adventure_claimed_task_ids = &.{};
        next.daily_adventure_claimed_point_ids = &.{};
    }
    const base: []const i32 = if (info.daily_adventure_day_key == day_key) info.daily_adventure_claimed_point_ids else &.{};
    next.daily_adventure_claimed_point_ids = try appendUnique(arena, base, reward_id);
    return next;
}

pub fn withWuwuTasksClaimed(arena: Allocator, info: ActivityExtraInfo, task_ids: []const i32) !ActivityExtraInfo {
    var next = info;
    next.wuwu_claimed_task_ids = try appendUniqueSlice(arena, info.wuwu_claimed_task_ids, task_ids);
    return next;
}

pub fn withWuwuPackageClaimed(arena: Allocator, info: ActivityExtraInfo, package_id: i32) !ActivityExtraInfo {
    var next = info;
    next.wuwu_claimed_package_ids = try appendUnique(arena, info.wuwu_claimed_package_ids, package_id);
    return next;
}

pub fn matchThreeLevel(info: ActivityExtraInfo, level_id: i32) MatchThreeLevelProgress {
    for (info.match_three_levels) |progress| {
        if (progress.level_id == level_id) return progress;
    }
    return .{ .level_id = level_id };
}

pub fn withMatchThreeSession(
    arena: Allocator,
    info: ActivityExtraInfo,
    session_id: []const u8,
    level_id: i32,
    role_id: i32,
) !ActivityExtraInfo {
    var next = info;
    next.match_three_session_id = try arena.dupe(u8, session_id);
    next.match_three_session_level = level_id;
    next.match_three_session_role = role_id;
    return next;
}

pub fn withMatchThreeComplete(
    arena: Allocator,
    info: ActivityExtraInfo,
    progress: MatchThreeLevelProgress,
) !ActivityExtraInfo {
    var found = false;
    for (info.match_three_levels) |entry| {
        if (entry.level_id == progress.level_id) {
            found = true;
            break;
        }
    }
    const extra: usize = if (found) 0 else 1;
    const out = try arena.alloc(MatchThreeLevelProgress, info.match_three_levels.len + extra);
    if (info.match_three_levels.len != 0) @memcpy(out[0..info.match_three_levels.len], info.match_three_levels);
    if (found) {
        for (out) |*entry| {
            if (entry.level_id == progress.level_id) {
                entry.* = progress;
                break;
            }
        }
    } else {
        out[info.match_three_levels.len] = progress;
    }
    var next = info;
    next.match_three_levels = out;
    next.match_three_session_id = "";
    next.match_three_session_level = 0;
    next.match_three_session_role = 0;
    return next;
}

pub fn withMapExploreClaimed(arena: Allocator, info: ActivityExtraInfo, task_id: i32) !ActivityExtraInfo {
    var next = info;
    next.map_explore_claimed_task_ids = try appendUnique(arena, info.map_explore_claimed_task_ids, task_id);
    return next;
}

pub fn turntableState(info: ActivityExtraInfo, activity_id: i32) TurntableState {
    for (info.turntable_states) |state| {
        if (state.activity_id == activity_id) return state;
    }
    return .{ .activity_id = activity_id };
}

pub fn withTurntableState(
    arena: Allocator,
    info: ActivityExtraInfo,
    state: TurntableState,
) !ActivityExtraInfo {
    var next = info;
    next.turntable_states = try upsertActivityState(TurntableState, arena, info.turntable_states, state);
    return next;
}

pub fn isSpringSignPhotoRewarded(info: ActivityExtraInfo) bool {
    return info.spring_sign_photo_rewarded;
}

pub fn withSpringSignPhotoRewarded(info: ActivityExtraInfo) ActivityExtraInfo {
    var next = info;
    next.spring_sign_photo_rewarded = true;
    return next;
}

pub fn isSpringSignRoleInvited(info: ActivityExtraInfo, sign_id: i32) bool {
    return containsId(info.spring_sign_invited_ids, sign_id);
}

pub fn isSpringSignTaskRewarded(info: ActivityExtraInfo, task_id: i32) bool {
    return containsId(info.spring_sign_rewarded_task_ids, task_id);
}

pub fn isSpringSignSkinRewarded(info: ActivityExtraInfo) bool {
    return info.spring_sign_skin_rewarded;
}

pub fn withSpringSignInvited(
    arena: Allocator,
    info: ActivityExtraInfo,
    sign_id: i32,
) !ActivityExtraInfo {
    var next = info;
    next.spring_sign_invited_ids = try appendUnique(arena, info.spring_sign_invited_ids, sign_id);
    return next;
}

pub fn withSpringSignTaskRewarded(
    arena: Allocator,
    info: ActivityExtraInfo,
    task_id: i32,
) !ActivityExtraInfo {
    var next = info;
    next.spring_sign_rewarded_task_ids = try appendUnique(arena, info.spring_sign_rewarded_task_ids, task_id);
    return next;
}

pub fn withSpringSignSkinRewarded(info: ActivityExtraInfo) ActivityExtraInfo {
    var next = info;
    next.spring_sign_skin_rewarded = true;
    return next;
}

pub fn hasProjectionPhotoHandin(info: ActivityExtraInfo, entity_id: i32) bool {
    return containsId(info.projection_photo_handins, entity_id);
}

pub fn withProjectionPhotoHandin(
    arena: Allocator,
    info: ActivityExtraInfo,
    entity_id: i32,
) !ActivityExtraInfo {
    var next = info;
    next.projection_photo_handins = try appendUnique(arena, info.projection_photo_handins, entity_id);
    return next;
}

pub fn deinit(info: ActivityExtraInfo, gpa: Allocator) void {
    @setEvalBranchQuota(100_000);
    std.zon.parse.free(gpa, info);
}
