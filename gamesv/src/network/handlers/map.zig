const std = @import("std");
const common = @import("common");
const pb = @import("proto").pb;
const mem = @import("../../mem.zig");
const Transaction = @import("../handlers.zig").Transaction;
const Assets = @import("../../data/Assets.zig");
const PlayerMapComponent = @import("../../logic/component/player/PlayerMapComponent.zig");
const PlayerInventoryComponent = @import("../../logic/component/player/PlayerInventoryComponent.zig");
const PlayerBasicComponent = @import("../../logic/component/player/PlayerBasicComponent.zig");
const PlayerRoleComponent = @import("../../logic/component/player/PlayerRoleComponent.zig");
const PlayerWeaponComponent = @import("../../logic/component/player/PlayerWeaponComponent.zig");
const PlayerEchoComponent = @import("../../logic/component/player/PlayerEchoComponent.zig");
const PlayerQuestComponent = @import("../../logic/component/player/PlayerQuestComponent.zig");
const PlayerSideQuestComponent = @import("../../logic/component/player/PlayerSideQuestComponent.zig");
const PlayerWorldComponent = @import("../../logic/component/player/PlayerWorldComponent.zig");
const PlayerDungeonComponent = @import("../../logic/component/player/PlayerDungeonComponent.zig");
const WorldIndex = @import("../../data/WorldIndex.zig");
const MapInfo = @import("../../fs/MapInfo.zig");
const Scene = @import("../../logic/Scene.zig");
const EventQueue = @import("../../logic/EventQueue.zig");
const quest_reward = @import("../../logic/helpers/quest_reward.zig");
const quest_conditions = @import("../../logic/helpers/quest_conditions.zig");
const moon_building = @import("../../logic/helpers/moon_building.zig");
const BuildingInfo = @import("../../fs/BuildingInfo.zig");
const log_capture = @import("../../log_capture.zig");

const FileSystem = common.FileSystem;
const VarValue = @typeInfo(@FieldType(pb.VarDefinePb, "Value")).optional.child;
const lahai_roi_dungeon_id = 906;
const full_explore_percent = 100;

fn appendTrackedIds(arena: std.mem.Allocator, map_comp: *const PlayerMapComponent) !std.ArrayList(i32) {
    var ids: std.ArrayList(i32) = .empty;
    try ids.appendSlice(arena, map_comp.info.tracked_mark_ids);
    return ids;
}

fn appendCustomMarks(arena: std.mem.Allocator, map_comp: *const PlayerMapComponent) !std.ArrayList(pb.MarkPointInfo) {
    var marks: std.ArrayList(pb.MarkPointInfo) = .empty;
    for (map_comp.info.custom_marks) |saved_mark| {
        try marks.append(arena, saved_mark.toPb());
    }
    return marks;
}

// The client treats this list as the set of stage rewards it has already
// obtained (ExploreProgressController msg 25441 -> UpdateAchievedStageReward
// sets State=3), so it must be the claimed ids, never the unclaimed ones.
fn appendClaimedStageRewardIds(
    arena: std.mem.Allocator,
    map_comp: *const PlayerMapComponent,
) !std.ArrayList(i32) {
    var reward_ids: std.ArrayList(i32) = .empty;
    try reward_ids.appendSlice(arena, map_comp.info.claimed_stage_rewards);
    return reward_ids;
}

fn countFinishedQuests(
    assets: *const Assets,
    quest_comp: *const PlayerQuestComponent,
    side_comp: *const PlayerSideQuestComponent,
    dungeon: i32,
    total: *i32,
) i32 {
    var done: i32 = 0;
    total.* = 0;
    for (assets.story.quests) |quest| {
        // Hold-distributed side quests can never be started by
        // tryStartSideQuest (only System/Interact), so counting them in the
        // denominator would cap the percent below the 50/75/100 thresholds
        // and make those stage rewards unclaimable forever.
        if (quest.side and !std.mem.eql(u8, quest.distribute, "System") and
            !std.mem.eql(u8, quest.distribute, "Interact")) continue;
        if (dungeon != 0 and quest.dungeon != dungeon) continue;
        total.* += 1;
        const finished = if (quest.side)
            side_comp.quest.info.hasFinished(quest.id)
        else
            quest_comp.info.hasFinished(quest.id);
        if (finished) done += 1;
    }
    return done;
}

// The 3.8 protocol has no client report of exploration content (chests,
// puzzles), so the only server-observable progress is story content: the share
// of planned quests finished for the area's map. A finished quest counts
// toward every area of its dungeon; dungeons without planned quests fall back
// to the global story share. First-visit progress stays as a floor.
fn storyExplorePercent(
    assets: *const Assets,
    quest_comp: *const PlayerQuestComponent,
    side_comp: *const PlayerSideQuestComponent,
    area_id: i32,
) i32 {
    const dungeon = if (assets.tables.area.getDataById(area_id)) |area| area.DungeonId else 0;
    var total: i32 = 0;
    var done = countFinishedQuests(assets, quest_comp, side_comp, dungeon, &total);
    if (total == 0) {
        done = countFinishedQuests(assets, quest_comp, side_comp, 0, &total);
    }
    if (total == 0) return 0;

    const percent = @divTrunc(@as(i64, done) * 100 + @as(i64, total) - 1, @as(i64, total));
    return @intCast(@min(percent, 100));
}

