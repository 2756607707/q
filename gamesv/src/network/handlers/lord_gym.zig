const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const mem = @import("../../mem.zig");
const Transaction = @import("../handlers.zig").Transaction;
const Assets = @import("../../data/Assets.zig");
const PlayerBasicComponent = @import("../../logic/component/player/PlayerBasicComponent.zig");
const PlayerDungeonComponent = @import("../../logic/component/player/PlayerDungeonComponent.zig");
const simple_activity2 = @import("../../logic/helpers/simple_activity2.zig");
const activity_progress = @import("../../logic/helpers/activity_progress.zig");

const FileSystem = common.FileSystem;
const log = std.log.scoped(.lord_gym);

// Traditional Lord Gym ("领主试炼") is NOT the CyberPunk AdamSmasher system:
//   * LordGym.json        144 rows, keyed by Id, grouped by FilterType 1/3/4/5,
//                         Difficulty 1..6, carries PlayId / RewardId /
//                         MonsterList / LockCon.
//   * LordGymEntrance.json 24 entrances, each listing six LordGym ids.
//   * Instances 3924..3927 are InstSubType 48 and host these fights.
// The peer CyberPunk path lives in helpers/cyberpunk.zig and must not be mixed
// in here (their id spaces do not overlap).
//
// Progress is stored in the player's activity-progress file under activity_id 0
// (a namespace rather than an activity):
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

fn lordGymRow(assets: *const Assets, gym_id: i32) ?Assets.DataTables.LordGym {
    for (assets.tables.lord_gym.items) |row| {
        if (row.Id == gym_id) return row;
    }
    return null;
}

pub fn gymRow(assets: *const Assets, gym_id: i32) ?Assets.DataTables.LordGym {
    return lordGymRow(assets, gym_id);
}

// 24178 Ass {} -> 24508 Pss
//   {13 jxs UnlockLoadGymIds, 11 Wxs ReadLoadGymIds, 15 Kxs pass records,
//    5 rsd entrances, 12 D80 group progress}
pub fn onLordGymInfoRequest(
    txn: *Transaction(pb.LordGymInfoRequest),
    alloc: mem.Alloc,
    fs: *FileSystem,
    assets: *const Assets,
    basic_comp: *const PlayerBasicComponent,
) !void {
    const player_id = basic_comp.player_id;
    const info = simple_activity2.loadInfo(fs, alloc.arena, player_id);
    var response: pb.LordGymInfoResponse = .{};

    // Group progress drives the client's unlock rule:
    //   LgDifficulty <= HighestPassedFilterType + 1
    for (assets.tables.lord_gym.items) |row| {
        const difficulty = row.Difficulty;
        if (difficulty <= 1) continue; // difficulty 1 is always open
        if (row.FilterType <= 0) continue;
        const cleared = simple_activity2.getValue(info, 0, grp_lord_gym_pass_diff, row.FilterType);
        if (difficulty != cleared + 1) continue;
        // One entry per FilterType is enough; the client keeps a map keyed by S9n.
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
        const pass_time = simple_activity2.getValue(info, 0, grp_lord_gym_pass_time, row.Id);
        if (pass_time > 0) {
            try response.LordGymPassRecords.append(alloc.arena, .{
                .LoadGymId = row.Id,
                .PassTime = clampI32(pass_time),
                .RoleIds = .empty,
            });
        }
        if (simple_activity2.getValue(info, 0, grp_lord_gym_read, row.Id) > 0) {
            try response.ReadLoadGymIds.append(alloc.arena, row.Id);
        }
    }

    // Entrances are client-side scenery; the window is reported as open so the
    // client's `serverTime <= EffectEndTime` check passes.
    for (assets.tables.lord_gym_entrance.items) |entrance| {
        try response.LordGymEntranceInfos.append(alloc.arena, .{
            .ConfigId = entrance.Id,
            .EffectBeginTime = 0,
            .EffectEndTime = std.math.maxInt(i64),
        });
    }

    // UnlockLoadGymIds is a derived set: every gym whose Difficulty is at or
    // below its group's cleared difficulty + 1.
    for (assets.tables.lord_gym.items) |row| {
        if (row.Difficulty <= 1) {
            try response.UnlockLoadGymIds.append(alloc.arena, row.Id);
            continue;
        }
        const cleared = simple_activity2.getValue(info, 0, grp_lord_gym_pass_diff, row.FilterType);
        if (row.Difficulty <= cleared + 1) {
            try response.UnlockLoadGymIds.append(alloc.arena, row.Id);
        }
    }

    txn.respond(response);
}

