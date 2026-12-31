const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const Assets = @import("../../data/Assets.zig");
const mem = @import("../../mem.zig");
const Connection = @import("../../network/Connection.zig");
const comp_util = @import("../component/comp_util.zig");
const file_util = @import("../../fs/file_util.zig");
const PhantomCollectInfo = @import("../../fs/PhantomCollectInfo.zig");
const PlayerEchoComponent = @import("../component/player/PlayerEchoComponent.zig");
const PlayerBasicComponent = @import("../component/player/PlayerBasicComponent.zig");
const PlayerInventoryComponent = @import("../component/player/PlayerInventoryComponent.zig");
const PlayerQuestComponent = @import("../component/player/PlayerQuestComponent.zig");
const PlayerSideQuestComponent = @import("../component/player/PlayerSideQuestComponent.zig");
const reward = @import("reward.zig");

const FileSystem = common.FileSystem;
const log = std.log.scoped(.phantom_collect);

pub const reward_type_phantoms: i32 = 0;
pub const reward_type_data_dock: i32 = 1;
pub const reward_type_side_quest: i32 = 2;

pub const ClaimOutcome = struct {
    code: pb.ErrorCode = .Success,
    reward: ?pb.PhantomCollectReward = null,
    reward_items: std.ArrayList(pb.MapEntry(i32, i32)) = .empty,
};

pub fn loadInfo(gpa: std.mem.Allocator, fs: *FileSystem, player_id: i32) PhantomCollectInfo {
    var scratch_state = std.heap.ArenaAllocator.init(gpa);
    defer scratch_state.deinit();
    const loaded = file_util.loadZon(
        PhantomCollectInfo,
        gpa,
        scratch_state.allocator(),
        fs,
        "player/{d}/{s}",
        .{ player_id, PhantomCollectInfo.data_path },
    ) catch |err| blk: {
        log.err("failed to load phantom collect info for player {d}: {t}", .{ player_id, err });
        break :blk null;
    };
    return loaded orelse .{};
}

pub fn saveInfo(fs: *FileSystem, player_id: i32, info: PhantomCollectInfo, arena: std.mem.Allocator) !void {
    const path = try std.fmt.allocPrint(arena, "player/{d}/{s}", .{ player_id, PhantomCollectInfo.data_path });
    try comp_util.saveStruct(fs, info, path, arena);
}

pub fn rewardIdForType(row: Assets.DataTables.PhantomCollectActivity, reward_type: i32) i32 {
    return switch (reward_type) {
        reward_type_phantoms => row.PhantomReward,
        reward_type_data_dock => row.DataDockReward,
        reward_type_side_quest => row.PhantomSideQuestReward,
        else => 0,
    };
}

pub fn isTypeClaimed(info: PhantomCollectInfo, reward_type: i32) bool {
    return switch (reward_type) {
        reward_type_phantoms => info.phantoms_rewarded,
        reward_type_data_dock => info.data_dock_rewarded,
        reward_type_side_quest => info.side_quest_rewarded,
        else => true,
    };
}

fn markClaimed(info: *PhantomCollectInfo, reward_type: i32) void {
    switch (reward_type) {
        reward_type_phantoms => info.phantoms_rewarded = true,
        reward_type_data_dock => info.data_dock_rewarded = true,
        reward_type_side_quest => info.side_quest_rewarded = true,
        else => {},
    }
}

fn isCollected(
    assets: *const Assets,
    echo_comp: *const PlayerEchoComponent,
    monster_id: i32,
) bool {
    if (monster_id == 0) return false;
    for (echo_comp.calabash_info.develop_unlocks) |entry| {
        if (entry.monster_id == monster_id) return true;
    }
    var iterator = echo_comp.echo_map.iterator();
    while (iterator.next()) |kv| {
        const config = assets.tables.phantom_item.getDataById(kv.value_ptr.id) orelse continue;
        if (config.MonsterId == monster_id) return true;
    }
    return false;
}

fn questFinished(
    quest_comp: *const PlayerQuestComponent,
    side_quest: *const PlayerSideQuestComponent,
    quest_id: i32,
) bool {
    return quest_comp.info.hasFinished(quest_id) or side_quest.quest.info.hasFinished(quest_id);
}

pub fn isTypeSatisfied(
    assets: *const Assets,
    row: Assets.DataTables.PhantomCollectActivity,
    echo_comp: *const PlayerEchoComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest: *const PlayerSideQuestComponent,
    reward_type: i32,
) bool {
    switch (reward_type) {
        reward_type_phantoms => {
            if (row.Phantoms.len == 0) return false;
            for (row.Phantoms) |monster_id| {
                if (!isCollected(assets, echo_comp, monster_id)) return false;
            }
            return true;
        },
        reward_type_data_dock => {
            if (row.DataDockLevel <= 0) return true;
            return echo_comp.calabash_info.level >= row.DataDockLevel;
        },
        reward_type_side_quest => {
            for (row.PhantomSideQuest) |quest_id| {
                if (!questFinished(quest_comp, side_quest, quest_id)) return false;
            }
            return true;
        },
        else => return false,
    }
}

