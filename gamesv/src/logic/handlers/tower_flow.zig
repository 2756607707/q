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
const PlayerInventoryComponent = @import("../component/player/PlayerInventoryComponent.zig");
const PlayerDungeonComponent = @import("../component/player/PlayerDungeonComponent.zig");
const PlayerBabelTowerComponent = @import("../component/player/PlayerBabelTowerComponent.zig");
const babel_tower = @import("../helpers/babel_tower.zig");
const slash_tower = @import("../helpers/slash_tower.zig");
const tower = @import("../helpers/tower.zig");
const tower_flow = @import("../helpers/tower_flow.zig");
const activity_heavy_h2 = @import("../helpers/activity_heavy_h2.zig");
const BabelTowerInfo = @import("../../fs/BabelTowerInfo.zig");
const TowerState = @import("../../fs/TowerState.zig");
const SlashTowerStageInfo = @import("../../data/tables/SlashTowerStageInfo.zig");
const daily_progress = @import("../helpers/daily_progress.zig");
const file_util = @import("../../fs/file_util.zig");

const log = std.log.scoped(.tower_flow);

fn cloneViaZon(comptime T: type, gpa: mem.Allocator, arena: mem.Allocator, value: T) !T {
    const serialized = try file_util.serializeZon(arena, value);
    return try file_util.parseZon(T, gpa, serialized, null);
}

fn statePath(arena: mem.Allocator, player_id: i32, name: []const u8) ![]const u8 {
    return try std.fmt.allocPrint(arena, "player/{d}/{s}", .{ player_id, name });
}

const run_kind_babel: u8 = 1;
const run_kind_slash: u8 = 2;
const run_kind_tower: u8 = 3;
const run_kind_wheel: u8 = 4;
const ConfigQuery = Scene.Query(&.{
    Scene.Entity,
    *Scene.Entity.ConfigComponent,
    *Scene.Entity.AttributeComponent,
});

fn nowMs(io: std.Io) i64 {
    return (std.Io.Clock.awake).now(io).toMilliseconds();
}

fn nowSeconds(io: std.Io) i64 {
    return (std.Io.Clock.real).now(io).toSeconds();
}

/// Monster cost tier for slash-tower scoring. MonsterInfo.RarityId is the
/// only cost column the 3.8 tables keep (1 = 1C mob, 3 = 3C elite).
fn slashMonsterCost(assets: *const Assets, monster_id: i32) i32 {
    if (monster_id <= 0) return 1;
    // SlashTowerStageInfo lists MonsterId; MonsterInfo carries the cost tier
    // (RarityId). Tower entity ids map to MonsterInfo directly in 3.8.
    if (assets.tables.monster_info.getDataById(monster_id)) |info| {
        if (info.RarityId > 0) return info.RarityId;
    }
    return 1;
}

/// Season rule row (BattleScoreId 2 legacy vs 26 Burning Waves) for a stage's
/// Season, when the elite/season table has that row.
fn slashSeasonRule(assets: *const Assets, season_id: i32) ?@import("../../data/tables/SlashAndTowerSeason.zig") {
    if (season_id <= 0) return null;
    return assets.tables.slash_and_tower_season.getDataById(season_id);
}

fn resetTowerRun(
    comp: *PlayerDungeonComponent,
    kind: u8,
    instance_id: i32,
    run_id: i64,
    started_ms: i64,
) void {
    comp.tower_run_kind = kind;
    comp.tower_run_instance_id = instance_id;
    comp.tower_run_id = run_id;
    comp.tower_started_ms = started_ms;
    comp.tower_result_sent = false;
    comp.tower_expected_monsters = 0;
    comp.tower_ember = 0;
    comp.tower_kills = 0;
    comp.tower_expected_config_count = 0;
    @memset(comp.tower_expected_configs[0..], 0);
}

fn entityLife(attr: *const Scene.Entity.AttributeComponent) i32 {
    const index: usize = @intCast(@intFromEnum(pb.EAttributeType.Life));
    if (index >= attr.attributes.len) return 0;
    return attr.attributes[index].current;
}