// 16902 wss {1 y7n LoadGymId} -> 25090 xss {3 Q4n}
// LordGymController treats a non-KRs Q4n as a failure and opens an error tip;
// an omitted Optional decodes client-side as `undefined`, so it must be set.
pub fn onLordGymBeginRequest(
    txn: *Transaction(pb.LordGymBeginRequest),
    assets: *const Assets,
    fs: *FileSystem,
    alloc: mem.Alloc,
    basic_comp: *const PlayerBasicComponent,
    dungeon_comp: *PlayerDungeonComponent,
    io: std.Io,
) !void {
    const gym_id = txn.message.LoadGymId;
    if (lordGymRow(assets, gym_id) == null) {
        txn.respond(.{ .ErrorCode = .RequestParamError });
        return;
    }
    // The client sends 16902 before entering the entrance's instance, so this
    // is where the run's gym id becomes known; the instance join and the clear
    // settle both read it back from the session.
    dungeon_comp.lord_gym_id = gym_id;
    dungeon_comp.lord_gym_started_sec = (std.Io.Clock.real).now(io).toSeconds();
    dungeon_comp.lord_gym_result_sent = false;
    // Mark the entry as read as a side effect of beginning it, matching the
    // client's own ReadLordGym follow-up when the id was never opened.
    var info = simple_activity2.loadInfo(fs, alloc.arena, basic_comp.player_id);
    if (simple_activity2.getValue(info, 0, grp_lord_gym_read, gym_id) <= 0) {
        info = activity_progress.set(alloc.arena, info, 0, grp_lord_gym_read, gym_id, 1) catch |err| {
            log.err("lord gym read flag save failed: {t}", .{err});
            txn.respond(.{ .ErrorCode = .InternalError });
            return;
        };
        if (!simple_activity2.saveInfo(fs, alloc.arena, basic_comp.player_id, info)) {
            txn.respond(.{ .ErrorCode = .InternalError });
            return;
        }
    }
    txn.respond(.{ .ErrorCode = .Success });
}

// 22064 bss {10 y7n LoadGymId} -> 21070 Bss {14 Q4n}
pub fn onLordGymReadRequest(
    txn: *Transaction(pb.LordGymReadRequest),
    fs: *FileSystem,
    alloc: mem.Alloc,
    basic_comp: *const PlayerBasicComponent,
) !void {
    const gym_id = txn.message.LoadGymId;
    var info = simple_activity2.loadInfo(fs, alloc.arena, basic_comp.player_id);
    if (simple_activity2.getValue(info, 0, grp_lord_gym_read, gym_id) <= 0) {
        info = activity_progress.set(alloc.arena, info, 0, grp_lord_gym_read, gym_id, 1) catch |err| {
            log.err("lord gym read flag save failed: {t}", .{err});
            txn.respond(.{ .ErrorCode = .InternalError });
            return;
        };
        if (!simple_activity2.saveInfo(fs, alloc.arena, basic_comp.player_id, info)) {
            txn.respond(.{ .ErrorCode = .InternalError });
            return;
        }
    }
    txn.respond(.{ .ErrorCode = .Success });
}

/// Record a clear. Called from the instance settle path once a LordGym fight
/// (InstSubType 48) completes: it raises the group's cleared difficulty and
/// stores the timestamp the info response reports back.
pub fn recordClear(
    fs: *FileSystem,
    alloc: mem.Alloc,
    assets: *const Assets,
    player_id: i32,
    gym_id: i32,
    now_sec: i64,
) !bool {
    const row = lordGymRow(assets, gym_id) orelse return false;
    var info = simple_activity2.loadInfo(fs, alloc.arena, player_id);
    info = try activity_progress.set(alloc.arena, info, 0, grp_lord_gym_pass_time, gym_id, now_sec);
    if (row.FilterType > 0) {
        const cleared = simple_activity2.getValue(info, 0, grp_lord_gym_pass_diff, row.FilterType);
        if (row.Difficulty > cleared) {
            info = try activity_progress.set(
                alloc.arena,
                info,
                0,
                grp_lord_gym_pass_diff,
                row.FilterType,
                row.Difficulty,
            );
        }
    }
    return simple_activity2.saveInfo(fs, alloc.arena, player_id, info);
}
