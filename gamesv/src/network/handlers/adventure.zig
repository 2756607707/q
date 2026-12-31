const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const mem = @import("../../mem.zig");
const Assets = @import("../../data/Assets.zig");
const Transaction = @import("../handlers.zig").Transaction;
const PlayerBasicComponent = @import("../../logic/component/player/PlayerBasicComponent.zig");
const PlayerInventoryComponent = @import("../../logic/component/player/PlayerInventoryComponent.zig");
const PlayerQuestComponent = @import("../../logic/component/player/PlayerQuestComponent.zig");
const PlayerSideQuestComponent = @import("../../logic/component/player/PlayerSideQuestComponent.zig");
const PlayerEchoComponent = @import("../../logic/component/player/PlayerEchoComponent.zig");
const PlayerRoleComponent = @import("../../logic/component/player/PlayerRoleComponent.zig");
const PlayerWeaponComponent = @import("../../logic/component/player/PlayerWeaponComponent.zig");
const PlayerMapComponent = @import("../../logic/component/player/PlayerMapComponent.zig");
const PlayerShopComponent = @import("../../logic/component/player/PlayerShopComponent.zig");
const PlayerDungeonComponent = @import("../../logic/component/player/PlayerDungeonComponent.zig");
const PlayerWorldComponent = @import("../../logic/component/player/PlayerWorldComponent.zig");
const PlayerGuideComponent = @import("../../logic/component/player/PlayerGuideComponent.zig");
const EventQueue = @import("../../logic/EventQueue.zig");
const condition_eval = @import("../../logic/helpers/condition_eval.zig");
const reward_mod = @import("../../logic/helpers/reward.zig");
const comp_util = @import("../../logic/component/comp_util.zig");
const DungeonInfo = @import("../../fs/DungeonInfo.zig");
const AdventureInfo = @import("../../fs/AdventureInfo.zig");
const TowerState = @import("../../fs/TowerState.zig");
const TeleportState = @import("../../fs/TeleportState.zig");
const ActivityProgressInfo = @import("../../fs/ActivityProgressInfo.zig");
const file_util = @import("../../fs/file_util.zig");
const WeeklyFrameworkState = @import("../../fs/WeeklyFrameworkState.zig");
const weekly_framework = @import("../../logic/helpers/weekly_framework.zig");
const activity_progress = @import("../../logic/helpers/activity_progress.zig");
const tower_slash_progress = @import("../../logic/helpers/tower_slash_progress.zig");
const teleport_unlock = @import("../../logic/helpers/teleport_unlock.zig");
const adventure_task_eval = @import("../../logic/helpers/adventure_task_eval.zig");
const quest_reward = @import("../../logic/helpers/quest_reward.zig");

const FileSystem = common.FileSystem;
const Connection = @import("../Connection.zig");
const log = std.log.scoped(.adventure);

fn pushAdventureUpdate(txn_conn: *Connection, alloc: mem.Alloc, io: std.Io, data: pb.AdventureManualData) void {
    var list: std.ArrayList(pb.AdventureManualData) = .empty;
    list.append(alloc.arena, data) catch return;
    const notify: pb.AdventureUpdateNotify = .{ .AdventureManualData = list };
    txn_conn.push(alloc.gpa, io, notify) catch |err| {
        log.warn("failed to push adventure update notify: {t}", .{err});
    };
}

const GrantCall = struct {
    conn: *Connection,
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    events: *EventQueue,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    role_comp: *PlayerRoleComponent,
    weapon_comp: *PlayerWeaponComponent,
    echo_comp: *PlayerEchoComponent,

    fn commit(self: *const GrantCall, drops: []const i32, next_info: AdventureInfo) !void {
        var stage = try quest_reward.initStaged(self.alloc.gpa, self.inventory_comp, self.basic_comp);
        defer quest_reward.deinitStage(&stage, self.alloc.gpa);
        for (drops) |drop_id| {
            if (drop_id <= 0) continue;
            _ = try quest_reward.grantStaged(
                self.alloc,
                self.fs,
                self.assets,
                self.events,
                self.role_comp,
                self.weapon_comp,
                &stage,
                drop_id,
            );
        }
        const save: FileSystem.Save = .{
            .path = try std.fmt.allocPrint(self.alloc.arena, "player/{d}/{s}", .{ self.basic_comp.player_id, AdventureInfo.data_path }),
            .content = try file_util.serializeZon(self.alloc.arena, next_info),
        };
        try quest_reward.commitStage(
            self.alloc,
            self.fs,
            self.assets,
            self.events,
            self.inventory_comp,
            self.basic_comp,
            self.role_comp,
            self.weapon_comp,
            &stage,
            &.{save},
        );
        quest_reward.pushOutcome(&stage.out, self.conn, self.alloc, self.io, self.basic_comp) catch |err| {
            log.warn("failed to push reward outcome: {t}", .{err});
        };
        quest_reward.pushNewRoles(
            self.alloc,
            self.conn,
            self.io,
            self.assets,
            self.role_comp,
            self.weapon_comp,
            self.echo_comp,
            stage.out.new_roles.items,
        );
    }
};

const ManualEnv = struct {
    alloc: mem.Alloc,
    assets: *const Assets,
    cond: condition_eval.Ctx,
    eval: adventure_task_eval.Env,
    info: *AdventureInfo,
    dirty: bool = false,
};

const ManualPayload = struct {
    data: pb.AdventureManualData,
    targets: std.ArrayList(pb.DetectionTarget),
    rewards: std.ArrayList(pb.AdventureRewardData),
    unlocks: pb.DetectionUnlock,
    silent_map: std.ArrayList(pb.MapEntry(i32, pb.SlientFirstAwardState)),
    silence_cfg: std.ArrayList(pb.AdventureDetectionConfig),
    dungeon_cfg: std.ArrayList(pb.AdventureDetectionConfig),
};

