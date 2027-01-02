const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const mem = @import("../../mem.zig");
const Transaction = @import("../handlers.zig").Transaction;
const Connection = @import("../Connection.zig");
const Assets = @import("../../data/Assets.zig");
const FileSystem = common.FileSystem;
const EventQueue = @import("../../logic/EventQueue.zig");
const Scene = @import("../../logic/Scene.zig");
const PlayerSceneComponent = @import("../../logic/component/player/PlayerSceneComponent.zig");
const PlayerDungeonComponent = @import("../../logic/component/player/PlayerDungeonComponent.zig");
const PlayerBasicComponent = @import("../../logic/component/player/PlayerBasicComponent.zig");
const PlayerInventoryComponent = @import("../../logic/component/player/PlayerInventoryComponent.zig");
const PlayerResetComponent = @import("../../logic/component/player/PlayerResetComponent.zig");
const DungeonInfo = @import("../../fs/DungeonInfo.zig");
const ResetInfo = @import("../../fs/ResetInfo.zig");
const item_txn = @import("../../logic/helpers/item_txn.zig");
const quest_vars = @import("../../logic/helpers/quest_vars.zig");
const dungeon_reward = @import("../../logic/helpers/dungeon_reward.zig");
const world_reward = @import("../../logic/helpers/world_reward.zig");

const InstanceDungeon = @import("../../data/tables/InstanceDungeon.zig");
const DailyResetScheduler = @import("../../logic/schedulers/DailyResetScheduler.zig");
const file_util = @import("../../fs/file_util.zig");
const comp_util = @import("../../logic/component/comp_util.zig");
const activity_heavy_h2 = @import("../../logic/helpers/activity_heavy_h2.zig");
const simple_activity2 = @import("../../logic/helpers/simple_activity2.zig");
const activity_progress = @import("../../logic/helpers/activity_progress.zig");
const tower_flow_helper = @import("../../logic/helpers/tower_flow.zig");
const condition_eval = @import("../../logic/helpers/condition_eval.zig");
const PlayerQuestComponent = @import("../../logic/component/player/PlayerQuestComponent.zig");
const PlayerSideQuestComponent = @import("../../logic/component/player/PlayerSideQuestComponent.zig");

const log = std.log.scoped(.dungeon40);

fn nowSeconds(io: std.Io) i64 {
    return (std.Io.Clock.real).now(io).toSeconds();
}

fn containsI32(items: []const i32, value: i32) bool {
    for (items) |item| {
        if (item == value) return true;
    }
    return false;
}

fn saveLastSceneForPlayer(fs: *FileSystem, scene_comp: *PlayerSceneComponent, alloc: mem.Alloc) !void {
    const path = try std.fmt.allocPrint(alloc.arena, "player/{d}/last_scene", .{scene_comp.player_id});
    try comp_util.saveStruct(fs, scene_comp.last_scene_info, path, alloc.arena);
}

fn defaultOrigin(assets: *const Assets) i32 {
    if (assets.tables.instance_dungeon.getDataById(8) != null) return 8;
    for (assets.tables.instance_dungeon.items) |row| {
        if (row.InstType == 1) return row.Id;
    }
    return 8;
}

fn isWeeklyInstance(assets: *const Assets, inst: InstanceDungeon) bool {
    if (inst.InstSubType == 0) return false;
    return assets.tables.common_params.WeekInstanceType == inst.InstSubType;
}

fn cycleForResetTime(reset_time_id: i32, now: i64) i64 {
    return switch (reset_time_id) {
        2 => DailyResetScheduler.weekIndex(now),
        3 => DailyResetScheduler.dayIndex(now),
        else => DailyResetScheduler.dayIndex(now),
    };
}

fn resetTimeForInstance(assets: *const Assets, inst: InstanceDungeon, now: i64) i64 {
    if (inst.RewardId > 0) {
        if (assets.tables.exchange_reward.getDataById(inst.RewardId)) |er| {
            if (er.SharedId > 0) {
                if (assets.tables.exchange_shared.getDataById(er.SharedId)) |shared_row| {
                    return switch (shared_row.ResetTimeId) {
                        2 => DailyResetScheduler.nextWeeklyAt(now),
                        3 => DailyResetScheduler.nextDailyAt(now),
                        else => 0,
                    };
                }
            }
        }
    }
    if (isWeeklyInstance(assets, inst)) return DailyResetScheduler.nextWeeklyAt(now);
    return 0;
}

fn enterResetCycle(row: Assets.DataTables.InstanceEnterControl, now: i64) i64 {
    if (row.EnterCountConsumeType == 2) return DailyResetScheduler.dayIndex(now);
    return 0;
}

fn enterEffectiveCount(info: *const DungeonInfo, assets: *const Assets, control_id: i32, now: i64) i32 {
    const count = DungeonInfo.getCount(info.enter_counts, control_id);
    const row = assets.tables.instance_enter_control.getDataById(control_id) orelse return count;
    const current = enterResetCycle(row, now);
    if (current == 0) return count;
    const cycle = DungeonInfo.getCycle(info.enter_cycles, control_id);
    if (cycle != 0 and cycle != current) return 0;
    return count;
}

fn enterControlBlocked(assets: *const Assets, info: *const DungeonInfo, inst: InstanceDungeon, now: i64) bool {
    if (inst.EnterControlId <= 0) return false;
    const row = assets.tables.instance_enter_control.getDataById(inst.EnterControlId) orelse return false;
    if (row.EnterCount <= 0) return false;
    if (row.EnterCountConsumeType != 0 and row.EnterCountConsumeType != 3) return false;
    return enterEffectiveCount(info, assets, row.Id, now) >= row.EnterCount;
}

fn bumpEnterOnEnter(
    info: *DungeonInfo,
    gpa: std.mem.Allocator,
    assets: *const Assets,
    inst: InstanceDungeon,
    now: i64,
) !bool {
    if (inst.EnterControlId <= 0) return false;
    const row = assets.tables.instance_enter_control.getDataById(inst.EnterControlId) orelse return false;
    if (row.EnterCount <= 0) return false;
    if (row.EnterCountConsumeType != 0 and row.EnterCountConsumeType != 3) return false;
    const base = enterEffectiveCount(info, assets, row.Id, now);
    const next = if (base == std.math.maxInt(i32)) base else base + 1;
    try DungeonInfo.setCount(&info.enter_counts, gpa, row.Id, next);
    const cycle = enterResetCycle(row, now);
    if (cycle != 0) try DungeonInfo.setCycle(&info.enter_cycles, gpa, row.Id, cycle);
    return true;
}

