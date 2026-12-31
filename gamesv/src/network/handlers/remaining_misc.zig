const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const Transaction = @import("../handlers.zig").Transaction;
const mem = @import("../../mem.zig");
const Assets = @import("../../data/Assets.zig");
const Scene = @import("../../logic/Scene.zig");
const Connection = @import("../../network/Connection.zig");
const world_spawn = @import("../../logic/helpers/world_spawn.zig");
const PlayerResetComponent = @import("../../logic/component/player/PlayerResetComponent.zig");
const ResetInfo = @import("../../fs/ResetInfo.zig");
const file_util = @import("../../fs/file_util.zig");
const PlayerQuestComponent = @import("../../logic/component/player/PlayerQuestComponent.zig");
const PlayerSideQuestComponent = @import("../../logic/component/player/PlayerSideQuestComponent.zig");
const PlayerWorldComponent = @import("../../logic/component/player/PlayerWorldComponent.zig");
const PlayerBasicComponent = @import("../../logic/component/player/PlayerBasicComponent.zig");
const PlayerInventoryComponent = @import("../../logic/component/player/PlayerInventoryComponent.zig");
const PlayerClientStorageComponent = @import("../../logic/component/player/PlayerClientStorageComponent.zig");
const PlayerSettingsComponent = @import("../../logic/component/player/PlayerSettingsComponent.zig");
const ClientStorage = @import("../../fs/ClientStorage.zig");
const log_capture = @import("../../log_capture.zig");

const FileSystem = common.FileSystem;
const log = std.log.scoped(.misc_remaining);

pub fn onValidTimeItemRequest(txn: *Transaction(pb.ValidTimeItemRequest)) !void {
    txn.respond(.{ .ItemList = .empty });
}

// The action-group finish report (PlayerId/IncId/StartIndex) has no server-side
// action to apply — the action ran on the client. Answer Success so any awaited
// finish settles instead of hanging on a never-answered request.
pub fn onActionFinishRequest(txn: *Transaction(pb.ActionFinishRequest)) !void {
    txn.respond(.{ .Code = .Success });
}

pub fn onAdviceRequest(txn: *Transaction(pb.AdviceRequest)) !void {
    txn.respond(.{
        .Advices = .empty,
        .UpVoteIds = .empty,
        .ErrorCode = .Success,
    });
}

pub fn onAdviceSetRequest(
    txn: *Transaction(pb.AdviceSetRequest),
    settings_comp: *PlayerSettingsComponent,
    fs: *FileSystem,
    alloc: mem.Alloc,
) !void {
    var next = settings_comp.info;
    next.advice_show = txn.message.IsShow;
    settings_comp.applyInfo(fs, alloc.gpa, alloc.arena, next) catch |err| {
        log.err("failed to save advice setting for {d}: {t}", .{ settings_comp.player_id, err });
        txn.respond(.{ .IsShow = settings_comp.info.advice_show, .ErrorCode = .InternalError });
        return;
    };
    txn.respond(.{
        .IsShow = settings_comp.info.advice_show,
        .ErrorCode = .Success,
    });
}

pub fn onButtonIsEnableRequest(
    txn: *Transaction(pb.ButtonIsEnableRequest),
    alloc: mem.Alloc,
) !void {
    // The client enables every requested button unless the server says
    // otherwise; 4.0's ButtonType only defines Home (0), whose client-side
    // default is enabled and has no server condition to disable it.
    // 4.0 renamed BtnStateRequest to ButtonIsEnableRequest, Types (#4) to
    // Types_, and the response's Enabled to Enable.
    var results: std.ArrayList(pb.ButtonEnableResult) = .empty;
    var first_type: ?pb.ButtonType = txn.message.Type;
    if (txn.message.Types_.items.len > 0) {
        first_type = txn.message.Types_.items[0];
        for (txn.message.Types_.items) |button_type| {
            var duplicate = false;
            for (results.items) |existing| {
                if (existing.Type == button_type) {
                    duplicate = true;
                    break;
                }
            }
            if (duplicate) continue;
            try results.append(alloc.arena, .{
                .Type = button_type,
                .Enabled = true,
            });
        }
    }
    txn.respond(.{
        .ErrorCode = .Success,
        .Type = first_type,
        .Enable = true,
        .Result = results,
    });
}

pub fn onWebSignRequest(txn: *Transaction(pb.WebSignRequest)) !void {
    txn.respond(.{ .NoticeSign = "" });
}

