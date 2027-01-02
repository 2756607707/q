const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const mem = @import("../../mem.zig");
const Transaction = @import("../handlers.zig").Transaction;
const Assets = @import("../../data/Assets.zig");
const PlayerID = @import("../../logic/PlayerID.zig");
const condition_eval = @import("../../logic/helpers/condition_eval.zig");
const tower_slash_progress = @import("../../logic/helpers/tower_slash_progress.zig");
const PlayerBasicComponent = @import("../../logic/component/player/PlayerBasicComponent.zig");
const PlayerInventoryComponent = @import("../../logic/component/player/PlayerInventoryComponent.zig");
const PlayerQuestComponent = @import("../../logic/component/player/PlayerQuestComponent.zig");
const PlayerSideQuestComponent = @import("../../logic/component/player/PlayerSideQuestComponent.zig");
const PlayerEchoComponent = @import("../../logic/component/player/PlayerEchoComponent.zig");
const PlayerShopComponent = @import("../../logic/component/player/PlayerShopComponent.zig");
const PlayerDungeonComponent = @import("../../logic/component/player/PlayerDungeonComponent.zig");

const FileSystem = common.FileSystem;
const log = std.log.scoped(.activity_handler);
const ActivityConfig = @import("../../data/tables/Activity.zig");

const PlayerSignComponent = @import("../../logic/component/player/PlayerSignComponent.zig");
const PlayerFightPhotoComponent = @import("../../logic/component/player/PlayerFightPhotoComponent.zig");
const PlayerBabelTowerComponent = @import("../../logic/component/player/PlayerBabelTowerComponent.zig");
const PlayerActivityExtraComponent = @import("../../logic/component/player/PlayerActivityExtraComponent.zig");
const PlayerResetComponent = @import("../../logic/component/player/PlayerResetComponent.zig");
const PlayerLivenessComponent = @import("../../logic/component/player/PlayerLivenessComponent.zig");
const PhantomCollectInfo = @import("../../fs/PhantomCollectInfo.zig");
const DailyResetScheduler = @import("../../logic/schedulers/DailyResetScheduler.zig");
const ActivityExtraInfo = @import("../../fs/ActivityExtraInfo.zig");
const travel_activity = @import("../../logic/helpers/travel_activity.zig");
const teleport_unlock = @import("../../logic/helpers/teleport_unlock.zig");
const TeleportState = @import("../../fs/TeleportState.zig");
const role_trial = @import("../../logic/helpers/role_trial.zig");
const batch4_activity = @import("../../logic/helpers/batch4_activity.zig");
const fight_photo = @import("../../logic/helpers/fight_photo.zig");
const babel_tower = @import("../../logic/helpers/babel_tower.zig");
const rogue_weekly = @import("../../logic/helpers/rogue_weekly.zig");
const scratch_card = @import("../../logic/helpers/scratch_card.zig");
const time_point_reward = @import("../../logic/helpers/time_point_reward.zig");
const simple_activity = @import("../../logic/helpers/simple_activity_bundle.zig");
const simple_activity2 = @import("../../logic/helpers/simple_activity2.zig");
const phantom_collect = @import("../../logic/helpers/phantom_collect.zig");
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
const activity_new40 = @import("../../logic/helpers/activity_new40.zig");
const day_seconds: i64 = 24 * 60 * 60;
const activity_window_seconds: i64 = 365 * day_seconds;
const active_sign_activity_id: i32 = 100200001;

