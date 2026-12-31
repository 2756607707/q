// Travel task completion truth.
//
// The three travel families ship NO completion field of their own: a task row
// is only {TaskId, ActivityId, TaskReward, AreaId, JumpId}. Whether a task is
// done can be recovered from two links that DO exist in the shipped data, both
// under AccessPath.JumpId -> AccessPath.Val1/Val2:
//
//   * Val1 is a QuestData.QuestId  -> that world quest's own finished flag;
//   * Val1 (or, when Val1 is an area id, Val2) is a Teleporter id -> that
//     beacon's unlock flag in TeleportState.
//
// Those ids live in AccessPath, a table the server does not load, so they are
// frozen here as constants generated from the 4.0 suite. The tables keep the
// RAW link for every task (53 of the 93); gatingSource below is what decides
// whether the link can actually be acted on: 12 of the 53 point at quests with
// no StoryPlan entry, so the engine can never finish them and gating on them
// would make those rewards permanently unclaimable. 41 tasks end up gated.
//
// generated from suite40 assets; regenerate with _scratch/gen_travel_truth.py
const std = @import("std");
const Assets = @import("../../data/Assets.zig");
const QuestInfo = @import("../../fs/QuestInfo.zig");
const TeleportState = @import("../../fs/TeleportState.zig");

pub const TaskSource = union(enum) {
    quest: i32,
    teleport: i32,
};

const TaskLink = struct {
    activity_id: i32,
    task_id: i32,
    source: TaskSource,
};

const task_links = [_]TaskLink{
    // ---- quest-backed -----------------------------------------------------
    .{ .activity_id = 107600001, .task_id = 1, .source = .{ .quest = 915000001 } },
    .{ .activity_id = 107600001, .task_id = 5, .source = .{ .quest = 915000001 } },
    .{ .activity_id = 107600001, .task_id = 6, .source = .{ .quest = 192700008 } },
    .{ .activity_id = 107600001, .task_id = 7, .source = .{ .quest = 189700014 } },
    .{ .activity_id = 107600001, .task_id = 9, .source = .{ .quest = 915000003 } },
    .{ .activity_id = 107600001, .task_id = 10, .source = .{ .quest = 915000003 } },
    .{ .activity_id = 107600001, .task_id = 15, .source = .{ .quest = 915000004 } },
    .{ .activity_id = 107600001, .task_id = 17, .source = .{ .quest = 176000004 } },
    .{ .activity_id = 107600001, .task_id = 19, .source = .{ .quest = 157700000 } },
    .{ .activity_id = 107600001, .task_id = 23, .source = .{ .quest = 151700004 } },
    .{ .activity_id = 107600001, .task_id = 26, .source = .{ .quest = 686700000 } },
    .{ .activity_id = 107600001, .task_id = 27, .source = .{ .quest = 923700000 } },
    .{ .activity_id = 107600001, .task_id = 30, .source = .{ .quest = 189700001 } },
    .{ .activity_id = 107600001, .task_id = 35, .source = .{ .quest = 939000000 } },
    .{ .activity_id = 110500001, .task_id = 1, .source = .{ .quest = 189000006 } },
    .{ .activity_id = 110500001, .task_id = 4, .source = .{ .quest = 938750000 } },
    .{ .activity_id = 110500001, .task_id = 6, .source = .{ .quest = 880000045 } },
    .{ .activity_id = 110500001, .task_id = 10, .source = .{ .quest = 188750000 } },
    .{ .activity_id = 110500001, .task_id = 12, .source = .{ .quest = 880000045 } },
    .{ .activity_id = 110500001, .task_id = 16, .source = .{ .quest = 180000000 } },
    .{ .activity_id = 110500001, .task_id = 18, .source = .{ .quest = 192000006 } },
    .{ .activity_id = 110500001, .task_id = 22, .source = .{ .quest = 259750000 } },
    .{ .activity_id = 103200001, .task_id = 1, .source = .{ .quest = 114000027 } },
    .{ .activity_id = 103200001, .task_id = 2, .source = .{ .quest = 114000027 } },
    .{ .activity_id = 103200001, .task_id = 3, .source = .{ .quest = 114000029 } },
    .{ .activity_id = 103200001, .task_id = 5, .source = .{ .quest = 114000030 } },
    .{ .activity_id = 103200001, .task_id = 9, .source = .{ .quest = 140000011 } },
    .{ .activity_id = 103200001, .task_id = 12, .source = .{ .quest = 899000001 } },
    .{ .activity_id = 103200001, .task_id = 18, .source = .{ .quest = 114000028 } },
    .{ .activity_id = 103200001, .task_id = 19, .source = .{ .quest = 147900000 } },
    .{ .activity_id = 103200001, .task_id = 20, .source = .{ .quest = 147000000 } },
    .{ .activity_id = 103200001, .task_id = 22, .source = .{ .quest = 114000028 } },
    .{ .activity_id = 103200001, .task_id = 24, .source = .{ .quest = 106900002 } },
    .{ .activity_id = 103200001, .task_id = 26, .source = .{ .quest = 114000030 } },
    .{ .activity_id = 103200001, .task_id = 27, .source = .{ .quest = 114000030 } },
    .{ .activity_id = 103200001, .task_id = 28, .source = .{ .quest = 111000002 } },
    .{ .activity_id = 103200001, .task_id = 32, .source = .{ .quest = 142000004 } },
    .{ .activity_id = 103200001, .task_id = 33, .source = .{ .quest = 142000005 } },

    // ---- beacon-backed ----------------------------------------------------
    .{ .activity_id = 107600001, .task_id = 11, .source = .{ .teleport = 390601 } },
    .{ .activity_id = 107600001, .task_id = 25, .source = .{ .teleport = 7010 } },
    .{ .activity_id = 107600001, .task_id = 33, .source = .{ .teleport = 390603 } },
    .{ .activity_id = 110500001, .task_id = 2, .source = .{ .teleport = 3510006 } },
    .{ .activity_id = 110500001, .task_id = 3, .source = .{ .teleport = 3510003 } },
    .{ .activity_id = 110500001, .task_id = 7, .source = .{ .teleport = 3550211 } },
    .{ .activity_id = 110500001, .task_id = 8, .source = .{ .teleport = 3550106 } },
    .{ .activity_id = 110500001, .task_id = 9, .source = .{ .teleport = 3550505 } },
    .{ .activity_id = 110500001, .task_id = 13, .source = .{ .teleport = 3550213 } },
    .{ .activity_id = 110500001, .task_id = 14, .source = .{ .teleport = 3550108 } },
    .{ .activity_id = 110500001, .task_id = 15, .source = .{ .teleport = 3550501 } },
    .{ .activity_id = 110500001, .task_id = 19, .source = .{ .teleport = 3550202 } },
    .{ .activity_id = 110500001, .task_id = 20, .source = .{ .teleport = 3550101 } },
    .{ .activity_id = 110500001, .task_id = 21, .source = .{ .teleport = 3550502 } },
    .{ .activity_id = 103200001, .task_id = 29, .source = .{ .teleport = 390200 } },
};

