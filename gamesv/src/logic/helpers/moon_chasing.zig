// MoonChasing (TrackMoonActivity) edit-team ownership.
//
// The client builds its team map purely from config with every entry set to
// IsOwn = false, and only flips entries the server returns:
//
//   SetAllEditTeamData(e) { for (t of this.Xke.values()) t.IsOwn = !1;
//                           for (a of e) this.SetEditTeamData(a) }
//   SetEditTeamData(e)    { t = this.Xke.get(e.BGs.Q6n); t && (t.IsOwn = !0, ...) }
//
// There is no local persistence of that flag (`SaveRoleIdUnlockFlag` only writes
// a red-dot marker), so ownership is server-authoritative: an empty reply
// disables every team permanently. That is why 20217 must answer with the full
// owned set, and why the unlock *moment* is worth pushing (23338).
//
// Ownership itself comes from the shipped ConditionGroup on each row; the client
// predicate quoted below is the *badge* predicate, kept here because it is what
// the player sees and because on all 12 gated rows it resolves to the same
// TaskId the condition group names:
//
//   GetTeamDataUnLockState() { if (IsOwn) return 2;
//     if (JumpType === 1) { if (0 !== GetMainLineState(JumpParam))   return 1 }
//     if (JumpType === 2) { if (0 !== GetBranchLineState(JumpParam)) return 1 }
//     return 0 }
//   GetMainLineState(rowId) { row = GetMainLineTaskById(rowId);
//                             return row ? QuestNewModel.GetQuestState(row.TaskId) : 0 }
//
// So JumpParam is a *row id* in MainLine / BranchLine (not a task id), and the
// badge test is `!= 0` i.e. in-progress counts. The server-side gate is stricter
// (`State=3` = FINISHED) because that is what the condition group actually says.
// Walking PrevTaskId to treat any ancestor as owned would be *wider* than the
// contract, so it is not done.
const std = @import("std");
const pb = @import("proto").pb;
const Assets = @import("../../data/Assets.zig");
const Connection = @import("../../network/Connection.zig");
const PlayerQuestComponent = @import("../component/player/PlayerQuestComponent.zig");
const PlayerSideQuestComponent = @import("../component/player/PlayerSideQuestComponent.zig");
const PlayerBasicComponent = @import("../component/player/PlayerBasicComponent.zig");
const BuildingInfo = @import("../../fs/BuildingInfo.zig");
const MoonTeamInfo = @import("../../fs/MoonTeamInfo.zig");
const moon_team = @import("moon_team.zig");
const moonGate = @import("moon_gate.zig");

const log = std.log.scoped(.moon_chasing);

/// `EntrustRole`'s 12 non-zero `UnLockCondition` rows all resolve to
/// `RecallQuestState{RecallQuestId, State=3}` - the same shipped condition family
/// the Building and TrackMoonEntrust tables use. All three now go through
/// `moon_gate.conditionGate`; the earlier per-table readings had drifted apart,
/// with two of them counting an in-progress task as unlocked.
pub fn editTeamUnlocked(
    assets: *const Assets,
    basic: *const PlayerBasicComponent,
    main: *const PlayerQuestComponent,
    side: *const PlayerSideQuestComponent,
    building_info: ?*const BuildingInfo,
    row: Assets.DataTables.EntrustRole,
) bool {
    return moonGate.conditionGate(assets, basic, main, side, building_info, row.UnLockCondition);
}

/// One `$Gs{F6n: id, BGs: KGs{...}}` entry per owned team. F6n inside KGs is the
/// team *level* and GGs/OGs/kGs the three stored attributes; both come from
/// MoonTeamInfo, because the client's `SetCharacterDataList` copies them verbatim
/// and never derives them (`EditTeamData.jGi` starts at 1 and nothing else in the
/// client writes it except the server's own reply). A team that was never trained
/// therefore answers 1 / 0,0,0 - the client ctor's exact default.
fn teamEntry(info: ?*const MoonTeamInfo, row: Assets.DataTables.EntrustRole) pb.EntrustRoleInfo {
    return moon_team.teamEntry(info, row);
}

/// Every owned team, in table order. Used by the 20217 reply.
pub fn buildOwnedEditTeams(
    arena: std.mem.Allocator,
    assets: *const Assets,
    basic: *const PlayerBasicComponent,
    main: *const PlayerQuestComponent,
    side: *const PlayerSideQuestComponent,
    building_info: ?*const BuildingInfo,
    team_info: ?*const MoonTeamInfo,
) !std.ArrayList(pb.EntrustRoleInfo) {
    var list: std.ArrayList(pb.EntrustRoleInfo) = .empty;
    // Owned teams are at most one per table row, so one reservation up front
    // makes the appends below effectively infallible.
    try list.ensureTotalCapacity(arena, assets.tables.entrust_role.items.len);
    for (assets.tables.entrust_role.items) |row| {
        if (!editTeamUnlocked(assets, basic, main, side, building_info, row)) continue;
        list.appendAssumeCapacity(teamEntry(team_info, row));
    }
    return list;
}