fn restoreDungeon(info: *DungeonInfo, old: [:0]const u8, gpa: std.mem.Allocator) void {
    const parsed = file_util.parseZon(DungeonInfo, gpa, old, null) catch |err| {
        log.err("failed to restore dungeon info: {t}", .{err});
        return;
    };
    info.deinit(gpa);
    info.* = parsed;
}

fn buildEnterInfos(
    info: *const DungeonInfo,
    assets: *const Assets,
    now: i64,
    arena: std.mem.Allocator,
) !std.ArrayList(pb.InstEnterInfoPb) {
    var list: std.ArrayList(pb.InstEnterInfoPb) = .empty;
    try list.ensureTotalCapacity(arena, assets.tables.instance_enter_control.items.len);
    for (assets.tables.instance_enter_control.items) |row| {
        list.appendAssumeCapacity(.{
            .Id = row.Id,
            .ChallengedTimes = enterEffectiveCount(info, assets, row.Id, now),
        });
    }
    return list;
}

fn switchToInstance(
    txn: anytype,
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    scene_comp: *PlayerSceneComponent,
    events: *EventQueue,
    inst: InstanceDungeon,
) !void {
    // 4.0 renamed the 3.8 CreateInstanceDungeonNotify (29042) to
    // InstPlayDataNotify (same id, same #2 int Id); existing descriptor is wire-identical.
    try txn.conn.push(alloc.gpa, io, pb.CreateInstanceDungeonNotify{ .LevelPlayId = inst.Id });
    try txn.conn.push(alloc.gpa, io, pb.LeaveSceneNotify{
        .PlayerId = scene_comp.player_id,
        .SceneId = "",
        .TransitionOption = .{},
    });
    scene_comp.last_scene_info.instance_id = inst.Id;
    try saveLastSceneForPlayer(fs, scene_comp, alloc);
    const location = [3]f32{
        @floatFromInt(inst.BornPosition[0]),
        @floatFromInt(inst.BornPosition[1]),
        @floatFromInt(inst.BornPosition[2]),
    };
    const rotation = [3]f32{
        @floatFromInt(inst.BornRotation[0]),
        @floatFromInt(inst.BornRotation[1]),
        @floatFromInt(inst.BornRotation[2]),
    };
    try events.enqueue(.initial_scene_join, .{ .location = location, .rotation = rotation });
}

// Abyss inst entry gate: AbyssInst.ConditionId (12900501+ = quest step
// story progression) was never checked on the enter path, so a client could
// enter 9300-9320 directly and light the AbyssPass panel without the quest
// step done. Fails open when the row has no ConditionId (rows 16-21 carry 0)
// or the activity is not open. Returns the blocking condition group or 0.
// InstanceDungeon.EnterCondition is the unlock rule the client shows on the
// entrance card (InstanceDungeonEntranceModel.CheckInstanceUnlock). Its shapes
// are [type, value] / [type, value, node]:
//   1 -> player level >= value
//   2 -> world level >= value
//   3 -> quest `value` finished, or in progress with node `node` done
//   4 -> instance `value` cleared   (needs a clear record; not modelled here)
//   5 -> activity-level unlock      (needs activity level ledger)
//   6 -> tower-defense unlock       (needs tower defense state)
// 503 of 2407 rows author one. Types 4/5/6 have no server-side source, so they
// are left open rather than guessed; 1/2/3 are checked exactly, which is what
// stops a level-1 account from walking into any authored level-gated instance.
fn enterConditionBlocked(
    assets: *const Assets,
    info: *const DungeonInfo,
    basic_comp: *const PlayerBasicComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
    inst: Assets.DataTables.InstanceDungeon,
) bool {
    if (inst.EnterCondition.len < 2) return false;
    const kind = inst.EnterCondition[0];
    const value = inst.EnterCondition[1];
    switch (kind) {
        1 => return basic_comp.info.attributes.level < value,
        2 => return basic_comp.info.attributes.cur_world_level < value,
        3 => {
            const state = quest_vars.questState(assets, quest_comp, &side_quest_comp.quest, value);
            if (state >= 3) return false;
            if (state != 2) return true;
            if (inst.EnterCondition.len >= 3 and inst.EnterCondition[2] > 0) {
                // In progress: the authored node has to have been walked.
                return !quest_comp.info.hasNodeHistory(value, inst.EnterCondition[2]);
            }
            return false;
        },
        // Type 4 is "clear instance `value` first". The same column
        // planInstExchangeClaim trusts as the clear proof is the prerequisite
        // instance's first-clear reward count: entering a type-4 instance pays
        // its FirstRewardId exactly once, so a non-zero count means the
        // prerequisite was really played through. Leaving this open let a
        // client enter 8025-8028 (each gated on 8024) straight from the
        // entrance and collect 50,000 cash apiece with no gameplay.
        4 => {
            const prev = assets.tables.instance_dungeon.getDataById(value) orelse return false;
            if (prev.FirstRewardId <= 0) return false;
            return DungeonInfo.getCount(info.reward_counts, prev.FirstRewardId) == 0;
        },
        // Types 5/6 need an activity-level ledger and a tower-defense state
        // respectively; neither exists server-side, so they stay open rather
        // than guessed shut.
        else => return false,
    }
}

