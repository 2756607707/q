const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const Assets = @import("../../data/Assets.zig");
const mem = @import("../../mem.zig");
const Connection = @import("../../network/Connection.zig");
const comp_util = @import("../component/comp_util.zig");
const file_util = @import("../../fs/file_util.zig");
const SlashAndTowerInfo = @import("../../fs/SlashAndTowerInfo.zig");
const SlashAndTowerCfg = @import("../../data/tables/SlashAndTowerCfg.zig");
const SlashAndTowerReward = @import("../../data/tables/SlashAndTowerReward.zig");
const PlayerBasicComponent = @import("../component/player/PlayerBasicComponent.zig");
const PlayerInventoryComponent = @import("../component/player/PlayerInventoryComponent.zig");
const reward = @import("reward.zig");

const FileSystem = common.FileSystem;
const log = std.log.scoped(.slash_tower);

const day_seconds: i64 = 24 * 60 * 60;
pub const season_duration_seconds: i64 = 14 * day_seconds;

pub const SeasonChange = struct {
    updated: bool = false,
    dirty: bool = false,
};

pub const ClaimOutcome = struct {
    code: pb.ErrorCode = .Success,
    reward_ids: std.ArrayList(i32) = .empty,
};

pub const ReviewOutcome = struct {
    max_score: i32 = 0,
    total_score: i32 = 0,
    records: std.ArrayList(pb.SlashAndTowerReviewRecord) = .empty,
};

pub const HistoryOutcome = struct {
    self_record: ?pb.SlashAndTowerHistory = null,
    stage_record: ?pb.SlashAndTowerHistory = null,
};

pub fn loadInfo(gpa: std.mem.Allocator, fs: *FileSystem, player_id: i32) SlashAndTowerInfo {
    var scratch_state = std.heap.ArenaAllocator.init(gpa);
    defer scratch_state.deinit();
    const loaded = file_util.loadZon(
        SlashAndTowerInfo,
        gpa,
        scratch_state.allocator(),
        fs,
        "player/{d}/{s}",
        .{ player_id, SlashAndTowerInfo.data_path },
    ) catch |err| blk: {
        log.err("failed to load slash tower info for player {d}: {t}", .{ player_id, err });
        break :blk null;
    };
    return loaded orelse .{};
}

pub fn saveInfo(fs: *FileSystem, player_id: i32, info: *const SlashAndTowerInfo, arena: std.mem.Allocator) !void {
    const path = try std.fmt.allocPrint(arena, "player/{d}/{s}", .{ player_id, SlashAndTowerInfo.data_path });
    try comp_util.saveStruct(fs, info.*, path, arena);
}

pub fn activeSeason(assets: *const Assets) i32 {
    var season: i32 = 0;
    for (assets.tables.slash_and_tower_cfg.items) |row| {
        if (row.Season > season) season = row.Season;
    }
    return season;
}

pub fn ensureSeason(info: *SlashAndTowerInfo, gpa: std.mem.Allocator, current_season: i32) SeasonChange {
    if (current_season <= 0) return .{};
    if (info.season == 0) {
        info.season = current_season;
        return .{ .dirty = true };
    }
    if (info.season == current_season) return .{};
    info.resetForSeason(gpa, current_season);
    return .{ .updated = true, .dirty = true };
}

fn cfgLessThan(_: void, a: SlashAndTowerCfg, b: SlashAndTowerCfg) bool {
    if (a.OrderIndex != b.OrderIndex) return a.OrderIndex < b.OrderIndex;
    return a.Id < b.Id;
}

fn collectSeasonRows(
    alloc: std.mem.Allocator,
    assets: *const Assets,
    season: i32,
) !std.ArrayList(SlashAndTowerCfg) {
    var rows: std.ArrayList(SlashAndTowerCfg) = .empty;
    for (assets.tables.slash_and_tower_cfg.items) |row| {
        if (row.Season != season) continue;
        try rows.append(alloc, row);
    }
    std.mem.sort(SlashAndTowerCfg, rows.items, {}, cfgLessThan);
    return rows;
}

fn recordTotal(record: *const SlashAndTowerInfo.StageRecord) i32 {
    const first = @max(record.first_score, 0);
    const second = @max(record.second_score, 0);
    return std.math.add(i32, first, second) catch std.math.maxInt(i32);
}

fn stageIsPassed(
    info: *const SlashAndTowerInfo,
    row: SlashAndTowerCfg,
) bool {
    const record = info.findRecordConst(row.Id) orelse return false;
    if (record.passed) return true;
    if (row.EndLess or row.PassScore <= 0) return false;
    return recordTotal(record) >= row.PassScore;
}

