const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const State = @import("../../network/State.zig");
const Scene = @import("../Scene.zig");
const EventQueue = @import("../EventQueue.zig");
const Connection = @import("../../network/Connection.zig");
const Assets = @import("../../data/Assets.zig");
const mem = @import("../../mem.zig");
const quest_runner = @import("../quest_runner.zig");
const quest_flow = @import("../helpers/quest_flow.zig");
const quest_reward = @import("../helpers/quest_reward.zig");
const achievement = @import("../helpers/achievement.zig");
const daily_progress = @import("../helpers/daily_progress.zig");
const world_spawn = @import("../helpers/world_spawn.zig");
const level_play_range = @import("../helpers/level_play_range.zig");
const level_play_nodes = @import("../helpers/level_play_nodes.zig");
const AchievementInfo = @import("../../fs/AchievementInfo.zig");
const PlayerQuestComponent = @import("../component/player/PlayerQuestComponent.zig");
const PlayerSideQuestComponent = @import("../component/player/PlayerSideQuestComponent.zig");
const PlayerDungeonComponent = @import("../component/player/PlayerDungeonComponent.zig");
const PlayerSceneComponent = @import("../component/player/PlayerSceneComponent.zig");
const PlayerBasicComponent = @import("../component/player/PlayerBasicComponent.zig");
const PlayerInventoryComponent = @import("../component/player/PlayerInventoryComponent.zig");
const PlayerWorldComponent = @import("../component/player/PlayerWorldComponent.zig");
const PlayerRoleComponent = @import("../component/player/PlayerRoleComponent.zig");
const PlayerWeaponComponent = @import("../component/player/PlayerWeaponComponent.zig");
const PlayerEchoComponent = @import("../component/player/PlayerEchoComponent.zig");
const PlayerMailComponent = @import("../component/player/PlayerMailComponent.zig");
const PlayerPhoneComponent = @import("../component/player/PlayerPhoneComponent.zig");
const RoleStats = @import("../helpers/role_stats.zig");
const PlayerMapComponent = @import("../component/player/PlayerMapComponent.zig");

const FileSystem = common.FileSystem;

fn buildCtx(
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
    inventory_comp: ?*PlayerInventoryComponent,
    world_comp: ?*PlayerWorldComponent,
    map_comp: ?*const PlayerMapComponent,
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
        .inventory_comp = inventory_comp,
        .world_comp = world_comp,
        .map_comp = map_comp,
    };
}

