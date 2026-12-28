const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const Assets = @import("../../data/Assets.zig");
const simple_activity2 = @import("simple_activity2.zig");
const ActivityProgressInfo = @import("../../fs/ActivityProgressInfo.zig");

const FileSystem = common.FileSystem;

// WheelTower (NewTowerClimbing, ActivityType 77) medal state.
//
// Client <-> wire (client Core/Define/Net/Protocol.js):
//   req 26935  `pav` {}                                  RequestMedalInfo
//   resp 27000 `vav` {yav@13 repeated Mav}                ParseMedalInfos
//   push 27000 same `vav` (client literals it as 27e3)
//   Mav {Sav@1 GroupId, UHn@2 SeasonId, bN_@3 CycleId, nvs@4 Progress, i4m@5 CompleteTime}
//
// Client derives CurrentMedalId = largest NewTowerMedal.Target <= Progress
// (WheelTowerData.Muv); the medal list marks one done when Target <= Progress.
// So the server owes raw Progress per group.
//
// Cycle groups (GroupId 1-3, 7-10): NewTowerParam maps ActivityId ->
// {SeasonId, CycleId}, and each cycle owns two NewTowerLevel rows (Diff=0
// trial, Diff=1 endless).  The medal targets equal the endless row's
// ScoreLevelRule values (12000..58000), so Progress is the endless level's
// best score, stored under grp_nt_score keyed by NewTowerLevel.Id.
//
// Season groups (GroupId 5, 6) have CycleId 0 and one Target each.  The client
// keeps one entry per group across a season (GetSeasonMedalGroupList walks the
// cycle groups and the season-wide groups separately), so these are the
// season-wide medals.  Their Targets are 7 and 13, and NewTowerSeasonAward holds
// exactly 13 rows for (SeasonId 2, CycleId 0) with Index 4..16 (Season 1 has 9
// rows, Index 4..12) and no Score column - so the reward tiers *are* the season
// ladder and a medal's Target is the tier ordinal it grants.  Index is a global
// reward index, not a 0- or 1-based tier id, so the code walks it as an opaque
// sort key.  Progress is therefore the number of season-wide reward
// tiers reached: tiers already claimed (`grp_nt_task` keyed by award Id) plus
// tiers the player's score in the current cycle already covers.  When a season
// has no CycleId 0 award rows (Season 1) the ladder is empty and Progress stays
// 0, which is safe.
//
// Scores are only written by activity_heavy_h2.newTowerSetScore, which has no
// caller yet (the WheelTower settle path is still missing), so Progress reads
// back as 0 until that lands.  Answering 0 here is correct and, unlike the old
// fallback reply, keeps the client's medal map populated.

const grp_nt_score: i32 = 5182;
const grp_nt_task: i32 = 5183;

pub const MedalEntry = struct {
    group_id: i32,
    season_id: i32,
    cycle_id: i32,
    progress: i32,
    complete_time: i64,
};

fn levelScore(info: ActivityProgressInfo, activity_id: i32, level_id: i32) i32 {
    const value = simple_activity2.getValue(info, activity_id, grp_nt_score, level_id);
    return std.math.cast(i32, value) orelse std.math.maxInt(i32);
}

fn cycleProgress(assets: *const Assets, info: ActivityProgressInfo, activity_id: i32, cycle_id: i32) i32 {
    var best: i32 = 0;
    for (assets.tables.new_tower_level.items) |level| {
        if (level.Param != cycle_id) continue;
        if (level.Diff == 0) continue;
        const score = levelScore(info, activity_id, level.Id);
        if (score > best) best = score;
    }
    return best;
}

fn cycleActivityId(assets: *const Assets, season_id: i32, cycle_id: i32) i32 {
    for (assets.tables.new_tower_param.items) |param| {
        if (param.SeasonId == season_id and param.CycleId == cycle_id) return param.ActivityId;
    }
    return 0;
}

/// Season-wide medal Progress = number of NewTowerSeasonAward (SeasonId,
/// CycleId 0) tiers already claimed, counted in ascending Index.  The rows'
/// Index starts at 4 (it is a global reward index, not a 1-based tier), so the
/// medal Targets 7 and 13 are "first 7 tiers" / "first 13 tiers".  The table
/// carries no score threshold, so a tier can only be counted once claimed.
/// Only ~13 rows exist per season, so the O(n^2) walk is fine and allocates
/// nothing.
fn seasonClaimedTiers(assets: *const Assets, info: ActivityProgressInfo, season_id: i32) i32 {
    var count: i32 = 0;
    var cursor: i32 = std.math.minInt(i32);
    while (true) {
        var next: i32 = std.math.maxInt(i32);
        for (assets.tables.new_tower_season_award.items) |award| {
            if (award.SeasonId != season_id or award.CycleId != 0) continue;
            if (award.Index <= cursor) continue;
            if (award.Index < next) next = award.Index;
        }
        if (next == std.math.maxInt(i32)) return count;

        var claimed = false;
        for (assets.tables.new_tower_season_award.items) |award| {
            if (award.SeasonId != season_id or award.CycleId != 0) continue;
            if (award.Index != next) continue;
            for (assets.tables.new_tower_param.items) |param| {
                if (param.SeasonId != season_id) continue;
                if (simple_activity2.getValue(info, param.ActivityId, grp_nt_task, award.Id) > 0) claimed = true;
            }
            if (claimed) break;
        }
        if (!claimed) return count;
        count += 1;
        cursor = next;
    }
}

pub fn buildMedalEntries(
    arena: std.mem.Allocator,
    assets: *const Assets,
    fs: *FileSystem,
    player_id: i32,
    now_sec: i64,
) !std.ArrayList(MedalEntry) {
    var entries: std.ArrayList(MedalEntry) = .empty;
    const info = simple_activity2.loadInfo(fs, arena, player_id);

    for (assets.tables.new_tower_medal.items) |medal| {
        var duplicate = false;
        for (entries.items) |e| {
            if (e.group_id == medal.GroupId) {
                duplicate = true;
                break;
            }
        }
        if (duplicate) continue;

        var progress: i32 = 0;
        if (medal.CycleId != 0) {
            // No fallback to "any NewTowerClimbing activity": a quarter whose
            // (season, cycle) has no NewTowerParam row has no score state of
            // its own, so reading another activity's progress keys would be
            // wrong data.  Report 0 instead.
            const activity_id = cycleActivityId(assets, medal.SeasonId, medal.CycleId);
            if (activity_id != 0) progress = cycleProgress(assets, info, activity_id, medal.CycleId);
        } else {
            progress = seasonClaimedTiers(assets, info, medal.SeasonId);
            if (medal.Target > 0 and progress > medal.Target) progress = medal.Target;
        }

        try entries.append(arena, .{
            .group_id = medal.GroupId,
            .season_id = medal.SeasonId,
            .cycle_id = medal.CycleId,
            .progress = progress,
            .complete_time = if (progress > 0) now_sec else 0,
        });
    }
    return entries;
}