fn stageIsUnlocked(
    assets: *const Assets,
    info: *const SlashAndTowerInfo,
    row: SlashAndTowerCfg,
) bool {
    for (row.PreLevel) |pre_id| {
        const pre_row = assets.tables.slash_and_tower_cfg.getDataById(pre_id) orelse continue;
        // Earlier-season stages are treated as already satisfied; the client
        // only receives the active season's stage list.
        if (pre_row.Season != row.Season) continue;
        if (!stageIsPassed(info, pre_row)) return false;
    }
    return true;
}

fn buildBattle(
    alloc: std.mem.Allocator,
    roles: []const i32,
    skills: []const i32,
    buff: i32,
) !pb.BattleFormation {
    var select_roles: std.ArrayList(i32) = .empty;
    try select_roles.appendSlice(alloc, roles);
    var skill_branches: std.ArrayList(i32) = .empty;
    try skill_branches.appendSlice(alloc, skills);
    return .{
        .SelectRoles = select_roles,
        .BuffSelect = buff,
        .SkillBranchIds = skill_branches,
    };
}

pub fn buildLevelPlays(
    alloc: mem.Alloc,
    assets: *const Assets,
    info: *const SlashAndTowerInfo,
    season: i32,
) !std.ArrayList(pb.SlashLevelPlayInfo) {
    const rows = try collectSeasonRows(alloc.arena, assets, season);

    var levels: std.ArrayList(pb.SlashLevelPlayInfo) = .empty;
    try levels.ensureTotalCapacity(alloc.arena, rows.items.len);
    for (rows.items) |row| {
        const record = if (info.findRecordConst(row.Id)) |rec| rec.* else SlashAndTowerInfo.StageRecord{};
        const unlocked = stageIsUnlocked(assets, info, row);
        const passed = stageIsPassed(info, row);
        levels.appendAssumeCapacity(.{
            .Id = row.Id,
            // The proto field named IsLocked carries client MT_, which the
            // client assigns directly to ProtoIsUnLocked (true = unlocked).
            .IsLocked = unlocked,
            .FirstScore = @max(record.first_score, 0),
            .SecondScore = @max(record.second_score, 0),
            .FirstBattle = try buildBattle(alloc.arena, record.first_roles, record.first_skills, record.first_buff),
            .SecondBattle = try buildBattle(alloc.arena, record.second_roles, record.second_skills, record.second_buff),
            .IsPassed = passed,
            .IsEasyPass = record.quick_pass,
        });
    }
    return levels;
}

pub fn buildRewardIds(
    alloc: std.mem.Allocator,
    info: *const SlashAndTowerInfo,
) !std.ArrayList(i32) {
    var ids: std.ArrayList(i32) = .empty;
    try ids.appendSlice(alloc, info.rewards_received);
    return ids;
}

fn appendUnique(list: *std.ArrayList(i32), alloc: std.mem.Allocator, value: i32) !void {
    if (value <= 0) return;
    for (list.items) |existing| {
        if (existing == value) return;
    }
    try list.append(alloc, value);
}

pub fn buildBuffCache(
    alloc: std.mem.Allocator,
    assets: *const Assets,
    info: *const SlashAndTowerInfo,
    season: i32,
) !std.ArrayList(i32) {
    var ids: std.ArrayList(i32) = .empty;
    for (assets.tables.slash_and_tower_cfg.items) |row| {
        if (row.Season != season) continue;
        const record = info.findRecordConst(row.Id) orelse continue;
        try appendUnique(&ids, alloc, record.first_buff);
        try appendUnique(&ids, alloc, record.second_buff);
    }
    return ids;
}

pub fn haveEndlessRecord(
    assets: *const Assets,
    info: *const SlashAndTowerInfo,
    season: i32,
) bool {
    for (assets.tables.slash_and_tower_cfg.items) |row| {
        if (row.Season != season or !row.EndLess) continue;
        const record = info.findRecordConst(row.Id) orelse continue;
        if (recordTotal(record) > 0 or record.first_roles.len != 0 or record.second_roles.len != 0) {
            return true;
        }
    }
    return false;
}

fn areaScore(
    assets: *const Assets,
    info: *const SlashAndTowerInfo,
    season: i32,
    end_less: bool,
) i64 {
    var total: i64 = 0;
    for (assets.tables.slash_and_tower_cfg.items) |row| {
        if (row.Season != season or row.EndLess != end_less) continue;
        const record = info.findRecordConst(row.Id) orelse continue;
        total += recordTotal(record);
    }
    return total;
}