pub fn onQuestTick(
    event: EventQueue.Dequeue(.quest_tick),
    events: *EventQueue,
    scene: *Scene,
    quest_comp: *PlayerQuestComponent,
    side_quest: *PlayerSideQuestComponent,
    echo_comp: *PlayerEchoComponent,
    dungeon_comp: *PlayerDungeonComponent,
    scene_comp: *PlayerSceneComponent,
    basic_comp: *const PlayerBasicComponent,
    conn: *Connection,
    fs: *FileSystem,
    assets: *const Assets,
    alloc: mem.Alloc,
    io: std.Io,
    inventory_comp: *PlayerInventoryComponent,
    world_comp: *PlayerWorldComponent,
    mail_comp: *PlayerMailComponent,
    phone_comp: *PlayerPhoneComponent,
    map_comp: *PlayerMapComponent,
) !void {
    _ = event;
    var ctx = buildCtx(
        scene,
        quest_comp,
        scene_comp,
        basic_comp,
        conn,
        fs,
        assets,
        events,
        alloc,
        io,
        inventory_comp,
        world_comp,
        map_comp,
    );
    ctx.mail_comp = mail_comp;
    ctx.phone_comp = phone_comp;
    ctx.echo_comp = echo_comp;
    ctx.dungeon_comp = dungeon_comp;
    ctx.sibling = &side_quest.quest;
    ctx.side_quest_comp = side_quest;
    if (!try quest_runner.tickDungeon(ctx, dungeon_comp)) try quest_runner.tick(ctx);
    // World spawn had no caller: onSceneJoin placed the first batch, then
    // nothing ever refreshed it, so moving out of the 30km radius left the
    // world empty and captured monsters never expired. Throttled to its own
    // 2s interval so it runs alongside the 500ms quest tick.
    const now_ms = (std.Io.Clock.awake).now(io).toMilliseconds();
    if (now_ms >= world_comp.next_tick_ms) {
        world_spawn.tick(.{
            .scene = scene,
            .world_comp = world_comp,
            .basic_comp = @constCast(basic_comp),
            .inventory_comp = inventory_comp,
            .conn = conn,
            .fs = fs,
            .assets = assets,
            .alloc = alloc,
            .io = io,
        }) catch |err| {
            std.log.scoped(.world).warn("world spawn tick failed: {t}", .{err});
        };
        // LevelPlay range Enter/Leave: the client only fills its processing
        // set from these notifies, so riding the same 2s gate keeps the anchor
        // cell scan off the 500ms path.
        level_play_range.tick(.{
            .scene = scene,
            .world_comp = world_comp,
            .basic_comp = basic_comp,
            .qc = quest_comp,
            .side = side_quest,
            .dungeon_comp = dungeon_comp,
            .inventory_comp = inventory_comp,
            .conn = conn,
            .fs = fs,
            .assets = assets,
            .alloc = alloc,
            .io = io,
        }) catch |err| {
            std.log.scoped(.level_play_range).warn("level play range tick failed: {t}", .{err});
        };
        // Child-quest nodes the client cannot complete itself (CheckEntityState,
        // Kill, DoInteract, ...): its node subclasses only render progress and
        // never call SubmitNode, so the tree stops on them. Drive the trees the
        // player is standing in from the same 2 s gate.
        level_play_nodes.tickInScene(.{
            .assets = assets,
            .scene = scene,
            .qc = quest_comp,
            .basic_comp = basic_comp,
            .world_comp = world_comp,
            .dungeon_comp = dungeon_comp,
            .inventory_comp = inventory_comp,
            .conn = conn,
            .alloc = alloc,
            .io = io,
        }, world_comp.level_play_inside_now.items) catch |err| {
            std.log.scoped(.level_play_nodes).warn("level play node tick failed: {t}", .{err});
        };
    }
    if (scene_comp.last_scene_info.instance_id == scene.instance_id) try quest_runner.promptStoryDungeon(ctx, dungeon_comp);
    quest_flow.detectFlowStart(
        assets,
        alloc.gpa,
        fs,
        alloc.arena,
        scene.player_id,
        quest_comp,
        side_quest,
        io,
    );

    if (scene_comp.last_scene_info.instance_id != scene.instance_id) return;
    var side_ctx = buildCtx(
        scene,
        &side_quest.quest,
        scene_comp,
        basic_comp,
        conn,
        fs,
        assets,
        events,
        alloc,
        io,
        inventory_comp,
        world_comp,
        map_comp,
    );
    side_ctx.side = true;
    side_ctx.mail_comp = mail_comp;
    side_ctx.phone_comp = phone_comp;
    side_ctx.dungeon_comp = dungeon_comp;
    side_ctx.sibling = quest_comp;
    side_ctx.side_quest_comp = side_quest;
    if (!try quest_runner.tickDungeon(side_ctx, dungeon_comp)) quest_runner.tick(side_ctx) catch |err| {
        std.log.scoped(.quest).err("failed to tick side quest: {t}", .{err});
    };
    try quest_runner.promptSideDungeon(side_ctx, dungeon_comp);
    quest_flow.detectFlowStart(
        assets,
        alloc.gpa,
        fs,
        alloc.arena,
        scene.player_id,
        quest_comp,
        side_quest,
        io,
    );
    quest_flow.syncQuestUiOnTick(
        alloc.arena,
        alloc.gpa,
        fs,
        assets,
        conn,
        io,
        scene.player_id,
        basic_comp,
        quest_comp,
        side_quest,
        scene.instance_id,
        world_comp,
    );
}

