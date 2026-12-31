const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const mem = @import("../../mem.zig");
const Assets = @import("../../data/Assets.zig");
const FileSystem = common.FileSystem;
const ActivityProgressInfo = @import("../../fs/ActivityProgressInfo.zig");
const activity_progress = @import("activity_progress.zig");
const activity_reward = @import("activity_reward.zig");
const condition_eval = @import("condition_eval.zig");
const Connection = @import("../../network/Connection.zig");
const EventQueue = @import("../EventQueue.zig");
const InventoryInfo = @import("../../fs/InventoryInfo.zig");
const PlayerBasicComponent = @import("../component/player/PlayerBasicComponent.zig");
const PlayerInventoryComponent = @import("../component/player/PlayerInventoryComponent.zig");
const PlayerQuestComponent = @import("../component/player/PlayerQuestComponent.zig");
const PlayerSideQuestComponent = @import("../component/player/PlayerSideQuestComponent.zig");
const PlayerEchoComponent = @import("../component/player/PlayerEchoComponent.zig");
const PlayerRoleComponent = @import("../component/player/PlayerRoleComponent.zig");
const PlayerWeaponComponent = @import("../component/player/PlayerWeaponComponent.zig");
const PlayerDungeonComponent = @import("../component/player/PlayerDungeonComponent.zig");
const DungeonInfo = @import("../../fs/DungeonInfo.zig");
const moon_team = @import("moon_team.zig");
const moon_building = @import("moon_building.zig");
const PlayerWorldComponent = @import("../component/player/PlayerWorldComponent.zig");
const BuildingInfo = @import("../../fs/BuildingInfo.zig");
const MoonTeamInfo = @import("../../fs/MoonTeamInfo.zig");
const activity_mid_m2_logic = @import("activity_mid_m2_logic.zig");

const log = std.log.scoped(.simple_activity2);
const log_capture = @import("../../log_capture.zig");

pub const day_seconds: i64 = 24 * 60 * 60;

pub fn nowSeconds(io: std.Io) i64 {
    const clock: std.Io.Clock = .real;
    return clock.now(io).toSeconds();
}

pub const group_linkage_claim: i32 = 40;
pub const group_skin_claim: i32 = 41;
pub const group_preheat_choice: i32 = 42;
pub const group_preheat_claimed: i32 = 43;
pub const group_feixue_claimed: i32 = 45;
pub const group_adv_chapter_drop: i32 = 46;
pub const group_adv_chapter_role: i32 = 47;
pub const group_adv_task_claimed: i32 = 48;
pub const group_carnival_role: i32 = 49;
pub const group_carnival_task: i32 = 50;
pub const group_support_task: i32 = 51;
pub const group_support_cur_role: i32 = 52;
pub const group_trial_active: i32 = 53;
pub const group_coop_reward_level: i32 = 55;
pub const group_coop_claimed_level: i32 = 56;
pub const group_coop_sp_claimed: i32 = 57;
pub const group_gather_claimed: i32 = 58;
pub const group_parkour_max_score: i32 = 60;
pub const group_parkour_min_time: i32 = 61;
pub const group_parkour_claimed: i32 = 62;
pub const group_life_claimed: i32 = 63;
pub const group_life_current: i32 = 64;
pub const group_funplay_status: i32 = 65;
pub const group_funplay_finish: i32 = 66;
pub const group_team_score: i32 = 67;
pub const group_team_time: i32 = 68;
pub const group_team_rank: i32 = 69;
pub const group_team_play_count: i32 = 70;
pub const group_team_first_count: i32 = 71;
pub const group_team_claimed: i32 = 72;
pub const group_kuji_group: i32 = 73;
pub const group_guqin_claimed: i32 = 74;
pub const group_double_used: i32 = 75;

pub const PreSignResult = struct {
    code: pb.ErrorCode,
    survey: ?pb.PreheatSignSurveyInfo = null,
};

pub const SupportTaskClaimResult = struct {
    code: pb.ErrorCode,
    trial_role_ids: std.ArrayList(i32) = .empty,
};

pub const TrialRoleSetResult = struct {
    code: pb.ErrorCode,
    role_info: ?pb.RoleInfo = null,
};

pub const TrialRoleLvUpResult = struct {
    code: pb.ErrorCode,
    trial_role_id: i32 = 0,
    role_info: ?pb.RoleInfo = null,
};

pub const ParkourClaimResult = struct {
    code: pb.ErrorCode,
    reward_map: std.ArrayList(pb.MapEntry(i32, i32)) = .empty,
};

pub const TeamParkourClaimResult = struct {
    code: pb.ErrorCode,
    task: ?pb.ActivityTask = null,
};

pub const KujiDrawResult = struct {
    code: pb.ErrorCode,
    next_quest_id: i32 = 0,
    awards: std.ArrayList(pb.KujiAwardGroupPb) = .empty,
};

pub fn loadInfo(fs: *FileSystem, allocator: std.mem.Allocator, player_id: i32) ActivityProgressInfo {
    return activity_progress.load(fs, allocator, player_id) catch |err| blk: {
        log.warn("failed to load activity progress for player {d}: {t}", .{ player_id, err });
        break :blk ActivityProgressInfo{};
    };
}

pub fn saveInfo(fs: *FileSystem, allocator: std.mem.Allocator, player_id: i32, info: ActivityProgressInfo) bool {
    activity_progress.save(fs, allocator, player_id, info) catch |err| {
        log.err("failed to save activity progress for player {d}: {t}", .{ player_id, err });
        return false;
    };
    return true;
}

pub fn getValue(info: ActivityProgressInfo, activity_id: i32, group: i32, key: i32) i64 {
    return ActivityProgressInfo.get(info, activity_id, group, key, 0);
}

pub fn isClaimed(info: ActivityProgressInfo, activity_id: i32, group: i32, key: i32) bool {
    return ActivityProgressInfo.get(info, activity_id, group, key, 0) > 0;
}

pub fn buildConditionCtx(
    assets: *const Assets,
    basic_comp: *const PlayerBasicComponent,
    inventory_comp: ?*const PlayerInventoryComponent,
    quest_comp: ?*const PlayerQuestComponent,
    side_quest_comp: ?*const PlayerSideQuestComponent,
    echo_comp: ?*const PlayerEchoComponent,
) condition_eval.Ctx {
    return buildConditionCtxWithDungeon(
        assets,
        basic_comp,
        inventory_comp,
        quest_comp,
        side_quest_comp,
        echo_comp,
        null,
    );
}

pub fn buildConditionCtxWithDungeon(
    assets: *const Assets,
    basic_comp: *const PlayerBasicComponent,
    inventory_comp: ?*const PlayerInventoryComponent,
    quest_comp: ?*const PlayerQuestComponent,
    side_quest_comp: ?*const PlayerSideQuestComponent,
    echo_comp: ?*const PlayerEchoComponent,
    dungeon_comp: ?*const PlayerDungeonComponent,
) condition_eval.Ctx {
    return .{
        .assets = assets,
        .basic_comp = basic_comp,
        .inventory_comp = inventory_comp,
        .quest_comp = quest_comp,
        .side_quest_comp = side_quest_comp,
        .echo_comp = echo_comp,
        .dungeon_comp = dungeon_comp,
    };
}

pub fn questFinished(
    quest_comp: ?*const PlayerQuestComponent,
    side_quest_comp: ?*const PlayerSideQuestComponent,
    quest_id: i32,
) bool {
    if (quest_id <= 0) return false;
    if (quest_comp) |comp| {
        if (comp.info.hasFinished(quest_id)) return true;
    }
    if (side_quest_comp) |side| return side.quest.info.hasFinished(quest_id);
    return false;
}

pub const BuildContext = struct {
    allocator: std.mem.Allocator,
    assets: *const Assets,
    fs: *FileSystem,
    player_id: i32,
    activity_id: i32,
    now: i64,
    basic_comp: ?*const PlayerBasicComponent = null,
    inventory_comp: ?*const PlayerInventoryComponent = null,
    quest_comp: ?*const PlayerQuestComponent = null,
    side_quest_comp: ?*const PlayerSideQuestComponent = null,
    echo_comp: ?*const PlayerEchoComponent = null,
    dungeon_comp: ?*const PlayerDungeonComponent = null,
};

pub const Ctx = struct {
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    events: *EventQueue,
    conn: *Connection,
    player_id: i32,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    role_comp: *PlayerRoleComponent,
    weapon_comp: *PlayerWeaponComponent,
    echo_comp: *PlayerEchoComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
    dungeon_comp: ?*const PlayerDungeonComponent = null,
    // Live world save (level-play claims / consumed entities). Only the
    // LevelPlayComplete family reads it; leaving it null fails those closed.
    world_comp: ?*PlayerWorldComponent = null,

    pub fn reward(self: Ctx) activity_reward.Components {
        return .{
            .conn = self.conn,
            .alloc = self.alloc,
            .io = self.io,
            .fs = self.fs,
            .assets = self.assets,
            .events = self.events,
            .inventory_comp = self.inventory_comp,
            .basic_comp = self.basic_comp,
            .role_comp = self.role_comp,
            .weapon_comp = self.weapon_comp,
            .echo_comp = self.echo_comp,
        };
    }

    pub fn conditionCtx(self: Ctx) condition_eval.Ctx {
        var cond = buildConditionCtxWithDungeon(
            self.assets,
            self.basic_comp,
            self.inventory_comp,
            self.quest_comp,
            self.side_quest_comp,
            self.echo_comp,
            self.dungeon_comp,
        );
        // MoonChasing evaluators need the trained-team store and the
        // finished-entrust ledger; load both from disk content (no files are
        // created when the player has none). Other builders leave these null
        // and their conditions fail closed.
        const team_ptr: ?*const MoonTeamInfo = if (moon_team.readInfo(self.alloc.arena, self.fs, self.player_id)) |team|
            blk: {
                const slot = self.alloc.arena.create(MoonTeamInfo) catch break :blk null;
                slot.* = team;
                break :blk slot;
            }
        else
            null;
        cond.moon_team_info = team_ptr;
        // LevelPlayComplete (TrackMoon targets 312-316 among others) needs the
        // world save's level-play claims; a per-request copy loaded from disk
        // (claims are saved the instant they are marked, so disk is fresh).
        // Allocate from the request arena, not gpa: the component owns heap
        // arrays and is never deinit'd here, so gpa would leak per request.
        const world_ptr: ?*PlayerWorldComponent = blk: {
            const comp = PlayerWorldComponent.init(self.alloc.arena, self.fs, self.player_id) catch break :blk null;
            const slot = self.alloc.arena.create(PlayerWorldComponent) catch break :blk null;
            slot.* = comp;
            break :blk slot;
        };
        cond.world_comp = if (world_ptr) |w| @constCast(w) else null;
        // CheckMoonBuilding(Up) members read ctx.building_info; without it
        // those groups fail closed. moon_building.readInfo gives the same
        // BuildingInfo the building handlers already use.
        cond.building_info = if (moon_building.readInfo(self.alloc.arena, self.fs, self.player_id)) |bld|
            blk: {
                const slot = self.alloc.arena.create(BuildingInfo) catch break :blk null;
                slot.* = bld;
                break :blk slot;
            }
        else
            null;
        cond.entrust_done = activity_mid_m2_logic.trackMoonEntrustDone(
            self.assets,
            loadInfo(self.fs, self.alloc.arena, self.player_id),
            self.alloc.arena,
            activity_mid_m2_logic.trackMoonCanonicalId(self.assets),
        );
        // Several activity-type conditions read the ledger directly (e.g.
        // AbyssLittleRoleLevel -> group 5123). Dangle it from the request
        // arena so it lives exactly as long as the Ctx.
        const act_info = loadInfo(self.fs, self.alloc.arena, self.player_id);
        cond.activity_info = blk: {
            const slot = self.alloc.arena.create(ActivityProgressInfo) catch break :blk null;
            slot.* = act_info;
            break :blk slot;
        };
        return cond;
    }

    pub fn playerId(self: Ctx) i32 {
        return self.basic_comp.player_id;
    }
};

