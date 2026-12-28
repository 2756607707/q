const ShopState = @This();
const std = @import("std");

const Allocator = std.mem.Allocator;

pub const default: ShopState = .{};
pub const data_path = "shop_state";

pub const Purchase = struct {
    shop_id: i32 = 0,
    goods_id: i32 = 0,
    count: i32 = 0,
};

purchases: []Purchase = &.{},

pub fn count(info: *const ShopState, shop_id: i32, goods_id: i32) i32 {
    var total: i64 = 0;
    for (info.purchases) |entry| {
        if (entry.shop_id != shop_id or entry.goods_id != goods_id) continue;
        total += @max(entry.count, 0);
        if (total >= std.math.maxInt(i32)) return std.math.maxInt(i32);
    }
    return @intCast(total);
}

pub fn add(info: *ShopState, gpa: Allocator, shop_id: i32, goods_id: i32, delta: i32) !i32 {
    if (delta <= 0) return info.count(shop_id, goods_id);

    for (info.purchases) |*entry| {
        if (entry.shop_id != shop_id or entry.goods_id != goods_id) continue;
        entry.count = std.math.add(i32, @max(entry.count, 0), delta) catch std.math.maxInt(i32);
        return entry.count;
    }

    const new_purchases = try gpa.alloc(Purchase, info.purchases.len + 1);
    @memcpy(new_purchases[0..info.purchases.len], info.purchases);
    new_purchases[info.purchases.len] = .{
        .shop_id = shop_id,
        .goods_id = goods_id,
        .count = delta,
    };
    if (info.purchases.len != 0) gpa.free(info.purchases);
    info.purchases = new_purchases;
    return delta;
}

pub fn deinit(info: ShopState, gpa: Allocator) void {
    std.zon.parse.free(gpa, info);
}
