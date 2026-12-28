const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const mem = @import("../../mem.zig");
const Transaction = @import("../handlers.zig").Transaction;
const Assets = @import("../../data/Assets.zig");
const ActivityConfig = @import("../../data/tables/Activity.zig");
const PlayerBasicComponent = @import("../../logic/component/player/PlayerBasicComponent.zig");
const PlayerInventoryComponent = @import("../../logic/component/player/PlayerInventoryComponent.zig");
const PlayerEchoComponent = @import("../../logic/component/player/PlayerEchoComponent.zig");
const PlayerQuestComponent = @import("../../logic/component/player/PlayerQuestComponent.zig");
const PlayerSideQuestComponent = @import("../../logic/component/player/PlayerSideQuestComponent.zig");
const PlayerSignComponent = @import("../../logic/component/player/PlayerSignComponent.zig");
const PhantomCollectInfo = @import("../../fs/PhantomCollectInfo.zig");
const DailyResetScheduler = @import("../../logic/schedulers/DailyResetScheduler.zig");
const phantom_collect = @import("../../logic/helpers/phantom_collect.zig");
const condition_eval = @import("../../logic/helpers/condition_eval.zig");
const PlayerFightPhotoComponent = @import("../../logic/component/player/PlayerFightPhotoComponent.zig");
const PlayerBabelTowerComponent = @import("../../logic/component/player/PlayerBabelTowerComponent.zig");
const PlayerActivityExtraComponent = @import("../../logic/component/player/PlayerActivityExtraComponent.zig");
const PlayerResetComponent = @import("../../logic/component/player/PlayerResetComponent.zig");
const PlayerLivenessComponent = @import("../../logic/component/player/PlayerLivenessComponent.zig");
const ActivityExtraInfo = @import("../../fs/ActivityExtraInfo.zig");
const travel_activity = @import("../../logic/helpers/travel_activity.zig");
const role_trial = @import("../../logic/helpers/role_trial.zig");
const batch4_activity = @import("../../logic/helpers/batch4_activity.zig");
const fight_photo = @import("../../logic/helpers/fight_photo.zig");
const babel_tower = @import("../../logic/helpers/babel_tower.zig");
const rogue_weekly = @import("../../logic/helpers/rogue_weekly.zig");
const scratch_card = @import("../../logic/helpers/scratch_card.zig");
const time_point_reward = @import("../../logic/helpers/time_point_reward.zig");
const simple_activity = @import("../../logic/helpers/simple_activity_bundle.zig");
const simple_activity2 = @import("../../logic/helpers/simple_activity2.zig");
const slash_tower = @import("../../logic/helpers/slash_tower.zig");
const tower_helper = @import("../../logic/helpers/tower.zig");
const role_tower = @import("../../logic/helpers/role_tower.zig");
const RoleTowerState = @import("../../fs/RoleTowerState.zig");
const activity_mid_m1 = @import("../../logic/helpers/activity_mid_m1_logic.zig");
const activity_mid_m2 = @import("../../logic/helpers/activity_mid_m2_logic.zig");
const activity_heavy_h1 = @import("../../logic/helpers/activity_heavy_h1_logic.zig");
const activity_l0_rouge = @import("../../logic/helpers/activity_leftover_l0_rouge.zig");
const activity_leftover_l1 = @import("../../logic/helpers/activity_leftover_l1.zig");
const activity_leftover_l2 = @import("../../logic/helpers/activity_leftover_l2.zig");
const activity_leftover_l3 = @import("../../logic/helpers/activity_leftover_l3.zig");
const activity_leftover_l4 = @import("../../logic/helpers/activity_leftover_l4.zig");
const activity_mid_m3 = @import("../../logic/helpers/activity_mid_m3_logic.zig");
const activity_mid_m4 = @import("../../logic/helpers/activity_mid_m4_logic.zig");
const activity_heavy_h2 = @import("../../logic/helpers/activity_heavy_h2.zig");
const activity_heavy_h3 = @import("../../logic/helpers/activity_heavy_h3.zig");
const RogueWeeklyState = @import("../../fs/RogueWeeklyState.zig");

const FileSystem = common.FileSystem;
const log = std.log.scoped(.activity_handler);

const day_seconds: i64 = 24 * 60 * 60;
const activity_window_seconds: i64 = 365 * day_seconds;

