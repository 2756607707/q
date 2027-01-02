const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const mem = @import("../../mem.zig");
const Assets = @import("../../data/Assets.zig");
const Transaction = @import("../handlers.zig").Transaction;
const PlayerBasicComponent = @import("../../logic/component/player/PlayerBasicComponent.zig");
const PlayerQuestComponent = @import("../../logic/component/player/PlayerQuestComponent.zig");
const PlayerSideQuestComponent = @import("../../logic/component/player/PlayerSideQuestComponent.zig");
const PlayerPhotoMemoryComponent = @import("../../logic/component/player/PlayerPhotoMemoryComponent.zig");
const PlayerInventoryComponent = @import("../../logic/component/player/PlayerInventoryComponent.zig");
const PlayerRoleComponent = @import("../../logic/component/player/PlayerRoleComponent.zig");
const PlayerWeaponComponent = @import("../../logic/component/player/PlayerWeaponComponent.zig");
const PlayerEchoComponent = @import("../../logic/component/player/PlayerEchoComponent.zig");
const EventQueue = @import("../../logic/EventQueue.zig");
const Connection = @import("../Connection.zig");
const FileSystem = common.FileSystem;
const simple_activity2 = @import("../../logic/helpers/simple_activity2.zig");
const PhotoMemoryHelper = @import("../../logic/helpers/photo_memory.zig");

pub fn onPhotoMemoryRequest(
    txn: *Transaction(pb.PhotoMemoryRequest),
    alloc: mem.Alloc,
    assets: *const Assets,
    basic_comp: *const PlayerBasicComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest: *const PlayerSideQuestComponent,
    photo_comp: *const PlayerPhotoMemoryComponent,
) !void {
    txn.respond(.{
        .Item = try PhotoMemoryHelper.buildItems(
            alloc.arena,
            assets,
            basic_comp,
            quest_comp,
            side_quest,
            photo_comp.info,
        ),
    });
}

pub fn onPhotoMemoryRewardRequest(
    txn: *Transaction(pb.PhotoMemoryRewardRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    events: *EventQueue,
    conn: *Connection,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    role_comp: *PlayerRoleComponent,
    weapon_comp: *PlayerWeaponComponent,
    echo_comp: *PlayerEchoComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
    photo_comp: *PlayerPhotoMemoryComponent,
) !void {
    const sub = simple_activity2.Ctx{
        .alloc = alloc,
        .io = io,
        .fs = fs,
        .assets = assets,
        .events = events,
        .conn = conn,
        .player_id = photo_comp.player_id,
        .basic_comp = basic_comp,
        .inventory_comp = inventory_comp,
        .role_comp = role_comp,
        .weapon_comp = weapon_comp,
        .echo_comp = echo_comp,
        .quest_comp = quest_comp,
        .side_quest_comp = side_quest_comp,
    };
    const result = PhotoMemoryHelper.claimRewards(sub, photo_comp.info, txn.message.CollectIds.items) catch |err| blk: {
        std.log.scoped(.photo_memory).err("photo memory reward failed: {t}", .{err});
        break :blk PhotoMemoryHelper.RewardClaim{ .code = pb.ErrorCode.InternalError, .rewarded = &.{}, .info = photo_comp.info };
    };
    if (result.code == .Success and result.rewarded.len != 0) {
        // claimRewards allocated the new ledger slice from Gpa (not the per-
        // message arena, which is reset after every message). The ledger save
        // already committed inside claimRewards; here we swap the component to
        // the new gpa-owned slice and free the previous one (also gpa-owned).
        var prev = photo_comp.info;
        photo_comp.info = result.info;
        prev.deinit(alloc.gpa);
    }
    txn.respond(.{ .Error = result.code });
}
