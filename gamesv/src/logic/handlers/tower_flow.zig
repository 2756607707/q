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
const BabelTowerInfo = @import("../../fs/BabelTowerInfo.zig");
const TowerState = @import("../../fs/TowerState.zig");
const SlashTowerStageInfo = @import("../../data/tables/SlashTowerStageInfo.zig");
const daily_progress = @import("../helpers/daily_progress.zig");

const log = std.log.scoped(.tower_flow);

const run_kind_babel: u8 = 1;
const run_kind_slash: u8 = 2;
const run_kind_tower: u8 = 3;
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
    comp.tower_expected_config_count = 0;
    @memset(comp.tower_expected_configs[0..], 0);
}

fn pushBabelChallengeData(
    conn: *Connection,
    alloc: mem.Alloc,
    io: std.Io,
    level_id: i32,
    star: i32,
    buff_ids: []const i32,
    de_term_ids: []const i32,
) void {
    var buffs: std.ArrayList(i32) = .empty;
    buffs.appendSlice(alloc.arena, buff_ids) catch |err| {
        log.err("failed to build babel buff list: {t}", .{err});
        return;
    };
    var de_terms: std.ArrayList(i32) = .empty;
    de_terms.appendSlice(alloc.arena, de_term_ids) catch |err| {
        log.err("failed to build babel deTerm list: {t}", .{err});
        return;
    };
    conn.push(alloc.gpa, io, pb.BabelTowerChallengeDataNotify{
        .NX_ = 0,
        .zX_ = 0,
        .Whc = star,
        .DeTermIds = buffs,
        .gG_ = level_id,
        .RoleIds = de_terms,
    }) catch |err| {
        log.err("failed to push babel challenge data notify: {t}", .{err});
    };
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
    var total: i32 = 0;
    var alive: i32 = 0;
    var it = targets.iterator;
    while (it.next()) |comps| {
        const config = comps[1];
        if (config.config_type != .template or config.entity_type != .monster) continue;
        total += 1;
        if (entityLife(comps[2]) > 0) alive += 1;
    }
    return total >= comp.tower_expected_monsters and alive == 0;
}

pub fn onAfterSceneJoin(
    _: EventQueue.Dequeue(.after_scene_join),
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
    if (dungeon_comp.info.current_instance_id != scene.instance_id) return;
    const inst = assets.tables.instance_dungeon.getDataById(scene.instance_id) orelse return;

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
            const count = @min(killables.items.len, dungeon_comp.tower_expected_configs.len);
            for (killables.items[0..count], 0..) |item, index| {
                dungeon_comp.tower_expected_configs[index] = item.config_id;
            }
            dungeon_comp.tower_expected_config_count = @intCast(count);
            dungeon_comp.tower_expected_monsters = @intCast(count);
            log.info("babel tower level {d} entered (inst {d}): expecting {d} killable monsters", .{ level.Id, scene.instance_id, count });
        }
        const progress = BabelTowerInfo.findLevel(&babel_comp.info, level.Id);
        const de_terms = tower_flow.collectForcedDeTerms(alloc.arena, level, progress) catch |err| {
            log.err("failed to build babel active deTerms for level {d}: {t}", .{ level.Id, err });
            return;
        };
        const buffs = tower_flow.collectBabelRunBuffs(alloc.arena, dungeon_comp, level.Id, progress) catch |err| {
            log.err("failed to build babel active buffs for level {d}: {t}", .{ level.Id, err });
            return;
        };
        const entry_star = tower_flow.babelStar(assets, de_terms.items);
        pushBabelChallengeData(conn, alloc, io, level.Id, entry_star, buffs.items, de_terms.items);
        return;
    }

    if (tower_flow.findActiveSlashStageForInstance(assets, scene.instance_id)) |stage| {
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
    inventory_comp: *PlayerInventoryComponent,
    conn: *Connection,
    fs: *FileSystem,
    assets: *const Assets,
    alloc: mem.Alloc,
    io: std.Io,
) !void {
    if (dungeon_comp.info.current_instance_id != scene.instance_id) return;
    if (dungeon_comp.tower_run_instance_id != scene.instance_id) return;
    if (dungeon_comp.tower_run_id != dungeon_comp.info.run_id) return;
    if (dungeon_comp.tower_result_sent) return;

    switch (dungeon_comp.tower_run_kind) {
        run_kind_babel => {
            if (!babelStageCleared(dungeon_comp, targets)) return;
            dungeon_comp.tower_result_sent = true;
            completeBabel(scene, dungeon_comp, babel_comp, inventory_comp, conn, fs, assets, alloc, io) catch |err| {
                log.err("failed to complete babel tower run: {t}", .{err});
            };
        },
        run_kind_slash => {
            if (!slashStageCleared(dungeon_comp, targets)) return;
            dungeon_comp.tower_result_sent = true;
            completeSlash(scene, dungeon_comp, basic_comp, conn, fs, assets, alloc, io) catch |err| {
                log.err("failed to complete slash tower run: {t}", .{err});
            };
        },
        run_kind_tower => {
            if (!slashStageCleared(dungeon_comp, targets)) return;
            dungeon_comp.tower_result_sent = true;
            completeTower(scene, dungeon_comp, basic_comp, conn, fs, assets, alloc, io) catch |err| {
                log.err("failed to complete tower floor run: {t}", .{err});
            };
        },
        else => {},
    }
}

