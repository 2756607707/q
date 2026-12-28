const std = @import("std");
const Assets = @import("../../data/Assets.zig");
const EchoInfo = @import("../../fs/EchoInfo.zig");
const PlayerEchoComponent = @import("../component/player/PlayerEchoComponent.zig");

pub fn maxTotalCost(assets: *const Assets) i32 {
    const configured = assets.tables.common_params.PhantomTotalCost;
    if (configured > 0) return configured;
    var max_level: i32 = std.math.minInt(i32);
    var cost: i32 = 0;
    for (assets.tables.calabash_level.items) |row| {
        if (row.Level > max_level) {
            max_level = row.Level;
            cost = row.Cost;
        }
    }
    return cost;
}

pub fn echoCost(assets: *const Assets, echo: EchoInfo) i32 {
    const item = assets.tables.phantom_item.getDataById(echo.id) orelse return 0;
    const rarity = assets.tables.phantom_rarity.getDataById(item.Rarity) orelse return 0;
    return rarity.Cost;
}

pub fn roleCost(
    assets: *const Assets,
    echo_comp: *const PlayerEchoComponent,
    role_id: i32,
    exclude_incr_id: i32,
) i32 {
    return roleCostExcluding(assets, echo_comp, role_id, exclude_incr_id, 0);
}

pub fn roleCostExcluding(
    assets: *const Assets,
    echo_comp: *const PlayerEchoComponent,
    role_id: i32,
    exclude_a: i32,
    exclude_b: i32,
) i32 {
    var total: i32 = 0;
    var iterator = echo_comp.echo_map.iterator();
    while (iterator.next()) |kv| {
        const incr_id = kv.key_ptr.*;
        if (incr_id == exclude_a or incr_id == exclude_b) continue;
        const echo = kv.value_ptr;
        if (echo.role_id == null or echo.role_id.? != role_id) continue;
        total = total +| echoCost(assets, echo.*);
    }
    return total;
}