fn abyssEntryBlockedGroup(
    assets: *const Assets,
    basic_comp: *const PlayerBasicComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
    target_id: i32,
) i32 {
    const activity_id = activity_heavy_h2.resolveActivityId(assets, 0, .Abyss);
    if (activity_id == 0) return 0;
    for (assets.tables.abyss_inst.items) |row| {
        if (row.ActivityId != activity_id) continue;
        if (row.InstId != target_id) continue;
        if (row.ConditionId <= 0) return 0;
        const cond = condition_eval.Ctx{
            .assets = assets,
            .basic_comp = basic_comp,
            .quest_comp = quest_comp,
            .side_quest_comp = side_quest_comp,
        };
        // Family 129005xx is a quest-step gate on tutorial tree 221800001,
        // which the server's StoryPlan does not carry: it can never be driven
        // here, so it must not lock the layer (see questEntitlementUndrivable).
        if (condition_eval.questEntitlementUndrivable(cond, row.ConditionId)) return 0;
        if (!condition_eval.evaluateGroup(cond, row.ConditionId)) return row.ConditionId;
    }
    return 0;
}

pub fn onEnterInstRequest(
    txn: *Transaction(pb.EnterInstRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    events: *EventQueue,
    scene_comp: *PlayerSceneComponent,
    dungeon_comp: *PlayerDungeonComponent,
    basic_comp: *const PlayerBasicComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
) !void {
    const now = nowSeconds(io);
    var target_id = txn.message.InstanceId;

    var wheel_level: ?Assets.DataTables.NewTowerLevel = null;
    if (txn.message.EnterInstContext) |ctx| {
        if (ctx.NewTowerClimbingCtx) |nt| {
            const nparam = nt.Param orelse {
                txn.respond(.{ .ErrorCode = .ErrorNewTowerNoTeamData });
                return;
            };
            const active_id = activity_heavy_h2.activeNewTowerActivityId(assets);
            const param = activity_heavy_h2.newTowerParamForActivity(assets, active_id) orelse {
                txn.respond(.{ .ErrorCode = .ErrorNewTowerCurCycleNoConf });
                return;
            };
            const level = activity_heavy_h2.newTowerLevelById(assets, nparam.LevelId) orelse {
                txn.respond(.{ .ErrorCode = .ErrorNewTowerLevelNoConf });
                return;
            };
            if (param.CycleId != 0 and level.Param != param.CycleId) {
                txn.respond(.{ .ErrorCode = .ErrorNewTowerLevelIdNotMatch });
                return;
            }
            const info = simple_activity2.loadInfo(fs, alloc.arena, basic_comp.player_id);
            if (!activity_heavy_h2.newTowerLevelUnlocked(assets, info, active_id, level)) {
                txn.respond(.{ .ErrorCode = .ErrorNewTowerLevelNoData });
                return;
            }
            if (!activity_heavy_h2.newTowerTeamIndexAllowed(info, active_id, level, nparam.Index)) {
                txn.respond(.{ .ErrorCode = .ErrorNewTowerTeamIndexErr });
                return;
            }
            const run_round = activity_heavy_h2.newTowerRunRound(assets, level, nparam.Index);
            if (activity_heavy_h2.newTowerWaveCountForRound(assets, level.Id, run_round) == 0) {
                txn.respond(.{ .ErrorCode = .ErrorNewTowerWaveNoInfo });
                return;
            }
            if (param.RoleCount > 0 and nparam.RoleSaveInfos.items.len > @as(usize, @intCast(param.RoleCount))) {
                txn.respond(.{ .ErrorCode = .ErrorNewTowerRoleMax });
                return;
            }
            if (target_id <= 0) target_id = level.InstId;
            wheel_level = level;
        }
    }

    if (target_id <= 0) {
        txn.respond(.{ .ErrorCode = .ErrCreateInstanceHaveNotConfig });
        return;
    }
    const inst = assets.tables.instance_dungeon.getDataById(target_id) orelse {
        txn.respond(.{ .ErrorCode = .ErrCreateInstanceHaveNotConfig });
        return;
    };
    if (abyssEntryBlockedGroup(assets, basic_comp, quest_comp, side_quest_comp, target_id) != 0) {
        txn.respond(.{ .ErrorCode = .ErrCreateInstanceConditionNotMatch });
        return;
    }
    if (txn.message.EntranceId != 0) {
        const entrance = assets.tables.instance_dungeon_entrance.getDataById(txn.message.EntranceId) orelse {
            txn.respond(.{ .ErrorCode = .ErrCreateInstanceHaveNotEntranceConfig });
            return;
        };
        if (!containsI32(entrance.InstanceDungeonList, inst.Id)) {
            txn.respond(.{ .ErrorCode = .ErrCreateInstanceNotContainEntrance });
            return;
        }
    }

    if (enterConditionBlocked(assets, &dungeon_comp.info, basic_comp, quest_comp, side_quest_comp, inst)) {
        txn.respond(.{ .ErrorCode = .ErrCreateInstanceConditionNotMatch });
        return;
    }
    if (enterControlBlocked(assets, &dungeon_comp.info, inst, now)) {
        txn.respond(.{ .ErrorCode = .ErrCreateInstanceEnterCountNotEnough });
        return;
    }

    const old = file_util.serializeZon(alloc.arena, dungeon_comp.info) catch |err| {
        log.err("enter inst snapshot failed: {t}", .{err});
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };

    const current_id = scene_comp.last_scene_info.instance_id;
    if (current_id != inst.Id) {
        if (assets.tables.instance_dungeon.getDataById(current_id)) |cur_cfg| {
            if (cur_cfg.InstType != 2) dungeon_comp.info.origin_instance_id = current_id;
        } else if (current_id > 0) {
            dungeon_comp.info.origin_instance_id = current_id;
        }
        if (dungeon_comp.info.origin_instance_id <= 0 or dungeon_comp.info.origin_instance_id == inst.Id) {
            dungeon_comp.info.origin_instance_id = defaultOrigin(assets);
        }
    }

    dungeon_comp.info.current_instance_id = inst.Id;
    dungeon_comp.info.run_id = if (dungeon_comp.info.run_id == std.math.maxInt(i64)) 1 else dungeon_comp.info.run_id + 1;
    dungeon_comp.info.claimed_run_id = 0;
    dungeon_comp.pending_teleport_instance_id = 0;
    dungeon_comp.teleport_action_inc_id = 0;
    if (inst.InstSubType != 47) dungeon_comp.clearWheelRun();

    const consumed = bumpEnterOnEnter(&dungeon_comp.info, alloc.gpa, assets, inst, now) catch |err| {
        log.err("enter inst control bump failed: {t}", .{err});
        restoreDungeon(&dungeon_comp.info, old, alloc.gpa);
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };
    dungeon_comp.save(fs, alloc.arena) catch |err| {
        log.err("enter inst save failed: {t}", .{err});
        restoreDungeon(&dungeon_comp.info, old, alloc.gpa);
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };

    if (wheel_level) |level| {
        if (txn.message.EnterInstContext) |enter_ctx| {
            if (enter_ctx.NewTowerClimbingCtx) |nt_ctx| {
                if (nt_ctx.Param) |nparam| {
                    if (nparam.RoleSaveInfos.items.len != 0) {
                        var roles: std.ArrayList(i32) = .empty;
                        for (nparam.RoleSaveInfos.items) |save| {
                            if (save.RoleId > 0) try roles.append(alloc.arena, save.RoleId);
                        }
                        if (roles.items.len != 0) dungeon_comp.setTowerRoles(roles.items);
                    } else if (txn.message.RoleIds.items.len != 0) {
                        dungeon_comp.setTowerRoles(txn.message.RoleIds.items);
                    }
                    dungeon_comp.beginWheelRun(level.Id, nparam.Index, now);
                    tower_flow_helper.applyWheelLoadout(dungeon_comp, nparam, txn.message.RoleIds.items);
                    log.info("new tower enter inst level={d} index={d} roles={d} buffs={d}", .{
                        level.Id,
                        nparam.Index,
                        nparam.RoleSaveInfos.items.len,
                        nparam.BuffIds.items.len,
                    });
                }
            }
        }
    }

    // Entering the DangoBrawl arena (InstanceDungeon 9520, InstSubType 58) is
    // how a run begins: the client picks a challenge in its own UI, then
    // enters through the shared instance gate (the 4.0 EnterInstContext has no
    // DangoBrawl branch, so the challenge cannot ride the request). Record the
    // challenge the player can reach so DangoBrawlStartFight has a run to
    // start, then push the run snapshot the client renders.
    if (inst.InstSubType == 58) {
        const db_activity = activity_heavy_h2.resolveActivityId(assets, 0, .DangoBrawl);
        if (db_activity != 0) {
            var info = simple_activity2.loadInfo(fs, alloc.arena, basic_comp.player_id);
            const already = simple_activity2.getValue(info, db_activity, activity_heavy_h2.grp_db_save, 0);
            if (already <= 0) {
                // Pick the furthest challenge the player has unlocked and not
                // yet passed; a fresh account starts at the root challenge.
                const chosen = activity_heavy_h2.dangoBrawlPickChallenge(assets, fs, alloc.arena, basic_comp.player_id, db_activity);
                if (chosen > 0) {
                    // A newly opened run starts on round 0 with no coin of its
                    // own; DangoBrawlRun is the ledger, so every field it reads
                    // has to be written here or StartFight sees a stale run.
                    info = activity_progress.set(alloc.arena, info, db_activity, activity_heavy_h2.grp_db_save, 0, chosen) catch info;
                    info = activity_progress.set(alloc.arena, info, db_activity, activity_heavy_h2.grp_db_run_round, 0, 0) catch info;
                    info = activity_progress.set(alloc.arena, info, db_activity, activity_heavy_h2.grp_db_run_coin, 0, 0) catch info;
                    info = activity_progress.set(alloc.arena, info, db_activity, activity_heavy_h2.grp_db_run_win, 0, 0) catch info;
                    info = activity_progress.set(alloc.arena, info, db_activity, activity_heavy_h2.grp_db_run_lose, 0, 0) catch info;
                    info = activity_progress.set(alloc.arena, info, db_activity, activity_heavy_h2.grp_db_shop_refresh_count, 0, 0) catch info;
                    info = activity_progress.set(alloc.arena, info, db_activity, activity_heavy_h2.grp_db_phase, 0, 0) catch info;
                    if (simple_activity2.saveInfo(fs, alloc.arena, basic_comp.player_id, info)) {
                        log.info("dango brawl run opened challenge={d}", .{chosen});
                    }
                }
            }
            // The arena screen has no other snapshot channel: entering 9520
            // must hand the client the run header, bag and event slots.
            activity_heavy_h2.dangoBrawlPushBoard(.{
                .assets = assets,
                .fs = fs,
                .arena = alloc.arena,
                .gpa = alloc.gpa,
                .io = io,
                .conn = txn.conn,
                .player_id = basic_comp.player_id,
            });
        }
    }

    switchToInstance(txn, alloc, io, fs, scene_comp, events, inst) catch |err| {
        log.err("enter inst scene switch failed: {t}", .{err});
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };
    if (consumed) {
        const enter_infos = buildEnterInfos(&dungeon_comp.info, assets, now, alloc.arena) catch null;
        if (enter_infos) |list| {
            txn.conn.push(alloc.gpa, io, pb.InstDataNotify{ .EnterInfos = list }) catch |err| {
                log.warn("push inst data notify failed: {t}", .{err});
            };
        }
    }
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn onLeaveInstRequest(
    txn: *Transaction(pb.LeaveInstRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    events: *EventQueue,
    cur_scene: *?Scene,
    scene_comp: *PlayerSceneComponent,
    dungeon_comp: *PlayerDungeonComponent,
) !void {
    const scene = cur_scene.* orelse {
        txn.respond(.{ .ErrorCode = .NotInFbInstance });
        return;
    };
    const inst = assets.tables.instance_dungeon.getDataById(scene.instance_id) orelse {
        txn.respond(.{ .ErrorCode = .NotInFbInstance });
        return;
    };
    if (inst.InstType != 2) {
        txn.respond(.{ .ErrorCode = .NotInFbInstance });
        return;
    }
    var origin = dungeon_comp.info.origin_instance_id;
    if (origin <= 0 or origin == inst.Id or assets.tables.instance_dungeon.getDataById(origin) == null) {
        origin = defaultOrigin(assets);
    }
    const old = file_util.serializeZon(alloc.arena, dungeon_comp.info) catch |err| {
        log.err("leave inst snapshot failed: {t}", .{err});
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };
    dungeon_comp.info.current_instance_id = 0;
    dungeon_comp.info.claimed_run_id = 0;
    dungeon_comp.save(fs, alloc.arena) catch |err| {
        log.err("leave inst save failed: {t}", .{err});
        restoreDungeon(&dungeon_comp.info, old, alloc.gpa);
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };

    // Leaving is not victory. Only a successful settlement may record a finish.
    dungeon_comp.retreated_instance_id = inst.Id;
    dungeon_comp.pending_teleport_instance_id = 0;
    dungeon_comp.teleport_action_inc_id = 0;
    if (inst.InstSubType == 47) dungeon_comp.clearWheelRun();
    txn.conn.push(alloc.gpa, io, pb.LeaveSceneNotify{
        .PlayerId = scene_comp.player_id,
        .SceneId = "",
        .TransitionOption = .{},
    }) catch |err| {
        log.err("leave inst scene notify failed: {t}", .{err});
    };
    scene_comp.last_scene_info.instance_id = origin;
    saveLastSceneForPlayer(fs, scene_comp, alloc) catch |err| {
        log.err("leave inst save last scene failed: {t}", .{err});
    };
    events.enqueue(.initial_scene_join, .{}) catch |err| {
        log.err("leave inst scene join enqueue failed: {t}", .{err});
    };
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn onInstEntranceDetailRequest(
    txn: *Transaction(pb.InstEntranceDetailRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    basic_comp: *const PlayerBasicComponent,
    dungeon_comp: *const PlayerDungeonComponent,
) !void {
    _ = fs;
    _ = basic_comp;
    const entrance = assets.tables.instance_dungeon_entrance.getDataById(txn.message.EntranceId) orelse {
        txn.respond(.{ .ErrorCode = .ErrCreateInstanceHaveNotEntranceConfig });
        return;
    };
    const now = nowSeconds(io);
    var entries: std.ArrayList(pb.InstDetailEntry) = .empty;
    for (entrance.InstanceDungeonList) |instance_id| {
        const inst = assets.tables.instance_dungeon.getDataById(instance_id) orelse continue;
        var count: i32 = 0;
        if (inst.RewardId > 0) {
            if (assets.tables.exchange_reward.getDataById(inst.RewardId)) |er| {
                count = DungeonInfo.getCount(dungeon_comp.info.reward_counts, er.Id);
            } else if (inst.EnterControlId > 0) {
                count = enterEffectiveCount(&dungeon_comp.info, assets, inst.EnterControlId, now);
            }
        } else if (inst.EnterControlId > 0) {
            count = enterEffectiveCount(&dungeon_comp.info, assets, inst.EnterControlId, now);
        }
        try entries.append(alloc.arena, .{
            .InstId = inst.Id,
            .ResetTime = resetTimeForInstance(assets, inst, now),
            .Count = count,
            .ArchiveType = .NoneArchive,
        });
    }
    txn.respond(.{
        .ErrorCode = .Success,
        .EntranceId = entrance.Id,
        .LimitEndTime = 0,
        .InstDetailEntryList = entries,
    });
}

pub fn onInstEntityTeleportRequest(
    txn: *Transaction(pb.InstEntityTeleportRequest),
    alloc: mem.Alloc,
    io: std.Io,
    assets: *const Assets,
    dungeon_comp: *const PlayerDungeonComponent,
) !void {
    _ = dungeon_comp;
    const inst = assets.tables.instance_dungeon.getDataById(txn.message.InstId) orelse {
        txn.respond(.{ .ErrorCode = .ErrInstanceConfigNotFound });
        return;
    };
    var found: ?Assets.DataTables.LevelEntityConfig = null;
    for (assets.tables.level_entity_config.items) |row| {
        if (row.Id != txn.message.EntityConfigId) continue;
        found = row;
        break;
    }
    const row = found orelse {
        txn.respond(.{ .ErrorCode = .ErrTeleportEntityNotExist });
        return;
    };
    if (row.Transform.len == 0) {
        txn.respond(.{ .ErrorCode = .ErrTeleportEntityNotExist });
        return;
    }
    const raw = row.Transform[0];
    var x = raw.X;
    var y = raw.Y;
    var z = raw.Z;
    if (row.Transform.len >= 3) {
        const scale = row.Transform[2];
        if (scale.X != 0) x /= scale.X;
        if (scale.Y != 0) y /= scale.Y;
        if (scale.Z != 0) z /= scale.Z;
    }
    txn.conn.push(alloc.gpa, io, pb.TeleportNotify{
        .MapId = inst.MapConfigId,
        .Pos = .{ .X = x, .Y = y, .Z = z },
    }) catch |err| {
        log.warn("inst entity teleport push failed: {t}", .{err});
    };
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn onInstTeleportToResetPointRequest(
    txn: *Transaction(pb.InstTeleportToResetPointRequest),
    alloc: mem.Alloc,
    io: std.Io,
    assets: *const Assets,
    cur_scene: *?Scene,
) !void {
    const scene = cur_scene.* orelse {
        txn.respond(.{ .ErrorCode = .NotInFbInstance });
        return;
    };
    const inst = assets.tables.instance_dungeon.getDataById(scene.instance_id) orelse {
        txn.respond(.{ .ErrorCode = .NotInFbInstance });
        return;
    };
    const pos = pb.Vector{
        .X = @floatFromInt(inst.BornPosition[0]),
        .Y = @floatFromInt(inst.BornPosition[1]),
        .Z = @floatFromInt(inst.BornPosition[2]),
    };
    txn.conn.push(alloc.gpa, io, pb.TeleportNotify{
        .MapId = inst.MapConfigId,
        .Pos = pos,
    }) catch |err| {
        log.warn("inst reset point teleport push failed: {t}", .{err});
    };
    txn.respond(.{ .ErrorCode = .Success });
}

/// The only way the client can take a dungeon's clear reward. 3.8 sent this as
/// GetInstExchangeRewardRequest at 25904 (`Kos.Cal` = ExchangeCount); 4.0 kept
/// the name and moved it to 18837. Without it every ordinary dungeon's first
/// clear and repeat rewards are unreachable, and `ExchangeRewardModel.IsFinishInstance`
/// (first reward claimed >= max) never turns true, so entrances never read as
/// completed.
pub fn onInstExchangeRewardRequest(
    txn: *Transaction(pb.GetInstExchangeRewardRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    scene_comp: *PlayerSceneComponent,
    dungeon_comp: *PlayerDungeonComponent,
    inventory_comp: *PlayerInventoryComponent,
    basic_comp: *PlayerBasicComponent,
    reset_comp: *PlayerResetComponent,
) !void {
    const now = nowSeconds(io);
    const inst = assets.tables.instance_dungeon.getDataById(scene_comp.last_scene_info.instance_id) orelse {
        txn.respond(.{ .ErrorCode = .NotInFbInstance });
        return;
    };
    if (inst.InstType != 2) {
        txn.respond(.{ .ErrorCode = .NotInFbInstance });
        return;
    }

    // 3.8 semantics: FirstRewardId is the one-time clear reward; RewardId is the
    // repeat reward limited by ExchangeReward.MaxCount. IsFinishInstance reads
    // "first reward claimed count >= max", so the count must be recorded on claim.
    const plan = planInstExchangeClaim(
        assets,
        &dungeon_comp.info,
        inst.Id,
        basic_comp.info.attributes.cur_world_level,
        alloc.arena,
    ) catch |err| {
        txn.respond(.{ .ErrorCode = switch (err) {
            error.NoReward => .InstPlayAlreadyGetReward,
            error.NoPay => .ErrNotHaveGetRewardCount,
            else => .InternalError,
        } });
        return;
    };
    if (plan.cost_energy > 0) {
        const need: i32 = std.math.cast(i32, plan.cost_energy) orelse std.math.maxInt(i32);
        const have = @as(i64, reset_comp.info.waveplate) + @as(i64, reset_comp.info.waveplate_overflow);
        if (have < plan.cost_energy) {
            txn.respond(.{ .ErrorCode = .ErrItemNotEnough });
            return;
        }
        if (ResetInfo.spend(&reset_comp.info, need, now) < need) {
            txn.respond(.{ .ErrorCode = .ErrItemNotEnough });
            return;
        }
        pushEnergy(txn.conn, alloc, io, reset_comp.info);
    }

    // The claim counts and the granted items share one atomic write.
    var staged = try cloneDungeonInfo(alloc.gpa, &dungeon_comp.info);
    var committed = false;
    defer if (!committed) std.zon.parse.free(alloc.gpa, staged);
    _ = refreshCycles(&staged, alloc.gpa, assets, now) catch |err| blk: {
        log.err("inst reward cycle refresh failed: {t}", .{err});
        break :blk false;
    };
    for (plan.claimed_ids.items) |id| {
        if (id <= 0) continue;
        try DungeonInfo.setCount(&staged.reward_counts, alloc.gpa, id,
            bumpedCount(DungeonInfo.getCount(staged.reward_counts, id)));
    }
    var shared_notified: i32 = 0;
    if (plan.claimed_shared_id > 0) {
        if (assets.tables.exchange_shared.getDataById(plan.claimed_shared_id)) |shared_row| {
            // The bucket must exist before the next refreshCycles run, or the
            // count would never reset.
            try DungeonInfo.setCycle(&staged.shared_cycles, alloc.gpa, plan.claimed_shared_id,
                cycleForResetTime(shared_row.ResetTimeId, now));
        }
        try DungeonInfo.setCount(&staged.shared_counts, alloc.gpa, plan.claimed_shared_id,
            bumpedCount(DungeonInfo.getCount(staged.shared_counts, plan.claimed_shared_id)));
        shared_notified = plan.claimed_shared_id;
    }
    // A granted clear reward only happens after a successful run, so this is the
    // server-observed completion for ordinary dungeons: it is what makes PassInst
    // and the other instance-clear gates read true and what the settlement flow
    // expects from InstResultNotify.
    var newly_cleared = false;
    if (inst.Id == dungeon_comp.info.current_instance_id and dungeon_comp.info.run_id > 0) {
        if (DungeonInfo.getCycle(staged.finish_runs, inst.Id) != dungeon_comp.info.run_id) {
            newly_cleared = DungeonInfo.recordFinish(&staged, alloc.gpa, inst.Id, dungeon_comp.info.run_id) catch false;
        }
    }
    const save: FileSystem.Save = .{
        .path = try std.fmt.allocPrint(alloc.arena, "player/{d}/{s}", .{ dungeon_comp.player_id, DungeonInfo.data_path }),
        .content = try file_util.serializeZon(alloc.arena, staged),
    };

    _ = item_txn.transact(
        alloc,
        fs,
        txn.conn,
        io,
        assets,
        inventory_comp,
        basic_comp,
        plan.consumes.items,
        plan.grants.items,
        &.{save},
    ) catch |err| {
        log.err("inst exchange reward grant failed for {d}: {t}", .{ inst.Id, err });
        txn.respond(.{ .ErrorCode = switch (err) {
            error.ConsumeNotEnough => .ErrItemNotEnough,
            else => .InstPlayExchangeRewardFail,
        } });
        return;
    };

    const old = dungeon_comp.info;
    dungeon_comp.info = staged;
    committed = true;
    std.zon.parse.free(alloc.gpa, old);

    txn.conn.push(alloc.gpa, io, pb.InstSettleNotify{
        .IsSuccess = true,
        .RewardFailTips = false,
        .Magnification = 0,
    }) catch |err| log.warn("inst settle notify failed: {t}", .{err});
    if (newly_cleared) {
        // The client closes the instance off InstResultNotify (26197 in 4.0) and
        // only then emits OnDungeonFinish, so a fresh clear must be announced.
        txn.conn.push(alloc.gpa, io, pb.InstResultNotify{
            .Id = inst.Id,
            .Succ = true,
            .IsRecReward = true,
        }) catch |err| log.warn("inst result notify failed: {t}", .{err});
    }
    if (shared_notified > 0) {
        // The client shows the weekly/day cap from this dict; without it the
        // shared counter never moves in the UI.
        var shared_update: std.ArrayList(pb.MapEntry(i32, i32)) = .empty;
        shared_update.append(alloc.arena, .{
            .key = shared_notified,
            .value = DungeonInfo.getCount(dungeon_comp.info.shared_counts, shared_notified),
        }) catch {};
        txn.conn.push(alloc.gpa, io, pb.ExchangeSharedInfoNotify{ .SharedUpdateDict = shared_update }) catch |err| log.warn("exchange shared notify failed: {t}", .{err});
    }
    txn.respond(.{ .ErrorCode = .Success });
}


// ---- multiplayer matching ------------------------------------------------
// A private server has no matchmaking service, but every one of these requests
// is fired by the client's instance UI and awaited, so answering nothing makes
// the player hang on "matching" forever. Each one answers a definite
// "matchmaking unavailable" error so the UI shows a tip and returns.
fn matchUnavailable(txn: anytype) void {
    txn.respond(.{ .ErrorCode = .ErrorTeamServiceNotReady });
}

pub fn onStartMatchRequest(txn: *Transaction(pb.StartMatchRequest)) !void {
    matchUnavailable(txn);
}
pub fn onCancelMatchRequest(txn: *Transaction(pb.CancelMatchRequest)) !void {
    matchUnavailable(txn);
}
pub fn onMatchConfirmRequest(txn: *Transaction(pb.MatchConfirmRequest)) !void {
    matchUnavailable(txn);
}
pub fn onEnterMatchInstRequest(txn: *Transaction(pb.EnterMatchInstRequest)) !void {
    matchUnavailable(txn);
}
pub fn onLeaveMatchTeamRequest(txn: *Transaction(pb.LeaveMatchTeamRequest)) !void {
    matchUnavailable(txn);
}
pub fn onTeamMatchInviteRequest(txn: *Transaction(pb.TeamMatchInviteRequest)) !void {
    matchUnavailable(txn);
}
pub fn onKickMatchTeamPlayerRequest(txn: *Transaction(pb.KickMatchTeamPlayerRequest)) !void {
    matchUnavailable(txn);
}
pub fn onMatchChangeReadyRequest(txn: *Transaction(pb.MatchChangeReadyRequest)) !void {
    matchUnavailable(txn);
}

pub fn onSetMatchTeamMatchFlagRequest(txn: *Transaction(pb.SetMatchTeamMatchFlagRequest)) !void {
    matchUnavailable(txn);
}
pub fn onTeamMatchAcceptInviteRequest(txn: *Transaction(pb.TeamMatchAcceptInviteRequest)) !void {
    matchUnavailable(txn);
}
pub fn onMatchChangePlayerUiStateRequest(txn: *Transaction(pb.MatchChangePlayerUiStateRequest)) !void {
    matchUnavailable(txn);
}

fn bumpedCount(current: i32) i32 {
    return std.math.add(i32, current, 1) catch std.math.maxInt(i32);
}

/// Everything one claim of a dungeon's clear reward would do, resolved without
/// touching player state: which packages pay, what they cost, and which reward
/// counters advance. A configured package that resolves to nothing is treated
/// as "no reward" so a bad row can never charge without paying.
pub const InstExchangePlan = struct {
    consumes: std.ArrayList(item_txn.Item) = .empty,
    grants: std.ArrayList(item_txn.Item) = .empty,
    claimed_ids: std.ArrayList(i32) = .empty,
    cost_energy: i64 = 0,
    // ExchangeReward.SharedId of the package that was just claimed (0 when
    // none). The shared cap lives in ExchangeShared and is counted per SharedId,
    // not per InstanceDungeon: 97 authored rows use the weekly bucket and 2 the
    // daily one, and the dungeon rows carry no SharedId of their own.
    claimed_shared_id: i32 = 0,

    fn claimOnce(self: *InstExchangePlan, id: i32, arena: std.mem.Allocator) !void {
        if (id <= 0) return;
        for (self.claimed_ids.items) |existing| {
            if (existing == id) return;
        }
        try self.claimed_ids.append(arena, id);
    }

    fn appendPackage(self: *InstExchangePlan, assets: *const Assets, exchange_id: i32, world_level: i32, arena: std.mem.Allocator) !void {
        if (assets.tables.exchange_reward.getDataById(exchange_id)) |row| {
            var it = row.Cost.map.iterator();
            while (it.next()) |entry| {
                const id = entry.key_ptr.*;
                const value = entry.value_ptr.*;
                if (id <= 0 or value <= 0) continue;
                if (id == 5) {
                    self.cost_energy = std.math.add(i64, self.cost_energy, value) catch std.math.maxInt(i64);
                    continue;
                }
                var merged = false;
                for (self.consumes.items) |*existing| {
                    if (existing.id != id) continue;
                    existing.count = std.math.add(i32, existing.count, value) catch std.math.maxInt(i32);
                    merged = true;
                    break;
                }
                if (!merged) try self.consumes.append(arena, .{ .id = id, .count = value });
            }
        }
        try appendResolvedExchange(assets, exchange_id, world_level, &self.grants, arena);
    }
};

/// ExchangeShared.MaxCount is the real cap for repeat instance rewards: it is
/// counted per SharedId, and only when no per-reward MaxCount governs the row.
fn sharedCapReached(assets: *const Assets, info: *const DungeonInfo, shared_id: i32) bool {
    const shared = assets.tables.exchange_shared.getDataById(shared_id) orelse return false;
    if (shared.MaxCount <= 0) return false;
    return DungeonInfo.getCount(info.shared_counts, shared_id) >= shared.MaxCount;
}

pub fn planInstExchangeClaim(
    assets: *const Assets,
    info: *const DungeonInfo,
    instance_id: i32,
    world_level: i32,
    arena: std.mem.Allocator,
) !InstExchangePlan {
    const inst = assets.tables.instance_dungeon.getDataById(instance_id) orelse return error.NoReward;
    if (inst.InstType != 2) return error.NoReward;

    var plan: InstExchangePlan = .{};
    var first_unclaimed = false;
    if (inst.FirstRewardId > 0 and DungeonInfo.getCount(info.reward_counts, inst.FirstRewardId) == 0) {
        first_unclaimed = true;
        try plan.appendPackage(assets, inst.FirstRewardId, world_level, arena);
        try plan.claimOnce(inst.FirstRewardId, arena);
    }
    var repeat_available = false;
    if (inst.RewardId > 0) {
        if (assets.tables.exchange_reward.getDataById(inst.RewardId)) |row| {
            const claimed = DungeonInfo.getCount(info.reward_counts, inst.RewardId);
            if (row.MaxCount <= 0 or claimed < row.MaxCount) {
                if (!sharedCapReached(assets, info, row.SharedId)) {
                    repeat_available = true;
                    plan.claimed_shared_id = row.SharedId;
                    try plan.appendPackage(assets, inst.RewardId, world_level, arena);
                    try plan.claimOnce(inst.RewardId, arena);
                }
            }
        }
    }
    if (!first_unclaimed and !repeat_available) return error.NoReward;
    if (plan.grants.items.len == 0) return error.NoPay;
    return plan;
}



fn cloneDungeonInfo(gpa: std.mem.Allocator, src: *const DungeonInfo) !DungeonInfo {
    var out: DungeonInfo = src.*;
    out.reward_counts = &.{};
    out.reward_cycles = &.{};
    out.shared_counts = &.{};
    out.shared_cycles = &.{};
    out.enter_counts = &.{};
    out.enter_cycles = &.{};
    out.finish_counts = &.{};
    out.finish_runs = &.{};
    out.node_states = &.{};
    errdefer std.zon.parse.free(gpa, out);
    if (src.reward_counts.len != 0) out.reward_counts = try gpa.dupe(DungeonInfo.CountEntry, src.reward_counts);
    if (src.reward_cycles.len != 0) out.reward_cycles = try gpa.dupe(DungeonInfo.CycleEntry, src.reward_cycles);
    if (src.shared_counts.len != 0) out.shared_counts = try gpa.dupe(DungeonInfo.CountEntry, src.shared_counts);
    if (src.shared_cycles.len != 0) out.shared_cycles = try gpa.dupe(DungeonInfo.CycleEntry, src.shared_cycles);
    if (src.enter_counts.len != 0) out.enter_counts = try gpa.dupe(DungeonInfo.CountEntry, src.enter_counts);
    if (src.enter_cycles.len != 0) out.enter_cycles = try gpa.dupe(DungeonInfo.CycleEntry, src.enter_cycles);
    if (src.finish_counts.len != 0) out.finish_counts = try gpa.dupe(DungeonInfo.CountEntry, src.finish_counts);
    if (src.finish_runs.len != 0) out.finish_runs = try gpa.dupe(DungeonInfo.CycleEntry, src.finish_runs);
    if (src.node_states.len != 0) out.node_states = try gpa.dupe(DungeonInfo.NodeStateEntry, src.node_states);
    return out;
}

fn refreshCycles(info: *DungeonInfo, gpa: std.mem.Allocator, assets: *const Assets, now: i64) !bool {
    var changed = false;
    const week = DailyResetScheduler.weekIndex(now);
    var i: usize = 0;
    while (i < info.reward_cycles.len) : (i += 1) {
        if (info.reward_cycles[i].value == week) continue;
        try DungeonInfo.setCount(&info.reward_counts, gpa, info.reward_cycles[i].key, 0);
        info.reward_cycles[i].value = week;
        changed = true;
    }
    i = 0;
    while (i < info.shared_cycles.len) : (i += 1) {
        const key = info.shared_cycles[i].key;
        const row = assets.tables.exchange_shared.getDataById(key) orelse continue;
        const current = cycleForResetTime(row.ResetTimeId, now);
        if (info.shared_cycles[i].value == current) continue;
        try DungeonInfo.setCount(&info.shared_counts, gpa, key, 0);
        info.shared_cycles[i].value = current;
        changed = true;
    }
    i = 0;
    while (i < info.enter_cycles.len) : (i += 1) {
        const key = info.enter_cycles[i].key;
        const row = assets.tables.instance_enter_control.getDataById(key) orelse continue;
        const current = enterResetCycle(row, now);
        if (current == 0) continue;
        if (info.enter_cycles[i].value == current) continue;
        try DungeonInfo.setCount(&info.enter_counts, gpa, key, 0);
        info.enter_cycles[i].value = current;
        changed = true;
    }
    return changed;
}

fn appendResolvedExchange(
    assets: *const Assets,
    exchange_id: i32,
    world_level: i32,
    grants: *std.ArrayList(item_txn.Item),
    arena: std.mem.Allocator,
) !void {
    if (exchange_id <= 0) return;
    var items: std.ArrayList(world_reward.Item) = .empty;
    defer items.deinit(arena);
    try world_reward.resolveExchangeReward(assets, exchange_id, world_level, &items, arena);
    for (items.items) |item| {
        if (item.id <= 0 or item.count <= 0) continue;
        try grants.append(arena, .{ .id = item.id, .count = item.count });
    }
}

fn energyList(alloc: mem.Alloc, info: ResetInfo) !std.ArrayList(pb.EnergyInfo) {
    var list: std.ArrayList(pb.EnergyInfo) = .empty;
    try list.append(alloc.arena, .{
        .EnergyCount = info.waveplate,
        .LastRenewEnergyTime = clampTimestamp(info.last_energy_renew),
        .EnergyType = 5,
    });
    try list.append(alloc.arena, .{
        .EnergyCount = info.waveplate_overflow,
        .LastRenewEnergyTime = clampTimestamp(info.last_overflow_renew),
        .EnergyType = 6,
    });
    return list;
}

fn pushEnergy(conn: *Connection, alloc: mem.Alloc, io: std.Io, info: ResetInfo) void {
    const list = energyList(alloc, info) catch return;
    conn.push(alloc.gpa, io, pb.EnergyUpdateNotify{ .UpdateInfo = list }) catch |err|
        log.warn("inst energy update push failed: {t}", .{err});
}

fn clampTimestamp(unix_seconds: i64) i32 {
    if (unix_seconds <= 0) return 0;
    return std.math.cast(i32, unix_seconds) orelse std.math.maxInt(i32);
}
