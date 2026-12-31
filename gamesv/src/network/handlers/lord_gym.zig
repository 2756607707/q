const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const mem = @import("../../mem.zig");
const Transaction = @import("../handlers.zig").Transaction;
const Assets = @import("../../data/Assets.zig");
const PlayerBasicComponent = @import("../../logic/component/player/PlayerBasicComponent.zig");
const activity_progress = @import("../../logic/helpers/activity_progress.zig");

const FileSystem = common.FileSystem;
const log = std.log.scoped(.lord_gym);

// Progress is stored in the player's activity-progress file under activity_id 0:
//   * group 4810: FilterType -> highest cleared Difficulty
//   * group 4811: LordGym Id  -> clear timestamp (seconds)
//   * group 4812: LordGym Id  -> read flag
const grp_lord_gym_pass_diff: i32 = 4810;
const grp_lord_gym_pass_time: i32 = 4811;
const grp_lord_gym_read: i32 = 4812;

fn clampI32(value: i64) i32 {
    if (value <= 0) return 0;
    if (value >= std.math.maxInt(i32)) return std.math.maxInt(i32);
    return @intCast(value);
}

pub fn onLordGymInfoRequest(
    txn: *Transaction(pb.LordGymInfoRequest),
    alloc: mem.Alloc,
    fs: *FileSystem,
    assets: *const Assets,
    basic_comp: *const PlayerBasicComponent,
) !void {
    const player_id = basic_comp.player_id;
    const info = activity_progress.load(fs, alloc.arena, player_id) catch |err| blk: {
        log.warn("failed to load activity progress for {d}: {t}", .{ player_id, err });
        break :blk @import("../../fs/ActivityProgressInfo.zig"){};
    };
    var response: pb.LordGymInfoResponse = .{};

    for (assets.tables.lord_gym.items) |row| {
        const difficulty = row.Difficulty;
        if (difficulty <= 1) continue;
        if (row.FilterType <= 0) continue;
        const cleared = activity_progress.get(info, 0, grp_lord_gym_pass_diff, row.FilterType, 0);
        if (difficulty != cleared + 1) continue;
        var already = false;
        for (response.LordGymGroupInfos.items) |existing| {
            if (existing.GroupId == row.FilterType) {
                already = true;
                break;
            }
        }
        if (already) continue;
        try response.LordGymGroupInfos.append(alloc.arena, .{
            .GroupId = row.FilterType,
            .PassDiff = clampI32(cleared),
        });
    }

    for (assets.tables.lord_gym.items) |row| {
        const pass_time = activity_progress.get(info, 0, grp_lord_gym_pass_time, row.Id, 0);
        if (pass_time > 0) {
            try response.LordGymPassRecords.append(alloc.arena, .{
                .LoadGymId = row.Id,
                .PassTime = clampI32(pass_time),
                .RoleIds = .empty,
            });
        }
        if (activity_progress.get(info, 0, grp_lord_gym_read, row.Id, 0) > 0) {
            try response.ReadLoadGymIds.append(alloc.arena, row.Id);
        }
    }

    for (assets.tables.lord_gym_entrance.items) |entrance| {
        try response.LordGymEntranceInfos.append(alloc.arena, .{
            .ConfigId = entrance.Id,
            .EffectBeginTime = 0,
            .EffectEndTime = std.math.maxInt(i64),
        });
    }

    for (assets.tables.lord_gym.items) |row| {
        if (row.Difficulty <= 1) {
            try response.UnlockLoadGymIds.append(alloc.arena, row.Id);
            continue;
        }
        const cleared = activity_progress.get(info, 0, grp_lord_gym_pass_diff, row.FilterType, 0);
        if (row.Difficulty <= cleared + 1) {
            try response.UnlockLoadGymIds.append(alloc.arena, row.Id);
        }
    }

    txn.respond(response);
}
