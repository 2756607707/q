const PlayerDungeonComponent = @This();
const std = @import("std");
const common = @import("common");
const file_util = @import("../../../fs/file_util.zig");

const DungeonInfo = @import("../../../fs/DungeonInfo.zig");
const Allocator = std.mem.Allocator;
const FileSystem = common.FileSystem;

player_id: i32,
info: DungeonInfo,
// Session-only routing for InstTeleportNotify -> InstTeleportRequest.
pending_teleport_instance_id: i32 = 0,
retreated_instance_id: i32 = 0,
teleport_action_inc_id: i32 = 0,
// Session-only tower flow state (1 = BabelTower, 2 = SlashAndTower, 3 = Tower).
tower_run_kind: u8 = 0,
tower_selected_id: i32 = 0,
tower_formation_count: u8 = 0,
tower_formation_role_ids: [8]i32 = [_]i32{0} ** 8,
tower_formation_skill_ids: [8]i32 = [_]i32{0} ** 8,
tower_formation_branch_ids: [8]i32 = [_]i32{0} ** 8,
tower_run_instance_id: i32 = 0,
tower_run_id: i64 = 0,
tower_started_ms: i64 = 0,
tower_result_sent: bool = false,
tower_expected_monsters: i32 = 0,
// Slash-tower kill/ember meters: the client never reports kills, so the
// session tracks the monsters it spawned and the server settles a full
// spawn-set clear instead. Ember fills from kills and damage; at 100% the
// Burning Waves window opens (15s here, doc 30s).
tower_kills: i32 = 0,
tower_ember: i32 = 0,
tower_expected_config_count: u8 = 0,
tower_expected_net_ids: [64]i64 = @splat(0),
tower_expected_configs: [64]i32 = [_]i32{0} ** 64,
tower_role_count: u8 = 0,
tower_roles: [8]i32 = [_]i32{0} ** 8,
tower_babel_selection_valid: bool = false,
tower_babel_level_id: i32 = 0,
tower_buff_count: u8 = 0,
tower_buffs: [8]i32 = [_]i32{0} ** 8,
tower_skill_branch_count: u8 = 0,
tower_skill_branches: [8]i32 = [_]i32{0} ** 8,
// CyberPunk AdamSmasher run state. InstanceDungeon 6090 hosts all six
// difficulties, so the chosen EdgeRunnerLordGym.Id arrives in the enter request
// and has to be remembered for the settle. Session-only by design.
cyberpunk_stage_id: i32 = 0,
cyberpunk_started_sec: i64 = 0,
cyberpunk_result_sent: bool = false,
cyberpunk_expected_monsters: i32 = 0,
cyberpunk_kills: i32 = 0,
// Traditional Lord Gym ("领主试炼") run state. Instances 3924..3927 (InstSubType
// 48) host several LordGym.json entries; the chosen one arrives in the prewar
// enter request and must be remembered until the arena is cleared.
lord_gym_id: i32 = 0,
lord_gym_started_sec: i64 = 0,
lord_gym_result_sent: bool = false,
// WheelTower (NewTowerClimbing) run state. Instances 107700001/107700002
// (InstSubType 47) are shared by all nine cycles and modes, so the chosen
// NewTowerLevel.Id arrives in the prewar enter request ($ah.orf) and has to be
// remembered until the run ends.  Distinct from the `tower_*` fields above,
// which belong to Babel Tower.  Session-only by design.
wheel_level_id: i32 = 0,
// Client `SelectedRound`, which is 0-BASED: it starts at -1 (nothing chosen) and
// `GetLastChallengeRound` is `Qif.length - 1`, so round 0 is the first team and
// round 2 is the third.  Store the raw wire value; add 1 at the point of use.
wheel_round: i32 = 0,
wheel_started_sec: i64 = 0,
wheel_result_sent: bool = false,
// Wheel per-run wave plan and team loadout captured at EnterInst. The 4.0
// client only sends the selected team index and never reports kills, so the
// server spawns each NewTowerWave row of the round batch in order and settles
// when the spawned set is cleared.
wheel_wave_index: u8 = 0,
wheel_wave_count: u8 = 0,
wheel_wave_ids: [32]i32 = [_]i32{0} ** 32,
wheel_role_count: u8 = 0,
wheel_role_ids: [8]i32 = [_]i32{0} ** 8,
wheel_buff_count: u8 = 0,
wheel_buffs: [8]i32 = [_]i32{0} ** 8,
wheel_burn_count: u8 = 0,
wheel_burn_roles: [8]i32 = [_]i32{0} ** 8,
// Overworld death revive point (ResurrectionComponent anchors). The 4.0 client
// auto-revives a non-instance death after DelaySeconds with no UI, then teleports
// to the server's PlayerReviveNotify location. Boundary and "exec"-mode anchors
// are position latches rather than usable spawn points, so only the spawn-shaped
// ones are recorded here, one per map.
revive_anchor_map: i32 = 0,
revive_anchor: ?[3]f32 = null,
revive_anchor_rot: ?[3]f32 = null,