const EXCLUDED_ACTIVITY = [_]i32{
    100100001, // Gifts of Thawing Frost
    100100002, // Gifts of Celestial Light
    100100003, // Gifts of Lunar Radiance
    100100004, // Gifts of Sea Breeze
    100100005, // Gifts of Fleeting Dreams
    100100006, // Gifts of Joyous Tunes
    100100007, // Gifts of Blue Water
    100100008, // Gifts of the Still Tides
    100100009, // Gifts of Grand Reunion
    100100010, // Gifts of Melodic Verses
    100100011, // Gifts of Applause
    100100012, // Gifts of Grand Symphony
    100100013, // Gifts of the Hunt
    100100014, // Gifts of Approaching Dawn
    100100015, // Gifts of Amber
    100100016, // Gifts of Ink Song
    100100017, // Gifts of Freshers Week
    100100018, // Gifts of Soft Snow
    100100019, // Gifts of Solsworn
    100100020,
    100400001, // Awakening Journey

    // 105800001 (Tidal Defense Simulator) is now served end to end:
    // development level/branch/reset/tech-unlock/item-use persist and push
    // TrapDefenseDevelopInfoUpdateNotify, and the quit handler records
    // pass/star. Removed from the exclusion list so the activity ships.


    100700001, // Intensive Training
    100700002, // Bountiful Crescendo
    100700003, // Chord Cleansing
    100700004,
    100700005,
    100700006,
    100700007,
    100700008,
    100700009,
    100700010,
    100700011,
    100700012,
    100700013,
    100700014,
    100700015,
    100700016,
    100700017,
    100700018,
    100700019,
    100700020,
    100700021,
    100700022,
    100700023,
    100700024,
    100700025,
    100700026,
    100700027,
    100700028,
    100700029,
    100700030,
    100700031,
    100700032,
    100700033,
    100700034,
    100700035,
    100700036,
    100800001, // Alloy Smelt
    100800002, // Alloy Smelt II

    100805001, // Tactical Simulacra: Off Tune
    100805002, // Tactical Simulacra: Off Tune
    100805003, // Tactical Simulacra III
    100805004, // Tactical Simulacra: Off Tune

    108600001, // Knights of the Wild

    102400001, // Solaris Weather Forecast
    102400002, // Ragunna Weather Forecast
    102400003, // Septimont Weather Forecast

    103000001, // Pincer Maneuver Warriors I
    103000002, // Pincer Maneuver Warriors II
    102900001, // Pincer Maneuver Warriors III
    102900002, // Pincer Maneuver Warriors IV

    103300001, // John Wicktorio: No Debts for Old Men
    103300002, // Test Server Training Ground
    103300003, // Blade Hunter: Wilderness

    103200001, // Tales of the Isles

    103500001, // Glamour Couture
    103500002, // Glamour Couture
    103500003, // Glamour Couture

    104000001, // Virtual Crisis: Prototype Trials
    104000002, // Virtual Crisis: Frontier Trials

    104400001, // Cube, Cubic n Cubie

    105100001, // Gilded Nightmarket

    105300002, // Solaris New Voyage Celebration

    107100001, // Whispers Between Stars

    100770001, // Doubled Pawns Matrix: Pilot (legacy season 0)

    107500002, // Startorch for You

    107200001, // Peaks of Prestige: Rekindled Duel

    100300001, // Hazard Revisited

    101700001, // By Moon's Grace
    101700002, // By Moon's Grace: Summary

    101100001, // Echo Hunters

    100, // Overdash Club

    // ---- Minigames whose per-system protocol family the server does not
    // implement at all. Their cards stay visible and their instance dungeon
    // is registered, so a player can enter and the client then issues the
    // whole minigame protocol (SurvivorsRouge / MotorRacing / Flipper have
    // zero server message types). That leaves CallAsync waits with no reply,
    // so the card is kept off the list until the subsystem is built.
    106300001, // Survivors (BindSystems SurvivorsRouge)
    108200002, // MotorParkour (BindSystems MotorRacing)
    108500001, // MotorDevelop (BindSystems MotorRacing)
    // PhantomBattle (Type 52) demonstrates a full card battle protocol: 40
    // PhantomBattle*Request message types exist but none has a server handler,
    // so any card click returns InternalError and the task/badge/master rewards
    // are unreachable. Its per-task rows also have no completion column and the
    // claim helpers (phantomBattleClaim*) carry no completion gate. Hide the
    // card until the whole subsystem + completion source are built together.
    105200001, // PhantomBattle / PhantomArena
    109400001, // PinballActivity (BindSystems Flipper)

};

