const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const mem = @import("../../mem.zig");
const Assets = @import("../../data/Assets.zig");
const Connection = @import("../../network/Connection.zig");
const PlayerSheriffComponent = @import("../component/player/PlayerSheriffComponent.zig");
const PlayerBasicComponent = @import("../component/player/PlayerBasicComponent.zig");
const PlayerInventoryComponent = @import("../component/player/PlayerInventoryComponent.zig");
const PlayerQuestComponent = @import("../component/player/PlayerQuestComponent.zig");
const PlayerSideQuestComponent = @import("../component/player/PlayerSideQuestComponent.zig");
const PlayerEchoComponent = @import("../component/player/PlayerEchoComponent.zig");
const SheriffInfo = @import("../../fs/SheriffInfo.zig");
const condition_eval = @import("condition_eval.zig");
const Reward = @import("reward.zig");

const FileSystem = common.FileSystem;
const log = std.log.scoped(.sheriff);

pub const Context = struct {
    alloc: mem.Alloc,
    fs: *FileSystem,
    assets: *const Assets,
    conn: *Connection,
    io: std.Io,
    sheriff_comp: *PlayerSheriffComponent,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
    echo_comp: *const PlayerEchoComponent,
};

fn makeConditionCtx(ctx: *const Context) condition_eval.Ctx {
    return .{
        .assets = ctx.assets,
        .basic_comp = ctx.basic_comp,
        .inventory_comp = ctx.inventory_comp,
        .quest_comp = ctx.quest_comp,
        .side_quest_comp = ctx.side_quest_comp,
        .echo_comp = ctx.echo_comp,
        .shop_comp = null,
    };
}

fn isKnownConditionType(cond_type: []const u8) bool {
    const supported = [_][]const u8{
        "CheckLevel",
        "CheckOriginWorldLevel",
        "CheckCurWorldLevel",
        "CheckFuncOpen",
        "ItemCheck",
        "CalabashLevel",
        "NewQuestState",
        "NewQuestStepState",
        "QuestNodeStatus",
        "CheckShop",
    };
    for (supported) |name| {
        if (std.mem.eql(u8, cond_type, name)) return true;
    }
    return false;
}

fn conditionSatisfied(ctx: *const Context, condition_id: i32, depth: u8) bool {
    if (depth > 8) return false;
    if (ctx.assets.tables.condition.getDataById(condition_id)) |cond| {
        // Sheriff conditions reference LevelPlayComplete and other events the
        // server does not track yet; treat unknown condition types as open
        // instead of locking the whole zone.
        if (!isKnownConditionType(cond.Type)) return true;
        return condition_eval.evaluateCondition(makeConditionCtx(ctx), condition_id, 0);
    }
    if (ctx.assets.tables.condition_group.getDataById(condition_id) != null) {
        return groupSatisfied(ctx, condition_id, depth + 1);
    }
    return true;
}

fn groupSatisfied(ctx: *const Context, group_id: i32, depth: u8) bool {
    if (group_id == 0) return true;
    if (depth > 8) return false;
    const group = ctx.assets.tables.condition_group.getDataById(group_id) orelse return true;
    if (group.GroupId.len == 0) return true;

    var satisfied: usize = 0;
    for (group.GroupId) |condition_id| {
        if (conditionSatisfied(ctx, condition_id, depth + 1)) satisfied += 1;
    }
    return switch (group.Relation) {
        0 => satisfied == group.GroupId.len,
        1 => satisfied > 0,
        else => false,
    };
}

pub fn anomalyUnlocked(ctx: *const Context, anomaly_id: i32) bool {
    const anomaly = ctx.assets.tables.sheriff_anomaly.getDataById(anomaly_id) orelse return false;
    return groupSatisfied(ctx, anomaly.UnlockConditionGroupId, 0);
}

fn clueBelongsTo(assets: *const Assets, anomaly_id: i32, clue_id: i32) bool {
    const clue = assets.tables.sheriff_clue.getDataById(clue_id) orelse return false;
    return clue.SheriffAnomalyId == anomaly_id;
}

fn progressBelongsTo(assets: *const Assets, anomaly_id: i32, progress_id: i32) bool {
    const progress = assets.tables.sheriff_progress.getDataById(progress_id) orelse return false;
    return progress.SheriffAnomalyId == anomaly_id;
}