fn completeBabel(
    scene: *Scene,
    dungeon_comp: *PlayerDungeonComponent,
    babel_comp: *PlayerBabelTowerComponent,
    inventory_comp: *PlayerInventoryComponent,
    conn: *Connection,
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
    const now_sec = babel_tower.nowSeconds(io);
    const current_ms = nowMs(io);
    var pass_time: i32 = 0;
    if (dungeon_comp.tower_started_ms > 0 and current_ms > dungeon_comp.tower_started_ms) {
        const elapsed_seconds = @divTrunc(current_ms - dungeon_comp.tower_started_ms, 1000);
        pass_time = std.math.cast(i32, @max(elapsed_seconds, 0)) orelse std.math.maxInt(i32);
    }
    const passed = star >= level.PassStar;

    _ = try babel_tower.recordChallengeResult(
        alloc.gpa,
        assets,
        &babel_comp.info,
        level.Id,
        star,
        pass_time,
        roles.items,
        buffs.items,
        skills.items,
        de_terms.items,
    );
    try babel_comp.save(fs, alloc.arena);

    pushBabelChallengeData(conn, alloc, io, level.Id, star, buffs.items, de_terms.items);
    try conn.push(alloc.gpa, io, pb.BabelTowerChallengeResultNotify{
        .StarNum = star,
        .BuffIds = buffs,
        .PassTime = pass_time,
        .DeTermIds = de_terms,
        .IsDifficult = level.IsDifficult,
        .Timestamp = now_sec,
        .IsSuccess = passed,
    });
    babel_tower.pushLevelInfos(conn, alloc, io, assets, &babel_comp.info, level.ActivityId);
    babel_tower.pushUnlockNotifies(conn, alloc, io, assets, &babel_comp.info);
    babel_tower.pushNormalQuestNotify(conn, alloc, io, assets, &babel_comp.info, level.ActivityId, now_sec);
    babel_tower.pushDailyQuestNotify(conn, alloc, io, assets, &babel_comp.info, level.ActivityId, now_sec);
    if (passed) {
        daily_progress.bump(.{
            .gpa = alloc.gpa,
            .arena = alloc.arena,
            .fs = fs,
            .player_id = babel_comp.player_id,
        }, .tower_floor, 1);
    }
    const item_id = babel_tower.activityItemId(assets, level.ActivityId);
    if (item_id > 0) {
        const count = inventory_comp.info.normalItemCount(item_id);
        babel_tower.pushItemCount(conn, alloc, io, count);
    }
    log.info("babel tower level {d} completed: star={d}/{d} passed={} time={d}s roles={d} deTerms={d}", .{
        level.Id, star, level.PassStar, passed, pass_time, roles.items.len, de_terms.items.len,
    });
}