fn babelStageCleared(comp: *const PlayerDungeonComponent, targets: ConfigQuery) bool {
    const expected_count: usize = comp.tower_expected_config_count;
    if (expected_count == 0) return false;
    for (comp.tower_expected_configs[0..expected_count]) |config_id| {
        var found = false;
        var dead = false;
        var it = targets.iterator;
        while (it.next()) |comps| {
            const config = comps[1];
            if (config.config_id != config_id) continue;
            if (config.config_type != .level or config.entity_type != .monster) continue;
            found = true;
            dead = entityLife(comps[2]) <= 0;
            break;
        }
        if (!found or !dead) return false;
    }
    return true;
}

fn slashStageCleared(comp: *const PlayerDungeonComponent, targets: ConfigQuery) bool {
    if (comp.tower_expected_monsters <= 0) return false;
    if (comp.tower_expected_config_count != comp.tower_expected_monsters) return false;
    for (comp.tower_expected_net_ids[0..comp.tower_expected_config_count]) |net_id| {
        const target = targets.byNetId(net_id) orelse return false;
        if (target[1].config_type != .template or target[1].entity_type != .monster or entityLife(target[2]) > 0) return false;
    }
    return true;
}

fn scenePlayerLocation(scene: *const Scene) [3]f32 {
    if (scene.instance.players.len > 0) return scene.instance.players[0].location;
    return .{ 0.0, 0.0, 0.0 };
}

fn resetWheelWaveTargets(comp: *PlayerDungeonComponent) void {
    comp.tower_expected_monsters = 0;
    comp.tower_expected_config_count = 0;
    @memset(comp.tower_expected_net_ids[0..], 0);
    @memset(comp.tower_expected_configs[0..], 0);
}

fn spawnWheelWave(
    scene: *Scene,
    fs: *FileSystem,
    assets: *const Assets,
    conn: *Connection,
    basic_comp: *const PlayerBasicComponent,
    alloc: mem.Alloc,
    io: std.Io,
    inst_level: i32,
    wave_id: i32,
    base_location: [3]f32,
    dungeon_comp: *PlayerDungeonComponent,
) !i32 {
    return try tower_flow.spawnNewTowerWave(
        scene,
        fs,
        assets,
        conn,
        basic_comp,
        alloc,
        io,
        inst_level,
        wave_id,
        dungeon_comp,
        base_location,
    );
}

fn advanceWheelWave(
    scene: *Scene,
    dungeon_comp: *PlayerDungeonComponent,
    basic_comp: *const PlayerBasicComponent,
    conn: *Connection,
    fs: *FileSystem,
    assets: *const Assets,
    alloc: mem.Alloc,
    io: std.Io,
) !void {
    const level = activity_heavy_h2.newTowerLevelById(assets, dungeon_comp.wheel_level_id) orelse return;
    if (level.InstId != scene.instance_id) return;
    const next_index: usize = @as(usize, dungeon_comp.wheel_wave_index) + 1;
    const wave_count: usize = dungeon_comp.wheel_wave_count;
    if (next_index < wave_count) {
        const inst = assets.tables.instance_dungeon.getDataById(scene.instance_id) orelse return;
        resetWheelWaveTargets(dungeon_comp);
        dungeon_comp.wheel_wave_index = @intCast(next_index);
        const spawned = try spawnWheelWave(
            scene,
            fs,
            assets,
            conn,
            basic_comp,
            alloc,
            io,
            inst.EntityLevel,
            dungeon_comp.wheel_wave_ids[next_index],
            scenePlayerLocation(scene),
            dungeon_comp,
        );
        dungeon_comp.tower_expected_monsters = spawned;
        log.info("new tower level {d} team {d}: spawned wave {d}/{d} ({d} monsters)", .{
            level.Id,
            dungeon_comp.wheel_round,
            next_index + 1,
            wave_count,
            spawned,
        });
        return;
    }

    const settlement = activity_heavy_h2.newTowerSettleRun(
        alloc.arena,
        assets,
        fs,
        basic_comp.player_id,
        0,
        level.Id,
        dungeon_comp.wheel_round,
        dungeon_comp.wheelRoleSlice(),
        dungeon_comp.wheelBuffSlice(),
        dungeon_comp.wheelBurnSlice(),
    ) catch |err| {
        log.err("new tower settle level {d} team {d} failed: {t}", .{ level.Id, dungeon_comp.wheel_round, err });
        return;
    };
    if (settlement.code != .Success) {
        log.err("new tower settle level {d} team {d} rejected: {s}", .{
            level.Id,
            dungeon_comp.wheel_round,
            @tagName(settlement.code),
        });
        return;
    }
    try conn.push(alloc.gpa, io, settlement.notify);
    try conn.push(alloc.gpa, io, pb.NewTowerUpdateRecordNotify{ .Record = settlement.record });
    if (settlement.unlock_record) |unlock_record| {
        try conn.push(alloc.gpa, io, pb.NewTowerLevelUnlockNotify{ .Record = unlock_record });
    }
    try conn.push(alloc.gpa, io, settlement.task_notify);
    try conn.push(alloc.gpa, io, settlement.season_notify);
    dungeon_comp.tower_result_sent = true;
    dungeon_comp.wheel_result_sent = true;
    const cleared = dungeon_comp.recordClear(fs, alloc.gpa, alloc.arena, scene.instance_id, dungeon_comp.tower_run_id) catch |err| blk: {
        log.warn("new tower record clear failed for inst {d}: {t}", .{ scene.instance_id, err });
        break :blk false;
    };
    log.info("new tower level {d} team {d} cleared={} teamScore={d} levelScore={d} total={d} roles={d} buffs={d}", .{
        level.Id,
        dungeon_comp.wheel_round,
        cleared,
        settlement.team_score,
        settlement.level_score,
        settlement.total_score,
        dungeon_comp.wheelRoleSlice().len,
        dungeon_comp.wheelBuffSlice().len,
    });
}