fn paramInt(params: std.json.Value, key: []const u8) ?i32 {
    if (params != .object) return null;
    const value = params.object.get(key) orelse return null;
    return switch (value) {
        .string => |text| std.fmt.parseInt(i32, text, 10) catch null,
        .integer => |number| std.math.cast(i32, number),
        .float => |number| blk: {
            if (!std.math.isFinite(number)) break :blk null;
            if (number < @as(f64, @floatFromInt(std.math.minInt(i32))) or number > @as(f64, @floatFromInt(std.math.maxInt(i32)))) break :blk null;
            break :blk @as(i32, @intFromFloat(number));
        },
        .number_string => |text| std.fmt.parseInt(i32, text, 10) catch null,
        else => null,
    };
}

fn conditionRowSatisfied(env: *ManualEnv, condition_id: i32) bool {
    const condition = env.assets.tables.condition.getDataById(condition_id) orelse return false;
    if (std.mem.eql(u8, condition.Type, "AdventureTaskFinishCheck")) {
        const chapter_id = paramInt(condition.LimitParams, "ChapterId") orelse return false;
        var finished: i32 = 0;
        for (env.assets.tables.adventure_task.items) |task| {
            if (task.ChapterId != chapter_id) continue;
            if (adventureTaskState(env, task) != .UnFinish) finished += 1;
        }
        return finished >= @max(condition.NeedNum, 1);
    }
    return condition_eval.evaluateCondition(env.cond, condition_id, 0);
}

fn conditionSatisfied(env: *ManualEnv, condition_id: i32) bool {
    if (condition_id == 0) return true;
    if (!condition_eval.hasConditionTables(env.cond)) return true;

    if (env.assets.tables.condition_group.getDataById(condition_id)) |group| {
        if (group.GroupId.len == 0) return true;
        var satisfied: usize = 0;
        for (group.GroupId) |child_id| {
            if (conditionRowSatisfied(env, child_id)) satisfied += 1;
        }
        return switch (group.Relation) {
            0 => satisfied == group.GroupId.len,
            1 => satisfied > 0,
            else => false,
        };
    }
    return conditionRowSatisfied(env, condition_id);
}

const TaskEval = struct {
    progress: i32,
    state: pb.AdventreTaskState,
};

// Confirmed 4.0 RecordId shapes come from persistent player state; unresolved
// shapes report 0. Progress is high-water-marked because every RecordConfig
// used by AdventureTask has SaveRecord=true.
fn evaluatedTask(env: *ManualEnv, task: Assets.DataTables.AdventureTask) TaskEval {
    const current = adventure_task_eval.taskProgress(&env.eval, task);
    const stored = env.info.taskHighwater(task.Id);
    const best = @max(stored, current);
    if (best > stored) {
        if (env.info.raiseTaskHighwater(env.alloc.arena, task.Id, best) catch false) env.dirty = true;
    }
    const need = @max(task.NeedProgress, 1);
    if (env.info.hasReceivedTask(task.Id)) {
        return .{ .progress = @max(best, need), .state = .Received };
    }
    if (best >= need) return .{ .progress = best, .state = .Finish };
    return .{ .progress = best, .state = .UnFinish };
}

fn adventureTaskState(env: *ManualEnv, task: Assets.DataTables.AdventureTask) pb.AdventreTaskState {
    return evaluatedTask(env, task).state;
}

fn lessRewardItem(_: void, a: reward_mod.Item, b: reward_mod.Item) bool {
    return a.id < b.id;
}

fn silentDungeonFinished(env: *const ManualEnv, dungeon_id: i32) bool {
    if (dungeon_id == 0) return false;
    const dungeon_comp = env.cond.dungeon_comp orelse return false;
    return DungeonInfo.getCount(dungeon_comp.info.finish_counts, dungeon_id) > 0;
}

fn silentPbState(state: AdventureInfo.SilentState) pb.SlientFirstAwardState {
    return switch (state) {
        .NotUnlock => .NotUnlock,
        .NotFinish => .NotFinish,
        .IsFinish => .IsFinish,
        .IsReceive => .IsReceive,
    };
}

fn persistAdventureDerived(
    scratch: std.mem.Allocator,
    fs: *FileSystem,
    player_id: i32,
    info: *AdventureInfo,
    payload: *const ManualPayload,
    force: bool,
) !void {
    var changed = force;
    for (payload.silent_map.items) |entry| {
        if (entry.value != .IsFinish) continue;
        if (@intFromEnum(info.silentState(entry.key)) >= @intFromEnum(AdventureInfo.SilentState.IsFinish)) continue;
        try info.setSilentState(scratch, entry.key, .IsFinish);
        changed = true;
    }
    if (!changed) return;
    const path = try std.fmt.allocPrint(scratch, "player/{d}/{s}", .{ player_id, AdventureInfo.data_path });
    try comp_util.saveStruct(fs, info.*, path, scratch);
}

fn buildRewardItems(env: *const ManualEnv, drop_id: i32) !std.ArrayList(pb.AdventureItemData) {
    var resolved: std.ArrayList(reward_mod.Item) = .empty;
    try reward_mod.resolveReward(env.assets, drop_id, &resolved, env.alloc.arena);
    std.mem.sort(reward_mod.Item, resolved.items, {}, lessRewardItem);

    var items: std.ArrayList(pb.AdventureItemData) = .empty;
    for (resolved.items) |item| {
        try items.append(env.alloc.arena, .{
            .ItemId = item.id,
            .ItemNum = item.count,
        });
    }
    return items;
}