fn completeSlash(
    scene: *Scene,
    dungeon_comp: *PlayerDungeonComponent,
    basic_comp: *const PlayerBasicComponent,
    conn: *Connection,
    fs: *FileSystem,
    assets: *const Assets,
    alloc: mem.Alloc,
    io: std.Io,
) !void {
    const stage = tower_flow.findActiveSlashStageForInstance(assets, scene.instance_id) orelse return;
    const team_index = tower_flow.slashTeamIndex(stage, scene.instance_id) orelse return;
    const season = slash_tower.activeSeason(assets);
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

    const now_sec = nowSeconds(io);
    const record = try tower_flow.recordSlashClear(
        alloc.gpa,
        &info,
        stage,
        team_index,
        team_score,
        role_buf[0..role_count],
        now_sec,
    );
    slash_tower.saveInfo(fs, basic_comp.player_id, &info, alloc.arena) catch |err| {
        log.err("failed to save slash tower info for player {d}: {t}", .{ basic_comp.player_id, err });
        return;
    };

    var notify = pb.SlashAndTowerResultNotify{
        .StageId = stage.Id,
        .GL_ = @max(record.first_score, 0),
        .FL_ = 0,
        .NL_ = @max(record.second_score, 0),
        .VL_ = 0,
    };
    notify.sA_ = try tower_flow.buildSlashTeam(alloc.arena, record.first_roles, record.first_skills, record.first_buff);
    notify.aA_ = try tower_flow.buildSlashTeam(alloc.arena, record.second_roles, record.second_skills, record.second_buff);
    try conn.push(alloc.gpa, io, notify);

    const levels = try slash_tower.buildLevelPlays(alloc, assets, &info, season);
    var plays: std.ArrayList(pb.SlashAndTowerLevelPlay) = .empty;
    try plays.ensureTotalCapacity(alloc.arena, levels.items.len);
    for (levels.items) |level| {
        var play = pb.SlashAndTowerLevelPlay{
            .s5n = level.Id,
            .MT_ = level.IsLocked,
            .PL_ = level.FirstScore,
            .xL_ = level.SecondScore,
            .nA_ = level.IsPassed,
            .EKc = level.IsEasyPass,
        };
        if (level.FirstBattle) |battle| play.UL_ = try tower_flow.battleToSlashTeam(alloc.arena, battle);
        if (level.SecondBattle) |battle| play.DL_ = try tower_flow.battleToSlashTeam(alloc.arena, battle);
        plays.appendAssumeCapacity(play);
    }
    try conn.push(alloc.gpa, io, pb.SlashAndTowerLevelPlayNotify{ .LevelPlays = plays });
    try conn.push(alloc.gpa, io, pb.SlashAndTowerSeasonNotify{});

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
    const detail = try tower.buildDetailInfoFromSave(alloc.arena, config.Id, &floor_save);
    state.setPendingOwned(alloc.gpa, floor_save);
    tower.saveState(fs, basic_comp.player_id, &state, alloc.arena) catch |err| {
        log.err("failed to save tower state after floor clear for player {d}: {t}", .{
            basic_comp.player_id,
            err,
        });
        return;
    };

    try conn.push(alloc.gpa, io, pb.TowerUpdateNotify{
        .SeasonFlag = true,
        .Flag = false,
        .Tower = detail,
    });
    dungeon_comp.tower_selected_id = 0;
    daily_progress.bump(.{
        .gpa = alloc.gpa,
        .arena = alloc.arena,
        .fs = fs,
        .player_id = basic_comp.player_id,
    }, .tower_floor, 1);
    log.info("tower floor {d} cleared by player {d}: elapsed={d}s star={d} indices={d} roles={d}", .{
        config.Id,
        basic_comp.player_id,
        elapsed_seconds,
        result.star,
        result.indices.items.len,
        role_count,
    });
}