fn turntableWaveplateSpent(reset_comp: *const PlayerResetComponent, now: i64) i32 {
    if (reset_comp.info.waveplate_spent_day != DailyResetScheduler.dayIndex(now)) return 0;
    return @max(reset_comp.info.waveplate_spent_today, 0);
}

fn turntableLivenessScore(liveness_comp: *const PlayerLivenessComponent, now: i64) i32 {
    if (liveness_comp.info.last_reset_day != DailyResetScheduler.dayIndex(now)) return 0;
    return @max(liveness_comp.info.liveness_count, 0);
}
// The activity feature unlocks at player level 8; below that the client must
// stay quiet (sending unlocked entries at level 1 triggers activity popups).
const activity_unlock_level: i32 = 8;
// Only the current sign activity (the one carrying FreeDropId=5101) exposes
// SignActivity data; the other 26 sign rows are not sent at all, otherwise the
// 3.8 client builds ActivitySevenDaySignData for them with no Ops payload and
// throws inside PhraseEx for every entry.
const active_sign_activity_id: i32 = 100200001;

pub fn onActivityRequest(
    txn: *Transaction(pb.ActivityRequest),
    assets: *const Assets,
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    basic_comp: *const PlayerBasicComponent,
    inventory_comp: *const PlayerInventoryComponent,
    echo_comp: *const PlayerEchoComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest: *const PlayerSideQuestComponent,
    sign_comp: *PlayerSignComponent,
    fight_photo_comp: *const PlayerFightPhotoComponent,
    babel_comp: *const PlayerBabelTowerComponent,
    activity_extra: *const PlayerActivityExtraComponent,
    reset_comp: *const PlayerResetComponent,
    liveness_comp: *const PlayerLivenessComponent,
) !void {
    const realtime_clock: std.Io.Clock = .real;
    const now = realtime_clock.now(io).toSeconds();
    const begin_time = now - day_seconds;
    const end_time = now + activity_window_seconds;

    var activity_list: std.ArrayList(pb.ActivityData) = .empty;

    if (basic_comp.info.attributes.level < activity_unlock_level) {
        log.info("activity feature locked: player level {d} < {d}", .{
            basic_comp.info.attributes.level, activity_unlock_level,
        });
        txn.respond(.{
            .Activities = activity_list,
            .ErrorCode = .Success,
        });
        return;
    }

    const active_daily_activity_id = batch4_activity.activeDailyActivityId(assets);
    const active_map_explore_activity_id = batch4_activity.activeMapExploreActivityId(assets);
    const active_rogue_weekly_id = rogue_weekly.selectCycle(assets, now).activity_id;

    const collect_info = phantom_collect.loadInfo(alloc.gpa, fs, sign_comp.player_id);
    var slash_info = slash_tower.loadInfo(alloc.gpa, fs, basic_comp.player_id);
    defer slash_info.deinit(alloc.gpa);
    var tower_state = tower_helper.loadState(alloc.gpa, fs, basic_comp.player_id);
    defer tower_state.deinit(alloc.gpa);
    const condition_context: condition_eval.Ctx = .{
        .assets = assets,
        .basic_comp = basic_comp,
        .inventory_comp = inventory_comp,
        .quest_comp = quest_comp,
        .side_quest_comp = side_quest,
        .echo_comp = echo_comp,
        .shop_comp = null,
        .slash_tower_info = &slash_info,
        .tower_info = &tower_state,
    };

    // Activity.json ships every historical run of a recurring activity side by
    // side; the live client only runs the newest one. Collapse each Type to
    // its highest Id here, then let the explicit pins below override.
    // ActivityType has sparse wire values (RoleTower = 120, PureUiactivity = 200).
    var newest_id_for_type: [std.enums.directEnumArrayLen(pb.ActivityType, 100)]i32 = @splat(0);
    for (assets.tables.activity.items) |*cfg| {
        if (cfg.HideActivity) continue;
        const activity_type = std.enums.fromInt(pb.ActivityType, cfg.Type) orelse continue;
        const slot: usize = @intCast(@intFromEnum(activity_type));
        if (cfg.Id > newest_id_for_type[slot]) newest_id_for_type[slot] = cfg.Id;
    }

    for (assets.tables.activity.items) |*cfg| {
        if (cfg.HideActivity) continue;

        // Content updates can introduce Type/OpenType values the protocol
        // enum does not know; @enumFromInt would trap in ReleaseSafe and
        // take the whole server down, so skip unknown types.
        const activity_type = std.enums.fromInt(pb.ActivityType, cfg.Type) orelse {
            log.warn("skipping activity {d}: unknown Type {d}", .{ cfg.Id, cfg.Type });
            continue;
        };
        const open_type = std.enums.fromInt(pb.ActivityOpenType, cfg.OpenType) orelse .TimeLimited;

        if (cfg.Id != newest_id_for_type[@as(usize, @intCast(@intFromEnum(activity_type)))]) continue;

        if (activity_type == .Sign and cfg.Id != active_sign_activity_id) continue;
        // DailyAdventure/MapExplore controllers keep one data instance per
        // type (the last created). Serve only the last visible row for each
        // so claims and notifies target the activity the client actually shows;
        // official rotation timestamps are not present in Activity.json.
        if (activity_type == .DailyAdventureActivity and cfg.Id != active_daily_activity_id) continue;
        if (activity_type == .Explore and cfg.Id != active_map_explore_activity_id) continue;
        if (activity_type == .RogueWeekly and active_rogue_weekly_id != 0 and cfg.Id != active_rogue_weekly_id) continue;
        if (activity_type == .RoleTrialActivity and !role_trial.hasRoleTrialContent(assets, cfg.Id)) continue;
        if (activity_type == .RoleSkinTrialActivity and !role_trial.hasRoleSkinTrialContent(assets, cfg.Id)) continue;

        var is_unlock = true;
        if (cfg.PreConditionGroupId > 0 and cfg.PreConditionGroupId <= std.math.maxInt(i32)) {
            is_unlock = condition_eval.evaluateGroup(condition_context, @intCast(cfg.PreConditionGroupId));
        }
        // The 3.8 client expects the theme travel and trial cards to open at
        // player level 8; their quest-step preconditions are not advanced by
        // this private server, so override the failed quest checks here.
        switch (activity_type) {
            .RoleTrialActivity,
            .RoleSkinTrialActivity,
            .MapTravelActivity,
            .RoadBookActivity,
            .RealmBetween,
            .CorniceMeeting,
            .MotorDevelop,
            .MotorcycleIpLink,
            .MotorDecalActivity,
            .LineCross,
            .Encircle,
            .GolemCrackActivity,
            .Avignon,
            .ThroughTrain,
            .AnniversaryTheme,
            .TotalTopUp,
            .ConsumptiveActivity,
            .LongShanMainActivity,
            .TrackMoonActivity,
            .BlackCoastTheme,
            .FishingActivity,
            .PhantomBattleRecord,
            .PhantomBattleRecordGuide,
            .Harvest,
            .FarmGold,
            .DropCatchActivity,
            .TetrisActivity,
            .BossPiling,
            .MotorParkourActivity,
            .MotorParkour,
            .MowTower,
            .BossRushActivity,
            .MotorFight,
            .EdgeRunnerActivity,
            .GiantSystemActivity,
            .RougeActivity,
            .TowerDefenceActivity,
            .TowerGuide,
            .TowerGuideNew,
            .ArtemisActivity,
            .InfrTheme,
            .MoraleActivity,
            .FlagChallenge,
            .CiacconaActivity,
            .RogueWhiteCat,
            .RogueRes,
            .BetHorses,
            => is_unlock = true,
            else => {},
        }

        const activity_read = ActivityExtraInfo.isActivityRead(activity_extra.info, cfg.Id);
        var activity_preopen = ActivityExtraInfo.isActivityPreOpen(activity_extra.info, cfg.Id);
        if (!is_unlock and cfg.PreOpenCondition > 0) {
            activity_preopen = activity_preopen or
                condition_eval.evaluateGroup(condition_context, cfg.PreOpenCondition);
        }
        activity_preopen = activity_preopen and !is_unlock;

        try activity_list.append(alloc.arena, .{
            .Id = cfg.Id,
            .Type = activity_type,
            .BeginShowTime = begin_time,
            .EndShowTime = end_time,
            .BeginOpenTime = begin_time,
            .EndOpenTime = end_time,
            .IsUnlock = is_unlock,
            .IsFirstOpen = is_unlock and !activity_read,
            .ActivityOpenType = open_type,
            .IsPreOpen = activity_preopen,
            .StartTime = begin_time,
            .EndTime = end_time,
            .BeginRewardTimeInternal = begin_time,
            .EndRewardTimeInternal = end_time,
            .Data = buildActivityData(
                assets,
                fs,
                alloc,
                sign_comp,
                echo_comp,
                quest_comp,
                side_quest,
                collect_info,
                basic_comp,
                inventory_comp,
                fight_photo_comp,
                babel_comp,
                activity_extra,
                reset_comp,
                liveness_comp,
                cfg,
                activity_type,
                now,
            ) catch |err| blk: {
                log.warn("failed to build data for activity {d}: {t}", .{ cfg.Id, err });
                break :blk null;
            },
        });
    }

    sign_comp.save(fs, alloc.arena) catch |err| {
        log.warn("failed to save sign info: {t}", .{err});
    };

    log.info("pushed {d} activities", .{activity_list.items.len});
    txn.respond(.{
        .Activities = activity_list,
        .ErrorCode = .Success,
    });
}