/// The `UnLockCondition == 0` rows (the two player-gender stand-ins). They need
/// no quest lookup at all, so they are the one thing that can always be built —
/// the 20217 handler's last-resort reply uses them so the client never receives
/// an empty team list.
///
/// Reserve for the WHOLE table, not for the 2 rows that exist today:
/// `appendAssumeCapacity` asserts `len < capacity`, so a hard-coded 2 would turn
/// a future third `UnLockCondition == 0` row into a panic - and a panic on the
/// OOM fallback path is strictly worse than the OOM it exists to absorb. Reserving
/// the whole table costs one allocation of `14 * @sizeOf(EntrustRoleInfo)`.
pub fn buildAlwaysOwnedEditTeams(
    arena: std.mem.Allocator,
    assets: *const Assets,
) !std.ArrayList(pb.EntrustRoleInfo) {
    var list: std.ArrayList(pb.EntrustRoleInfo) = .empty;
    try list.ensureTotalCapacity(arena, assets.tables.entrust_role.items.len);
    for (assets.tables.entrust_role.items) |row| {
        if (row.UnLockCondition != 0) continue;
        list.appendAssumeCapacity(teamEntry(null, row));
    }
    return list;
}

/// Snapshot of currently owned team ids, taken before a quest transition so the
/// post-transition push can send only what just changed.
pub fn collectOwnedIds(
    arena: std.mem.Allocator,
    assets: *const Assets,
    basic: *const PlayerBasicComponent,
    main: *const PlayerQuestComponent,
    side: *const PlayerSideQuestComponent,
    building_info: ?*const BuildingInfo,
) !std.ArrayList(i32) {
    var ids: std.ArrayList(i32) = .empty;
    for (assets.tables.entrust_role.items) |row| {
        if (!editTeamUnlocked(assets, basic, main, side, building_info, row)) continue;
        try ids.append(arena, row.Id);
    }
    return ids;
}

/// Pushes 23338 for teams that became owned since `before`, i.e. the teams a
/// quest transition just unlocked. Only deltas are pushed: the two
/// UnLockCondition == 0 rows (types 1/2, the player-gender stand-ins) are always
/// owned, so including them would pop the client's unlock dialog on every
/// quest start and finish.
///
/// One message per team, because the client's handler is per-team
/// (`ConditionUnlockEditTeamData(e.rOs.$Gs)` -> SetEditTeamData + rha push +
/// "MoonChasingUnlockRoleView"), and `rOs` holds a single `$Gs`.
///
/// 23338 is a *push*, not a request (client `Net.Register(23338, ...)`; server
/// `Connection.push` never enters `dispatchMessage`), so it needs no handler.
/// Payload `Sfs{rOs@1, iOs@4}` where `iOs` is Proto_TrackMoonRole (1).
pub fn pushUnlockedTeams(
    conn: *Connection,
    gpa: std.mem.Allocator,
    io: std.Io,
    assets: *const Assets,
    basic: *const PlayerBasicComponent,
    main: *const PlayerQuestComponent,
    side: *const PlayerSideQuestComponent,
    building_info: ?*const BuildingInfo,
    team_info: ?*const MoonTeamInfo,
    before: []const i32,
) void {
    // 4.0 carries no Act20217/Act23338 pair. Ownership is not persisted
    // client-side, so a team that unlocks mid-session stays invisible until the
    // player reopens the activity panel - unless it is pushed.
    //
    // The 4.0 equivalent of 3.8's Act23338Notify is
    // `TrackMoonConditionNotify{TrackMoonConditionType, TrackMoonUpdateInfo}`
    // (17113). Its consumer shape is fixed by the client, and the payload is
    // NOT optional: 3.8's handler is
    //
    //   pRn(e) { e.iOs === Proto_TrackMoonRole
    //             ? MoonChasingBusinessModel.ConditionUnlockEditTeamData(e.rOs.$Gs)
    //             : ... }
    //
    // `iOs`/`rOs` are the 4.0 field numbers 14 (`TrackMoonConditionType`) and
    // 11 (`TrackMoonUpdateInfo`); `$Gs` is `EntrustRoleInfo`. `root.zig` drops a
    // null Optional entirely, so sending the type alone delivers `rOs:
    // undefined` and the client throws on `.GS` - a message that is worse than
    // no message. Every newly unlocked team therefore carries its real
    // `EntrustRoleInfo` (the same `teamEntry` the 27096 reply uses).
    var infos: std.ArrayList(pb.EntrustRoleInfo) = .empty;
    for (assets.tables.entrust_role.items) |row| {
        if (!editTeamUnlocked(assets, basic, main, side, building_info, row)) continue;
        if (containsId(before, row.Id)) continue;
        log.info("moon chasing team {d} unlocked by quest transition", .{row.Id});
        infos.append(gpa, teamEntry(team_info, row)) catch return;
    }
    if (infos.items.len == 0) return;
    // One message per team: the client's handler reads a single `$Gs`, and 3.8
    // sent one 23338 per unlock for the same reason.
    for (infos.items) |info| {
        conn.push(gpa, io, pb.TrackMoonConditionNotify{
            .TrackMoonConditionType = .TrackMoonRole,
            .TrackMoonUpdateInfo = .{ .Data = .{ .EntrustRoleInfo = info } },
        }) catch |err| {
            log.warn("failed to push trackmoon role condition: {t}", .{err});
        };
    }
}