fn ensureAnomalyState(ctx: *const Context, anomaly_id: i32) !*SheriffInfo.AnomalyState {
    const info = &ctx.sheriff_comp.info;
    if (info.findAnomalyMut(anomaly_id)) |existing| return existing;

    var clues: std.ArrayList(i32) = .empty;
    for (ctx.assets.tables.sheriff_clue.items) |clue| {
        if (clue.SheriffAnomalyId == anomaly_id) {
            try clues.append(ctx.alloc.arena, clue.Id);
        }
    }
    return try SheriffInfo.ensureAnomaly(info, ctx.alloc.gpa, anomaly_id, clues.items);
}

fn ensureCriminalState(ctx: *const Context, criminal_id: i32) !?*SheriffInfo.CriminalState {
    const cfg = ctx.assets.tables.sheriff_criminal.getDataById(criminal_id) orelse return null;
    const info = &ctx.sheriff_comp.info;
    return try SheriffInfo.ensureCriminal(info, ctx.alloc.gpa, criminal_id, cfg.InitIdentityId);
}

pub fn buildAnomalyInfo(ctx: *const Context, anomaly_id: i32) !pb.SheriffAnomalyInfo {
    const anomaly = ctx.assets.tables.sheriff_anomaly.getDataById(anomaly_id) orelse
        return error.SheriffAnomalyNotFound;

    const unlocked = groupSatisfied(ctx, anomaly.UnlockConditionGroupId, 0);
    const state = ctx.sheriff_comp.info.findAnomaly(anomaly_id);

    var clue_ids: std.ArrayList(i32) = .empty;
    var progress_ids: std.ArrayList(i32) = .empty;
    if (unlocked) {
        if (state) |st| {
            for (st.clue_ids) |clue_id| {
                if (clueBelongsTo(ctx.assets, anomaly_id, clue_id)) {
                    try clue_ids.append(ctx.alloc.arena, clue_id);
                }
            }
            for (st.progress_ids) |progress_id| {
                if (progressBelongsTo(ctx.assets, anomaly_id, progress_id)) {
                    try progress_ids.append(ctx.alloc.arena, progress_id);
                }
            }
        } else {
            // World clue-unlock events are not wired yet; expose the anomaly's
            // clue set once it is reachable so the inference UI stays playable.
            for (ctx.assets.tables.sheriff_clue.items) |clue| {
                if (clue.SheriffAnomalyId == anomaly_id) {
                    try clue_ids.append(ctx.alloc.arena, clue.Id);
                }
            }
        }
    }

    return .{
        .AnomalyId = anomaly_id,
        .ClueIds = clue_ids,
        .ProgressIds = progress_ids,
        .EndingId = if (state) |st| st.ending_id else 0,
        .CompleteTime = if (state) |st| st.complete_time else 0,
        .IsActivated = if (state) |st| st.is_activated else false,
        .IsUnlocked = unlocked,
    };
}

pub fn buildCriminalInfo(ctx: *const Context, criminal_id: i32) ?pb.SheriffCriminalInfo {
    const criminal = ctx.assets.tables.sheriff_criminal.getDataById(criminal_id) orelse return null;
    const state = ctx.sheriff_comp.info.findCriminal(criminal_id);
    var identity_id: i32 = criminal.InitIdentityId;
    if (state) |st| {
        if (st.identity_id != 0) identity_id = st.identity_id;
    }
    return .{
        .CriminalId = criminal_id,
        .state = if (state) |st| st.state else 0,
        .IdentityId = identity_id,
    };
}

pub fn zoneRequested(requested: []const i32, zone_id: i32) bool {
    if (requested.len == 0) return true;
    for (requested) |id| {
        if (id == zone_id) return true;
    }
    return false;
}

pub fn buildZoneInfos(
    ctx: *const Context,
    requested_zone_ids: []const i32,
) !std.ArrayList(pb.SheriffZoneInfo) {
    var zones: std.ArrayList(pb.SheriffZoneInfo) = .empty;

    for (ctx.assets.tables.sheriff_zone.items) |zone| {
        if (!zoneRequested(requested_zone_ids, zone.Id)) continue;

        var anomaly_infos: std.ArrayList(pb.SheriffAnomalyInfo) = .empty;
        var criminal_infos: std.ArrayList(pb.SheriffCriminalInfo) = .empty;

        for (ctx.assets.tables.sheriff_anomaly.items) |anomaly| {
            if (anomaly.SheriffZoneId != zone.Id) continue;
            try anomaly_infos.append(ctx.alloc.arena, try buildAnomalyInfo(ctx, anomaly.Id));
            for (ctx.assets.tables.sheriff_criminal.items) |criminal| {
                if (criminal.SheriffAnomalyId != anomaly.Id) continue;
                if (buildCriminalInfo(ctx, criminal.Id)) |info| {
                    try criminal_infos.append(ctx.alloc.arena, info);
                }
            }
        }

        const item_count: i64 = if (zone.ItemId != 0)
            @intCast(ctx.inventory_comp.info.normalItemCount(zone.ItemId))
        else
            0;

        try zones.append(ctx.alloc.arena, .{
            .ZoneId = zone.Id,
            .AnomalyInfos = anomaly_infos,
            .CriminalInfos = criminal_infos,
            .ItemCount = item_count,
        });
    }

    return zones;
}