pub fn onAfterSceneJoin(
    _: EventQueue.Dequeue(.after_scene_join),
    scene: *Scene,
    dungeon_comp: *PlayerDungeonComponent,
    basic_comp: *const PlayerBasicComponent,
    conn: *Connection,
    fs: *FileSystem,
    assets: *const Assets,
    alloc: mem.Alloc,
    io: std.Io,
) !void {
    if (dungeon_comp.info.current_instance_id != scene.instance_id or dungeon_comp.info.run_id <= 0) return;
    if (@import("../../fs/DungeonInfo.zig").getCycle(dungeon_comp.info.finish_runs, scene.instance_id) == dungeon_comp.info.run_id) return;
    const inst = assets.tables.instance_dungeon.getDataById(scene.instance_id) orelse return;

    if (dungeon_comp.wheel_level_id > 0 and inst.InstSubType == 47) {
        const level = activity_heavy_h2.newTowerLevelById(assets, dungeon_comp.wheel_level_id) orelse return;
        if (level.InstId != scene.instance_id) return;
        if (dungeon_comp.tower_run_kind != run_kind_wheel or
            dungeon_comp.tower_run_instance_id != scene.instance_id or
            dungeon_comp.tower_run_id != dungeon_comp.info.run_id)
        {
            resetTowerRun(dungeon_comp, run_kind_wheel, scene.instance_id, dungeon_comp.info.run_id, nowMs(io));
            const round_number = activity_heavy_h2.newTowerRunRound(assets, level, dungeon_comp.wheel_round);
            const wave_count = activity_heavy_h2.newTowerWaveCountForRound(assets, level.Id, round_number);
            if (wave_count == 0 or wave_count > dungeon_comp.wheel_wave_ids.len) {
                log.warn("new tower level {d} round {d} has no waves to spawn", .{ level.Id, round_number });
                return;
            }
            for (0..wave_count) |index| {
                const row = activity_heavy_h2.newTowerWaveAt(assets, level.Id, round_number, index) orelse {
                    log.warn("new tower level {d} round {d} wave {d} missing", .{ level.Id, round_number, index });
                    return;
                };
                dungeon_comp.wheel_wave_ids[index] = row.Id;
            }
            dungeon_comp.wheel_wave_count = @intCast(wave_count);
            dungeon_comp.wheel_wave_index = 0;
            const spawned = spawnWheelWave(
                scene,
                fs,
                assets,
                conn,
                basic_comp,
                alloc,
                io,
                inst.EntityLevel,
                dungeon_comp.wheel_wave_ids[0],
                scenePlayerLocation(scene),
                dungeon_comp,
            ) catch |err| {
                log.err("failed to spawn new tower level {d} wave {d}: {t}", .{ level.Id, dungeon_comp.wheel_wave_ids[0], err });
                return;
            };
            dungeon_comp.tower_expected_monsters = spawned;
            if (level.Diff != 0) {
                try conn.push(alloc.gpa, io, pb.NewTowerRoundUpdateNotify{ .Round = dungeon_comp.wheel_round + 1 });
            }
            log.info("new tower level {d} team {d} round {d} entered (inst {d}): spawned wave 1/{d} ({d} monsters)", .{
                level.Id,
                dungeon_comp.wheel_round,
                round_number,
                scene.instance_id,
                wave_count,
                spawned,
            });
        }
        return;
    }

    if (dungeon_comp.tower_run_kind == run_kind_tower and dungeon_comp.tower_selected_id > 0) {
        const tower_config = assets.tables.tower_config.getDataById(dungeon_comp.tower_selected_id) orelse return;
        if (tower_config.InstanceId != scene.instance_id) return;
        if (inst.InstType != 2) return;
        if (dungeon_comp.tower_run_instance_id != scene.instance_id or
            dungeon_comp.tower_run_id != dungeon_comp.info.run_id)
        {
            resetTowerRun(dungeon_comp, run_kind_tower, scene.instance_id, dungeon_comp.info.run_id, nowMs(io));
            const stage_info = SlashTowerStageInfo{
                .Id = tower_config.Id,
                .MonsterId = tower_config.ShowMonsters,
            };
            const player_location: [3]f32 = if (scene.instance.players.len > 0)
                scene.instance.players[0].location
            else
                .{ 0.0, 0.0, 0.0 };
            const spawned = tower_flow.spawnSlashStage(
                scene,
                fs,
                assets,
                conn,
                basic_comp,
                alloc,
                io,
                inst.EntityLevel,
                stage_info,
                dungeon_comp,
                player_location,
            ) catch |err| {
                log.err("failed to spawn tower floor {d} monsters: {t}", .{ tower_config.Id, err });
                return;
            };
            dungeon_comp.tower_expected_monsters = spawned;
            log.info("tower floor {d} entered (inst {d}): spawned {d} monsters", .{
                tower_config.Id,
                scene.instance_id,
                spawned,
            });
        }
        return;
    }

        if (tower_flow.findBabelLevelByInstId(assets, scene.instance_id)) |level| {
        if (inst.InstType != 2) return;
        if (dungeon_comp.tower_run_kind != run_kind_babel or
            dungeon_comp.tower_run_instance_id != scene.instance_id or
            dungeon_comp.tower_run_id != dungeon_comp.info.run_id)
        {
            resetTowerRun(dungeon_comp, run_kind_babel, scene.instance_id, dungeon_comp.info.run_id, nowMs(io));
            const killables = tower_flow.collectBabelKillables(alloc.arena, assets, inst) catch |err| {
                log.err("failed to collect babel killables for instance {d}: {t}", .{ scene.instance_id, err });
                return;
            };
            if (killables.items.len > dungeon_comp.tower_expected_configs.len) return error.TooManyTowerMonsters;
            const count = killables.items.len;
            for (killables.items[0..count], 0..) |item, index| {
                dungeon_comp.tower_expected_configs[index] = item.config_id;
            }
            dungeon_comp.tower_expected_config_count = @intCast(count);
            dungeon_comp.tower_expected_monsters = @intCast(count);
            log.info("babel tower level {d} entered (inst {d}): expecting {d} killable monsters", .{ level.Id, scene.instance_id, count });
        }
        return;
    }

    if (tower_flow.findActiveSlashStageForInstance(assets, scene.instance_id, nowSeconds(io))) |stage| {
        if (inst.InstType != 2) return;
        if (dungeon_comp.tower_run_kind != run_kind_slash or
            dungeon_comp.tower_run_instance_id != scene.instance_id or
            dungeon_comp.tower_run_id != dungeon_comp.info.run_id)
        {
            resetTowerRun(dungeon_comp, run_kind_slash, scene.instance_id, dungeon_comp.info.run_id, nowMs(io));
            const stage_info = tower_flow.findSlashStageInfo(assets, scene.instance_id, stage.SeasonVersion) orelse {
                log.warn("slash stage {d} (inst {d}) has no SlashTowerStageInfo", .{ stage.Id, scene.instance_id });
                return;
            };
            const player_location: [3]f32 = if (scene.instance.players.len > 0)
                scene.instance.players[0].location
            else
                .{ 0.0, 0.0, 0.0 };
            const spawned = tower_flow.spawnSlashStage(
                scene,
                fs,
                assets,
                conn,
                basic_comp,
                alloc,
                io,
                inst.EntityLevel,
                stage_info,
                dungeon_comp,
                player_location,
            ) catch |err| {
                log.err("failed to spawn slash stage {d} monsters: {t}", .{ stage.Id, err });
                return;
            };
            dungeon_comp.tower_expected_monsters = spawned;
            log.info("slash stage {d} entered (inst {d}): spawned {d} monsters", .{ stage.Id, scene.instance_id, spawned });
        }
        return;
    }
}

