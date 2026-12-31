const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const mem = @import("../../mem.zig");
const Transaction = @import("../handlers.zig").Transaction;
const Assets = @import("../../data/Assets.zig");
const FileSystem = common.FileSystem;
const EventQueue = @import("../../logic/EventQueue.zig");
const PlayerBasicComponent = @import("../../logic/component/player/PlayerBasicComponent.zig");
const PlayerInventoryComponent = @import("../../logic/component/player/PlayerInventoryComponent.zig");
const PlayerRoleComponent = @import("../../logic/component/player/PlayerRoleComponent.zig");
const PlayerWeaponComponent = @import("../../logic/component/player/PlayerWeaponComponent.zig");
const PlayerEchoComponent = @import("../../logic/component/player/PlayerEchoComponent.zig");
const PlayerQuestComponent = @import("../../logic/component/player/PlayerQuestComponent.zig");
const PlayerSideQuestComponent = @import("../../logic/component/player/PlayerSideQuestComponent.zig");
const PlayerActivityExtraComponent = @import("../../logic/component/player/PlayerActivityExtraComponent.zig");
const PlayerResetComponent = @import("../../logic/component/player/PlayerResetComponent.zig");
const PlayerLivenessComponent = @import("../../logic/component/player/PlayerLivenessComponent.zig");
const PlayerDungeonComponent = @import("../../logic/component/player/PlayerDungeonComponent.zig");
const ActivityExtraInfo = @import("../../fs/ActivityExtraInfo.zig");
const DailyResetScheduler = @import("../../logic/schedulers/DailyResetScheduler.zig");
const batch4_activity = @import("../../logic/helpers/batch4_activity.zig");
const condition_eval = @import("../../logic/helpers/condition_eval.zig");
const item_txn = @import("../../logic/helpers/item_txn.zig");
const quest_runner = @import("../../logic/quest_runner.zig");

const log = std.log.scoped(.turntable40);

fn nowSeconds(io: std.Io) i64 {
    return (std.Io.Clock.real).now(io).toSeconds();
}

fn waveplateSpent(reset_comp: *const PlayerResetComponent, now: i64) i32 {
    if (reset_comp.info.waveplate_spent_day != DailyResetScheduler.dayIndex(now)) return 0;
    return @max(reset_comp.info.waveplate_spent_today, 0);
}

fn livenessScore(liveness_comp: *const PlayerLivenessComponent, now: i64) i32 {
    if (liveness_comp.info.last_reset_day != DailyResetScheduler.dayIndex(now)) return 0;
    return @max(liveness_comp.info.liveness_count, 0);
}

fn containsI32(ids: []const i32, id: i32) bool {
    for (ids) |existing| {
        if (existing == id) return true;
    }
    return false;
}

fn awardLessThan(_: void, a: Assets.DataTables.TurntableAwards, b: Assets.DataTables.TurntableAwards) bool {
    if (a.GroupId != b.GroupId) return a.GroupId < b.GroupId;
    return a.Id < b.Id;
}

fn nextGroupAfter(awards: []const Assets.DataTables.TurntableAwards, group: i32) ?i32 {
    var next: ?i32 = null;
    for (awards) |row| {
        if (row.GroupId <= group) continue;
        if (next == null or row.GroupId < next.?) next = row.GroupId;
    }
    return next;
}

fn groupUnclaimedCount(
    awards: []const Assets.DataTables.TurntableAwards,
    group: i32,
    claimed_ids: []const i32,
) usize {
    var count: usize = 0;
    for (awards) |row| {
        if (row.GroupId != group) continue;
        if (containsI32(claimed_ids, row.Id)) continue;
        count += 1;
    }
    return count;
}

fn taskForSort(
    assets: *const Assets,
    activity_id: i32,
    task_sort: i32,
) ?Assets.DataTables.TurntableTask {
    for (assets.tables.turntable_task.items) |row| {
        if (row.ActivityId != activity_id) continue;
        if (row.TaskSort != task_sort) continue;
        return row;
    }
    return null;
}