pub fn onPrivateChatOperateRequest(txn: *Transaction(pb.PrivateChatOperateRequest)) !void {
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn onCombatMessagePrefixInfoRequest(txn: *Transaction(pb.CombatMessagePrefixInfoRequest)) !void {
    txn.respond(.{ .PrefixInfo = "" });
}

pub fn onCombatMessagePostInfoRequest(txn: *Transaction(pb.CombatMessagePostInfoRequest)) !void {
    txn.respond(.{ .PostInfo = "" });
}

pub fn onSecGetReportData2FlowRequest(txn: *Transaction(pb.SecGetReportData2FlowRequest)) !void {
    txn.respond(.{ .Error = .{ .ErrorCode = .Success } });
}

pub fn onPlayerPsnBlockListRequest(txn: *Transaction(pb.PlayerPsnBlockListRequest)) !void {
    // 4.0 renamed UpdatePlayStationBlockAccountRequest to PlayerPsnBlockListRequest
    // (BlockedIds #15 -> PsnAccountIds #15). The server keeps no PSN block list,
    // so an empty ack is the whole contract.
    txn.respond(.{});
}

pub fn onPlayerXboxBlockListRequest(txn: *Transaction(pb.PlayerXboxBlockListRequest)) !void {
    txn.respond(.{});
}

pub fn onServerPlayStationPlayOnlyStateRequest(txn: *Transaction(pb.ServerPlayStationPlayOnlyStateRequest)) !void {
    txn.respond(.{});
}

pub fn onXboxSettingRequest(txn: *Transaction(pb.XboxSettingRequest)) !void {
    txn.respond(.{});
}

pub fn onLobbyListRequest(txn: *Transaction(pb.LobbyListRequest)) !void {
    txn.respond(.{
        .ErrorCode = .Success,
        .ItemList = .empty,
    });
}

pub fn onInfluenceInfoRequest(
    txn: *Transaction(pb.InfluenceInfoRequest),
    assets: *const @import("../../data/Assets.zig"),
    alloc: mem.Alloc,
) !void {
    var infos: std.ArrayList(pb.InfluenceInfo) = .empty;
    try infos.ensureTotalCapacity(alloc.arena, assets.tables.influence.items.len);
    for (assets.tables.influence.items) |row| {
        infos.appendAssumeCapacity(.{
            .InfluenceId = row.Id,
            .RewardIndex = 0,
            .Relation = row.RawRelation,
        });
    }
    txn.respond(.{ .InfluenceInfos = infos });
}

pub fn onGivebackInfoRequest(txn: *Transaction(pb.GivebackInfoRequest)) !void {
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn onTeamRecommendRequest(txn: *Transaction(pb.TeamRecommendRequest)) !void {
    txn.respond(.{ .TeamRecommendList = .empty });
}

pub fn onEntityOnLandedRequest(txn: *Transaction(pb.EntityOnLandedRequest)) !void {
    txn.respond(.{});
}

pub fn onAttributeChangedRequest(txn: *Transaction(pb.AttributeChangedRequest)) !void {
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn onFormationAttrRequest(txn: *Transaction(pb.FormationAttrRequest)) !void {
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn onTeleportFinishRequest(
    txn: *Transaction(pb.TeleportFinishRequest),
    quest_comp: *PlayerQuestComponent,
) !void {
    if (quest_comp.transition_deadline_ms != 0) quest_comp.transition_deadline_ms = 1;
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn onWeatherControlInfoWithoutCheckAsyncRequest(
    txn: *Transaction(pb.WeatherControlInfoWithoutCheckAsyncRequest),
    alloc: mem.Alloc,
    assets: *const Assets,
) !void {
    var unlocked: std.ArrayList(i32) = .empty;
    for (assets.tables.weather_switch.items) |row| {
        if (row.UnlockCondition != 0) continue;
        try unlocked.append(alloc.arena, row.Id);
    }
    txn.respond(.{ .UnlockedWeatherSwitchConfigIdList = unlocked });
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
    var next = reset_comp.info;
    if (ResetInfo.applyEnergyRegen(
        &next,
        now,
        common_params.renew_energy_timespan,
        common_params.renew_energy_limit,
        common_params.store_energy_timespan,
        common_params.store_energy_limit,
    )) {
        const path = std.fmt.allocPrint(alloc.arena, "player/{d}/{s}", .{
            reset_comp.player_id,
            ResetInfo.data_path,
        }) catch |err| {
            log_capture.err(.misc_remaining, "failed to build reset info path: {t}", .{err});
            txn.respond(.{ .ErrorCode = .InternalError, .SyncInfo = .empty });
            return;
        };
        const serialized = file_util.serializeZon(alloc.arena, next) catch |err| {
            log_capture.err(.misc_remaining, "failed to serialize reset info: {t}", .{err});
            txn.respond(.{ .ErrorCode = .InternalError, .SyncInfo = .empty });
            return;
        };
        fs.writeFile(path, serialized) catch |err| {
            log_capture.err(.misc_remaining, "failed to save reset info: {t}", .{err});
            txn.respond(.{ .ErrorCode = .InternalError, .SyncInfo = .empty });
            return;
        };
        reset_comp.info = next;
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

pub fn onClientPullResourcePackageRequest(
    txn: *Transaction(pb.ClientPullResourcePackageRequest),
    alloc: mem.Alloc,
    quest_comp: *const PlayerQuestComponent,
    side_quest: *const PlayerSideQuestComponent,
) !void {
    var finished: std.ArrayList(i32) = .empty;
    for (quest_comp.info.finished) |id| {
        if (!containsInt(finished.items, id)) try finished.append(alloc.arena, id);
    }
    for (side_quest.quest.info.finished) |id| {
        if (!containsInt(finished.items, id)) try finished.append(alloc.arena, id);
    }
    txn.respond(.{
        .ErrorId = .Success,
        .FinishMp4QuestIds = finished,
        .NeedConfirmQuestIds = .empty,
    });
}

fn containsInt(values: []const i32, needle: i32) bool {
    for (values) |value| {
        if (value == needle) return true;
    }
    return false;
}

fn buildCtx(
    scene: *Scene,
    world_comp: *PlayerWorldComponent,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    conn: *Connection,
    fs: *FileSystem,
    assets: *const Assets,
    alloc: mem.Alloc,
    io: std.Io,
) world_spawn.Ctx {
    return .{
        .scene = scene,
        .world_comp = world_comp,
        .basic_comp = basic_comp,
        .inventory_comp = inventory_comp,
        .conn = conn,
        .fs = fs,
        .assets = assets,
        .alloc = alloc,
        .io = io,
    };
}

pub fn onGetRewardTreasureBoxRequest(
    txn: *Transaction(pb.GetRewardTreasureBoxRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    maybe_scene: *?Scene,
    world_comp: *PlayerWorldComponent,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
) !void {
    const scene: *Scene = if (maybe_scene.*) |*s| s else {
        txn.respond(.{ .ErrorCode = .Success });
        return;
    };
    const ctx = buildCtx(scene, world_comp, basic_comp, inventory_comp, txn.conn, fs, assets, alloc, io);
    const entity_id = txn.message.EntityId;
    if (!world_spawn.onTreasureBox(ctx, entity_id)) {
        _ = world_spawn.grantEntityRewardFallback(ctx, entity_id) catch |err| {
            log.err("failed to grant fallback entity reward for {d}: {t}", .{ entity_id, err });
        };
    }
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn onAnimalDropRequest(
    txn: *Transaction(pb.AnimalDropRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    maybe_scene: *?Scene,
    world_comp: *PlayerWorldComponent,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
) !void {
    const scene: *Scene = if (maybe_scene.*) |*s| s else {
        txn.respond(.{ .ErrorCode = .Success });
        return;
    };
    const ctx = buildCtx(scene, world_comp, basic_comp, inventory_comp, txn.conn, fs, assets, alloc, io);
    _ = world_spawn.onAnimalDrop(ctx, txn.message.EntityId);
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn onAnimalDieRequest(
    txn: *Transaction(pb.AnimalDieRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    maybe_scene: *?Scene,
    world_comp: *PlayerWorldComponent,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
) !void {
    const scene: *Scene = if (maybe_scene.*) |*s| s else {
        txn.respond(.{ .ErrorCode = .Success });
        return;
    };
    const ctx = buildCtx(scene, world_comp, basic_comp, inventory_comp, txn.conn, fs, assets, alloc, io);
    _ = world_spawn.onAnimalDrop(ctx, txn.message.EntityId);
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn onAnimalDestroyRequest(
    txn: *Transaction(pb.AnimalDestroyRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    maybe_scene: *?Scene,
    world_comp: *PlayerWorldComponent,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
) !void {
    const scene: *Scene = if (maybe_scene.*) |*s| s else {
        txn.respond(.{ .ErrorCode = .Success });
        return;
    };
    const ctx = buildCtx(scene, world_comp, basic_comp, inventory_comp, txn.conn, fs, assets, alloc, io);
    _ = world_spawn.onAnimalDrop(ctx, txn.message.EntityId);
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn onStorageInfoRequest(
    txn: *Transaction(pb.StorageInfoRequest),
    alloc: mem.Alloc,
    client_storage_comp: *PlayerClientStorageComponent,
) !void {
    txn.respond(.{
        .Infos = try client_storage_comp.toProtoList(alloc.arena),
    });
}

pub fn onStorageInfoUpdateRequest(
    txn: *Transaction(pb.StorageInfoUpdateRequest),
    alloc: mem.Alloc,
    fs: *FileSystem,
    client_storage_comp: *PlayerClientStorageComponent,
    io: std.Io,
) !void {
    const gpa = alloc.gpa;

    var new_entries: std.ArrayList(ClientStorage.Entry) = .empty;
    errdefer {
        for (new_entries.items) |entry| ClientStorage.freeEntry(gpa, entry);
        new_entries.deinit(gpa);
    }

    var seen: std.AutoHashMapUnmanaged(i32, usize) = .empty;
    defer seen.deinit(gpa);

    if (txn.message.Infos.items.len > 1024) return error.StorageTooLarge;
    for (txn.message.Infos.items) |src| {
        if (src.Data) |d| switch (d) {
            .StringData => |maybe| if (maybe) |s| {
                if (s.Data.len > 65536) return error.StorageTooLarge;
            },
            else => {},
        };
        const entry = try PlayerClientStorageComponent.entryFromProto(gpa, src);
        const gop = try seen.getOrPut(gpa, src.SystemId);
        if (gop.found_existing) {
            ClientStorage.freeEntry(gpa, new_entries.items[gop.value_ptr.*]);
            new_entries.items[gop.value_ptr.*] = entry;
        } else {
            gop.value_ptr.* = new_entries.items.len;
            try new_entries.append(gpa, entry);
        }
    }

    var adds: std.ArrayList(pb.ClientStorageInfo) = .empty;
    var updates: std.ArrayList(pb.ClientStorageInfo) = .empty;
    var removes: std.ArrayList(i32) = .empty;

    for (new_entries.items) |entry| {
        if (client_storage_comp.info.find(entry.system_id)) |old| {
            if (ClientStorage.entriesEqual(old.*, entry)) continue;
            try updates.append(alloc.arena, try PlayerClientStorageComponent.entryToProto(entry, alloc.arena));
        } else {
            try adds.append(alloc.arena, try PlayerClientStorageComponent.entryToProto(entry, alloc.arena));
        }
    }

    for (client_storage_comp.info.entries) |old| {
        if (!seen.contains(old.system_id)) {
            try removes.append(alloc.arena, old.system_id);
        }
    }

    const stored_len = client_storage_comp.info.entries.len;
    if (removes.items.len > 5 and new_entries.items.len * 2 < stored_len) {
        log.warn(
            "storage update shrinks {d} entries to {d} (removes {d}); client may be sending deltas",
            .{ stored_len, new_entries.items.len, removes.items.len },
        );
    }

    const save_path = try std.fmt.allocPrint(alloc.arena, "player/{d}/{s}", .{ client_storage_comp.player_id, ClientStorage.data_path });
    const serialized = try @import("../../fs/file_util.zig").serializeZon(alloc.arena, ClientStorage{ .entries = new_entries.items });
    try fs.writeFile(save_path, serialized);
    client_storage_comp.replaceAll(gpa, try new_entries.toOwnedSlice(gpa));

    try txn.conn.push(gpa, io, pb.StorageInfoUpdateNotify{
        .Adds = adds,
        .Updates = updates,
        .Removes = removes,
    });

    txn.respond(.{ .ErrorCode = .Success });
}

pub fn onRoleTrialSceneRollbackRequest(txn: *Transaction(pb.RoleTrialSceneRollbackRequest)) !void {
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn onRoleTrialSceneRollbackPush(_: *Transaction(pb.RoleTrialSceneRollbackPush)) !void {}

pub fn onMonsterBoomRequest(txn: *Transaction(pb.MonsterBoomRequest)) !void {
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn onMonsterDrownRequest(txn: *Transaction(pb.MonsterDrownRequest)) !void {
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn onDrownRequest(txn: *Transaction(pb.DrownRequest)) !void {
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn onDrownEndTeleportRequest(txn: *Transaction(pb.DrownEndTeleportRequest)) !void {
    txn.respond(.{ .ErrorCode = .Success });
}