fn buildManualPayload(env: *ManualEnv) !ManualPayload {
    var tasks: std.ArrayList(pb.AdventreTask) = .empty;
    for (env.assets.tables.adventure_task.items) |task| {
        const evaluated = evaluatedTask(env, task);
        const need = @max(task.NeedProgress, 1);
        try tasks.append(env.alloc.arena, .{
            .Id = task.Id,
            .State = evaluated.state,
            .AdventreProgress = @min(evaluated.progress, need),
        });
    }

    var chapters: std.ArrayList(i32) = .empty;
    var received_chapters: std.ArrayList(i32) = .empty;
    for (env.info.chapters_received) |chapter_id| {
        try received_chapters.append(env.alloc.arena, chapter_id);
    }
    var rewards: std.ArrayList(pb.AdventureRewardData) = .empty;
    var now_chapter: i32 = 1;
    for (env.assets.tables.adventure_task_chapter.items) |chapter| {
        if (conditionSatisfied(env, chapter.UnLockCondition)) {
            try chapters.append(env.alloc.arena, chapter.Id);
            if (chapter.Id > now_chapter) now_chapter = chapter.Id;
        }
        try rewards.append(env.alloc.arena, .{
            .DropId = chapter.DropIds,
            .Items = try buildRewardItems(env, chapter.DropIds),
        });
    }

    var monster_ids: std.ArrayList(i32) = .empty;
    var dungeon_ids: std.ArrayList(i32) = .empty;
    var silent_ids: std.ArrayList(i32) = .empty;
    var targets: std.ArrayList(pb.DetectionTarget) = .empty;
    var silent_map: std.ArrayList(pb.MapEntry(i32, pb.SlientFirstAwardState)) = .empty;
    var silence_cfg: std.ArrayList(pb.AdventureDetectionConfig) = .empty;
    var dungeon_cfg: std.ArrayList(pb.AdventureDetectionConfig) = .empty;

    for (env.assets.tables.monster_detection.items) |monster| {
        const unlocked = conditionSatisfied(env, monster.LockCon);
        if (unlocked) try monster_ids.append(env.alloc.arena, monster.Id);
        try targets.append(env.alloc.arena, .{
            .Id = monster.Id,
            .Type = .NormalMonster,
            .UnlockState = unlocked,
            .RefresherTime = 0,
            .DetectionId = if (monster.MonsterInfoId != 0) monster.MonsterInfoId else monster.Id,
            .IsTrace = 0,
        });
    }
    for (env.assets.tables.dungeon_detection.items) |dungeon| {
        const unlocked = conditionSatisfied(env, dungeon.LockCon);
        if (unlocked) try dungeon_ids.append(env.alloc.arena, dungeon.Id);
        try targets.append(env.alloc.arena, .{
            .Id = dungeon.Id,
            .Type = .Dungeon,
            .UnlockState = unlocked,
            .RefresherTime = 0,
            .DetectionId = dungeon.DungeonId,
            .IsTrace = 0,
        });
        try dungeon_cfg.append(env.alloc.arena, .{
            .Id = dungeon.Id,
            .EffectBeginTime = 0,
            .EffectEndTime = 0,
        });
    }
    for (env.assets.tables.silent_area_detection.items) |area| {
        const unlocked = conditionSatisfied(env, area.LockCon);
        if (unlocked) try silent_ids.append(env.alloc.arena, area.Id);
        try targets.append(env.alloc.arena, .{
            .Id = area.Id,
            .Type = .SilentArea,
            .UnlockState = unlocked,
            .RefresherTime = 0,
            .DetectionId = if (area.DungeonId != 0) area.DungeonId else area.MapId,
            .IsTrace = 0,
        });
        const saved: i32 = if (env.cond.adventure_info) |info| @intFromEnum(info.silentState(area.Id)) else 0;
        const state = AdventureInfo.resolveSilentState(unlocked, saved, silentDungeonFinished(env, area.DungeonId));
        try silent_map.append(env.alloc.arena, .{ .key = area.Id, .value = silentPbState(state) });
        try silence_cfg.append(env.alloc.arena, .{
            .Id = area.Id,
            .EffectBeginTime = 0,
            .EffectEndTime = 0,
        });
    }

    return .{
        .data = .{
            .AdventreTask = tasks,
            .NowChapter = now_chapter,
            .ReceivedChapter = 0,
            .UnLockChapters = chapters,
            .RewardChapters = received_chapters,
        },
        .targets = targets,
        .rewards = rewards,
        .unlocks = .{
            .MonsterDetectionIds = monster_ids,
            .DungeonDetectionIds = dungeon_ids,
            .SilentAreaDetectionIds = silent_ids,
        },
        .silent_map = silent_map,
        .silence_cfg = silence_cfg,
        .dungeon_cfg = dungeon_cfg,
    };
}

fn loadAdventureInfo(
    arena: std.mem.Allocator,
    fs: *FileSystem,
    player_id: i32,
) AdventureInfo {
    return file_util.loadZon(
        AdventureInfo,
        arena,
        arena,
        fs,
        "player/{}/{s}",
        .{ player_id, AdventureInfo.data_path },
    ) catch |err| blk: {
        log.warn("failed to load adventure info for player {d}: {t}", .{ player_id, err });
        break :blk @as(?AdventureInfo, null);
    } orelse AdventureInfo{};
}

fn buildEnv(
    alloc: mem.Alloc,
    assets: *const Assets,
    basic_comp: *const PlayerBasicComponent,
    inventory_comp: *const PlayerInventoryComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
    echo_comp: *const PlayerEchoComponent,
    role_comp: *const PlayerRoleComponent,
    weapon_comp: *const PlayerWeaponComponent,
    shop_comp: *const PlayerShopComponent,
    dungeon_comp: *const PlayerDungeonComponent,
    world_comp: *const PlayerWorldComponent,
    map_comp: *const PlayerMapComponent,
    guide_comp: *const PlayerGuideComponent,
    adventure_info: *AdventureInfo,
    tower_state: ?*const TowerState,
    teleport_state: ?*const TeleportState,
    activity_info: ?ActivityProgressInfo,
    now_ms: i64,
) ManualEnv {
    return .{
        .alloc = alloc,
        .assets = assets,
        .cond = .{
            .assets = assets,
            .basic_comp = basic_comp,
            .inventory_comp = inventory_comp,
            .quest_comp = quest_comp,
            .side_quest_comp = side_quest_comp,
            .echo_comp = echo_comp,
            .shop_comp = shop_comp,
            .dungeon_comp = dungeon_comp,
            .world_comp = world_comp,
            .guide_comp = guide_comp,
            .adventure_info = adventure_info,
            .now_ms = now_ms,
        },
        .eval = .{
            .assets = assets,
            .alloc = alloc.arena,
            .basic_comp = basic_comp,
            .inventory_comp = inventory_comp,
            .role_comp = role_comp,
            .weapon_comp = weapon_comp,
            .echo_comp = echo_comp,
            .quest_comp = quest_comp,
            .side_quest_comp = side_quest_comp,
            .dungeon_comp = dungeon_comp,
            .map_comp = map_comp,
            .world_comp = world_comp,
            .tower_state = tower_state,
            .teleport_state = teleport_state,
            .activity_info = activity_info,
        },
        .info = adventure_info,
    };
}