pub fn pushAnomalyInfos(ctx: *const Context, anomaly_ids: []const i32) void {
    if (comptime @hasDecl(pb, "SheriffAnomalyInfoNotify")) {
        var infos: std.ArrayList(pb.SheriffAnomalyInfo) = .empty;
        for (anomaly_ids) |anomaly_id| {
            const info = buildAnomalyInfo(ctx, anomaly_id) catch |err| {
                log.err("failed to build sheriff anomaly info {d}: {t}", .{ anomaly_id, err });
                continue;
            };
            infos.append(ctx.alloc.arena, info) catch |err| {
                log.err("failed to append sheriff anomaly info {d}: {t}", .{ anomaly_id, err });
                continue;
            };
        }
        if (infos.items.len == 0) return;
        ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.SheriffAnomalyInfoNotify{
            .AnomalyInfos = infos,
        }) catch |err| {
            log.err("failed to push sheriff anomaly infos: {t}", .{err});
        };
    } else {
        log.debug("SheriffAnomalyInfoNotify not defined in pb; skip push", .{});
    }
}

pub fn pushCriminalInfos(ctx: *const Context, criminal_ids: []const i32) void {
    if (comptime @hasDecl(pb, "SheriffCriminalInfoNotify")) {
        var infos: std.ArrayList(pb.SheriffCriminalInfo) = .empty;
        for (criminal_ids) |criminal_id| {
            if (buildCriminalInfo(ctx, criminal_id)) |info| {
                infos.append(ctx.alloc.arena, info) catch |err| {
                    log.err("failed to append sheriff criminal info {d}: {t}", .{ criminal_id, err });
                    continue;
                };
            }
        }
        if (infos.items.len == 0) return;
        ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.SheriffCriminalInfoNotify{
            .CriminalInfos = infos,
        }) catch |err| {
            log.err("failed to push sheriff criminal infos: {t}", .{err});
        };
    } else {
        log.debug("SheriffCriminalInfoNotify not defined in pb; skip push", .{});
    }
}

pub fn pushZoneItemCount(ctx: *const Context, zone_id: i32) void {
    const zone = ctx.assets.tables.sheriff_zone.getDataById(zone_id) orelse return;
    const item_count: i64 = if (zone.ItemId != 0)
        @intCast(ctx.inventory_comp.info.normalItemCount(zone.ItemId))
    else
        0;
    if (comptime @hasDecl(pb, "SheriffZoneItemCountNotify")) {
        ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.SheriffZoneItemCountNotify{
            .ZoneId = zone.Id,
            .ItemCount = item_count,
        }) catch |err| {
            log.err("failed to push sheriff zone {d} item count: {t}", .{ zone.Id, err });
        };
    } else {
        log.debug("SheriffZoneItemCountNotify not defined in pb; skip push", .{});
    }
}

pub fn activateAnomaly(ctx: *const Context, anomaly_id: i32) !pb.ErrorCode {
    const anomaly = ctx.assets.tables.sheriff_anomaly.getDataById(anomaly_id) orelse
        return .SheriffNoConfig;
    if (!groupSatisfied(ctx, anomaly.UnlockConditionGroupId, 0)) return .SheriffFuncNotOpen;

    const state = try ensureAnomalyState(ctx, anomaly_id);
    if (state.is_activated) return .Success;
    state.is_activated = true;
    try ctx.sheriff_comp.save(ctx.fs, ctx.alloc.arena);
    const changed = [_]i32{anomaly_id};
    pushAnomalyInfos(ctx, &changed);
    return .Success;
}