// World entities that count toward an area's exploration denominator: the
// one-time content WorldIndex holds for the area and every area nested under
// it (treasure boxes, sonance caskets, level-play rewards). Consumed state
// comes from PlayerWorldComponent, the same record chest opening writes.
// Monsters are excluded on purpose: they respawn and write no consumed state,
// so counting them capped the percent below 100 and starved the 25/50/75/100
// stage rewards.
fn worldExplorePercent(
    assets: *const Assets,
    world_index: *const WorldIndex,
    world_comp: *const PlayerWorldComponent,
    area_id: i32,
) ?i32 {
    if (area_id <= 0) return null;
    const totals = world_index.countInAreaSubtree(&assets.tables, area_id);
    if (totals.total <= 0) return null;

    return world_index.areaExplorePercent(&assets.tables, world_comp, area_id);
}

// Per-row percent comes from WorldIndex (a row with no countable content
// mirrors the area percent instead of a hard 0).
fn effectiveAreaPercent(
    assets: *const Assets,
    map_comp: *const PlayerMapComponent,
    quest_comp: *const PlayerQuestComponent,
    side_comp: *const PlayerSideQuestComponent,
    world_index: ?*const WorldIndex,
    world_comp: ?*const PlayerWorldComponent,
    area_id: i32,
) i32 {
    // The entity-based share is the real denominator the client draws
    // against; the story share only floors it so early exploration still
    // shows progress before the first chest is opened.
    const world_percent = if (world_index != null and world_comp != null)
        worldExplorePercent(assets, world_index.?, world_comp.?, area_id)
    else
        null;
    const story_percent = storyExplorePercent(assets, quest_comp, side_comp, area_id);
    const visit_percent = map_comp.info.areaPercent(area_id);
    var best = @max(story_percent, visit_percent);
    if (world_percent) |percent| best = @max(best, percent);
    return @min(100, best);
}

fn pendingWithoutId(gpa: std.mem.Allocator, ids: []const i32, remove_id: i32) ![]i32 {
    if (ids.len <= 1) return &.{};
    const next = try gpa.alloc(i32, ids.len - 1);
    var count: usize = 0;
    var removed = false;
    for (ids) |id| {
        if (id == remove_id and !removed) {
            removed = true;
            continue;
        }
        if (count < next.len) {
            next[count] = id;
            count += 1;
        }
    }
    if (count == next.len) return next;
    if (count == 0) {
        gpa.free(next);
        return &.{};
    }
    const shrunk = try gpa.dupe(i32, next[0..count]);
    gpa.free(next);
    return shrunk;
}

fn mapInfoSave(
    player_id: i32,
    info: MapInfo,
    arena: std.mem.Allocator,
) !FileSystem.Save {
    return .{
        .path = try std.fmt.allocPrint(arena, "player/{d}/{s}", .{ player_id, MapInfo.data_path }),
        .content = try @import("../../fs/file_util.zig").serializeZon(arena, info),
    };
}

// Pays every claim in pending_stage_grants. Each payout, its achievement
// progress and the pending-id removal land in one writeRewards transaction, so
// a crash either rolls the whole payout back (retried from pending) or commits
// it once. Notification failures never abort the payout loop.
fn payPendingStageGrants(
    txn: anytype,
    events: *EventQueue,
    alloc: mem.Alloc,
    fs: *FileSystem,
    assets: *const Assets,
    map_comp: *PlayerMapComponent,
    inventory_comp: *PlayerInventoryComponent,
    basic_comp: *PlayerBasicComponent,
    role_comp: *PlayerRoleComponent,
    weapon_comp: *PlayerWeaponComponent,
    echo_comp: *PlayerEchoComponent,
    io: std.Io,
) !void {
    while (map_comp.info.pending_stage_grants.len != 0) {
        const reward_id = map_comp.info.pending_stage_grants[0];
        const config = assets.tables.explore_progress_reward.getDataById(reward_id) orelse {
            const old_pending = map_comp.info.pending_stage_grants;
            const next_pending = try pendingWithoutId(alloc.gpa, old_pending, reward_id);
            var committed_pending = false;
            errdefer if (!committed_pending and next_pending.len != 0) alloc.gpa.free(next_pending);
            var view = map_comp.info;
            view.pending_stage_grants = next_pending;
            const save = try mapInfoSave(map_comp.player_id, view, alloc.arena);
            try fs.writeRewards(&.{save});
            if (old_pending.len != 0) alloc.gpa.free(old_pending);
            map_comp.info.pending_stage_grants = next_pending;
            committed_pending = true;
            continue;
        };

        var stage = try quest_reward.initStaged(alloc.gpa, inventory_comp, basic_comp);
        defer quest_reward.deinitStage(&stage, alloc.gpa);
        _ = quest_reward.grantStaged(
            alloc,
            fs,
            assets,
            events,
            role_comp,
            weapon_comp,
            &stage,
            config.DropReward,
        ) catch |err| {
            std.log.scoped(.map).err("failed to stage pending explore reward {d}: {t}", .{ reward_id, err });
            return;
        };

        const old_pending = map_comp.info.pending_stage_grants;
        const next_pending = try pendingWithoutId(alloc.gpa, old_pending, reward_id);
        var pending_committed = false;
        defer if (!pending_committed and next_pending.len != 0) alloc.gpa.free(next_pending);
        var view = map_comp.info;
        view.pending_stage_grants = next_pending;
        const map_save = try mapInfoSave(map_comp.player_id, view, alloc.arena);
        quest_reward.commitStage(
            alloc,
            fs,
            assets,
            events,
            inventory_comp,
            basic_comp,
            role_comp,
            weapon_comp,
            &stage,
            &.{map_save},
        ) catch |err| {
            log_capture.err(.map, "failed to commit pending explore reward {d}: {t}", .{ reward_id, err });
            return;
        };
        if (old_pending.len != 0) alloc.gpa.free(old_pending);
        map_comp.info.pending_stage_grants = next_pending;
        pending_committed = true;

        quest_reward.pushOutcome(&stage.out, txn.conn, alloc, io, basic_comp) catch |err| {
            std.log.scoped(.map).err("failed to push pending reward {d} notify: {t}", .{ reward_id, err });
        };
        quest_reward.pushNewRoles(
            alloc,
            txn.conn,
            io,
            assets,
            role_comp,
            weapon_comp,
            echo_comp,
            stage.out.new_roles.items,
        );
    }
}

