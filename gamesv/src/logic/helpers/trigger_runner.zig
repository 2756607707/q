const std = @import("std");
const LevelEntityConfig = @import("../../data/tables/LevelEntityConfig.zig");
const PlayerQuestComponent = @import("../component/player/PlayerQuestComponent.zig");
const TriggerFire = PlayerQuestComponent.TriggerFire;

/// Server mirror of the player-range TriggerComponent. The client's
/// TriggerComponent never runs its own action list locally: it registers a
/// range message only to show the server's error tip, and applies the trigger
/// actions purely when the server pushes a LevelEventNotify carrying a
/// GameCtx.EntityTrigger context (SceneItemUtility.HandleTriggerStateActionByServerNotify
/// -> ExecuteActionsByServerNotify -> the client's own configured Actions).
/// The entity-component PB carries TriggerComponentPb{TriggerCount,
/// ExitTriggerCount} because the server owns the counts, and the client reports
/// enter/leave with PlayerAccessRangeRequest. So an entity whose only path to
/// 关卡.Common.状态.完成 is a trigger (the 1629 flowers) stays 常态 unless this
/// range report fires it.
pub const TriggerInfo = struct {
    actions: []const std.json.Value,
    exit_actions: []const std.json.Value = &.{},
    condition: ?std.json.Value = null,
    max_times: i32 = 0,
    disabled: bool = false,

    pub fn actionsFor(self: TriggerInfo, enter: bool) []const std.json.Value {
        return if (enter) self.actions else self.exit_actions;
    }
};

/// Reads the trigger out of a row that has already been map-scoped and merged
/// with its template (`quest_spawn.findMergedEntityConfig`). It must not take a
/// bare EntityId: EntityId is only unique within one map (108700000 is a flower
/// in 916, a train door in 100 and a piano sequence trigger in 1613), so a
/// single-key lookup returns another map's trigger and runs its actions.
pub fn fromConfig(row: LevelEntityConfig) ?TriggerInfo {
    const trigger = row.ComponentsData.TriggerComponent orelse return null;
    const info: TriggerInfo = .{
        .actions = trigger.Actions orelse &.{},
        .exit_actions = if (trigger.ExitConfig) |exit| (exit.Actions orelse &.{}) else &.{},
        .condition = trigger.Condition,
        .max_times = trigger.MaxTriggerTimes orelse 0,
        .disabled = trigger.Disabled orelse false,
    };
    if (info.actions.len == 0 and info.exit_actions.len == 0) return null;
    return info;
}

/// Whether a range report should run this trigger's actions, mirroring the
/// client's TriggerComponentPb bookkeeping. Enter actions stop after
/// MaxTriggerTimes fires when a limit is authored (20 ids use it: the
/// AddBuffToPlayer towers at 100, quick-hack panels, one 2-shot state flip) and
/// otherwise after one fire, because a bare trigger is a one-shot event on the
/// client. Exit is one-shot regardless, matching its own separate counter.
pub fn shouldFire(limit: i32, fire: ?TriggerFire, enter: bool) bool {
    if (!enter) return !(if (fire) |f| f.exit_fired else false);
    const count = if (fire) |f| f.count else 0;
    if (limit > 0) return count < limit;
    return count == 0;
}

/// The self-state an entity's actions end in. Returns null when the sequence
/// does not change its own state, so the caller leaves the state alone.
pub fn selfStateAfterActions(actions: []const std.json.Value) ?[]const u8 {
    var state: ?[]const u8 = null;
    for (actions) |action| {
        if (action != .object) continue;
        const name = switch (action.object.get("Name") orelse continue) {
            .string => |s| s,
            else => continue,
        };
        if (!std.mem.eql(u8, name, "ChangeSelfEntityState")) continue;
        const params = action.object.get("Params") orelse continue;
        if (params != .object) continue;
        state = switch (params.object.get("EntityState") orelse continue) {
            .string => |s| s,
            else => continue,
        };
    }
    return state;
}