pub fn onQuestResume(
    event: EventQueue.Dequeue(.quest_resume),
    events: *EventQueue,
    scene: *Scene,
    quest_comp: *PlayerQuestComponent,
    side_quest: *PlayerSideQuestComponent,
    scene_comp: *PlayerSceneComponent,
    basic_comp: *const PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    world_comp: *PlayerWorldComponent,
    conn: *Connection,
    fs: *FileSystem,
    assets: *const Assets,
    alloc: mem.Alloc,
    io: std.Io,
    mail_comp: *PlayerMailComponent,
    phone_comp: *PlayerPhoneComponent,
    map_comp: *PlayerMapComponent,
) !void {
    _ = event;
    var ctx = buildCtx(
        scene,
        quest_comp,
        scene_comp,
        basic_comp,
        conn,
        fs,
        assets,
        events,
        alloc,
        io,
        inventory_comp,
        world_comp,
        map_comp,
    );
    ctx.mail_comp = mail_comp;
    ctx.phone_comp = phone_comp;
    ctx.sibling = &side_quest.quest;
    ctx.side_quest_comp = side_quest;
    if (scene_comp.last_scene_info.instance_id != scene.instance_id) return;
    try quest_runner.onSceneLoaded(ctx);
    try quest_runner.resumeFlow(ctx);

    if (scene_comp.last_scene_info.instance_id != scene.instance_id) return;
    var side_ctx = buildCtx(
        scene,
        &side_quest.quest,
        scene_comp,
        basic_comp,
        conn,
        fs,
        assets,
        events,
        alloc,
        io,
        inventory_comp,
        world_comp,
        map_comp,
    );
    side_ctx.side = true;
    side_ctx.mail_comp = mail_comp;
    side_ctx.phone_comp = phone_comp;
    side_ctx.sibling = quest_comp;
    side_ctx.side_quest_comp = side_quest;
    quest_runner.resumeFlow(side_ctx) catch |err| {
        std.log.scoped(.quest).err("failed to resume side quest: {t}", .{err});
    };
}

pub fn onQuestEntityDead(
    event: EventQueue.Dequeue(.quest_entity_dead),
    events: *EventQueue,
    scene: *Scene,
    quest_comp: *PlayerQuestComponent,
    side_quest: *PlayerSideQuestComponent,
    scene_comp: *PlayerSceneComponent,
    basic_comp: *const PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    world_comp: *PlayerWorldComponent,
    conn: *Connection,
    fs: *FileSystem,
    assets: *const Assets,
    alloc: mem.Alloc,
    io: std.Io,
    map_comp: *PlayerMapComponent,
) !void {
    const dead_index = scene.net_id_map.get(event.data.net_id) orelse {
        std.log.scoped(.quest).debug("ignored quest_entity_dead for entity {d} not in scene {d}", .{
            event.data.net_id,
            scene.instance_id,
        });
        return;
    };
    if (scene.entities.items(.config)[dead_index].entity_type != .monster) return;

    var ctx = buildCtx(
        scene,
        quest_comp,
        scene_comp,
        basic_comp,
        conn,
        fs,
        assets,
        events,
        alloc,
        io,
        inventory_comp,
        world_comp,
        map_comp,
    );
    ctx.sibling = &side_quest.quest;
    ctx.side_quest_comp = side_quest;
    try quest_runner.onEntityDead(ctx, event.data.config_id, event.data.net_id);

    var side_ctx = buildCtx(
        scene,
        &side_quest.quest,
        scene_comp,
        basic_comp,
        conn,
        fs,
        assets,
        events,
        alloc,
        io,
        inventory_comp,
        world_comp,
        map_comp,
    );
    side_ctx.side = true;
    side_ctx.sibling = quest_comp;
    side_ctx.side_quest_comp = side_quest;
    quest_runner.onEntityDead(side_ctx, event.data.config_id, event.data.net_id) catch |err| {
        std.log.scoped(.quest).err("failed to handle side entity death: {t}", .{err});
    };

    // Ambient world monsters carry their own reward/echo-capture drop and
    // respawn timer; without this the kill only reached the quest bookkeeping.
    // Non-ambient deaths (quest spawns, other players' entities) fall through
    // inside onEntityDead's findSpawnedIndex miss.
    world_spawn.onEntityDead(.{
        .scene = scene,
        .world_comp = world_comp,
        .basic_comp = @constCast(basic_comp),
        .inventory_comp = inventory_comp,
        .conn = conn,
        .fs = fs,
        .assets = assets,
        .alloc = alloc,
        .io = io,
    }, event.data.net_id);

    var scratch_state = std.heap.ArenaAllocator.init(alloc.gpa);
    defer scratch_state.deinit();
    const scratch = scratch_state.allocator();
    var ach_info = achievement.loadInfo(scratch, fs, basic_comp.player_id) catch |err| blk: {
        std.log.scoped(.achievement).warn("failed to load achievement info for dead entity: {t}", .{err});
        break :blk AchievementInfo{};
    };
    const ach_ctx: achievement.Context = .{
        .alloc = alloc,
        .fs = fs,
        .assets = assets,
        .conn = conn,
        .io = io,
        .inventory_comp = inventory_comp,
        .basic_comp = @constCast(basic_comp),
        .player_id = basic_comp.player_id,
        .scratch = scratch,
    };
    achievement.reportKill(
        &ach_ctx,
        &ach_info,
        event.data.config_id,
        scene.instance_id,
        achievement.nowSeconds(io),
    ) catch |err| {
        std.log.scoped(.achievement).err("failed to report kill achievement progress for config {d}: {t}", .{
            event.data.config_id,
            err,
        });
    };

    daily_progress.bump(.{
        .gpa = alloc.gpa,
        .arena = alloc.arena,
        .fs = fs,
        .player_id = basic_comp.player_id,
    }, .kill, 1);
}