pub fn linkOf(activity_id: i32, task_id: i32) ?TaskSource {
    for (task_links) |l| {
        if (l.activity_id == activity_id and l.task_id == task_id) return l.source;
    }
    return null;
}

/// The link as far as the server can act on it: a quest link to a quest with no
/// StoryPlan entry is dropped, because the engine can never finish it and
/// gating on it would lock the reward forever.
pub fn gatingSource(assets: *const Assets, activity_id: i32, task_id: i32) ?TaskSource {
    const source = linkOf(activity_id, task_id) orelse return null;
    return switch (source) {
        .quest => |qid| if (questRunnable(assets, qid)) source else null,
        .teleport => source,
    };
}

/// The StoryPlan-driven quest engine only advances a quest it has a plan for.
/// 1806 of the 2053 QuestData rows have none, so a quest link is only honoured
/// when the engine can actually reach the finishing state for it.
pub fn questRunnable(assets: *const Assets, quest_id: i32) bool {
    return assets.story.index.get(quest_id) != null;
}

/// Is the task's completion source evidenced by the player's own state?
/// A beacon link is always decidable. A quest link is decidable only when the
/// engine has a StoryPlan for it; see gatingSource, which the crates use.
pub fn taskDone(
    assets: *const Assets,
    quest_info: *const QuestInfo,
    teleport_state: *const TeleportState,
    activity_id: i32,
    task_id: i32,
) bool {
    const source = gatingSource(assets, activity_id, task_id) orelse return false;
    return switch (source) {
        .quest => |qid| QuestInfo.hasFinished(quest_info.*, qid),
        .teleport => |tp| teleport_state.has(tp),
    };
}

/// Areas with UnLockCondition 0 are unconditional and ship unlocked. Anything
/// else carries a condition id, and every condition id used by the three
/// families is CheckTeleportStatus, so the beacon ledger decides it. An area
/// whose condition cannot be evaluated stays locked: unlocking is only ever
/// granted on positive evidence.
pub fn areaUnlocked(
    assets: *const Assets,
    teleport_state: *const TeleportState,
    condition_id: i32,
) bool {
    if (condition_id == 0) return true;
    const cond = assets.tables.condition.getDataById(condition_id) orelse return false;
    if (!std.mem.eql(u8, cond.Type, "CheckTeleportStatus")) return false;
    const params = cond.LimitParams;
    if (params != .object) return false;
    const teleport = params.object.get("TeleportId") orelse return false;
    if (teleport != .integer) return false;
    return teleport_state.has(@intCast(teleport.integer));
}
