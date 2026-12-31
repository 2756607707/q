// MoonChasing delegation settlement (accept / invest / training).
//
// The three client entry points (from the 3.8 client, still identical in the
// 4.0 wire shapes):
//   29950 AcceptEntrustRequest{EntrustId, RoleIds}  -> AcceptEntrustResponse
//   21909 InvestRequest{EntrustId, Amount}          -> InvestResponse
//   16004 RoleTrainRequest{RoleId, TrainType}       -> RoleTrainResponse
//
// The client keeps no persistence of team level or attributes (`EditTeamData
// .SetCharacterDataList(e)` copies `F6n/GGs/OGs/kGs` verbatim and `jGi` has no
// other writer) - the store here (MoonTeamInfo via moon_team) is the single
// source of truth for every result packet.
//
// Verified formulas (quoted from `MoonChasingBusinessModel.GetInvestData`):
//   SuccessProbability = floor(f(invest))   where f is the IdeaSuccRatio two-point
//     line divided by 10  (e.g. row 1 {"1":300,"500":700} -> 30%..70%)
//   Ratio              = floor(100*(1 + IdeaSuccMul[0]/1e3*invest /
//                                      (IdeaSuccMul[1]/1e3 + invest)))
// RoleSettleResult enum: Bad 0 / Normal 1 / Good 2 (client compares Good=2).
const std = @import("std");
const pb = @import("proto").pb;
const Assets = @import("../../data/Assets.zig");
const MoonTeamInfo = @import("../../fs/MoonTeamInfo.zig");
const InventoryInfo = @import("../../fs/InventoryInfo.zig");
const moon_team = @import("moon_team.zig");

const log = std.log.scoped(.moon_business);

/// CommonParam: MoonFiestaCoinItemId 15, WishItemId 16, TokenItemId 18.
pub const moon_coin_item: i32 = 15;
pub const moon_wish_item: i32 = 16;
pub const moon_token_item: i32 = 18;
pub const moon_energy_item: i32 = 14;

/// CommonParam MoonChasingRoleCharacterMax = 250 - the per-character bar cap.
pub const role_character_max: i32 = 250;
/// Maximum evaluation level the client's EntrustFinishDialog ships (Level 1..8).
pub const max_evaluation_level: i32 = 8;
/// Delegation gold/wish base `MoonChasingGoldFixValue` / `MoonChasingWishFixValue`
/// (both 2500 in the 4.0 CommonParam table).
pub const gold_fix_value: i32 = 2500;
pub const wish_fix_value: i32 = 2500;

// ---------------------------------------------------------------------------
// Invest success probability (21909) - fully recovered from the client
// ---------------------------------------------------------------------------
pub const InvestOdds = struct { success_percent: i32 = 0, ratio_percent: i32 = 100 };

fn ratioAtRow(assets: *const Assets, row: Assets.DataTables.TrackMoonEntrust, invest: i64) i64 {
    _ = assets;
    // `Array.from(IdeaSuccRatio)` is map iteration in key order; the table ships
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
    // The client's float line is ((hi-lo)/(hi_key-lo_key))*x + lo. Keep the
    // product un-divided so the tenths survive: (lo*denom+(hi-lo)*x)/denom.
    if (invest >= hi_key) return hi_val;
    const denom = hi_key - lo_key;
    return @divTrunc(lo_val * denom + (hi_val - lo_val) * invest, denom);
}