pub fn unlockClue(ctx: *const Context, anomaly_id: i32, clue_id: i32) !pb.ErrorCode {
    if (ctx.assets.tables.sheriff_anomaly.getDataById(anomaly_id) == null) return .SheriffNoConfig;
    const clue = ctx.assets.tables.sheriff_clue.getDataById(clue_id) orelse return .RequestParamError;
    if (clue.SheriffAnomalyId != anomaly_id) return .RequestParamError;

    const state = try ensureAnomalyState(ctx, anomaly_id);
    if (!try SheriffInfo.addUniqueInt(ctx.alloc.gpa, &state.clue_ids, clue_id)) return .Success;
    try ctx.sheriff_comp.save(ctx.fs, ctx.alloc.arena);
    const changed = [_]i32{anomaly_id};
    pushAnomalyInfos(ctx, &changed);
    return .Success;
}

pub fn addProgress(ctx: *const Context, anomaly_id: i32, progress_id: i32) !pb.ErrorCode {
    if (ctx.assets.tables.sheriff_anomaly.getDataById(anomaly_id) == null) return .SheriffNoConfig;
    const progress = ctx.assets.tables.sheriff_progress.getDataById(progress_id) orelse
        return .RequestParamError;
    if (progress.SheriffAnomalyId != anomaly_id) return .RequestParamError;

    const state = try ensureAnomalyState(ctx, anomaly_id);
    if (!try SheriffInfo.addUniqueInt(ctx.alloc.gpa, &state.progress_ids, progress_id)) return .Success;
    try ctx.sheriff_comp.save(ctx.fs, ctx.alloc.arena);
    const changed = [_]i32{anomaly_id};
    pushAnomalyInfos(ctx, &changed);
    return .Success;
}

pub fn anomalyIdForQuestion(ctx: *const Context, question_id: i32) ?i32 {
    if (question_id <= 0) return null;
    for (ctx.assets.tables.sheriff_anomaly.items) |anomaly| {
        if (anomaly.QuestionId == question_id) return anomaly.Id;
    }
    return null;
}

/// A result branch may only be claimed when every clue it lists exists for this
/// anomaly and the branch carries as many clues as the question demands.
/// Clue ownership is not tracked per-clue in 3.8 (the client receives the
/// anomaly's whole clue set on activation), so the check validates the
/// combination itself rather than per-clue ownership.
fn clueCombinationOwned(ctx: *const Context, anomaly_id: i32, combination: []const i32) bool {
    if (combination.len == 0) return true;
    for (combination) |clue_id| {
        if (!clueBelongsTo(ctx.assets, anomaly_id, clue_id)) return false;
    }
    return true;
}

/// Look up the question that owns a result branch and enforce the data's
/// NeedClueCount on the branch. Returns false when the branch is inconsistent.
fn questionNeedClueCount(ctx: *const Context, question_id: i32) i32 {
    const question = ctx.assets.tables.sheriff_question_csv.getDataById(question_id) orelse
        return 0;
    return question.NeedClueCount;
}

/// Applies the data's soft-pity rule: after SoftPityCount failed inferences on
/// the same question the server hands out SoftPityClueIds. Returns true when a
/// clue was newly granted so the caller can push an anomaly update.
pub fn applySoftPity(ctx: *const Context, anomaly_id: i32, question_id: i32) !bool {
    const question = ctx.assets.tables.sheriff_question_csv.getDataById(question_id) orelse
        return false;
    if (question.SoftPityCount <= 0 or question.SoftPityClueIds.len == 0) return false;
    const state = try ensureAnomalyState(ctx, anomaly_id);
    state.fail_count += 1;
    if (state.fail_count < question.SoftPityCount) {
        try ctx.sheriff_comp.save(ctx.fs, ctx.alloc.arena);
        return false;
    }
    var granted = false;
    for (question.SoftPityClueIds) |clue_id| {
        if (try SheriffInfo.addUniqueInt(ctx.alloc.gpa, &state.clue_ids, clue_id)) granted = true;
    }
    state.fail_count = 0;
    try ctx.sheriff_comp.save(ctx.fs, ctx.alloc.arena);
    return granted;
}

