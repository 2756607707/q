const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const mem = @import("../../mem.zig");
const EventQueue = @import("../EventQueue.zig");
const Scene = @import("../Scene.zig");
const Connection = @import("../../network/Connection.zig");
const Assets = @import("../../data/Assets.zig");
const FileSystem = common.FileSystem;
const PlayerBasicComponent = @import("../component/player/PlayerBasicComponent.zig");
const PlayerDungeonComponent = @import("../component/player/PlayerDungeonComponent.zig");
const lord_gym = @import("../../network/handlers/lord_gym.zig");
const Io = std.Io;

const log = std.log.scoped(.lord_gym_flow);

const sub_type_lord_gym: i32 = 48;

const ArenaQuery = Scene.Query(&.{
    Scene.Entity,
    *Scene.Entity.ConfigComponent,
    *Scene.Entity.AttributeComponent,
});

fn nowSeconds(io: Io) i64 {
    return (std.Io.Clock.real).now(io).toSeconds();
}

fn entityLife(attr: *const Scene.Entity.AttributeComponent) i32 {
    const index: usize = @intCast(@intFromEnum(pb.EAttributeType.Life));
    if (index >= attr.attributes.len) return 0;
    return attr.attributes[index].current;
}

fn arenaEntitiesPresent(targets: ArenaQuery, monster_ids: []const i32) bool {
    var it = targets.iterator;
    while (it.next()) |comps| {
        const config = comps[1];
        for (monster_ids) |want| {
            if (want > 0 and config.config_id == want) return true;
        }
    }
    return false;
}

fn arenaCleared(targets: ArenaQuery, monster_ids: []const i32) bool {
    var it = targets.iterator;
    while (it.next()) |comps| {
        const config = comps[1];
        var matched = false;
        for (monster_ids) |want| {
            if (want > 0 and config.config_id == want) {
                matched = true;
                break;
            }
        }
        if (!matched) continue;
        if (entityLife(comps[2]) > 0) return false;
    }
    return true;
}

fn countArenaEntities(targets: ArenaQuery, monster_ids: []const i32) usize {
    var n: usize = 0;
    var it = targets.iterator;
    while (it.next()) |comps| {
        const config = comps[1];
        for (monster_ids) |want| {
            if (want > 0 and config.config_id == want) {
                n += 1;
                break;
            }
        }
    }
    return n;
}

/// Instances 3924..3927 are the traditional Lord Gym arenas (InstSubType 48).
/// The client begins a challenge with 16902 LordGymBeginRequest(gymId) and then
/// enters the entrance's instance, so the server already knows which gym the
/// run is for; dungeon.zig copies it onto the session.
pub fn onAfterSceneJoin(
    _: EventQueue.Dequeue(.after_scene_join),
    scene: *Scene,
    dungeon_comp: *PlayerDungeonComponent,
    targets: ArenaQuery,
    assets: *const Assets,
    io: Io,
) !void {
    const inst = assets.tables.instance_dungeon.getDataById(scene.instance_id) orelse return;
    if (inst.InstSubType != sub_type_lord_gym) return;
    if (dungeon_comp.info.current_instance_id != inst.Id) return;
    const row = lord_gym.gymRow(assets, dungeon_comp.lord_gym_id) orelse return;
    dungeon_comp.lord_gym_result_sent = false;
    if (dungeon_comp.lord_gym_started_sec <= 0) {
        dungeon_comp.lord_gym_started_sec = nowSeconds(io);
    }
    log.info("lord gym run start: gym {d} inst {d} monsters={d}", .{
        dungeon_comp.lord_gym_id,
        inst.Id,
        countArenaEntities(targets, row.MonsterList),
    });
}

/// A Lord Gym fight ends when every monster the row names is gone. The clear is
/// recorded so the info response reports the pass time and raises the group's
/// cleared difficulty.
pub fn onQuestEntityDead(
    event: EventQueue.Dequeue(.quest_entity_dead),
    targets: ArenaQuery,
    scene: *Scene,
    dungeon_comp: *PlayerDungeonComponent,
    basic_comp: *const PlayerBasicComponent,
    fs: *FileSystem,
    assets: *const Assets,
    alloc: mem.Alloc,
    io: Io,
) !void {
    if (dungeon_comp.lord_gym_id <= 0) return;
    if (dungeon_comp.lord_gym_result_sent) return;
    if (dungeon_comp.info.current_instance_id != scene.instance_id) return;
    const inst = assets.tables.instance_dungeon.getDataById(scene.instance_id) orelse return;
    if (inst.InstSubType != sub_type_lord_gym) return;
    const row = lord_gym.gymRow(assets, dungeon_comp.lord_gym_id) orelse return;
    if (row.MonsterList.len == 0) return;
    var is_a_row_monster = false;
    for (row.MonsterList) |want| {
        if (want > 0 and event.data.config_id == want) {
            is_a_row_monster = true;
            break;
        }
    }
    if (!is_a_row_monster) return;
    if (arenaEntitiesPresent(targets, row.MonsterList) and !arenaCleared(targets, row.MonsterList)) return;

    dungeon_comp.lord_gym_result_sent = true;
    const gym_id = dungeon_comp.lord_gym_id;
    const now = nowSeconds(io);
    const passed = lord_gym.recordClear(
        fs,
        alloc,
        assets,
        basic_comp.player_id,
        gym_id,
        now,
    ) catch |err| blk: {
        log.err("lord gym clear record failed for gym {d}: {t}", .{ gym_id, err });
        break :blk false;
    };
    log.info("lord gym clear: player {d} gym {d} recorded={}", .{
        basic_comp.player_id,
        gym_id,
        passed,
    });
}