const CountryExploreScoreData = struct {
    score: i32,
    received: std.ArrayList(pb.CountryExploreScoreReceived),
};

fn appendExploreLevel(
    levels: *std.ArrayList(pb.CountryExploreLevel),
    arena: std.mem.Allocator,
    assets: *const Assets,
    country_id: i32,
    player_score: i32,
) !void {
    var best: ?i32 = null;
    for (assets.tables.explore_reward.items) |reward| {
        if (reward.Country != country_id or reward.NeedScore > player_score) continue;
        best = @max(best orelse 0, reward.ExploreLevel);
    }
    if (best) |level| try levels.append(arena, .{ .CountryId = country_id, .ExploreLevel = level });
}

fn buildCountryExploreScoreData(
    arena: std.mem.Allocator,
    assets: *const Assets,
    country_id: i32,
    map_comp: *const PlayerMapComponent,
    quest_comp: *const PlayerQuestComponent,
    side_comp: *const PlayerSideQuestComponent,
    world_comp: *const PlayerWorldComponent,
) !CountryExploreScoreData {
    var received: std.ArrayList(pb.CountryExploreScoreReceived) = .empty;
    var total_score: i32 = 0;

    for (assets.tables.explore_score.items) |score_cfg| {
        const area = assets.tables.area.getDataById(score_cfg.Area) orelse continue;
        if (area.CountryId != country_id) continue;

        const actual_percent = effectiveAreaPercent(assets, map_comp, quest_comp, side_comp, &assets.world, world_comp, score_cfg.Area);
        var thresholds: std.ArrayList(i32) = .empty;
        var it = score_cfg.Score.map.iterator();
        while (it.next()) |entry| {
            // Score is awarded per threshold actually reached. Summing every
            // row regardless of progress inflated the reported country score.
            if (entry.key_ptr.* > actual_percent) continue;
            try thresholds.append(arena, entry.key_ptr.*);
            total_score += entry.value_ptr.*;
        }
        if (thresholds.items.len == 0) continue;

        try received.append(arena, .{
            .AreaId = score_cfg.Area,
            .ExploreProgress = thresholds,
        });
    }

    return .{
        .score = total_score,
        .received = received,
    };
}

pub fn onMapTraceRequest(
    txn: *Transaction(pb.MapTraceRequest),
    map_comp: *PlayerMapComponent,
    fs: *FileSystem,
    alloc: mem.Alloc,
) !void {
    try map_comp.info.trackMark(alloc.gpa, txn.message.MarkId);
    try map_comp.save(fs, alloc.arena);

    txn.respond(.{
        .ErrorCode = .Success,
        .MarkId = txn.message.MarkId,
    });
}

pub fn onMapCancelTraceRequest(
    txn: *Transaction(pb.MapCancelTraceRequest),
    map_comp: *PlayerMapComponent,
    fs: *FileSystem,
    alloc: mem.Alloc,
) !void {
    try map_comp.info.untrackMark(alloc.gpa, txn.message.MarkId);
    try map_comp.save(fs, alloc.arena);

    txn.respond(.{
        .ErrorCode = .Success,
        .MarkId = txn.message.MarkId,
    });
}