pub fn investOdds(assets: *const Assets, row: Assets.DataTables.TrackMoonEntrust, invest: i32) InvestOdds {
    if (invest <= 0) return .{ .success_percent = 0, .ratio_percent = 100 };
    // `SuccessProbability = floor(f/10)`: the table's values are tenths of a
    // percent (300 -> 30%), so the division is the whole conversion.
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

/// Deterministic success decision from a caller-supplied roll in 0..99.
pub fn investSucceeds(odds: InvestOdds, roll: i32) bool {
    return roll >= 0 and roll < odds.success_percent;
}

// ---------------------------------------------------------------------------
// Delegation cost / team snapshot
// ---------------------------------------------------------------------------
pub fn delegationRow(assets: *const Assets, id: i32) ?Assets.DataTables.TrackMoonEntrust {
    return assets.tables.track_moon_entrust.getDataById(id);
}

/// The two `Consume` entries the details panel shows (energy 14 / coin 15); the
/// coin count is the trip cost the delegation charges.
pub fn delegationConsume(row: Assets.DataTables.TrackMoonEntrust, item_id: i32) i32 {
    return row.Consume.map.get(item_id) orelse 0;
}

/// Number of role slots the delegation accepts (the number of keys in
/// CapacityMap; ROLELIST_MAX is 3).
pub fn delegationCapacity(row: Assets.DataTables.TrackMoonEntrust) i32 {
    const n = row.CapacityMap.map.count();
    return if (n > 0) @intCast(n) else 1;
}

/// Sum of the selected teams' three stored attributes - the client's
/// `EditTeamData.GetAllCharacterValue`, used to score the trip.
pub fn teamTotal(info: ?*const MoonTeamInfo, role_ids: []const i32) i32 {
    var total: i64 = 0;
    for (role_ids) |id| total += moon_team.teamPower(info, id);
    return clampInt(total, 0, std.math.maxInt(i32) / 2);
}

/// Level ladder (1..8): `AttributeMaxValue` is the score ceiling.
pub fn evaluationLevel(assets: *const Assets, row: Assets.DataTables.TrackMoonEntrust, score: i32) i32 {
    _ = assets;
    const cap = row.AttributeMaxValue;
    if (cap <= 0) return 1;
    const levels: i64 = max_evaluation_level;
    const level = @divTrunc(@as(i64, score) * levels, cap) + 1;
    return clampInt(level, 1, max_evaluation_level);
}

// ---------------------------------------------------------------------------
// Training (16004)
// ---------------------------------------------------------------------------
pub fn trainRow(assets: *const Assets, role_id: i32, train_type: i32) ?Assets.DataTables.RoleDevelopCurve {
    const role = assets.tables.entrust_role.getDataById(role_id) orelse return null;
    for (assets.tables.role_develop_curve.items) |row| {
        if (row.GroupId == role.ExPropertyCurve and row.TrainType == train_type) return row;
    }
    return null;
}

pub fn trainAttrSlot(train_type: i32) ?usize {
    return switch (train_type) {
        1 => 0,
        2 => 1,
        3 => 2,
        else => null,
    };
}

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

/// Gold and wish a delegation pays out: CommonParam fix value (MoonChasingGoldFixValue
/// / WishFixValue, both 2500 in the shipped 4.0 table) times the row's Star.
pub fn delegationReward(assets: *const Assets, row: Assets.DataTables.TrackMoonEntrust) struct { gold: i32, wish: i32 } {
    const cp = assets.tables.common_params;
    const gbase: i64 = if (cp.MoonChasingGoldFixValue > 0) cp.MoonChasingGoldFixValue else gold_fix_value;
    const wbase: i64 = if (cp.MoonChasingWishFixValue > 0) cp.MoonChasingWishFixValue else wish_fix_value;
    const star: i64 = @max(row.Star, 1);
    return .{
        .gold = @intCast(@min(gbase * star, std.math.maxInt(i32))),
        .wish = @intCast(@min(wbase * star, std.math.maxInt(i32))),
    };
}

pub fn roleSettleResult(power: i32, level: i32) pb.RoleSettleResult {
    if (power <= 0) return .Bad;
    if (level >= max_evaluation_level) return .Good;
    return .Normal;
}

pub fn logInvest(invest: i32, odds: InvestOdds) void {
    log.info("moon invest {d}: p={d}% ratio={d}%", .{ invest, odds.success_percent, odds.ratio_percent });
}
