const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const mem = @import("../../mem.zig");
const Transaction = @import("../handlers.zig").Transaction;
const Assets = @import("../../data/Assets.zig");
const PlayerSheriffComponent = @import("../../logic/component/player/PlayerSheriffComponent.zig");
const PlayerBasicComponent = @import("../../logic/component/player/PlayerBasicComponent.zig");
const PlayerInventoryComponent = @import("../../logic/component/player/PlayerInventoryComponent.zig");
const PlayerQuestComponent = @import("../../logic/component/player/PlayerQuestComponent.zig");
const PlayerSideQuestComponent = @import("../../logic/component/player/PlayerSideQuestComponent.zig");
const PlayerEchoComponent = @import("../../logic/component/player/PlayerEchoComponent.zig");
const sheriff_helper = @import("../../logic/helpers/sheriff.zig");

const FileSystem = common.FileSystem;

fn makeContext(
    txn_conn: *@import("../../network/Connection.zig"),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
    echo_comp: *const PlayerEchoComponent,
    sheriff_comp: *PlayerSheriffComponent,
) sheriff_helper.Context {
    return .{
        .alloc = alloc,
        .fs = fs,
        .assets = assets,
        .conn = txn_conn,
        .io = io,
        .sheriff_comp = sheriff_comp,
        .basic_comp = basic_comp,
        .inventory_comp = inventory_comp,
        .quest_comp = quest_comp,
        .side_quest_comp = side_quest_comp,
        .echo_comp = echo_comp,
    };
}

pub fn onSheriffZoneInfoRequest(
    txn: *Transaction(pb.SheriffZoneInfoRequest),
    assets: *const Assets,
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
    echo_comp: *const PlayerEchoComponent,
    sheriff_comp: *PlayerSheriffComponent,
) !void {
    const ctx = makeContext(
        txn.conn,
        alloc,
        io,
        fs,
        assets,
        basic_comp,
        inventory_comp,
        quest_comp,
        side_quest_comp,
        echo_comp,
        sheriff_comp,
    );
    const zones = try sheriff_helper.buildZoneInfos(&ctx, txn.message.ZoneIds.items);
    txn.respond(.{
        .errorCode = .Success,
        .ZoneInfos = zones,
    });
}
