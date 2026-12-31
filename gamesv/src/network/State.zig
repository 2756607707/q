const State = @This();
const std = @import("std");
const common = @import("common");
const mem = @import("../mem.zig");

const Io = std.Io;
const Allocator = std.mem.Allocator;
const FileSystem = common.FileSystem;
const Assets = @import("../data/Assets.zig");
const Connection = @import("Connection.zig");
const ArenaAllocator = std.heap.ArenaAllocator;
const Scene = @import("../logic/Scene.zig");
const PlayerID = @import("../logic/PlayerID.zig");
const PlayerComponentStorage = @import("../logic/component/player/PlayerComponentStorage.zig");
const BuffTimerScheduler = @import("../logic/schedulers/BuffTimerScheduler.zig");
const DirtySaveQueue = @import("../logic/schedulers/DirtySaveQueue.zig");

const log = std.log.scoped(.state);

fs: *FileSystem,
conn: *Connection,
assets: *const Assets,
arena: ArenaAllocator,
player_id: PlayerID,
player_components: PlayerComponentStorage,
scene: ?Scene,
buff_timers: BuffTimerScheduler,
dirty_saves: DirtySaveQueue,
quest_next_tick_ms: i64 = 0,

pub fn init(
    gpa: Allocator,
    fs: *FileSystem,
    conn: *Connection,
    assets: *const Assets,
    pcs: PlayerComponentStorage,
    player_id: i32,
) State {
    return .{
        .fs = fs,
        .conn = conn,
        .arena = .init(gpa),
        .assets = assets,
        .player_components = pcs,
        .player_id = .{ .id = player_id },
        .scene = null,
        .buff_timers = .{},
        .dirty_saves = .{},
        .quest_next_tick_ms = 0,
    };
}

pub fn deinit(s: *State, gpa: Allocator, io: Io, fs: *FileSystem) void {
    const now_ms = (Io.Clock.awake).now(io).toMilliseconds();
    if (s.scene) |*scene| {
        if (s.assets.tables.instance_dungeon.getDataById(scene.instance_id)) |dungeon| {
            if (dungeon.InstType == 1) {
                const slice = scene.entities.slice();
                for (slice.items(.config), slice.items(.attribute), slice.items(.entity_id)) |config, maybe_attr, entity| {
                    if (config.entity_type != .player or config.config_type != .character) continue;
                    // Mecha avatars carry the owner's BindToRole as config_id, so
                    // they would write the suit's energy over the role's own value.
                    if (config.entity_sub_type == .mecha) continue;
                    if (scene.plot_party) |party| {
                        if (std.mem.indexOfScalar(i64, party.temporary, entity.net_id) != null) continue;
                    }
                    const attr = maybe_attr orelse continue;
                    const role = s.player_components.role.role_map.getPtr(config.config_id) orelse continue;
                    const energy = attr.attributes[@intFromEnum(@import("proto").pb.EAttributeType.Energy)].current;
                    if (role.world_energy == energy) continue;
                    role.world_energy = energy;
                    s.dirty_saves.markRole(gpa, config.config_id, now_ms) catch |err| {
                        log.err("failed to queue world energy save: {t}", .{err});
                    };
                }
            }
        }
        DirtySaveQueue.saveAllBuffs(
            gpa,
            fs,
            scene,
            &s.buff_timers,
            s.assets,
            now_ms,
        ) catch |err| {
            log.err("failed to save buff durations during session cleanup: {t}", .{err});
        };
    }
    s.dirty_saves.flush(
        gpa,
        fs,
        &s.player_components.role,
        &s.player_components.weapon,
        if (s.scene) |*scene| scene else null,
        &s.buff_timers,
        s.assets,
        now_ms,
    ) catch |err| {
        log.err("failed to flush dirty saves during session cleanup: {t}", .{err});
    };

    s.dirty_saves.deinit(gpa);
    s.buff_timers.deinit(gpa);
    s.arena.deinit();
    s.player_components.deinit(gpa);
    if (s.scene) |*scene| scene.deinit(gpa, fs);
}

pub fn extract(s: *State, gpa: Allocator, io: Io, comptime T: type) !T {
    if (T == Io) return io;
    if (T == *FileSystem) return s.fs;
    if (T == *Connection) return s.conn;
    if (T == *const Assets) return s.assets;
    if (T == PlayerID) return s.player_id;
    if (T == mem.Alloc) return .{
        .gpa = gpa,
        .arena = s.arena.allocator(),
    };

    if (T == *?Scene) return &s.scene;
    if (T == ?*Scene) return if (s.scene) |*scene| scene else null;
    if (T == *Scene) return &(s.scene orelse return error.NotInScene);
    if (T == *BuffTimerScheduler) return &s.buff_timers;
    if (T == *DirtySaveQueue) return &s.dirty_saves;

    const is_struct = comptime std.meta.activeTag(@typeInfo(T)) == .@"struct";

    if (is_struct and @hasDecl(T, "scene_query_types")) {
        if (s.scene) |*scene| {
            return .{
                .iterator = .{
                    .entities = &scene.entities,
                    .net_id_map = &scene.net_id_map,
                },
            };
        } else {
            return error.NotInScene;
        }
    }

    if (comptime PlayerComponentStorage.hasComponent(T)) return s.player_components.extract(T);
    if (T == *State) return s;

    @compileError("the type '" ++ @typeName(T) ++ "' can't be extracted out of State");
}
