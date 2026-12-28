const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const mem = @import("../../mem.zig");
const Assets = @import("../../data/Assets.zig");
const Connection = @import("../../network/Connection.zig");
const EventQueue = @import("../EventQueue.zig");
const Io = std.Io;
const Scene = @import("../Scene.zig");
const PlayerBasicComponent = @import("../component/player/PlayerBasicComponent.zig");
const PlayerDungeonComponent = @import("../component/player/PlayerDungeonComponent.zig");
const PlayerInventoryComponent = @import("../component/player/PlayerInventoryComponent.zig");
const PlayerRoleComponent = @import("../component/player/PlayerRoleComponent.zig");
const PlayerWeaponComponent = @import("../component/player/PlayerWeaponComponent.zig");
const cyberpunk = @import("../helpers/cyberpunk.zig");

const FileSystem = common.FileSystem;
const log = std.log.scoped(.cyberpunk);

// InstanceDungeon 6090 is the AdamSmasher arena. Both hooks below are no-ops in
// any other instance, so they cost one table lookup per scene join / kill.

pub fn onAfterSceneJoin(
    _: EventQueue.Dequeue(.after_scene_join),
    scene: *Scene,
    dungeon_comp: *PlayerDungeonComponent,
    basic_comp: *const PlayerBasicComponent,
    conn: *Connection,
    fs: *FileSystem,
    assets: *const Assets,
    alloc: mem.Alloc,
    io: Io,
) !void {
    const inst = assets.tables.instance_dungeon.getDataById(scene.instance_id) orelse return;
    const entry_row = cyberpunk.stageRowForInstance(assets, inst.Id) orelse return;
    if (entry_row.ActivityId <= 0) return;
    if (dungeon_comp.info.current_instance_id != inst.Id) return;

    // The enter request carries the stage; a reconnect lands in 6090 without
    // one, so adopt the lowest difficulty of the activity and start the clock
    // at the join (a reconnect is a fresh attempt anyway).
    if (dungeon_comp.cyberpunk_stage_id <= 0) {
        const fallback = cyberpunk.activeStageId(dungeon_comp, inst.Id, assets);
        cyberpunk.beginRun(dungeon_comp, fallback, Io.Clock.real.now(io).toSeconds());
    }

    // Count what the scene already holds BEFORE spawning: the spawn pass skips
    // any config already present, so `present + spawned` is the arena's full
    // size. Counting after the spawn would double-count the new entities.
    const present = cyberpunk.arenaLiveCount(scene);
    const spawned = cyberpunk.spawnArenaMonsters(scene, fs, assets, conn, basic_comp, alloc, io, inst) catch |err| {
        log.err("failed to spawn arena monsters in inst {d}: {t}", .{ inst.Id, err });
        return;
    };
    dungeon_comp.cyberpunk_expected_monsters = spawned + present;
    dungeon_comp.cyberpunk_kills = 0;
    log.info("arena inst {d} stage {d}: spawned {d}, {d} already live", .{
        inst.Id, dungeon_comp.cyberpunk_stage_id, spawned, present,
    });
}

pub fn onQuestEntityDead(
    event: EventQueue.Dequeue(.quest_entity_dead),
    targets: cyberpunk.ArenaQuery,
    dungeon_comp: *PlayerDungeonComponent,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    role_comp: *PlayerRoleComponent,
    weapon_comp: *PlayerWeaponComponent,
    events: *EventQueue,
    conn: *Connection,
    fs: *FileSystem,
    assets: *const Assets,
    alloc: mem.Alloc,
    io: Io,
) !void {
    if (dungeon_comp.cyberpunk_stage_id <= 0) return;
    if (dungeon_comp.cyberpunk_result_sent) return;
    if (dungeon_comp.cyberpunk_expected_monsters <= 0) return;
    if (event.data.config_id < cyberpunk.stageEntityFirst() or
        event.data.config_id > cyberpunk.stageEntityLast()) return;

    dungeon_comp.cyberpunk_kills += 1;
    if (dungeon_comp.cyberpunk_kills < dungeon_comp.cyberpunk_expected_monsters) return;
    // The count must also agree with the scene when it is available: a kill on
    // an already-dead entity is reported by both damage.zig and fsm.zig.
    if (!cyberpunk.arenaCleared(targets) and cyberpunk.arenaEntitiesPresent(targets)) return;

    dungeon_comp.cyberpunk_result_sent = true;
    const stage_id = dungeon_comp.cyberpunk_stage_id;
    const started = dungeon_comp.cyberpunk_started_sec;
    const now_sec = Io.Clock.real.now(io).toSeconds();
    var pass_time: i32 = 0;
    if (started > 0 and now_sec >= started) {
        pass_time = std.math.cast(i32, now_sec - started) orelse std.math.maxInt(i32);
    }

    const result = cyberpunk.recordPass(alloc.arena, fs, assets, basic_comp.player_id, stage_id, pass_time, now_sec) catch |err| {
        log.err("arena pass record failed for stage {d}: {t}", .{ stage_id, err });
        return;
    };

    var granted: cyberpunk.GrantedReward = .{};
    const ctx: cyberpunk.RewardContext = .{
        .conn = conn,
        .alloc = alloc,
        .io = io,
        .fs = fs,
        .assets = assets,
        .events = events,
        .inventory_comp = inventory_comp,
        .basic_comp = basic_comp,
        .role_comp = role_comp,
        .weapon_comp = weapon_comp,
    };
    if (result.exchange_reward_id > 0) {
        granted = cyberpunk.grantExchangeReward(ctx, result.exchange_reward_id) catch |err| blk: {
            log.err("arena reward grant failed for stage {d}: {t}", .{ stage_id, err });
            break :blk .{};
        };
    }

    cyberpunk.pushResult(
        conn,
        alloc,
        io,
        stage_id,
        true,
        pass_time,
        result.new_record,
        false,
        granted.items.items,
    ) catch |err| {
        log.err("arena result push failed for stage {d}: {t}", .{ stage_id, err });
    };

    log.info("arena cleared: player {d} stage {d} time={d}s first={} newRecord={} rewards={d}", .{
        basic_comp.player_id,
        stage_id,
        pass_time,
        result.first_clear,
        result.new_record,
        granted.items.items.len,
    });
}
