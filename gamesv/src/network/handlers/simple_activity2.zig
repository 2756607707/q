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

const FileSystem = common.FileSystem;
const log = std.log.scoped(.simple_activity2);
const day_seconds: i64 = 24 * 60 * 60;
const activity_window_seconds: i64 = 365 * day_seconds;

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

fn pushActivityRefresh(
    txn: anytype,
    alloc: mem.Alloc,
    io: std.Io,
    assets: *const Assets,
    activity_id: i32,
    data: @FieldType(pb.ActivityData, "Data"),
    now: i64,
) void {
    const cfg = assets.tables.activity.getDataById(activity_id) orelse return;
    const activity_type = std.enums.fromInt(pb.ActivityType, cfg.Type) orelse return;
    const open_type = std.enums.fromInt(pb.ActivityOpenType, cfg.OpenType) orelse .TimeLimited;
    var list: std.ArrayList(pb.ActivityData) = .empty;
    list.append(alloc.arena, .{
        .Id = cfg.Id,
        .Type = activity_type,
        .BeginShowTime = now - day_seconds,
        .EndShowTime = now + activity_window_seconds,
        .BeginOpenTime = now - day_seconds,
        .EndOpenTime = now + activity_window_seconds,
        .IsUnlock = true,
        .ActivityOpenType = open_type,
        .StartTime = now - day_seconds,
        .EndTime = now + activity_window_seconds,
        .BeginRewardTimeInternal = now - day_seconds,
        .EndRewardTimeInternal = now + activity_window_seconds,
        .Data = data,
    }) catch return;
    txn.conn.push(alloc.gpa, io, pb.ActivityUpdateNotify{ .Activities = list }) catch |err| {
        log.warn("failed to push activity update for {d}: {t}", .{ activity_id, err });
    };
}

fn findActivityIdByType(assets: *const Assets, activity_type: pb.ActivityType) i32 {
    const type_int = @intFromEnum(activity_type);
    for (assets.tables.activity.items) |cfg| {
        if (cfg.HideActivity) continue;
        if (cfg.Type == type_int) return cfg.Id;
    }
    return 0;
}

pub fn onH5ViewOpenRequest(
    txn: *Transaction(pb.H5ViewOpenRequest),
    alloc: mem.Alloc,
    io: std.Io,
    assets: *const Assets,
) !void {
    _ = assets;
    _ = txn.message;
    txn.conn.push(alloc.gpa, io, pb.H5ViewActivityDataNotify{
        .Data = .{ .RedDot = false, .AllRewardClaimed = false },
    }) catch |err| {
        log.warn("failed to push h5 view notify: {t}", .{err});
    };
    txn.respond(.{});
}

pub fn onInviteNewbieOpenRequest(
    txn: *Transaction(pb.InviteNewbieOpenRequest),
    alloc: mem.Alloc,
    io: std.Io,
    assets: *const Assets,
    basic_comp: *PlayerBasicComponent,
) !void {
    _ = assets;
    _ = txn.message;
    const data = try simple2.buildInviteNewbieData(alloc.arena, basic_comp.player_id);
    txn.conn.push(alloc.gpa, io, pb.InviteNewbieDataNotify{ .Data = data }) catch |err| {
        log.warn("failed to push invite newbie notify: {t}", .{err});
    };
    txn.respond(.{});
}

pub fn onBeginnerBookRequest(
    txn: *Transaction(pb.BeginnerBookRequest),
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
    const infos = simple2.handleBeginnerBook(ctx, txn.message.TargetIds.items) catch |err| blk: {
        log.err("failed to handle beginner book: {t}", .{err});
        break :blk std.ArrayList(pb.ActPb_eBs).empty;
    };
    txn.respond(.{ .Infos = infos });
}