pub const ActivityEnv = struct {
    assets: *const Assets,
    fs: *FileSystem,
    alloc: mem.Alloc,
    basic_comp: *const PlayerBasicComponent,
    inventory_comp: *const PlayerInventoryComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
    echo_comp: *const PlayerEchoComponent,
    shop_comp: *const PlayerShopComponent,
    dungeon_comp: *const PlayerDungeonComponent,
    sign_comp: *PlayerSignComponent,
    fight_photo_comp: *const PlayerFightPhotoComponent,
    babel_comp: *const PlayerBabelTowerComponent,
    activity_extra: *const PlayerActivityExtraComponent,
    reset_comp: *const PlayerResetComponent,
    liveness_comp: *const PlayerLivenessComponent,
    now: i64,
};

fn isDirectTrainSubActivity(assets: *const Assets, activity_id: i32) bool {
    for (assets.tables.direct_train_main.items) |row| {
        if (std.mem.indexOfScalar(i32, row.SubActivityIds, activity_id) != null) return true;
    }
    return false;
}

fn openByDefault(cfg: *const ActivityConfig) bool {
    if (cfg.HideActivity) return false;
    if (cfg.OpenType == @intFromEnum(pb.ActivityOpenType.Permanent) or
        cfg.OpenType == @intFromEnum(pb.ActivityOpenType.LimitToPermanent)) return true;
    const kind = std.enums.fromInt(pb.ActivityType, cfg.Type) orelse return false;
    return switch (kind) {
        .Sign => cfg.Id == active_sign_activity_id,
        .NewBieCourse, .WorldNewJourney, .NewbieCarnival, .NewPlayerSupportActivity, .NewPlayerSupportActivityV2, .NewbieAdventureV2 => true,
        else => false,
    };
}

test "release28 permanent and beginner cards do not open hidden or seasonal entries" {
    var cfg: ActivityConfig = .{ .Id = 100400001, .Type = 4, .OpenType = 0 };
    try std.testing.expect(openByDefault(&cfg));
    cfg.Type = 32;
    try std.testing.expect(!openByDefault(&cfg));
    cfg.OpenType = 1;
    try std.testing.expect(openByDefault(&cfg));
    cfg.OpenType = 2;
    try std.testing.expect(openByDefault(&cfg));
    cfg.HideActivity = true;
    try std.testing.expect(!openByDefault(&cfg));
}