pub fn onMapTraceInfoRequest(
    txn: *Transaction(pb.MapTraceInfoRequest),
    map_comp: *PlayerMapComponent,
    alloc: mem.Alloc,
    io: std.Io,
) !void {
    const marks = try appendCustomMarks(alloc.arena, map_comp);
    if (marks.items.len != 0) {
        try txn.conn.push(alloc.gpa, io, pb.MapMarkInfoNotify{ .InfoList = marks });
    }

    txn.respond(.{
        .ErrorCode = .Success,
        .MarkIdList = try appendTrackedIds(alloc.arena, map_comp),
    });
}

pub fn onMapMarkRequest(
    txn: *Transaction(pb.MapMarkRequest),
    map_comp: *PlayerMapComponent,
    fs: *FileSystem,
    alloc: mem.Alloc,
    io: std.Io,
) !void {
    const request_mark = txn.message.MarkPointRequestInfo orelse {
        txn.respond(.{ .ErrorCode = .RequestParamError });
        return;
    };

    const saved_mark = try map_comp.info.addCustomMark(alloc.gpa, request_mark);
    try map_comp.save(fs, alloc.arena);

    const mark = saved_mark.toPb();

    try txn.conn.push(alloc.gpa, io, pb.MapMarkAddNotify{ .Info = mark });

    txn.respond(.{
        .ErrorCode = .Success,
        .Info = mark,
    });
}

pub fn onMapRemoveMarkRequest(
    txn: *Transaction(pb.MapRemoveMarkRequest),
    map_comp: *PlayerMapComponent,
    fs: *FileSystem,
    alloc: mem.Alloc,
    io: std.Io,
) !void {
    // 4.0 renamed RemoveMapMarkRequest.MarkList (#4) to MapRemoveMarkRequest.MarkIds.
    try map_comp.info.deleteCustomMarks(alloc.gpa, txn.message.MarkIds.items);
    try map_comp.save(fs, alloc.arena);

    try txn.conn.push(alloc.gpa, io, pb.MapMarkInfoNotify{
        .InfoList = try appendCustomMarks(alloc.arena, map_comp),
    });

    txn.respond(.{
        .ErrorCode = .Success,
        .MarkIds = txn.message.MarkIds,
    });
}

pub fn onMapUnlockFieldInfoRequest(
    txn: *Transaction(pb.MapUnlockFieldInfoRequest),
    assets: *const Assets,
    alloc: mem.Alloc,
    io: std.Io,
) !void {
    var fields: std.ArrayList(i32) = .empty;

    for (assets.tables.map_fog.items) |fog| {
        try fields.append(alloc.arena, fog.Fog);
    }

    var multi_maps: std.ArrayList(i32) = .empty;
    var map_blocks: std.ArrayList(i32) = .empty;

    for (assets.tables.multi_map.items) |multi| {
        try multi_maps.append(alloc.arena, multi.Id);
    }
    for (assets.tables.map_block_info.items) |block| {
        try map_blocks.append(alloc.arena, block.BlockId);
    }

    try txn.conn.push(alloc.gpa, io, pb.MapUnlockDataNotify{
        .UnlockMultiMapIds = multi_maps,
        .UnlockMapBlockIds = map_blocks,
    });

    txn.respond(.{
        .ErrorCode = .Success,
        .FieldId = fields,
    });
}

pub fn onExploreProgressRequest(
    txn: *Transaction(pb.ExploreProgressRequest),
    events: *EventQueue,
    assets: *const Assets,
    map_comp: *PlayerMapComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
    inventory_comp: *PlayerInventoryComponent,
    basic_comp: *PlayerBasicComponent,
    role_comp: *PlayerRoleComponent,
    weapon_comp: *PlayerWeaponComponent,
    echo_comp: *PlayerEchoComponent,
    world_comp: *const PlayerWorldComponent,
    fs: *FileSystem,
    alloc: mem.Alloc,
    io: std.Io,
) !void {
    // Retry any claim whose payout was interrupted by a crash or a closed
    // connection; the id stays pending until the grant has been written.
    try payPendingStageGrants(
        txn,
        events,
        alloc,
        fs,
        assets,
        map_comp,
        inventory_comp,
        basic_comp,
        role_comp,
        weapon_comp,
        echo_comp,
        io,
    );

    // AreaIds selects detail rows. Level totals always use the whole country.
    var levels: std.ArrayList(pb.CountryExploreLevel) = .empty;
    const rewards = assets.tables.explore_reward.items;
    countries: for (rewards, 0..) |row, index| {
        for (rewards[0..index]) |prev| {
            if (prev.Country == row.Country) continue :countries;
        }
        const data = try buildCountryExploreScoreData(alloc.arena, assets, row.Country, map_comp, quest_comp, side_quest_comp, world_comp);
        try appendExploreLevel(&levels, alloc.arena, assets, row.Country, data.score);
    }
    try txn.conn.push(alloc.gpa, io, pb.ExploreLevelNotify{ .CountryExploreLevel = levels });

    try txn.conn.push(alloc.gpa, io, pb.ExploreProgressRewardIdsNotify{
        .AreaStageRewardDataList = try appendClaimedStageRewardIds(alloc.arena, map_comp),
    });

    var area_progress: std.ArrayList(pb.AreaExploreInfo) = .empty;

    for (txn.message.AreaIds.items) |area_id| {
        const percent = effectiveAreaPercent(
            assets,
            map_comp,
            quest_comp,
            side_quest_comp,
            &assets.world,
            world_comp,
            area_id,
        );

        // The client renders one detail row per ExploreType of the area and
        // reads its percent from this list; an empty list showed every row as
        // 0%, even at 100% area progress. The id must be the ExploreProgress
        // config row id: the client maps it back to the row's ExploreType.
        var type_totals: std.ArrayList(WorldIndex.ExploreTypeTotals) = .empty;
        WorldIndex.collectExploreTypeTotals(
            &assets.world,
            &assets.tables,
            world_comp,
            area_id,
            &type_totals,
            alloc.arena,
        ) catch {};
        var progress_items: std.ArrayList(pb.OneExploreItem) = .empty;
        for (type_totals.items) |totals| {
            if (totals.progress_id == 0) continue;
            try progress_items.append(alloc.arena, .{
                .ExploreProgressId = totals.progress_id,
                .ExplorePercent = totals.percent,
                .CurCount = totals.done,
                .TotalCount = totals.total,
                .IsLocked = false,
            });
        }

        try area_progress.append(alloc.arena, .{
            .AreaId = area_id,
            .ExploreProgress = progress_items,
            .ExplorePercent = percent,
        });
    }

    txn.respond(.{
        .AreaProgress = area_progress,
    });
}