const LoadedEvalState = struct {
    tower_state: ?TowerState = null,
    teleport_state: TeleportState = .{},
    activity_info: ActivityProgressInfo = .{},

    fn load(self: *LoadedEvalState, alloc: mem.Alloc, fs: *FileSystem, player_id: i32) void {
        self.tower_state = tower_slash_progress.loadTowerState(alloc.gpa, fs, player_id);
        self.teleport_state = teleport_unlock.loadState(alloc.gpa, alloc.arena, fs, player_id) catch TeleportState{};
        self.activity_info = activity_progress.load(fs, alloc.arena, player_id) catch ActivityProgressInfo{};
    }

    fn deinit(self: *LoadedEvalState, gpa: std.mem.Allocator) void {
        if (self.tower_state) |state| state.deinit(gpa);
        self.teleport_state.deinit(gpa);
        self.tower_state = null;
    }
};

fn buildClaimEnv(
    alloc: mem.Alloc,
    assets: *const Assets,
    basic_comp: *const PlayerBasicComponent,
    inventory_comp: *const PlayerInventoryComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
    echo_comp: *const PlayerEchoComponent,
    role_comp: *const PlayerRoleComponent,
    weapon_comp: *const PlayerWeaponComponent,
    shop_comp: *const PlayerShopComponent,
    dungeon_comp: *const PlayerDungeonComponent,
    world_comp: *const PlayerWorldComponent,
    map_comp: *const PlayerMapComponent,
    guide_comp: *const PlayerGuideComponent,
    info: *AdventureInfo,
    loaded: *LoadedEvalState,
    now_ms: i64,
) ManualEnv {
    const tower_ptr: ?*const TowerState = if (loaded.tower_state != null) &loaded.tower_state.? else null;
    return buildEnv(
        alloc,
        assets,
        basic_comp,
        inventory_comp,
        quest_comp,
        side_quest_comp,
        echo_comp,
        role_comp,
        weapon_comp,
        shop_comp,
        dungeon_comp,
        world_comp,
        map_comp,
        guide_comp,
        info,
        tower_ptr,
        &loaded.teleport_state,
        loaded.activity_info,
        now_ms,
    );
}

pub fn onAdventureManualRequest(
    txn: *Transaction(pb.AdventureManualRequest),
    io: std.Io,
    alloc: mem.Alloc,
    fs: *FileSystem,
    assets: *const Assets,
    basic_comp: *const PlayerBasicComponent,
    inventory_comp: *const PlayerInventoryComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
    echo_comp: *const PlayerEchoComponent,
    role_comp: *const PlayerRoleComponent,
    weapon_comp: *const PlayerWeaponComponent,
    shop_comp: *const PlayerShopComponent,
    dungeon_comp: *const PlayerDungeonComponent,
    world_comp: *const PlayerWorldComponent,
    map_comp: *const PlayerMapComponent,
    guide_comp: *const PlayerGuideComponent,
) !void {
    var arena_state = std.heap.ArenaAllocator.init(alloc.gpa);
    defer arena_state.deinit();
    const scratch = arena_state.allocator();
    var adventure_info = loadAdventureInfo(scratch, fs, basic_comp.player_id);
    var loaded: LoadedEvalState = .{};
    loaded.load(alloc, fs, basic_comp.player_id);
    defer loaded.deinit(alloc.gpa);
    const activity_info = activity_progress.load(fs, scratch, basic_comp.player_id) catch ActivityProgressInfo{};
    const tower_ptr: ?*const TowerState = if (loaded.tower_state != null) &loaded.tower_state.? else null;
    const now_ms = (std.Io.Clock.awake).now(io).toMilliseconds();
    var env = buildEnv(
        alloc,
        assets,
        basic_comp,
        inventory_comp,
        quest_comp,
        side_quest_comp,
        echo_comp,
        role_comp,
        weapon_comp,
        shop_comp,
        dungeon_comp,
        world_comp,
        map_comp,
        guide_comp,
        &adventure_info,
        tower_ptr,
        &loaded.teleport_state,
        activity_info,
        now_ms,
    );
    const payload = try buildManualPayload(&env);
    persistAdventureDerived(scratch, fs, basic_comp.player_id, &adventure_info, &payload, env.dirty) catch |err| {
        log.warn("failed to persist adventure state for player {d}: {t}", .{ basic_comp.player_id, err });
    };
    txn.respond(.{
        .Code = .Success,
        .AdventureManualData = payload.data,
        .DetectionTarget = payload.targets,
        .AdventureRewardData = payload.rewards,
        .DetectionUnlocks = payload.unlocks,
        .SlientFirstAwardMap = payload.silent_map,
        .SilenceAreaConfigs = payload.silence_cfg,
        .DungeonDetectionConfigs = payload.dungeon_cfg,
    });
}

