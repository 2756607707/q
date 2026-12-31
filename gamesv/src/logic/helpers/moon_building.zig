const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const Assets = @import("../../data/Assets.zig");
const BuildingInfo = @import("../../fs/BuildingInfo.zig");
const file_util = @import("../../fs/file_util.zig");
const comp_util = @import("../component/comp_util.zig");
const PlayerQuestComponent = @import("../component/player/PlayerQuestComponent.zig");
const PlayerSideQuestComponent = @import("../component/player/PlayerSideQuestComponent.zig");
const PlayerBasicComponent = @import("../component/player/PlayerBasicComponent.zig");
const moonGate = @import("moon_gate.zig");
const FileSystem = common.FileSystem;

const log = std.log.scoped(.moon_building);

pub fn loadInfo(gpa: std.mem.Allocator, arena: std.mem.Allocator, fs: *FileSystem, player_id: i32) !BuildingInfo {
    return try file_util.loadOrCreateZon(
        BuildingInfo,
        gpa,
        arena,
        fs,
        "player/{}/building_info",
        .{player_id},
    );
}

/// Read-only variant for hot paths (a quest/level-play tick re-runs this every
/// 500ms): a missing save is `.{}`, never a newly written file, and the parse
/// is owned entirely by the arena so nothing needs freeing. null means the save
/// exists but cannot be parsed (a caller then fails closed).
pub fn readInfo(arena: std.mem.Allocator, fs: *FileSystem, player_id: i32) ?BuildingInfo {
    const loaded = file_util.loadZon(
        BuildingInfo,
        arena,
        arena,
        fs,
        "player/{}/building_info",
        .{player_id},
    ) catch return null;
    return loaded orelse BuildingInfo{};
}

pub fn saveInfo(fs: *FileSystem, info: BuildingInfo, arena: std.mem.Allocator, player_id: i32) !void {
    const path = try std.fmt.allocPrint(arena, "player/{}/building_info", .{player_id});
    try comp_util.saveStruct(fs, info, path, arena);
}

/// `Building.json`'s `UnlockCondition` is a ConditionGroup id whose shipped
/// rows all resolve to `Condition{Type=RecallQuestState, RecallQuestId=..., State=3}`:
///   12908603 -> RecallQuestId 32750005, 12908604 -> 32750006
/// and those ids are exactly MainLine rows 3/4's TaskIds, i.e. what
/// `JumpType=1, JumpParam=3/4` points at. So the two halves of the row carry the
/// SAME predicate, and the condition group - now implemented in condition_eval -
/// is the authoritative one (it also covers rows whose JumpType the server
/// cannot resolve).
///
/// `State=3` is the COMPLETED tier: state is a 0/2/3 ladder (`questState` returns
/// 2 for `current`, 3 for finished), so a group asking for 3 rejects "in progress".
pub fn unlockSatisfied(
    assets: *const Assets,
    basic: *const PlayerBasicComponent,
    main: *const PlayerQuestComponent,
    side: *const PlayerSideQuestComponent,
    info: ?*const BuildingInfo,
    row: Assets.DataTables.Building,
) bool {
    return moonGate.conditionGate(assets, basic, main, side, info, row.UnlockCondition);
}

/// One BuildingInfo per Building.json row, in the client's field order:
/// BuildingId = Id, Level = stored level, IsUnlock = whether it was unlocked.
pub fn snapshot(arena: std.mem.Allocator, assets: *const Assets, info: *const BuildingInfo) !std.ArrayList(pb.BuildingInfo) {
    var list: std.ArrayList(pb.BuildingInfo) = .empty;
    try list.ensureTotalCapacity(arena, assets.tables.building.items.len);
    for (assets.tables.building.items) |row| {
        list.appendAssumeCapacity(.{
            .BuildingId = row.Id,
            .Level = info.levelOf(row.Id),
            .IsUnlock = info.isUnlocked(row.Id),
        });
    }
    return list;
}

pub fn curveRow(assets: *const Assets, row: Assets.DataTables.Building, level: i32) ?Assets.DataTables.BuildingUpGradeCurve {
    for (assets.tables.building_up_grade_curve.items) |c| {
        if (c.GroupId == row.UpGradeCurve and c.Level == level) return c;
    }
    return null;
}

pub fn maxLevel(assets: *const Assets, row: Assets.DataTables.Building) i32 {
    var m: i32 = 0;
    for (assets.tables.building_up_grade_curve.items) |c| {
        if (c.GroupId == row.UpGradeCurve and c.Level > m) m = c.Level;
    }
    return m;
}

/// The charge for the next step, verbatim from the client's
/// `BuildingData.GetConsumeCount()`:
///
///   GetConsumeCount() { t = BuildingConfig.GetBuildingById(Id);
///                       return 0 === this.Level ? t.UnLockPrice
///                         : GetBuildingUpGradeCurveByGroupIdAndLevel(t.UpGradeCurve, this.Level).UpGradePrice }
///
/// so an upgrade from level L costs `curve(L)` - the row for the level you are
/// leaving, NOT L+1. That is what the tips panel displays (`CostItem.UpdateItem(
/// coin, e.GetConsumeCount())`) and what `IsCanLevelUp` checks affordability
/// against, so charging `curve(L+1)` would take 3-3.3x the displayed price.
pub fn consumePrice(assets: *const Assets, row: Assets.DataTables.Building, level: i32) ?i32 {
    if (level <= 0) return row.UnLockPrice;
    const c = curveRow(assets, row, level) orelse return null;
    return c.UpGradePrice;
}

/// Adding a level grants the curve row's `HeatAddition` as moon popularity
/// (item 17 - the client reads popularity as that item's count,
/// `MoonChasingModel.GetPopularityValue()`), and the reply's `XL_`/`F12` carries
/// the NEW total so the client's level-up panel animates from the old value.
pub fn heatGrant(assets: *const Assets, row: Assets.DataTables.Building, new_level: i32) i32 {
    const c = curveRow(assets, row, new_level) orelse return 0;
    return c.HeatAddition;
}

/// `IsUnlock` and the first level are one client-side step: on a successful
/// 26985 the client runs `UnlockBuildingData(id)` locally, which does
/// `e.IsUnlock = !0, e.Level = 1` (MoonChasingBuildingModel). The level is thus
/// written on unlock, and `GetBuiltBuildingCount()`/`IsBuild` (`0 < Level`)
/// already count the building before the player presses the build bar, so the
/// 21892 build flow is purely cosmetic.
pub const first_level: i32 = 1;
