const SignInfo = @This();
const std = @import("std");

const Allocator = std.mem.Allocator;

pub const default: SignInfo = .{};
pub const data_path = "sign_info";

pub const state_lock: i32 = 0;
pub const state_unlock: i32 = 1;
pub const state_received: i32 = 2;

pub const ActivityState = struct {
    activity_id: i32,
    start_day: i64 = 0,
    states: []i32 = &.{},
    free_taken: bool = false,

    pub fn isReceived(activity: *const ActivityState, index: usize) bool {
        return index < activity.states.len and activity.states[index] == state_received;
    }

    pub fn markReceived(activity: *ActivityState, index: usize) void {
        if (index < activity.states.len) activity.states[index] = state_received;
    }
};

activities: []ActivityState = &.{},

pub fn ensureActivity(
    info: *SignInfo,
    gpa: Allocator,
    activity_id: i32,
    start_day: i64,
    len: usize,
) !*ActivityState {
    for (info.activities) |*activity| {
        if (activity.activity_id != activity_id) continue;
        if (activity.start_day == 0) activity.start_day = start_day;
        if (activity.states.len != len) {
            const states = try gpa.alloc(i32, len);
            @memset(states, state_lock);
            const keep = @min(activity.states.len, len);
            @memcpy(states[0..keep], activity.states[0..keep]);
            if (activity.states.len != 0) gpa.free(activity.states);
            activity.states = states;
        }
        return activity;
    }

    const old_len = info.activities.len;
    const new_activities = try gpa.alloc(ActivityState, old_len + 1);
    errdefer gpa.free(new_activities);
    @memcpy(new_activities[0..old_len], info.activities);

    const states = try gpa.alloc(i32, len);
    @memset(states, state_lock);

    new_activities[old_len] = .{
        .activity_id = activity_id,
        .start_day = start_day,
        .states = states,
    };
    if (old_len != 0) gpa.free(info.activities);
    info.activities = new_activities;
    return &new_activities[old_len];
}

pub fn markReceived(activity: *ActivityState, index: usize) void {
    if (index < activity.states.len) activity.states[index] = state_received;
}

pub fn deinit(info: SignInfo, gpa: Allocator) void {
    for (info.activities) |activity| {
        if (activity.states.len != 0) gpa.free(activity.states);
    }
    if (info.activities.len != 0) gpa.free(info.activities);
}
