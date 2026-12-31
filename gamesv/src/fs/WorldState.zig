const WorldState = @This();
const std = @import("std");

const Allocator = std.mem.Allocator;

pub const default: WorldState = .{};
pub const data_path = "world_state";

pub const Consumed = struct {
    map_id: i32 = 0,
    entity_id: i64 = 0,
};

pub const LevelPlayClaim = struct {
    level_play_id: i32 = 0,
    first_claimed: bool = false,
    claim_count: i32 = 0,
    last_claim_time: i64 = 0,
};

consumed: []Consumed = &.{},
level_play_claims: []LevelPlayClaim = &.{},
read_displays: []i32 = &.{},
// The set of level plays the player is currently inside lives on
// PlayerWorldComponent (level_play_inside_now), NOT here: it mirrors the
// client's per-session LevelPlayModel.$pi set, which is dropped on every
// login. Persisting it meant a player who logged out inside a play never
// received the Enter notify for that play again in the next session, so the
// client never put it back into $pi (tracking/map mark missing) until the
// player first walked past the leave radius.

pub fn has(info: WorldState, map_id: i32, entity_id: i64) bool {
    for (info.consumed) |entry| {
        if (entry.map_id == map_id and entry.entity_id == entity_id) return true;
    }
    return false;
}

pub fn mark(info: *WorldState, gpa: Allocator, map_id: i32, entity_id: i64) !void {
    if (has(info.*, map_id, entity_id)) return;

    const entries = try gpa.alloc(Consumed, info.consumed.len + 1);
    @memcpy(entries[0..info.consumed.len], info.consumed);
    entries[info.consumed.len] = .{ .map_id = map_id, .entity_id = entity_id };

    if (info.consumed.len != 0) gpa.free(info.consumed);
    info.consumed = entries;
}

pub fn findLevelPlayClaim(info: *const WorldState, level_play_id: i32) ?LevelPlayClaim {
    for (info.level_play_claims) |entry| {
        if (entry.level_play_id == level_play_id) return entry;
    }
    return null;
}

pub fn levelPlayClaimed(info: *const WorldState, level_play_id: i32) bool {
    const claim = findLevelPlayClaim(info, level_play_id) orelse return false;
    return claim.claim_count > 0;
}

pub fn markLevelPlayClaim(info: *WorldState, gpa: Allocator, level_play_id: i32, now: i64) !LevelPlayClaim {
    if (level_play_id <= 0) return .{};
    for (info.level_play_claims) |*entry| {
        if (entry.level_play_id == level_play_id) {
            entry.first_claimed = true;
            entry.claim_count += 1;
            entry.last_claim_time = now;
            return entry.*;
        }
    }

    const claims = try gpa.alloc(LevelPlayClaim, info.level_play_claims.len + 1);
    @memcpy(claims[0..info.level_play_claims.len], info.level_play_claims);
    claims[info.level_play_claims.len] = .{
        .level_play_id = level_play_id,
        .first_claimed = true,
        .claim_count = 1,
        .last_claim_time = now,
    };
    if (info.level_play_claims.len != 0) gpa.free(info.level_play_claims);
    info.level_play_claims = claims;
    return claims[claims.len - 1];
}

pub fn hasReadDisplay(info: *const WorldState, display_id: i32) bool {
    return std.mem.indexOfScalar(i32, info.read_displays, display_id) != null;
}

pub fn markReadDisplay(info: *WorldState, gpa: Allocator, display_id: i32) !bool {
    if (display_id <= 0) return false;
    if (hasReadDisplay(info, display_id)) return false;

    const next = try gpa.alloc(i32, info.read_displays.len + 1);
    @memcpy(next[0..info.read_displays.len], info.read_displays);
    next[info.read_displays.len] = display_id;
    if (info.read_displays.len != 0) gpa.free(info.read_displays);
    info.read_displays = next;
    return true;
}

pub fn deinit(info: WorldState, gpa: Allocator) void {
    std.zon.parse.free(gpa, info);
}