pub fn onExploreProgressRewardRequest(
    txn: *Transaction(pb.ExploreProgressRewardRequest),
    events: *EventQueue,
    alloc: mem.Alloc,
    fs: *FileSystem,
    assets: *const Assets,
    map_comp: *PlayerMapComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
    inventory_comp: *PlayerInventoryComponent,
    basic_comp: *PlayerBasicComponent,
    role_comp: *PlayerRoleComponent,
    weapon_comp: *PlayerWeaponComponent,
    echo_comp: *PlayerEchoComponent,
    world_comp: *const PlayerWorldComponent,
    io: std.Io,
) !void {
    // 4.0 renamed ReceiveAreaStageRewardAsync(.*) to ExploreProgressReward(.*),
    // AreaStageRewardDataList (#8 request / #11 response) to RewardIds.
    // Validate every requested stage before touching anything: a mid-list
    // failure after partial grants would leave items paid but unmarked.
    for (txn.message.RewardIds.items) |reward_id| {
        const config = assets.tables.explore_progress_reward.getDataById(reward_id) orelse {
            txn.respond(.{});
            return;
        };
        if (map_comp.info.hasClaimedStageReward(reward_id)) continue;
        const percent = effectiveAreaPercent(
            assets,
            map_comp,
            quest_comp,
            side_quest_comp,
            &assets.world,
            world_comp,
            config.Area,
        );
        if (percent < config.NeedExploreProgress) {
            txn.respond(.{});
            return;
        }
    }

    // Ledger first: record both the claim and a pending-payout entry, then
    // persist them in one map_info write. A crash or a client retry can never
    // pay twice, and an interrupted payout is retried on the next explore
    // request because the id stays in pending_stage_grants until it is paid.
    var claimed: std.ArrayList(i32) = .empty;
    for (txn.message.RewardIds.items) |reward_id| {
        if (map_comp.info.hasClaimedStageReward(reward_id)) continue;
        try map_comp.info.addClaimedStageReward(alloc.gpa, reward_id);
        map_comp.info.addPendingStageGrant(alloc.gpa, reward_id) catch |err| {
            map_comp.info.removeClaimedStageReward(alloc.gpa, reward_id);
            return err;
        };
        try claimed.append(alloc.arena, reward_id);
    }

    if (claimed.items.len != 0) {
        map_comp.save(fs, alloc.arena) catch |err| {
            for (claimed.items) |reward_id| {
                map_comp.info.removeClaimedStageReward(alloc.gpa, reward_id);
                map_comp.info.removePendingStageGrant(alloc.gpa, reward_id);
            }
            std.log.scoped(.map).err("failed to save explore reward claims: {t}", .{err});
            txn.respond(.{});
            return;
        };
    }

    try payPendingStageGrants(
        txn,
        events,
        alloc,
        fs,
        assets,
        map_comp,
        inventory_comp,
        basic_comp,
        role_comp,
        weapon_comp,
        echo_comp,
        io,
    );

    txn.respond(.{
        .RewardIds = claimed,
    });
}

pub fn onCountryExploreScoreInfoRequest(
    txn: *Transaction(pb.CountryExploreScoreInfoRequest),
    assets: *const Assets,
    map_comp: *const PlayerMapComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
    world_comp: *const PlayerWorldComponent,
    alloc: mem.Alloc,
    io: std.Io,
) !void {
    const country_id = txn.message.CountryId;

    const score_data = try buildCountryExploreScoreData(alloc.arena, assets, country_id, map_comp, quest_comp, side_quest_comp, world_comp);
    var levels: std.ArrayList(pb.CountryExploreLevel) = .empty;
    try appendExploreLevel(&levels, alloc.arena, assets, country_id, score_data.score);

    try txn.conn.push(alloc.gpa, io, pb.ExploreLevelNotify{ .CountryExploreLevel = levels });
    txn.respond(.{
        .ExploreScore = score_data.score,
        .CountryExploreScoreReceived = score_data.received,
    });
}