pub fn onQuestEntityDead(
    _: EventQueue.Dequeue(.quest_entity_dead),
    targets: ConfigQuery,
    scene: *Scene,
    dungeon_comp: *PlayerDungeonComponent,
    babel_comp: *PlayerBabelTowerComponent,
    basic_comp: *const PlayerBasicComponent,
    conn: *Connection,
    fs: *FileSystem,
    assets: *const Assets,
    alloc: mem.Alloc,
    io: std.Io,
) !void {
    if (dungeon_comp.info.current_instance_id != scene.instance_id or dungeon_comp.info.run_id <= 0) return;
    if (@import("../../fs/DungeonInfo.zig").getCycle(dungeon_comp.info.finish_runs, scene.instance_id) == dungeon_comp.info.run_id) return;
    if (dungeon_comp.tower_run_instance_id != scene.instance_id) return;
    if (dungeon_comp.tower_run_id != dungeon_comp.info.run_id) return;
    if (dungeon_comp.tower_result_sent) return;

    switch (dungeon_comp.tower_run_kind) {
        run_kind_babel => {
            if (!babelStageCleared(dungeon_comp, targets)) return;
            try completeBabel(scene, dungeon_comp, babel_comp, fs, assets, alloc, io);
        },
        run_kind_slash => {
            if (!slashStageCleared(dungeon_comp, targets)) return;
            try completeSlash(scene, dungeon_comp, basic_comp, fs, assets, alloc, io);
        },
        run_kind_tower => {
            if (!slashStageCleared(dungeon_comp, targets)) return;
            try completeTower(scene, dungeon_comp, basic_comp, conn, fs, assets, alloc, io);
        },
        run_kind_wheel => {
            if (!slashStageCleared(dungeon_comp, targets)) return;
            try advanceWheelWave(scene, dungeon_comp, basic_comp, conn, fs, assets, alloc, io);
        },
        else => {},
    }
}