pub fn onActivityLinkageRewardRequest(
    txn: *Transaction(pb.ActivityLinkageRewardRequest),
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
    const code = simple2.claimActivityLinkage(ctx, txn.message.ActivityId, txn.message.TabId) catch |err| blk: {
        log.err("failed to claim linkage tab {d}: {t}", .{ txn.message.TabId, err });
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}

pub fn onSkinRewardActivityRewardRequest(
    txn: *Transaction(pb.SkinRewardActivityRewardRequest),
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
    const config_id = txn.message.ConfigId;
    const row = assets.tables.skin_reward_activity_reward.getDataById(config_id);
    const activity_id = if (row) |r| r.ActivityId else 107500002;
    const code = simple2.claimSkinReward(ctx, activity_id, config_id) catch |err| blk: {
        log.err("failed to claim skin reward {d}: {t}", .{ config_id, err });
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}

pub fn onPreheatSignQueryRequest(
    txn: *Transaction(pb.PreheatSignQueryRequest),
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
    const res: simple2.PreSignResult = simple2.queryPreheatSign(ctx, txn.message.NodeId) catch |err| blk: {
        log.err("failed to query preheat sign {d}: {t}", .{ txn.message.NodeId, err });
        break :blk .{ .code = pb.ErrorCode.InternalError, .survey = null };
    };
    txn.respond(.{ .ErrorCode = res.code, .Survey = res.survey });
}

pub fn onPreheatSignRewardRequest(
    txn: *Transaction(pb.PreheatSignRewardRequest),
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
    const res: simple2.PreSignResult = simple2.claimPreheatSign(ctx, txn.message.NodeId, txn.message.Choice) catch |err| blk: {
        log.err("failed to claim preheat sign {d}: {t}", .{ txn.message.NodeId, err });
        break :blk .{ .code = pb.ErrorCode.InternalError, .survey = null };
    };
    txn.respond(.{ .ErrorCode = res.code, .Survey = res.survey });
}

pub fn onFeiXueRewardRequest(
    txn: *Transaction(pb.FeiXueRewardRequest),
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
    const code = simple2.claimFeiXue(ctx, txn.message.ActivityId, txn.message.TaskIds.items) catch |err| blk: {
        log.err("failed to claim feixue reward: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}

fn pushAdventureChapterNotify(
    txn: anytype,
    alloc: mem.Alloc,
    io: std.Io,
    assets: *const Assets,
    fs: *FileSystem,
    basic_comp: *PlayerBasicComponent,
    activity_id: i32,
) void {
    const chapters = simple2.refreshAdventureChapters(
        alloc.arena,
        assets,
        fs,
        basic_comp.player_id,
        activity_id,
    ) catch |err| {
        log.warn("failed to refresh adventure chapters: {t}", .{err});
        return;
    };
    txn.conn.push(alloc.gpa, io, pb.NewbieAdventureV2ChapterUpdateNotify{
        .ActivityId = activity_id,
        .Chapters = chapters,
    }) catch |err| {
        log.warn("failed to push adventure chapter notify: {t}", .{err});
    };
}

pub fn onNewbieAdventureV2ChapterRewardRequest(
    txn: *Transaction(pb.NewbieAdventureV2ChapterRewardRequest),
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
    const activity_id = txn.message.ActivityId;
    const code = simple2.claimNewbieAdventureChapter(ctx, activity_id, txn.message.ChapterId) catch |err| blk: {
        log.err("failed to claim adventure chapter {d}: {t}", .{ txn.message.ChapterId, err });
        break :blk pb.ErrorCode.InternalError;
    };
    if (code == .Success) pushAdventureChapterNotify(txn, alloc, io, assets, fs, basic_comp, activity_id);
    txn.respond(.{ .ErrorCode = code });
}

pub fn onNewbieAdventureV2SelectRoleRequest(
    txn: *Transaction(pb.NewbieAdventureV2SelectRoleRequest),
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
    const activity_id = txn.message.ActivityId;
    const code = simple2.selectNewbieAdventureRole(ctx, activity_id, txn.message.ChapterId, txn.message.RoleId) catch |err| blk: {
        log.err("failed to select adventure role {d}: {t}", .{ txn.message.RoleId, err });
        break :blk pb.ErrorCode.InternalError;
    };
    if (code == .Success) pushAdventureChapterNotify(txn, alloc, io, assets, fs, basic_comp, activity_id);
    txn.respond(.{ .ErrorCode = code });
}

pub fn onNewbieAdventureV2TaskRewardRequest(
    txn: *Transaction(pb.NewbieAdventureV2TaskRewardRequest),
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
    const activity_id = txn.message.ActivityId;
    const code = simple2.claimNewbieAdventureTasks(ctx, activity_id, txn.message.TaskIds.items) catch |err| blk: {
        log.err("failed to claim adventure tasks: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    if (code == .Success) pushAdventureChapterNotify(txn, alloc, io, assets, fs, basic_comp, activity_id);
    txn.respond(.{ .ErrorCode = code });
}

pub fn onNewbieCarnivalSwitchRoleRequest(
    txn: *Transaction(pb.NewbieCarnivalSwitchRoleRequest),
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
    const code = simple2.switchNewbieCarnivalRole(ctx, txn.message.ActivityId, txn.message.RoleId) catch |err| blk: {
        log.err("failed to switch carnival role {d}: {t}", .{ txn.message.RoleId, err });
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}

pub fn onNewbieCarnivalAwardRequest(
    txn: *Transaction(pb.NewbieCarnivalAwardRequest),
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
    const code = simple2.claimNewbieCarnivalTask(ctx, txn.message.ActivityId, txn.message.TaskId) catch |err| blk: {
        log.err("failed to claim carnival task {d}: {t}", .{ txn.message.TaskId, err });
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}

pub fn onNewPlayerSupportTaskRewardRequest(
    txn: *Transaction(pb.NewPlayerSupportTaskRewardRequest),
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
    const res: simple2.SupportTaskClaimResult = simple2.claimNewPlayerSupportTasks(ctx, txn.message.TaskIds.items) catch |err| blk: {
        log.err("failed to claim support tasks: {t}", .{err});
        break :blk .{ .code = pb.ErrorCode.InternalError, .trial_role_ids = std.ArrayList(i32).empty };
    };
    txn.respond(.{ .TrialRoleIds = res.trial_role_ids, .ErrorCode = res.code });
}

pub fn onNewPlayerSupportSetTrialRoleRequest(
    txn: *Transaction(pb.NewPlayerSupportSetTrialRoleRequest),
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
    const res: simple2.TrialRoleSetResult = simple2.supportSetTrialRole(ctx, txn.message.TrialRoleId) catch |err| blk: {
        log.err("failed to set trial role {d}: {t}", .{ txn.message.TrialRoleId, err });
        break :blk .{ .code = pb.ErrorCode.InternalError, .role_info = null };
    };
    txn.respond(.{
        .TrialRoleId = txn.message.TrialRoleId,
        .Flag = false,
        .ErrorCode = res.code,
        .RoleInfo = res.role_info,
        .Num = 0,
    });
}

pub fn onNewPlayerSupportTrialRoleLvUpRequest(
    txn: *Transaction(pb.NewPlayerSupportTrialRoleLvUpRequest),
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
    const res: simple2.TrialRoleLvUpResult = simple2.supportTrialRoleLvUp(ctx, txn.message.TrialRoleId) catch |err| blk: {
        log.err("failed to level trial role {d}: {t}", .{ txn.message.TrialRoleId, err });
        break :blk .{ .code = pb.ErrorCode.InternalError, .trial_role_id = txn.message.TrialRoleId, .role_info = null };
    };
    txn.respond(.{
        .ErrorCode = res.code,
        .TrialRoleId = res.trial_role_id,
        .RoleInfo = res.role_info,
    });
}

pub fn onNewPlayerSupportV2TrialRoleLvUpRequest(
    txn: *Transaction(pb.NewPlayerSupportV2TrialRoleLvUpRequest),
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
    const res: simple2.TrialRoleLvUpResult = simple2.supportTrialRoleLvUp(ctx, txn.message.TrialRoleId) catch |err| blk: {
        log.err("failed to level v2 trial role {d}: {t}", .{ txn.message.TrialRoleId, err });
        break :blk .{ .code = pb.ErrorCode.InternalError, .trial_role_id = txn.message.TrialRoleId, .role_info = null };
    };
    txn.respond(.{
        .TrialRoleId = res.trial_role_id,
        .ErrorCode = res.code,
        .RoleInfo = res.role_info,
    });
}

pub fn onNewPlayerSupportV2SetTrialRoleRequest(
    txn: *Transaction(pb.NewPlayerSupportV2SetTrialRoleRequest),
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
    const res: simple2.TrialRoleSetResult = simple2.supportSetTrialRole(ctx, txn.message.TrialRoleId) catch |err| blk: {
        log.err("failed to set v2 trial role {d}: {t}", .{ txn.message.TrialRoleId, err });
        break :blk .{ .code = pb.ErrorCode.InternalError, .role_info = null };
    };
    txn.respond(.{
        .ErrorCode = res.code,
        .RoleInfo = res.role_info,
        .TrialRoleId = txn.message.TrialRoleId,
        .Num = 0,
        .Flag = false,
    });
}

pub fn onCoopSpRewardRequest(
    txn: *Transaction(pb.CoopSpRewardRequest),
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
    const code = simple2.claimCoopSpReward(ctx, txn.message.RewardIds.items) catch |err| blk: {
        log.err("failed to claim coop sp rewards: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}

pub fn onCoopRoleRewardRequest(
    txn: *Transaction(pb.CoopRoleRewardRequest),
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
    const code = simple2.claimCoopRoleReward(ctx, txn.message.LevelId) catch |err| blk: {
        log.err("failed to claim coop role reward {d}: {t}", .{ txn.message.LevelId, err });
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}

pub fn onGatherRewardRequest(
    txn: *Transaction(pb.GatherRewardRequest),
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
    const activity_id = findActivityIdByType(assets, .GatherActivity);
    const use_activity_id = if (activity_id > 0) activity_id else 101;
    const code = simple2.claimGatherReward(ctx, use_activity_id, txn.message.Id) catch |err| blk: {
        log.err("failed to claim gather reward {d}: {t}", .{ txn.message.Id, err });
        break :blk pb.ErrorCode.InternalError;
    };
    if (code == .Success) {
        const now = simple2.nowSeconds(io);
        const bctx: simple2.BuildContext = .{
            .allocator = alloc.arena,
            .assets = assets,
            .fs = fs,
            .player_id = basic_comp.player_id,
            .activity_id = use_activity_id,
            .now = now,
            .basic_comp = basic_comp,
            .inventory_comp = inventory_comp,
            .quest_comp = quest_comp,
            .side_quest_comp = side_quest_comp,
            .echo_comp = echo_comp,
        };
        if (simple2.buildGatherData(bctx)) |data| {
            pushActivityRefresh(txn, alloc, io, assets, use_activity_id, .{ .GatherActivityInfo = data }, now);
        } else |_| {}
    }
    txn.respond(.{ .ErrorCode = code });
}

pub fn onParkourInfoRequest(
    txn: *Transaction(pb.ParkourInfoRequest),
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
    const activity_id = findActivityIdByType(assets, .Parkour);
    const use_activity_id = if (activity_id > 0) activity_id else 100;
    var opened: std.ArrayList(i32) = .empty;
    var progress: std.ArrayList(pb.ActPb_D5s) = .empty;
    for (assets.tables.parkour_challenge.items) |row| {
        try opened.append(alloc.arena, row.Id);
        const p = simple2.parkourProgress(ctx, use_activity_id, row.Id);
        var entry: pb.ActPb_D5s = .{
            .F1 = row.Id,
            .F3 = p.max_score,
            .F4 = p.min_time,
        };
        try entry.F5.appendSlice(alloc.arena, p.claimed.items);
        try progress.append(alloc.arena, entry);
    }
    txn.respond(.{ .OpenedIds = opened, .ProgressList = progress });
}

pub fn onParkourRewardRequest(
    txn: *Transaction(pb.ParkourRewardRequest),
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
    const res: simple2.ParkourClaimResult = simple2.claimParkourReward(ctx, txn.message.ChallengeId, txn.message.ScoreIndex) catch |err| blk: {
        log.err("failed to claim parkour reward: {t}", .{err});
        break :blk .{ .code = pb.ErrorCode.InternalError, .reward_map = std.ArrayList(pb.MapEntry(i32, i32)).empty };
    };
    txn.respond(.{ .RewardMap = res.reward_map, .ErrorCode = res.code });
}

pub fn onParkourEnterRequest(
    txn: *Transaction(pb.ParkourEnterRequest),
    allocations_unused: mem.Alloc,
) !void {
    _ = allocations_unused;
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn onLifePointStartRequest(
    txn: *Transaction(pb.LifePointStartRequest),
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
    const code = simple2.startLifePointChallenge(ctx, txn.message.ChallengeId) catch |err| blk: {
        log.err("failed to start lifepoint challenge {d}: {t}", .{ txn.message.ChallengeId, err });
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}

pub fn onFunPlayRewardRequest(
    txn: *Transaction(pb.FunPlayRewardRequest),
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
    const code = simple2.claimFunPlayReward(ctx, txn.message.ChallengeId) catch |err| blk: {
        log.err("failed to claim funplay reward {d}: {t}", .{ txn.message.ChallengeId, err });
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}

pub fn onTeamParkourRewardRequest(
    txn: *Transaction(pb.TeamParkourRewardRequest),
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
    const res: simple2.TeamParkourClaimResult = simple2.claimTeamParkourReward(ctx, txn.message.ActivityId, txn.message.RewardId) catch |err| blk: {
        log.err("failed to claim team parkour reward {d}: {t}", .{ txn.message.RewardId, err });
        break :blk .{ .code = pb.ErrorCode.InternalError, .task = null };
    };
    if (res.code == .Success) {
        if (res.task) |task| {
            txn.conn.push(alloc.gpa, io, pb.TeamParkourTaskNotify{ .Task = task }) catch |err| {
                log.warn("failed to push team parkour task notify: {t}", .{err});
            };
        }
    }
    txn.respond(.{ .ErrorCode = res.code });
}

pub fn onKujiDrawRequest(
    txn: *Transaction(pb.KujiDrawRequest),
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
    const res: simple2.KujiDrawResult = simple2.drawKuji(ctx, txn.message.ActivityId) catch |err| blk: {
        log.err("failed to draw kuji: {t}", .{err});
        break :blk .{
            .code = pb.ErrorCode.InternalError,
            .next_quest_id = 0,
            .awards = std.ArrayList(pb.ActPb_VOd).empty,
        };
    };
    txn.respond(.{
        .NextQuestId = res.next_quest_id,
        .ErrorCode = res.code,
        .Awards = res.awards,
    });
}

pub fn onGuQinRewardRequest(
    txn: *Transaction(pb.GuQinRewardRequest),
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
    const code = simple2.claimGuQinReward(ctx, txn.message.ActivityId, txn.message.TaskIds.items) catch |err| blk: {
        log.err("failed to claim guqin reward: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}

