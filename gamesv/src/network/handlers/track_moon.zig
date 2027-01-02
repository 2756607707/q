const std = @import("std");
const pb = @import("proto").pb;
const mem = @import("../../mem.zig");
const common = @import("common");
const Assets = @import("../../data/Assets.zig");
const Transaction = @import("../handlers.zig").Transaction;
const EventQueue = @import("../../logic/EventQueue.zig");
const PlayerBasicComponent = @import("../../logic/component/player/PlayerBasicComponent.zig");
const PlayerInventoryComponent = @import("../../logic/component/player/PlayerInventoryComponent.zig");
const PlayerRoleComponent = @import("../../logic/component/player/PlayerRoleComponent.zig");
const PlayerWeaponComponent = @import("../../logic/component/player/PlayerWeaponComponent.zig");
const PlayerEchoComponent = @import("../../logic/component/player/PlayerEchoComponent.zig");
const PlayerQuestComponent = @import("../../logic/component/player/PlayerQuestComponent.zig");
const PlayerSideQuestComponent = @import("../../logic/component/player/PlayerSideQuestComponent.zig");
const PlayerDungeonComponent = @import("../../logic/component/player/PlayerDungeonComponent.zig");
const simple_activity2 = @import("../../logic/helpers/simple_activity2.zig");
const mid2 = @import("../../logic/helpers/activity_mid_m2_logic.zig");
const moon_building = @import("../../logic/helpers/moon_building.zig");
const moon_team = @import("../../logic/helpers/moon_team.zig");
const MoonTeamInfo = @import("../../fs/MoonTeamInfo.zig");
const BuildingInfo = @import("../../fs/BuildingInfo.zig");
const moon_gate = @import("../../logic/helpers/moon_gate.zig");
const condition_eval = @import("../../logic/helpers/condition_eval.zig");
const activity_progress = @import("../../logic/helpers/activity_progress.zig");

const log = std.log.scoped(.track_moon);
/// CommonParam.MoonFiestaCoinItemId: the coin the client's own building
/// affordability check (GetCoinValue) reads, so the charge here matches the
/// button state exactly.
const moon_coin_item: i32 = 15;
/// CommonParam.MoonChasingRoleCharacterMax - the client's CharacterData MaxValue.
const moon_role_character_max: i32 = 250;