fn buildEntryForConfig(
    env: ActivityEnv,
    condition_context: condition_eval.Ctx,
    collect_info: PhantomCollectInfo,
    winner: *const ActivityConfig,
) pb.ActivityData {
    const activity_type = std.enums.fromInt(pb.ActivityType, winner.Type) orelse return .{ .Id = winner.Id };
    const open_type = std.enums.fromInt(pb.ActivityOpenType, winner.OpenType) orelse .TimeLimited;

    // The only gate the 4.0 Activity table declares. 373 of 413 rows carry a
    // PreConditionGroupId and all 1.0.0's gate groups resolve to condition
    // types condition_eval.zig implements, so evaluate the real data. A row
    // without a group is unlocked: 3.8's GetActivityOpenStatus applies the
    // gate group when one exists and otherwise leaves the card open, so the
    // six permanent/linkage cards with PreConditionGroupId=0 (LongShan,
    // CircumFluence, ActivityLinkage, Regress, AdvanceNotice, EdgeRunner)
    // must not be forced shut by an open-type default.
    var is_unlock = true;
    if (winner.PreConditionGroupId > 0) {
        is_unlock = condition_eval.evaluateGroup(condition_context, winner.PreConditionGroupId);
    }
    // The DirectTrain onboarding card is gated by early quest steps that a
    // fresh save has not reached; 3.8's server explicitly opened it.
    if (activity_type == .ThroughTrain or activity_type == .ThroughTrainSummary) {
        is_unlock = true;
    }

    // 4.0 has no ActivityPreOpenRequest to persist a pre-open id; a locked
    // activity whose PreOpenCondition group already passes is pre-openable
    // (3.8: IsPreOpen = !IsUnlock && evaluateGroup(PreOpenCondition)).
    const is_pre_open = !is_unlock and winner.PreOpenCondition > 0 and
        condition_eval.evaluateGroup(condition_context, winner.PreOpenCondition);

    return .{
        .Id = winner.Id,
        .Type = activity_type,
        // No authoritative time is in the table; a 0/0 pair is the
        // client's "always in window" encoding (CheckIfInTimeInterval).
        .BeginShowTime = 0,
        .EndShowTime = 0,
        .BeginOpenTime = 0,
        .EndOpenTime = 0,
        .IsUnlock = is_unlock,
        .CompletePreQuests = .empty,
        .IsFirstOpen = false,
        .FinishConditions = .empty,
        .ActivityOpenType = open_type,
        .IsPreOpen = is_pre_open,
        .StartTime = 0,
        .EndTime = 0,
        .BeginRewardTimeInternal = 0,
        .EndRewardTimeInternal = 0,
        .Data = buildActivityData(
            env.assets,
            env.fs,
            env.alloc,
            env.sign_comp,
            env.echo_comp,
            env.quest_comp,
            env.side_quest_comp,
            collect_info,
            env.basic_comp,
            env.inventory_comp,
            env.fight_photo_comp,
            env.babel_comp,
            env.activity_extra,
            env.reset_comp,
            env.liveness_comp,
            env.dungeon_comp,
            winner,
            activity_type,
            env.now,
        ) catch |err| blk: {
            log.warn("failed to build data for activity {d}: {t}", .{ winner.Id, err });
            break :blk null;
        },
    };
}

pub fn buildActivityDataForConfig(
    env: ActivityEnv,
    cfg: *const ActivityConfig,
) pb.ActivityData {
    const collect_info = phantom_collect.loadInfo(env.alloc.gpa, env.fs, env.basic_comp.player_id);
    var slash_info = tower_slash_progress.loadSlashInfo(env.alloc.gpa, env.fs, env.basic_comp.player_id);
    defer if (slash_info) |*info| info.deinit(env.alloc.gpa);
    var tower_state = tower_slash_progress.loadTowerState(env.alloc.gpa, env.fs, env.basic_comp.player_id);
    defer if (tower_state) |*info| info.deinit(env.alloc.gpa);
    const condition_context: condition_eval.Ctx = .{
        .assets = env.assets,
        .basic_comp = env.basic_comp,
        .inventory_comp = env.inventory_comp,
        .quest_comp = env.quest_comp,
        .side_quest_comp = env.side_quest_comp,
        .echo_comp = env.echo_comp,
        .shop_comp = env.shop_comp,
        .dungeon_comp = env.dungeon_comp,
        .slash_tower_info = if (slash_info) |*info| info else null,
        .tower_info = if (tower_state) |*info| info else null,
        // Card unlock only (never a reward claim): a quest the server cannot
        // drive must not hard-lock the card (see condition_eval Ctx field).
        .unlock_gate_lenient = true,
    };
    return buildEntryForConfig(env, condition_context, collect_info, cfg);
}

