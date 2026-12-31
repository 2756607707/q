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
const simple_activity2 = @import("../../logic/helpers/simple_activity2.zig");
const activity_heavy_h3 = @import("../../logic/helpers/activity_heavy_h3.zig");

const log = std.log.scoped(.rhythm);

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

fn rhythmCtx(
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
    return makeCtx(
        txn,
        alloc,
        io,
        fs,
        assets,
        events,
        basic_comp,
        inventory_comp,
        role_comp,
        weapon_comp,
        echo_comp,
        quest_comp,
        side_quest_comp,
    );
}

fn respondCode(txn: anytype, code: pb.ErrorCode) void {
    txn.respond(.{ .ErrorCode = code });
}

fn respondErrCode(txn: anytype, code: pb.ErrorCode) void {
    txn.respond(.{ .ErrCode = code });
}

pub fn onRhythmSettleRequest(
    txn: *Transaction(pb.RhythmSettleRequest),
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
    const result = activity_heavy_h3.rhythmSettle(ctx, 0, txn.message.SubLevelId, txn.message.Payload) catch |err| blk: {
        log.err("settle failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    if (result != .Success) {
        respondErrCode(txn, result);
        return;
    }
    const best_rank = activity_heavy_h3.rhythmBestRank(ctx, 0, txn.message.SubLevelId);
    const best_score = activity_heavy_h3.rhythmBestScore(ctx, 0, txn.message.SubLevelId);
    var updated: std.ArrayList(pb.RhythmSubLevelPb) = .empty;
    try updated.append(alloc.arena, .{
        .SubLevelId = txn.message.SubLevelId,
        .Cleared = true,
        .BestScore = best_score,
        .BestAccuracy = activity_heavy_h3.rhythmBestAccuracy(ctx, 0, txn.message.SubLevelId),
        .BestRank = best_rank,
    });
    try txn.conn.push(alloc.gpa, io, pb.RhythmSubLevelUpdateNotify{ .UpdateSubLevelPb = updated });
    txn.respond(.{
        .ErrCode = pb.ErrorCode.Success,
        .Payload = txn.message.Payload,
        .BestScoreFlag = true,
        .BestScore = best_score,
    });
}

pub fn onRhythmTaskOneKeyRewardRequest(
    txn: *Transaction(pb.RhythmTaskOneKeyRewardRequest),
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
    const code = activity_heavy_h3.rhythmClaimTask(ctx, 0, txn.message.TaskId.items) catch |err| blk: {
        log.err("task claim failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    respondCode(txn, code);
}

pub fn onRhythmChangePartnerRoleRequest(
    txn: *Transaction(pb.RhythmChangePartnerRoleRequest),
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
    const code = activity_heavy_h3.rhythmChangeRole(ctx, 0, txn.message.RhythmRoleId) catch |err| blk: {
        log.err("change role failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    respondCode(txn, code);
}

pub fn onRhythmMainLineInfoRequest(
    txn: *Transaction(pb.RhythmMainLineInfoRequest),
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
    // Main-line rhythm levels have no activity id; they are driven by quests
    // and an empty planet list is exactly what the client expects until then.
    _ = .{ txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp };
    txn.respond(.{ .ErrorCode = pb.ErrorCode.Success, .RhythmMainLinePb = .{} });
}

pub fn onRhythmRankListRequest(
    txn: *Transaction(pb.RhythmRankListRequest),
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
    // No cross-player ranking service exists here; an empty friend list keeps
    // the ranking view functional while SelfData still comes from the self call.
    _ = .{ txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp };
    txn.respond(.{
        .ErrorCode = pb.ErrorCode.Success,
        .FriendData = .empty,
        .SelfData = null,
    });
}

pub fn onRhythmRankListSelfDataRequest(
    txn: *Transaction(pb.RhythmRankListSelfDataRequest),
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
    const activity_id = activity_heavy_h3.resolveActivityId(assets, txn.message.ActivityId, .Rhythm);
    if (activity_id == 0) {
        respondCode(txn, pb.ErrorCode.ErrActivityNotOpenTip);
        return;
    }
    var rows: std.ArrayList(pb.RhythmPlayerRankingSubLevelInfo) = .empty;
    const info = simple_activity2.loadInfo(fs, alloc.arena, basic_comp.player_id);
    for (assets.tables.rhythm_sub_level.items) |sub| {
        const score = activity_heavy_h3.rhythmBestScoreValue(info, activity_id, sub.Id);
        if (score <= 0) continue;
        try rows.append(alloc.arena, .{
            .SubLevelId = sub.Id,
            .RhythmRoleId = activity_heavy_h3.rhythmCurrentRoleValue(info, activity_id),
            .Score = score,
            .Accuracy = activity_heavy_h3.rhythmBestAccuracyValue(info, activity_id, sub.Id),
        });
    }
    _ = ctx;
    txn.respond(.{
        .ErrorCode = pb.ErrorCode.Success,
        .SelfData = .{
            .PlayerId = basic_comp.player_id,
            .Name = "",
            .SubLevelInfo = rows,
        },
    });
}

pub fn onRhythmSetRedDotRequest(
    txn: *Transaction(pb.RhythmSetRedDotRequest),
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
    // Red-dot bookkeeping is local to the client; echoing Success with the
    // incoming state keeps its view in sync without persisting anything.
    _ = .{ alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp };
    txn.respond(.{
        .ErrorCode = pb.ErrorCode.Success,
        .RedDot = txn.message.RedDot,
    });
}