pub fn clearWheelRun(comp: *PlayerDungeonComponent) void {
    comp.wheel_level_id = 0;
    comp.wheel_round = 0;
    comp.wheel_started_sec = 0;
    comp.wheel_result_sent = false;
    comp.wheel_wave_index = 0;
    comp.wheel_wave_count = 0;
    @memset(comp.wheel_wave_ids[0..], 0);
    comp.wheel_role_count = 0;
    @memset(comp.wheel_role_ids[0..], 0);
    comp.wheel_buff_count = 0;
    @memset(comp.wheel_buffs[0..], 0);
    comp.wheel_burn_count = 0;
    @memset(comp.wheel_burn_roles[0..], 0);
}

pub fn setWheelLoadout(
    comp: *PlayerDungeonComponent,
    roles: []const i32,
    buffs: []const i32,
    burn_roles: []const i32,
) void {
    comp.wheel_role_count = 0;
    for (roles) |role_id| {
        if (role_id <= 0) continue;
        const index: usize = comp.wheel_role_count;
        if (index >= comp.wheel_role_ids.len) break;
        comp.wheel_role_ids[index] = role_id;
        comp.wheel_role_count = @intCast(index + 1);
    }
    comp.wheel_buff_count = 0;
    for (buffs) |buff_id| {
        if (buff_id <= 0) continue;
        const index: usize = comp.wheel_buff_count;
        if (index >= comp.wheel_buffs.len) break;
        comp.wheel_buffs[index] = buff_id;
        comp.wheel_buff_count = @intCast(index + 1);
    }
    comp.wheel_burn_count = 0;
    for (burn_roles) |role_id| {
        if (role_id <= 0) continue;
        const index: usize = comp.wheel_burn_count;
        if (index >= comp.wheel_burn_roles.len) break;
        comp.wheel_burn_roles[index] = role_id;
        comp.wheel_burn_count = @intCast(index + 1);
    }
}

pub fn wheelRoleSlice(comp: *const PlayerDungeonComponent) []const i32 {
    return comp.wheel_role_ids[0..comp.wheel_role_count];
}

pub fn wheelBuffSlice(comp: *const PlayerDungeonComponent) []const i32 {
    return comp.wheel_buffs[0..comp.wheel_buff_count];
}

pub fn wheelBurnSlice(comp: *const PlayerDungeonComponent) []const i32 {
    return comp.wheel_burn_roles[0..comp.wheel_burn_count];
}

pub fn beginWheelRun(comp: *PlayerDungeonComponent, level_id: i32, round: i32, now_sec: i64) void {
    comp.clearWheelRun();
    comp.wheel_level_id = level_id;
    comp.wheel_round = round;
    comp.wheel_started_sec = now_sec;
}

pub fn clearTowerBabelSelection(comp: *PlayerDungeonComponent) void {
    comp.tower_babel_selection_valid = false;
    comp.tower_babel_level_id = 0;
    comp.tower_buff_count = 0;
    @memset(comp.tower_buffs[0..], 0);
    comp.tower_skill_branch_count = 0;
    @memset(comp.tower_skill_branches[0..], 0);
}

