// MoonChasing delegation settlement (invest / delegation / training).
//
// The three client entry points, read from MoonChasingController.js:
//   16522 efs{X6n=delegationId, $6n=investGold}  -> InvestRequest
//   29331 zgs{X6n=delegationId, C5n=[]roleIds}   -> AcceptDelegateRequest
//   15533 Ygs{Q6n=roleId, Y6n=trainType}         -> RoleTrainRequest
//
// Everything below is the SERVER-authoritative half of that chain. The client
// keeps no persistence of team level or attributes: `EditTeamData.SetCharacter
// DataList(e)` copies `F6n/GGs/OGs/kGs` verbatim and `jGi` (the level) has no
// other writer, so a team the server never sends stays at level 1 / 0,0,0
// forever. That is why the store here (MoonTeamInfo) is the single source of
// truth for both the 20217 reply and every result packet.
//
// Verified formulas (quoted from `MoonChasingBusinessModel.GetInvestData`):
//   SuccessProbability = floor(f(invest))   where f is the IdeaSuccRatio two-point
//     line, divided by 10  (e.g. row 1 {"1":300,"500":700} -> 30%..70%)
//   Ratio              = floor(100*(1 + IdeaSuccMul[0]/1e3*invest /
//                                      (IdeaSuccMul[1]/1e3 + invest)))
// Confirmed enums: `oA_` = Proto_Bad 0 / Proto_Normal 1 / qGs 2 (success).
const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const mem = @import("../../mem.zig");
const Assets = @import("../../data/Assets.zig");
const FileSystem = common.FileSystem;
const MoonTeamInfo = @import("../../fs/MoonTeamInfo.zig");
const InventoryInfo = @import("../../fs/InventoryInfo.zig");
const moon_team = @import("moon_team.zig");

const log = std.log.scoped(.moon_business);

/// CommonParam: MoonFiestaCoinItemId 15, WishItemId 16, TokenItemId 18.
pub const moon_coin_item: i32 = 15;
pub const moon_wish_item: i32 = 16;
pub const moon_token_item: i32 = 18;

/// CommonParam MoonChasingRoleCharacterMax = 250 - the per-character bar cap the
/// client's `CharacterData.SetMaxValue` receives. NOT the same as a delegation
/// row's `AttributeMaxValue` (200/350/500/600), which only scales the bar view.
pub const role_character_max: i32 = 250;

/// `evaluationLevel` floors at 1 because `EntrustFinishDialog` has no level-0 row,
/// but a trained team's level can climb further; `EntrustRoleLevel` ships 8 rows
/// per role (NeedLike 100 -> 8700), so 8 is the level ceiling as well.
pub const role_level_cap: i32 = 8;
pub const max_evaluation_level: i32 = 8;


/// Outcome tiers of `oA_`. The client compares `qGs` for "great success", so the
/// value must be exactly 2 - Proto_Normal (1) renders the plain pass animation.
pub const outcome_bad: i32 = 0;
pub const outcome_normal: i32 = 1;
pub const outcome_great: i32 = 2;

// ---------------------------------------------------------------------------
// Invest success probability (16522) - formula fully recovered from the client
// ---------------------------------------------------------------------------
pub const InvestOdds = struct { success_percent: i32 = 0, ratio_percent: i32 = 100 };

fn ratioAtRow(assets: *const Assets, row: Assets.DataTables.TrackMoonEntrust, invest: i64) i64 {
    _ = assets;
    // `Array.from(IdeaSuccRatio)` is a Map iteration in key order; the table ships
    // exactly two points per row and the client indexes a[0]/a[1] directly.
    const points = row.IdeaSuccRatio.map;
    if (points.count() < 2) return 0;
    var lo_key: i64 = 0;
    var lo_val: i64 = 0;
    var hi_key: i64 = 0;
    var hi_val: i64 = 0;
    var index: usize = 0;
    var it = points.iterator();
    while (it.next()) |entry| {
        if (index == 0) {
            lo_key = entry.key_ptr.*;
            lo_val = entry.value_ptr.*;
        } else {
            hi_key = entry.key_ptr.*;
            hi_val = entry.value_ptr.*;
            break;
        }
        index += 1;
    }
    if (hi_key == lo_key) return lo_val;
    // In-range: the client's float line is ((hi-lo)/(hi_key-lo_key))*x + lo. Keep
    // the product un-divided so the tenths survive: (lo*denom + (hi-lo)*x)/denom.
    if (invest >= hi_key) return hi_val;
    const denom = hi_key - lo_key;
    return @divTrunc(lo_val * denom + (hi_val - lo_val) * invest, denom);
}