fn completeBabel(
    scene: *Scene,
    dungeon_comp: *PlayerDungeonComponent,
    babel_comp: *PlayerBabelTowerComponent,
    fs: *FileSystem,
    assets: *const Assets,
    alloc: mem.Alloc,
    io: std.Io,
) !void {
    const level = tower_flow.findBabelLevelByInstId(assets, scene.instance_id) orelse return;
    const progress = BabelTowerInfo.findLevel(&babel_comp.info, level.Id);
    const de_terms = try tower_flow.collectForcedDeTerms(alloc.arena, level, progress);
    const buffs = try tower_flow.collectBabelRunBuffs(alloc.arena, dungeon_comp, level.Id, progress);
    const skills = try tower_flow.collectBabelRunSkillBranches(alloc.arena, dungeon_comp, level.Id, progress);
    var role_buf: [8]i32 = undefined;
    const role_count = tower_flow.collectRoles(scene, dungeon_comp, &role_buf, role_buf.len);
    var roles: std.ArrayList(i32) = .empty;
    for (role_buf[0..role_count]) |role_id| {
        if (role_id > 0) try roles.append(alloc.arena, role_id);
    }

    const star = tower_flow.babelStar(assets, de_terms.items);
    const current_ms = nowMs(io);
    var pass_time: i32 = 0;
    if (dungeon_comp.tower_started_ms > 0 and current_ms > dungeon_comp.tower_started_ms) {
        const elapsed_seconds = @divTrunc(current_ms - dungeon_comp.tower_started_ms, 1000);
        pass_time = std.math.cast(i32, @max(elapsed_seconds, 0)) orelse std.math.maxInt(i32);
    }
    const passed = star >= level.PassStar;

    var next_babel = try cloneViaZon(BabelTowerInfo, alloc.gpa, alloc.arena, babel_comp.info);
    var babel_committed = false;
    defer if (!babel_committed) next_babel.deinit(alloc.gpa);
    _ = try babel_tower.recordChallengeResult(
        alloc.gpa,
        assets,
        &next_babel,
        level.Id,
        star,
        pass_time,
        roles.items,
        buffs.items,
        skills.items,
        de_terms.items,
    );
    const babel_serialized = try file_util.serializeZon(alloc.arena, next_babel);

    var staged_dungeon: ?@import("../../fs/DungeonInfo.zig") = null;
    if (passed) staged_dungeon = try dungeon_comp.stageClear(alloc.gpa, alloc.arena, scene.instance_id, dungeon_comp.tower_run_id);
    var dungeon_committed = false;
    defer if (!dungeon_committed) {
        if (staged_dungeon) |next_dungeon| next_dungeon.deinit(alloc.gpa);
    };

    var saves: [2]FileSystem.Save = undefined;
    var save_count: usize = 0;
    saves[save_count] = .{
        .path = try statePath(alloc.arena, babel_comp.player_id, BabelTowerInfo.data_path),
        .content = babel_serialized,
    };
    save_count += 1;
    if (staged_dungeon) |next_dungeon| {
        saves[save_count] = .{
            .path = try statePath(alloc.arena, dungeon_comp.player_id, @import("../../fs/DungeonInfo.zig").data_path),
            .content = try file_util.serializeZon(alloc.arena, next_dungeon),
        };
        save_count += 1;
    }
    try fs.writeRewards(saves[0..save_count]);
    {
        const old = babel_comp.info;
        babel_comp.info = next_babel;
        babel_committed = true;
        old.deinit(alloc.gpa);
    }
    if (staged_dungeon) |next_dungeon| {
        dungeon_comp.commitStagedInfo(alloc.gpa, next_dungeon);
        dungeon_committed = true;
    }
    dungeon_comp.tower_result_sent = true;
    if (passed) {
        daily_progress.bump(.{
            .gpa = alloc.gpa,
            .arena = alloc.arena,
            .fs = fs,
            .player_id = babel_comp.player_id,
        }, .tower_floor, 1);
    }
    log.info("babel tower level {d} completed: star={d}/{d} passed={} time={d}s roles={d} deTerms={d}", .{
        level.Id, star, level.PassStar, passed, pass_time, roles.items.len, de_terms.items.len,
    });
}