fn appendClaimed(arena: std.mem.Allocator, ids: []const i32, id: i32) ![]const i32 {
    if (containsI32(ids, id)) return ids;
    const out = try arena.alloc(i32, ids.len + 1);
    if (ids.len != 0) @memcpy(out[0..ids.len], ids);
    out[ids.len] = id;
    return out;
}

fn highestActivityIdForType(assets: *const Assets, activity_type: i32) i32 {
    var best: i32 = 0;
    for (assets.tables.activity.items) |row| {
        if (row.Type != activity_type or row.HideActivity) continue;
        if (row.Id > best) best = row.Id;
    }
    return best;
}

pub fn onRunTurntableActivityRequest(
    txn: *Transaction(pb.RunTurntableActivityRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    _: *EventQueue,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    _: *PlayerRoleComponent,
    _: *PlayerWeaponComponent,
    echo_comp: *PlayerEchoComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
    activity_extra: *PlayerActivityExtraComponent,
    reset_comp: *const PlayerResetComponent,
    liveness_comp: *const PlayerLivenessComponent,
    dungeon_comp: *const PlayerDungeonComponent,
) !void {
    const activity_id = txn.message.ActivityId;
    const info_cfg = assets.tables.turntable_info.getDataById(activity_id) orelse {
        txn.respond(.{ .ErrorCode = .ErrTurntableConfigNotFound });
        return;
    };
    const activity_cfg = assets.tables.activity.getDataById(activity_id) orelse {
        txn.respond(.{ .ErrorCode = .ErrTurntableActivityNotOpen });
        return;
    };
    if (activity_cfg.Id != highestActivityIdForType(assets, activity_cfg.Type)) {
        txn.respond(.{ .ErrorCode = .ErrTurntableActivityNotOpen });
        return;
    }

    const now = nowSeconds(io);
    if (activity_cfg.PreConditionGroupId > 0) {
        const open_ctx: condition_eval.Ctx = .{
            .assets = assets,
            .basic_comp = basic_comp,
            .inventory_comp = inventory_comp,
            .quest_comp = quest_comp,
            .side_quest_comp = side_quest_comp,
            .echo_comp = echo_comp,
            .dungeon_comp = dungeon_comp,
            .now_ms = now * 1000,
        };
        if (!condition_eval.evaluateGroup(open_ctx, activity_cfg.PreConditionGroupId)) {
            txn.respond(.{ .ErrorCode = .ErrTurntableActivityNotOpen });
            return;
        }
    }
    if (info_cfg.TurntableType == 1) {
        // Type1 wheel is gated by the CoinQuest chain. Match the 3.8 client's
        // GetCurrentQuestIndex: the active quest is the one in progress, or the
        // previous one when the next has not started yet, or the last one.
        var quest_rows: std.ArrayList(Assets.DataTables.TurntableActivity) = .empty;
        for (assets.tables.turntable_activity.items) |row| {
            if (row.ActivityId != activity_id or row.CoinQuestId <= 0) continue;
            try quest_rows.append(alloc.arena, row);
        }
        if (quest_rows.items.len != 0) {
            var active_index: usize = quest_rows.items.len - 1;
            for (quest_rows.items, 0..) |row, i| {
                const qstate = condition_eval.questState(quest_comp, row.CoinQuestId);
                if (qstate == 0 or qstate == 1) {
                    active_index = if (i > 0) i - 1 else 0;
                    break;
                }
                if (qstate == 2) {
                    active_index = i;
                    break;
                }
            }
            if (condition_eval.questState(quest_comp, quest_rows.items[active_index].CoinQuestId) != 3) {
                txn.respond(.{ .ErrorCode = .ErrTurntableActivityQuestNotFinish });
                return;
            }
        }
    }
    const today = DailyResetScheduler.dayIndex(now);
    const spent = waveplateSpent(reset_comp, now);
    const liveness = livenessScore(liveness_comp, now);

    var state = ActivityExtraInfo.turntableState(activity_extra.info, activity_id);
    if (state.activity_id == 0) state.activity_id = activity_id;
    if (state.daily_claimed_day != today) {
        state.daily_claimed_day = today;
        state.daily_claimed_mask = 0;
    }
    if (state.is_all_finish) {
        txn.respond(.{ .ErrorCode = .ErrTurntableActivityIsFinish });
        return;
    }

    // 4.0 has no separate daily-task claim request. Pay every ready daily task
    // once per day here (before the spin cost check, because the login task's
    // stamps are what usually fund the first spin). Items and the activity
    // state are committed in one writeRewards batch.
    if (info_cfg.TurntableType == 2) {
        const ready = batch4_activity.turntableDailyReady(spent, liveness, state.daily_claimed_mask);
        const ready_sorts: [3]struct { sort: i32, ready: bool } = .{
            .{ .sort = 1000, .ready = ready.login },
            .{ .sort = 2000, .ready = ready.waveplate },
            .{ .sort = 3000, .ready = ready.liveness },
        };
        var daily_grants: std.ArrayList(item_txn.Item) = .empty;
        var paid_tasks: std.ArrayList(pb.ActivityTask) = .empty;
        var seed_bytes: [8]u8 = undefined;
        std.Io.random(io, &seed_bytes);
        var prng = std.Random.DefaultPrng.init(std.mem.readInt(u64, &seed_bytes, .little));
        const rng = prng.random();
        for (ready_sorts) |entry| {
            if (!entry.ready) continue;
            const row = taskForSort(assets, activity_id, entry.sort) orelse continue;
            const bit = batch4_activity.dailyTaskBitForSort(entry.sort);
            if (bit == 0 or (state.daily_claimed_mask & bit) != 0) continue;
            const count_raw = batch4_activity.resolveTurntableStampCount(@intCast(@max(row.TaskReward, 0)), rng);
            const count: i32 = @intCast(@max(count_raw, 1));
            try daily_grants.append(alloc.arena, .{ .id = info_cfg.CostItemId, .count = count });
            const values = batch4_activity.turntableTaskValues(row.TaskDescription, row.TaskSort, spent, liveness);
            try paid_tasks.append(alloc.arena, .{
                .Id = row.TaskId,
                .Current = values.current,
                .Target = values.target,
                .Status = .ActivityTaskTaken,
                .PreItemMap = .empty,
            });
            state.daily_claimed_mask |= bit;
        }
        if (daily_grants.items.len != 0) {
            const next_info = try ActivityExtraInfo.withTurntableState(alloc.arena, activity_extra.info, state);
            const prepared = activity_extra.prepareInfo(alloc.gpa, alloc.arena, next_info) catch |err| {
                log.err("prepare turntable daily state failed: {t}", .{err});
                txn.respond(.{ .ErrorCode = .InternalError });
                return;
            };
            const extra_saves = [_]FileSystem.Save{.{ .path = prepared.path, .content = prepared.serialized }};
            _ = item_txn.transact(
                alloc,
                fs,
                txn.conn,
                io,
                assets,
                inventory_comp,
                basic_comp,
                &[_]item_txn.Item{},
                daily_grants.items,
                &extra_saves,
            ) catch |err| {
                PlayerActivityExtraComponent.discardPrepared(prepared, alloc.gpa);
                log.err("turntable daily task payout failed: {t}", .{err});
                txn.respond(.{ .ErrorCode = .InternalError });
                return;
            };
            activity_extra.adoptPrepared(alloc.gpa, prepared);
            state = ActivityExtraInfo.turntableState(activity_extra.info, activity_id);
            for (paid_tasks.items) |task| {
                txn.conn.push(alloc.gpa, io, pb.TurntableTaskUpdateNotify{ .TurntableTask = task }) catch |err| {
                    log.warn("push turntable task update failed: {t}", .{err});
                };
            }
        }
    }

    var awards: std.ArrayList(Assets.DataTables.TurntableAwards) = .empty;
    for (assets.tables.turntable_awards.items) |row| {
        if (row.ActivityId != activity_id) continue;
        if (row.RewardItem.map.count() == 0) continue;
        try awards.append(alloc.arena, row);
    }
    if (awards.items.len == 0) {
        txn.respond(.{ .ErrorCode = .ErrTurntableActivityRoundConfigNotFound });
        return;
    }
    std.mem.sort(Assets.DataTables.TurntableAwards, awards.items, {}, awardLessThan);

    var current_group = if (state.group_id > 0) state.group_id else 0;
    var group_found = false;
    while (true) {
        const remaining = groupUnclaimedCount(awards.items, current_group, state.claimed_ids);
        if (remaining > 0) {
            group_found = true;
            break;
        }
        if (nextGroupAfter(awards.items, current_group)) |next| {
            current_group = next;
            continue;
        }
        break;
    }
    if (!group_found) {
        state.group_id = current_group + 1;
        state.is_all_finish = true;
        const next_info = ActivityExtraInfo.withTurntableState(alloc.arena, activity_extra.info, state) catch |err| {
            log.err("prepare turntable finish state failed: {t}", .{err});
            txn.respond(.{ .ErrorCode = .InternalError });
            return;
        };
        activity_extra.applyInfo(fs, alloc.gpa, alloc.arena, next_info) catch |err| {
            log.err("save turntable finish state failed: {t}", .{err});
        };
        txn.respond(.{ .ErrorCode = .ErrTurntableActivityIsFinish });
        return;
    }
    state.group_id = current_group;

    const cost_item = info_cfg.CostItemId;
    const cost_count = info_cfg.CostItemCount;
    if (inventory_comp.info.normalItemCount(cost_item) < cost_count) {
        txn.respond(.{ .ErrorCode = .ErrItemNotEnough });
        return;
    }

    // Draw uniformly from the unclaimed rewards of the current round. Drawing
    // the special reward closes the round; the client marks the whole round
    // claimed on IsFinishCurRound/special id and the next ActivityData carries
    // the advanced GroupId.
    var candidates: std.ArrayList(Assets.DataTables.TurntableAwards) = .empty;
    for (awards.items) |row| {
        if (row.GroupId != current_group) continue;
        if (containsI32(state.claimed_ids, row.Id)) continue;
        try candidates.append(alloc.arena, row);
    }
    if (candidates.items.len == 0) {
        txn.respond(.{ .ErrorCode = .ErrTurntableActivityRoundConfigNotFound });
        return;
    }
    var seed_bytes: [8]u8 = undefined;
    std.Io.random(io, &seed_bytes);
    var prng = std.Random.DefaultPrng.init(std.mem.readInt(u64, &seed_bytes, .little));
    const rng = prng.random();
    const chosen = candidates.items[rng.uintLessThan(usize, candidates.items.len)];

    var grants: std.ArrayList(item_txn.Item) = .empty;
    var item_map: std.ArrayList(pb.MapEntry(i32, i32)) = .empty;
    var it = chosen.RewardItem.map.iterator();
    while (it.next()) |entry| {
        const item_id = entry.key_ptr.*;
        const count = entry.value_ptr.*;
        if (item_id <= 0 or count <= 0) continue;
        try grants.append(alloc.arena, .{ .id = item_id, .count = count });
        try item_map.append(alloc.arena, .{ .key = item_id, .value = count });
    }

    var finish_cur_round = false;
    state.claimed_ids = try appendClaimed(alloc.arena, state.claimed_ids, chosen.Id);
    if (chosen.IsSpecial) {
        finish_cur_round = true;
        if (nextGroupAfter(awards.items, current_group)) |next| {
            state.group_id = next;
            state.is_all_finish = false;
        } else {
            state.group_id = current_group + 1;
            state.is_all_finish = true;
        }
    }
    const next_info = try ActivityExtraInfo.withTurntableState(alloc.arena, activity_extra.info, state);
    const prepared = activity_extra.prepareInfo(alloc.gpa, alloc.arena, next_info) catch |err| {
        log.err("prepare turntable state failed: {t}", .{err});
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };
    var consumes_buf: [1]item_txn.Item = undefined;
    var consumes: []const item_txn.Item = &.{};
    if (cost_item > 0 and cost_count > 0) {
        consumes_buf[0] = .{ .id = cost_item, .count = cost_count };
        consumes = consumes_buf[0..1];
    }
    const extra_saves = [_]FileSystem.Save{.{ .path = prepared.path, .content = prepared.serialized }};
    _ = item_txn.transact(
        alloc,
        fs,
        txn.conn,
        io,
        assets,
        inventory_comp,
        basic_comp,
        consumes,
        grants.items,
        &extra_saves,
    ) catch |err| {
        PlayerActivityExtraComponent.discardPrepared(prepared, alloc.gpa);
        log.warn("turntable award {d} transaction failed: {t}", .{ chosen.Id, err });
        txn.respond(.{ .ErrorCode = if (err == error.ConsumeNotEnough) .ErrItemNotEnough else .InternalError });
        return;
    };
    activity_extra.adoptPrepared(alloc.gpa, prepared);

    txn.respond(.{
        .ErrorCode = .Success,
        .RewardId = chosen.Id,
        .ItemMap = item_map,
        .IsFinishCurRound = finish_cur_round,
    });
}

pub fn onTurntableCompleteRequest(
    txn: *Transaction(pb.TurntableCompleteRequest),
    alloc: mem.Alloc,
    fs: *FileSystem,
    assets: *const Assets,
    quest_comp: *PlayerQuestComponent,
) !void {
    const entity_id = txn.message.EntityId;
    if (entity_id <= 0) {
        txn.respond(.{ .EntityId = entity_id, .ErrCode = .ErrCantFindTurntableComponentEntity });
        return;
    }
    var entity_exists = false;
    var has_enabled_component = false;
    var has_component = false;
    for (assets.tables.level_entity_config.items) |row| {
        if (row.EntityId != entity_id) continue;
        entity_exists = true;
        if (row.ComponentsData.TurntableControlComponent) |component| {
            has_component = true;
            if (!(component.Disabled orelse false)) has_enabled_component = true;
        }
    }
    if (!entity_exists) {
        txn.respond(.{ .EntityId = entity_id, .ErrCode = .ErrCantFindTurntableComponentEntity });
        return;
    }
    if (!has_component or !has_enabled_component) {
        txn.respond(.{ .EntityId = entity_id, .ErrCode = .ErrHaveNoTurntableControlComponent });
        return;
    }
    const finished_state = "关卡.Common.状态.完成";
    if (quest_comp.info.getEntityState(entity_id)) |state| {
        if (std.mem.eql(u8, state, finished_state)) {
            txn.respond(.{ .EntityId = entity_id, .ErrCode = .Success });
            return;
        }
    }
    quest_comp.info.setEntityState(alloc.gpa, entity_id, finished_state) catch |err| {
        log.err("turntable complete persist state failed entity={d}: {t}", .{ entity_id, err });
        txn.respond(.{ .EntityId = entity_id, .ErrCode = .InternalError });
        return;
    };
    quest_runner.saveQuestInfo(fs, alloc, quest_comp) catch |err| {
        log.err("turntable complete save quest info failed entity={d}: {t}", .{ entity_id, err });
        txn.respond(.{ .EntityId = entity_id, .ErrCode = .InternalError });
        return;
    };
    txn.respond(.{
        .EntityId = entity_id,
        .ErrCode = .Success,
    });
}