pub fn onInitHonamiActivityRequest(
    txn: *Transaction(pb.InitHonamiActivityRequest),
) !void {
    txn.respond(.{
        .ErrorCode = .Success,
        .HonamiStoryActivityData = .{},
    });
}

fn buildActivityData(
    assets: *const Assets,
    fs: *FileSystem,
    alloc: mem.Alloc,
    sign_comp: *PlayerSignComponent,
    echo_comp: *const PlayerEchoComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest: *const PlayerSideQuestComponent,
    collect_info: PhantomCollectInfo,
    basic_comp: *const PlayerBasicComponent,
    inventory_comp: *const PlayerInventoryComponent,
    fight_photo_comp: *const PlayerFightPhotoComponent,
    babel_comp: *const PlayerBabelTowerComponent,
    activity_extra: *const PlayerActivityExtraComponent,
    reset_comp: *const PlayerResetComponent,
    liveness_comp: *const PlayerLivenessComponent,
    cfg: *const ActivityConfig,
    activity_type: pb.ActivityType,
    now: i64,
) !@FieldType(pb.ActivityData, "Data") {
    const Data = @FieldType(pb.ActivityData, "Data");
    var data: Data = null;
    const build_ctx: simple_activity2.BuildContext = .{
        .allocator = alloc.arena,
        .assets = assets,
        .fs = fs,
        .player_id = basic_comp.player_id,
        .activity_id = cfg.Id,
        .now = now,
        .basic_comp = basic_comp,
        .inventory_comp = inventory_comp,
        .quest_comp = quest_comp,
        .side_quest_comp = side_quest,
        .echo_comp = echo_comp,
    };

    // Medium/heavy activity batches; each module returns null for types it
    // does not own so the existing switch below still runs.
    if (try activity_mid_m1.build(build_ctx, activity_type)) |mid_data| {
        data = mid_data;
    }
    if (try activity_mid_m2.build(build_ctx, activity_type)) |mid_data| {
        data = mid_data;
    }
    if (try activity_heavy_h1.build(build_ctx, activity_type)) |heavy_data| {
        data = heavy_data;
    }
    if (try activity_l0_rouge.build(build_ctx, activity_type)) |l0_data| {
        data = l0_data;
    }
    if (try activity_leftover_l1.build(build_ctx, activity_type)) |l1_data| {
        data = l1_data;
    }
    if (try activity_leftover_l2.build(build_ctx, activity_type)) |l2_data| {
        data = l2_data;
    }
    if (try activity_leftover_l3.build(build_ctx, activity_type)) |l3_data| {
        data = l3_data;
    }
    if (try activity_leftover_l4.build(build_ctx, activity_type)) |l4_data| {
        data = l4_data;
    }
    if (try activity_mid_m3.build(build_ctx, activity_type)) |m3_data| {
        data = m3_data;
    }
    if (try activity_mid_m4.build(build_ctx, activity_type)) |m4_data| {
        data = m4_data;
    }
    if (try activity_heavy_h2.build(build_ctx, activity_type)) |h2_data| {
        data = h2_data;
    }
    if (try activity_heavy_h3.build(build_ctx, activity_type)) |h3_data| {
        data = h3_data;
    }

    if (data == null) {
        switch (activity_type) {
        .Sign => {
            if (cfg.Id == active_sign_activity_id) {
                data = .{ .SignActivity = try buildSignActivity(assets, alloc, sign_comp, cfg.Id, now) };
            }
        },
        .Parkour => data = .{ .ParkourActivity = try simple_activity2.buildParkourData(build_ctx) },
        .GatherActivity => data = .{ .GatherActivityInfo = try simple_activity2.buildGatherData(build_ctx) },
        .DoubleInstanceRewardActivity => data = .{ .DoubleInstActivityReward = simple_activity2.buildDoubleInstRewardData(build_ctx, cfg.Id) },
        .RoleTrialActivity => data = .{ .RoleTrialInfoActivity = try role_trial.buildRoleTrialData(
            alloc.arena,
            assets,
            activity_extra.info,
            cfg.Id,
        ) },
        .DailyAdventureActivity => data = .{ .DailyAdventureActivityData = try batch4_activity.buildDailyAdventureData(
            alloc.arena,
            assets,
            activity_extra.info,
            cfg.Id,
            DailyResetScheduler.dayIndex(now),
        ) },
        .LongShanMainActivity => data = .{ .ActivityLongShanMain = .{} },
        .TurnTableActivity => data = .{ .ActivityTurnTableData = try batch4_activity.buildTurntableData(
            alloc.arena,
            assets,
            activity_extra.info,
            cfg.Id,
            turntableWaveplateSpent(reset_comp, now),
            turntableLivenessScore(liveness_comp, now),
            DailyResetScheduler.dayIndex(now),
        ) },
        .ScratchCard => data = .{ .ActivityScratchTicketData = try scratch_card.buildActivityData(
            alloc.arena,
            assets,
            fs,
            basic_comp.player_id,
            cfg.Id,
            turntableWaveplateSpent(reset_comp, now),
        ) },
        .TimePointRewardActivity => data = .{ .ActivityTimePointRewarData = try time_point_reward.buildActivityData(
            alloc.arena,
            assets,
            fs,
            basic_comp.player_id,
            cfg.Id,
        ) },
        .RoleSkinTrialActivity => data = .{ .RoleSkinTrialActivity = try role_trial.buildRoleSkinTrialData(
            alloc.arena,
            assets,
            activity_extra.info,
            cfg.Id,
        ) },
        .RoleTower => data = .{ .RoleTowerActivityData = role_tower_data: {
            var tower_state = role_tower.loadState(fs, alloc.arena, basic_comp.player_id) catch RoleTowerState{};
            defer tower_state.deinit(alloc.gpa);
            break :role_tower_data try role_tower.buildActivityDataForPlayer(
                alloc.arena,
                assets,
                cfg.Id,
                now,
                &tower_state,
            );
        } },
        .RogueWeekly => data = .{ .ActivityWeeklyRogueData = try buildRogueWeeklyActivity(
            assets,
            alloc.arena,
            fs,
            basic_comp,
            inventory_comp,
            now,
        ) },
        .FishingActivity => data = .{ .ActivityFishingData = .{} },
        .Kurotato => data = .{ .KurotatoActivityData = .{} },
        .PhantomBattleRecord => data = .{ .PhantomBattleRecordActivityInfo = .{} },
        .RoleGiftActivity => data = .{ .RoleGiftActivityData = try simple_activity.buildRoleGiftData(
            alloc.arena,
            assets,
            fs,
            basic_comp.player_id,
            cfg.Id,
        ) },
        .NewBieCourse => data = .{ .NewBieCourseActivity = try simple_activity.buildNewBieCourseData(
            alloc.arena,
            assets,
            fs,
            basic_comp.player_id,
            cfg.Id,
        ) },
        .BossRushActivity => data = .{ .BossRushActivityData = .{} },
        .CorniceMeeting => data = .{ .ActivityCorniceMeetingData = .{} },
        .Abyss => data = .{ .DangoAbyssActivityData = .{} },
        .NewbieCarnival => data = .{ .BeginnerCarnivalData = try simple_activity2.buildNewbieCarnivalData(build_ctx) },
        .CoopActivity => data = .{ .RoleCoopActivityData = try simple_activity2.buildCoopData(build_ctx) },
        .SkinRewardActivity => data = .{ .SkinRewardActivityData = try simple_activity2.buildSkinRewardData(build_ctx) },
        .AnniversaryTheme => data = .{ .ThemeCelebration = .{} },
        .MowTower => data = .{ .MowTowerActivityData = .{} },
        .FarmGold => data = .{ .FarmGoldData = .{} },
        .NewTowerClimbing => data = .{ .NewTowerClimbingActivityData = .{} },
        .RougeActivity => data = .{ .ActivityRogueData = .{} },
        .Harvest => data = .{ .HarvestActivity = .{} },
        .TrackMoonActivity => data = .{ .TrackMoonActivityTaskData = .{} },
        .TowerDefenceActivity => data = .{ .TowerDefenseActivityInfo = .{} },
        .TrackMoonPhase => data = .{ .ActivityRoleGiveData = try simple_activity.buildRoleGiveData(
            alloc.arena,
            assets,
            fs,
            basic_comp.player_id,
            cfg.Id,
        ) },
        .RiskHarvest => data = .{ .RiskHarvestActivityData = .{} },
        .BlackCoastTheme => data = .{ .ActivityBlackCoastData = .{} },
        .RogueWhiteCat => data = .{ .DreamLinkActivityData = .{} },
        .PreheatSign => data = .{ .PreheatSignActivityData = try simple_activity2.buildPreheatSignData(build_ctx) },
        .ThroughTrain => data = .{ .ThroughTrainActivityData = .{} },
        .SprintSign => data = .{ .SpringSignData = try batch4_activity.buildSpringSignData(
            alloc.arena,
            assets,
            activity_extra.info,
            cfg.Id,
        ) },
        .MapTravelActivity => data = .{ .MapTravelActivityData = try travel_activity.buildMapTravelData(
            alloc.arena,
            assets,
            activity_extra.info,
            cfg.Id,
        ) },
        .TeamParkOurActivity => data = .{ .SolarisSpeedActivity = try simple_activity2.buildTeamParkourData(build_ctx) },
        .Avignon => data = .{ .ActivityAvignon = .{ .RewardData = pb.ActivityTaskData{} } },
        .Explore => data = .{ .ActivityMapExploreData = try batch4_activity.buildMapExploreData(
            alloc.arena,
            assets,
            activity_extra.info,
            cfg.Id,
        ) },
        .H5CircumFluence => data = .{ .ActivityInviteNewbie = try simple_activity2.buildInviteNewbieData(alloc.arena, basic_comp.player_id) },
        .DangoMonopoly => data = .{ .ActivityDangoMonopolyData = .{} },
        .ActivityLinkage => data = .{ .ActivityLinkageData = try simple_activity2.buildActivityLinkageData(build_ctx) },
        .ConsumptiveActivity => data = .{ .CumulativeShopData = .{} },
        .PhantomBattle => data = .{ .PhantomArenaActivityData = .{} },
        .MoraleActivity => data = .{ .ActivityMoraleData = .{} },
        .FloroRanchActivity => data = .{ .FloroRanchActivityData = .{} },
        .LifePointChallenge => data = .{ .LifePointDrawActivityData = try simple_activity2.buildLifePointData(build_ctx) },
        .TrapDefense => data = .{ .ActivityTrapDefenseData = .{} },
        .JinzhouFlyActivity => data = .{ .ActivitySoarData = simple_activity2.buildActivitySoarData() },
        .FunPlay => data = .{ .ActivityFunPlayData = try simple_activity2.buildFunPlayData(build_ctx) },
        .MoonPhase => data = .{ .ActivityMoonSignInData = try batch4_activity.buildMoonSignInData(
            alloc.arena,
            assets,
            activity_extra.info,
            cfg.Id,
        ) },
        .LineCross => data = .{ .ActivityLineCrossData = .{} },
        .Survivors => data = .{ .SurvivorsActivityData = .{} },
        .WuWuKuji => data = .{ .ActivityPrizeDrawingData = try simple_activity2.buildKujiData(build_ctx) },
        .InfrTheme => data = .{ .InfrThemeActivityPb = .{} },
        .AdvanceNoticeActivity => {
            data = .{ .AdvertisingPageData = simple_activity2.buildAdvanceNoticeData(cfg.Id, now) };
        },
        .PhantomBattleRecordGuide => data = .{ .PhantomBattleGuideActivity = .{} },
        .ArtemisActivity => data = .{ .AdvertisingPageInfo = .{} },
        .MotorcycleIpLink => data = .{ .MotorCycleIpActivityData = .{} },
        .RoadBookActivity => data = .{ .RoadBookActivityInfo = try travel_activity.buildRoadBookData(
            alloc.arena,
            assets,
            activity_extra.info,
            cfg.Id,
        ) },
        .MotorFight => data = .{ .MotorFightActivityPb = .{} },
        .Encircle => data = .{ .EncircleActivityPb = .{} },
        .NewPlayerSupportActivity => data = .{ .NewPlayerSupportActivityData = try simple_activity2.buildNewPlayerSupportData(build_ctx) },
        .SpringFestivalActivity => data = .{ .SpringFestivalActivityInfo = .{} },
        .MotorParkourActivity => data = .{ .MotorParkourActivityInfo = .{} },
        .TotalTopUp => data = .{ .TotalTopUpActivityInfo = .{} },
        .H5View => data = .{ .H5ViewActivityData = .{ .RedDot = false, .AllRewardClaimed = false } },
        .MotorDevelop => data = .{ .MotorDevelopActivityData = .{} },
        .FlagChallenge => data = .{ .FlagChallengeActivityInfo = .{} },
        .Rhythm => data = .{ .RhythmActivityPb = .{} },
        .FeiXue => data = .{ .FeiXuePreheatActivityInfo = try simple_activity2.buildFeiXueData(build_ctx) },
        .DropCatchActivity => data = .{ .DropCatchActivityInfo = .{} },
        .TetrisActivity => data = .{ .TetrisActivityInfo = .{} },
        .PinballActivity => data = .{ .PinballActivityData = .{ .Weapons = pb.PinballWeapons{} } },
        .WuWuWeekSign => data = .{ .WuWuWeekActivity = try batch4_activity.buildWuWuData(
            alloc.arena,
            assets,
            activity_extra.info,
            cfg.Id,
        ) },
        .BossPiling => data = .{ .BossPilingActivityInfo = .{} },
        .GolemCrackActivity => data = .{ .GolemCrackActivityInfo = .{} },
        .EdgeRunnerActivity => data = .{ .EdgeRunnerActivityInfo = .{} },
        .MotorDecalActivity => data = .{ .MotorDecalActivityData = .{} },
        .MotorParkour => data = .{ .OnlineMotorActivityData = .{} },
        .LinkageCheckIn => data = .{ .LinkageCheckInActivityData = try simple_activity.buildLinkageCheckInData(
            alloc.arena,
            assets,
            fs,
            basic_comp.player_id,
            cfg.Id,
        ) },
        .RealmBetween => data = .{ .RealmBetweenActivityInfo = try travel_activity.buildRealmBetweenData(
            alloc.arena,
            assets,
            activity_extra.info,
            cfg.Id,
        ) },
        .ThroughTrainSummary => data = .{ .ThroughTrainSummaryActivityData = .{} },
        .NewPlayerSupportActivityV2 => data = .{ .NewPlayerSupportActivityV2Pb = try simple_activity2.buildNewPlayerSupportV2Data(build_ctx) },
        .NewbieAdventureV2 => data = .{ .NewbieAdventureV2Pb = try simple_activity2.buildNewbieAdventureData(build_ctx) },
        .NewbieCourseV2 => data = .{ .NewbieCourseV2ActivityPb = try simple_activity.buildNewbieCourseV2Data(
            alloc.arena,
            assets,
            fs,
            basic_comp.player_id,
            cfg.Id,
            now,
        ) },
        .NewbieMain => data = .{ .NewbieMainActivityPb = try simple_activity.buildNewbieMainData(
            alloc.arena,
            assets,
            fs,
            basic_comp.player_id,
            cfg.Id,
            quest_comp,
            side_quest,
        ) },
        .RoverRogue => data = .{ .RoverRogueActivityData = .{} },
        .DangoBrawl => data = .{ .DangoBrawlActivityInfo = .{} },
        .QingXiaoPlayThePiano => data = .{ .QingXiaoActivityInfo = try simple_activity2.buildGuQinData(build_ctx) },
        .MatchThreeActivity => data = .{ .MatchThreeActivityInfo = try batch4_activity.buildMatchThreeData(
            alloc.arena,
            assets,
            activity_extra.info,
            cfg.Id,
        ) },
        .GiantSystemActivity => data = .{ .GiantActivityInfo = .{} },
        .PhantomCollect => {
            if (try phantom_collect.buildActivityData(
                alloc,
                assets,
                echo_comp,
                quest_comp,
                side_quest,
                collect_info,
                cfg.Id,
            )) |collect| {
                data = .{ .PhantomCollectActivity = collect };
            }
        },
        .PhotoFight => {
            data = .{ .FightPhotoActivityData = try fight_photo.buildActivityData(
                alloc,
                assets,
                fight_photo_comp.info,
                cfg.Id,
            ) };
        },
        .BabelTower => {
            const item_id = babel_tower.activityItemId(assets, cfg.Id);
            const item_count: i32 = if (item_id > 0) inventory_comp.info.normalItemCount(item_id) else 0;
            data = .{ .BabelTowerActivity = try babel_tower.buildActivityData(
                alloc.arena,
                assets,
                &babel_comp.info,
                item_count,
                cfg.Id,
                now,
            ) };
        },
        else => {},
        }
    }

    return data;
}