fn completeSlash(
    scene: *Scene,
    dungeon_comp: *PlayerDungeonComponent,
    basic_comp: *const PlayerBasicComponent,
    fs: *FileSystem,
    assets: *const Assets,
    alloc: mem.Alloc,
    io: std.Io,
) !void {
    const now_sec = nowSeconds(io);
    const stage = tower_flow.findActiveSlashStageForInstance(assets, scene.instance_id, now_sec) orelse return;
    const team_index = tower_flow.slashTeamIndex(stage, scene.instance_id) orelse return;
    const season = slash_tower.activeSeasonAt(now_sec);
    var info = slash_tower.loadInfo(alloc.gpa, fs, basic_comp.player_id);
    defer info.deinit(alloc.gpa);
    _ = slash_tower.ensureSeason(&info, alloc.gpa, season);
    if (info.season != 0 and stage.Season != info.season) return;

    var role_buf: [8]i32 = undefined;
    const role_count = tower_flow.collectRoles(scene, dungeon_comp, &role_buf, 3);
    const monster_count = dungeon_comp.tower_expected_monsters;

    // Per-kill scoring from the season rule: the client never reports kills,
    // so every spawned monster counts as cleared at settle time; 1-cost mobs
    // pay 50, elites (>=3-cost) pay 200, and a fully cleared wave adds 150.
    // Cost comes from MonsterInfo.RarityId, the only cost field the tables keep.
    const expected = dungeon_comp.tower_expected_configs[0..@min(
        @as(usize, dungeon_comp.tower_expected_config_count),
        64,
    )];
    var kill_score: i32 = 0;
    if (monster_count > 0) {
        if (expected.len > 0) {
            for (expected) |monster_id| {
                kill_score += tower_flow.slashMonsterScore(slashMonsterCost(assets, monster_id));
            }
        } else {
            kill_score = monster_count * tower_flow.slash_kill_score_mob;
        }
        kill_score += tower_flow.slashWaveClearScore(monster_count);
    }
    const season_rule = slashSeasonRule(assets, stage.Season);
    const burning_open = if (season_rule) |rule|
        tower_flow.slashBurningWavesOpen(rule.BattleScoreId, rule.IsOpenHot)
    else
        false;
    const team_score = if (kill_score > 0)
        kill_score
    else
        tower_flow.slashClearScore(stage, monster_count);

    // Burning Waves: ember climbs with every kill and with the damage the
    // score represents; once it reaches 100 the window is open for the rest
    // of the run. Resets with the session's dungeon state on next entry.
    dungeon_comp.tower_kills = @max(monster_count, 0);
    var burning_fired = false;
    if (burning_open) {
        const ember = @min(
            dungeon_comp.tower_ember + @as(i32, @intCast(@max(monster_count, 0))) * 10 +
                @divTrunc(team_score, 100),
            100,
        );
        dungeon_comp.tower_ember = ember;
        burning_fired = ember >= 100;
    }

    const record = try tower_flow.recordSlashClear(
        alloc.gpa,
        &info,
        stage,
        team_index,
        team_score,
        role_buf[0..role_count],
        now_sec,
    );
    const slash_serialized = try file_util.serializeZon(alloc.arena, info);
    var staged_dungeon: ?@import("../../fs/DungeonInfo.zig") = null;
    if (record.passed) staged_dungeon = try dungeon_comp.stageClear(alloc.gpa, alloc.arena, scene.instance_id, dungeon_comp.tower_run_id);
    var dungeon_committed = false;
    defer if (!dungeon_committed) {
        if (staged_dungeon) |next_dungeon| next_dungeon.deinit(alloc.gpa);
    };

    var saves: [2]FileSystem.Save = undefined;
    var save_count: usize = 0;
    saves[save_count] = .{
        .path = try statePath(alloc.arena, basic_comp.player_id, @import("../../fs/SlashAndTowerInfo.zig").data_path),
        .content = slash_serialized,
    };
    save_count += 1;
    if (staged_dungeon) |next_dungeon| {
        saves[save_count] = .{
            .path = try statePath(alloc.arena, dungeon_comp.player_id, @import("../../fs/DungeonInfo.zig").data_path),
            .content = try file_util.serializeZon(alloc.arena, next_dungeon),
        };
        save_count += 1;
    }
    try fs.writeRewards(saves[0..save_count]);
    if (staged_dungeon) |next_dungeon| {
        dungeon_comp.commitStagedInfo(alloc.gpa, next_dungeon);
        dungeon_committed = true;
    }
    dungeon_comp.tower_result_sent = true;

    const total_score = @max(record.first_score, 0) + @max(record.second_score, 0);
    const rating = tower_flow.calcSlashRating(total_score);
    log.info(
        "slash tower stage {d} team {d} completed in inst {d}: teamScore={d} total={d} rating={s} burning={} passed={} roles={d}",
        .{
            stage.Id,
            team_index + 1,
            scene.instance_id,
            team_score,
            total_score,
            @tagName(rating),
            burning_fired,
            record.passed,
            role_count,
        },
    );
}