pub fn onActivityRequest(
    txn: *Transaction(pb.ActivityRequest),
    assets: *const Assets,
    alloc: mem.Alloc,
    player_id: PlayerID,
    fs: *FileSystem,
    basic_comp: *const PlayerBasicComponent,
    inventory_comp: *const PlayerInventoryComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
    echo_comp: *const PlayerEchoComponent,
    shop_comp: *const PlayerShopComponent,
    dungeon_comp: *const PlayerDungeonComponent,
    io: std.Io,
    sign_comp: *PlayerSignComponent,
    fight_photo_comp: *const PlayerFightPhotoComponent,
    babel_comp: *const PlayerBabelTowerComponent,
    activity_extra: *const PlayerActivityExtraComponent,
    reset_comp: *const PlayerResetComponent,
    liveness_comp: *const PlayerLivenessComponent,
) !void {
    var highest_id_map: std.AutoArrayHashMapUnmanaged(i64, *const ActivityConfig) = .empty;

    defer highest_id_map.deinit(alloc.gpa);

    // Activity.json ships each recurring activity side by side under one Type;
    // only the highest Id of each Type is the run the live client shows.
    for (assets.tables.activity.items) |*cfg| {
        const always_open = openByDefault(cfg);
        // Rows on the exclusion list have no server handlers (their client
        // views issue RPCs the server never answers); excluding must win over
        // the always-open default, else the 8 excluded-permanent rows (e.g.
        // Tidal Defense Simulator) re-appear and their views hang on
        // unanswered CallAsyncs.
        if (std.mem.indexOfScalar(i32, &EXCLUDED_ACTIVITY, cfg.Id) != null) continue;
        // Hidden DirectTrain sub activities must still reach the client's
        // ActivityModel: the summary card closes itself when none of its
        // sub activity ids are present there. Each sub is emitted separately
        // instead of collapsing under the shared ThroughTrain Type.
        const is_direct_train_sub = isDirectTrainSubActivity(assets, cfg.Id);
        if (cfg.HideActivity and !is_direct_train_sub) continue;
        if (cfg.Type == @intFromEnum(pb.ActivityType.Sign) and cfg.Id != active_sign_activity_id) continue;

        const key: i64 = if (is_direct_train_sub or always_open) -@as(i64, cfg.Id) else cfg.Type;
        const gop = try highest_id_map.getOrPut(alloc.gpa, key);

        if (!gop.found_existing) {
            gop.value_ptr.* = cfg;
        } else {
            if (cfg.Id > gop.value_ptr.*.Id) {
                gop.value_ptr.* = cfg;
            }
        }
    }

    const now = std.Io.Clock.real.now(io).toSeconds();
    const collect_info = phantom_collect.loadInfo(alloc.gpa, fs, player_id.id);

    var slash_info = tower_slash_progress.loadSlashInfo(alloc.gpa, fs, player_id.id);
    defer if (slash_info) |*info| info.deinit(alloc.gpa);
    var tower_state = tower_slash_progress.loadTowerState(alloc.gpa, fs, player_id.id);
    defer if (tower_state) |*info| info.deinit(alloc.gpa);

    const condition_context: condition_eval.Ctx = .{
        .assets = assets,
        .basic_comp = basic_comp,
        .inventory_comp = inventory_comp,
        .quest_comp = quest_comp,
        .side_quest_comp = side_quest_comp,
        .echo_comp = echo_comp,
        .shop_comp = shop_comp,
        .dungeon_comp = dungeon_comp,
        .slash_tower_info = if (slash_info) |*info| info else null,
        .tower_info = if (tower_state) |*info| info else null,
        // Card unlock only (never a reward claim): see condition_eval Ctx.
        .unlock_gate_lenient = true,
    };

    const env: ActivityEnv = .{
        .assets = assets,
        .fs = fs,
        .alloc = alloc,
        .basic_comp = basic_comp,
        .inventory_comp = inventory_comp,
        .quest_comp = quest_comp,
        .side_quest_comp = side_quest_comp,
        .echo_comp = echo_comp,
        .shop_comp = shop_comp,
        .dungeon_comp = dungeon_comp,
        .sign_comp = sign_comp,
        .fight_photo_comp = fight_photo_comp,
        .babel_comp = babel_comp,
        .activity_extra = activity_extra,
        .reset_comp = reset_comp,
        .liveness_comp = liveness_comp,
        .now = now,
    };

    var activity_list: std.ArrayList(pb.ActivityData) = .empty;
    var it = highest_id_map.iterator();
    while (it.next()) |entry| {
        const winner = entry.value_ptr.*;
        if (std.enums.fromInt(pb.ActivityType, winner.Type) == null) continue;
        try activity_list.append(alloc.arena, buildEntryForConfig(env, condition_context, collect_info, winner));
    }

    log.debug("Pushed {d} unique activities for preview ({d} excluded).", .{
        activity_list.items.len,
        EXCLUDED_ACTIVITY.len,
    });

    txn.respond(.{
        .Activities = activity_list,
        .ErrorCode = .Success,
    });
}

