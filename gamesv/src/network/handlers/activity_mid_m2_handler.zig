const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const mem = @import("../../mem.zig");
const Transaction = @import("../handlers.zig").Transaction;
const Assets = @import("../../data/Assets.zig");
const EventQueue = @import("../../logic/EventQueue.zig");
const PlayerBasicComponent = @import("../../logic/component/player/PlayerBasicComponent.zig");
const PlayerInventoryComponent = @import("../../logic/component/player/PlayerInventoryComponent.zig");
const PlayerQuestComponent = @import("../../logic/component/player/PlayerQuestComponent.zig");
const PlayerSideQuestComponent = @import("../../logic/component/player/PlayerSideQuestComponent.zig");
const PlayerEchoComponent = @import("../../logic/component/player/PlayerEchoComponent.zig");
const PlayerRoleComponent = @import("../../logic/component/player/PlayerRoleComponent.zig");
const PlayerWeaponComponent = @import("../../logic/component/player/PlayerWeaponComponent.zig");
const simple2 = @import("../../logic/helpers/simple_activity2.zig");
const logic = @import("../../logic/helpers/activity_mid_m2_logic.zig");
const moon_chasing = @import("../../logic/helpers/moon_chasing.zig");
const moon_building = @import("../../logic/helpers/moon_building.zig");
const moon_team = @import("../../logic/helpers/moon_team.zig");
const moon_business = @import("../../logic/helpers/moon_business.zig");
const InventoryInfo = @import("../../fs/InventoryInfo.zig");
const BuildingInfo = @import("../../fs/BuildingInfo.zig");
const MoonTeamInfo = @import("../../fs/MoonTeamInfo.zig");
const comp_util = @import("../../logic/component/comp_util.zig");
const Connection = @import("../Connection.zig");

const FileSystem = common.FileSystem;
const log = std.log.scoped(.activity_mid_m2);

fn makeCtx(
    txn: anytype,
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    events: *EventQueue,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    role_comp: *PlayerRoleComponent,
    weapon_comp: *PlayerWeaponComponent,
    echo_comp: *PlayerEchoComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
) simple2.Ctx {
    return .{
        .alloc = alloc,
        .io = io,
        .fs = fs,
        .assets = assets,
        .events = events,
        .conn = txn.conn,
        .player_id = basic_comp.player_id,
        .basic_comp = basic_comp,
        .inventory_comp = inventory_comp,
        .role_comp = role_comp,
        .weapon_comp = weapon_comp,
        .echo_comp = echo_comp,
        .quest_comp = quest_comp,
        .side_quest_comp = side_quest_comp,
    };
}

fn buildActivityDataFor(ctx: simple2.Ctx, activity_id: i32, now: i64) ?pb.ActivityData {
    const cfg = ctx.assets.tables.activity.getDataById(activity_id) orelse return null;
    const activity_type = std.enums.fromInt(pb.ActivityType, cfg.Type) orelse return null;
    const build_ctx: simple2.BuildContext = .{
        .allocator = ctx.alloc.arena,
        .assets = ctx.assets,
        .fs = ctx.fs,
        .player_id = ctx.player_id,
        .activity_id = cfg.Id,
        .now = now,
        .basic_comp = ctx.basic_comp,
        .inventory_comp = ctx.inventory_comp,
        .quest_comp = ctx.quest_comp,
        .side_quest_comp = ctx.side_quest_comp,
        .echo_comp = ctx.echo_comp,
    };
    const built = logic.build(build_ctx, activity_type) catch |err| blk: {
        log.warn("failed to build activity {d} data: {t}", .{ activity_id, err });
        break :blk null;
    };
    const data = built orelse return null;
    const open_type = std.enums.fromInt(pb.ActivityOpenType, cfg.OpenType) orelse .TimeLimited;
    const begin_time = now - logic.day_seconds;
    const end_time = now + logic.activity_window_seconds;
    return .{
        .Id = cfg.Id,
        .Type = activity_type,
        .BeginShowTime = begin_time,
        .EndShowTime = end_time,
        .BeginOpenTime = begin_time,
        .EndOpenTime = end_time,
        .IsUnlock = true,
        .ActivityOpenType = open_type,
        .StartTime = begin_time,
        .EndTime = end_time,
        .BeginRewardTimeInternal = begin_time,
        .EndRewardTimeInternal = end_time,
        .Data = data,
    };
}

fn pushThroughTrainPro(ctx: simple2.Ctx) void {
    const now = simple2.nowSeconds(ctx.io);
    var list: std.ArrayList(pb.ActivityData) = .empty;
    for (ctx.assets.tables.direct_train_pro.items) |row| {
        if (row.Id <= 0) continue;
        if (buildActivityDataFor(ctx, row.Id, now)) |data| {
            list.append(ctx.alloc.arena, data) catch |err| {
                log.warn("failed to append through train data: {t}", .{err});
                return;
            };
        }
    }
    if (list.items.len == 0) return;
    ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.Act16954Notify{ .F8 = list }) catch |err| {
        log.warn("failed to push through train pro notify: {t}", .{err});
    };
}