pub fn onAdventureManualDataRequest(
    txn: *Transaction(pb.AdventureManualDataRequest),
    io: std.Io,
    alloc: mem.Alloc,
    fs: *FileSystem,
    assets: *const Assets,
    basic_comp: *const PlayerBasicComponent,
    inventory_comp: *const PlayerInventoryComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
    echo_comp: *const PlayerEchoComponent,
    role_comp: *const PlayerRoleComponent,
    weapon_comp: *const PlayerWeaponComponent,
    shop_comp: *const PlayerShopComponent,
    dungeon_comp: *const PlayerDungeonComponent,
    world_comp: *const PlayerWorldComponent,
    map_comp: *const PlayerMapComponent,
    guide_comp: *const PlayerGuideComponent,
) !void {
    var arena_state = std.heap.ArenaAllocator.init(alloc.gpa);
    defer arena_state.deinit();
    const scratch = arena_state.allocator();
    var adventure_info = loadAdventureInfo(scratch, fs, basic_comp.player_id);
    var loaded: LoadedEvalState = .{};
    loaded.load(alloc, fs, basic_comp.player_id);
    defer loaded.deinit(alloc.gpa);
    const activity_info = activity_progress.load(fs, scratch, basic_comp.player_id) catch ActivityProgressInfo{};
    const tower_ptr: ?*const TowerState = if (loaded.tower_state != null) &loaded.tower_state.? else null;
    const now_ms = (std.Io.Clock.awake).now(io).toMilliseconds();
    var env = buildEnv(
        alloc,
        assets,
        basic_comp,
        inventory_comp,
        quest_comp,
        side_quest_comp,
        echo_comp,
        role_comp,
        weapon_comp,
        shop_comp,
        dungeon_comp,
        world_comp,
        map_comp,
        guide_comp,
        &adventure_info,
        tower_ptr,
        &loaded.teleport_state,
        activity_info,
        now_ms,
    );
    const payload = try buildManualPayload(&env);
    persistAdventureDerived(scratch, fs, basic_comp.player_id, &adventure_info, &payload, env.dirty) catch |err| {
        log.warn("failed to persist adventure state for player {d}: {t}", .{ basic_comp.player_id, err });
    };
    txn.respond(.{
        .Code = .Success,
        .AdventureManualData = payload.data,
    });
}

pub fn onGetDetectionLabelInfoRequest(
    txn: *Transaction(pb.GetDetectionLabelInfoRequest),
    io: std.Io,
    alloc: mem.Alloc,
    fs: *FileSystem,
    assets: *const Assets,
    basic_comp: *const PlayerBasicComponent,
    inventory_comp: *const PlayerInventoryComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
    echo_comp: *const PlayerEchoComponent,
    role_comp: *const PlayerRoleComponent,
    weapon_comp: *const PlayerWeaponComponent,
    shop_comp: *const PlayerShopComponent,
    dungeon_comp: *const PlayerDungeonComponent,
    world_comp: *const PlayerWorldComponent,
    map_comp: *const PlayerMapComponent,
    guide_comp: *const PlayerGuideComponent,
) !void {
    var arena_state = std.heap.ArenaAllocator.init(alloc.gpa);
    defer arena_state.deinit();
    const scratch = arena_state.allocator();
    var adventure_info = loadAdventureInfo(scratch, fs, basic_comp.player_id);
    var loaded: LoadedEvalState = .{};
    loaded.load(alloc, fs, basic_comp.player_id);
    defer loaded.deinit(alloc.gpa);
    const activity_info = activity_progress.load(fs, scratch, basic_comp.player_id) catch ActivityProgressInfo{};
    const tower_ptr: ?*const TowerState = if (loaded.tower_state != null) &loaded.tower_state.? else null;
    const now_ms = (std.Io.Clock.awake).now(io).toMilliseconds();
    var env = buildEnv(
        alloc,
        assets,
        basic_comp,
        inventory_comp,
        quest_comp,
        side_quest_comp,
        echo_comp,
        role_comp,
        weapon_comp,
        shop_comp,
        dungeon_comp,
        world_comp,
        map_comp,
        guide_comp,
        &adventure_info,
        tower_ptr,
        &loaded.teleport_state,
        activity_info,
        now_ms,
    );

    var guide_ids: std.ArrayList(i32) = .empty;
    var text_ids: std.ArrayList(i32) = .empty;
    for (assets.tables.guide_group.items) |group| {
        if (conditionSatisfied(&env, group.OpenLimitCondition)) {
            try guide_ids.append(alloc.arena, group.Id);
        }
    }
    for (assets.tables.detection_text.items) |text| {
        if (conditionSatisfied(&env, text.ConditionGroupId)) {
            try text_ids.append(alloc.arena, text.Id);
        }
    }
    txn.respond(.{
        .UnlockLabelInfo = .{
            .UnlockedGuideIds = guide_ids,
            .UnlockedDetectionTextIds = text_ids,
        },
    });
}

pub fn onWeeklyFrameworkInfoRequest(
    txn: *Transaction(pb.WeeklyFrameworkInfoRequest),
    io: std.Io,
    alloc: mem.Alloc,
    fs: *FileSystem,
    assets: *const Assets,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
) !void {
    const now = std.Io.Clock.real.now(io).toSeconds();
    var scratch_state = std.heap.ArenaAllocator.init(alloc.gpa);
    defer scratch_state.deinit();
    const scratch = scratch_state.allocator();
    var state = weekly_framework.loadState(scratch, fs, basic_comp.player_id) catch WeeklyFrameworkState{};
    const ctx: weekly_framework.Context = .{
        .alloc = alloc,
        .fs = fs,
        .assets = assets,
        .conn = txn.conn,
        .io = io,
        .basic_comp = basic_comp,
        .inventory_comp = inventory_comp,
        .player_id = basic_comp.player_id,
        .scratch = scratch,
    };
    _ = try weekly_framework.rolloverIfNeeded(&ctx, &state, now);
    const info = try weekly_framework.buildInfoPb(&ctx, state, now);
    txn.respond(.{
        .ErrorCode = .Success,
        .FrameworkInfo = info,
    });
}

