// Minimal responses for client requests the lts port never answered.
// The 3.8 client retries unanswered requests in a tight loop, which blocks
// its world-entry pipeline and floods the connection.
const std = @import("std");
const pb = @import("proto").pb;
const Transaction = @import("../handlers.zig").Transaction;
const mem = @import("../../mem.zig");
const Assets = @import("../../data/Assets.zig");
const PlayerResetComponent = @import("../../logic/component/player/PlayerResetComponent.zig");
const FileSystem = @import("common").FileSystem;

pub fn onValidTimeItemRequest(txn: *Transaction(pb.ValidTimeItemRequest)) !void {
    txn.respond(.{});
}

pub fn onEnergySyncRequest(
    txn: *Transaction(pb.EnergySyncRequest),
    alloc: mem.Alloc,
    assets: *const Assets,
    reset_comp: *PlayerResetComponent,
    fs: *FileSystem,
    io: std.Io,
) !void {
    const realtime_clock: std.Io.Clock = .real;
    const now = realtime_clock.now(io).toSeconds();
    const common_params = assets.tables.common_params;
    if (reset_comp.info.applyEnergyRegen(
        now,
        common_params.renew_energy_timespan,
        common_params.renew_energy_limit,
        common_params.store_energy_timespan,
        common_params.store_energy_limit,
    )) {
        reset_comp.save(fs, alloc.arena) catch |err| {
            std.log.scoped(.energy).err("failed to save reset info: {t}", .{err});
        };
    }

    var sync_info: std.ArrayList(pb.EnergyInfo) = .empty;
    if (txn.message.EnergyTypes.items.len == 0) {
        try sync_info.append(alloc.arena, energyInfo(reset_comp, 5));
        try sync_info.append(alloc.arena, energyInfo(reset_comp, 6));
    } else {
        for (txn.message.EnergyTypes.items) |energy_type| {
            try sync_info.append(alloc.arena, energyInfo(reset_comp, energy_type));
        }
    }

    txn.respond(.{
        .ErrorCode = .Success,
        .SyncInfo = sync_info,
    });
}

fn energyInfo(reset_comp: *const PlayerResetComponent, energy_type: i32) pb.EnergyInfo {
    return .{
        .EnergyCount = if (energy_type == 6) reset_comp.info.waveplate_overflow else reset_comp.info.waveplate,
        .LastRenewEnergyTime = clampTimestamp(if (energy_type == 6)
            reset_comp.info.last_overflow_renew
        else
            reset_comp.info.last_energy_renew),
        .EnergyType = energy_type,
    };
}

fn clampTimestamp(unix_seconds: i64) i32 {
    if (unix_seconds <= 0) return 0;
    return std.math.cast(i32, unix_seconds) orelse std.math.maxInt(i32);
}

// InfluenceReputationController calls 29194 on OnLoadingNetDataDone and hands
// the reply straight to InfluenceReputationModel.SetInfluenceInfoList, which
// does `for (const t of e) {...}` with NO guard: an absent field throws
// "undefined is not iterable" and blocks the rest of the loading pipeline
// (the same class of defect as access_path.zig).
//
// The 3.8 Influence table is INERT: all 16 rows carry ReputationItem=[] and
// ReputationReward=[], so there is nothing to report. Answering with a single
// neutral entry keeps the client's iterator valid without inventing data:
// InfluenceId 1, RewardIndex 0, Relation 0. The client computes reputation
// progress itself from ReputationItem + its own inventory counts, so a zeroed
// entry renders as an empty-but-well-formed panel.
pub fn onInfluenceInfoRequest(txn: *Transaction(pb.InfluenceInfoRequest), alloc: mem.Alloc) !void {
    var infos: std.ArrayList(pb.InfluenceInfo) = .empty;
    try infos.append(alloc.arena, .{
        .InfluenceId = 1,
        .RewardIndex = 0,
        .Relation = 0,
    });
    const response: pb.InfluenceInfoResponse = .{ .InfluenceInfos = infos };
    txn.respond(response);
}

pub fn onServerPlayStationPlayOnlyStateRequest(txn: *Transaction(pb.ServerPlayStationPlayOnlyStateRequest)) !void {
    txn.respond(.{});
}

pub fn onXboxSettingRequest(txn: *Transaction(pb.XboxSettingRequest)) !void {
    txn.respond(.{});
}

pub fn onBtnStateRequest(txn: *Transaction(pb.BtnStateRequest)) !void {
    txn.respond(.{ .ErrorCode = .Success, .Type = txn.message.Type });
}

pub fn onAdviceRequest(txn: *Transaction(pb.AdviceRequest)) !void {
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn onGivebackInfoRequest(txn: *Transaction(pb.GivebackInfoRequest)) !void {
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn onWebSignRequest(txn: *Transaction(pb.WebSignRequest)) !void {
    txn.respond(.{ .NoticeSign = "" });
}

pub fn onFormationAttrRequest(txn: *Transaction(pb.FormationAttrRequest)) !void {
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn onPrivateChatOperateRequest(txn: *Transaction(pb.PrivateChatOperateRequest)) !void {
    txn.respond(.{ .ErrorCode = .Success });
}

/// The 3.8 client asks for combat-message prefix/post resources by asset id
/// and, with no reply, retries them roughly every three minutes for as long
/// as a fight lasts. Their payloads are client-side animation assets, so an
/// empty string is the correct answer for this port.
pub fn onCombatMessagePrefixInfoRequest(txn: *Transaction(pb.CombatMessagePrefixInfoRequest)) !void {
    txn.respond(.{ .PrefixInfo = "" });
}

pub fn onCombatMessagePostInfoRequest(txn: *Transaction(pb.CombatMessagePostInfoRequest)) !void {
    txn.respond(.{ .PostInfo = "" });
}

pub fn SceneBlockSplitPlayerNeedBlockPush(_: pb.SceneBlockSplitPlayerNeedBlockPush) !void {}