pub fn setTowerBabelSelection(
    comp: *PlayerDungeonComponent,
    level_id: i32,
    buff_ids: []const i32,
    skill_branch_ids: []const i32,
) void {
    comp.clearTowerBabelSelection();
    comp.tower_babel_selection_valid = true;
    comp.tower_babel_level_id = level_id;
    for (buff_ids) |id| {
        if (id <= 0) continue;
        const index: usize = comp.tower_buff_count;
        if (index >= comp.tower_buffs.len) break;
        comp.tower_buffs[index] = id;
        comp.tower_buff_count = @intCast(index + 1);
    }
    for (skill_branch_ids) |id| {
        if (id <= 0) continue;
        const index: usize = comp.tower_skill_branch_count;
        if (index >= comp.tower_skill_branches.len) break;
        comp.tower_skill_branches[index] = id;
        comp.tower_skill_branch_count = @intCast(index + 1);
    }
}

pub fn towerBuffSlice(comp: *const PlayerDungeonComponent) []const i32 {
    const count: usize = comp.tower_buff_count;
    return comp.tower_buffs[0..count];
}

pub fn towerSkillBranchSlice(comp: *const PlayerDungeonComponent) []const i32 {
    const count: usize = comp.tower_skill_branch_count;
    return comp.tower_skill_branches[0..count];
}

pub fn setTowerRoles(comp: *PlayerDungeonComponent, roles: []const i32) void {
    comp.tower_role_count = 0;
    const n = @min(roles.len, comp.tower_roles.len);
    for (roles[0..n], 0..) |role_id, i| {
        comp.tower_roles[i] = role_id;
    }
    comp.tower_role_count = @intCast(n);
}

pub fn setTowerFormation(
    comp: *PlayerDungeonComponent,
    selected_id: i32,
    role_ids: []const i32,
    skill_ids: []const i32,
    branch_ids: []const i32,
) void {
    comp.tower_selected_id = selected_id;
    comp.tower_formation_count = 0;
    const n = @min(role_ids.len, comp.tower_formation_role_ids.len);
    for (0..n) |i| {
        comp.tower_formation_role_ids[i] = role_ids[i];
        comp.tower_formation_skill_ids[i] = if (i < skill_ids.len) skill_ids[i] else 0;
        comp.tower_formation_branch_ids[i] = if (i < branch_ids.len) branch_ids[i] else 0;
    }
    comp.tower_formation_count = @intCast(n);
    comp.setTowerRoles(role_ids[0..n]);
}

pub fn towerRoleSlice(comp: *const PlayerDungeonComponent) []const i32 {
    const count: usize = comp.tower_role_count;
    return comp.tower_roles[0..count];
}

pub fn init(gpa: Allocator, fs: *FileSystem, player_id: i32) !PlayerDungeonComponent {
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const path = try std.fmt.allocPrint(arena, "player/{d}/{s}", .{ player_id, DungeonInfo.data_path });

    if (try fs.readFile(arena, path)) |data| {
        const info = file_util.parseZon(DungeonInfo, gpa, data, path) catch {
            return .{ .player_id = player_id, .info = try recreate(gpa, arena, fs, path) };
        };
        return .{ .player_id = player_id, .info = info };
    }

    return .{ .player_id = player_id, .info = try recreate(gpa, arena, fs, path) };
}

fn recreate(gpa: Allocator, arena: Allocator, fs: *FileSystem, path: []const u8) !DungeonInfo {
    const defaults: DungeonInfo = .default;
    const serialized = try file_util.serializeZon(arena, defaults);
    try fs.writeFile(path, serialized);
    return try file_util.parseZon(DungeonInfo, gpa, serialized, null);
}

pub fn deinit(comp: *PlayerDungeonComponent, gpa: Allocator) void {
    comp.info.deinit(gpa);
}

pub fn save(comp: *PlayerDungeonComponent, fs: *FileSystem, arena: Allocator) !void {
    const path = try std.fmt.allocPrint(arena, "player/{d}/{s}", .{ comp.player_id, DungeonInfo.data_path });
    const serialized = try file_util.serializeZon(arena, comp.info);
    try fs.writeFile(path, serialized);
}

