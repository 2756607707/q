// Wallet helpers: the four currency attrs (exp/coin/cash_coin/rare_coin) that
// the client exposes as item ids 1..4.
//
// This is deliberately small: the handlers that already do this inline
// (battle_pass / shop / item_exchange / activity_mid_m2) are left untouched so
// their push behaviour does not change under this refactor; new call sites
// (e.g. the Regress battle pass) use this instead of copying a sixth copy of
// the id->attr switch.
const std = @import("std");
const pb = @import("proto").pb;
const mem = @import("../../mem.zig");
const PlayerBasicComponent = @import("../component/player/PlayerBasicComponent.zig");

pub const exp: i32 = 1;
pub const coin: i32 = 2;
pub const cash_coin: i32 = 3;
pub const rare_coin: i32 = 4;

pub fn isCurrency(item_id: i32) bool {
    return item_id >= exp and item_id <= rare_coin;
}

pub fn balance(basic_comp: *const PlayerBasicComponent, item_id: i32) ?i32 {
    const attrs = &basic_comp.info.attributes;
    return switch (item_id) {
        exp => attrs.exp,
        coin => attrs.coin,
        cash_coin => attrs.cash_coin,
        rare_coin => attrs.rare_coin,
        else => null,
    };
}

/// Deducts a currency amount. Returns false (and changes nothing) when the id
/// is not a currency or the balance is short. Saturates nothing on the
/// negative side: the balance can never wrap, it just refuses.
pub fn deduct(basic_comp: *PlayerBasicComponent, item_id: i32, amount: i32) bool {
    if (amount <= 0) return false;
    const attrs = &basic_comp.info.attributes;
    switch (item_id) {
        exp => {
            if (attrs.exp < amount) return false;
            attrs.exp -= amount;
        },
        coin => {
            if (attrs.coin < amount) return false;
            attrs.coin -= amount;
        },
        cash_coin => {
            if (attrs.cash_coin < amount) return false;
            attrs.cash_coin -= amount;
        },
        rare_coin => {
            if (attrs.rare_coin < amount) return false;
            attrs.rare_coin -= amount;
        },
        else => return false,
    }
    return true;
}

pub fn attrKey(item_id: i32) ?pb.PlayerAttrKey {
    return switch (item_id) {
        exp => .Exp,
        coin => .Coin,
        cash_coin => .CashCoin,
        rare_coin => .RareCoin,
        else => null,
    };
}

/// Pushes a PlayerAttrNotify for one currency balance. `PlayerAttr.Value` is a
/// union, so both ValueType and the Int32Value arm must be set - omitting
/// ValueType encodes the value as a string arm the client drops.
pub fn pushAttr(
    conn: anytype,
    alloc: mem.Alloc,
    io: std.Io,
    item_id: i32,
    value: i32,
) !void {
    const key = attrKey(item_id) orelse return;
    var list: std.ArrayList(pb.PlayerAttr) = .empty;
    try list.append(alloc.arena, .{
        .Key = key,
        .ValueType = .Int32,
        .Value = .{ .Int32Value = value },
    });
    try conn.push(alloc.gpa, io, pb.PlayerAttrNotify{ .Attributes = list });
}