fn openDayForQuest(assets: *const Assets, activity_id: i32, quest_id: i32, fallback: i32) i32 {
    if (quest_id > 0) {
        for (assets.tables.activity_quest_config.items) |row| {
            if (row.QuestId != quest_id) continue;
            if (row.ActivityId != activity_id and row.ActivityId != 0) continue;
            return row.OpenDay;
        }
    }
    return fallback;
}

pub fn buildActivitySoarData() pb.ActivitySoarData {
    return .{ .QuestId = 189750000 };
}

pub fn buildAdvanceNoticeData(activity_id: i32, now: i64) pb.AdvertisingPageData {
    const current_page_activity_id: i32 = 106900009;
    const version_time_seconds: i64 = 1767225600;
    return .{
        .Show = activity_id == current_page_activity_id,
        .PointTime = if (activity_id == current_page_activity_id) version_time_seconds else now,
    };
}

pub fn buildInviteNewbieData(allocator: std.mem.Allocator, player_id: i32) !pb.ActivityInviteNewbie {
    return .{
        .InviteCode = try std.fmt.allocPrint(allocator, "INV{d}", .{player_id}),
        .Score = 0,
        .RedDot = false,
        .AllRewardClaimed = false,
    };
}

pub fn buildActivityLinkageData(ctx: BuildContext) !pb.ActivityLinkageData {
    const info = loadInfo(ctx.fs, ctx.allocator, ctx.player_id);
    var data: pb.ActivityLinkageData = .{ .ActivityId = ctx.activity_id };
    const begin = ctx.now - day_seconds;
    const end = std.math.maxInt(i64);
    for (ctx.assets.tables.activity_linkage.items) |row| {
        if (row.ActivityId != ctx.activity_id or !row.Show) continue;
        var tab: pb.ActivityLinkageTabData = .{
            .TabDataId = row.Id,
            .StartTime = begin,
            .EndTime = end,
            .IsReceive = isClaimed(info, ctx.activity_id, group_linkage_claim, row.Id),
        };
        var it = row.Reward.map.iterator();
        while (it.next()) |entry| {
            if (entry.key_ptr.* <= 0 or entry.value_ptr.* <= 0) continue;
            try tab.RewardData.append(ctx.allocator, .{
                .ItemId = entry.key_ptr.*,
                .Count = entry.value_ptr.*,
            });
        }
        try data.Data.append(ctx.allocator, tab);
    }
    return data;
}

pub fn buildSkinRewardData(ctx: BuildContext) !pb.SkinRewardActivityData {
    const info = loadInfo(ctx.fs, ctx.allocator, ctx.player_id);
    const cond = if (ctx.basic_comp) |basic|
        buildConditionCtx(ctx.assets, basic, ctx.inventory_comp, ctx.quest_comp, ctx.side_quest_comp, ctx.echo_comp)
    else
        null;
    var data: pb.SkinRewardActivityData = .{};
    for (ctx.assets.tables.skin_reward_activity_reward.items) |row| {
        if (row.ActivityId != ctx.activity_id) continue;
        const state: pb.SkinRewardActivityRewardState = if (isClaimed(info, ctx.activity_id, group_skin_claim, row.Id))
            .TaskRewarded
        else blk: {
            const group_ok = if (row.ConditionGroup > 0 and cond != null)
                condition_eval.evaluateGroup(cond.?, row.ConditionGroup)
            else
                false;
            if (group_ok or questFinished(ctx.quest_comp, ctx.side_quest_comp, row.TargetQuestID)) {
                break :blk .TaskComplete;
            }
            if (row.ConditionGroup == 0 and row.TargetQuestID == 0) break :blk .TaskComplete;
            break :blk .InitState;
        };
        try data.RewardInfos.append(ctx.allocator, .{
            .ConfigId = row.Id,
            .State = state,
        });
    }
    return data;
}

pub fn buildPreheatSignData(ctx: BuildContext) !pb.PreheatSignActivityData {
    const info = loadInfo(ctx.fs, ctx.allocator, ctx.player_id);
    const begin = ctx.now - day_seconds;
    var data: pb.PreheatSignActivityData = .{};
    for (ctx.assets.tables.preheat_sign_re.items) |row| {
        if (row.ActivityId != ctx.activity_id) continue;
        const open_day = openDayForQuest(ctx.assets, ctx.activity_id, row.QuestId, @max(row.Id - 1, 0));
        const unlock: i64 = begin + @as(i64, open_day) * day_seconds;
        try data.PreheatSignNodeInfos.append(ctx.allocator, .{
            .PreheatNodeId = row.Id,
            .UnlockTime = unlock,
            .Rewarded = isClaimed(info, ctx.activity_id, group_preheat_claimed, row.Id),
        });
    }
    return data;
}

pub fn buildFeiXueData(ctx: BuildContext) !pb.FeiXuePreheatActivityInfo {
    const info = loadInfo(ctx.fs, ctx.allocator, ctx.player_id);
    const begin = ctx.now - day_seconds;
    var data: pb.FeiXuePreheatActivityInfo = .{};
    var prev_claimed = true;
    var index: i32 = 0;
    for (ctx.assets.tables.fei_xue_preheat.items) |row| {
        if (row.ActivityId != ctx.activity_id) continue;
        const open_day = openDayForQuest(ctx.assets, ctx.activity_id, row.QuestId, index);
        const unlock: i64 = begin + @as(i64, open_day) * day_seconds;
        const claimed = isClaimed(info, ctx.activity_id, group_feixue_claimed, row.Id);
        const state: i32 = if (claimed)
            3
        else if (unlock > ctx.now)
            0
        else if (prev_claimed)
            2
        else
            1;
        try data.FeiXuePreheatInfos.append(ctx.allocator, .{
            .Id = row.Id,
            .State = state,
            .QuestUnlockTime = unlock,
        });
        prev_claimed = claimed;
        index += 1;
    }
    return data;
}

pub fn buildNewbieCarnivalData(ctx: BuildContext) !pb.BeginnerCarnivalData {
    const param = ctx.assets.tables.newbie_carnival_param.getDataById(ctx.activity_id) orelse return .{};
    const info = loadInfo(ctx.fs, ctx.allocator, ctx.player_id);
    const chosen = @as(i32, @intCast(@max(getValue(info, ctx.activity_id, group_carnival_role, ctx.activity_id), 0)));
    var data: pb.BeginnerCarnivalData = .{ .RoleId = chosen };
    var tasks: std.ArrayList(pb.ActivityTask) = .empty;
    for (ctx.assets.tables.newbie_carnival_task.items) |row| {
        if (row.ActivityId != ctx.activity_id) continue;
        const claimed = isClaimed(info, ctx.activity_id, group_carnival_task, row.TaskId);
        const is_role_task = row.TaskType == 0 or row.TaskId == 35;
        var role_ok = true;
        if (is_role_task) {
            role_ok = false;
            if (chosen > 0) {
                for (param.Roles) |role_id| {
                    if (role_id == chosen) {
                        role_ok = true;
                        break;
                    }
                }
            }
        }
        const state: pb.ActivityTaskState = if (claimed)
            .ActivityTaskTaken
        else if (role_ok)
            .ActivityTaskFinish
        else
            .ActivityTaskRunning;
        const done = state != .ActivityTaskRunning;
        try tasks.append(ctx.allocator, .{
            .Id = row.TaskId,
            .Current = if (done) 1 else 0,
            .Target = 1,
            .Status = state,
        });
    }
    data.ActivityTaskData = .{ .ActivityTasks = tasks };
    for (ctx.assets.tables.newbie_carnival_task.items) |row| {
        if (row.ActivityId != ctx.activity_id) continue;
        if (row.JumpId <= 0) continue;
        var exists = false;
        for (data.JumpTaskIds.items) |existing| {
            if (existing == row.JumpId) {
                exists = true;
                break;
            }
        }
        if (!exists) try data.JumpTaskIds.append(ctx.allocator, row.JumpId);
        var cond: pb.JumpTaskCondInfo = .{ .JumpId = row.JumpId };
        if (row.JumpConditionGroup > 0) {
            try cond.ConditionGroupIds.append(ctx.allocator, row.JumpConditionGroup);
        }
        try data.JumpTaskCondInfos.append(ctx.allocator, cond);
    }
    return data;
}

fn trialRoleMinMember(
    assets: *const Assets,
    group_id: i32,
    world_level_max: i32,
    min_world_level: i32,
) ?Assets.DataTables.TrialRoleInfo {
    var best: ?Assets.DataTables.TrialRoleInfo = null;
    for (assets.tables.trial_role_info.items) |row| {
        if (row.GroupId != group_id) continue;
        if (world_level_max > 0 and row.WorldLevel > world_level_max) continue;
        if (min_world_level > 0 and row.WorldLevel < min_world_level) continue;
        if (best) |current| {
            if (row.WorldLevel < current.WorldLevel or
                (row.WorldLevel == current.WorldLevel and row.Id < current.Id))
            {
                best = row;
            }
        } else {
            best = row;
        }
    }
    return best;
}

fn activeTrialRole(
    ctx: BuildContext,
    info: ActivityProgressInfo,
    group_id: i32,
) ?Assets.DataTables.TrialRoleInfo {
    const stored = getValue(info, ctx.activity_id, group_trial_active, group_id);
    if (stored > 0) {
        if (ctx.assets.tables.trial_role_info.getDataById(@intCast(stored))) |row| {
            if (row.GroupId == group_id) return row;
        }
    }
    return trialRoleMinMember(ctx.assets, group_id, 0, 0);
}

pub fn buildTrialRoleInfo(allocator: std.mem.Allocator, row: Assets.DataTables.TrialRoleInfo) !pb.RoleInfo {
    _ = allocator;
    return .{
        .RoleId = row.Id,
        .Name = "",
        .Level = @max(row.Level, 1),
        .Exp = 0,
        .Breakthrough = 0,
        .Star = @max(row.ResonanceLevel, 0),
        .Favor = 0,
        .CurModel = row.ParentId,
        .SkinId = row.RoleSkin,
        .ResonantChainGroupIndex = 0,
        .CreateTime = 0,
        .EnableSelfBgm = false,
    };
}

fn supportTaskSatisfied(
    ctx: BuildContext,
    row: Assets.DataTables.NewPlayerSupportTask,
) bool {
    if (ctx.basic_comp) |basic| {
        if (ctx.assets.tables.condition_group.getDataById(row.ConditionGroup) != null) {
            const cond = buildConditionCtx(ctx.assets, basic, ctx.inventory_comp, ctx.quest_comp, ctx.side_quest_comp, ctx.echo_comp);
            return condition_eval.evaluateGroup(cond, row.ConditionGroup);
        }
        return basic.info.attributes.origin_world_level >= @max(row.Index, 1);
    }
    return false;
}

