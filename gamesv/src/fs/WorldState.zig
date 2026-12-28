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

pub fn deinit(info: WorldState, gpa: Allocator) void {
    std.zon.parse.free(gpa, info);
}
