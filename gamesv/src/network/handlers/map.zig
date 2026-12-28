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
const PlayerQuestComponent = @import("../../logic/component/player/PlayerQuestComponent.zig");
const PlayerSideQuestComponent = @import("../../logic/component/player/PlayerSideQuestComponent.zig");
const PlayerWorldComponent = @import("../../logic/component/player/PlayerWorldComponent.zig");
const WorldIndex = @import("../../data/WorldIndex.zig");
const Scene = @import("../../logic/Scene.zig");
const EventQueue = @import("../../logic/EventQueue.zig");
const quest_reward = @import("../../logic/helpers/quest_reward.zig");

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

// Pays every claim in pending_stage_grants. A reward is granted and its
// inventory/basic written before the pending id is cleared, so a crash before
// the payout leaves the id in map_info and the next explore request retries.
// Notification failures never abort the payout loop.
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
    io: std.Io,
) !void {
    while (map_comp.info.pending_stage_grants.len != 0) {
        const reward_id = map_comp.info.pending_stage_grants[0];
        const config = assets.tables.explore_progress_reward.getDataById(reward_id) orelse {
            map_comp.info.removePendingStageGrant(alloc.gpa, reward_id);
            map_comp.save(fs, alloc.arena) catch |err| {
                std.log.scoped(.map).err("failed to save dropped pending reward {d}: {t}", .{ reward_id, err });
            };
            continue;
        };

        var out: quest_reward.Outcome = .{};
        _ = quest_reward.grant(
            alloc,
            fs,
            assets,
            events,
            inventory_comp,
            basic_comp,
            role_comp,
            weapon_comp,
            config.DropReward,
            &out,
        ) catch |err| {
            std.log.scoped(.map).err("failed to grant pending explore reward {d}: {t}", .{ reward_id, err });
            return;
        };
        quest_reward.saveInventory(alloc, fs, inventory_comp) catch |err| {
            std.log.scoped(.map).err("failed to save inventory after pending reward {d}: {t}", .{ reward_id, err });
        };
        if (out.basic_mutated) quest_reward.saveBasic(alloc, fs, basic_comp) catch |err| {
            std.log.scoped(.map).err("failed to save basic after pending reward {d}: {t}", .{ reward_id, err });
        };

        map_comp.info.removePendingStageGrant(alloc.gpa, reward_id);
        if (map_comp.info.hasPendingStageGrant(reward_id)) return;
        map_comp.save(fs, alloc.arena) catch |err| {
            std.log.scoped(.map).err("failed to save cleared pending reward {d}: {t}", .{ reward_id, err });
        };
        quest_reward.pushOutcome(&out, txn.conn, alloc, io, basic_comp) catch |err| {
            std.log.scoped(.map).err("failed to push pending reward {d} notify: {t}", .{ reward_id, err });
        };
    }
}

const CountryExploreScoreData = struct {
    score: i32,
    received: std.ArrayList(pb.CountryExploreScoreReceived),
};

fn appendMaxExploreLevelEntries(
    arena: std.mem.Allocator,
    assets: *const Assets,
    country_filter: ?i32,
    player_score: i32,
) !std.ArrayList(pb.CountryExploreLevel) {
    var levels: std.ArrayList(pb.CountryExploreLevel) = .empty;

    for (assets.tables.explore_reward.items) |reward| {
        if (country_filter) |country_id| {
            if (reward.Country != country_id) continue;
        }
        // Report only levels the player's real score already reaches; the
        // client treats these as unlocked nodes and used to show the final
        // table level as reachable from the first minute of play.
        if (reward.NeedScore > player_score) continue;

        for (levels.items) |*entry| {
            if (entry.CountryId == reward.Country) {
                entry.ExploreLevel = @max(entry.ExploreLevel, reward.ExploreLevel);
                break;
            }
        } else {
            try levels.append(arena, .{
                .CountryId = reward.Country,
                .ExploreLevel = reward.ExploreLevel,
            });
        }
    }

    return levels;
}

pub const AreaPercent = struct {
    area_id: i32,
    percent: i32,
};

fn areaPercentOf(percents: []const AreaPercent, area_id: i32) i32 {
    for (percents) |entry| {
        if (entry.area_id == area_id) return entry.percent;
    }
    return 0;
}