pub fn claimScoreRewards(
    alloc: mem.Alloc,
    fs: *FileSystem,
    conn: *Connection,
    io: std.Io,
    assets: *const Assets,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    player_id: i32,
    stage_id: i32,
    requested: []const i32,
) !ClaimOutcome {
    if (requested.len == 0) return .{};

    var info = loadInfo(alloc.gpa, fs, player_id);
    defer info.deinit(alloc.gpa);
    const season = activeSeason(assets);
    _ = ensureSeason(&info, alloc.gpa, season);

    var validated: std.ArrayList(SlashAndTowerReward) = .empty;
    var seen: std.ArrayList(i32) = .empty;
    for (requested) |id| {
        if (id <= 0) return .{ .code = .SlashAndTowerRewardErr };
        for (seen.items) |existing| {
            if (existing == id) return .{ .code = .SlashAndTowerParamErr };
        }
        const row = assets.tables.slash_and_tower_reward.getDataById(id) orelse
            return .{ .code = .SlashAndTowerAwardCfgErr };
        if (row.BelongToSeason != stage_id) return .{ .code = .SlashAndTowerRewardErr };
        if (row.RewardId <= 0) return .{ .code = .SlashAndTowerAwardCfgErr };
        if (info.hasReward(id)) return .{ .code = .SlashAndTowerReceivedLevelAward };
        const score = areaScore(assets, &info, row.BelongToSeason, row.EndLessReward);
        if (score < @as(i64, row.SumScore)) return .{ .code = .SlashAndTowerNotReward };
        try validated.append(alloc.arena, row);
        try seen.append(alloc.arena, id);
    }

    for (validated.items) |row| {
        reward.grantReward(fs, conn, io, alloc, assets, inventory_comp, basic_comp, row.RewardId) catch |err| {
            log.err("failed to grant slash tower reward {d} (rewardId {d}) for player {d}: {t}", .{
                row.Id,
                row.RewardId,
                player_id,
                err,
            });
            return err;
        };
    }
    for (validated.items) |row| {
        _ = try info.addReward(alloc.gpa, row.Id);
    }
    try saveInfo(fs, player_id, &info, alloc.arena);

    var claimed: std.ArrayList(i32) = .empty;
    try claimed.appendSlice(alloc.arena, seen.items);
    return .{ .code = .Success, .reward_ids = claimed };
}

pub fn buildReview(
    alloc: mem.Alloc,
    assets: *const Assets,
    info: *const SlashAndTowerInfo,
    season: i32,
) !ReviewOutcome {
    const rows = try collectSeasonRows(alloc.arena, assets, season);
    var outcome: ReviewOutcome = .{};
    try outcome.records.ensureTotalCapacity(alloc.arena, rows.items.len);
    for (rows.items) |row| {
        const record = info.findRecordConst(row.Id);
        const score: i32 = if (record) |rec| recordTotal(rec) else 0;
        const quick_pass: bool = if (record) |rec| rec.quick_pass else false;
        if (score > outcome.max_score) outcome.max_score = score;
        outcome.total_score = std.math.add(i32, outcome.total_score, @max(score, 0)) catch std.math.maxInt(i32);
        outcome.records.appendAssumeCapacity(.{
            .gG_ = row.Id,
            .SMs = score,
            .hLd = quick_pass,
        });
    }
    return outcome;
}

fn buildTeam(
    alloc: std.mem.Allocator,
    roles: []const i32,
    skills: []const i32,
    buff: i32,
) !pb.SlashAndTowerTeam {
    var team: pb.SlashAndTowerTeam = .{ .AL_ = buff };
    try team.RL_.appendSlice(alloc, roles);
    try team.sjC.appendSlice(alloc, skills);
    return team;
}

fn buildHistory(
    alloc: std.mem.Allocator,
    row: SlashAndTowerCfg,
    record: *const SlashAndTowerInfo.StageRecord,
) !pb.SlashAndTowerHistory {
    const first_team = try buildTeam(alloc, record.first_roles, record.first_skills, record.first_buff);
    const second_team = try buildTeam(alloc, record.second_roles, record.second_skills, record.second_buff);
    return .{
        .s5n = row.Id,
        .LL_ = .{
            .TL_ = first_team,
            .tBs = @max(record.first_score, 0),
            .bL_ = 0,
            .cG_ = .empty,
        },
        .wL_ = .{
            .TL_ = second_team,
            .tBs = @max(record.second_score, 0),
            .bL_ = 0,
            .cG_ = .empty,
        },
        .uG_ = record.updated_at,
    };
}

pub fn buildEndlessHistory(
    alloc: mem.Alloc,
    assets: *const Assets,
    info: *const SlashAndTowerInfo,
    season: i32,
) !HistoryOutcome {
    const rows = try collectSeasonRows(alloc.arena, assets, season);
    var best_row: ?SlashAndTowerCfg = null;
    var best_record: ?*const SlashAndTowerInfo.StageRecord = null;
    var best_score: i32 = -1;

    for (rows.items) |row| {
        if (!row.EndLess) continue;
        const record = info.findRecordConst(row.Id) orelse continue;
        const score = recordTotal(record);
        if (best_record == null or score > best_score) {
            best_record = record;
            best_row = row;
            best_score = score;
        }
    }

    const record = best_record orelse return .{};
    if (recordTotal(record) <= 0 and record.first_roles.len == 0 and record.second_roles.len == 0) {
        return .{};
    }
    const history = try buildHistory(alloc.arena, best_row.?, record);
    return .{ .self_record = history };
}