fn containsId(ids: []const i32, id: i32) bool {
    for (ids) |v| if (v == id) return true;
    return false;
}

// ---------------------------------------------------------------------------
// 28535: the delegation (委托) list.
//
// The client builds its delegation map ONLY from this reply:
//
//   SetAllDelegationData(e) { for (t of e) this.SetDelegationData(t) }
//   SetDelegationData(e)    { t = new DelegationData(e.X6n, e.FGs, e.NGs);
//                             this.Qke.set(e.X6n, t) }
//
// `Qke` starts EMPTY (unlike the building map, which OnInit pre-fills from
// config), so an empty reply leaves GetDelegationData(id) === undefined for
// every id and BusinessMainView logs "无效委托Id" and never opens the details
// panel.  So the reply must list every TrackMoonEntrust row.
//
// Wire (verified against the generated client codec):
//   rfs{ZGs@5 []VGs}   VGs{X6n@1 id, NGs@2 IsVisible, FGs@3 BestEvaluateLevel}
//
// IsVisible semantics, verbatim from DelegationNonDetailsModule: when TRUE the
// row is clickable and enters the delegate flow; when FALSE the click jumps by
// the row's own JumpType/JumpParam ("Moonfiesta_EntrustLock" for JumpType 3).
// That is exactly a visibility unlock, so it is computed with the client's own
// `TrackMoonEntrust` rows gate on either
//   * `UC == 0`                          -> always visible
//   * `RecallQuestState{..., State=3}`   -> the referenced main/branch task is FINISHED
//   * `CheckMoonBuilding{Id, Count}`     -> a building of that id is built
//   * `RecallGetItem{ItemId, Id}`        -> recall-stage item
// The first two are evaluable (the second through the same `condition_eval`
// group path the Building table uses); the last two depend on save state the
// server does not model yet, and `condition_eval` fails closed on unknown
// types, so those rows stay hidden - which is what the client shows for a
// locked row anyway.
pub fn delegationUnlocked(
    assets: *const Assets,
    basic: *const PlayerBasicComponent,
    main: *const PlayerQuestComponent,
    side: *const PlayerSideQuestComponent,
    building_info: ?*const BuildingInfo,
    row: Assets.DataTables.TrackMoonEntrust,
) bool {
    return moonGate.conditionGate(assets, basic, main, side, building_info, row.UnlockCondition);
}

/// Every TrackMoonEntrust row as one `EntrustInfo`, in table order.
/// `HistoryLevel` is the best evaluation the player has ever earned on this
/// delegation; there is no server-side delegation result store yet, so it
/// starts at 0, which the client renders as "no best evaluation".
pub fn buildDelegationList(
    arena: std.mem.Allocator,
    assets: *const Assets,
    basic: *const PlayerBasicComponent,
    main: *const PlayerQuestComponent,
    side: *const PlayerSideQuestComponent,
    building_info: ?*const BuildingInfo,
) !std.ArrayList(pb.EntrustInfo) {
    var list: std.ArrayList(pb.EntrustInfo) = .empty;
    try list.ensureTotalCapacity(arena, assets.tables.track_moon_entrust.items.len);
    for (assets.tables.track_moon_entrust.items) |row| {
        list.appendAssumeCapacity(.{
            .EntrustId = row.Id,
            .IsVisiable = delegationUnlocked(assets, basic, main, side, building_info, row),
            .HistoryLevel = 0,
        });
    }
    return list;
}