/// 4.0 Honami story activity info. The 4.0 tables exist and the client reads
/// the full config/state bundle from this response.
pub fn onHonamiStoryActivityInfoRequest(
    txn: *Transaction(pb.HonamiStoryActivityInfoRequest),
    assets: *const Assets,
    alloc: mem.Alloc,
    fs: *FileSystem,
    io: std.Io,
    basic_comp: *const PlayerBasicComponent,
    inventory_comp: *const PlayerInventoryComponent,
) !void {
    const requested = txn.message.ActivityId;
    const activity_id: i32 = if (requested > 0) requested else if (assets.tables.honami_story_activity.items.len > 0)
        assets.tables.honami_story_activity.items[0].ActivityId
    else
        0;
    if (activity_id <= 0 or assets.tables.honami_story_activity.getDataById(activity_id) == null) {
        txn.respond(.{ .ErrorCode = if (requested > 0) .HonamiStoryActivityIdErr else .HonamiStoryNoConfig });
        return;
    }
    const data = activity_new40.buildHonamiStory(.{
        .allocator = alloc.arena,
        .assets = assets,
        .fs = fs,
        .player_id = basic_comp.player_id,
        .activity_id = activity_id,
        .now = std.Io.Clock.real.now(io).toSeconds(),
        .basic_comp = basic_comp,
        .inventory_comp = inventory_comp,
    }) catch |err| blk: {
        log.warn("failed to build honami data for activity {d}: {t}", .{ activity_id, err });
        break :blk pb.HonamiStoryActivityInfo{};
    };
    txn.respond(.{ .ErrorCode = .Success, .HonamiStoryActivityInfo = data });
}

fn turntableWaveplateSpent(reset_comp: *const PlayerResetComponent, now: i64) i32 {
    if (reset_comp.info.waveplate_spent_day != DailyResetScheduler.dayIndex(now)) return 0;
    return @max(reset_comp.info.waveplate_spent_today, 0);
}

fn turntableLivenessScore(liveness_comp: *const PlayerLivenessComponent, now: i64) i32 {
    if (liveness_comp.info.last_reset_day != DailyResetScheduler.dayIndex(now)) return 0;
    return @max(liveness_comp.info.liveness_count, 0);
}