pub fn joinScene(comp: *PlayerDungeonComponent, fs: *FileSystem, arena: Allocator, id: i32, inst_type: i32) !void {
    const prev = comp.info;
    errdefer comp.info = prev;
    // `InstType 6` is a `Dungeon`-tree instance that carries no settlement: every
    // one of its 33 rows (and all 9 the StoryPlan references) has a `InstType 2`
    // twin whose SubLevels/BornPosition/InstSubType/SettleButtonType/Entrance
    // fields are byte-identical - only `InstType` differs. It is therefore a
    // real instanced level, not a big-world scene, and it must keep the run
    // bookkeeping the clear path depends on: `recordClear`'s first guard is
    // `id == current_instance_id`, so clearing the id makes a type-6 FinishDungeon
    // step unreachable no matter how the route is authored. Settlement and
    // rewards stay gated on `InstType == 2` at their own sites (dungeon40.zig
    // 404/589/830), which is where the "no settlement variant" belongs.
    if (inst_type == 2 or inst_type == 6) {
        if (prev.current_instance_id != id or prev.run_id <= 0) {
            comp.info.current_instance_id = id;
            comp.info.run_id = @max(prev.run_id, 0) + 1;
        }
    } else {
        comp.info.current_instance_id = 0;
        if (inst_type == 1) comp.info.origin_instance_id = id;
    }
    if (prev.current_instance_id != comp.info.current_instance_id or prev.run_id != comp.info.run_id or
        prev.origin_instance_id != comp.info.origin_instance_id) try comp.save(fs, arena);
    if (inst_type == 2 or inst_type == 6) comp.retreated_instance_id = 0;
    comp.pending_teleport_instance_id = 0;
}

pub fn recordClear(comp: *PlayerDungeonComponent, fs: *FileSystem, gpa: Allocator, arena: Allocator, id: i32, run: i64) !bool {
    if (id <= 0 or id != comp.info.current_instance_id or run <= 0 or run != comp.info.run_id) return false;
    if (DungeonInfo.getCycle(comp.info.finish_runs, id) == run) return false;
    // Only the two lists touched by recordFinish need independent ownership until save succeeds.
    var next = comp.*;
    next.info.finish_counts = try gpa.dupe(DungeonInfo.CountEntry, comp.info.finish_counts);
    errdefer gpa.free(next.info.finish_counts);
    next.info.finish_runs = try gpa.dupe(DungeonInfo.CycleEntry, comp.info.finish_runs);
    errdefer gpa.free(next.info.finish_runs);
    _ = try next.info.recordFinish(gpa, id, run);
    try next.save(fs, arena);
    gpa.free(comp.info.finish_counts);
    gpa.free(comp.info.finish_runs);
    comp.info = next.info;
    return true;
}

/// Copy of the dungeon state with the clear recorded, without touching comp or disk.
pub fn stageClear(comp: *const PlayerDungeonComponent, gpa: Allocator, arena: Allocator, id: i32, run: i64) !?DungeonInfo {
    if (id <= 0 or id != comp.info.current_instance_id or run <= 0 or run != comp.info.run_id) return null;
    if (DungeonInfo.getCycle(comp.info.finish_runs, id) == run) return null;
    const serialized = try file_util.serializeZon(arena, comp.info);
    var next = try file_util.parseZon(DungeonInfo, gpa, serialized, null);
    errdefer next.deinit(gpa);
    if (!try next.recordFinish(gpa, id, run)) {
        next.deinit(gpa);
        return null;
    }
    return next;
}

pub fn commitStagedInfo(comp: *PlayerDungeonComponent, gpa: Allocator, next: DungeonInfo) void {
    const old = comp.info;
    comp.info = next;
    old.deinit(gpa);
}

pub fn prepareTowerRun(
    comp: *PlayerDungeonComponent,
    selected_id: i32,
    role_ids: []const i32,
    skill_ids: []const i32,
    branch_ids: []const i32,
) void {
    comp.setTowerFormation(selected_id, role_ids, skill_ids, branch_ids);
    comp.tower_run_kind = 3;
    comp.tower_run_instance_id = 0;
    comp.tower_run_id = 0;
}
