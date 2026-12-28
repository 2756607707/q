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
const l2 = @import("../../logic/helpers/activity_leftover_l2.zig");

const FileSystem = common.FileSystem;
const log = std.log.scoped(.activity_leftover_l2);

const Args = struct {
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
};

fn ctxFromArgs(txn: anytype, a: Args) simple2.Ctx {
    return .{
        .alloc = a.alloc,
        .io = a.io,
        .fs = a.fs,
        .assets = a.assets,
        .events = a.events,
        .conn = txn.conn,
        .player_id = a.basic_comp.player_id,
        .basic_comp = a.basic_comp,
        .inventory_comp = a.inventory_comp,
        .role_comp = a.role_comp,
        .weapon_comp = a.weapon_comp,
        .echo_comp = a.echo_comp,
        .quest_comp = a.quest_comp,
        .side_quest_comp = a.side_quest_comp,
    };
}

// =====================================================================
// Morale (composite protocol: Morale_*)
// =====================================================================

// 18660 F91 {14 BVn rewardIds} -> 24387 N91 {10 BVn claimedIds, 12 Q4n}
pub fn onMorale_F91_Request(
    txn: *Transaction(pb.Morale_F91_Request),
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
    const a: Args = .{ .alloc = alloc, .io = io, .fs = fs, .assets = assets, .events = events, .basic_comp = basic_comp, .inventory_comp = inventory_comp, .role_comp = role_comp, .weapon_comp = weapon_comp, .echo_comp = echo_comp, .quest_comp = quest_comp, .side_quest_comp = side_quest_comp };
    const ctx = ctxFromArgs(txn, a);
    const res = l2.claimMoraleProgress(ctx, 0, txn.message.F14.items) catch |err| blk: {
        log.err("morale progress claim failed: {t}", .{err});
        break :blk l2.MoraleProgressClaim{ .code = .InternalError };
    };
    txn.respond(.{ .F10 = res.claimed_ids, .ErrorCode = res.code });
}

// 17542 duu {} -> 29731 muu {8 puu areaId}
pub fn onMorale_duu_Request(
    txn: *Transaction(pb.Morale_duu_Request),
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
    const a: Args = .{ .alloc = alloc, .io = io, .fs = fs, .assets = assets, .events = events, .basic_comp = basic_comp, .inventory_comp = inventory_comp, .role_comp = role_comp, .weapon_comp = weapon_comp, .echo_comp = echo_comp, .quest_comp = quest_comp, .side_quest_comp = side_quest_comp };
    const ctx = ctxFromArgs(txn, a);
    const area_id = l2.getMoraleAreaId(ctx, 0) catch |err| blk: {
        log.err("morale area id query failed: {t}", .{err});
        break :blk 0;
    };
    txn.respond(.{ .F8 = area_id });
}

// 26624 pUu {11 puu areaId} -> 23584 vUu {14 PSs, 3 Q4n, 9 puu}
pub fn onMorale_pUu_Request(
    txn: *Transaction(pb.Morale_pUu_Request),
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
    const a: Args = .{ .alloc = alloc, .io = io, .fs = fs, .assets = assets, .events = events, .basic_comp = basic_comp, .inventory_comp = inventory_comp, .role_comp = role_comp, .weapon_comp = weapon_comp, .echo_comp = echo_comp, .quest_comp = quest_comp, .side_quest_comp = side_quest_comp };
    const ctx = ctxFromArgs(txn, a);
    const res = l2.moraleExploreBoxTrack(ctx, 0, txn.message.F11) catch |err| blk: {
        log.err("morale box track failed: {t}", .{err});
        break :blk l2.MoraleExploreBoxInfo{ .code = .InternalError };
    };
    txn.respond(.{ .F14 = res.entity_ids, .ErrorCode = res.code, .F9 = res.area_id });
}

// =====================================================================
// FlagChallenge (composite protocol: FlagChallenge_*)
// =====================================================================

// 19079 A2g {14 $2g taskIds, 15 w6n activityId} -> 20586 D2g {3 Q4n}
pub fn onFlagChallenge_A2g_Request(
    txn: *Transaction(pb.FlagChallenge_A2g_Request),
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
    const a: Args = .{ .alloc = alloc, .io = io, .fs = fs, .assets = assets, .events = events, .basic_comp = basic_comp, .inventory_comp = inventory_comp, .role_comp = role_comp, .weapon_comp = weapon_comp, .echo_comp = echo_comp, .quest_comp = quest_comp, .side_quest_comp = side_quest_comp };
    const ctx = ctxFromArgs(txn, a);
    const code = l2.claimFlagChallengeTasks(ctx, txn.message.F15, txn.message.F14.items) catch |err| blk: {
        log.err("flag challenge task claim failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}