fn makeCtx(
    txn: anytype,
    alloc: mem.Alloc,
    io: std.Io,
    fs: *common.FileSystem,
    assets: *const Assets,
    events: *EventQueue,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    role_comp: *PlayerRoleComponent,
    weapon_comp: *PlayerWeaponComponent,
    echo_comp: *PlayerEchoComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
) simple_activity2.Ctx {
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

/// Which EntrustRole rows the player may command; the unlock condition is the
/// shipped 1290xxx family the moon gate evaluator already answers.
fn roleAvailable(ctx: simple_activity2.Ctx, row: Assets.DataTables.EntrustRole) bool {
    if (row.UnLockCondition == 0) return true;
    const cond = simple_activity2.buildConditionCtx(
        ctx.assets,
        ctx.basic_comp,
        ctx.inventory_comp,
        ctx.quest_comp,
        ctx.side_quest_comp,
        ctx.echo_comp,
    );
    return mid2.evaluateMoonGate(cond, row.UnLockCondition);
}

fn roleUnlocked(ctx: simple_activity2.Ctx, row: Assets.DataTables.EntrustRole) bool {
    if (row.UnLockCondition <= 0) return true;
    const building = moon_building.readInfo(ctx.alloc.arena, ctx.fs, ctx.player_id);
    return moon_gate.conditionGate(
        ctx.assets,
        ctx.basic_comp,
        ctx.quest_comp,
        ctx.side_quest_comp,
        if (building) |b| &b else null,
        row.UnLockCondition,
    );
}

pub fn onTrackMoonRoleDataRequest(
    txn: *Transaction(pb.TrackMoonRoleDataRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *common.FileSystem,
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
    const team_info = moon_team.loadInfo(alloc.gpa, alloc.arena, fs, basic_comp.player_id) catch MoonTeamInfo{};
    defer moon_team.deinitInfo(team_info, alloc.gpa);
    var infos: std.ArrayList(pb.EntrustRoleInfo) = .empty;
    for (assets.tables.entrust_role.items) |row| {
        if (!roleUnlocked(ctx, row)) continue;
        const level = moon_team.levelOf(&team_info, row.Id);
        const attrs = moon_team.roleAttr(&team_info, row.Id);
        infos.append(alloc.arena, .{
            .Level = level,
            .RoleAttr = .{
                .RoleId = row.Id,
                .PropertyA = attrs[0],
                .PropertyB = attrs[1],
                .PropertyC = attrs[2],
                .Level = level,
            },
        }) catch break;
    }
    txn.respond(.{ .EntrustRoleInfos = infos });
    _ = .{ io, events, role_comp, weapon_comp, echo_comp };
}

pub fn onTrackMoonBuildingDataRequest(
    txn: *Transaction(pb.TrackMoonBuildingDataRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *common.FileSystem,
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
    _ = .{ io, events, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp };
    const info = moon_building.readInfo(alloc.arena, fs, basic_comp.player_id) orelse {
        txn.respond(.{ .BuildingInfos = std.ArrayList(pb.BuildingInfo).empty });
        return;
    };
    var infos: std.ArrayList(pb.BuildingInfo) = .empty;
    for (assets.tables.building.items) |row| {
        const level = info.levelOf(row.Id);
        infos.append(alloc.arena, .{
            .BuildingId = row.Id,
            .Level = level,
            .IsUnlock = info.isUnlocked(row.Id),
        }) catch break;
    }
    txn.respond(.{ .BuildingInfos = infos });
}

pub fn onTrackMoonEntrustDataRequest(
    txn: *Transaction(pb.TrackMoonEntrustDataRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *common.FileSystem,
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
    _ = .{ io, events, inventory_comp, role_comp, weapon_comp, echo_comp };
    const canonical = mid2.trackMoonCanonicalId(assets);
    const info = simple_activity2.loadInfo(fs, alloc.arena, basic_comp.player_id);
    var infos: std.ArrayList(pb.EntrustInfo) = .empty;
    for (assets.tables.track_moon_entrust.items) |row| {
        const done = simple_activity2.isClaimed(info, canonical, mid2.group_trackmoon_delegation_done, row.Id);
        const done_star = clampI32(simple_activity2.getValue(info, canonical, mid2.group_trackmoon_delegation_done, row.Id));
        const visible = entrustVisible(alloc, fs, assets, basic_comp, quest_comp, side_quest_comp, row);
        infos.append(alloc.arena, .{
            .EntrustId = row.Id,
            .IsVisiable = visible,
            .HistoryLevel = if (done) (if (done_star > 0) done_star else 1) else 0,
        }) catch break;
    }
    txn.respond(.{ .EntrustInfos = infos });
}

pub fn onTrackMoonIllustratedRequest(
    txn: *Transaction(pb.TrackMoonIllustratedRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *common.FileSystem,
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
    const canonical = mid2.trackMoonCanonicalId(assets);
    const info = simple_activity2.loadInfo(fs, alloc.arena, basic_comp.player_id);
    var out: std.ArrayList(i32) = .empty;
    for (txn.message.Ids.items) |id| {
        if (assets.tables.track_moon_handbook_reward.getDataById(id) == null) continue;
        if (!simple_activity2.isClaimed(info, canonical, mid2.group_trackmoon_handbook_claimed, id)) continue;
        out.append(alloc.arena, id) catch break;
    }
    txn.respond(.{ .Ids = out });
    _ = .{ alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp };
}

pub fn onTrackMoonTargetRewardRequest(
    txn: *Transaction(pb.TrackMoonTargetRewardRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *common.FileSystem,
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
    const code = mid2.claimTrackMoonTarget(ctx, txn.message.Id) catch |err| blk: {
        log.err("trackmoon target reward failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
    _ = .{ io, events, role_comp, weapon_comp, echo_comp };
}

pub fn onTrackMoonActivityRewardRequest(
    txn: *Transaction(pb.TrackMoonActivityRewardRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *common.FileSystem,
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
    const code = mid2.claimTrackMoonActivityTarget(ctx, txn.message.ActivityId, txn.message.Id) catch |err| blk: {
        log.err("trackmoon activity reward failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
    _ = .{ io, events, role_comp, weapon_comp, echo_comp };
}

pub fn onTrackMoonBuildFlowRequest(
    txn: *Transaction(pb.TrackMoonBuildFlowRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *common.FileSystem,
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
    // 21892 is the "build animation finished" acknowledgement the client sends
    // from BuildingLevelUpView.CloseSelf when IsLevelUp is false — i.e. right
    // after a fresh UnLock (which already charged UnLockPrice and set Level=1).
    // The authoritative charge happens on UnLock(23728)/LevelUp(26805); this
    // flow must NOT charge or raise the level again, or a single unlock would
    // be billed twice (UnLockPrice + curve(1)) and the server level would run
    // ahead of the client. It is therefore a pure, idempotent ack.
    const row = assets.tables.building.getDataById(txn.message.BuildingId) orelse {
        txn.respond(.{ .ErrorCode = pb.ErrorCode.RequestParamError });
        return;
    };
    _ = row;
    txn.respond(.{ .ErrorCode = pb.ErrorCode.Success });
    _ = .{ alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp };
}

/// 16004 RoleTrainRequest{RoleId, TrainType} - the moon shop training
/// (BusinessInteractivePanel calls it with the panel's RoleId and the chosen
/// TrainType; on `GreatSucc` the client opens the shop tips result view).
///
/// The wish currency (item 16, CommonParam.MoonFiestaWishItemId) is charged
/// here because the client itself pre-checks it before sending. The new
/// level/attributes are derived from the role's own EntrustRole.ExPropertyCurve
/// curve and the GrowRatio of the matching TrackMoonEntrust row; every training
/// also records that row's Star on the delegation-done ledger, which is the
/// moon entrust "evaluation" the client shows in the settle view and what
/// CheckMoonEntrust reads (4.0 carries no ActiveDelegate/Invest RPC, so this
/// is the only server-side way a delegation completes).
pub fn onRoleTrainRequest(
    txn: *Transaction(pb.RoleTrainRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *common.FileSystem,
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
    const item_txn = @import("../../logic/helpers/item_txn.zig");
    const file_util = @import("../../fs/file_util.zig");
    _ = .{ io, events, role_comp, weapon_comp, echo_comp };

    const row = assets.tables.entrust_role.getDataById(txn.message.RoleId) orelse {
        txn.respond(.{ .ErrorCode = pb.ErrorCode.ErrTrackMoonRoleLocked });
        return;
    };
    // 12 of the 14 EntrustRole rows carry a UnLockCondition (a
    // RecallQuestState{State:3} group), and onTrackMoonRoleDataRequest already
    // hides those roles from the panel until the task is finished. This handler
    // must enforce the same gate: without it a crafted RoleTrainRequest trains
    // (and charges a wish for) a role the player never unlocked.
    if (!roleUnlocked(makeCtx(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp), row)) {
        txn.respond(.{ .ErrorCode = pb.ErrorCode.ErrTrackMoonRoleLocked });
        return;
    }
    var curve_row: ?Assets.DataTables.RoleDevelopCurve = null;
    for (assets.tables.role_develop_curve.items) |c| {
        if (c.GroupId == row.ExPropertyCurve and c.TrainType == txn.message.TrainType) {
            curve_row = c;
            break;
        }
    }
    const curve = curve_row orelse {
        txn.respond(.{ .ErrorCode = pb.ErrorCode.RequestParamError });
        return;
    };

    var team = moon_team.loadInfo(alloc.gpa, alloc.arena, fs, basic_comp.player_id) catch {
        txn.respond(.{ .ErrorCode = pb.ErrorCode.InternalError });
        return;
    };
    defer moon_team.deinitInfo(team, alloc.gpa);

    // The moon tables expose no per-train attribute increment: the only
    // numeric columns are AttributionSuccRatio{0/1/2} and IdeaSuccMul, whose
    // A-slot column is 0 on all 18 rows. A training therefore advances one
    // attribution on B and C only (the two columns every row ships), and the
    // A-slot targets (Type 1, Count 150/210) stay unreachable until a per-type
    // growth table exists - recorded as a data gap, not faked.
    const target_entrust = trainTargetEntrust(assets, row.ExPropertyCurve) orelse {
        txn.respond(.{ .ErrorCode = pb.ErrorCode.RequestParamError });
        return;
    };
    const delta: [3]i32 = .{ 0, target_entrust.AttributionSuccRatio[1], target_entrust.AttributionSuccRatio[2] };
    // CharacterData's own MaxValue is CommonParam.MoonChasingRoleCharacterMax
    // (250); AttributeMaxValue (200/350) is only the bar scale, so capping at
    // it would let a stat exceed the gauge the client draws.
    const cap: i32 = moon_role_character_max;
    const role_id = entrustStoreKey(row);
    // Level ladder: EntrustRoleLevel (14 roles x 10 rungs, RoleId -> NeedLike)
    // is the official team-level table; favor_level (6 rows, role-favor system)
    // capped training at 6 and made Target 408/409 (Level 10) unreachable.
    const rungs = moonRoleRungs(assets, role_id);
    if (rungs.len == 0) {
        txn.respond(.{ .ErrorCode = pb.ErrorCode.RequestParamError });
        return;
    }
    const cur_level = moon_team.levelOf(&team, role_id);
    if (cur_level >= @as(i32, @intCast(rungs.len))) {
        txn.respond(.{ .ErrorCode = pb.ErrorCode.ErrTrackMoonRoleLocked });
        return;
    }
    // A train always costs a wish and always adds its B/C growth; the rung gate
    // is NOT a pre-condition (a fresh team has 0 like, so a pre-gate would lock
    // every first train at Lv1). Instead the cumulative "like" climbs by this
    // train's growth and only when it reaches the next rung's NeedLike does the
    // team level up. NeedLike is a thousands-scale ladder (1150..30000); the
    // three attrs are capped at 250, so like is tracked separately (Entry.like).
    const growth: i32 = delta[1] + delta[2];
    MoonTeamInfo.addAttr(&team, alloc.gpa, role_id, delta, cap) catch {
        txn.respond(.{ .ErrorCode = pb.ErrorCode.InternalError });
        return;
    };
    MoonTeamInfo.addLike(&team, alloc.gpa, role_id, growth) catch {
        txn.respond(.{ .ErrorCode = pb.ErrorCode.InternalError });
        return;
    };
    var new_level = cur_level;
    // The gate for the next level is rungs[cur_level]; allow it up to the last
    // rung (cur_level+1 <= rungs.len). The earlier strict `<` skipped
    // rungs[len-1], so Level 10 (Target 408/409) was unreachable even with full
    // like.
    if (cur_level + 1 <= @as(i32, @intCast(rungs.len))) {
        const rung = rungs[likeRungIndex(rungs, @intCast(cur_level))];
        if (moon_team.likeOf(&team, role_id) >= rung.NeedLike) {
            new_level = cur_level + 1;
            MoonTeamInfo.setLevel(&team, alloc.gpa, role_id, new_level) catch {
                txn.respond(.{ .ErrorCode = pb.ErrorCode.InternalError });
                return;
            };
        }
    }

    // Training only persists the team (attributes + like + level). It must NOT
    // write the delegation_done ledger: that ledger is now produced solely by
    // AcceptEntrust (29950), and letting a train mark a delegation "done" would
    // either grant an accept reward without a trip or interlock the accept
    // once-guard.
    const team_save: [1]common.FileSystem.Save = .{.{
        .path = try std.fmt.allocPrint(alloc.arena, "player/{d}/moon_team_info", .{basic_comp.player_id}),
        .content = try file_util.serializeZon(alloc.arena, team),
    }};
    var saves: [1]common.FileSystem.Save = .{team_save[0]};

    const wish: i32 = 16;
    const price: i32 = curve.WishConsume;
    var consumes: [1]item_txn.Item = .{.{ .id = wish, .count = if (price > 0) price else 0 }};
    const grants: [0]item_txn.Item = .{};
    _ = item_txn.transact(
        alloc, fs, txn.conn, io, assets,
        inventory_comp, basic_comp,
        consumes[0..], grants[0..], saves[0..],
    ) catch |err| {
        txn.respond(.{ .ErrorCode = if (err == error.ConsumeNotEnough) pb.ErrorCode.ErrMoonMoneyNotEnough else pb.ErrorCode.InternalError });
        return;
    };

    const great = new_level >= 3;
    txn.respond(.{ .ErrorCode = pb.ErrorCode.Success, .GreatSucc = great });

    var props: std.ArrayList(pb.EntrustRoleInfo) = .empty;
    props.append(alloc.arena, moon_team.teamEntry(&team, row)) catch return;
    txn.conn.push(alloc.gpa, io, pb.TrackMoonRolePropChangeNotify{ .RoleProps = props }) catch |err| {
        log.warn("failed to push trackmoon role props: {t}", .{err});
    };
    txn.conn.push(alloc.gpa, io, pb.TrackMoonConditionNotify{ .TrackMoonConditionType = pb.TrackMoonConditionType.TrackMoonRole }) catch |err| {
        log.warn("failed to push trackmoon condition notify: {t}", .{err});
    };
}

/// `RoleId` on the moon tables is a `Type-Id` pair (`"1-2"` = row Type 1,
/// Id 2 = the female stand-in, which is EntrustRole row 2). Both columns live
/// on the same EntrustRole row, so the row itself is the store key.
fn entrustStoreKey(row: Assets.DataTables.EntrustRole) i32 {
    return row.Id;
}

/// 29950 AcceptEntrustRequest{EntrustId, RoleIds} - send a chosen team to a
/// posted delegation. The client keeps NO persistence of the result: every
/// field it renders (evaluation level, per-role attributes, gold/wish, the best
/// level, the event role) is read verbatim from this reply (`DelegationResult
/// Data` built off the response). It also pre-checks the trip cost via
/// `GetConsumeList` (coin item 15), matching the atomic charge below.
///
/// This is the real producer the `CheckPeopleLikeCount`/`CheckMoonEntrust`
/// ledger (`entrust_done`) was missing: completing the delegation writes the
/// row's Star to `group_trackmoon_delegation_done`, so those target groups
/// (TrackMoonTarget 201-211) finally become reachable.
pub fn onAcceptEntrustRequest(
    txn: *Transaction(pb.AcceptEntrustRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *common.FileSystem,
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
    const moon_business = @import("../../logic/helpers/moon_business.zig");
    const item_txn = @import("../../logic/helpers/item_txn.zig");
    const file_util = @import("../../fs/file_util.zig");
    _ = .{ io, events, role_comp, weapon_comp, echo_comp };

    const row = moon_business.delegationRow(assets, txn.message.EntrustId) orelse {
        txn.respond(.{ .ErrorCode = pb.ErrorCode.ErrMoonEntrustCfg });
        return;
    };
    const role_ids = txn.message.RoleIds.items;
    // The UI refuses to send an empty team; a zero-length list is malformed.
    if (role_ids.len == 0) {
        txn.respond(.{ .ErrorCode = pb.ErrorCode.ErrMoonEntrustCfg });
        return;
    }
    if (role_ids.len > moon_business.delegationCapacity(row)) {
        txn.respond(.{ .ErrorCode = pb.ErrorCode.ErrTrackMoonRoleLocked });
        return;
    }
    // Validate every RoleId is a real, unlocked team and dedupe.
    const ctx = makeCtx(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp);
    for (role_ids, 0..) |rid, i| {
        const role = assets.tables.entrust_role.getDataById(rid) orelse {
            txn.respond(.{ .ErrorCode = pb.ErrorCode.ErrMoonRoleCfg });
            return;
        };
        if (!roleUnlocked(ctx, role)) {
            txn.respond(.{ .ErrorCode = pb.ErrorCode.ErrTrackMoonRoleLocked });
            return;
        }
        for (role_ids[0..i]) |prev| {
            if (prev == rid) {
                txn.respond(.{ .ErrorCode = pb.ErrorCode.ErrMoonEntrustCfg });
                return;
            }
        }
    }

    // Visibility gate: an entrust with an UnlockCondition must itself be
    // visible (same check the data panel applies) before it can be accepted.
    if (!entrustVisible(alloc, fs, assets, basic_comp, quest_comp, side_quest_comp, row)) {
        txn.respond(.{ .ErrorCode = pb.ErrorCode.ErrTrackMoonEntrustLocked });
        return;
    }

    const team = moon_team.loadInfo(alloc.gpa, alloc.arena, fs, basic_comp.player_id) catch {
        txn.respond(.{ .ErrorCode = pb.ErrorCode.InternalError });
        return;
    };
    defer moon_team.deinitInfo(team, alloc.gpa);

    // A delegation is a one-shot job: once its row is recorded in the
    // delegation_done ledger, accepting it again is the client re-submitting a
    // completed trip. The reward is paid on FIRST completion only; a repeat
    // accept must not re-grant gold/wish or the zero-cost Star1 rows (Id1
    // Consume{15:0}) would be an infinite money loop for a real client
    // (ReplaceDelegationData keeps the entry visible after completion).
    const canonical = mid2.trackMoonCanonicalId(assets);
    var info = simple_activity2.loadInfo(fs, alloc.arena, basic_comp.player_id);
    const prev_star = clampI32(simple_activity2.getValue(info, canonical, mid2.group_trackmoon_delegation_done, row.Id));
    if (prev_star > 0) {
        txn.respond(.{ .ErrorCode = pb.ErrorCode.ErrTrackMoonEntrustLocked });
        return;
    }

    const score = moon_business.teamTotal(&team, role_ids);
    const level = moon_business.evaluationLevel(assets, row, score);
    const cost = moon_business.delegationConsume(row, moon_business.moon_coin_item);
    const reward = moon_business.delegationReward(assets, row);

    // Per-role attribute snapshot + outcome tier, straight off the stored team.
    var settles: std.ArrayList(pb.RoleProperSettle) = .empty;
    var goods: std.ArrayList(pb.RoleGood) = .empty;
    for (role_ids) |rid| {
        const attr = moon_team.roleAttr(&team, rid);
        settles.append(alloc.arena, .{
            .RoleId = rid,
            .PropertyA = attr[0],
            .PropertyB = attr[1],
            .PropertyC = attr[2],
            .Level = moon_team.levelOf(&team, rid),
        }) catch {
            txn.respond(.{ .ErrorCode = pb.ErrorCode.InternalError });
            return;
        };
        const power = moon_team.teamPower(&team, rid);
        goods.append(alloc.arena, .{
            .RoleId = rid,
            .Result = moon_business.roleSettleResult(power, level),
        }) catch {
            txn.respond(.{ .ErrorCode = pb.ErrorCode.InternalError });
            return;
        };
    }

    // Record the delegation-done ledger + persist the team, atomically with
    // the item charge and reward grant.
    const earned_star = row.Star;
    info = activity_progress.set(alloc.arena, info, canonical, mid2.group_trackmoon_delegation_done, row.Id, earned_star) catch {
        txn.respond(.{ .ErrorCode = pb.ErrorCode.InternalError });
        return;
    };
    const progress_save = activity_progress.prepareSave(alloc.arena, basic_comp.player_id, info) catch {
        txn.respond(.{ .ErrorCode = pb.ErrorCode.InternalError });
        return;
    };
    const team_save: [1]common.FileSystem.Save = .{.{
        .path = try std.fmt.allocPrint(alloc.arena, "player/{d}/moon_team_info", .{basic_comp.player_id}),
        .content = try file_util.serializeZon(alloc.arena, team),
    }};
    var saves: [2]common.FileSystem.Save = .{ progress_save, team_save[0] };

    var consumes: [1]item_txn.Item = .{.{ .id = moon_business.moon_coin_item, .count = if (cost > 0) cost else 0 }};
    var grants: [2]item_txn.Item = .{
        .{ .id = moon_business.moon_coin_item, .count = reward.gold },
        .{ .id = moon_business.moon_wish_item, .count = reward.wish },
    };
    _ = item_txn.transact(
        alloc, fs, txn.conn, io, assets,
        inventory_comp, basic_comp,
        consumes[0..], grants[0..], saves[0..],
    ) catch |err| {
        txn.respond(.{ .ErrorCode = if (err == error.ConsumeNotEnough) pb.ErrorCode.ErrMoonMoneyNotEnough else pb.ErrorCode.InternalError });
        return;
    };

    txn.respond(.{
        .ErrorCode = pb.ErrorCode.Success,
        .TriggerIdea = role_ids.len >= moon_business.delegationCapacity(row),
        .EvaluationLevel = level,
        .RoleProperSettle = settles,
        .RoleGoods = goods,
        .Gold = reward.gold,
        .Wish = reward.wish,
        .Heat = 0,
        .TriggerIdeaRole = role_ids[0],
        .AddEntrust = .{ .EntrustId = row.Id, .IsVisiable = true, .HistoryLevel = earned_star },
    });

    txn.conn.push(alloc.gpa, io, pb.TrackMoonConditionNotify{ .TrackMoonConditionType = pb.TrackMoonConditionType.TrackMoonEntrust }) catch |err| {
        log.warn("failed to push trackmoon entrust condition: {t}", .{err});
    };
}

/// 21909 InvestRequest{EntrustId, Amount} - invest gold into a delegation to
/// improve its evaluation (client `GetInvestData` previews SuccessProbability
/// and Ratio; the server decides the actual roll and result). The invest is
/// charged as coin item 15; the paid gold is returned in `Gold`, the base in
/// `BaseGold`, and `Ratio` informs the client tween.
pub fn onInvestRequest(
    txn: *Transaction(pb.InvestRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *common.FileSystem,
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
    const moon_business = @import("../../logic/helpers/moon_business.zig");
    const item_txn = @import("../../logic/helpers/item_txn.zig");
    _ = .{ events, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp };

    const row = moon_business.delegationRow(assets, txn.message.EntrustId) orelse {
        txn.respond(.{ .ErrorCode = pb.ErrorCode.ErrMoonEntrustCfg });
        return;
    };
    const invest = txn.message.Amount;
    // Amount 0 is the client's "skip invest" path (BusinessTipsInvestModule's
    // Jke calls InvestRequest(id, 0, ...) to open the finish view without
    // stepping the stake); answer it as a free no-op success.
    if (invest < 0) {
        txn.respond(.{ .ErrorCode = pb.ErrorCode.ErrMoonEntrustCfg });
        return;
    }
    if (invest == 0) {
        // Same 3-total invariant as below: send one zero entry so the client's
        // `UseInvestProperData` never reads an undefined total.
        var zero_settle: std.ArrayList(pb.RoleProperSettle) = .empty;
        zero_settle.append(alloc.arena, .{
            .RoleId = txn.message.EntrustId,
            .PropertyA = 0,
            .PropertyB = 0,
            .PropertyC = 0,
            .Level = moon_business.evaluationLevel(assets, row, 0),
        }) catch {
            txn.respond(.{ .ErrorCode = pb.ErrorCode.InternalError });
            return;
        };
        txn.respond(.{
            .ErrorCode = pb.ErrorCode.Success,
            .Gold = 0,
            .BaseGold = 0,
            .Success = true,
            .EvaluationLevel = moon_business.evaluationLevel(assets, row, 0),
            .RoleProperSettle = zero_settle,
            .Heat = 0,
        });
        return;
    }
    if (invest > row.InvestLimit) {
        txn.respond(.{ .ErrorCode = pb.ErrorCode.ErrMoonMoneyNotEnough });
        return;
    }
    if (inventory_comp.info.normalItemCount(moon_business.moon_coin_item) < invest) {
        txn.respond(.{ .ErrorCode = pb.ErrorCode.ErrMoonMoneyNotEnough });
        return;
    }
    // The invest gamble refunds the whole stake on success (Gold=invest), so it
    // is +EV if repeatable. Gate it to a real, completed delegation and allow it
    // once per delegation (the client invests once per accepted trip): require
    // delegation_done set AND the per-row invested bit still clear.
    if (!entrustVisible(alloc, fs, assets, basic_comp, quest_comp, side_quest_comp, row)) {
        txn.respond(.{ .ErrorCode = pb.ErrorCode.ErrTrackMoonEntrustLocked });
        return;
    }
    const canonical = mid2.trackMoonCanonicalId(assets);
    var info = simple_activity2.loadInfo(fs, alloc.arena, basic_comp.player_id);
    const done_star = clampI32(simple_activity2.getValue(info, canonical, mid2.group_trackmoon_delegation_done, row.Id));
    if (done_star <= 0) {
        txn.respond(.{ .ErrorCode = pb.ErrorCode.ErrMoonEntrustNoData });
        return;
    }
    if (simple_activity2.getValue(info, canonical, mid2.group_trackmoon_invested, row.Id) > 0) {
        txn.respond(.{ .ErrorCode = pb.ErrorCode.ErrMoonEntrustCfg });
        return;
    }
    info = activity_progress.set(alloc.arena, info, canonical, mid2.group_trackmoon_invested, row.Id, 1) catch {
        txn.respond(.{ .ErrorCode = pb.ErrorCode.InternalError });
        return;
    };
    const invest_save = activity_progress.prepareSave(alloc.arena, basic_comp.player_id, info) catch {
        txn.respond(.{ .ErrorCode = pb.ErrorCode.InternalError });
        return;
    };

    const odds = moon_business.investOdds(assets, row, invest);
    moon_business.logInvest(invest, odds);

    var seed_bytes: [8]u8 = undefined;
    std.Io.random(fs.io, &seed_bytes);
    var prng = std.Random.DefaultPrng.init(std.mem.readInt(u64, &seed_bytes, .little));
    const roll = @as(i32, @intCast(prng.random().uintLessThan(u32, 100)));
    const success = moon_business.investSucceeds(odds, roll);

    // Charge the stake and settle the payout atomically (with the once-bit save).
    // On success the stake is paid back (Gold = invest); on failure it is lost.
    var consumes: [1]item_txn.Item = .{.{ .id = moon_business.moon_coin_item, .count = invest }};
    var grants_buf: [1]item_txn.Item = undefined;
    const grants: []const item_txn.Item = if (success) blk: {
        grants_buf[0] = .{ .id = moon_business.moon_coin_item, .count = invest };
        break :blk grants_buf[0..1];
    } else grants_buf[0..0];
    const one_save: [1]common.FileSystem.Save = .{invest_save};
    _ = item_txn.transact(
        alloc, fs, txn.conn, io, assets,
        inventory_comp, basic_comp,
        consumes[0..], grants, one_save[0..],
    ) catch |err| {
        txn.respond(.{ .ErrorCode = if (err == error.ConsumeNotEnough) pb.ErrorCode.ErrMoonMoneyNotEnough else pb.ErrorCode.InternalError });
        return;
    };

    // Invest response -> the client's `SaveInvestProperData(e.RoleProperSettle)`
    // sums each entry's PropertyA/B/C into 3 totals and then `UseInvestProperData`
    // indexes those 3 totals; an empty list leaves them `undefined` and the
    // settlement bar crashes. Send one entry carrying the invested attribute
    // progress (the same A/B/C bar the summary draws), zero when skipped.
    var settle_list: std.ArrayList(pb.RoleProperSettle) = .empty;
    settle_list.append(alloc.arena, .{
        .RoleId = txn.message.EntrustId,
        .PropertyA = 0,
        .PropertyB = @intCast(@min(@as(i64, invest), @as(i64, row.AttributeMaxValue))),
        .PropertyC = 0,
        .Level = moon_business.evaluationLevel(assets, row, invest),
    }) catch {
        txn.respond(.{ .ErrorCode = pb.ErrorCode.InternalError });
        return;
    };

    txn.respond(.{
        .ErrorCode = pb.ErrorCode.Success,
        .Gold = if (success) invest else 0,
        .BaseGold = invest,
        .Success = success,
        .EvaluationLevel = moon_business.evaluationLevel(assets, row, invest),
        .RoleProperSettle = settle_list,
        .Heat = 0,
    });
}

/// Whether a delegation row is visible/accept-able for this player (its
/// UnlockCondition evaluates, or there is none). Routes through moon_gate with
/// the building store so the CheckMoonBuilding rows (the shop-stall gates) are
/// not fail-closed by a missing building_info.
fn entrustVisible(
    alloc: mem.Alloc,
    fs: *common.FileSystem,
    assets: *const Assets,
    basic_comp: *const PlayerBasicComponent,
    quest_comp: ?*const PlayerQuestComponent,
    side_quest_comp: ?*const PlayerSideQuestComponent,
    row: Assets.DataTables.TrackMoonEntrust,
) bool {
    if (row.UnlockCondition == 0) return true;
    const building = moon_building.readInfo(alloc.arena, fs, basic_comp.player_id);
    return moon_gate.conditionGate(
        assets,
        basic_comp,
        quest_comp orelse return false,
        side_quest_comp orelse return false,
        if (building) |b| &b else null,
        row.UnlockCondition,
    );
}


/// A character's posting: rows whose EntrustType equals the role's
/// ExPropertyCurve are the entrust a trained role is sent on. Fall back to the
/// lowest-Star row of that type so a curve without an exact match still gets a
/// real row.
/// The EntrustRoleLevel rungs of one team, in Id order (10 rungs each).
/// Returned as a small fixed-step scan over the whole table (14 roles x 10),
/// so no allocation is needed on the request path.
fn moonRoleRungs(assets: *const Assets, role_id: i32) []const Assets.DataTables.EntrustRoleLevel {
    var first: usize = assets.tables.entrust_role_level.items.len;
    var last: usize = 0;
    var found = false;
    for (assets.tables.entrust_role_level.items, 0..) |row, i| {
        if (row.RoleId != role_id) continue;
        found = true;
        if (i < first) first = i;
        if (i + 1 > last) last = i + 1;
    }
    if (!found) return &.{};
    return assets.tables.entrust_role_level.items[first..last];
}

fn likeRungIndex(rungs: []const Assets.DataTables.EntrustRoleLevel, cur_level: i32) usize {
    if (rungs.len == 0) return 0;
    const i = @max(cur_level, 0);
    return @min(@as(usize, @intCast(i)), rungs.len - 1);
}

fn trainTargetEntrust(assets: *const Assets, curve_id: i32) ?Assets.DataTables.TrackMoonEntrust {
    for (assets.tables.track_moon_entrust.items) |row| {
        if (row.EntrustType == curve_id) return row;
    }
    for (assets.tables.track_moon_entrust.items) |row| {
        if (row.JumpType == 3 and row.JumpParam == curve_id) return row;
    }
    return null;
}

pub fn onTrackMoonSettleRequest(
    txn: *Transaction(pb.TrackMoonSettleRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *common.FileSystem,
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
    const canonical = mid2.trackMoonCanonicalId(assets);
    const info = simple_activity2.loadInfo(fs, alloc.arena, basic_comp.player_id);
    var done: i32 = 0;
    var best_id: i32 = 0;
    var best_level: i32 = 0;
    for (assets.tables.track_moon_entrust.items) |row| {
        if (!simple_activity2.isClaimed(info, canonical, mid2.group_trackmoon_delegation_done, row.Id)) continue;
        done += 1;
        // The ledger keeps the star this entrust actually earned; fall back to
        // the row's own Star for older saves written before it did.
        const got = clampI32(simple_activity2.getValue(info, canonical, mid2.group_trackmoon_delegation_done, row.Id));
        const earned: i32 = if (got > 0) got else row.Star;
        if (earned > best_level) { best_level = earned; best_id = row.Id; }
    }
    txn.respond(.{
        .ErrorCode = pb.ErrorCode.Success,
        .EntrustDo = done,
        .EntrustDoMost = if (best_id != 0) pb.SettleInfo{ .Id = best_id, .Num = best_level } else null,
    });
    _ = .{ alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp };
}

/// Popularity the client shows (`MoonChasingModel.GetPopularityValue`) is the
/// count of item 17 (`CommonParam.MoonFiestaPopularityItemId`).
const popularity_item: i32 = 17;

fn popularityOf(inventory_comp: *PlayerInventoryComponent) i32 {
    return clampI32(@as(i64, inventory_comp.info.normalItemCount(popularity_item)));
}

fn clampI32(v: i64) i32 {
    return @intCast(std.math.clamp(v, 0, std.math.maxInt(i32)));
}

/// The client's own building flow: `BuildingUnLockRequest` for the first step
/// (level 0 -> 1, charged `Building.UnLockPrice`) and `BuildingLevelUpRequest`
/// for every later step (charged `curve(L).UpGradePrice`). The coin is item 15,
/// the one the client's own affordability check reads, and each new level
/// grants its `HeatAddition` as popularity (item 17); neither amount is in the
/// request, so both are decided here.
pub fn onBuildingUnLockRequest(
    txn: *Transaction(pb.BuildingUnLockRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *common.FileSystem,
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
    const row = assets.tables.building.getDataById(txn.message.BuildingId) orelse {
        txn.respond(.{ .ErrorCode = pb.ErrorCode.ErrMoonBuildingCfg });
        return;
    };
    var storage = moon_building.loadInfo(alloc.gpa, alloc.arena, fs, basic_comp.player_id) catch {
        txn.respond(.{ .ErrorCode = pb.ErrorCode.InternalError });
        return;
    };
    defer BuildingInfo.deinit(storage, alloc.gpa);
    if (storage.isUnlocked(row.Id)) {
        // Already unlocked: idempotent success. A retried/duplicate UnLock must
        // not surface ErrTrackMoonBuildLocked (that is reserved for a locked
        // row failing its unlock condition) and must never re-charge.
        txn.respond(.{ .ErrorCode = pb.ErrorCode.Success, .PeopleLike = popularityOf(inventory_comp) });
        return;
    }
    if (!moon_building.unlockSatisfied(assets, basic_comp, quest_comp, side_quest_comp, &storage, row)) {
        txn.respond(.{ .ErrorCode = pb.ErrorCode.ErrTrackMoonBuildLocked, .PeopleLike = popularityOf(inventory_comp) });
        return;
    }
    const ctx = makeCtx(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp);
    const item_txn = @import("../../logic/helpers/item_txn.zig");
    const file_util = @import("../../fs/file_util.zig");

    // Everything a purchase does (charge, level/unlock write, HeatAddition
    // popularity grant) must land in ONE atomic writeRewards batch. Splitting
    // them lets a late failure leave the player charged with no building and
    // no popularity; the previous code swallowed that grant error outright.
    storage.setUnlocked(alloc.gpa, row.Id) catch {
        txn.respond(.{ .ErrorCode = pb.ErrorCode.InternalError });
        return;
    };
    storage.setLevel(alloc.gpa, row.Id, moon_building.first_level) catch {
        txn.respond(.{ .ErrorCode = pb.ErrorCode.InternalError });
        return;
    };
    var building_save: [1]common.FileSystem.Save = .{.{ .path = "", .content = &.{} }};
    building_save[0] = .{
        .path = try std.fmt.allocPrint(alloc.arena, "player/{d}/building_info", .{basic_comp.player_id}),
        .content = try file_util.serializeZon(alloc.arena, storage),
    };
    const heat = moon_building.heatGrant(assets, row, moon_building.first_level);
    const price = row.UnLockPrice;
    var consumes: [1]item_txn.Item = .{.{ .id = moon_coin_item, .count = if (price > 0) price else 0 }};
    var grants: [1]item_txn.Item = .{.{ .id = popularity_item, .count = if (heat > 0) heat else 0 }};
    _ = item_txn.transact(
        ctx.alloc, ctx.fs, ctx.conn, ctx.io, ctx.assets,
        ctx.inventory_comp, ctx.basic_comp,
        consumes[0..], grants[0..], building_save[0..],
    ) catch |err| {
        txn.respond(.{ .ErrorCode = if (err == error.ConsumeNotEnough) pb.ErrorCode.ErrMoonMoneyNotEnough else pb.ErrorCode.InternalError, .PeopleLike = popularityOf(inventory_comp) });
        return;
    };
    txn.respond(.{ .ErrorCode = pb.ErrorCode.Success, .PeopleLike = popularityOf(inventory_comp) });
    _ = .{ io, events, role_comp, weapon_comp, echo_comp };
}

pub fn onBuildingLevelUpRequest(
    txn: *Transaction(pb.BuildingLevelUpRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *common.FileSystem,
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
    const row = assets.tables.building.getDataById(txn.message.BuildingId) orelse {
        txn.respond(.{ .ErrorCode = pb.ErrorCode.ErrMoonBuildingCfg });
        return;
    };
    var storage = moon_building.loadInfo(alloc.gpa, alloc.arena, fs, basic_comp.player_id) catch {
        txn.respond(.{ .ErrorCode = pb.ErrorCode.InternalError });
        return;
    };
    defer BuildingInfo.deinit(storage, alloc.gpa);
    const cur = storage.levelOf(row.Id);
    if (!storage.isUnlocked(row.Id) or cur <= 0) {
        txn.respond(.{ .ErrorCode = pb.ErrorCode.ErrTrackMoonBuildLocked, .PeopleLike = popularityOf(inventory_comp) });
        return;
    }
    const max_level = moon_building.maxLevel(assets, row);
    const next = cur + 1;
    if (next > max_level) {
        txn.respond(.{ .ErrorCode = pb.ErrorCode.ErrMoonBuildingCfg, .PeopleLike = popularityOf(inventory_comp) });
        return;
    }
    const ctx = makeCtx(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp);
    const item_txn = @import("../../logic/helpers/item_txn.zig");
    const file_util = @import("../../fs/file_util.zig");
    storage.setLevel(alloc.gpa, row.Id, next) catch {
        txn.respond(.{ .ErrorCode = pb.ErrorCode.InternalError });
        return;
    };
    var building_save: [1]common.FileSystem.Save = .{.{ .path = "", .content = &.{} }};
    building_save[0] = .{
        .path = try std.fmt.allocPrint(alloc.arena, "player/{d}/building_info", .{basic_comp.player_id}),
        .content = try file_util.serializeZon(alloc.arena, storage),
    };
    const heat = moon_building.heatGrant(assets, row, next);
    const price = moon_building.consumePrice(assets, row, cur) orelse 0;
    var consumes: [1]item_txn.Item = .{.{ .id = moon_coin_item, .count = if (price > 0) price else 0 }};
    var grants: [1]item_txn.Item = .{.{ .id = popularity_item, .count = if (heat > 0) heat else 0 }};
    _ = item_txn.transact(
        ctx.alloc, ctx.fs, ctx.conn, ctx.io, ctx.assets,
        ctx.inventory_comp, ctx.basic_comp,
        consumes[0..], grants[0..], building_save[0..],
    ) catch |err| {
        txn.respond(.{ .ErrorCode = if (err == error.ConsumeNotEnough) pb.ErrorCode.ErrMoonMoneyNotEnough else pb.ErrorCode.InternalError, .PeopleLike = popularityOf(inventory_comp) });
        return;
    };
    txn.respond(.{
        .ErrorCode = pb.ErrorCode.Success,
        .BuildingInfo = .{
            .BuildingId = row.Id,
            .Level = storage.levelOf(row.Id),
            .IsUnlock = storage.isUnlocked(row.Id),
        },
        .PeopleLike = popularityOf(inventory_comp),
    });
    _ = .{ io, events, role_comp, weapon_comp, echo_comp };
}

comptime {
    if (!@hasDecl(pb, "TrackMoonRoleDataRequest")) @compileError("TrackMoonRoleDataRequest missing from pb");
    if (!@hasDecl(pb, "TrackMoonBuildingDataRequest")) @compileError("TrackMoonBuildingDataRequest missing from pb");
    if (!@hasDecl(pb, "TrackMoonEntrustDataRequest")) @compileError("TrackMoonEntrustDataRequest missing from pb");
    if (!@hasDecl(pb, "TrackMoonIllustratedRequest")) @compileError("TrackMoonIllustratedRequest missing from pb");
    if (!@hasDecl(pb, "TrackMoonTargetRewardRequest")) @compileError("TrackMoonTargetRewardRequest missing from pb");
    if (!@hasDecl(pb, "TrackMoonActivityRewardRequest")) @compileError("TrackMoonActivityRewardRequest missing from pb");
    if (!@hasDecl(pb, "TrackMoonBuildFlowRequest")) @compileError("TrackMoonBuildFlowRequest missing from pb");
    if (!@hasDecl(pb, "TrackMoonSettleRequest")) @compileError("TrackMoonSettleRequest missing from pb");
    if (!@hasDecl(pb, "AcceptEntrustRequest")) @compileError("AcceptEntrustRequest missing from pb");
    if (!@hasDecl(pb, "AcceptEntrustResponse")) @compileError("AcceptEntrustResponse missing from pb");
    if (!@hasDecl(pb, "InvestRequest")) @compileError("InvestRequest missing from pb");
    if (!@hasDecl(pb, "InvestResponse")) @compileError("InvestResponse missing from pb");
}
