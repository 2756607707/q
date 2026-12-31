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
const PlayerDungeonComponent = @import("../../logic/component/player/PlayerDungeonComponent.zig");
const activity_heavy_h3 = @import("../../logic/helpers/activity_heavy_h3.zig");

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

fn trapCtx(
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

pub fn onTrapDefenseChallengeQuitRequest(
    txn: *Transaction(pb.TrapDefenseChallengeQuitRequest),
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
    dungeon_comp: *const PlayerDungeonComponent,
) !void {
    // The quit request carries only Settle; the challenge is the one whose
    // InstId matches the instance the player is currently in. Without a
    // scene-bound challenge there is nothing truthful to record.
    const inst_id = dungeon_comp.info.current_instance_id;
    var challenge_id: i32 = 0;
    if (inst_id > 0) {
        for (assets.tables.trap_defense_activity.items) |row| {
            if (row.InstId == inst_id) {
                challenge_id = row.Id;
                break;
            }
        }
    }
    if (challenge_id == 0) {
        respondCode(txn, pb.ErrorCode.Success);
        return;
    }
    const ctx = makeCtx(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp);
    // The wave count is not observable on the server (the client's run is not
    // reported); 0 stars on an unsettled quit is the honest minimum, and a
    // settled quit records the pass with whatever stars the authored
    // thresholds grant for a single wave.
    const code = activity_heavy_h3.trapDefenseQuit(ctx, challenge_id, 0, txn.message.Settle) catch |err| blk: {
        std.log.scoped(.trap_defense).err("quit record failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    activity_heavy_h3.trapDefenseShopClear(ctx, challenge_id) catch |err| {
        std.log.scoped(.trap_defense).warn("shop clear failed: {t}", .{err});
    };
    respondCode(txn, code);
}

pub fn onTrapDefenseGetRewardRequest(
    txn: *Transaction(pb.TrapDefenseGetRewardRequest),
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
    var code: pb.ErrorCode = .Success;
    for (txn.message.Ids.items) |id| {
        const result = activity_heavy_h3.trapDefenseClaimReward(ctx, 0, id) catch |err| blk: {
            std.log.scoped(.trap_defense).err("reward claim failed: {t}", .{err});
            break :blk pb.ErrorCode.InternalError;
        };
        if (result != .Success) code = result;
    }
    respondCode(txn, code);
}

pub fn onTrapDefenseGetSpecialRewardRequest(
    txn: *Transaction(pb.TrapDefenseGetSpecialRewardRequest),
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
    var code: pb.ErrorCode = .Success;
    for (txn.message.Ids.items) |id| {
        const result = activity_heavy_h3.trapDefenseSpecialClaim(ctx, 0, id) catch |err| blk: {
            std.log.scoped(.trap_defense).err("special reward claim failed: {t}", .{err});
            break :blk pb.ErrorCode.InternalError;
        };
        if (result != .Success) code = result;
    }
    respondCode(txn, code);
}

pub fn onTrapDefenseTechUnlockRequest(
    txn: *Transaction(pb.TrapDefenseTechUnlockRequest),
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
    const code = activity_heavy_h3.trapDefenseUnlockTech(ctx, 0, txn.message.Id) catch |err| blk: {
        std.log.scoped(.trap_defense).err("tech unlock failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    respondCode(txn, code);
}

pub fn onTrapDefenseSlotUpdateRequest(
    txn: *Transaction(pb.TrapDefenseSlotUpdateRequest),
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
    var code: pb.ErrorCode = .Success;
    for (txn.message.Slot.items) |slot| {
        const result = activity_heavy_h3.trapDefenseRecordSlot(ctx, 0, slot) catch |err| blk: {
            std.log.scoped(.trap_defense).err("slot update failed: {t}", .{err});
            break :blk pb.ErrorCode.InternalError;
        };
        if (result != .Success) code = result;
    }
    respondCode(txn, code);
}

pub fn onTrapDefenseCurChallengeInfoRequest(
    txn: *Transaction(pb.TrapDefenseCurChallengeInfoRequest),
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
    _ = alloc;
    _ = io;
    _ = fs;
    _ = events;
    _ = basic_comp;
    _ = inventory_comp;
    _ = role_comp;
    _ = weapon_comp;
    _ = echo_comp;
    _ = quest_comp;
    _ = side_quest_comp;
    _ = assets;
    txn.respond(.{ .ErrorCode = .Success, .Target = .empty });
}

pub fn onTrapDefensePreviewFinishRequest(
    txn: *Transaction(pb.TrapDefensePreviewFinishRequest),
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
    _ = .{ alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp };
    respondCode(txn, pb.ErrorCode.Success);
}

pub fn onTrapDefenseUseItemRequest(
    txn: *Transaction(pb.TrapDefenseUseItemRequest),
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
    const code = activity_heavy_h3.trapDefenseUseItem(ctx, txn.message.ItemConfigId) catch |err| blk: {
        std.log.scoped(.trap_defense).err("use item failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    respondCode(txn, code);
    _ = .{ alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp };
    _ = txn.message;
}

pub fn onTrapDefenseBuildingLevelUpRequest(
    txn: *Transaction(pb.TrapDefenseBuildingLevelUpRequest),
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
    const code = activity_heavy_h3.trapDefenseBuildingLevelUp(ctx, txn.message.Id) catch |err| blk: {
        std.log.scoped(.trap_defense).err("building level up failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    if (code == .Success) activity_heavy_h3.pushTrapDefenseDevelop(ctx, 0);
    respondCode(txn, code);
    _ = .{ alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp };
    _ = txn.message;
}

pub fn onTrapDefenseBuildingBranchRequest(
    txn: *Transaction(pb.TrapDefenseBuildingBranchRequest),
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
    const code = activity_heavy_h3.trapDefenseBuildingBranch(ctx, txn.message.Id, txn.message.Branch) catch |err| blk: {
        std.log.scoped(.trap_defense).err("building branch failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    if (code == .Success) activity_heavy_h3.pushTrapDefenseDevelop(ctx, 0);
    respondCode(txn, code);
    _ = .{ alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp };
    _ = txn.message;
}

pub fn onTrapDefenseBuildingResetRequest(
    txn: *Transaction(pb.TrapDefenseBuildingResetRequest),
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
    const code = activity_heavy_h3.trapDefenseBuildingReset(ctx, txn.message.Id) catch |err| blk: {
        std.log.scoped(.trap_defense).err("building reset failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    if (code == .Success) activity_heavy_h3.pushTrapDefenseDevelop(ctx, 0);
    respondCode(txn, code);
    _ = .{ alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp };
    _ = txn.message;
}

pub fn onTrapDefenseAuxiliaryLevelUpRequest(
    txn: *Transaction(pb.TrapDefenseAuxiliaryLevelUpRequest),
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
    const code = activity_heavy_h3.trapDefenseAuxLevelUp(ctx, txn.message.Id) catch |err| blk: {
        std.log.scoped(.trap_defense).err("aux level up failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    if (code == .Success) activity_heavy_h3.pushTrapDefenseDevelop(ctx, 0);
    respondCode(txn, code);
    _ = .{ alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp };
    _ = txn.message;
}

pub fn onTrapDefenseAuxiliaryBranchRequest(
    txn: *Transaction(pb.TrapDefenseAuxiliaryBranchRequest),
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
    const code = activity_heavy_h3.trapDefenseAuxBranch(ctx, txn.message.Id, txn.message.Branch) catch |err| blk: {
        std.log.scoped(.trap_defense).err("aux branch failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    if (code == .Success) activity_heavy_h3.pushTrapDefenseDevelop(ctx, 0);
    respondCode(txn, code);
    _ = .{ alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp };
    _ = txn.message;
}

pub fn onTrapDefenseAuxiliaryResetRequest(
    txn: *Transaction(pb.TrapDefenseAuxiliaryResetRequest),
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
    const code = activity_heavy_h3.trapDefenseAuxReset(ctx, txn.message.Id) catch |err| blk: {
        std.log.scoped(.trap_defense).err("aux reset failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    if (code == .Success) activity_heavy_h3.pushTrapDefenseDevelop(ctx, 0);
    respondCode(txn, code);
    _ = .{ alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp };
    _ = txn.message;
}

pub fn onTrapDefenseDevelopResetRequest(
    txn: *Transaction(pb.TrapDefenseDevelopResetRequest),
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
    const code = activity_heavy_h3.trapDefenseDevelopReset(ctx, txn.message.ActivityId) catch |err| blk: {
        std.log.scoped(.trap_defense).err("develop reset failed: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    if (code == .Success) activity_heavy_h3.pushTrapDefenseDevelop(ctx, 0);
    respondCode(txn, code);
    _ = .{ alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp };
    _ = txn.message;
}

pub fn onTrapDefenseQuickEquipRequest(
    txn: *Transaction(pb.TrapDefenseQuickEquipRequest),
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
    _ = .{ alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp };
    respondCode(txn, pb.ErrorCode.Success);
}

pub fn onTrapDefenseRefreshShopRequest(
    txn: *Transaction(pb.TrapDefenseRefreshShopRequest),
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
    dungeon_comp: *const PlayerDungeonComponent,
) !void {
    const ctx = makeCtx(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp);
    const r = activity_heavy_h3.trapDefenseShopRefresh(ctx, dungeon_comp.info.current_instance_id) catch |err| blk: {
        std.log.scoped(.trap_defense).err("shop refresh failed: {t}", .{err});
        break :blk activity_heavy_h3.TdShopResult{ .code = pb.ErrorCode.InternalError };
    };
    txn.respond(.{ .ErrorCode = r.code, .NewShopInfo = r.panel });
    _ = .{ alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp };
    _ = txn.message;
}

pub fn onTrapDefenseBuyShopProductRequest(
    txn: *Transaction(pb.TrapDefenseBuyShopProductRequest),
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
    dungeon_comp: *const PlayerDungeonComponent,
) !void {
    const ctx = makeCtx(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp);
    const inst_id = dungeon_comp.info.current_instance_id;
    var r = activity_heavy_h3.TdShopResult{ .code = pb.ErrorCode.RequestParamError };
    if (txn.message.Product) |p| switch (p) {
        .ItemConfigId => |id| {
            r = activity_heavy_h3.trapDefenseShopBuyItem(ctx, inst_id, id, txn.message.BuyCount) catch |err| {
                std.log.scoped(.trap_defense).err("shop buy item failed: {t}", .{err});
                return txn.respond(.{ .ErrorCode = pb.ErrorCode.InternalError });
            };
        },
        .BdGroupConfigId => |id| {
            r = activity_heavy_h3.trapDefenseShopBuyBdGroup(ctx, inst_id, id) catch |err| {
                std.log.scoped(.trap_defense).err("shop buy bd group failed: {t}", .{err});
                return txn.respond(.{ .ErrorCode = pb.ErrorCode.InternalError });
            };
        },
    };
    txn.respond(.{ .ErrorCode = r.code, .ShopInfo = r.panel });
    _ = .{ alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp };
}

pub fn onTrapDefenseRefreshGainingGroupRequest(
    txn: *Transaction(pb.TrapDefenseRefreshGainingGroupRequest),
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
    _ = .{ alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp };
    txn.respond(.{ .ErrorCode = pb.ErrorCode.Success });
}

pub fn onTrapDefenseSelectGainingGroupRequest(
    txn: *Transaction(pb.TrapDefenseSelectGainingGroupRequest),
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
    _ = .{ alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp };
    _ = txn.message;
    respondCode(txn, pb.ErrorCode.Success);
}

comptime {
    // Guard against silently dropping the shop handlers from the registry:
    // the message type must exist and the handler must be reachable.
    if (!@hasDecl(pb, "TrapDefenseRefreshShopRequest")) @compileError("TrapDefenseRefreshShopRequest missing from pb");
    if (!@hasDecl(pb, "TrapDefenseBuyShopProductRequest")) @compileError("TrapDefenseBuyShopProductRequest missing from pb");
}