pub fn onMulExploreScoreRewardRequest(
    txn: *Transaction(pb.MulExploreScoreRewardRequest),
    assets: *const Assets,
    map_comp: *PlayerMapComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
    world_comp: *const PlayerWorldComponent,
    inventory_comp: *PlayerInventoryComponent,
    basic_comp: *PlayerBasicComponent,
    role_comp: *PlayerRoleComponent,
    weapon_comp: *PlayerWeaponComponent,
    echo_comp: *PlayerEchoComponent,
    events: *EventQueue,
    fs: *FileSystem,
    alloc: mem.Alloc,
    io: std.Io,
) !void {
    // 4.0 renamed MultiExploreScoreRewardRequest to MulExploreScoreRewardRequest
    // and its field nBs (#7) to Rewards; same map<int32,int32> layout.
    if (txn.message.Rewards.items.len == 0) {
        txn.respond(.{ .ErrorCode = .RequestParamError });
        return;
    }
    const entry = txn.message.Rewards.items[0];
    // Rewards is (country, threshold) pairs requested for claim. Each threshold
    // pays exactly one ExploreReward row, once per player.
    const country_id = entry.key;
    const threshold = entry.value;

    const row = blk: {
        for (assets.tables.explore_reward.items) |reward| {
            if (reward.Country != country_id) continue;
            if (reward.NeedScore != threshold) continue;
            break :blk reward;
        }
        txn.respond(.{ .ErrorCode = .ExploreProgressNoScoreCfg });
        return;
    };

    if (map_comp.info.hasClaimedLevel(country_id, row.ExploreLevel)) {
        txn.respond(.{ .ErrorCode = .ExploreProgressRewardDone });
        return;
    }

    // Claim is only legal once the player's real explore score reaches the
    // threshold; otherwise the client could grant the whole country's rewards
    // from the first request.
    const score = (try buildCountryExploreScoreData(alloc.arena, assets, country_id, map_comp, quest_comp, side_quest_comp, world_comp)).score;
    if (threshold > score) {
        txn.respond(.{ .ErrorCode = .ExploreProgressLackProgress });
        return;
    }

    var stage = try quest_reward.initStaged(alloc.gpa, inventory_comp, basic_comp);
    defer quest_reward.deinitStage(&stage, alloc.gpa);
    if (row.Drop != 0) {
        _ = quest_reward.grantStaged(
            alloc,
            fs,
            assets,
            events,
            role_comp,
            weapon_comp,
            &stage,
            row.Drop,
        ) catch |err| {
            std.log.scoped(.map).err("failed to grant explore reward {d}: {t}", .{ row.Id, err });
            txn.respond(.{ .ErrorCode = .ExploreProgressRewardDone });
            return;
        };
    }

    const old_levels = map_comp.info.claimed_levels;
    const next_levels = try alloc.gpa.alloc(MapInfo.CountryLevel, old_levels.len + 1);
    var levels_committed = false;
    defer if (!levels_committed) alloc.gpa.free(next_levels);
    @memcpy(next_levels[0..old_levels.len], old_levels);
    next_levels[old_levels.len] = .{ .country = country_id, .level = row.ExploreLevel };
    var next_map_info = map_comp.info;
    next_map_info.claimed_levels = next_levels;
    const map_save = try mapInfoSave(map_comp.player_id, next_map_info, alloc.arena);
    quest_reward.commitStage(
        alloc,
        fs,
        assets,
        events,
        inventory_comp,
        basic_comp,
        role_comp,
        weapon_comp,
        &stage,
        &.{map_save},
    ) catch |err| {
        log_capture.err(.map, "failed to commit explore reward {d}: {t}", .{ row.Id, err });
        txn.respond(.{ .ErrorCode = .ExploreProgressRewardDone });
        return;
    };
    if (old_levels.len != 0) alloc.gpa.free(old_levels);
    map_comp.info.claimed_levels = next_levels;
    levels_committed = true;

    quest_reward.pushOutcome(&stage.out, txn.conn, alloc, io, basic_comp) catch |err| {
        std.log.scoped(.map).err("failed to push explore reward {d} notify: {t}", .{ row.Id, err });
    };
    quest_reward.pushNewRoles(
        alloc,
        txn.conn,
        io,
        assets,
        role_comp,
        weapon_comp,
        echo_comp,
        stage.out.new_roles.items,
    );

    txn.respond(.{ .ErrorCode = .Success });
}