fn completeTower(
    scene: *Scene,
    dungeon_comp: *PlayerDungeonComponent,
    basic_comp: *const PlayerBasicComponent,
    conn: *Connection,
    fs: *FileSystem,
    assets: *const Assets,
    alloc: mem.Alloc,
    io: std.Io,
) !void {
    const config = assets.tables.tower_config.getDataById(dungeon_comp.tower_selected_id) orelse return;
    if (config.InstanceId != scene.instance_id) return;

    var state = tower.loadState(alloc.gpa, fs, basic_comp.player_id);
    defer state.deinit(alloc.gpa);
    const now_sec = nowSeconds(io);
    _ = tower.ensureState(&state, alloc.gpa, assets, now_sec);

    const current_ms = nowMs(io);
    var elapsed_seconds: i32 = 0;
    if (dungeon_comp.tower_started_ms > 0 and current_ms > dungeon_comp.tower_started_ms) {
        const elapsed_ms = current_ms - dungeon_comp.tower_started_ms;
        elapsed_seconds = std.math.cast(i32, @divTrunc(elapsed_ms, 1000)) orelse std.math.maxInt(i32);
    }
    const no_harm = true;
    const result = try tower.computeTargets(alloc.arena, assets, config, elapsed_seconds, no_harm);

    var roles: [8]TowerState.TowerRoleSave = undefined;
    var role_count: usize = 0;
    const stored_count = @min(@as(usize, dungeon_comp.tower_formation_count), dungeon_comp.tower_formation_role_ids.len);
    for (0..stored_count) |index| {
        const role_id = dungeon_comp.tower_formation_role_ids[index];
        if (role_id <= 0) continue;
        roles[role_count] = .{
            .role_id = role_id,
            .skill_id = dungeon_comp.tower_formation_skill_ids[index],
            .skill_branch_id = dungeon_comp.tower_formation_branch_ids[index],
        };
        role_count += 1;
    }
    if (role_count == 0) {
        var role_buf: [8]i32 = undefined;
        const fallback_count = tower_flow.collectRoles(scene, dungeon_comp, &role_buf, 3);
        for (role_buf[0..fallback_count]) |role_id| {
            if (role_id <= 0 or role_count >= roles.len) continue;
            roles[role_count] = .{ .role_id = role_id };
            role_count += 1;
        }
    }

    const floor_save = try tower.makeFloorSave(
        alloc.gpa,
        config,
        state.season,
        &result,
        roles[0..role_count],
        now_sec,
    );
    state.setPendingOwned(alloc.gpa, floor_save);
    const tower_serialized = try file_util.serializeZon(alloc.arena, state);
    const tower_path = try statePath(alloc.arena, basic_comp.player_id, TowerState.data_path);
    try fs.writeRewards(&.{.{ .path = tower_path, .content = tower_serialized }});
    const floor_pb = try tower.floorSaveToPb(alloc.arena, state.pending.?);
    // The floor stays pending until the client confirms with
    // TowerApplyFloorDataRequest; only then are floor record and DungeonInfo
    // committed together.
    conn.push(alloc.gpa, io, pb.TowerEndNotify{
        .Success = true,
        .CurrentFloorData = floor_pb,
        .NeedUpdateSeason = false,
    }) catch |err| {
        log.warn("failed to push TowerEndNotify for player {d}: {t}", .{ basic_comp.player_id, err });
    };
    dungeon_comp.tower_result_sent = true;
    dungeon_comp.tower_selected_id = 0;
    log.info("tower floor {d} cleared by player {d}: elapsed={d}s star={d} indices={d} roles={d} (pending confirm)", .{
        config.Id,
        basic_comp.player_id,
        elapsed_seconds,
        result.star,
        result.indices.items.len,
        role_count,
    });
}