pub fn buildActivityData(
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
    dungeon_comp: *const PlayerDungeonComponent,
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
        .dungeon_comp = dungeon_comp,
    };

    // Medium/heavy activity batches; each module returns null for types it
    // does not own so the existing switch below still runs. A module can
    // return a null inner optional when it does not own the type, so only
    // non-null values may replace the data selected by an earlier module.
    if (try activity_mid_m1.build(build_ctx, activity_type)) |mid_data| applyBuilderData(&data, mid_data);
    if (try activity_mid_m2.build(build_ctx, activity_type)) |mid_data| applyBuilderData(&data, mid_data);
    if (try activity_heavy_h1.build(build_ctx, activity_type)) |heavy_data| applyBuilderData(&data, heavy_data);
    if (try activity_l0_rouge.build(build_ctx, activity_type)) |l0_data| applyBuilderData(&data, l0_data);
    if (try activity_leftover_l1.build(build_ctx, activity_type)) |l1_data| applyBuilderData(&data, l1_data);
    if (try activity_leftover_l2.build(build_ctx, activity_type)) |l2_data| applyBuilderData(&data, l2_data);
    if (try activity_leftover_l3.build(build_ctx, activity_type)) |l3_data| applyBuilderData(&data, l3_data);
    if (try activity_leftover_l4.build(build_ctx, activity_type)) |l4_data| applyBuilderData(&data, l4_data);
    if (try activity_mid_m3.build(build_ctx, activity_type)) |m3_data| applyBuilderData(&data, m3_data);
    if (try activity_mid_m4.build(build_ctx, activity_type)) |m4_data| applyBuilderData(&data, m4_data);
    if (try activity_heavy_h2.build(build_ctx, activity_type)) |h2_data| applyBuilderData(&data, h2_data);
    if (try activity_heavy_h3.build(build_ctx, activity_type)) |h3_data| applyBuilderData(&data, h3_data);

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
        .RiskHarvest => data = .{ .RiskHarvestActivityData = try activity_heavy_h2.buildRiskHarvest(build_ctx) },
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
        .MapTravelActivity => data = .{ .MapTravelActivityData = travel_data: {
            // The task crate's completion link lives in TeleportState (beacon
            // claims / world-quest finishes); load it once per build.
            var tp_state = teleport_unlock.loadState(alloc.gpa, alloc.arena, fs, basic_comp.player_id) catch TeleportState{};
            defer tp_state.deinit(alloc.gpa);
            break :travel_data try travel_activity.buildMapTravelData(
                alloc.arena,
                assets,
                activity_extra.info,
                cfg.Id,
                &quest_comp.info,
                &tp_state,
            );
        } },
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
        .RoadBookActivity => data = .{ .RoadBookActivityInfo = travel_data: {
            var tp_state = teleport_unlock.loadState(alloc.gpa, alloc.arena, fs, basic_comp.player_id) catch TeleportState{};
            defer tp_state.deinit(alloc.gpa);
            break :travel_data try travel_activity.buildRoadBookData(
                alloc.arena,
                assets,
                activity_extra.info,
                cfg.Id,
                &quest_comp.info,
                &tp_state,
            );
        } },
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
        .RealmBetween => data = .{ .RealmBetweenActivityInfo = travel_data: {
            var tp_state = teleport_unlock.loadState(alloc.gpa, alloc.arena, fs, basic_comp.player_id) catch TeleportState{};
            defer tp_state.deinit(alloc.gpa);
            break :travel_data try travel_activity.buildRealmBetweenData(
                alloc.arena,
                assets,
                activity_extra.info,
                cfg.Id,
                &quest_comp.info,
                &tp_state,
            );
        } },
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
        .HonamiStory => data = .{ .HonamiStoryActivityData = try activity_new40.buildHonamiStory(build_ctx) },
        .DiceGame => data = .{ .DiceGameActivityData = try activity_new40.buildDiceGame(build_ctx) },
        .Archipelago => data = .{ .ArchipelagoActivityInfo = try activity_new40.buildArchipelago(build_ctx) },
        .MechaSync => data = .{ .MechaSyncActivityInfo = try activity_new40.buildMechaSync(build_ctx) },
        .Geograph => data = .{ .GeographActivityInfo = try activity_new40.buildGeograph(build_ctx) },
        .MainlineRewardActivity => data = .{ .MainlineRewardActivityInfo = try activity_new40.buildMainlineReward(build_ctx) },
        .InfrThemeV2 => data = .{ .InfrThemeActivityPb = try activity_new40.buildInfrThemeV2(build_ctx) },
        else => {},
        }
    }

    return data;
}

fn applyBuilderData(
    target: *@FieldType(pb.ActivityData, "Data"),
    candidate: @FieldType(pb.ActivityData, "Data"),
) void {
    if (candidate) |value| target.* = value;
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
