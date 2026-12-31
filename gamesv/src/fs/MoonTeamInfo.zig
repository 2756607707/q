const MoonTeamInfo = @This();
const std = @import("std");

const Allocator = std.mem.Allocator;

pub const default: MoonTeamInfo = .{};
pub const data_path = "moon_team_info";

/// One row per EntrustRole the player has trained or unlocked. An absent row
/// means level 1 with no attributes, which is exactly what the client's own
/// `EditTeamData` ctor defaults to (`jGi = 1`, CharacterDataList at 0).
///
/// Level and the three attribute values are SERVER-ONLY state: the client's
/// `EditTeamData.SetCharacterDataList(e)` copies `e.F6n/G Gs/OGs/kGs` verbatim
/// and never derives them (`GetAllCharacterValue` is a plain sum of the three
/// stored values), so a team left unsent stays at level 1 forever.
pub const Entry = struct {
    role_id: i32,
    level: i32 = 1,
    attr: [3]i32 = .{ 0, 0, 0 },
    // Cumulative "like" earned from training (the EntrustRoleLevel.NeedLike
    // ladder is in this unit; a sum of the three capped attrs can never reach
    // it, so it is tracked separately and never capped). Autostruct default
    // keeps old saves loading (zon fills the missing field with 0).
    like: i32 = 0,
};

entries: []Entry = &.{},

pub fn find(info: *const MoonTeamInfo, role_id: i32) ?*Entry {
    for (info.entries) |*e| {
        if (e.role_id == role_id) return @constCast(e);
    }
    return null;
}

pub fn levelOf(info: *const MoonTeamInfo, role_id: i32) i32 {
    for (info.entries) |e| {
        if (e.role_id == role_id) return e.level;
    }
    return 1;
}

pub fn attrOf(info: *const MoonTeamInfo, role_id: i32) [3]i32 {
    for (info.entries) |e| {
        if (e.role_id == role_id) return e.attr;
    }
    return .{ 0, 0, 0 };
}

pub fn likeOf(info: *const MoonTeamInfo, role_id: i32) i32 {
    for (info.entries) |e| {
        if (e.role_id == role_id) return e.like;
    }
    return 0;
}

pub fn addLike(info: *MoonTeamInfo, gpa: Allocator, role_id: i32, add: i32) !void {
    const e = try getOrCreate(info, gpa, role_id);
    const next = @as(i64, e.like) + @as(i64, add);
    e.like = if (next > std.math.maxInt(i32)) std.math.maxInt(i32) else if (next < 0) 0 else @intCast(next);
}

fn getOrCreate(info: *MoonTeamInfo, gpa: Allocator, role_id: i32) !*Entry {
    if (find(info, role_id)) |e| return e;

    const new_entries = try gpa.alloc(Entry, info.entries.len + 1);
    @memcpy(new_entries[0..info.entries.len], info.entries);
    new_entries[info.entries.len] = .{ .role_id = role_id };

    if (info.entries.len != 0) gpa.free(info.entries);
    info.entries = new_entries;
    return &info.entries[info.entries.len - 1];
}

pub fn setLevel(info: *MoonTeamInfo, gpa: Allocator, role_id: i32, level: i32) !void {
    const e = try getOrCreate(info, gpa, role_id);
    e.level = level;
}

/// Adds a training delta; values saturate at `cap` (the row's AttributeMaxValue
/// in the client is only a bar scale, so the cap is passed in, not hard-coded).
pub fn addAttr(info: *MoonTeamInfo, gpa: Allocator, role_id: i32, delta: [3]i32, cap: i32) !void {
    const e = try getOrCreate(info, gpa, role_id);
    for (0..3) |i| {
        const next = @as(i64, e.attr[i]) + @as(i64, delta[i]);
        e.attr[i] = if (next > cap) cap else if (next < 0) 0 else @intCast(next);
    }
}

pub fn deinit(info: MoonTeamInfo, gpa: Allocator) void {
    std.zon.parse.free(gpa, info);
}
