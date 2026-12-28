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
const RoleStats = @import("../helpers/role_stats.zig");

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
    );
    ctx.echo_comp = echo_comp;
    ctx.dungeon_comp = dungeon_comp;
    ctx.sibling = &side_quest.quest;
    ctx.side_quest_comp = side_quest;
    try quest_runner.tick(ctx);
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
    );
    side_ctx.side = true;
    side_ctx.dungeon_comp = dungeon_comp;
    side_ctx.sibling = quest_comp;
    side_ctx.side_quest_comp = side_quest;
    quest_runner.tick(side_ctx) catch |err| {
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
    );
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
    );
    side_ctx.side = true;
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
) !void {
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
    );
    side_ctx.side = true;
    side_ctx.sibling = quest_comp;
    side_ctx.side_quest_comp = side_quest;
    quest_runner.onEntityDead(side_ctx, event.data.config_id, event.data.net_id) catch |err| {
        std.log.scoped(.quest).err("failed to handle side entity death: {t}", .{err});
    };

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
    if (event.data.quest_id != 0) {
        if (ledger_comp.info.hasRewarded(event.data.quest_id)) return;

        // Record the payout before granting it. A crash after the inventory
        // write cannot pay the same quest twice on relog.
        try ledger_comp.info.addRewarded(alloc.gpa, event.data.quest_id);
        quest_runner.saveQuestInfo(fs, alloc, ledger_comp) catch |err| {
            ledger_comp.info.removeRewarded(alloc.gpa, event.data.quest_id);
            return err;
        };
    }

    var out: quest_reward.Outcome = .{};
    const granted = quest_reward.grant(
        alloc,
        fs,
        assets,
        events,
        inventory_comp,
        basic_comp,
        role_comp,
        weapon_comp,
        event.data.reward_id,
        &out,
    ) catch |err| {
        if (!out.mutated and event.data.quest_id != 0) {
            ledger_comp.info.removeRewarded(alloc.gpa, event.data.quest_id);
            quest_runner.saveQuestInfo(fs, alloc, ledger_comp) catch |save_err| {
                std.log.scoped(.quest).err(
                    "failed to roll back reward ledger for quest {d}: {t}",
                    .{ event.data.quest_id, save_err },
                );
            };
        }
        std.log.scoped(.quest).err(
            "failed to grant reward {d} for quest {d}: {t}",
            .{ event.data.reward_id, event.data.quest_id, err },
        );
        return err;
    };
    if (!granted) {
        std.log.scoped(.quest).warn(
            "reward {d} for quest {d} resolves to no items",
            .{ event.data.reward_id, event.data.quest_id },
        );
    }

    try quest_reward.saveInventory(alloc, fs, inventory_comp);
    if (out.basic_mutated) try quest_reward.saveBasic(alloc, fs, basic_comp);
    try quest_reward.pushOutcome(&out, conn, alloc, io, basic_comp);

    if (out.new_roles.items.len != 0) {
        var role_list: std.ArrayList(pb.RoleInfo) = .empty;
        for (out.new_roles.items) |role_id| {
            const role_info = role_comp.role_map.getPtr(role_id) orelse continue;
            try role_list.append(alloc.arena, try RoleStats.toClientRoleInfo(
                alloc.gpa,
                alloc.arena,
                assets,
                role_comp,
                role_id,
                role_info,
                weapon_comp,
                echo_comp,
            ));
        }
        if (role_list.items.len != 0) {
            try conn.push(alloc.gpa, io, pb.PbGetRoleListNotify{ .RoleList = role_list });
        }
    }
}