pub fn buildRewardPb(
    alloc: mem.Alloc,
    assets: *const Assets,
    echo_comp: *const PlayerEchoComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest: *const PlayerSideQuestComponent,
    info: PhantomCollectInfo,
    row: Assets.DataTables.PhantomCollectActivity,
    reward_type: i32,
) !pb.PhantomCollectReward {
    const claimed = isTypeClaimed(info, reward_type);
    const satisfied = isTypeSatisfied(assets, row, echo_comp, quest_comp, side_quest, reward_type);
    const state: pb.SignState = if (claimed) .IsReceive else if (satisfied) .Unlock else .Lock;

    var reward_pb: pb.PhantomCollectReward = .{
        .Type = std.enums.fromInt(pb.PhantomCollectRewardType, reward_type),
        .State = state,
    };
    if (reward_type == reward_type_phantoms) {
        var phantoms: std.ArrayList(i32) = .empty;
        for (row.Phantoms) |monster_id| {
            if (isCollected(assets, echo_comp, monster_id)) {
                try phantoms.append(alloc.arena, monster_id);
            }
        }
        reward_pb.Data = .{ .Progress = .{ .Phantoms = phantoms } };
    }
    return reward_pb;
}

pub fn buildActivityData(
    alloc: mem.Alloc,
    assets: *const Assets,
    echo_comp: *const PlayerEchoComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest: *const PlayerSideQuestComponent,
    info: PhantomCollectInfo,
    activity_id: i32,
) !?pb.PhantomCollectActivity {
    const row = assets.tables.phantom_collect_activity.getDataById(activity_id) orelse return null;
    var rewards: std.ArrayList(pb.PhantomCollectReward) = .empty;
    try rewards.append(
        alloc.arena,
        try buildRewardPb(alloc, assets, echo_comp, quest_comp, side_quest, info, row, reward_type_phantoms),
    );
    try rewards.append(
        alloc.arena,
        try buildRewardPb(alloc, assets, echo_comp, quest_comp, side_quest, info, row, reward_type_data_dock),
    );
    try rewards.append(
        alloc.arena,
        try buildRewardPb(alloc, assets, echo_comp, quest_comp, side_quest, info, row, reward_type_side_quest),
    );
    return .{ .PhantomCollectRewards = rewards };
}

pub fn claimReward(
    alloc: mem.Alloc,
    fs: *FileSystem,
    conn: *Connection,
    io: std.Io,
    assets: *const Assets,
    echo_comp: *const PlayerEchoComponent,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest: *const PlayerSideQuestComponent,
    player_id: i32,
    activity_id: i32,
    reward_type: i32,
) !ClaimOutcome {
    const row = assets.tables.phantom_collect_activity.getDataById(activity_id) orelse {
        return .{ .code = .PhantomCollectActivitynNotConfig };
    };
    if (reward_type < reward_type_phantoms or reward_type > reward_type_side_quest) {
        return .{ .code = .PhantomCollectActivitynNotConfig };
    }
    const reward_id = rewardIdForType(row, reward_type);
    if (reward_id == 0) return .{ .code = .PhantomCollectActivitynNotConfig };

    const info = loadInfo(alloc.gpa, fs, player_id);
    if (isTypeClaimed(info, reward_type)) return .{ .code = .PhantomCollectActivityReceived };
    if (!isTypeSatisfied(assets, row, echo_comp, quest_comp, side_quest, reward_type)) {
        return .{ .code = .PhantomCollectActivitynNoData };
    }

    var next = info;
    markClaimed(&next, reward_type);

    var resolved: std.ArrayList(reward.Item) = .empty;
    try reward.resolveReward(assets, reward_id, &resolved, alloc.arena);
    var valid_items: std.ArrayList(reward.Item) = .empty;
    var reward_items: std.ArrayList(pb.MapEntry(i32, i32)) = .empty;
    for (resolved.items) |item| {
        if (item.id <= 0 or item.count <= 0) continue;
        try valid_items.append(alloc.arena, item);
        try reward_items.append(alloc.arena, .{ .key = item.id, .value = item.count });
    }

    if (valid_items.items.len == 0) {
        try saveInfo(fs, player_id, next, alloc.arena);
    } else {
        const save: FileSystem.Save = .{
            .path = try std.fmt.allocPrint(alloc.arena, "player/{d}/{s}", .{ player_id, PhantomCollectInfo.data_path }),
            .content = try file_util.serializeZon(alloc.arena, next),
        };
        reward.grantItems(fs, conn, io, alloc, assets, inventory_comp, basic_comp, reward_id, valid_items.items, save) catch |err| {
            log.err("failed to commit phantom collect reward {d} for player {d}: {t}", .{
                reward_id,
                player_id,
                err,
            });
            return err;
        };
    }

    return .{
        .code = .Success,
        .reward = try buildRewardPb(alloc, assets, echo_comp, quest_comp, side_quest, next, row, reward_type),
        .reward_items = reward_items,
    };
}