fn buildRogueWeeklyActivity(
    assets: *const Assets,
    allocator: std.mem.Allocator,
    fs: *FileSystem,
    basic_comp: *const PlayerBasicComponent,
    inventory_comp: *const PlayerInventoryComponent,
    now: i64,
) !pb.ActivityWeeklyRogueData {
    const cycle = rogue_weekly.selectCycle(assets, now);
    const state = rogue_weekly.loadState(fs, allocator, basic_comp.player_id) catch |err| blk: {
        log.warn("failed to load rogue weekly state for player {d}: {t}", .{ basic_comp.player_id, err });
        break :blk RogueWeeklyState{};
    };
    const score = rogue_weekly.currentScore(assets, inventory_comp);
    const world_level = basic_comp.info.attributes.cur_world_level;

    var awards: std.ArrayList(pb.RogueWeeklyAward) = .empty;
    var computed_max_score: i32 = 0;
    for (assets.tables.rogue_weekly_reward.items) |row| {
        if (row.CycleId != cycle.cycle_id) continue;
        if (row.Score > computed_max_score) computed_max_score = row.Score;
        const claimed = state.cycle_id == cycle.cycle_id and state.isClaimed(row.Id);
        const sign_state: pb.SignState = if (claimed)
            .IsReceive
        else if (score >= row.Score)
            .Unlock
        else
            .Lock;
        try awards.append(allocator, .{
            .SignState = sign_state,
            .CurProgress = @min(score, row.Score),
            .MaxProgress = row.Score,
            .ConfigId = row.Id,
        });
    }

    var max_score = cycle.max_score;
    if (max_score <= 0) max_score = computed_max_score;
    if (max_score <= 0) {
        for (assets.tables.weekly_frame_award.items) |row| {
            if (row.Score > max_score) max_score = row.Score;
        }
    }

    return .{
        .CycleId = cycle.cycle_id,
        .Score = score,
        .RogueWeeklyAward = awards,
        .MaxScore = max_score,
        .CurWorldLevel = if (world_level > 0) world_level else 1,
    };
}