test "tower clear requires the exact spawned wave and ignores unrelated monsters" {
    var scene: Scene = .{ .player_id = 42, .instance_id = 1, .instance = .{}, .formation_info = .{}, .explore_tools_info = .{} };
    defer scene.entities.deinit(std.testing.allocator);
    var comp: PlayerDungeonComponent = .{ .player_id = 42, .info = .{} };
    comp.tower_ember = 100;
    comp.tower_kills = 9;
    resetTowerRun(&comp, run_kind_slash, 1, 2, 1);
    try std.testing.expect(comp.tower_ember == 0 and comp.tower_kills == 0);
    comp.tower_expected_config_count = 2;
    comp.tower_expected_monsters = 2;
    comp.tower_expected_net_ids[0] = 11;
    comp.tower_expected_net_ids[1] = 12;
    const targets: ConfigQuery = .{ .iterator = .{ .entities = &scene.entities } };
    for ([_]i64{ 11, 13, 12 }) |id| {
        try scene.entities.append(std.testing.allocator, .{
            .entity_id = .{ .net_id = id },
            .config = .{ .camp = 0, .config_id = 100, .config_type = .template, .entity_type = .monster, .state = .default },
            .position = .{ .location = .{ 1, 2, 3 }, .rotation = .{ 0, 0, 0 } },
            .direct_control = .{},
            .attribute = .{},
        });
        if (id == 13) try std.testing.expect(!slashStageCleared(&comp, targets));
    }
    const life = @intFromEnum(@import("proto").pb.EAttributeType.Life);
    targets.byNetId(13).?[2].attributes[life].current = 1;
    targets.byNetId(12).?[2].attributes[life].current = 1;
    try std.testing.expect(!slashStageCleared(&comp, targets));
    targets.byNetId(12).?[2].attributes[life].current = 0;
    try std.testing.expect(slashStageCleared(&comp, targets));
}
