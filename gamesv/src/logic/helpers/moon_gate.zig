const std = @import("std");
const Assets = @import("../../data/Assets.zig");
const BuildingInfo = @import("../../fs/BuildingInfo.zig");
const PlayerBasicComponent = @import("../component/player/PlayerBasicComponent.zig");
const PlayerQuestComponent = @import("../component/player/PlayerQuestComponent.zig");
const PlayerSideQuestComponent = @import("../component/player/PlayerSideQuestComponent.zig");
const condition_eval = @import("condition_eval.zig");

/// The MoonChasing unlock gate shared by all three tables that use it -
/// EntrustRole (20217 edit teams), TrackMoonEntrust (28535 delegations) and
/// Building (26292/26985).
///
/// Every non-zero `UnlockCondition` in those tables is a ConditionGroup. Two
/// condition types appear behind them:
///   * `RecallQuestState{RecallQuestId, State=3}` - the referenced task is
///     FINISHED (state is a 0/2/3 ladder; the client maps 3 to "done").
///   * `CheckMoonBuilding{Id, Count}` - that MoonChasing building is built
///     (`Level > 0`, the client's `BuildingData.IsBuild`).
/// and `TrackMoonEntrust` also has two `RecallGetItem` rows (item 17 - moon
/// popularity - at recall stage 112000), which stay closed until a recall
/// progress source exists.
///
/// Routing all three through `condition_eval` keeps one semantics instead of
/// three hand-rolled JumpType tables that can drift apart (they already had:
/// two of them counted `current` as unlocked, one did not).
///
/// `UnlockCondition == 0` means "no gate" and must stay open.
pub fn conditionGate(
    assets: *const Assets,
    basic: *const PlayerBasicComponent,
    quest: *const PlayerQuestComponent,
    side: *const PlayerSideQuestComponent,
    building_info: ?*const BuildingInfo,
    group_id: i32,
) bool {
    if (group_id <= 0) return true;
    const ctx: condition_eval.Ctx = .{
        .assets = assets,
        .basic_comp = basic,
        .quest_comp = quest,
        .side_quest_comp = side,
        .building_info = building_info,
    };
    return condition_eval.evaluateGroup(ctx, group_id);
}