pub fn buildNewPlayerSupportData(ctx: BuildContext) !pb.NewPlayerSupportActivityData {
    _ = ctx.assets.tables.new_player_support_activiy.getDataById(ctx.activity_id);
    const info = loadInfo(ctx.fs, ctx.allocator, ctx.player_id);
    const origin = if (ctx.basic_comp) |basic| basic.info.attributes.origin_world_level else 0;
    var data: pb.NewPlayerSupportActivityData = .{};
    for (ctx.assets.tables.new_player_support_task.items) |row| {
        if (row.ActivityId != ctx.activity_id) continue;
        const claimed = isClaimed(info, ctx.activity_id, group_support_task, row.Id);
        const satisfied = supportTaskSatisfied(ctx, row);
        const state: pb.ConditionTaskState = if (claimed)
            .ConditionTaskTaken
        else if (satisfied)
            .ConditionTaskFinish
        else
            .ConditionTaskRunning;
        try data.TaskDataList.append(ctx.allocator, .{
            .Id = row.Id,
            .Current = @min(@max(origin, 0), @max(row.Index, 0)),
            .Target = @max(row.Index, 1),
            .Status = state,
        });
        if (claimed and row.TrialRoleGroupId > 0) {
            if (activeTrialRole(ctx, info, row.TrialRoleGroupId)) |member| {
                try data.TrialRoleInfoList.append(ctx.allocator, .{
                    .TrialRoleId = member.Id,
                    .WorldLv = @max(member.WorldLevel, 0),
                });
            }
        }
    }
    const cur = @as(i32, @intCast(@max(getValue(info, ctx.activity_id, group_support_cur_role, ctx.activity_id), 0)));
    data.CurUseTrialRoleId = cur;
    if (cur > 0) {
        if (ctx.assets.tables.trial_role_info.getDataById(cur)) |row| {
            data.CurUseRoleInfo = try buildTrialRoleInfo(ctx.allocator, row);
        }
    }
    return data;
}

fn v2GroupUnlocked(
    ctx: BuildContext,
    row: Assets.DataTables.NewPlayerSupV2Trial,
) bool {
    if (row.ConditionGroup > 0 and ctx.basic_comp != null) {
        const cond = buildConditionCtx(
            ctx.assets,
            ctx.basic_comp.?,
            ctx.inventory_comp,
            ctx.quest_comp,
            ctx.side_quest_comp,
            ctx.echo_comp,
        );
        if (ctx.assets.tables.condition_group.getDataById(row.ConditionGroup) != null) {
            return condition_eval.evaluateGroup(cond, row.ConditionGroup);
        }
    }
    if (ctx.basic_comp) |basic| return basic.info.attributes.origin_world_level >= @max(row.Id, 1);
    return false;
}

pub fn buildNewPlayerSupportV2Data(ctx: BuildContext) !pb.NewPlayerSupportActivityV2Pb {
    const v2 = ctx.assets.tables.new_player_support_activity_v2.getDataById(ctx.activity_id);
    const info = loadInfo(ctx.fs, ctx.allocator, ctx.player_id);
    var data: pb.NewPlayerSupportActivityV2Pb = .{};
    for (ctx.assets.tables.new_player_sup_v2_trial.items) |row| {
        if (row.ActivityId != ctx.activity_id) continue;
        if (!v2GroupUnlocked(ctx, row)) continue;
        if (activeTrialRole(ctx, info, row.TrialRoleGroupId)) |member| {
            try data.TrialRoleInfoList.append(ctx.allocator, .{
                .TrialRoleId = member.Id,
                .WorldLv = @max(member.WorldLevel, 0),
            });
        }
    }
    const cur = @as(i32, @intCast(@max(getValue(info, ctx.activity_id, group_support_cur_role, ctx.activity_id), 0)));
    data.CurUseTrialRoleId = cur;
    if (cur > 0) {
        if (ctx.assets.tables.trial_role_info.getDataById(cur)) |row| {
            data.CurUseRoleInfo = try buildTrialRoleInfo(ctx.allocator, row);
        }
    }
    if (v2) |row| {
        const begin = ctx.now - day_seconds;
        const week_days: i64 = @max(row.WeekCardContinueDays, row.ContinueDays);
        const gift_days: i64 = @max(row.PayGiftsContinueDays, row.ContinueDays);
        const gacha_days: i64 = @max(row.GachaContinueDays, row.ContinueDays);
        const live_days: i64 = @max(row.LivenessContinueDays, row.ContinueDays);
        data.NbWeekCardEndShowTime = begin + week_days * day_seconds;
        data.NbGiftPackEndShowTime = begin + gift_days * day_seconds;
        data.NbGachaEndShowTime = begin + gacha_days * day_seconds;
        data.NbLivenessEndShowTime = begin + live_days * day_seconds;
    }
    return data;
}

fn maxCoopLevelForRole(assets: *const Assets, activity_id: i32, role_id: i32) i32 {
    var result: i32 = 0;
    for (assets.tables.coop_role_level.items) |row| {
        if (row.ActivityId != activity_id or row.CoopRoleId != role_id) continue;
        if (row.CoopLevel > result) result = row.CoopLevel;
    }
    return result;
}

fn coopRewardLevel(
    assets: *const Assets,
    info: ActivityProgressInfo,
    activity_id: i32,
    role_id: i32,
) i32 {
    var result: i32 = 0;
    for (assets.tables.coop_role_level.items) |row| {
        if (row.ActivityId != activity_id or row.CoopRoleId != role_id) continue;
        if (!isClaimed(info, activity_id, group_coop_claimed_level, row.Id)) continue;
        if (row.CoopLevel > result) result = row.CoopLevel;
    }
    return result;
}

pub fn buildCoopData(ctx: BuildContext) !pb.RoleCoopActivityData {
    const info = loadInfo(ctx.fs, ctx.allocator, ctx.player_id);
    var data: pb.RoleCoopActivityData = .{};
    for (ctx.assets.tables.coop_role.items) |role| {
        if (!role.Show) continue;
        const max_level = maxCoopLevelForRole(ctx.assets, ctx.activity_id, role.Id);
        const reward_level = coopRewardLevel(ctx.assets, info, ctx.activity_id, role.Id);
        try data.CoopRoleInfos.append(ctx.allocator, .{
            .CoopRoleId = role.Id,
            .RoleLevel = max_level,
            .RewardLevel = reward_level,
            .FinishTime = 0,
        });
        for (ctx.assets.tables.coop_role_level.items) |row| {
            if (row.ActivityId != ctx.activity_id or row.CoopRoleId != role.Id) continue;
            if (!isClaimed(info, ctx.activity_id, group_coop_claimed_level, row.Id)) continue;
            try data.RewardGetList.append(ctx.allocator, row.Id);
        }
    }
    for (ctx.assets.tables.coop_sp_reward.items) |row| {
        if (row.ActivityId != ctx.activity_id) continue;
        if (!isClaimed(info, ctx.activity_id, group_coop_sp_claimed, row.Id)) continue;
        try data.RewardGetList.append(ctx.allocator, row.Id);
    }
    for (ctx.assets.tables.coop_task_config.items) |row| {
        if (ctx.assets.tables.coop_role_level.getDataById(row.CoopLevelId)) |level_row| {
            if (level_row.ActivityId != ctx.activity_id) continue;
        } else {
            continue;
        }
        const claimed = isClaimed(info, ctx.activity_id, group_coop_claimed_level, row.CoopLevelId);
        const state: pb.ConditionTaskState = if (claimed) .ConditionTaskTaken else .ConditionTaskFinish;
        try data.CoopTaskCompleteInfos.append(ctx.allocator, .{
            .CoopTaskId = row.Id,
            .Task = .{ .Id = row.Id, .Current = 1, .Target = 1, .Status = state },
            .UnLockTime = 0,
            .LevelPlay1Done = true,
            .LevelPlay2Done = true,
        });
    }
    return data;
}

pub fn buildGatherData(ctx: BuildContext) !pb.GatherActivityInfo {
    const info = loadInfo(ctx.fs, ctx.allocator, ctx.player_id);
    var data: pb.GatherActivityInfo = .{};
    for (ctx.assets.tables.gather_activity.items) |row| {
        const state: pb.GatherActivityTaskState = if (isClaimed(info, ctx.activity_id, group_gather_claimed, row.Id))
            .GatherTakeReward
        else
            .GatherDone;
        try data.GatherTaskDoneInfo.append(ctx.allocator, .{
            .TaskId = row.Id,
            .State = state,
        });
    }
    return data;
}

pub fn buildParkourData(ctx: BuildContext) !pb.ParkourActivity {
    const begin = ctx.now - day_seconds;
    const end = std.math.maxInt(i64);
    var data: pb.ParkourActivity = .{};
    for (ctx.assets.tables.parkour_challenge.items) |row| {
        try data.Challenges.append(ctx.allocator, .{
            .ChallengeId = row.Id,
            .BeginTime = begin,
            .EndTime = end,
        });
    }
    return data;
}

pub fn buildLifePointData(ctx: BuildContext) !pb.LifePointDrawActivityData {
    const info = loadInfo(ctx.fs, ctx.allocator, ctx.player_id);
    const begin = ctx.now - day_seconds;
    var data: pb.LifePointDrawActivityData = .{};
    for (ctx.assets.tables.life_point_challenge.items) |row| {
        if (row.ActivityId != ctx.activity_id) continue;
        const open_seconds = begin + @as(i64, @max(row.OpenDay, 0)) * day_seconds;
        var pre_done = true;
        for (ctx.assets.tables.life_point_group.items) |group| {
            if (group.GroupId != row.GroupId) continue;
            var found = false;
            for (group.ChallengeList) |challenge_id| {
                if (challenge_id == row.Id) {
                    found = true;
                    break;
                }
                if (isClaimed(info, ctx.activity_id, group_life_claimed, challenge_id)) continue;
                found = true;
                pre_done = false;
                break;
            }
            if (!found) pre_done = true;
            break;
        }
        try data.LifePointChallengeData.append(ctx.allocator, .{
            .ChallengeId = row.Id,
            .CanGetReward = isClaimed(info, ctx.activity_id, group_life_claimed, row.Id),
            .OpenTime = open_seconds * 1000,
            .RewardId = row.RewardId,
            .EntityConfigId = row.EntityConfigId,
            .IsPreChallengeState = pre_done,
        });
    }
    return data;
}

pub fn buildFunPlayData(ctx: BuildContext) !pb.ActivityFunPlayData {
    const info = loadInfo(ctx.fs, ctx.allocator, ctx.player_id);
    const begin = ctx.now - day_seconds;
    var data: pb.ActivityFunPlayData = .{};
    for (ctx.assets.tables.fun_play_activity_challenge.items) |row| {
        if (row.ActivityId != ctx.activity_id) continue;
        const unlock_seconds = begin + @as(i64, @max(row.OpenDay, 0)) * day_seconds;
        const status_value = @as(i32, @intCast(@max(getValue(info, ctx.activity_id, group_funplay_status, row.Id), 0)));
        const status: pb.FunPlayChallengeRewardStatus = if (status_value >= 2)
            .FunPlayRewarded
        else if (unlock_seconds <= ctx.now)
            .FunPlayCanReward
        else
            .FunPlayCanNoReward;
        const finish_ms = getValue(info, ctx.activity_id, group_funplay_finish, row.Id);
        try data.ActivityFunPlayChallengeData.append(ctx.allocator, .{
            .ChallengeId = row.Id,
            .UnlockTime = unlock_seconds * 1000,
            .RewardStatus = status,
            .FinishTime = if (status == .FunPlayRewarded) finish_ms else 0,
        });
    }
    return data;
}