pub fn onDarkCoastDeliveryRequest(
    txn: *Transaction(pb.DarkCoastInfoRequest),
    assets: *const Assets,
    alloc: mem.Alloc,
) !void {
    const pool = assets.tables.dragon_pool.getDataById(txn.message.DragonPoolId) orelse {
        txn.respond(.{ .ErrorCode = .ErrDragonPoolConf });
        return;
    };
    var drop_ids: std.ArrayList(i32) = .empty;
    try drop_ids.appendSlice(alloc.arena, pool.DropIds);
    var drop_items: std.ArrayList(pb.ItemDict) = .empty;
    for (pool.DropIds) |drop_id| {
        var dict: pb.ItemDict = .{};
        if (assets.tables.drop_package.getDataById(drop_id)) |package| {
            var iterator = package.DropPreview.map.iterator();
            while (iterator.next()) |entry| {
                if (entry.key_ptr.* == 0 or entry.value_ptr.* <= 0) continue;
                try dict.Items.append(alloc.arena, .{
                    .ItemId = entry.key_ptr.*,
                    .ItemCount = entry.value_ptr.*,
                });
            }
        }
        try drop_items.append(alloc.arena, dict);
    }
    // 4.0 renamed DarkCoastDelivery(.*) to DarkCoastInfo(.*): the response's
    // #2 DefeatedGuard -> GuardIds, #3 LevelGain -> LevelGains, #4
    // DragonPoolDropItems -> DragonPoolConf (identical inner struct), #15
    // ReceivedGuardReward -> TreasureBoxDone. The request's DragonPoolId is
    // unchanged at #13.
    txn.respond(.{
        .ErrorCode = .Success,
        .DragonPoolConf = .{
            .DragonPoolId = pool.Id,
            .DropIds = drop_ids,
            .DropItems = drop_items,
        },
        .GuardIds = .empty,
        .TreasureBoxDone = .empty,
        .LevelGains = 0,
    });
}

/// The client sends InitRangeRequest while entering a scene to learn which
/// entities it may interact with. Leaving it unanswered made the 3.8 client
/// retry ~30 times within seconds and left its movement/range baseline
/// uninitialised, which flips the on-screen direction of WASD input.
pub fn onInitRangeRequest(
    txn: *Transaction(pb.InitRangeRequest),
    alloc: mem.Alloc,
) !void {
    var info: std.ArrayList(pb.EntityAccessInfo) = .empty;
    for (txn.message.EntitiesToRequest.items) |entity_id| {
        try info.append(alloc.arena, .{
            .EntityId = entity_id,
            .RangeType = .RangeInit,
        });
    }

    txn.respond(.{
        .ErrorCode = .Success,
        .EntityId = txn.message.EntityId,
        .Info = info,
        .PlayerAccessRangeResult = pb.EntityAccessInfo{
            .EntityId = txn.message.EntityId,
            .RangeType = .RangeInit,
        },
    });
}

pub fn onSimpleTrackReportAsyncRequest(
    txn: *Transaction(pb.SimpleTrackReportAsyncRequest),
    assets: *const Assets,
    world_comp: *const PlayerWorldComponent,
    scene: *?Scene,
    alloc: mem.Alloc,
) !void {
    var msgs: std.ArrayList(pb.SimpleTrackReportMsg) = .empty;

    if (scene.*) |active_scene| {
        for (assets.tables.level_play_data.items) |row| {
            const instance = row.Data.InstanceId orelse row.Data.LevelId;
            if (instance != active_scene.instance_id) continue;

            const config = row.Data.LevelPlayRewardConfig orelse continue;
            if ((config.RewardEntityId orelse 0) == 0) continue;
            if (!world_comp.levelPlayClaimed(row.LevelPlayId)) continue;

            try msgs.append(alloc.arena, .{
                .InstId = instance,
                .LevelPlayId = row.LevelPlayId,
                .GainTreasureCount = 1,
            });
        }
    }

    txn.respond(.{
        .ErrorCode = .Success,
        .SimpleTrackReportMsgs = msgs,
    });
}

pub fn onLevelPlayVarAsyncRequest(
    txn: *Transaction(pb.LevelPlayVarAsyncRequest),
    assets: *const Assets,
    alloc: mem.Alloc,
) !void {
    var vars: std.ArrayList(pb.MapEntry([]const u8, pb.VarDefinePb)) = .empty;
    for (assets.tables.level_play_mapping.items) |row| {
        if (row.Data.LevelPlayId != txn.message.LevelPlayId) continue;
        for (row.Data.Vars, 0..) |name, i| {
            var define: pb.VarDefinePb = .{};
            if (row.Data.DefaultValues) |defaults| {
                const default_value: i64 = if (i < defaults.len) @intCast(defaults[i]) else 0;
                define.Value = VarValue{ .Int = default_value };
            } else {
                define.Value = VarValue{ .Boolean = false };
            }
            define.VarType = @intFromEnum(std.meta.activeTag(define.Value.?));
            try vars.append(alloc.arena, .{ .key = name, .value = define });
        }
    }
    txn.respond(.{ .ErrorCode = .Success, .Vars = vars });
}

