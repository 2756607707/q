const SheriffInfo = @This();
const std = @import("std");

pub const data_path = "sheriff";
pub const default: SheriffInfo = .{};

pub const AnomalyState = struct {
    anomaly_id: i32 = 0,
    is_activated: bool = false,
    clue_ids: []const i32 = &.{},
    progress_ids: []const i32 = &.{},
    ending_id: i32 = 0,
    // Stored in milliseconds to match SheriffAnomalyInfo.CompleteTime on the wire.
    complete_time: i64 = 0,
    // Failed inference attempts since the last clue grant; drives soft pity.
    fail_count: i32 = 0,
};

pub const CriminalState = struct {
    criminal_id: i32 = 0,
    state: i32 = 0,
    identity_id: i32 = 0,
};

anomalies: []AnomalyState = &.{},
criminals: []CriminalState = &.{},

pub fn deinit(info: SheriffInfo, gpa: std.mem.Allocator) void {
    std.zon.parse.free(gpa, info);
}

pub fn containsInt(list: []const i32, value: i32) bool {
    for (list) |entry| {
        if (entry == value) return true;
    }
    return false;
}

pub fn freeIntList(gpa: std.mem.Allocator, list: []const i32) void {
    if (list.len != 0) gpa.free(list);
}

pub fn replaceIntList(gpa: std.mem.Allocator, target: *[]const i32, values: []const i32) !void {
    if (values.len == 0) {
        freeIntList(gpa, target.*);
        target.* = &.{};
        return;
    }
    const next = try gpa.alloc(i32, values.len);
    @memcpy(next, values);
    freeIntList(gpa, target.*);
    target.* = next;
}

pub fn addUniqueInt(gpa: std.mem.Allocator, target: *[]const i32, value: i32) !bool {
    if (containsInt(target.*, value)) return false;
    const next = try gpa.alloc(i32, target.*.len + 1);
    @memcpy(next[0..target.*.len], target.*);
    next[target.*.len] = value;
    freeIntList(gpa, target.*);
    target.* = next;
    return true;
}

pub fn findAnomaly(info: *const SheriffInfo, anomaly_id: i32) ?*const AnomalyState {
    for (info.anomalies, 0..) |entry, index| {
        if (entry.anomaly_id == anomaly_id) return &info.anomalies[index];
    }
    return null;
}

pub fn findAnomalyMut(info: *SheriffInfo, anomaly_id: i32) ?*AnomalyState {
    for (info.anomalies, 0..) |entry, index| {
        if (entry.anomaly_id == anomaly_id) return &info.anomalies[index];
    }
    return null;
}

pub fn ensureAnomaly(
    info: *SheriffInfo,
    gpa: std.mem.Allocator,
    anomaly_id: i32,
    default_clues: []const i32,
) !*AnomalyState {
    if (info.findAnomalyMut(anomaly_id)) |existing| return existing;

    var clues: []const i32 = &.{};
    if (default_clues.len != 0) {
        const copy = try gpa.alloc(i32, default_clues.len);
        @memcpy(copy, default_clues);
        clues = copy;
    }
    errdefer freeIntList(gpa, clues);

    const next = try gpa.alloc(AnomalyState, info.anomalies.len + 1);
    @memcpy(next[0..info.anomalies.len], info.anomalies);
    next[info.anomalies.len] = .{
        .anomaly_id = anomaly_id,
        .clue_ids = clues,
    };
    if (info.anomalies.len != 0) gpa.free(info.anomalies);
    info.anomalies = next;
    return &info.anomalies[info.anomalies.len - 1];
}

pub fn findCriminal(info: *const SheriffInfo, criminal_id: i32) ?*const CriminalState {
    for (info.criminals, 0..) |entry, index| {
        if (entry.criminal_id == criminal_id) return &info.criminals[index];
    }
    return null;
}

pub fn findCriminalMut(info: *SheriffInfo, criminal_id: i32) ?*CriminalState {
    for (info.criminals, 0..) |entry, index| {
        if (entry.criminal_id == criminal_id) return &info.criminals[index];
    }
    return null;
}

pub fn ensureCriminal(
    info: *SheriffInfo,
    gpa: std.mem.Allocator,
    criminal_id: i32,
    init_identity_id: i32,
) !*CriminalState {
    if (info.findCriminalMut(criminal_id)) |existing| return existing;

    const next = try gpa.alloc(CriminalState, info.criminals.len + 1);
    @memcpy(next[0..info.criminals.len], info.criminals);
    next[info.criminals.len] = .{
        .criminal_id = criminal_id,
        .state = 0,
        .identity_id = init_identity_id,
    };
    if (info.criminals.len != 0) gpa.free(info.criminals);
    info.criminals = next;
    return &info.criminals[info.criminals.len - 1];
}