pub fn teamParkourTaskTarget(reward_id: i32) i32 {
    if (reward_id >= 1 and reward_id <= 24) {
        const pos = @mod(reward_id - 1, 4) + 1;
        return switch (pos) {
            1 => 2000,
            2 => 3000,
            3 => 5000,
            else => if (reward_id >= 21) 120 else 90,
        };
    }
    if (reward_id >= 25 and reward_id <= 27) {
        return (@as(i32, reward_id - 25) + 1) * 3;
    }
    if (reward_id >= 28 and reward_id <= 30) {
        return reward_id - 27;
    }
    return 0;
}

pub fn buildTeamParkourData(ctx: BuildContext) !pb.SolarisSpeedActivity {
    const info = loadInfo(ctx.fs, ctx.allocator, ctx.player_id);
    var data: pb.SolarisSpeedActivity = .{};
    for (ctx.assets.tables.team_par_k_our_cfg.items) |row| {
        if (row.ActivityId != ctx.activity_id) continue;
        const score = @as(i32, @intCast(@max(getValue(info, ctx.activity_id, group_team_score, row.Id), 0)));
        const lap_time = @as(i32, @intCast(@max(getValue(info, ctx.activity_id, group_team_time, row.Id), 0)));
        const rank = @as(i32, @intCast(@max(getValue(info, ctx.activity_id, group_team_rank, row.Id), 0)));
        try data.SolarSpeedContext.append(ctx.allocator, .{
            .LevelId = row.Id,
            .Score = score,
            .Ranking = rank,
            .StartTime = 0,
            .LapRecord = lap_time,
        });
    }
    var tasks: std.ArrayList(pb.ActivityTask) = .empty;
    for (ctx.assets.tables.team_par_k_our_reward.items) |row| {
        if (row.ActivityId != ctx.activity_id) continue;
        const claimed = isClaimed(info, ctx.activity_id, group_team_claimed, row.Id);
        const target = @max(teamParkourTaskTarget(row.Id), 1);
        const state: pb.ActivityTaskState = if (claimed) .ActivityTaskTaken else .ActivityTaskFinish;
        try tasks.append(ctx.allocator, .{
            .Id = row.Id,
            .Current = if (claimed) target else target,
            .Target = target,
            .Status = state,
        });
    }
    data.ActivityTaskDatas = .{ .ActivityTasks = tasks };
    return data;
}

pub fn buildKujiData(ctx: BuildContext) !pb.ActivityPrizeDrawingData {
    const activity_row = ctx.assets.tables.kuji_activity.getDataById(ctx.activity_id);
    const info = loadInfo(ctx.fs, ctx.allocator, ctx.player_id);
    var data: pb.ActivityPrizeDrawingData = .{
        .ActivityId = ctx.activity_id,
        .KujiId = 1,
        .QuestTotalCount = 0,
        .QuestFinishedCount = 0,
    };
    if (activity_row) |row| {
        data.CostItemId = row.CostItemId;
        data.CostItemCount = row.CostItemCount;
    }
    for (ctx.assets.tables.kuji_awards_group.items) |row| {
        var current = @as(i32, @intCast(@max(getValue(info, ctx.activity_id, group_kuji_group, row.Id), 0)));
        if (current > row.Amount) current = row.Amount;
        var group: pb.AwardGroupData = .{
            .GroupId = row.Id,
            .GroupRank = row.Rank,
            .CurrentAmount = current,
            .AllAmount = row.Amount,
        };
        if (row.RewardId > 0) {
            if (ctx.assets.tables.drop_package.getDataById(row.RewardId)) |pkg| {
                var it = pkg.DropPreview.map.iterator();
                while (it.next()) |entry| {
                    try group.RewardItems.append(ctx.allocator, .{
                        .key = entry.key_ptr.*,
                        .value = entry.value_ptr.*,
                    });
                }
            }
        }
        try data.AwardGroups.append(ctx.allocator, group);
    }
    var quest_total: i32 = 0;
    for (ctx.assets.tables.kuji_quest.items) |row| {
        if (row.KujiId != data.KujiId) continue;
        quest_total += 1;
        if (data.QuestId == 0 and row.CoinQuestId > 0) data.QuestId = row.CoinQuestId;
    }
    data.QuestTotalCount = quest_total;
    return data;
}

pub fn buildGuQinData(ctx: BuildContext) !pb.QingXiaoActivityInfo {
    const info = loadInfo(ctx.fs, ctx.allocator, ctx.player_id);
    var data: pb.QingXiaoActivityInfo = .{};
    for (ctx.assets.tables.gu_qin_activity_task.items) |row| {
        if (row.ActivityId != ctx.activity_id) continue;
        const claimed = isClaimed(info, ctx.activity_id, group_guqin_claimed, row.Id);
        const state: pb.ConditionTaskState = if (claimed) .ConditionTaskTaken else .ConditionTaskFinish;
        try data.ConditionTasks.append(ctx.allocator, .{
            .Id = row.Id,
            .Current = 1,
            .Target = 1,
            .Status = state,
        });
    }
    return data;
}

fn advChapterTakenCount(assets: *const Assets, info: ActivityProgressInfo, activity_id: i32, chapter_id: i32) i32 {
    var count: i32 = 0;
    for (assets.tables.adventure_task_v2.items) |row| {
        if (row.ActivityId != activity_id or row.ChapterId != chapter_id) continue;
        if (isClaimed(info, activity_id, group_adv_task_claimed, row.Id)) count += 1;
    }
    return count;
}

fn buildAdventureChapters(
    allocator: std.mem.Allocator,
    assets: *const Assets,
    info: ActivityProgressInfo,
    activity_id: i32,
) !std.ArrayList(pb.NewbieAdventureV2ChapterPb) {
    var chapters: std.ArrayList(pb.NewbieAdventureV2ChapterPb) = .empty;
    for (assets.tables.adventure_task_chapter_v2.items) |chapter_row| {
        if (chapter_row.ActivityId != activity_id) continue;
        var chapter: pb.NewbieAdventureV2ChapterPb = .{
            .Id = chapter_row.Id,
            .RewardRoleId = getValue(info, activity_id, group_adv_chapter_role, chapter_row.Id) > 0,
            .RewardedRoleId = @as(i32, @intCast(@max(getValue(info, activity_id, group_adv_chapter_role, chapter_row.Id), 0))),
            .RewardDrop = isClaimed(info, activity_id, group_adv_chapter_drop, chapter_row.Id),
        };
        for (assets.tables.adventure_task_v2.items) |task_row| {
            if (task_row.ActivityId != activity_id or task_row.ChapterId != chapter_row.Id) continue;
            const claimed = isClaimed(info, activity_id, group_adv_task_claimed, task_row.Id);
            const state: pb.ConditionTaskState = if (claimed) .ConditionTaskTaken else .ConditionTaskFinish;
            try chapter.Task.append(allocator, .{
                .Id = task_row.Id,
                .Current = 1,
                .Target = 1,
                .Status = state,
            });
        }
        try chapters.append(allocator, chapter);
    }
    return chapters;
}

pub fn buildNewbieAdventureData(ctx: BuildContext) !pb.NewbieAdventureV2Pb {
    const info = loadInfo(ctx.fs, ctx.allocator, ctx.player_id);
    const chapters = try buildAdventureChapters(ctx.allocator, ctx.assets, info, ctx.activity_id);
    return .{ .Chapter = chapters };
}

pub fn refreshAdventureChapters(
    allocator: std.mem.Allocator,
    assets: *const Assets,
    fs: *FileSystem,
    player_id: i32,
    activity_id: i32,
) !std.ArrayList(pb.NewbieAdventureV2ChapterPb) {
    const info = loadInfo(fs, allocator, player_id);
    return try buildAdventureChapters(allocator, assets, info, activity_id);
}

pub fn buildDoubleInstRewardData(
    ctx: BuildContext,
    activity_id: i32,
) pb.DoubleInstActivityReward {
    const info = loadInfo(ctx.fs, ctx.allocator, ctx.player_id);
    return .{
        .GetDoubleInstRwdCount = @intCast(@max(getValue(info, activity_id, group_double_used, activity_id), 0)),
    };
}

// ===== claim handlers / actions =====

pub fn claimActivityLinkage(ctx: Ctx, activity_id: i32, tab_id: i32) !pb.ErrorCode {
    if (activity_id <= 0 or ctx.assets.tables.activity.getDataById(activity_id) == null) {
        return .ActivityLinkageActivityIdConfErr;
    }
    const row = ctx.assets.tables.activity_linkage.getDataById(tab_id) orelse return .ActivityLinkageRewardErr;
    if (row.ActivityId != activity_id) return .ActivityLinkageActivityIdConfErr;
    if (!row.Show) return .ActivityLinkageConfErr;
    var info = loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    if (isClaimed(info, activity_id, group_linkage_claim, tab_id)) return .ActivityLinkageRewardStatusErr;
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, group_linkage_claim, tab_id, 1);
    var items: std.ArrayList(activity_reward.ItemGrant) = .empty;
    var it = row.Reward.map.iterator();
    while (it.next()) |entry| {
        if (entry.key_ptr.* <= 0 or entry.value_ptr.* <= 0) continue;
        try items.append(ctx.alloc.arena, .{ .id = entry.key_ptr.*, .count = entry.value_ptr.* });
    }
    const save = activity_progress.prepareSave(ctx.alloc.arena, ctx.player_id, info) catch return .InternalError;
    _ = activity_reward.grantItemsWithSaves(ctx.reward(), items.items, &.{save}) catch |err| {
        log.err("failed to grant linkage tab {d} reward: {t}", .{ tab_id, err });
        return .InternalError;
    };
    return .Success;
}

pub fn claimSkinReward(ctx: Ctx, activity_id: i32, config_id: i32) !pb.ErrorCode {
    const row = ctx.assets.tables.skin_reward_activity_reward.getDataById(config_id) orelse {
        return .ErrSkinRewardNotFound;
    };
    if (row.ActivityId != activity_id) return .ErrSkinRewardNotFound;
    var info = loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    if (isClaimed(info, activity_id, group_skin_claim, config_id)) return .ErrSkinRewardState;
    const cond = ctx.conditionCtx();
    var ready = row.ConditionGroup == 0 and row.TargetQuestID == 0;
    if (!ready and row.ConditionGroup > 0) ready = condition_eval.evaluateGroup(cond, row.ConditionGroup);
    if (!ready) ready = questFinished(ctx.quest_comp, ctx.side_quest_comp, row.TargetQuestID);
    if (!ready) return .ErrSkinRewardState;

    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, group_skin_claim, config_id, 1);
    if (!saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .InternalError;

    const notify: pb.SkinRewardInfoUpdateNotify = .{
        .RewardInfo = .{ .ConfigId = config_id, .State = pb.SkinRewardActivityRewardState.TaskRewarded },
    };
    ctx.conn.push(ctx.alloc.gpa, ctx.io, notify) catch |err| {
        log.warn("failed to push skin reward state notify: {t}", .{err});
    };
    return .Success;
}

fn preheatNodeUnlock(ctx: Ctx, row: Assets.DataTables.PreheatSignRe, now: i64) i64 {
    const open_day = openDayForQuest(ctx.assets, row.ActivityId, row.QuestId, @max(row.Id - 1, 0));
    return (now - day_seconds) + @as(i64, open_day) * day_seconds;
}

