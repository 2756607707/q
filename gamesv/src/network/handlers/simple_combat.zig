const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const Transaction = @import("../handlers.zig").Transaction;
const Scene = @import("../../logic/Scene.zig");
const Connection = @import("../Connection.zig");
const EventQueue = @import("../../logic/EventQueue.zig");
const Assets = @import("../../data/Assets.zig");
const mem = @import("../../mem.zig");
const quest_runner = @import("../../logic/quest_runner.zig");
const PlayerQuestComponent = @import("../../logic/component/player/PlayerQuestComponent.zig");
const PlayerSideQuestComponent = @import("../../logic/component/player/PlayerSideQuestComponent.zig");
const PlayerDungeonComponent = @import("../../logic/component/player/PlayerDungeonComponent.zig");
const PlayerSceneComponent = @import("../../logic/component/player/PlayerSceneComponent.zig");
const PlayerBasicComponent = @import("../../logic/component/player/PlayerBasicComponent.zig");
const PlayerInventoryComponent = @import("../../logic/component/player/PlayerInventoryComponent.zig");
const PlayerWorldComponent = @import("../../logic/component/player/PlayerWorldComponent.zig");
const PlayerMailComponent = @import("../../logic/component/player/PlayerMailComponent.zig");
const PlayerPhoneComponent = @import("../../logic/component/player/PlayerPhoneComponent.zig");

const FileSystem = common.FileSystem;
const log = std.log.scoped(.simple_combat);

// KuroSimpleCombat is a client-hosted wave-combat system: LevelPlayData binds
// the gameplay with BindSystems=["KuroSimpleCombat"] and the client's
// KscController + FinalBattleSubController resolve every hit locally. Every
// kill, trap trigger and self-destruct is then reported here as
// EntityDieCtxMap{net_id -> SimpleCombatEntityDieContext}.
//
// The server owns no monsters for this system, so the only work left is to
// route each reported net id back into the quest/route kill bookkeeping of the
// scene entity it belongs to, and to answer. Without a response the client's
// Net.Call never settles and the wave UI stays locked.
pub fn onSimpleCombatEntityDieRequest(
    txn: *Transaction(pb.SimpleCombatEntityDieRequest),
    scene: *Scene,
    quest_comp: *PlayerQuestComponent,
    side_quest: *PlayerSideQuestComponent,
    scene_comp: *PlayerSceneComponent,
    dungeon_comp: *PlayerDungeonComponent,
    basic_comp: *const PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    world_comp: *PlayerWorldComponent,
    mail_comp: *PlayerMailComponent,
    phone_comp: *PlayerPhoneComponent,
    assets: *const Assets,
    conn: *Connection,
    fs: *FileSystem,
    events: *EventQueue,
    alloc: mem.Alloc,
    io: std.Io,
) !void {
    var routed: usize = 0;
    for (txn.message.EntityDieCtxMap.items) |entry| {
        const net_id = entry.key;
        if (net_id <= 0) continue;
        const index = scene.net_id_map.get(net_id) orelse continue;
        const config_id = scene.entities.items(.config)[index].config_id;

        var main_ctx = baseCtx(scene, quest_comp, scene_comp, basic_comp, conn, fs, assets, events, alloc, io);
        main_ctx.dungeon_comp = dungeon_comp;
        main_ctx.inventory_comp = inventory_comp;
        main_ctx.world_comp = world_comp;
        main_ctx.mail_comp = mail_comp;
        main_ctx.phone_comp = phone_comp;
        main_ctx.sibling = &side_quest.quest;
        main_ctx.side_quest_comp = side_quest;
        if (quest_comp.active) {
            quest_runner.onEntityDead(main_ctx, config_id, net_id) catch |err| {
                log.err("kill {d} net {d} not routed: {t}", .{ config_id, net_id, err });
            };
            routed += 1;
        }

        var side_ctx = baseCtx(scene, &side_quest.quest, scene_comp, basic_comp, conn, fs, assets, events, alloc, io);
        side_ctx.side = true;
        side_ctx.dungeon_comp = dungeon_comp;
        side_ctx.inventory_comp = inventory_comp;
        side_ctx.world_comp = world_comp;
        side_ctx.mail_comp = mail_comp;
        side_ctx.phone_comp = phone_comp;
        side_ctx.sibling = quest_comp;
        side_ctx.side_quest_comp = side_quest;
        quest_runner.onEntityDead(side_ctx, config_id, net_id) catch |err| {
            log.err("side kill {d} net {d} not routed: {t}", .{ config_id, net_id, err });
        };
        routed += 1;
    }
    if (routed == 0 and txn.message.EntityDieCtxMap.items.len != 0) {
        log.warn("simple combat die report had no live scene entity ({d} entries)", .{txn.message.EntityDieCtxMap.items.len});
    }
    txn.respond(.{ .ErrorCode = .Success });
}

fn baseCtx(
    scene: *Scene,
    quest_comp: *PlayerQuestComponent,
    scene_comp: *PlayerSceneComponent,
    basic_comp: *const PlayerBasicComponent,
    conn: *Connection,
    fs: *FileSystem,
    assets: *const Assets,
    events: *EventQueue,
    alloc: mem.Alloc,
    io: std.Io,
) quest_runner.Ctx {
    return .{
        .qc = quest_comp,
        .scene = scene,
        .scene_comp = scene_comp,
        .basic_comp = basic_comp,
        .conn = conn,
        .fs = fs,
        .assets = assets,
        .events = events,
        .alloc = alloc,
        .io = io,
    };
}