// 26589 zp_ {2 w6n}
pub fn onAct26589Request(
    txn: *Transaction(pb.Act26589Request),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    events: *EventQueue,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    role_comp: *PlayerRoleComponent,
    weapon_comp: *PlayerWeaponComponent,
    echo_comp: *PlayerEchoComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
) !void {
    const ctx = makeCtx(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp);
    const code = logic.markThroughTrainFinished(ctx, txn.message.F2) catch |err| blk: {
        log.err("failed to mark through train {d}: {t}", .{ txn.message.F2, err });
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
    if (code == .Success) pushThroughTrainPro(ctx);
}

// 16804 Kx_ {15 w6n}
pub fn onAct16804Request(
    txn: *Transaction(pb.Act16804Request),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    events: *EventQueue,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    role_comp: *PlayerRoleComponent,
    weapon_comp: *PlayerWeaponComponent,
    echo_comp: *PlayerEchoComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
) !void {
    const ctx = makeCtx(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp);
    const code = logic.markThroughTrainFinished(ctx, txn.message.F15) catch |err| blk: {
        log.err("failed to finish through train {d}: {t}", .{ txn.message.F15, err });
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
    if (code == .Success) pushThroughTrainPro(ctx);
}

// 20050 WkC {10 BVn []i32} personal anniversary rewards
pub fn onAct20050Request(
    txn: *Transaction(pb.Act20050Request),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    events: *EventQueue,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    role_comp: *PlayerRoleComponent,
    weapon_comp: *PlayerWeaponComponent,
    echo_comp: *PlayerEchoComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
) !void {
    const ctx = makeCtx(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp);
    const code = logic.claimAnniversaryRewards(ctx, false, txn.message.F10.items) catch |err| blk: {
        log.err("failed to claim anniversary personal rewards: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}

// 27224 QkC {7 BVn []i32} world anniversary rewards
pub fn onAct27224Request(
    txn: *Transaction(pb.Act27224Request),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    events: *EventQueue,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    role_comp: *PlayerRoleComponent,
    weapon_comp: *PlayerWeaponComponent,
    echo_comp: *PlayerEchoComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
) !void {
    const ctx = makeCtx(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp);
    const code = logic.claimAnniversaryRewards(ctx, true, txn.message.F7.items) catch |err| blk: {
        log.err("failed to claim anniversary world rewards: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}

// 27942 cRf {8 CRf rewardId, 13 N9n []i32}
pub fn onAct27942Request(
    txn: *Transaction(pb.Act27942Request),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    events: *EventQueue,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    role_comp: *PlayerRoleComponent,
    weapon_comp: *PlayerWeaponComponent,
    echo_comp: *PlayerEchoComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
) !void {
    const ctx = makeCtx(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp);
    const code = logic.claimTotalTopUp(ctx, txn.message.F8, txn.message.F13.items) catch |err| blk: {
        log.err("failed to claim total top up {d}: {t}", .{ txn.message.F8, err });
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}

// 18368 hRf {6 w6n}
pub fn onAct18368Request(
    txn: *Transaction(pb.Act18368Request),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    events: *EventQueue,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    role_comp: *PlayerRoleComponent,
    weapon_comp: *PlayerWeaponComponent,
    echo_comp: *PlayerEchoComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
) !void {
    const ctx = makeCtx(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp);
    const res = logic.queryTotalTopUpScores(ctx, txn.message.F6) catch |err| blk: {
        log.err("failed to query total top up scores {d}: {t}", .{ txn.message.F6, err });
        break :blk logic.TotalTopUpScoreResult{ .code = .InternalError };
    };
    txn.respond(.{ .ErrorCode = res.code, .F1 = res.entries });
}

// 26335 Fm1 {5 w6n, 6 B6n []i32}
pub fn onAct26335Request(
    txn: *Transaction(pb.Act26335Request),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    events: *EventQueue,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    role_comp: *PlayerRoleComponent,
    weapon_comp: *PlayerWeaponComponent,
    echo_comp: *PlayerEchoComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
) !void {
    const ctx = makeCtx(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp);
    const res = logic.claimConsumptiveTasks(ctx, txn.message.F5, txn.message.F6.items) catch |err| blk: {
        log.err("failed to claim consumptive tasks for {d}: {t}", .{ txn.message.F5, err });
        break :blk logic.ConsumptiveClaimResult{ .code = .InternalError };
    };
    txn.respond(.{ .ErrorCode = res.code, .F6 = res.entries });
}

// 24785 bM1 {} full cumulative shop data
pub fn onAct24785Request(
    txn: *Transaction(pb.Act24785Request),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    events: *EventQueue,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    role_comp: *PlayerRoleComponent,
    weapon_comp: *PlayerWeaponComponent,
    echo_comp: *PlayerEchoComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
) !void {
    const ctx = makeCtx(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp);
    const vm = logic.buildConsumptiveVm1(ctx) catch |err| blk: {
        log.err("failed to build consumptive vm1: {t}", .{err});
        break :blk pb.ActPb_Vm1{};
    };
    txn.respond(.{ .ErrorCode = .Success, .F12 = vm });
}

// 21065 USp {11 w6n}
pub fn onAct21065Request(
    txn: *Transaction(pb.Act21065Request),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    events: *EventQueue,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    role_comp: *PlayerRoleComponent,
    weapon_comp: *PlayerWeaponComponent,
    echo_comp: *PlayerEchoComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
) !void {
    const ctx = makeCtx(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp);
    const res = logic.syncConsumptiveScore(ctx, txn.message.F11) catch |err| blk: {
        log.err("failed to sync consumptive score {d}: {t}", .{ txn.message.F11, err });
        break :blk logic.ConsumptiveScoreResult{ .code = .InternalError };
    };
    txn.respond(.{ .ErrorCode = res.code, .F8 = res.score });
}

// 26202 Igs {9 B6n []i32} longshan task rewards
pub fn onAct26202Request(
    txn: *Transaction(pb.Act26202Request),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    events: *EventQueue,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    role_comp: *PlayerRoleComponent,
    weapon_comp: *PlayerWeaponComponent,
    echo_comp: *PlayerEchoComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
) !void {
    const ctx = makeCtx(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp);
    const code = logic.claimLongShanTasks(ctx, txn.message.F9.items) catch |err| blk: {
        log.err("failed to claim longshan tasks: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}

// 15312 rK1 {8 BVn []i32, 9 w6n} longshan score rewards
pub fn onAct15312Request(
    txn: *Transaction(pb.Act15312Request),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    events: *EventQueue,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    role_comp: *PlayerRoleComponent,
    weapon_comp: *PlayerWeaponComponent,
    echo_comp: *PlayerEchoComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
) !void {
    const ctx = makeCtx(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp);
    const res = logic.claimLongShanScoreRewards(ctx, txn.message.F9, txn.message.F8.items) catch |err| blk: {
        log.err("failed to claim longshan score rewards for {d}: {t}", .{ txn.message.F9, err });
        break :blk logic.LongShanScoreResult{ .code = .InternalError };
    };
    txn.respond(.{ .ErrorCode = res.code, .F9 = res.claimed_ids });
}

// 28834 M$s {10 s5n targetId, 14 w6n activityId}
pub fn onAct28834Request(
    txn: *Transaction(pb.Act28834Request),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    events: *EventQueue,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    role_comp: *PlayerRoleComponent,
    weapon_comp: *PlayerWeaponComponent,
    echo_comp: *PlayerEchoComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
) !void {
    const ctx = makeCtx(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp);
    const code = logic.claimTrackMoonActivityTarget(ctx, txn.message.F14, txn.message.F10) catch |err| blk: {
        log.err("failed to claim trackmoon activity target {d}/{d}: {t}", .{ txn.message.F14, txn.message.F10, err });
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}

// 19837 Wfs {4 s5n targetId}
pub fn onAct19837Request(
    txn: *Transaction(pb.Act19837Request),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    events: *EventQueue,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    role_comp: *PlayerRoleComponent,
    weapon_comp: *PlayerWeaponComponent,
    echo_comp: *PlayerEchoComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
) !void {
    const ctx = makeCtx(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp);
    const code = logic.claimTrackMoonTarget(ctx, txn.message.F4) catch |err| blk: {
        log.err("failed to claim trackmoon target {d}: {t}", .{ txn.message.F4, err });
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}

// 21304 q7s {11 BVn []i32} handbook rewards
pub fn onAct21304Request(
    txn: *Transaction(pb.Act21304Request),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    events: *EventQueue,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    role_comp: *PlayerRoleComponent,
    weapon_comp: *PlayerWeaponComponent,
    echo_comp: *PlayerEchoComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
) !void {
    const ctx = makeCtx(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp);
    const res = logic.claimTrackMoonHandbook(ctx, txn.message.F11.items) catch |err| blk: {
        log.err("failed to claim trackmoon handbook rewards: {t}", .{err});
        break :blk logic.TrackMoonHandbookResult{};
    };
    txn.respond(.{ .F3 = res.claimed });
}

// 15206 b7s {} -> B7s {1 Q4n, 15 j7s, 11 W7s, 9 Q7s, 6 K7s, 3 X7s, 8 Y7s, 2 J7s}
//
// MoonChasing memory panel. The client builds the whole panel from this reply
// (`MoonChasingModel.GetMemoryInfo(t)`) and reads every one of those fields:
//   TrackMoonMemory.Type 1 -> t.j7s (tag 15, scalar)     2 -> t.W7s (tag 11)
//   Type 3 -> t.Q7s (tag 9)        Type 4 -> local handbook unlock count
//   Type 5 -> t.K7s (tag 6)        Type 6 -> local help edit-team count
//   Type 7 -> t.X7s (tag 3, DELEGATION {s5n=delegation id, D8n=score})
//   Type 8 -> t.J7s (tag 2, EDIT TEAM  {s5n=role id, D8n=level})
//   Type 9 -> t.Y7s (tag 8, TRAINED ROLE)
// The type<->field map comes straight from the client decoder (Protocol.js
// `sCr.decode`): case 15 j7s, 11 W7s, 9 Q7s, 6 K7s, 3 X7s, 8 Y7s, 2 J7s. Tag 2 is
// the edit-team slot, tag 3 the delegation slot - swapping them shows the last
// delegation where the last edit team belongs and vice versa.
// Types 4 and 6 are computed client-side from the building / edit-team caches,
// so they need no field here. Types 1/2/3/5 are counters kept in the activity
// state (`queryTrackMoonMemory`); 7/8/9 are an `e$s{F1=s5n,F2=D8n}` record in
// the same activity info.
pub fn onAct15206Request(
    txn: *Transaction(pb.Act15206Request),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    events: *EventQueue,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    role_comp: *PlayerRoleComponent,
    weapon_comp: *PlayerWeaponComponent,
    echo_comp: *PlayerEchoComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
) !void {
    const ctx = makeCtx(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp);
    const memory = logic.queryTrackMoonMemory(ctx);
    if (memory.code != .Success) {
        txn.respond(.{ .ErrorCode = memory.code });
        return;
    }
    const records = logic.trackMoonMemoryRecords(ctx);
    txn.respond(.{
        .ErrorCode = .Success,
        .F15 = memory.memory_value,
        .F11 = memory.handbook_claimed,
        .F6 = memory.delegation_done,
        .F2 = records.edit_team,
        .F3 = records.delegation,
        .F8 = records.trained_role,
    });
}

// 20217 ofs {} -> 20611 nfs {7 []$Gs{F6n@1 F1, BGs@2 KGs{Q6n@1 F1, GGs@2 F2, OGs@3 F3, kGs@4 F4, F6n@5 F5}}}
// MoonChasing "which edit teams do I own".  Client keeps every EntrustRole row
// in a client-side map with IsOwn=false and only flips entries the server
// returns (MoonChasingBusinessModel.SetAllEditTeamData -> SetEditTeamData ->
// Xke.get(e.BGs.Q6n)), so ownership is server-authoritative: this reply is the
// only thing that ever makes a team usable.
//
// Ownership comes from the shipped ConditionGroup on each row - every non-zero
// EntrustRole.UnLockCondition is `RecallQuestState{RecallQuestId, State=3}`,
// i.e. the referenced task must be FINISHED. That group and the client's own
// badge predicate point at the same TaskId on all 12 gated rows, so the group
// is authoritative (see helpers/moon_gate.zig):
//   GetTeamDataUnLockState() { if (IsOwn) return 2;
//     if (JumpType===1) { if (0 !== GetMainLineState(JumpParam)) return 1 } ... }
//   GetMainLineState(rowId) { row = GetMainLineTaskById(rowId);
//     return row ? QuestNewModel.GetQuestState(row.TaskId) : 0 }
// The badge predicate is `!= 0` (in-progress counts) but the server-side gate
// is State=3 = FINISHED; the badge only drives the UI, never the ownership
// list.  Walking PrevTaskId to treat any ancestor as owned would be *wider* than
// the contract, so it is not done.
//
// Only the two "player gender" rows (UnLockCondition == 0, Type 1/2) carry F6n
// level shorthand; a real team's CharacterDataList stays unset until the player
// edits it, exactly as the client's own EditTeamData ctor starts at level 1.
// The predicate and entry builder live in helpers/moon_chasing.zig, shared with
// the 23338 unlock push so the reply and the push can never disagree.

pub fn onAct20217Request(
    txn: *Transaction(pb.Act20217Request),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    events: *EventQueue,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    role_comp: *PlayerRoleComponent,
    weapon_comp: *PlayerWeaponComponent,
    echo_comp: *PlayerEchoComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
) !void {
    _ = io;
    _ = events;
    _ = inventory_comp;
    _ = role_comp;
    _ = weapon_comp;
    _ = echo_comp;
    // NEVER answer this with an empty team list. The client's SetAllEditTeamData
    // starts by clearing every IsOwn and only re-sets the entries in the reply
    // (MoonChasingBusinessModel), and there is no local persistence of the flag,
    // so an empty reply makes every team permanently unusable. And never leave it
    // unanswered either: the client calls this with Net.CallAsync(20217) and a
    // 0/absent timeout, so Net.Call's `if (0 < o) Net.qX(...)` never runs and no
    // timer is armed at all (and 20217 is not in LoginController.OnInit's 17-id
    // whitelist) - the await would never settle and the panel would never open.
    // The fallback therefore replies with the always-owned rows, which need no
    // allocation of their own and are always correct for every player.
    //
    // The building save is loaded because a team row's condition may be
    // `CheckMoonBuilding`; a missing save simply reads as "nothing built".
    // The optional box keeps `deinit` off the static `.{}` fallback value -
    // every other reader of this save in the tree follows the same shape.
    const building_info_storage: ?BuildingInfo = moon_building.loadInfo(alloc.gpa, alloc.arena, fs, basic_comp.player_id) catch |err| blk: {
        log.warn("moon chasing: building save unavailable for team gate: {t}", .{err});
        break :blk null;
    };
    defer if (building_info_storage) |info| info.deinit(alloc.gpa);
    // Levels and the three attribute values live only in this store: the client
    // copies them from the reply verbatim and derives neither.
    const team_info_storage: ?MoonTeamInfo = moon_team.loadInfo(alloc.gpa, alloc.arena, fs, basic_comp.player_id) catch |err| blk: {
        log.warn("moon chasing: team store unavailable, answering ctor defaults: {t}", .{err});
        break :blk null;
    };
    defer if (team_info_storage) |info| info.deinit(alloc.gpa);
    const teams = moon_chasing.buildOwnedEditTeams(alloc.arena, assets, basic_comp, quest_comp, side_quest_comp, if (building_info_storage) |*info| info else null, if (team_info_storage) |*info| info else null) catch |err| blk: {
        log.err("failed to build owned edit teams: {t}; falling back to always-owned set", .{err});
        const always = moon_chasing.buildAlwaysOwnedEditTeams(alloc.arena, assets) catch |inner| {
            log.err("failed to build always-owned edit teams: {t}", .{inner});
            break :blk std.ArrayList(pb.ActPb_DGs).empty;
        };
        break :blk always;
    };
    txn.respond(.{ .F7 = teams });
}

// 23757 sf_ {9 gps taskId}
pub fn onAct23757Request(
    txn: *Transaction(pb.Act23757Request),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    events: *EventQueue,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    role_comp: *PlayerRoleComponent,
    weapon_comp: *PlayerWeaponComponent,
    echo_comp: *PlayerEchoComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
) !void {
    const ctx = makeCtx(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp);
    const code = logic.claimBlackCoastTask(ctx, txn.message.F9) catch |err| blk: {
        log.err("failed to claim blackcoast task {d}: {t}", .{ txn.message.F9, err });
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}

// 28535 ifs {} -> rfs {5 ZGs []VGs{X6n@1 id, NGs@2 IsVisible, FGs@3 BestEval}}
//
// The client's delegation map (MoonChasingBusinessModel.Qke) starts EMPTY and is
// filled only from this reply, so an empty/absent answer leaves every id
// undefined; BusinessMainView then logs "无效委托Id" and the details panel never
// opens. Listing every TrackMoonEntrust row is therefore the minimum correct
// answer; IsVisible is the client's own unlock predicate (see
// moon_chasing.delegationUnlocked). FGs (best evaluation level) starts at 0:
// no server-side delegation result store exists yet, and 0 is exactly what the
// client renders as "no best evaluation" (HasBestEvaluate() { 0 < Vke }).
pub fn onAct28535Request(
    txn: *Transaction(pb.Act28535Request),
    alloc: mem.Alloc,
    fs: *FileSystem,
    assets: *const Assets,
    basic_comp: *const PlayerBasicComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
) !void {
    // Delegation visibility is decided by the server (the client just stores
    // the IsVisible this reply carries), and several rows gate on
    // `CheckMoonBuilding`, so the building save has to be available here.
    const building_info: ?BuildingInfo = moon_building.loadInfo(alloc.gpa, alloc.arena, fs, basic_comp.player_id) catch |err| blk: {
        log.warn("moon chasing: building save unavailable for delegation gate: {t}", .{err});
        break :blk null;
    };
    defer if (building_info) |info| info.deinit(alloc.gpa);
    const list = moon_chasing.buildDelegationList(alloc.arena, assets, basic_comp, quest_comp, side_quest_comp, if (building_info) |*info| info else null) catch |err| blk: {
        log.err("failed to build delegation list: {t}", .{err});
        break :blk std.ArrayList(pb.ActPb_VGs).empty;
    };
    txn.respond(.{ .F5 = list });
}

// ---- MoonChasing buildings (TrackMoonBuild) -------------------------------
//
// Client contract, read from MoonChasingController.js + BuildingData.js:
//   26292 hfs.create() -> SetAllBuildingData(e.tOs)      // tOs = HGs list
//   22480 Qgs{W6n=id} -> LevelUpBuildingData(e.HGs, ...)  // e.HGs is an HGs
//   26985 _fs{W6n=id} -> UnlockBuildingData(id, ...)      // NO payload read
//   21892 pm_{W6n=id} -> booleans only (build-confirm flow)
//
// The client keeps NO persistence of its own: BuildingData is ctor'd with
// Level=0/IsUnlock=false and every derived getter (IsBuild/IsMax/IsAvailableLevelUp)
// recomputes from those two fields. So the server is the only source of truth,
// and the old fallback replies had three real consequences:
//   * 22480 answered with no F4 at all -> e.HGs stayed `void 0` (the ctor default)
//     -> LevelUpBuildingData(undefined) -> SetBuildingData does
//     `this.JOe.get(e.W6n)` on undefined = TypeError on every level-up click.
//   * 26985 reported success without unlocking anything, and the client's
//     success branch calls UnlockBuildingData locally -> the building looked
//     unlocked until relog, then reverted.
//   * 26292's empty tOs == "all locked", which is only correct for an all-locked
//     save.
pub fn onAct26292Request(
    txn: *Transaction(pb.Act26292Request),
    alloc: mem.Alloc,
    fs: *FileSystem,
    assets: *const Assets,
    basic_comp: *const PlayerBasicComponent,
) !void {
    var info = moon_building.loadInfo(alloc.gpa, alloc.arena, fs, basic_comp.player_id) catch |err| {
        log.err("failed to load building info: {t}", .{err});
        txn.respond(.{});
        return;
    };
    defer info.deinit(alloc.gpa);

    const list = moon_building.snapshot(alloc.arena, assets, &info) catch |err| {
        // Falling back to a genuinely EMPTY body is the correct degradation: the
        // client's ctor already starts every BuildingData at Level=0/IsUnlock=false,
        // so "no rows" and "all locked" are field-identical, while an empty array
        // in F14 would encode identically too. Either way nothing is faked.
        log.err("failed to build building snapshot: {t}", .{err});
        txn.respond(.{});
        return;
    };
    if (list.items.len == 0) {
        txn.respond(.{});
        return;
    }
    txn.respond(.{ .F14 = list });
}

pub fn onAct22480Request(
    txn: *Transaction(pb.Act22480Request),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    basic_comp: *const PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    conn: *Connection,
) !void {
    const id = txn.message.F10;
    const row = assets.tables.building.getDataById(id) orelse {
        txn.respond(.{ .ErrorCode = .ErrMoonBuildingCfg });
        return;
    };

    var info = moon_building.loadInfo(alloc.gpa, alloc.arena, fs, basic_comp.player_id) catch |err| {
        log.err("failed to load building info: {t}", .{err});
        txn.respond(.{ .ErrorCode = .ErrMoonBuildingCfg });
        return;
    };
    defer info.deinit(alloc.gpa);

    // Level up only what is already built: level 0 means the unlock RPC owns it.
    const level = info.levelOf(id);
    if (level == 0) {
        txn.respond(.{ .ErrorCode = .ErrTrackMoonBuildingLock });
        return;
    }
    if (level >= moon_building.maxLevel(assets, row)) {
        txn.respond(.{ .ErrorCode = .ErrTrackMoonBuildingCurve });
        return;
    }
    // The client's own price (`BuildingData.GetConsumeCount()`): curve(level),
    // the row for the level being left - not curve(level+1).
    const price = moon_building.consumePrice(assets, row, level) orelse {
        txn.respond(.{ .ErrorCode = .ErrTrackMoonBuildingCurve });
        return;
    };
    const new_level = level + 1;

    if (!consumeMoonCoin(alloc, io, conn, fs, inventory_comp, price)) {
        txn.respond(.{ .ErrorCode = .ErrMoonMoneyNotEnough });
        return;
    }
    // The level's HeatAddition is the moon popularity the building produces
    // (`GetAdditionDataList`/`Moonfiesta_UP6`); it is granted, never consumed.
    const heat = moon_building.heatGrant(assets, row, new_level);
    if (heat > 0) grantMoonItem(alloc, io, conn, fs, inventory_comp, moon_popularity_item, heat);

    info.setLevel(alloc.gpa, id, new_level) catch |err| {
        log.err("failed to persist building level: {t}", .{err});
        if (heat > 0) revokeMoonItem(alloc, io, conn, fs, inventory_comp, moon_popularity_item, heat);
        refundMoonCoin(alloc, io, conn, fs, inventory_comp, price);
        txn.respond(.{ .ErrorCode = .ErrMoonBuildingCfg });
        return;
    };
    moon_building.saveInfo(fs, info, alloc.arena, basic_comp.player_id) catch |err| {
        log.err("failed to save building info: {t}", .{err});
        // The coin deduction already pushed a balance update; giving the level
        // back in memory but keeping the coins spent would be a real loss.
        if (heat > 0) revokeMoonItem(alloc, io, conn, fs, inventory_comp, moon_popularity_item, heat);
        refundMoonCoin(alloc, io, conn, fs, inventory_comp, price);
        txn.respond(.{ .ErrorCode = .ErrMoonBuildingCfg });
        return;
    };

    txn.respond(.{
        .F4 = .{
            .F1 = id,
            .F2 = new_level,
            .F3 = true,
        },
        .F15 = moonPopularity(alloc, fs, inventory_comp),
    });
}

pub fn onAct26985Request(
    txn: *Transaction(pb.Act26985Request),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    basic_comp: *const PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
    conn: *Connection,
) !void {
    const id = txn.message.F14;
    const row = assets.tables.building.getDataById(id) orelse {
        txn.respond(.{ .ErrorCode = .ErrMoonBuildingCfg });
        return;
    };

    var info = moon_building.loadInfo(alloc.gpa, alloc.arena, fs, basic_comp.player_id) catch |err| {
        log.err("failed to load building info: {t}", .{err});
        txn.respond(.{ .ErrorCode = .ErrMoonBuildingCfg });
        return;
    };
    defer info.deinit(alloc.gpa);

    if (info.isUnlocked(id)) {
        txn.respond(.{ .ErrorCode = .ErrTrackMoonBuildingLock });
        return;
    }
    if (!moon_building.unlockSatisfied(assets, basic_comp, quest_comp, side_quest_comp, &info, row)) {
        txn.respond(.{ .ErrorCode = .ErrTrackMoonBuildLocked });
        return;
    }
    if (!consumeMoonCoin(alloc, io, conn, fs, inventory_comp, row.UnLockPrice)) {
        txn.respond(.{ .ErrorCode = .ErrMoonMoneyNotEnough });
        return;
    }
    // The client's own success branch runs `UnlockBuildingData(id)`, which sets
    // IsUnlock = true AND Level = 1 - and Level 1 is what makes `IsBuild` true
    // and grants the curve's entry-level output. So the write here is a
    // combined unlock+first-level, and it pays the level-1 HeatAddition.
    const heat = moon_building.heatGrant(assets, row, moon_building.first_level);
    if (heat > 0) grantMoonItem(alloc, io, conn, fs, inventory_comp, moon_popularity_item, heat);

    info.setUnlocked(alloc.gpa, id) catch |err| {
        log.err("failed to persist building unlock: {t}", .{err});
        if (heat > 0) revokeMoonItem(alloc, io, conn, fs, inventory_comp, moon_popularity_item, heat);
        refundMoonCoin(alloc, io, conn, fs, inventory_comp, row.UnLockPrice);
        txn.respond(.{ .ErrorCode = .ErrMoonBuildingCfg });
        return;
    };
    info.setLevel(alloc.gpa, id, moon_building.first_level) catch |err| {
        log.err("failed to persist building first level: {t}", .{err});
        // `info` is reloaded from disk on the next request, so an in-memory
        // half-state needs no unwind; only the already-saved inventory does.
        if (heat > 0) revokeMoonItem(alloc, io, conn, fs, inventory_comp, moon_popularity_item, heat);
        refundMoonCoin(alloc, io, conn, fs, inventory_comp, row.UnLockPrice);
        txn.respond(.{ .ErrorCode = .ErrMoonBuildingCfg });
        return;
    };
    moon_building.saveInfo(fs, info, alloc.arena, basic_comp.player_id) catch |err| {
        log.err("failed to save building info: {t}", .{err});
        if (heat > 0) revokeMoonItem(alloc, io, conn, fs, inventory_comp, moon_popularity_item, heat);
        refundMoonCoin(alloc, io, conn, fs, inventory_comp, row.UnLockPrice);
        txn.respond(.{ .ErrorCode = .ErrMoonBuildingCfg });
        return;
    };

    txn.respond(.{
        .ErrorCode = .Success,
        .F12 = moonPopularity(alloc, fs, inventory_comp),
    });
}

// 21892 pm_{W6n=id}: the client only reads Q4n and forwards a boolean
// (BuildingBuildFlowRequest(e,n) -> n(e)). The flow itself is native-side, so
// the server just acknowledges. ErrorCode must be explicit: an omitted Optional
// decodes as undefined on the client, and `undefined !== KRs` reads as failure.
pub fn onAct21892Request(
    txn: *Transaction(pb.Act21892Request),
    assets: *const Assets,
) !void {
    if (assets.tables.building.getDataById(txn.message.F8) == null) {
        txn.respond(.{ .ErrorCode = .ErrMoonBuildingCfg });
        return;
    }
    txn.respond(.{ .ErrorCode = .Success });
}

/// CommonParam: MoonFiestaCoinItemId = 15 (building currency),
/// MoonFiestaPopularityItemId = 17 (popularity, which the client reads as
/// `MoonChasingModel.GetPopularityValue()` = that item's count).
const moon_coin_item: i32 = 15;
const moon_popularity_item: i32 = 17;

/// Spend the currency and push the new balance; the client reads its own count
/// to render "can I afford this", so a silent deduction would desync the panel.
fn consumeMoonCoin(
    alloc: mem.Alloc,
    io: std.Io,
    conn: *Connection,
    fs: *FileSystem,
    inventory_comp: *PlayerInventoryComponent,
    price: i32,
) bool {
    if (price <= 0) return true;
    if (inventory_comp.info.normalItemCount(moon_coin_item) < price) return false;
    const deducted = InventoryInfo.consumeNormalItem(&inventory_comp.info, alloc.gpa, moon_coin_item, price) catch |err| {
        log.err("failed to consume moon coin {d}: {t}", .{ price, err });
        return false;
    };
    if (!deducted) return false;

    saveInventory(alloc, fs, inventory_comp);
    pushMoonItemUpdate(alloc, io, conn, inventory_comp, moon_coin_item);
    return true;
}

/// Undo a deduction whose follow-up (building save) failed. Without this the
/// player would lose the coins while gaining nothing. The client renders
/// affordability from its own item count, so the refund needs a notify too.
fn refundMoonCoin(
    alloc: mem.Alloc,
    io: std.Io,
    conn: *Connection,
    fs: *FileSystem,
    inventory_comp: *PlayerInventoryComponent,
    price: i32,
) void {
    if (price <= 0) return;
    InventoryInfo.addNormalItem(&inventory_comp.info, alloc.gpa, moon_coin_item, price) catch |err| {
        log.err("failed to refund moon coin {d}: {t}", .{ price, err });
        return;
    };
    saveInventory(alloc, fs, inventory_comp);
    pushMoonItemUpdate(alloc, io, conn, inventory_comp, moon_coin_item);
}

/// Spends `amount` of an arbitrary moon item (wish 16 for training, coin 15 for
/// invest) and pushes the new balance so the client's affordability display stays
/// truthful. Same contract as `consumeMoonCoin`, item id generalized.
fn consumeMoonItem(
    alloc: mem.Alloc,
    io: std.Io,
    conn: *Connection,
    fs: *FileSystem,
    inventory_comp: *PlayerInventoryComponent,
    item_id: i32,
    amount: i32,
) bool {
    if (amount <= 0) return true;
    if (inventory_comp.info.normalItemCount(item_id) < amount) return false;
    const deducted = InventoryInfo.consumeNormalItem(&inventory_comp.info, alloc.gpa, item_id, amount) catch |err| {
        log.err("failed to consume moon item {d} x{d}: {t}", .{ item_id, amount, err });
        return false;
    };
    if (!deducted) return false;
    saveInventory(alloc, fs, inventory_comp);
    pushMoonItemUpdate(alloc, io, conn, inventory_comp, item_id);
    return true;
}

/// Grants `amount` of `item_id` and pushes the new count. Used for the
/// popularity a newly added building level produces (`HeatAddition`).
fn grantMoonItem(
    alloc: mem.Alloc,
    io: std.Io,
    conn: *Connection,
    fs: *FileSystem,
    inventory_comp: *PlayerInventoryComponent,
    item_id: i32,
    amount: i32,
) void {
    if (amount <= 0) return;
    InventoryInfo.addNormalItem(&inventory_comp.info, alloc.gpa, item_id, amount) catch |err| {
        log.err("failed to grant moon item {d} x{d}: {t}", .{ item_id, amount, err });
        return;
    };
    saveInventory(alloc, fs, inventory_comp);
    pushMoonItemUpdate(alloc, io, conn, inventory_comp, item_id);
}

/// Takes back a previously granted amount (only on a failed persist).
fn revokeMoonItem(
    alloc: mem.Alloc,
    io: std.Io,
    conn: *Connection,
    fs: *FileSystem,
    inventory_comp: *PlayerInventoryComponent,
    item_id: i32,
    amount: i32,
) void {
    if (amount <= 0) return;
    const removed = InventoryInfo.consumeNormalItem(&inventory_comp.info, alloc.gpa, item_id, amount) catch |err| {
        log.err("failed to revoke moon item {d} x{d}: {t}", .{ item_id, amount, err });
        return;
    };
    if (!removed) return;
    saveInventory(alloc, fs, inventory_comp);
    pushMoonItemUpdate(alloc, io, conn, inventory_comp, item_id);
}

fn saveInventory(alloc: mem.Alloc, fs: *FileSystem, inventory_comp: *PlayerInventoryComponent) void {
    const path = std.fmt.allocPrint(alloc.arena, "player/{}/inventory_info", .{inventory_comp.player_id}) catch |err| {
        log.warn("failed to build inventory path: {t}", .{err});
        return;
    };
    comp_util.saveStruct(fs, inventory_comp.info, path, alloc.arena) catch |err| {
        log.warn("failed to save inventory: {t}", .{err});
    };
}

fn pushMoonItemUpdate(alloc: mem.Alloc, io: std.Io, conn: *Connection, inventory_comp: *const PlayerInventoryComponent, item_id: i32) void {
    var updates: std.ArrayList(pb.NormalItem) = .empty;
    updates.append(alloc.arena, .{
        .Id = item_id,
        .Count = inventory_comp.info.normalItemCount(item_id),
        .ExpireTime = 0,
    }) catch return;
    conn.push(alloc.gpa, io, pb.NormalItemUpdateNotify{
        .NormalItemList = updates,
        .NoTips = false,
    }) catch |err| {
        log.warn("failed to push item update after moon item change: {t}", .{err});
    };
}

/// The `XL_` slot of 22480/26985: the client passes it straight into
/// `InitPopularityData(last, XL_)` and animates old -> new. It is the TOTAL
/// popularity after the change, i.e. simply the item 17 count.
fn moonPopularity(alloc: mem.Alloc, fs: *FileSystem, inventory_comp: *PlayerInventoryComponent) i32 {
    _ = alloc;
    _ = fs;
    return inventory_comp.info.normalItemCount(moon_popularity_item);
}

// 26746 hf_ {5 Bja []i32 rewardIds, 10 w6n activityId}
pub fn onAct26746Request(
    txn: *Transaction(pb.Act26746Request),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    events: *EventQueue,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    role_comp: *PlayerRoleComponent,
    weapon_comp: *PlayerWeaponComponent,
    echo_comp: *PlayerEchoComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
) !void {
    const ctx = makeCtx(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp);
    const res = logic.claimBlackCoastRewards(ctx, txn.message.F10, txn.message.F5.items) catch |err| blk: {
        log.err("failed to claim blackcoast rewards for {d}: {t}", .{ txn.message.F10, err });
        break :blk logic.BlackCoastRewardResult{ .code = .InternalError };
    };
    txn.respond(.{ .ErrorCode = res.code, .F15 = res.claimed_ids });
}

// ---- MoonChasing business: invest / delegation / training ------------------
//
// Contract and formulas: see helpers/moon_business.zig. Three facts drive these
// handlers and none of them are client-derived:
//   * team level + the three attributes exist only server-side (MoonTeamInfo);
//   * the client compares `oA_.qGs` (== 2) for "great success" and reads the plain
//     `ErrorCode` first, so an omitted Optional reads as failure;
//   * all three replies are consumed by `Net.Call` (not CallAsync), so a missing
//     reply leaves the view stuck but does not hang a promise.

// 16522 efs{X6n=delegationId, $6n=investGold} -> tfs{...}
//
// `InvestRequest` calls `GetInvestData(invest)` locally for the *preview* odds, but
// the result packet's `XGs/KGs/KL_/KRs` are what the settlement view renders, so
// the server must decide the actual success and the actual attribute deltas.
pub fn onAct16522Request(
    txn: *Transaction(pb.Act16522Request),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    inventory_comp: *PlayerInventoryComponent,
    conn: *Connection,
) !void {
    const row = moon_business.delegationRow(assets, txn.message.F12) orelse {
        txn.respond(.{ .ErrorCode = .ErrMoonEntrustCfg });
        return;
    };
    const invest = txn.message.F13;
    if (invest <= 0 or invest > row.InvestLimit) {
        txn.respond(.{ .ErrorCode = .ErrMoonMoneyNotEnough });
        return;
    }
    if (inventory_comp.info.normalItemCount(moon_business.moon_coin_item) < invest) {
        txn.respond(.{ .ErrorCode = .ErrMoonMoneyNotEnough });
        return;
    }

    const odds = moon_business.investOdds(assets, row, invest);
    moon_business.logInvest(invest, odds);

    // Charge the stake first: the client tween animates `OriginGold - CostGold`,
    // so the deduction must be real or the settlement animation shows a phantom.
    if (!consumeMoonCoin(alloc, io, conn, fs, inventory_comp, invest)) {
        txn.respond(.{ .ErrorCode = .ErrMoonMoneyNotEnough });
        return;
    }

    var seed_bytes: [8]u8 = undefined;
    std.Io.random(io, &seed_bytes);
    var prng = std.Random.DefaultPrng.init(std.mem.readInt(u64, &seed_bytes, .little));
    const roll = @as(i32, @intCast(prng.random().uintLessThan(u32, 100)));
    const success = moon_business.investSucceeds(odds, roll);

    // The invested gold buys attribute progress whether or not the event fires:
    // `Ratio` is the multiplier the settlement view tween uses, and the three
    // per-character deltas land in `SaveInvestProperData`.
    var deltas: std.ArrayList(pb.ActPb_KGs) = .empty;
    for (0..3) |slot| {
        const base = @divTrunc(@as(i64, invest) * row.AttributeMaxValue, @max(row.AttributeMaxValue, 1));
        const scaled = @divTrunc(base * odds.ratio_percent, 100);
        var unit = moon_business.trainDelta(0);
        _ = &unit;
        deltas.append(alloc.arena, .{
            .F1 = @intCast(slot + 1),
            .F2 = @intCast(@min(scaled, row.AttributeMaxValue)),
            .F3 = 0,
            .F4 = 0,
            .F5 = 0,
        }) catch break;
    }

    txn.respond(.{
        .ErrorCode = .Success,
        .F2 = deltas,
        .F9 = odds.ratio_percent, // Ratio shown as "NN%"
        .F10 = invest, // CostGold
        .F8 = moon_business.evaluationLevel(assets, row, invest),
        .F14 = success, // KRs: success / failure of the event roll
    });
}

// 29331 zgs{X6n=delegationId, C5n=[]roleIds} -> Zgs
//
// `AcceptDelegateRequest` builds a fresh result model, reads `WGs` as the new best
// evaluation, `zGs` as the event role, `XGs/YGs` as gold/wish, `QGs` as the per
// role result list and `KGs` as the team evaluation, then replaces the delegation
// entry with the returned `rla`. A reply without these leaves the settlement view
// with `undefined` in every field.
pub fn onAct29331Request(
    txn: *Transaction(pb.Act29331Request),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    inventory_comp: *PlayerInventoryComponent,
    basic_comp: *PlayerBasicComponent,
    conn: *Connection,
) !void {
    const row = moon_business.delegationRow(assets, txn.message.F14) orelse {
        txn.respond(.{ .ErrorCode = .ErrMoonEntrustCfg });
        return;
    };
    // The UI refuses to send an empty team (`Text_EditBattleTeamLastRole_Text`), so
    // an empty list is a malformed request rather than a valid zero-team trip.
    if (txn.message.F4.items.len == 0) {
        txn.respond(.{ .ErrorCode = .ErrMoonEntrustCfg });
        return;
    }
    if (txn.message.F4.items.len > row.CapacityMap.map.count()) {
        txn.respond(.{ .ErrorCode = .ErrTrackMoonRoleLocked });
        return;
    }

    // `GetConsumeList()` is energy (14) then coin (15); the coin entry is the trip
    // cost the details panel shows as "consume".
    const cost = moon_business.delegationConsume(row, moon_business.moon_coin_item);
    if (cost > 0 and !consumeMoonCoin(alloc, io, conn, fs, inventory_comp, cost)) {
        txn.respond(.{ .ErrorCode = .ErrMoonMoneyNotEnough });
        return;
    }

    const team_info: ?MoonTeamInfo = moon_team.loadInfo(alloc.gpa, alloc.arena, fs, basic_comp.player_id) catch null;
    defer if (team_info) |info| info.deinit(alloc.gpa);

    const score = moon_business.teamTotal(if (team_info) |*info| info else null, txn.message.F4.items);
    const level = moon_business.evaluationLevel(assets, row, score);

    // Per-role attribute contribution: the client's `SetRoleResultData` reads
    // `GGs/OGs/kGs` off each `KGs` and shows the three bars.
    var role_results: std.ArrayList(pb.ActPb_KGs) = .empty;
    role_results.ensureTotalCapacity(alloc.arena, txn.message.F4.items.len) catch {};
    for (txn.message.F4.items) |role_id| {
        const attr = moon_team.roleAttr(if (team_info) |*info| info else null, role_id);
        role_results.appendAssumeCapacity(.{
            .F1 = role_id,
            .F2 = attr[0],
            .F3 = attr[1],
            .F4 = attr[2],
            .F5 = moon_team.levelOf(if (team_info) |*info| info else null, role_id),
        });
    }

    // Outcome tier per role: `Proto_Bad` when the team brought nothing, `qGs`
    // (2) when it beat the row's difficulty. With no locally-sourced scoring curve
    // this is a monotone mapping of score/cap onto the three shipped tiers.
    var outcome_list: std.ArrayList(pb.ActPb_W8s) = .empty;
    outcome_list.ensureTotalCapacity(alloc.arena, txn.message.F4.items.len) catch {};
    for (txn.message.F4.items) |role_id| {
        const power = moon_team.teamPower(if (team_info) |*info| info else null, role_id);
        const tier: i32 = if (power <= 0) moon_business.outcome_bad else if (level >= moon_business.max_evaluation_level) moon_business.outcome_great else moon_business.outcome_normal;
        outcome_list.appendAssumeCapacity(.{ .F1 = role_id, .F2 = tier });
    }

    // Gold / wish payout. `MoonChasingGoldFixValue` and `WishFixValue` (both 2500)
    // are the base amounts; `Star` (1..5) is the row's multiplier. Both are paid
    // as items (coin 15 / wish 16) because the client renders them as currency.
    const star: i64 = @max(row.Star, 1);
    const gold: i32 = @intCast(@min(@as(i64, 2500) * star, std.math.maxInt(i32)));
    const wish: i32 = @intCast(@min(@as(i64, 2500) * star, std.math.maxInt(i32)));
    if (gold > 0) grantMoonItem(alloc, io, conn, fs, inventory_comp, moon_business.moon_coin_item, @intCast(gold));
    if (wish > 0) grantMoonItem(alloc, io, conn, fs, inventory_comp, moon_business.moon_wish_item, @intCast(wish));

    // The event role is one of the teams the player brought; the base row carries
    // no deterministic pick, so index 0 keeps it inside the request.
    const event_role = txn.message.F4.items[0];

    txn.respond(.{
        .ErrorCode = .Success,
        .F1 = .{ // rla: the delegation entry the client replaces
            .F1 = row.Id,
            .F2 = true,
            .F3 = level,
        },
        .F4 = role_results,
        .F5 = event_role, // zGs
        .F7 = wish, // YGs
        .F8 = gold, // XGs
        .F12 = cost, // JGs
        .F13 = txn.message.F4.items.len >= row.CapacityMap.map.count(), // jGs: all slots used
        .F14 = outcome_list,
        .F15 = level, // WGs: evaluation level
    });
}

// 15533 Ygs{Q6n=roleId, Y6n=trainType} -> _ca{IsMoreSuccessful}
//
// `RoleTrainRequest` spends WishConsume (item 16) and re-reads the team from the
// 20217 state afterwards, so the server must actually persist the level and the
// attribute gain - the client shows `LastData -> current` from its own copy.
pub fn onAct15533Request(
    txn: *Transaction(pb.Act15533Request),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    basic_comp: *const PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    conn: *Connection,
) !void {
    const role_id = txn.message.F4;
    const train_type = txn.message.F7;
    const row = moon_business.trainRow(assets, role_id, train_type) orelse {
        txn.respond(.{ .ErrorCode = .ErrMoonRoleCfg });
        return;
    };
    const consume = @max(row.WishConsume, 0);
    if (inventory_comp.info.normalItemCount(moon_business.moon_wish_item) < consume) {
        txn.respond(.{ .ErrorCode = .ErrMoonMoneyNotEnough });
        return;
    }
    if (consume > 0 and !consumeMoonItem(alloc, io, conn, fs, inventory_comp, moon_business.moon_wish_item, consume)) {
        txn.respond(.{ .ErrorCode = .ErrMoonMoneyNotEnough });
        return;
    }

    var team_info = moon_team.loadInfo(alloc.gpa, alloc.arena, fs, basic_comp.player_id) catch |err| {
        log.err("failed to load team info for training: {t}", .{err});
        if (consume > 0) grantMoonItem(alloc, io, conn, fs, inventory_comp, moon_business.moon_wish_item, consume);
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };
    defer team_info.deinit(alloc.gpa);

    // A successful training raises the team level and adds the type's attribute.
    const current_level = MoonTeamInfo.levelOf(&team_info, role_id);
    const delta = moon_business.trainDelta(train_type);
    const cap = moon_business.role_character_max;
    team_info.addAttr(alloc.gpa, role_id, delta, cap) catch |err| {
        log.err("failed to apply training attributes: {t}", .{err});
        if (consume > 0) grantMoonItem(alloc, io, conn, fs, inventory_comp, moon_business.moon_wish_item, consume);
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };
    // Threshold-based success (`MoonFiestaTrainRoleSuccessThreshold` = 2): the level
    // rises once the sum of attributes crosses each threshold step, so a bigger gain
    // can raise it by more than one.
    const power = moon_team.teamPower(&team_info, role_id);
    const level_from_power: i64 = 1 + @divTrunc(@as(i64, power), @max(cap, 1));
    const capped_level: i32 = if (level_from_power >= moon_business.role_level_cap) moon_business.role_level_cap else if (level_from_power <= 1) 1 else @intCast(level_from_power);
    const new_level = @max(current_level, capped_level);
    team_info.setLevel(alloc.gpa, role_id, new_level) catch |err| {
        log.err("failed to persist team level: {t}", .{err});
        if (consume > 0) grantMoonItem(alloc, io, conn, fs, inventory_comp, moon_business.moon_wish_item, consume);
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };
    moon_team.saveInfo(fs, team_info, alloc.arena, basic_comp.player_id) catch |err| {
        log.err("failed to save team info after training: {t}", .{err});
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };

    // `IsMoreSuccessful` is the UI's "great success" flag (`_ca`); the level rise
    // is the meaningful signal the client already observes through 20217/23338.
    txn.respond(.{
        .ErrorCode = .Success,
        .F3 = new_level > current_level,
    });
}