pub fn onPlayPointStateAsyncRequest(
    txn: *Transaction(pb.PlayPointStateAsyncRequest),
    assets: *const Assets,
    alloc: mem.Alloc,
    fs: *FileSystem,
    quest_comp: *PlayerQuestComponent,
    side: *PlayerSideQuestComponent,
    basic_comp: *PlayerBasicComponent,
    world_comp: *PlayerWorldComponent,
    dungeon_comp: *PlayerDungeonComponent,
    inventory_comp: *PlayerInventoryComponent,
    scene: *?Scene,
) !void {
    var active_scene: ?*Scene = null;
    var pos: ?[3]f32 = null;
    if (scene.*) |*s| {
        active_scene = s;
        for (s.instance.players) |player| {
            if (player.id == quest_comp.player_id) {
                pos = player.location;
                break;
            }
        }
    }
    // CheckSystemState{TrackMoonBuilding} needs the building levels, which
    // live on the save (load failure leaves it null so the gate fails closed).
    // Allocated from the arena: a pointer into a function-local optional would
    // dangle as soon as this scope ended.
    const building_slot: ?*BuildingInfo = if (moon_building.readInfo(alloc.arena, fs, quest_comp.player_id)) |info|
        blk: {
            const slot = alloc.arena.create(BuildingInfo) catch break :blk null;
            slot.* = info;
            break :blk slot;
        }
    else
        null;
    const gate: quest_conditions.Ctx = .{
        .assets = assets,
        .qc = quest_comp,
        .sibling = &side.quest,
        .basic_comp = basic_comp,
        .world_comp = world_comp,
        .dungeon_comp = dungeon_comp,
        .inventory_comp = inventory_comp,
        .scene = active_scene,
        .scene_id = if (active_scene) |sc| sc.instance_id else 0,
        .player_pos = pos,
        .building_info = building_slot,
        .fs = fs,
        .alloc_arena = alloc.arena,
    };

    var states: std.ArrayList(pb.MapEntry(i32, pb.LevelPlayStateMsg)) = .empty;
    for (assets.tables.level_play_data.items) |row| {
        const instance_id = row.Data.InstanceId orelse continue;
        if (instance_id != txn.message.InstId) continue;
        if (txn.message.ArenaId != 0 and row.Data.LevelId != txn.message.ArenaId) continue;

        const entity_id = row.Data.LevelPlayEntityId;
        if (entity_id == 0 or containsLevelPlayEntity(states.items, entity_id)) continue;
        const is_unlocked = levelPlayOpenByDefault(row, gate);
        try states.append(alloc.arena, .{
            .key = entity_id,
            .value = .{
                .LevelPlayEntityId = entity_id,
                .ExploratoryType = 0,
                .StateType = 0,
                .CompleteNumber = 0,
                .IsHide = false,
                .IsUnlocked = is_unlocked,
                .LevelPlayMarkUnlock = is_unlocked,
            },
        });
    }

    txn.respond(.{ .ErrorCode = .Success, .LevelPlayStateDict = states });
}

fn levelPlayOpenByDefault(row: anytype, ctx: quest_conditions.Ctx) bool {
    // A play whose authored condition list is empty (or absent) has no gate at
    // all; everything else is judged by the same evaluator LevelPlayOpenRequest
    // uses, so the map panel and the open path agree on what counts as open.
    return quest_conditions.levelPlayGate(ctx, row).satisfied;
}

fn containsLevelPlayEntity(items: []const pb.MapEntry(i32, pb.LevelPlayStateMsg), entity_id: i32) bool {
    for (items) |item| {
        if (item.key == entity_id) return true;
    }
    return false;
}

pub fn onInfrV2InfoRequest(
    txn: *Transaction(pb.InfrV2InfoRequest),
    assets: *const Assets,
    alloc: mem.Alloc,
) !void {
    var tree_list: std.ArrayList(pb.InfrV2OneTree) = .empty;

    for (assets.tables.infr_v2_tree_build.items) |cfg| {
        try tree_list.append(alloc.arena, .{
            .TreeId = cfg.Id,
            .status = .InfrV2StatusComplete,
            .CompleteTime = 0,
        });
    }

    const village_data = pb.InfrV2FirePb{
        .FireExp = 0,
        .FireLevel = 1,
        .FireLevelReachTime = 0,
        .FireStatus = .InfrV2StatusComplete,
    };

    const infr_data = pb.InfrV2Pb{
        .FireInfo = village_data,
        .TreeInfo = .{
            .Trees = tree_list,
            .ManualTraceTree = 0,
        },
    };

    txn.respond(.{
        .ErrorCode = .Success,
        .InfrInfo = infr_data,
    });
}

pub fn onInfrInfoRequest(
    txn: *Transaction(pb.InfrInfoRequest),
    assets: *const Assets,
    alloc: mem.Alloc,
) !void {
    var roads: std.ArrayList(pb.InfrOneRoad) = .empty;
    for (assets.tables.infr_road_build.items) |cfg| {
        if (cfg.DungeonId != lahai_roi_dungeon_id) continue;

        try roads.append(alloc.arena, .{
            .RoadId = cfg.Id,
            .status = .InfrStatusComplete,
            .CompleteTime = 0,
            .TotalGiftCount = 0,
            .LastGiftTime = 0,
        });
    }

    txn.respond(.{
        .ErrorCode = .Success,
        .InfrInfo = .{
            .RoadInfo = .{ .Roads = roads },
        },
    });
}