pub fn queryPreheatSign(ctx: Ctx, node_id: i32) !PreSignResult {
    const row = ctx.assets.tables.preheat_sign_re.getDataById(node_id) orelse {
        return .{ .code = .PreheatSignNodeNoConfig, .survey = null };
    };
    const now = nowSeconds(ctx.io);
    if (preheatNodeUnlock(ctx, row, now) > now) {
        return .{ .code = .PreheatSignNodeNoUnlock, .survey = null };
    }
    const info = loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    const choice = getValue(info, row.ActivityId, group_preheat_choice, node_id);
    const survey: pb.PreheatSignSurveyInfo = .{
        .SupportNum = if (choice == 1) 1 else 0,
        .OpposeNum = if (choice == 2) 1 else 0,
        .AnswerStatus = choice != 0,
    };
    return .{ .code = .Success, .survey = survey };
}

pub fn claimPreheatSign(ctx: Ctx, node_id: i32, choice: bool) !PreSignResult {
    const row = ctx.assets.tables.preheat_sign_re.getDataById(node_id) orelse {
        return .{ .code = .PreheatSignNodeNoConfig, .survey = null };
    };
    if (row.DropId <= 0) return .{ .code = .PreheatSignNodeNoRewardStatus, .survey = null };
    const now = nowSeconds(ctx.io);
    if (preheatNodeUnlock(ctx, row, now) > now) {
        return .{ .code = .PreheatSignNodeNoUnlock, .survey = null };
    }
    var info = loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    if (isClaimed(info, row.ActivityId, group_preheat_claimed, node_id)) {
        return .{ .code = .PreheatSignNodeNoRewardStatus, .survey = null };
    }
    if (row.PreSignId > 0 and !isClaimed(info, row.ActivityId, group_preheat_claimed, row.PreSignId)) {
        return .{ .code = .PreheatSignNodeNoUnlock, .survey = null };
    }
    const choice_value: i64 = if (choice) 2 else 1;
    info = try activity_progress.set(ctx.alloc.arena, info, row.ActivityId, group_preheat_choice, node_id, choice_value);
    info = try activity_progress.set(ctx.alloc.arena, info, row.ActivityId, group_preheat_claimed, node_id, 1);
    const save = activity_progress.prepareSave(ctx.alloc.arena, ctx.player_id, info) catch {
        return .{ .code = .InternalError, .survey = null };
    };
    _ = activity_reward.grantDropWithSaves(ctx.reward(), row.DropId, &.{save}) catch |err| {
        log.err("failed to grant preheat sign reward {d}: {t}", .{ row.DropId, err });
        return .{ .code = .InternalError, .survey = null };
    };
    const survey: pb.PreheatSignSurveyInfo = .{
        .SupportNum = if (choice_value == 1) 1 else 0,
        .OpposeNum = if (choice_value == 2) 1 else 0,
        .AnswerStatus = true,
    };
    return .{ .code = .Success, .survey = survey };
}

fn feiXueReady(
    ctx: Ctx,
    info: ActivityProgressInfo,
    row: Assets.DataTables.FeiXuePreheat,
    now: i64,
) bool {
    for (ctx.assets.tables.fei_xue_preheat.items) |other| {
        if (other.ActivityId != row.ActivityId or other.Id >= row.Id) continue;
        if (!isClaimed(info, row.ActivityId, group_feixue_claimed, other.Id)) return false;
    }
    const open_day = openDayForQuest(ctx.assets, row.ActivityId, row.QuestId, 0);
    return (now - day_seconds) + @as(i64, open_day) * day_seconds <= now;
}

pub fn claimFeiXue(ctx: Ctx, activity_id: i32, task_ids: []const i32) !pb.ErrorCode {
    if (activity_id <= 0 or task_ids.len == 0) return .FeiXuePreheatNoConfig;
    if (ctx.assets.tables.activity.getDataById(activity_id) == null) return .FeiXuePreheatNoConfig;
    const now = nowSeconds(ctx.io);
    var info = loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    var rows: std.ArrayList(Assets.DataTables.FeiXuePreheat) = .empty;
    for (task_ids) |task_id| {
        const row = ctx.assets.tables.fei_xue_preheat.getDataById(task_id) orelse return .FeiXuePreheatNoConfig;
        if (row.ActivityId != activity_id) return .FeiXuePreheatNoConfig;
        for (rows.items) |existing| {
            if (existing.Id == task_id) return .FeiXuePreheatRewardRepeat;
        }
        if (isClaimed(info, activity_id, group_feixue_claimed, task_id)) return .FeiXuePreheatRewarded;
        if (!feiXueReady(ctx, info, row, now)) return .FeiXuePreheatNoFinish;
        try rows.append(ctx.alloc.arena, row);
    }
    for (rows.items) |row| {
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, group_feixue_claimed, row.Id, 1);
    }
    var drop_ids: std.ArrayList(i32) = .empty;
    var infos: std.ArrayList(pb.FeiXuePreheatInfo) = .empty;
    for (rows.items) |row| {
        if (row.DropId > 0) try drop_ids.append(ctx.alloc.arena, row.DropId);
        try infos.append(ctx.alloc.arena, .{ .Id = row.Id, .State = 3, .QuestUnlockTime = 0 });
    }
    const save = activity_progress.prepareSave(ctx.alloc.arena, ctx.player_id, info) catch return .InternalError;
    _ = activity_reward.grantDropsWithSaves(ctx.reward(), drop_ids.items, &.{save}) catch |err| {
        log.err("failed to grant feixue rewards: {t}", .{err});
        return .InternalError;
    };
    ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.FeiXuePreheatInfoUpdateNotify{ .FeiXuePreheatInfos = infos }) catch |err| {
        log.warn("failed to push feixue update notify: {t}", .{err});
    };
    return .Success;
}

pub fn handleBeginnerBook(ctx: Ctx, target_ids: []const i32) !std.ArrayList(pb.ActPb_eBs) {
    const cond = ctx.conditionCtx();
    var infos: std.ArrayList(pb.ActPb_eBs) = .empty;
    for (target_ids) |target_id| {
        const row = ctx.assets.tables.world_new_journey.getDataById(target_id) orelse continue;
        const unlocked = row.ConditionId == 0 or condition_eval.evaluateCondition(cond, row.ConditionId, 0);
        try infos.append(ctx.alloc.arena, .{
            .F1 = row.Id,
            .F2 = unlocked,
            .F3 = unlocked,
        });
    }
    return infos;
}

pub fn unlockNewbieAdventureChapter(ctx: Ctx, activity_id: i32, chapter_id: i32) bool {
    if (chapter_id <= 1) return true;
    const prev = ctx.assets.tables.adventure_task_chapter_v2.getDataById(chapter_id - 1) orelse return false;
    if (prev.ActivityId != activity_id) return false;
    const info = loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    const taken = advChapterTakenCount(ctx.assets, info, activity_id, prev.Id);
    const need = @max(prev.RewardUnlockCount, prev.LevelUnlockCount);
    if (need <= 0) return true;
    return taken >= need;
}

pub fn claimNewbieAdventureChapter(
    ctx: Ctx,
    activity_id: i32,
    chapter_id: i32,
) !pb.ErrorCode {
    if (activity_id <= 0 or ctx.assets.tables.activity.getDataById(activity_id) == null) return .RequestParamError;
    const row = ctx.assets.tables.adventure_task_chapter_v2.getDataById(chapter_id) orelse return .RequestParamError;
    if (row.ActivityId != activity_id) return .RequestParamError;
    var info = loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    if (isClaimed(info, activity_id, group_adv_chapter_drop, chapter_id)) return .RequestParamError;
    if (!unlockNewbieAdventureChapter(ctx, activity_id, chapter_id)) return .RequestParamError;
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, group_adv_chapter_drop, chapter_id, 1);
    const claim_save = try activity_progress.prepareSave(ctx.alloc.arena, ctx.player_id, info);
    _ = activity_reward.grantDropWithSaves(ctx.reward(), row.DropId, &.{claim_save}) catch |err| {
        log_capture.err(.simple_activity2, "failed to commit adventure chapter {d} reward: {t}", .{ chapter_id, err });
        return .InternalError;
    };
    return .Success;
}

pub fn selectNewbieAdventureRole(
    ctx: Ctx,
    activity_id: i32,
    chapter_id: i32,
    role_id: i32,
) !pb.ErrorCode {
    if (activity_id <= 0 or ctx.assets.tables.activity.getDataById(activity_id) == null) return .RequestParamError;
    var found = false;
    var target_chapter_id = chapter_id;
    for (ctx.assets.tables.adventure_task_chapter_v2.items) |row| {
        if (row.ActivityId != activity_id) continue;
        if (chapter_id > 0 and row.Id != chapter_id) continue;
        for (row.Roles) |allowed| {
            if (allowed == role_id) {
                found = true;
                target_chapter_id = row.Id;
                break;
            }
        }
        if (found) break;
    }
    if (!found or role_id <= 0) return .RequestParamError;
    var info = loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    if (isClaimed(info, activity_id, group_adv_chapter_role, target_chapter_id)) return .RequestParamError;
    if (!unlockNewbieAdventureChapter(ctx, activity_id, target_chapter_id)) return .RequestParamError;
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, group_adv_chapter_role, target_chapter_id, role_id);
    const claim_save = try activity_progress.prepareSave(ctx.alloc.arena, ctx.player_id, info);
    _ = activity_reward.grantItemsWithSaves(ctx.reward(), &.{.{ .id = role_id, .count = 1 }}, &.{claim_save}) catch |err| {
        log_capture.err(.simple_activity2, "failed to commit adventure role {d}: {t}", .{ role_id, err });
        return .InternalError;
    };
    return .Success;
}

pub fn claimNewbieAdventureTasks(
    ctx: Ctx,
    activity_id: i32,
    task_ids: []const i32,
) !pb.ErrorCode {
    if (activity_id <= 0 or task_ids.len == 0) return .RequestParamError;
    if (ctx.assets.tables.activity.getDataById(activity_id) == null) return .RequestParamError;
    var info = loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    var rows: std.ArrayList(Assets.DataTables.AdventureTaskV2) = .empty;
    for (task_ids) |task_id| {
        const row = ctx.assets.tables.adventure_task_v2.getDataById(task_id) orelse return .RequestParamError;
        if (row.ActivityId != activity_id) return .RequestParamError;
        for (rows.items) |existing| {
            if (existing.Id == task_id) return .RequestParamError;
        }
        if (isClaimed(info, activity_id, group_adv_task_claimed, task_id)) return .RequestParamError;
        try rows.append(ctx.alloc.arena, row);
    }
    for (rows.items) |row| {
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, group_adv_task_claimed, row.Id, 1);
    }
    const claim_save = try activity_progress.prepareSave(ctx.alloc.arena, ctx.player_id, info);
    var drops: std.ArrayList(i32) = .empty;
    for (rows.items) |row| try drops.append(ctx.alloc.arena, row.DropId);
    _ = activity_reward.grantDropsWithSaves(ctx.reward(), drops.items, &.{claim_save}) catch |err| {
        log_capture.err(.simple_activity2, "failed to commit adventure task rewards: {t}", .{err});
        return .InternalError;
    };
    return .Success;
}