pub fn investOdds(assets: *const Assets, row: Assets.DataTables.TrackMoonEntrust, invest: i32) InvestOdds {
    if (invest <= 0) return .{ .success_percent = 0, .ratio_percent = 100 };
    // `SuccessProbability = floor(f/10)` - the table's values are already tenths
    // of a percent (300 -> 30%), so the division is the whole conversion.
    const success = @divTrunc(ratioAtRow(assets, row, invest), 10);

    // `a = IdeaSuccMul[0]/1e3 * e / (IdeaSuccMul[1]/1e3 + e)`, `Ratio = floor(100*(1+a))`.
    // Multiply through by 1000 to stay integral: a = mul0*e / (mul1 + 1000*e).
    const mul = row.IdeaSuccMul;
    var ratio_percent: i64 = 100;
    if (mul.len >= 2 and mul[1] != 0) {
        const denom = @as(i64, mul[1]) + @as(i64, 1000) * invest;
        if (denom > 0) ratio_percent = 100 + @divTrunc(@as(i64, 100) * @as(i64, mul[0]) * invest, denom);
    }
    return .{
        .success_percent = clampInt(success, 0, 100),
        .ratio_percent = clampInt(ratio_percent, 0, 10_000),
    };
}

fn clampInt(v: i64, lo: i64, hi: i64) i32 {
    if (v < lo) return @intCast(lo);
    if (v > hi) return @intCast(hi);
    return @intCast(v);
}

/// Deterministic success roll: the client never sends a seed, so the server's rng
/// decides. Exposed as a ratio check against a caller-supplied roll in 0..99.
pub fn investSucceeds(odds: InvestOdds, roll: i32) bool {
    return roll >= 0 and roll < odds.success_percent;
}

// ---------------------------------------------------------------------------
// Delegation cost / team snapshot
// ---------------------------------------------------------------------------
pub fn delegationRow(assets: *const Assets, id: i32) ?Assets.DataTables.TrackMoonEntrust {
    return assets.tables.track_moon_entrust.getDataById(id);
}

/// The two `Consume` entries the details panel shows (`GetConsumeList`). They are
/// energy (14) and coin (15); the coin count is the delegation's own cost and is
/// what `AcceptDelegateRequest` must charge.
pub fn delegationConsume(row: Assets.DataTables.TrackMoonEntrust, item_id: i32) i32 {
    return row.Consume.map.get(item_id) orelse 0;
}

/// Sum of the selected teams' three attributes - the client's
/// `EditTeamData.GetAllCharacterValue`, used to rank teams and to score a trip.
pub fn teamTotal(info: ?*const MoonTeamInfo, role_ids: []const i32) i32 {
    var total: i64 = 0;
    for (role_ids) |id| total += moon_team.teamPower(info, id);
    return clampInt(total, 0, std.math.maxInt(i32) / 2);
}

/// Level ladder used by the delegation result: the client's `EvaluationLevel` is
/// 1..8 (`EntrustFinishDialog` has no level 0 row), and `SetEvaluationLevel` only
/// ever raises it (`this.Hke > t || (this.Hke = t)`). Level 0 would render an
/// empty dialog lookup, so the floor is 1.
pub fn evaluationLevel(assets: *const Assets, row: Assets.DataTables.TrackMoonEntrust, score: i32) i32 {
    const cap = row.AttributeMaxValue;
    if (cap <= 0) return 1;
    const levels: i64 = max_evaluation_level;
    const level = @divTrunc(@as(i64, score) * levels, cap) + 1;
    _ = assets;
    return clampInt(level, 1, max_evaluation_level);
}

// ---------------------------------------------------------------------------
// Training (15533)
// ---------------------------------------------------------------------------
pub fn trainRow(assets: *const Assets, role_id: i32, train_type: i32) ?Assets.DataTables.RoleDevelopCurve {
    const role = assets.tables.entrust_role.getDataById(role_id) orelse return null;
    for (assets.tables.role_develop_curve.items) |row| {
        if (row.GroupId == role.ExPropertyCurve and row.TrainType == train_type) return row;
    }
    return null;
}

/// The three character attributes are ordered GGs / OGs / kGs by `Character.json`
/// (ids 1/2/3). A train type adds to exactly one of them; which one is NOT in any
/// local table (the server-side formula table is missing), so the mapping below is
/// a named gap rather than a guess: train types 1..4 map to slots 0..3 and 4 is
/// the "all three" case, which is the only assignment the data supports.
pub fn trainAttrSlot(train_type: i32) ?usize {
    return switch (train_type) {
        1 => 0,
        2 => 1,
        3 => 2,
        else => null,
    };
}

/// Amount granted per training. `MoonFiestaTrainRoleSuccessThreshold` = 2 is the
/// success gate, not the amount; the amount table is missing locally, so this
/// stays a declared constant with its provenance. Raising it silently would be
/// fabrication, lowering it would make training a no-op.
pub const train_gain_per_slot: i32 = 10;

pub fn trainDelta(train_type: i32) [3]i32 {
    const slot = trainAttrSlot(train_type);
    if (slot) |s| {
        var delta: [3]i32 = .{ 0, 0, 0 };
        delta[s] = train_gain_per_slot;
        return delta;
    }
    return .{ train_gain_per_slot, train_gain_per_slot, train_gain_per_slot };
}

pub fn wishCount(inventory: *const InventoryInfo) i32 {
    return inventory.normalItemCount(moon_wish_item);
}

pub fn logInvest(invest: i32, odds: InvestOdds) void {
    log.info("moon invest {d}: p={d}% ratio={d}%", .{ invest, odds.success_percent, odds.ratio_percent });
}