pub fn onQuestReward(
    event: EventQueue.Dequeue(.quest_reward),
    events: *EventQueue,
    conn: *Connection,
    fs: *FileSystem,
    alloc: mem.Alloc,
    assets: *const Assets,
    inventory_comp: *PlayerInventoryComponent,
    basic_comp: *PlayerBasicComponent,
    role_comp: *PlayerRoleComponent,
    weapon_comp: *PlayerWeaponComponent,
    echo_comp: *PlayerEchoComponent,
    quest_comp: *PlayerQuestComponent,
    side_quest: *PlayerSideQuestComponent,
    io: std.Io,
) !void {
    if (event.data.reward_id == 0) return;

    const ledger_comp = if (event.data.side) &side_quest.quest else quest_comp;
    if (event.data.quest_id != 0 and ledger_comp.info.hasRewarded(event.data.quest_id)) return;

    var stage = try quest_reward.initStaged(alloc.gpa, inventory_comp, basic_comp);
    defer quest_reward.deinitStage(&stage, alloc.gpa);
    const granted = try quest_reward.grantStaged(
        alloc,
        fs,
        assets,
        events,
        role_comp,
        weapon_comp,
        &stage,
        event.data.reward_id,
    );
    if (!granted) {
        std.log.scoped(.quest).warn(
            "reward {d} for quest {d} resolves to no items",
            .{ event.data.reward_id, event.data.quest_id },
        );
        return;
    }

    if (event.data.quest_id != 0) {
        const uid = ledger_comp.player_id;
        var new_rewarded: []i32 = &.{};
        var ledger_allocated = false;
        var ledger_committed = false;
        defer if (ledger_allocated and !ledger_committed) alloc.gpa.free(new_rewarded);
        if (!ledger_comp.info.hasRewarded(event.data.quest_id)) {
            new_rewarded = try alloc.gpa.alloc(i32, ledger_comp.info.rewarded.len + 1);
            ledger_allocated = true;
            @memcpy(new_rewarded[0..ledger_comp.info.rewarded.len], ledger_comp.info.rewarded);
            new_rewarded[ledger_comp.info.rewarded.len] = event.data.quest_id;
        }
        var next_ledger = ledger_comp.info;
        next_ledger.rewarded = new_rewarded;
        const ledger_save: @import("common").FileSystem.Save = .{
            .path = try std.fmt.allocPrint(alloc.arena, "player/{d}/{s}", .{ uid, ledger_comp.data_path }),
            .content = try @import("../../fs/file_util.zig").serializeZon(alloc.arena, next_ledger),
        };
        try quest_reward.commitStage(
            alloc,
            fs,
            assets,
            events,
            inventory_comp,
            basic_comp,
            role_comp,
            weapon_comp,
            &stage,
            &.{ledger_save},
        );
        if (ledger_allocated) {
            if (ledger_comp.info.rewarded.len != 0) alloc.gpa.free(ledger_comp.info.rewarded);
            ledger_comp.info.rewarded = new_rewarded;
            ledger_committed = true;
        }
    } else {
        try quest_reward.commitStage(
            alloc,
            fs,
            assets,
            events,
            inventory_comp,
            basic_comp,
            role_comp,
            weapon_comp,
            &stage,
            &.{},
        );
    }
    try quest_reward.pushOutcome(&stage.out, conn, alloc, io, basic_comp);
    quest_reward.pushNewRoles(
        alloc,
        conn,
        io,
        assets,
        role_comp,
        weapon_comp,
        echo_comp,
        stage.out.new_roles.items,
    );
}