pub fn switchNewbieCarnivalRole(ctx: Ctx, activity_id: i32, role_id: i32) !pb.ErrorCode {
    const param = ctx.assets.tables.newbie_carnival_param.getDataById(activity_id) orelse {
        return .NewbieCarnivalParamNoConf;
    };
    if (role_id <= 0) return .NewbieCarnivalNoRoleId;
    var allowed = false;
    for (param.Roles) |id| {
        if (id == role_id) {
            allowed = true;
            break;
        }
    }
    if (!allowed) return .NewbieCarnivalNoRoleId;
    var info = loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, group_carnival_role, activity_id, role_id);
    if (!saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .InternalError;
    return .Success;
}

pub fn claimNewbieCarnivalTask(ctx: Ctx, activity_id: i32, task_id: i32) !pb.ErrorCode {
    const param = ctx.assets.tables.newbie_carnival_param.getDataById(activity_id) orelse {
        return .NewbieCarnivalParamNoConf;
    };
    const row = ctx.assets.tables.newbie_carnival_task.getDataById(task_id) orelse {
        return .NewbieCarnivalTaskNoConf;
    };
    if (row.ActivityId != activity_id) return .NewbieCarnivalTaskNoConf;
    var info = loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    if (isClaimed(info, activity_id, group_carnival_task, task_id)) return .NewbieCarnivalTaskTaken;
    const chosen = @as(i32, @intCast(@max(getValue(info, activity_id, group_carnival_role, activity_id), 0)));
    const is_role_task = row.TaskType == 0 or row.TaskId == 35;
    var role_ok = true;
    if (is_role_task) {
        role_ok = false;
        for (param.Roles) |id| {
            if (id == chosen) {
                role_ok = true;
                break;
            }
        }
    }
    if (!role_ok) return .NewbieCarnivalTaskRunning;
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, group_carnival_task, task_id, 1);
    const save = activity_progress.prepareSave(ctx.alloc.arena, ctx.player_id, info) catch return .InternalError;
    if (is_role_task and chosen > 0) {
        _ = activity_reward.grantItemsWithSaves(ctx.reward(), &.{.{ .id = chosen, .count = 1 }}, &.{save}) catch |err| {
            log.err("failed to grant carnival role {d}: {t}", .{ chosen, err });
            return .InternalError;
        };
    } else {
        _ = activity_reward.grantDropWithSaves(ctx.reward(), if (row.TaskReward > 0) row.TaskReward else 0, &.{save}) catch |err| {
            log.err("failed to grant carnival task {d} reward {d}: {t}", .{ task_id, row.TaskReward, err });
            return .InternalError;
        };
    }
    return .Success;
}

fn findSupportTaskForGroup(assets: *const Assets, group_id: i32) ?Assets.DataTables.NewPlayerSupportTask {
    for (assets.tables.new_player_support_task.items) |row| {
        if (row.TrialRoleGroupId == group_id and row.ActivityId > 0) return row;
    }
    return null;
}

pub fn claimNewPlayerSupportTasks(
    ctx: Ctx,
    task_ids: []const i32,
) !SupportTaskClaimResult {
    var out: std.ArrayList(i32) = .empty;
    if (task_ids.len == 0) return .{ .code = .NewPlayerSupportTaskParamLimit, .trial_role_ids = out };
    var activity_id: i32 = 0;
    var info = loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    var rows: std.ArrayList(Assets.DataTables.NewPlayerSupportTask) = .empty;
    for (task_ids) |task_id| {
        const row = ctx.assets.tables.new_player_support_task.getDataById(task_id) orelse {
            return .{ .code = .NewPlayerSupportTaskConfNotExist, .trial_role_ids = out };
        };
        if (activity_id == 0) activity_id = row.ActivityId;
        if (row.ActivityId != activity_id) {
            return .{ .code = .NewPlayerSupportTaskConfNotExist, .trial_role_ids = out };
        }
        for (rows.items) |existing| {
            if (existing.Id == task_id) return .{ .code = .NewPlayerSupportTaskParamRepeat, .trial_role_ids = out };
        }
        if (isClaimed(info, activity_id, group_support_task, task_id)) {
            return .{ .code = .NewPlayerSupportTaskRewardIndex, .trial_role_ids = out };
        }
        const bctx: BuildContext = .{
            .allocator = ctx.alloc.arena,
            .assets = ctx.assets,
            .fs = ctx.fs,
            .player_id = ctx.player_id,
            .activity_id = activity_id,
            .now = nowSeconds(ctx.io),
            .basic_comp = ctx.basic_comp,
            .inventory_comp = ctx.inventory_comp,
            .quest_comp = ctx.quest_comp,
            .side_quest_comp = ctx.side_quest_comp,
            .echo_comp = ctx.echo_comp,
        };
        if (!supportTaskSatisfied(bctx, row)) {
            return .{ .code = .NewPlayerSupportTaskNotFinish, .trial_role_ids = out };
        }
        try rows.append(ctx.alloc.arena, row);
    }
    for (rows.items) |row| {
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, group_support_task, row.Id, 1);
        if (row.TrialRoleGroupId > 0) {
            const bctx: BuildContext = .{
                .allocator = ctx.alloc.arena,
                .assets = ctx.assets,
                .fs = ctx.fs,
                .player_id = ctx.player_id,
                .activity_id = activity_id,
                .now = nowSeconds(ctx.io),
                .basic_comp = ctx.basic_comp,
                .inventory_comp = ctx.inventory_comp,
                .quest_comp = ctx.quest_comp,
                .side_quest_comp = ctx.side_quest_comp,
                .echo_comp = ctx.echo_comp,
            };
            const member_opt = activeTrialRole(bctx, info, row.TrialRoleGroupId) orelse
                trialRoleMinMember(ctx.assets, row.TrialRoleGroupId, 0, 0);
            if (member_opt) |member| {
                info = try activity_progress.set(
                    ctx.alloc.arena,
                    info,
                    activity_id,
                    group_trial_active,
                    row.TrialRoleGroupId,
                    member.Id,
                );
                try out.append(ctx.alloc.arena, member.Id);
            }
        }
    }
    var drop_ids: std.ArrayList(i32) = .empty;
    for (rows.items) |row| {
        if (row.NormalDropId > 0) try drop_ids.append(ctx.alloc.arena, row.NormalDropId);
    }
    const save = activity_progress.prepareSave(ctx.alloc.arena, ctx.player_id, info) catch {
        return .{ .code = .InternalError, .trial_role_ids = out };
    };
    _ = activity_reward.grantDropsWithSaves(ctx.reward(), drop_ids.items, &.{save}) catch |err| {
        log.err("failed to grant support task rewards: {t}", .{err});
        return .{ .code = .InternalError, .trial_role_ids = out };
    };
    return .{ .code = .Success, .trial_role_ids = out };
}

fn supportGroupUnlocked(ctx: Ctx, activity_id: i32, group_id: i32) bool {
    const info = loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    for (ctx.assets.tables.new_player_support_task.items) |row| {
        if (row.ActivityId != activity_id or row.TrialRoleGroupId != group_id) continue;
        if (isClaimed(info, activity_id, group_support_task, row.Id)) return true;
    }
    return false;
}

fn v2GroupUnlockedAtRuntime(ctx: Ctx, row: Assets.DataTables.NewPlayerSupV2Trial) bool {
    const cond = ctx.conditionCtx();
    if (row.ConditionGroup > 0 and ctx.assets.tables.condition_group.getDataById(row.ConditionGroup) != null) {
        return condition_eval.evaluateGroup(cond, row.ConditionGroup);
    }
    return ctx.basic_comp.info.attributes.origin_world_level >= @max(row.Id, 1);
}

fn supportTrialActivityId(ctx: Ctx, group_id: i32, v2: bool) i32 {
    if (!v2) {
        if (findSupportTaskForGroup(ctx.assets, group_id)) |row| return row.ActivityId;
        return 0;
    }
    for (ctx.assets.tables.new_player_sup_v2_trial.items) |row| {
        if (row.TrialRoleGroupId == group_id) return row.ActivityId;
    }
    return 0;
}

fn trialNextMember(
    assets: *const Assets,
    current: Assets.DataTables.TrialRoleInfo,
    origin_world_level: i32,
) ?Assets.DataTables.TrialRoleInfo {
    var best: ?Assets.DataTables.TrialRoleInfo = null;
    for (assets.tables.trial_role_info.items) |row| {
        if (row.GroupId != current.GroupId) continue;
        if (row.WorldLevel <= current.WorldLevel) continue;
        if (row.WorldLevel > origin_world_level) continue;
        if (best) |b| {
            if (row.WorldLevel < b.WorldLevel or (row.WorldLevel == b.WorldLevel and row.Id < b.Id)) best = row;
        } else best = row;
    }
    return best;
}

pub fn supportSetTrialRole(
    ctx: Ctx,
    trial_role_id: i32,
) !TrialRoleSetResult {
    const row = ctx.assets.tables.trial_role_info.getDataById(trial_role_id) orelse {
        return .{ .code = .NewPlayerSupportNotFindTrialRole, .role_info = null };
    };
    var activity_id = supportTrialActivityId(ctx, row.GroupId, false);
    var unlocked = false;
    if (activity_id > 0) {
        unlocked = supportGroupUnlocked(ctx, activity_id, row.GroupId);
    }
    if (!unlocked) {
        activity_id = supportTrialActivityId(ctx, row.GroupId, true);
        if (activity_id > 0) {
            for (ctx.assets.tables.new_player_sup_v2_trial.items) |v2row| {
                if (v2row.ActivityId == activity_id and v2row.TrialRoleGroupId == row.GroupId) {
                    unlocked = v2GroupUnlockedAtRuntime(ctx, v2row);
                    break;
                }
            }
        }
    }
    if (activity_id <= 0 or !unlocked) {
        return .{ .code = .NewPlayerSupportTrialRoleLock, .role_info = null };
    }
    const now = nowSeconds(ctx.io);
    const info = loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    const active_opt = activeTrialRole(.{
        .allocator = ctx.alloc.arena,
        .assets = ctx.assets,
        .fs = ctx.fs,
        .player_id = ctx.player_id,
        .activity_id = activity_id,
        .now = now,
        .basic_comp = ctx.basic_comp,
        .inventory_comp = ctx.inventory_comp,
        .quest_comp = ctx.quest_comp,
        .side_quest_comp = ctx.side_quest_comp,
        .echo_comp = ctx.echo_comp,
    }, info, row.GroupId);
    if (active_opt) |active| {
        if (active.WorldLevel > row.WorldLevel) return .{ .code = .NewPlayerSupportRoleLock, .role_info = null };
    }
    var next = info;
    next = try activity_progress.set(ctx.alloc.arena, next, activity_id, group_support_cur_role, activity_id, trial_role_id);
    if (!saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, next)) {
        return .{ .code = .InternalError, .role_info = null };
    }
    return .{ .code = .Success, .role_info = try buildTrialRoleInfo(ctx.alloc.arena, row) };
}