pub fn onWeeklyFrameworkScoreRewardRequest(
    txn: *Transaction(pb.WeeklyFrameworkScoreRewardRequest),
    io: std.Io,
    alloc: mem.Alloc,
    fs: *FileSystem,
    assets: *const Assets,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
) !void {
    const now = std.Io.Clock.real.now(io).toSeconds();
    var scratch_state = std.heap.ArenaAllocator.init(alloc.gpa);
    defer scratch_state.deinit();
    const scratch = scratch_state.allocator();
    var state = weekly_framework.loadState(scratch, fs, basic_comp.player_id) catch |err| {
        @import("../../log_capture.zig").err(.adventure, "failed to load weekly framework state for player {d}: {t}", .{ basic_comp.player_id, err });
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };
    const ctx: weekly_framework.Context = .{
        .alloc = alloc,
        .fs = fs,
        .assets = assets,
        .conn = txn.conn,
        .io = io,
        .basic_comp = basic_comp,
        .inventory_comp = inventory_comp,
        .player_id = basic_comp.player_id,
        .scratch = scratch,
    };
    _ = weekly_framework.rolloverIfNeeded(&ctx, &state, now) catch |err| {
        @import("../../log_capture.zig").err(.adventure, "failed to roll over weekly framework state for player {d}: {t}", .{ basic_comp.player_id, err });
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };
    const result = weekly_framework.claimScoreRewards(&ctx, &state, txn.message.TaskIds.items, now) catch |err| {
        @import("../../log_capture.zig").err(.adventure, "failed to commit weekly framework reward claim for player {d}: {t}", .{ basic_comp.player_id, err });
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };
    if (result != .Success) {
        txn.respond(.{ .ErrorCode = result });
        return;
    }
    weekly_framework.pushInfoNotify(&ctx, state, now);
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn onGetAdventureRewardRequest(
    txn: *Transaction(pb.GetAdventureRewardRequest),
    io: std.Io,
    alloc: mem.Alloc,
    fs: *FileSystem,
    assets: *const Assets,
    events: *EventQueue,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    role_comp: *PlayerRoleComponent,
    weapon_comp: *PlayerWeaponComponent,
    echo_comp: *PlayerEchoComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
    shop_comp: *const PlayerShopComponent,
    dungeon_comp: *const PlayerDungeonComponent,
    world_comp: *const PlayerWorldComponent,
    map_comp: *const PlayerMapComponent,
    guide_comp: *const PlayerGuideComponent,
) !void {
    const req = txn.message;
    var arena_state = std.heap.ArenaAllocator.init(alloc.gpa);
    defer arena_state.deinit();
    const scratch = arena_state.allocator();
    var adventure_info = loadAdventureInfo(scratch, fs, basic_comp.player_id);
    var loaded: LoadedEvalState = .{};
    loaded.load(alloc, fs, basic_comp.player_id);
    defer loaded.deinit(alloc.gpa);
    const now_ms = (std.Io.Clock.awake).now(io).toMilliseconds();
    var env = buildClaimEnv(alloc, assets, basic_comp, inventory_comp, quest_comp, side_quest_comp, echo_comp, role_comp, weapon_comp, shop_comp, dungeon_comp, world_comp, map_comp, guide_comp, &adventure_info, &loaded, now_ms);

    const task = assets.tables.adventure_task.getDataById(req.Id) orelse {
        txn.respond(.{ .Code = .ErrAdventureTaskCache, .Id = req.Id });
        return;
    };
    if (adventure_info.hasReceivedTask(req.Id)) {
        txn.respond(.{ .Code = .ErrAdventureRewardReceived, .Id = req.Id });
        return;
    }
    const evaluated = evaluatedTask(&env, task);
    if (evaluated.state != .Finish) {
        txn.respond(.{ .Code = .ErrAdventureTaskReward, .Id = req.Id });
        return;
    }
    var next_info = adventure_info;
    _ = try next_info.addReceivedTask(scratch, req.Id);
    const grant: GrantCall = .{
        .conn = txn.conn,
        .alloc = alloc,
        .io = io,
        .fs = fs,
        .assets = assets,
        .events = events,
        .basic_comp = basic_comp,
        .inventory_comp = inventory_comp,
        .role_comp = role_comp,
        .weapon_comp = weapon_comp,
        .echo_comp = echo_comp,
    };
    grant.commit(&.{task.DropIds}, next_info) catch |err| {
        log.err("failed to commit adventure reward {d}: {t}", .{ req.Id, err });
        txn.respond(.{ .Code = .InternalError, .Id = req.Id });
        return;
    };
    env.info = &next_info;
    env.cond.adventure_info = &next_info;
    env.dirty = false;
    if (buildManualPayload(&env)) |payload| {
        pushAdventureUpdate(txn.conn, alloc, io, payload.data);
    } else |_| {}
    txn.respond(.{ .Code = .Success, .Id = req.Id });
}

pub fn onMulGetAdventureRewardRequest(
    txn: *Transaction(pb.MulGetAdventureRewardRequest),
    io: std.Io,
    alloc: mem.Alloc,
    fs: *FileSystem,
    assets: *const Assets,
    events: *EventQueue,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    role_comp: *PlayerRoleComponent,
    weapon_comp: *PlayerWeaponComponent,
    echo_comp: *PlayerEchoComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
    shop_comp: *const PlayerShopComponent,
    dungeon_comp: *const PlayerDungeonComponent,
    world_comp: *const PlayerWorldComponent,
    map_comp: *const PlayerMapComponent,
    guide_comp: *const PlayerGuideComponent,
) !void {
    const req = txn.message;
    if (req.Id.items.len == 0) {
        txn.respond(.{ .Code = .RequestParamError });
        return;
    }
    var arena_state = std.heap.ArenaAllocator.init(alloc.gpa);
    defer arena_state.deinit();
    const scratch = arena_state.allocator();
    var adventure_info = loadAdventureInfo(scratch, fs, basic_comp.player_id);
    var loaded: LoadedEvalState = .{};
    loaded.load(alloc, fs, basic_comp.player_id);
    defer loaded.deinit(alloc.gpa);
    const now_ms = (std.Io.Clock.awake).now(io).toMilliseconds();
    var env = buildClaimEnv(alloc, assets, basic_comp, inventory_comp, quest_comp, side_quest_comp, echo_comp, role_comp, weapon_comp, shop_comp, dungeon_comp, world_comp, map_comp, guide_comp, &adventure_info, &loaded, now_ms);

    var drops: std.ArrayList(i32) = .empty;
    for (req.Id.items, 0..) |task_id, index| {
        for (req.Id.items[0..index]) |prior| {
            if (prior == task_id) {
                txn.respond(.{ .Code = .ErrAdventureRewardOrder });
                return;
            }
        }
        const task = assets.tables.adventure_task.getDataById(task_id) orelse {
            txn.respond(.{ .Code = .ErrAdventureTaskCache });
            return;
        };
        if (adventure_info.hasReceivedTask(task_id)) {
            txn.respond(.{ .Code = .ErrAdventureRewardReceived });
            return;
        }
        const evaluated = evaluatedTask(&env, task);
        if (evaluated.state != .Finish) {
            txn.respond(.{ .Code = .ErrAdventureTaskReward });
            return;
        }
        try drops.append(scratch, task.DropIds);
    }
    var next_info = adventure_info;
    for (req.Id.items) |task_id| {
        _ = try next_info.addReceivedTask(scratch, task_id);
    }
    const grant: GrantCall = .{
        .conn = txn.conn,
        .alloc = alloc,
        .io = io,
        .fs = fs,
        .assets = assets,
        .events = events,
        .basic_comp = basic_comp,
        .inventory_comp = inventory_comp,
        .role_comp = role_comp,
        .weapon_comp = weapon_comp,
        .echo_comp = echo_comp,
    };
    grant.commit(drops.items, next_info) catch |err| {
        log.err("failed to commit multi adventure reward: {t}", .{err});
        txn.respond(.{ .Code = .InternalError });
        return;
    };
    env.info = &next_info;
    env.cond.adventure_info = &next_info;
    env.dirty = false;
    if (buildManualPayload(&env)) |payload| {
        pushAdventureUpdate(txn.conn, alloc, io, payload.data);
    } else |_| {}
    var echoed: std.ArrayList(i32) = .empty;
    try echoed.appendSlice(alloc.arena, req.Id.items);
    txn.respond(.{ .Code = .Success, .Id = echoed });
}

pub fn onGetChapterRewardRequest(
    txn: *Transaction(pb.GetChapterRewardRequest),
    io: std.Io,
    alloc: mem.Alloc,
    fs: *FileSystem,
    assets: *const Assets,
    events: *EventQueue,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    role_comp: *PlayerRoleComponent,
    weapon_comp: *PlayerWeaponComponent,
    echo_comp: *PlayerEchoComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
    shop_comp: *const PlayerShopComponent,
    dungeon_comp: *const PlayerDungeonComponent,
    world_comp: *const PlayerWorldComponent,
    map_comp: *const PlayerMapComponent,
    guide_comp: *const PlayerGuideComponent,
) !void {
    const req = txn.message;
    var arena_state = std.heap.ArenaAllocator.init(alloc.gpa);
    defer arena_state.deinit();
    const scratch = arena_state.allocator();
    var adventure_info = loadAdventureInfo(scratch, fs, basic_comp.player_id);
    var loaded: LoadedEvalState = .{};
    loaded.load(alloc, fs, basic_comp.player_id);
    defer loaded.deinit(alloc.gpa);
    const now_ms = (std.Io.Clock.awake).now(io).toMilliseconds();
    var env = buildClaimEnv(alloc, assets, basic_comp, inventory_comp, quest_comp, side_quest_comp, echo_comp, role_comp, weapon_comp, shop_comp, dungeon_comp, world_comp, map_comp, guide_comp, &adventure_info, &loaded, now_ms);

    const chapter = assets.tables.adventure_task_chapter.getDataById(req.Chapter) orelse {
        txn.respond(.{ .Code = .ErrAdventureChapterState, .Chapter = req.Chapter });
        return;
    };
    if (adventure_info.hasReceivedChapter(chapter.Id) or !conditionSatisfied(&env, chapter.UnLockCondition)) {
        txn.respond(.{ .Code = .ErrAdventureChapterState, .Chapter = req.Chapter });
        return;
    }
    var received: i32 = 0;
    var total_tasks: i32 = 0;
    for (assets.tables.adventure_task.items) |task| {
        if (task.ChapterId != chapter.Id) continue;
        total_tasks += 1;
        if (adventure_info.hasReceivedTask(task.Id)) received += 1;
    }
    const required = if (chapter.RewardUnlockCount > 0) chapter.RewardUnlockCount else total_tasks;
    if (received < required) {
        txn.respond(.{ .Code = .ErrChapterReward, .Chapter = req.Chapter });
        return;
    }
    var next_info = adventure_info;
    _ = try next_info.addReceivedChapter(scratch, chapter.Id);
    const grant: GrantCall = .{
        .conn = txn.conn,
        .alloc = alloc,
        .io = io,
        .fs = fs,
        .assets = assets,
        .events = events,
        .basic_comp = basic_comp,
        .inventory_comp = inventory_comp,
        .role_comp = role_comp,
        .weapon_comp = weapon_comp,
        .echo_comp = echo_comp,
    };
    grant.commit(&.{chapter.DropIds}, next_info) catch |err| {
        log.err("failed to commit chapter reward {d}: {t}", .{ chapter.Id, err });
        txn.respond(.{ .Code = .InternalError, .Chapter = req.Chapter });
        return;
    };
    env.info = &next_info;
    env.cond.adventure_info = &next_info;
    env.dirty = false;
    if (buildManualPayload(&env)) |payload| {
        pushAdventureUpdate(txn.conn, alloc, io, payload.data);
    } else |_| {}
    txn.respond(.{ .Code = .Success, .Chapter = req.Chapter });
}

fn selectTier(map: anytype, level: i32) i32 {
    var exact: ?i32 = null;
    var lower_key: i32 = -1;
    var lower_val: i32 = 0;
    var one_val: i32 = 0;
    var smallest_key: i32 = std.math.maxInt(i32);
    var smallest_val: i32 = 0;
    var it = map.map.iterator();
    while (it.next()) |entry| {
        const key = entry.key_ptr.*;
        const val = entry.value_ptr.*;
        if (val <= 0) continue;
        if (key == level) exact = val;
        if (key <= level and key > lower_key) {
            lower_key = key;
            lower_val = val;
        }
        if (key == 1) one_val = val;
        if (key < smallest_key) {
            smallest_key = key;
            smallest_val = val;
        }
    }
    if (exact) |val| return val;
    if (lower_key >= 0) return lower_val;
    if (one_val > 0) return one_val;
    return smallest_val;
}

fn calabashRewardLevel(echo_comp: *const PlayerEchoComponent) i32 {
    var best: i32 = 0;
    for (echo_comp.calabash_info.rewarded_levels) |level| {
        if (level > best) best = level;
    }
    return best;
}

pub fn onReceivedSilentFirstAwardRequest(
    txn: *Transaction(pb.ReceivedSilentFirstAwardRequest),
    io: std.Io,
    alloc: mem.Alloc,
    fs: *FileSystem,
    assets: *const Assets,
    events: *EventQueue,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    role_comp: *PlayerRoleComponent,
    weapon_comp: *PlayerWeaponComponent,
    echo_comp: *PlayerEchoComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
    shop_comp: *const PlayerShopComponent,
    dungeon_comp: *const PlayerDungeonComponent,
    world_comp: *const PlayerWorldComponent,
    map_comp: *const PlayerMapComponent,
    guide_comp: *const PlayerGuideComponent,
) !void {
    const req = txn.message;
    var arena_state = std.heap.ArenaAllocator.init(alloc.gpa);
    defer arena_state.deinit();
    const scratch = arena_state.allocator();
    var error_response: pb.ReceivedSilentFirstAwardResponse = .{};
    const row = assets.tables.silent_area_detection.getDataById(req.Id) orelse {
        error_response.ErrorCode = .ErrAdventureSilentId;
        error_response.ErrorParams.append(scratch, try std.fmt.allocPrint(scratch, "{d}", .{req.Id})) catch {};
        txn.respond(error_response);
        return;
    };
    var adventure_info = loadAdventureInfo(scratch, fs, basic_comp.player_id);
    var loaded: LoadedEvalState = .{};
    loaded.load(alloc, fs, basic_comp.player_id);
    defer loaded.deinit(alloc.gpa);
    const now_ms = (std.Io.Clock.awake).now(io).toMilliseconds();
    var env = buildClaimEnv(alloc, assets, basic_comp, inventory_comp, quest_comp, side_quest_comp, echo_comp, role_comp, weapon_comp, shop_comp, dungeon_comp, world_comp, map_comp, guide_comp, &adventure_info, &loaded, now_ms);

    const unlocked = conditionSatisfied(&env, row.LockCon);
    const saved = @intFromEnum(adventure_info.silentState(row.Id));
    const dungeon_finished = silentDungeonFinished(&env, row.DungeonId);
    const state = AdventureInfo.resolveSilentState(unlocked, saved, dungeon_finished);
    if (state == .IsReceive) {
        error_response.ErrorCode = .ErrSilentFirstPassReward;
        error_response.ErrorParams.append(scratch, try std.fmt.allocPrint(scratch, "{d}", .{req.Id})) catch {};
        txn.respond(error_response);
        return;
    }
    if (state != .IsFinish) {
        error_response.ErrorCode = .ErrSilentFirstPassStatus;
        error_response.ErrorParams.append(scratch, try std.fmt.allocPrint(scratch, "{d}", .{req.Id})) catch {};
        txn.respond(error_response);
        return;
    }

    var drop_id: i32 = 0;
    if (row.Secondary == 63 or row.Secondary == 64) {
        drop_id = selectTier(row.ShowRewardMapCalabash, calabashRewardLevel(echo_comp));
    } else if (row.Secondary == 61) {
        var level: i32 = 1;
        if (assets.tables.lord_gym_entrance.getDataById(row.AdditionalId)) |entrance| {
            var passed: i32 = 0;
            for (entrance.LordGymList) |gym_id| {
                if (activity_progress.get(loaded.activity_info, 0, 4811, gym_id, 0) > 0) passed += 1;
            }
            level = passed + 1;
        }
        drop_id = selectTier(row.ShowRewardMap, level);
    } else {
        drop_id = selectTier(row.ShowRewardMap, basic_comp.info.attributes.cur_world_level);
    }
    if (drop_id <= 0) drop_id = row.ShowReward;
    if (drop_id <= 0) {
        error_response.ErrorCode = .ErrSilentFirstPassReward;
        txn.respond(error_response);
        return;
    }

    var resolved: std.ArrayList(reward_mod.Item) = .empty;
    try reward_mod.resolveReward(assets, drop_id, &resolved, scratch);
    var item_map: std.ArrayList(pb.MapEntry(i32, i32)) = .empty;
    for (resolved.items) |item| {
        if (item.id <= 0 or item.count <= 0) continue;
        var found = false;
        for (item_map.items) |*entry| {
            if (entry.key == item.id) {
                entry.value +|= item.count;
                found = true;
                break;
            }
        }
        if (!found) try item_map.append(scratch, .{ .key = item.id, .value = item.count });
    }

    var next_info = adventure_info;
    try next_info.setSilentState(scratch, row.Id, .IsReceive);
    const grant: GrantCall = .{
        .conn = txn.conn,
        .alloc = alloc,
        .io = io,
        .fs = fs,
        .assets = assets,
        .events = events,
        .basic_comp = basic_comp,
        .inventory_comp = inventory_comp,
        .role_comp = role_comp,
        .weapon_comp = weapon_comp,
        .echo_comp = echo_comp,
    };
    grant.commit(&.{drop_id}, next_info) catch |err| {
        log.err("failed to commit silent award {d} drop {d}: {t}", .{ row.Id, drop_id, err });
        error_response.ErrorCode = .InternalError;
        txn.respond(error_response);
        return;
    };
    txn.conn.push(alloc.gpa, io, pb.SlientFirstAwardNotify{ .Id = req.Id }) catch |err| {
        log.warn("failed to push silent award notify: {t}", .{err});
    };
    env.info = &next_info;
    env.cond.adventure_info = &next_info;
    env.dirty = false;
    if (buildManualPayload(&env)) |payload| {
        pushAdventureUpdate(txn.conn, alloc, io, payload.data);
    } else |_| {}
    var response: pb.ReceivedSilentFirstAwardResponse = .{};
    response.ErrorCode = .Success;
    response.ItemMap = item_map;
    txn.respond(response);
}
