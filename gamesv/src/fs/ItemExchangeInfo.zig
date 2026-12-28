const ItemExchangeInfo = @This();
const std = @import("std");

const Allocator = std.mem.Allocator;

pub const default: ItemExchangeInfo = .{};
pub const data_path = "item_exchange_info";

pub const Entry = struct {
    item_id: i32 = 0,
    today_count: i32 = 0,
    total_count: i32 = 0,
};

entries: []Entry = &.{},
last_day: i64 = 0,

pub fn get(info: *const ItemExchangeInfo, item_id: i32) Entry {
    for (info.entries) |entry| {
        if (entry.item_id == item_id) return entry;
    }
    return .{ .item_id = item_id };
}

pub fn ensureDay(info: *ItemExchangeInfo, day: i64) bool {
    if (info.last_day == day) return false;
    for (info.entries) |*entry| {
        entry.today_count = 0;
    }
    info.last_day = day;
    return true;
}

pub fn add(info: *ItemExchangeInfo, gpa: Allocator, item_id: i32, delta: i32) !void {
    if (item_id <= 0 or delta <= 0) return;

    for (info.entries) |*entry| {
        if (entry.item_id != item_id) continue;
        entry.today_count = satAdd(entry.today_count, delta);
        entry.total_count = satAdd(entry.total_count, delta);
        return;
    }

    const next = try gpa.alloc(Entry, info.entries.len + 1);
    @memcpy(next[0..info.entries.len], info.entries);
    next[info.entries.len] = .{
        .item_id = item_id,
        .today_count = delta,
        .total_count = delta,
    };
    if (info.entries.len != 0) gpa.free(info.entries);
    info.entries = next;
}

fn satAdd(base: i32, delta: i32) i32 {
    const sum = @as(i64, @max(base, 0)) + @as(i64, delta);
    if (sum > std.math.maxInt(i32)) return std.math.maxInt(i32);
    return @intCast(sum);
}

pub fn deinit(info: ItemExchangeInfo, gpa: Allocator) void {
    std.zon.parse.free(gpa, info);
}