pub fn supportTrialRoleLvUp(
    ctx: Ctx,
    trial_role_id: i32,
) !TrialRoleLvUpResult {
    const row = ctx.assets.tables.trial_role_info.getDataById(trial_role_id) orelse {
        return .{ .code = .NewPlayerSupportNotFindTrialRole, .trial_role_id = 0, .role_info = null };
    };
    var activity_id = supportTrialActivityId(ctx, row.GroupId, false);
    var used_v2 = false;
    if (activity_id == 0) {
        activity_id = supportTrialActivityId(ctx, row.GroupId, true);
        used_v2 = activity_id > 0;
    }
    if (activity_id <= 0) {
        return .{ .code = .NewPlayerSupportNotFindTrialRole, .trial_role_id = 0, .role_info = null };
    }
    var unlocked = false;
    if (!used_v2) {
        unlocked = supportGroupUnlocked(ctx, activity_id, row.GroupId);
    } else {
        for (ctx.assets.tables.new_player_sup_v2_trial.items) |v2row| {
            if (v2row.ActivityId == activity_id and v2row.TrialRoleGroupId == row.GroupId) {
                unlocked = v2GroupUnlockedAtRuntime(ctx, v2row);
                break;
            }
        }
    }
    if (!unlocked) {
        return .{ .code = .NewPlayerSupportTrialRoleLock, .trial_role_id = 0, .role_info = null };
    }
    const origin = ctx.basic_comp.info.attributes.origin_world_level;
    const next = trialNextMember(ctx.assets, row, origin) orelse {
        return .{ .code = .NewPlayerSupportWorldLvErr, .trial_role_id = trial_role_id, .role_info = null };
    };
    var info = loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, group_trial_active, row.GroupId, next.Id);
    const cur = getValue(info, activity_id, group_support_cur_role, activity_id);
    if (cur == row.Id) {
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, group_support_cur_role, activity_id, next.Id);
    }
    if (!saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) {
        return .{ .code = .InternalError, .trial_role_id = 0, .role_info = null };
    }
    return .{
        .code = .Success,
        .trial_role_id = next.Id,
        .role_info = try buildTrialRoleInfo(ctx.alloc.arena, next),
    };
}

pub fn claimCoopRoleReward(ctx: Ctx, level_id: i32) !pb.ErrorCode {
    const row = ctx.assets.tables.coop_role_level.getDataById(level_id) orelse return .CoopRoleRewardErr;
    if (ctx.assets.tables.activity.getDataById(row.ActivityId) == null) return .CoopRoleDataErr;
    var info = loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    if (isClaimed(info, row.ActivityId, group_coop_claimed_level, level_id)) return .CoopRoleRewardErr;
    const max_level = maxCoopLevelForRole(ctx.assets, row.ActivityId, row.CoopRoleId);
    if (max_level < row.CoopLevel) return .CoopRoleNoUnLock;
    info = try activity_progress.set(ctx.alloc.arena, info, row.ActivityId, group_coop_claimed_level, level_id, 1);
    const save = activity_progress.prepareSave(ctx.alloc.arena, ctx.player_id, info) catch return .InternalError;
    _ = activity_reward.grantDropWithSaves(ctx.reward(), if (row.Reward > 0) row.Reward else 0, &.{save}) catch |err| {
        log.err("failed to grant coop role level {d} reward: {t}", .{ level_id, err });
        return .InternalError;
    };
    return .Success;
}

fn coopTotalLevel(ctx: Ctx, activity_id: i32) i32 {
    var total: i32 = 0;
    for (ctx.assets.tables.coop_role.items) |role| {
        if (!role.Show) continue;
        total += maxCoopLevelForRole(ctx.assets, activity_id, role.Id);
    }
    return total;
}

pub fn claimCoopSpReward(ctx: Ctx, reward_ids: []const i32) !pb.ErrorCode {
    if (reward_ids.len == 0) return .CoopRoleSpRewradErr;
    var info = loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    var rows: std.ArrayList(Assets.DataTables.CoopSpReward) = .empty;
    var activity_id: i32 = 0;
    for (reward_ids) |id| {
        const row = ctx.assets.tables.coop_sp_reward.getDataById(id) orelse return .CoopRoleSpRewradErr;
        if (activity_id == 0) activity_id = row.ActivityId;
        if (row.ActivityId != activity_id) return .CoopRoleDataErr;
        for (rows.items) |existing| {
            if (existing.Id == id) return .CoopRoleSpRewradErr;
        }
        if (isClaimed(info, activity_id, group_coop_sp_claimed, id)) return .CoopRoleRewardErr;
        if (coopTotalLevel(ctx, activity_id) < row.RoleLevelSum) return .CoopRoleNoUnLock;
        try rows.append(ctx.alloc.arena, row);
    }
    for (rows.items) |row| {
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, group_coop_sp_claimed, row.Id, 1);
    }
    var drop_ids: std.ArrayList(i32) = .empty;
    for (rows.items) |row| {
        if (row.Reward > 0) try drop_ids.append(ctx.alloc.arena, row.Reward);
    }
    const save = activity_progress.prepareSave(ctx.alloc.arena, ctx.player_id, info) catch return .InternalError;
    _ = activity_reward.grantDropsWithSaves(ctx.reward(), drop_ids.items, &.{save}) catch |err| {
        log.err("failed to grant coop sp rewards: {t}", .{err});
        return .InternalError;
    };
    return .Success;
}

pub fn claimGatherReward(ctx: Ctx, activity_id: i32, id: i32) !pb.ErrorCode {
    const row = ctx.assets.tables.gather_activity.getDataById(id) orelse return .ErrGatherActivityData;
    var use_activity_id = activity_id;
    if (use_activity_id <= 0) use_activity_id = 101;
    var info = loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    if (isClaimed(info, use_activity_id, group_gather_claimed, id)) return .ErrGatherActivityData;
    info = try activity_progress.set(ctx.alloc.arena, info, use_activity_id, group_gather_claimed, id, 1);
    const save = activity_progress.prepareSave(ctx.alloc.arena, ctx.player_id, info) catch return .InternalError;
    _ = activity_reward.grantDropWithSaves(ctx.reward(), if (row.Reward > 0) row.Reward else 0, &.{save}) catch |err| {
        log.err("failed to grant gather reward {d}: {t}", .{ id, err });
        return .InternalError;
    };
    return .Success;
}

pub fn claimParkourReward(
    ctx: Ctx,
    challenge_id: i32,
    score_index: i32,
) !ParkourClaimResult {
    const map: std.ArrayList(pb.MapEntry(i32, i32)) = .empty;
    const row = ctx.assets.tables.parkour_challenge.getDataById(challenge_id) orelse {
        return .{ .code = .ErrParkourChallengeNoConf, .reward_map = map };
    };
    var index: ?usize = null;
    if (score_index >= 0 and @as(usize, @intCast(score_index)) < row.RewardList.len) {
        index = @intCast(score_index);
    } else {
        for (row.RewardList, 0..) |entry, i| {
            if (entry.Item1 == score_index) {
                index = i;
                break;
            }
        }
    }
    const idx = index orelse return .{ .code = .ErrParkourChallengeScoreNoConf, .reward_map = map };
    const reward = row.RewardList[idx];
    const info = loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    const use_activity_id: i32 = 100;
    if (isClaimed(info, use_activity_id, group_parkour_claimed, challenge_id * 100 + @as(i32, @intCast(idx)))) {
        return .{ .code = .ErrParkourChallengeTaken, .reward_map = map };
    }
    var next = info;
    next = try activity_progress.set(ctx.alloc.arena, next, use_activity_id, group_parkour_claimed, challenge_id * 100 + @as(i32, @intCast(idx)), 1);
    const save = activity_progress.prepareSave(ctx.alloc.arena, ctx.player_id, next) catch {
        return .{ .code = .InternalError, .reward_map = map };
    };
    _ = activity_reward.grantDropWithSaves(ctx.reward(), if (reward.Item2 > 0) reward.Item2 else 0, &.{save}) catch |err| {
        log.err("failed to grant parkour reward {d}: {t}", .{ reward.Item2, err });
        return .{ .code = .InternalError, .reward_map = map };
    };
    return .{ .code = .Success, .reward_map = map };
}

pub fn parkourProgress(
    ctx: Ctx,
    activity_id: i32,
    challenge_id: i32,
) struct { max_score: i32, min_time: i32, claimed: std.ArrayList(i32) } {
    const info = loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    var claimed: std.ArrayList(i32) = .empty;
    const row = ctx.assets.tables.parkour_challenge.getDataById(challenge_id);
    if (row) |r| {
        for (r.RewardList, 0..) |_, idx| {
            if (isClaimed(info, activity_id, group_parkour_claimed, challenge_id * 100 + @as(i32, @intCast(idx)))) {
                claimed.append(ctx.alloc.arena, @intCast(idx)) catch {};
            }
        }
    }
    return .{
        .max_score = @as(i32, @intCast(@max(getValue(info, activity_id, group_parkour_max_score, challenge_id), 0))),
        .min_time = @as(i32, @intCast(@max(getValue(info, activity_id, group_parkour_min_time, challenge_id), 0))),
        .claimed = claimed,
    };
}

pub fn startLifePointChallenge(ctx: Ctx, challenge_id: i32) !pb.ErrorCode {
    const row = ctx.assets.tables.life_point_challenge.getDataById(challenge_id) orelse {
        return .ErrActivityLifePointChallengeNotFound;
    };
    if (ctx.assets.tables.activity.getDataById(row.ActivityId) == null) {
        return .ErrActivityLifePointNotOpen;
    }
    const now = nowSeconds(ctx.io);
    const open_seconds = (now - day_seconds) + @as(i64, @max(row.OpenDay, 0)) * day_seconds;
    if (open_seconds > now) return .ErrActivityLifePointNotOpen;
    var info = loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    info = try activity_progress.set(ctx.alloc.arena, info, 0, group_life_current, 0, challenge_id);
    if (!saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .InternalError;
    return .Success;
}

pub fn completeLifePointChallenge(ctx: Ctx) !pb.ErrorCode {
    var info = loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    const challenge_id = @as(i32, @intCast(getValue(info, 0, group_life_current, 0)));
    if (challenge_id <= 0) return .ErrActivityLifePointChallengeNotFound;
    const row = ctx.assets.tables.life_point_challenge.getDataById(challenge_id) orelse {
        return .ErrActivityLifePointChallengeNotFound;
    };
    if (isClaimed(info, row.ActivityId, group_life_claimed, challenge_id)) return .Success;
    info = try activity_progress.set(ctx.alloc.arena, info, row.ActivityId, group_life_claimed, challenge_id, 1);
    info = try activity_progress.set(ctx.alloc.arena, info, 0, group_life_current, 0, 0);
    const save = activity_progress.prepareSave(ctx.alloc.arena, ctx.player_id, info) catch return .InternalError;
    _ = activity_reward.grantDropWithSaves(ctx.reward(), if (row.RewardId > 0) row.RewardId else 0, &.{save}) catch |err| {
        log.err("failed to grant lifepoint reward {d}: {t}", .{ row.RewardId, err });
        return .InternalError;
    };
    var list: std.ArrayList(pb.LifePointChallengeData) = .empty;
    try list.append(ctx.alloc.arena, .{
        .ChallengeId = row.Id,
        .CanGetReward = true,
        .OpenTime = 0,
        .RewardId = row.RewardId,
        .EntityConfigId = row.EntityConfigId,
        .IsPreChallengeState = true,
    });
    ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.LifePointChallengeUpdateNotify{ .Challenges = list }) catch |err| {
        log.warn("failed to push lifepoint update notify: {t}", .{err});
    };
    return .Success;
}