pub fn completeInference(
    ctx: *const Context,
    anomaly_id: i32,
    ending_id: i32,
    case_progress_id: i32,
    now: i64,
) !pb.ErrorCode {
    const anomaly = ctx.assets.tables.sheriff_anomaly.getDataById(anomaly_id) orelse
        return .SheriffNoConfig;
    if (!groupSatisfied(ctx, anomaly.UnlockConditionGroupId, 0)) return .SheriffFuncNotOpen;

    if (ending_id <= 0) return .RequestParamError;
    const ending = ctx.assets.tables.sheriff_ending.getDataById(ending_id) orelse
        return .SheriffNoConfig;
    if (ending.SheriffAnomalyId != anomaly_id) return .RequestParamError;

    if (case_progress_id > 0) {
        const progress = ctx.assets.tables.sheriff_progress.getDataById(case_progress_id) orelse
            return .RequestParamError;
        if (progress.SheriffAnomalyId != anomaly_id) return .RequestParamError;
    }

    if (anomaly.QuestionId <= 0) return .RequestParamError;
    const question_main = ctx.assets.tables.sheriff_question_main_csv.getDataById(anomaly.QuestionId) orelse
        return .SheriffNoConfig;
    var result_matched = false;
    for (question_main.QuestionConfigs) |question_config| {
        if (ctx.assets.tables.sheriff_question_csv.getDataById(question_config.QuestionId) == null) {
            return .SheriffNoConfig;
        }
        for (question_config.ResultConfigs) |result_config| {
            if (result_config.EndingId == ending_id and
                result_config.CaseProgressId == case_progress_id)
            {
                if (!clueCombinationOwned(ctx, anomaly_id, result_config.ClueCombination)) {
                    return .SheriffClueNotUnlock;
                }
                const need = questionNeedClueCount(ctx, question_config.QuestionId);
                if (need > 0 and result_config.ClueCombination.len > need) {
                    return .SheriffClueNotUnlock;
                }
                result_matched = true;
                break;
            }
        }
        if (result_matched) break;
    }
    if (!result_matched) return .RequestParamError;

    if (ctx.sheriff_comp.info.findAnomaly(anomaly_id)) |existing| {
        if (existing.ending_id != 0) return .SheriffEndingAlreadyFinish;
    }

    const state = try ensureAnomalyState(ctx, anomaly_id);
    if (case_progress_id > 0) {
        _ = try SheriffInfo.addUniqueInt(ctx.alloc.gpa, &state.progress_ids, case_progress_id);
    }
    state.ending_id = ending_id;
    state.complete_time = now * 1000;
    state.is_activated = true;

    var criminal_ids: std.ArrayList(i32) = .empty;
    for (ctx.assets.tables.sheriff_criminal.items) |criminal| {
        if (criminal.SheriffAnomalyId != anomaly_id) continue;
        if (try ensureCriminalState(ctx, criminal.Id)) |criminal_state| {
            criminal_state.state = 2;
            if (criminal_state.identity_id == 0) criminal_state.identity_id = criminal.InitIdentityId;
            try criminal_ids.append(ctx.alloc.arena, criminal.Id);
        }
    }

    if (anomaly.DropId != 0) {
        var resolved: std.ArrayList(Reward.Item) = .empty;
        try Reward.resolveRewardAtWorldLevel(ctx.assets, anomaly.DropId, ctx.basic_comp.info.attributes.cur_world_level, &resolved, ctx.alloc.arena);
        var items: std.ArrayList(Reward.Item) = .empty;
        for (resolved.items) |it| {
            if (it.id > 0 and it.count > 0) try items.append(ctx.alloc.arena, it);
        }
        if (items.items.len == 0) {
            try ctx.sheriff_comp.save(ctx.fs, ctx.alloc.arena);
        } else {
            const file_util = @import("../../fs/file_util.zig");
            const save: FileSystem.Save = .{
                .path = try std.fmt.allocPrint(ctx.alloc.arena, "player/{d}/{s}", .{ ctx.sheriff_comp.player_id, SheriffInfo.data_path }),
                .content = try file_util.serializeZon(ctx.alloc.arena, ctx.sheriff_comp.info),
            };
            Reward.grantItems(ctx.fs, ctx.conn, ctx.io, ctx.alloc, ctx.assets, ctx.inventory_comp, ctx.basic_comp, anomaly.DropId, items.items, save) catch |err| {
                log.err("failed to commit sheriff anomaly {d} drop {d}: {t}", .{
                    anomaly_id,
                    anomaly.DropId,
                    err,
                });
                return .InternalError;
            };
        }
    } else {
        try ctx.sheriff_comp.save(ctx.fs, ctx.alloc.arena);
    }

    const changed_anomalies = [_]i32{anomaly_id};
    pushAnomalyInfos(ctx, &changed_anomalies);
    if (criminal_ids.items.len != 0) pushCriminalInfos(ctx, criminal_ids.items);
    pushZoneItemCount(ctx, anomaly.SheriffZoneId);
    return .Success;
}