fn buildCountryExploreScoreData(
    arena: std.mem.Allocator,
    assets: *const Assets,
    country_id: i32,
    area_percents: []const AreaPercent,
) !CountryExploreScoreData {
    var received: std.ArrayList(pb.CountryExploreScoreReceived) = .empty;
    var total_score: i32 = 0;

    for (assets.tables.explore_score.items) |score_cfg| {
        const area = assets.tables.area.getDataById(score_cfg.Area) orelse continue;
        if (area.CountryId != country_id) continue;

        const actual_percent = areaPercentOf(area_percents, score_cfg.Area);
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

// Country-wide explore score built from the areas the player has progress in.
fn countryExploreScore(
    arena: std.mem.Allocator,
    assets: *const Assets,
    map_comp: *const PlayerMapComponent,
    quest_comp: *const PlayerQuestComponent,
    side_comp: *const PlayerSideQuestComponent,
    world_index: ?*const WorldIndex,
    world_comp: ?*const PlayerWorldComponent,
    area_ids: []const i32,
) i32 {
    var percents: std.ArrayList(AreaPercent) = .empty;
    for (area_ids) |area_id| {
        percents.append(arena, .{
            .area_id = area_id,
            .percent = effectiveAreaPercent(
                assets,
                map_comp,
                quest_comp,
                side_comp,
                world_index,
                world_comp,
                area_id,
            ),
        }) catch return 0;
    }
    var total: i32 = 0;
    for (assets.tables.explore_score.items) |score_cfg| {
        const percent = areaPercentOf(percents.items, score_cfg.Area);
        if (percent == 0) continue;
        var it = score_cfg.Score.map.iterator();
        while (it.next()) |entry| {
            if (entry.key_ptr.* > percent) continue;
            total += entry.value_ptr.*;
        }
    }
    return total;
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

pub fn onRemoveMapMarkRequest(
    txn: *Transaction(pb.RemoveMapMarkRequest),
    map_comp: *PlayerMapComponent,
    fs: *FileSystem,
    alloc: mem.Alloc,
    io: std.Io,
) !void {
    try map_comp.info.deleteCustomMarks(alloc.gpa, txn.message.MarkList.items);
    try map_comp.save(fs, alloc.arena);

    try txn.conn.push(alloc.gpa, io, pb.MapMarkInfoNotify{
        .InfoList = try appendCustomMarks(alloc.arena, map_comp),
    });

    txn.respond(.{
        .ErrorCode = .Success,
        .MarkList = txn.message.MarkList,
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
        io,
    );

    try txn.conn.push(alloc.gpa, io, pb.ExploreLevelNotify{
        .CountryExploreLevel = try appendMaxExploreLevelEntries(
            alloc.arena,
            assets,
            null,
            countryExploreScore(
                alloc.arena,
                assets,
                map_comp,
                quest_comp,
                side_quest_comp,
                &assets.world,
                world_comp,
                txn.message.AreaIds.items,
            ),
        ),
    });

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

pub fn onReceiveAreaStageRewardAsyncRequest(
    txn: *Transaction(pb.ReceiveAreaStageRewardAsyncRequest),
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
    world_comp: *const PlayerWorldComponent,
    io: std.Io,
) !void {
    // Validate every requested stage before touching anything: a mid-list
    // failure after partial grants would leave items paid but unmarked.
    for (txn.message.AreaStageRewardDataList.items) |reward_id| {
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
    for (txn.message.AreaStageRewardDataList.items) |reward_id| {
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
        io,
    );

    txn.respond(.{
        .AreaStageRewardDataList = claimed,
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

    var percents: std.ArrayList(AreaPercent) = .empty;
    for (assets.tables.area.items) |area| {
        if (area.CountryId != country_id) continue;
        try percents.append(alloc.arena, .{
            .area_id = area.AreaId,
            .percent = effectiveAreaPercent(
                assets,
                map_comp,
                quest_comp,
                side_quest_comp,
                &assets.world,
                world_comp,
                area.AreaId,
            ),
        });
    }

    const score_data = try buildCountryExploreScoreData(alloc.arena, assets, country_id, percents.items);
    const levels = try appendMaxExploreLevelEntries(alloc.arena, assets, country_id, score_data.score);

    try txn.conn.push(alloc.gpa, io, pb.ExploreLevelNotify{ .CountryExploreLevel = levels });
    txn.respond(.{
        .ExploreScore = score_data.score,
        .CountryExploreScoreReceived = score_data.received,
    });
}

pub fn onMultiExploreScoreRewardRequest(
    txn: *Transaction(pb.MultiExploreScoreRewardRequest),
    assets: *const Assets,
    map_comp: *PlayerMapComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
    world_comp: *const PlayerWorldComponent,
    inventory_comp: *PlayerInventoryComponent,
    basic_comp: *PlayerBasicComponent,
    role_comp: *PlayerRoleComponent,
    weapon_comp: *PlayerWeaponComponent,
    events: *EventQueue,
    fs: *FileSystem,
    alloc: mem.Alloc,
    io: std.Io,
) !void {
    const entry = txn.message.nBs.items[0];
    // nBs is (country, threshold) pairs requested for claim. Each threshold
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
    var areas: std.ArrayList(i32) = .empty;
    for (assets.tables.area.items) |area| {
        if (area.CountryId != country_id) continue;
        try areas.append(alloc.arena, area.AreaId);
    }
    const score = countryExploreScore(alloc.arena, assets, map_comp, quest_comp, side_quest_comp, &assets.world, world_comp, areas.items);
    if (threshold > score) {
        txn.respond(.{ .ErrorCode = .ExploreProgressLackProgress });
        return;
    }

    if (row.Drop != 0) {
        var out: quest_reward.Outcome = .{};
        _ = quest_reward.grant(
            alloc,
            fs,
            assets,
            events,
            inventory_comp,
            basic_comp,
            role_comp,
            weapon_comp,
            row.Drop,
            &out,
        ) catch |err| {
            std.log.scoped(.map).err("failed to grant explore reward {d}: {t}", .{ row.Id, err });
            txn.respond(.{ .ErrorCode = .ExploreProgressRewardDone });
            return;
        };
        quest_reward.saveInventory(alloc, fs, inventory_comp) catch {};
        if (out.basic_mutated) quest_reward.saveBasic(alloc, fs, basic_comp) catch {};
        quest_reward.pushOutcome(&out, txn.conn, alloc, io, basic_comp) catch {};
    }

    map_comp.info.addClaimedLevel(alloc.gpa, country_id, row.ExploreLevel) catch |err| {
        std.log.scoped(.map).err("failed to record explore reward {d}: {t}", .{ row.Id, err });
        txn.respond(.{ .ErrorCode = .ExploreProgressRewardDone });
        return;
    };
    map_comp.save(fs, alloc.arena) catch |err| {
        std.log.scoped(.map).err("failed to save explore reward state after {d}: {t}", .{ row.Id, err });
    };

    txn.respond(.{ .ErrorCode = .Success });
}

pub fn onDarkCoastDeliveryRequest(txn: *Transaction(pb.DarkCoastDeliveryRequest)) !void {
    const drop_items = pb.DragonPoolDropItems{
        .DragonPoolId = txn.message.DragonPoolId,
        .DropIds = .empty,
        .DropItems = .empty,
    };

    txn.respond(.{
        .ErrorCode = .Success,
        .DragonPoolDropItems = drop_items,
        .DefeatedGuard = .empty,
        .ReceivedGuardReward = .empty,
        .LevelGain = 0,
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

pub fn onPlayerAccessEffectAreaRequest(txn: *Transaction(pb.PlayerAccessEffectAreaRequest)) !void {
    const access_info = pb.EntityAccessInfo{
        .EntityId = txn.message.EntityId,
        .RangeType = txn.message.RangeType,
        .AcessRangeResults = .empty,
    };

    txn.respond(.{
        .ErrorCode = .Success,
        .EntityId = txn.message.EntityId,
        .Info = access_info,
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
) !void {
    var states: std.ArrayList(pb.MapEntry(i32, pb.LevelPlayStateMsg)) = .empty;
    for (assets.tables.level_play_data.items) |row| {
        const instance_id = row.Data.InstanceId orelse continue;
        if (instance_id != txn.message.InstId) continue;
        if (txn.message.ArenaId != 0 and row.Data.LevelId != txn.message.ArenaId) continue;

        const entity_id = row.Data.LevelPlayEntityId;
        if (entity_id == 0 or containsLevelPlayEntity(states.items, entity_id)) continue;
        const is_unlocked = levelPlayOpenByDefault(row);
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

fn levelPlayOpenByDefault(row: anytype) bool {
    const condition = row.Data.LevelPlayOpenCondition orelse return true;
    const conditions = condition.Conditions orelse return true;
    return conditions.len == 0;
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