pub fn claimFunPlayReward(ctx: Ctx, challenge_id: i32) !pb.ErrorCode {
    const row = ctx.assets.tables.fun_play_activity_challenge.getDataById(challenge_id) orelse {
        return .FunPlayNoConfig;
    };
    if (ctx.assets.tables.activity.getDataById(row.ActivityId) == null) return .FunPlayNoConfig;
    const now = nowSeconds(ctx.io);
    const unlock_seconds = (now - day_seconds) + @as(i64, @max(row.OpenDay, 0)) * day_seconds;
    if (unlock_seconds > now) return .FunPlayDayNoOpen;
    var info = loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    const status = getValue(info, row.ActivityId, group_funplay_status, challenge_id);
    if (status >= 2) return .FunPlayHadRewarded;
    // Completion gate: each FunPlay challenge is a dungeon instance (row.InstId,
    // 9600..9620). Without a recorded clear the claim would pay for a challenge
    // the player never ran. dungeon_comp is optional on Ctx, so when it is
    // absent (a caller that cannot see clears) fall through and let the status
    // bit alone guard it rather than blocking a legitimate claim.
    if (row.InstId > 0) {
        if (ctx.dungeon_comp) |comp| {
            if (DungeonInfo.getCount(comp.info.finish_counts, row.InstId) <= 0) return .FunPlayHadRewarded;
        }
    }
    info = try activity_progress.set(ctx.alloc.arena, info, row.ActivityId, group_funplay_status, challenge_id, 2);
    const finish_ms: i64 = now * 1000;
    info = try activity_progress.set(ctx.alloc.arena, info, row.ActivityId, group_funplay_finish, challenge_id, finish_ms);
    const save = activity_progress.prepareSave(ctx.alloc.arena, ctx.player_id, info) catch return .InternalError;
    _ = activity_reward.grantDropWithSaves(ctx.reward(), if (row.RewardId > 0) row.RewardId else 0, &.{save}) catch |err| {
        log.err("failed to grant funplay reward {d}: {t}", .{ row.RewardId, err });
        return .InternalError;
    };
    var list: std.ArrayList(pb.FunPlayChallengeInfo) = .empty;
    try list.append(ctx.alloc.arena, .{
        .ChallengeId = challenge_id,
        .UnlockTime = unlock_seconds * 1000,
        .RewardStatus = pb.FunPlayChallengeRewardStatus.FunPlayRewarded,
        .FinishTime = finish_ms,
    });
    ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.FunPlayChallengeInfoUpdateNotify{ .FunPlayChallengeInfos = list }) catch |err| {
        log.warn("failed to push funplay update notify: {t}", .{err});
    };
    return .Success;
}

pub fn claimTeamParkourReward(
    ctx: Ctx,
    activity_id: i32,
    reward_id: i32,
) !TeamParkourClaimResult {
    const row = ctx.assets.tables.team_par_k_our_reward.getDataById(reward_id) orelse {
        return .{ .code = .TeamParkOurTaskCfgErr, .task = null };
    };
    if (activity_id > 0 and row.ActivityId != activity_id) {
        return .{ .code = .TeamParkOurCfgNoMatch, .task = null };
    }
    var info = loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    if (isClaimed(info, row.ActivityId, group_team_claimed, reward_id)) {
        return .{ .code = .TeamParkOurTaskTaken, .task = null };
    }
    info = try activity_progress.set(ctx.alloc.arena, info, row.ActivityId, group_team_claimed, reward_id, 1);
    const save = activity_progress.prepareSave(ctx.alloc.arena, ctx.player_id, info) catch {
        return .{ .code = .InternalError, .task = null };
    };
    _ = activity_reward.grantDropWithSaves(ctx.reward(), if (row.Reward > 0) row.Reward else 0, &.{save}) catch |err| {
        log.err("failed to grant team parkour reward {d}: {t}", .{ reward_id, err });
        return .{ .code = .InternalError, .task = null };
    };
    const target = @max(teamParkourTaskTarget(reward_id), 1);
    return .{
        .code = .Success,
        .task = .{
            .Id = reward_id,
            .Current = target,
            .Target = target,
            .Status = .ActivityTaskTaken,
        },
    };
}

pub fn drawKuji(
    ctx: Ctx,
    activity_id: i32,
) !KujiDrawResult {
    var awards: std.ArrayList(pb.KujiAwardGroupPb) = .empty;
    const cfg = ctx.assets.tables.kuji_activity.getDataById(activity_id) orelse {
        return .{ .code = .WuWuKujiActivityConfigNotFound, .next_quest_id = 0, .awards = awards };
    };
    if (ctx.assets.tables.activity.getDataById(activity_id) == null) {
        return .{ .code = .WuWuKujiActivityNotOpen, .next_quest_id = 0, .awards = awards };
    }
    if (cfg.CostItemId <= 0 or cfg.CostItemCount <= 0) {
        return .{ .code = .WuWuKujiActivityConfigNotFound, .next_quest_id = 0, .awards = awards };
    }
    if (ctx.inventory_comp.info.normalItemCount(cfg.CostItemId) < cfg.CostItemCount) {
        return .{ .code = .WuWuKujiNoAvailableGroup, .next_quest_id = 0, .awards = awards };
    }
    var info = loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    var total_remaining: i32 = 0;
    for (ctx.assets.tables.kuji_awards_group.items) |row| {
        const cur = @as(i32, @intCast(@max(getValue(info, activity_id, group_kuji_group, row.Id), 0)));
        if (cur < row.Amount) total_remaining += row.Amount - cur;
    }
    if (total_remaining <= 0) {
        return .{ .code = .WuWuKujiNoAvailableGroup, .next_quest_id = 0, .awards = awards };
    }
    var seed_bytes: [8]u8 = undefined;
    std.Io.random(ctx.io, &seed_bytes);
    var prng = std.Random.DefaultPrng.init(std.mem.readInt(u64, &seed_bytes, .little));
    const pick = @as(i32, @intCast(prng.random().uintLessThan(u32, @intCast(total_remaining))));
    var acc: i32 = 0;
    var picked: ?Assets.DataTables.KujiAwardsGroup = null;
    for (ctx.assets.tables.kuji_awards_group.items) |row| {
        const cur = @as(i32, @intCast(@max(getValue(info, activity_id, group_kuji_group, row.Id), 0)));
        if (cur >= row.Amount) continue;
        acc += row.Amount - cur;
        if (pick < acc) {
            picked = row;
            break;
        }
    }
    const row = picked orelse return .{ .code = .WuWuKujiNoAvailableGroup, .next_quest_id = 0, .awards = awards };

    const quest_reward = @import("quest_reward.zig");
    var stage = try quest_reward.initStaged(ctx.alloc.gpa, ctx.inventory_comp, ctx.basic_comp);
    defer quest_reward.deinitStage(&stage, ctx.alloc.gpa);
    const consumed = InventoryInfo.consumeNormalItem(&stage.inv.info, ctx.alloc.gpa, cfg.CostItemId, cfg.CostItemCount) catch false;
    if (!consumed) {
        return .{ .code = .WuWuKujiNoAvailableGroup, .next_quest_id = 0, .awards = awards };
    }
    stage.out.mutated = true;
    try stage.out.updates.append(ctx.alloc.arena, .{
        .Id = cfg.CostItemId,
        .Count = stage.inv.info.normalItemCount(cfg.CostItemId),
        .ExpireTime = 0,
    });
    if (row.RewardId > 0) {
        _ = try quest_reward.grantStaged(
            ctx.alloc,
            ctx.fs,
            ctx.assets,
            ctx.events,
            ctx.role_comp,
            ctx.weapon_comp,
            &stage,
            row.RewardId,
        );
    }

    const cur_before = @as(i32, @intCast(@max(getValue(info, activity_id, group_kuji_group, row.Id), 0)));
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, group_kuji_group, row.Id, cur_before + 1);
    const save = activity_progress.prepareSave(ctx.alloc.arena, ctx.player_id, info) catch {
        return .{ .code = .InternalError, .next_quest_id = 0, .awards = awards };
    };
    quest_reward.commitStage(
        ctx.alloc,
        ctx.fs,
        ctx.assets,
        ctx.events,
        ctx.inventory_comp,
        ctx.basic_comp,
        ctx.role_comp,
        ctx.weapon_comp,
        &stage,
        &.{save},
    ) catch |err| {
        log.err("failed to commit kuji draw {d}: {t}", .{ row.Id, err });
        return .{ .code = .InternalError, .next_quest_id = 0, .awards = awards };
    };
    try quest_reward.pushOutcome(&stage.out, ctx.conn, ctx.alloc, ctx.io, ctx.basic_comp);
    quest_reward.pushNewRoles(
        ctx.alloc,
        ctx.conn,
        ctx.io,
        ctx.assets,
        ctx.role_comp,
        ctx.weapon_comp,
        ctx.echo_comp,
        stage.out.new_roles.items,
    );
    var award: pb.KujiAwardGroupPb = .{ .Id = row.Id, .GroupRank = 1 };
    if (row.RewardId > 0) {
        if (ctx.assets.tables.drop_package.getDataById(row.RewardId)) |pkg| {
            var it = pkg.DropPreview.map.iterator();
            while (it.next()) |entry| {
                try award.PreItemMap.append(ctx.alloc.arena, .{ .key = entry.key_ptr.*, .value = entry.value_ptr.* });
            }
        }
    }
    try awards.append(ctx.alloc.arena, award);
    var next_quest_id: i32 = 0;
    for (ctx.assets.tables.kuji_quest.items) |qrow| {
        if (qrow.KujiId != 1) continue;
        if (qrow.CoinQuestId > 0) {
            next_quest_id = qrow.CoinQuestId;
            break;
        }
    }
    return .{ .code = .Success, .next_quest_id = next_quest_id, .awards = awards };
}

pub fn claimGuQinReward(
    ctx: Ctx,
    activity_id: i32,
    task_ids: []const i32,
) !pb.ErrorCode {
    if (activity_id <= 0 or task_ids.len == 0) return .QingXiaoParamCountErr;
    if (ctx.assets.tables.activity.getDataById(activity_id) == null) return .QingXiaoActivityIdErr;
    var info = loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    var rows: std.ArrayList(Assets.DataTables.GuQinActivityTask) = .empty;
    for (task_ids) |task_id| {
        const row = ctx.assets.tables.gu_qin_activity_task.getDataById(task_id) orelse return .QingXiaoTaskFindErr;
        if (row.ActivityId != activity_id) return .QingXiaoActivityIdErr;
        for (rows.items) |existing| {
            if (existing.Id == task_id) return .QingXiaoParamAgainErr;
        }
        if (isClaimed(info, activity_id, group_guqin_claimed, task_id)) return .QingXiaoHadReward;
        if (row.RewardId <= 0) return .QingXiaoNoReward;
        try rows.append(ctx.alloc.arena, row);
    }
    for (rows.items) |row| {
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, group_guqin_claimed, row.Id, 1);
    }
    var drop_ids: std.ArrayList(i32) = .empty;
    for (rows.items) |row| {
        if (row.RewardId > 0) try drop_ids.append(ctx.alloc.arena, row.RewardId);
    }
    const save = activity_progress.prepareSave(ctx.alloc.arena, ctx.player_id, info) catch return .InternalError;
    _ = activity_reward.grantDropsWithSaves(ctx.reward(), drop_ids.items, &.{save}) catch |err| {
        log.err("failed to grant guqin rewards: {t}", .{err});
        return .QingXiaoDropNoFind;
    };
    for (rows.items) |row| {
        ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.GuQinTaskNotify{
            .Task = .{
                .Id = row.Id,
                .Current = 1,
                .Target = 1,
                .Status = .ConditionTaskTaken,
            },
        }) catch |err| {
            log.warn("failed to push guqin task notify: {t}", .{err});
        };
    }
    return .Success;
}