fn signCurrentDay(start_day: i64, now: i64, reward_count: usize) i64 {
    const day = DailyResetScheduler.dayIndex(now);
    const elapsed = day - start_day + 1;
    if (elapsed < 1) return 1;
    if (elapsed > @as(i64, @intCast(reward_count))) return @intCast(reward_count);
    return elapsed;
}

fn buildSignActivity(
    assets: *const Assets,
    alloc: mem.Alloc,
    sign_comp: *PlayerSignComponent,
    activity_id: i32,
    now: i64,
) !pb.SignActivity {
    var reward_count: usize = 7;
    if (assets.tables.activity_sign.getDataById(activity_id)) |config| {
        if (config.SignRewards.len != 0) reward_count = config.SignRewards.len;
    }

    const activity = try sign_comp.info.ensureActivity(
        alloc.gpa,
        activity_id,
        DailyResetScheduler.dayIndex(now),
        reward_count,
    );
    const current_day = signCurrentDay(activity.start_day, now, reward_count);

    var states: std.ArrayList(pb.SignState) = .empty;
    try states.ensureTotalCapacity(alloc.arena, reward_count);
    for (0..reward_count) |i| {
        const state: pb.SignState = if (activity.isReceived(i))
            .IsReceive
        else if (@as(i64, @intCast(i + 1)) <= current_day)
            .Unlock
        else
            .Lock;
        states.appendAssumeCapacity(state);
    }

    return .{
        .SignStateList = states,
        .RewardFree = activity.free_taken,
    };
}
