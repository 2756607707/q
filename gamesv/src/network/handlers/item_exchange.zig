const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const mem = @import("../../mem.zig");
const Transaction = @import("../handlers.zig").Transaction;
const Connection = @import("../../network/Connection.zig");
const Assets = @import("../../data/Assets.zig");
const InventoryInfo = @import("../../fs/InventoryInfo.zig");
const ResetInfo = @import("../../fs/ResetInfo.zig");
const comp_util = @import("../../logic/component/comp_util.zig");
const PlayerBasicComponent = @import("../../logic/component/player/PlayerBasicComponent.zig");
const PlayerInventoryComponent = @import("../../logic/component/player/PlayerInventoryComponent.zig");
const PlayerResetComponent = @import("../../logic/component/player/PlayerResetComponent.zig");
const PlayerItemExchangeComponent = @import("../../logic/component/player/PlayerItemExchangeComponent.zig");
const DailyResetScheduler = @import("../../logic/schedulers/DailyResetScheduler.zig");
const ItemExchangeContent = @import("../../data/tables/ItemExchangeContent.zig");

const FileSystem = common.FileSystem;
const log = std.log.scoped(.item_exchange);

const max_exchange_count: i64 = 99999;
const item_waveplate: i32 = 5;
const item_overflow: i32 = 6;

fn nowSeconds(io: std.Io) i64 {
    return (std.Io.Clock.real).now(io).toSeconds();
}

fn clampTimestamp(unix_seconds: i64) i32 {
    if (unix_seconds <= 0) return 0;
    return std.math.cast(i32, unix_seconds) orelse std.math.maxInt(i32);
}

fn basicBalance(basic_comp: *const PlayerBasicComponent, currency_id: i32) ?i32 {
    const attrs = basic_comp.info.attributes;
    return switch (currency_id) {
        1 => attrs.exp,
        2 => attrs.coin,
        3 => attrs.cash_coin,
        4 => attrs.rare_coin,
        else => null,
    };
}

fn attrBitForCurrency(currency_id: i32) u8 {
    return switch (currency_id) {
        1 => 1,
        2 => 2,
        3 => 4,
        4 => 8,
        else => 0,
    };
}

fn deductBasic(basic_comp: *PlayerBasicComponent, currency_id: i32, amount: i64) bool {
    if (amount <= 0 or amount > std.math.maxInt(i32)) return false;
    const value: i32 = @intCast(amount);
    const attrs = &basic_comp.info.attributes;
    switch (currency_id) {
        1 => {
            if (attrs.exp < value) return false;
            attrs.exp -= value;
        },
        2 => {
            if (attrs.coin < value) return false;
            attrs.coin -= value;
        },
        3 => {
            if (attrs.cash_coin < value) return false;
            attrs.cash_coin -= value;
        },
        4 => {
            if (attrs.rare_coin < value) return false;
            attrs.rare_coin -= value;
        },
        else => return false,
    }
    return true;
}

fn addBasic(basic_comp: *PlayerBasicComponent, currency_id: i32, amount: i64) bool {
    if (amount <= 0 or amount > std.math.maxInt(i32)) return false;
    const value: i32 = @intCast(amount);
    const attrs = &basic_comp.info.attributes;
    // Saturating, same reason as shop.addCurrency: an i32 wrap turned the
    // balance negative and the following spend check crashed the handler.
    switch (currency_id) {
        1 => attrs.exp +|= value,
        2 => attrs.coin +|= value,
        3 => attrs.cash_coin +|= value,
        4 => attrs.rare_coin +|= value,
        else => return false,
    }
    return true;
}

fn pushBasicAttrs(
    conn: *Connection,
    alloc: mem.Alloc,
    io: std.Io,
    basic_comp: *const PlayerBasicComponent,
    changed_bits: u8,
) !void {
    if (changed_bits == 0) return;
    const attrs = basic_comp.info.attributes;
    var list: std.ArrayList(pb.PlayerAttr) = .empty;
    if (changed_bits & 1 != 0) {
        try list.append(alloc.arena, .{
            .Key = .Exp,
            .ValueType = .Int32,
            .Value = .{ .Int32Value = attrs.exp },
        });
    }
    if (changed_bits & 2 != 0) {
        try list.append(alloc.arena, .{
            .Key = .Coin,
            .ValueType = .Int32,
            .Value = .{ .Int32Value = attrs.coin },
        });
    }
    if (changed_bits & 4 != 0) {
        try list.append(alloc.arena, .{
            .Key = .CashCoin,
            .ValueType = .Int32,
            .Value = .{ .Int32Value = attrs.cash_coin },
        });
    }
    if (changed_bits & 8 != 0) {
        try list.append(alloc.arena, .{
            .Key = .RareCoin,
            .ValueType = .Int32,
            .Value = .{ .Int32Value = attrs.rare_coin },
        });
    }
    if (list.items.len == 0) return;
    try conn.push(alloc.gpa, io, pb.PlayerAttrNotify{ .Attributes = list });
}

fn pushEnergyNotify(
    conn: *Connection,
    alloc: mem.Alloc,
    io: std.Io,
    reset_comp: *const PlayerResetComponent,
) !void {
    var update_info: std.ArrayList(pb.EnergyInfo) = .empty;
    try update_info.append(alloc.arena, .{
        .EnergyCount = reset_comp.info.waveplate,
        .LastRenewEnergyTime = clampTimestamp(reset_comp.info.last_energy_renew),
        .EnergyType = item_waveplate,
    });
    try update_info.append(alloc.arena, .{
        .EnergyCount = reset_comp.info.waveplate_overflow,
        .LastRenewEnergyTime = clampTimestamp(reset_comp.info.last_overflow_renew),
        .EnergyType = item_overflow,
    });
    try conn.push(alloc.gpa, io, pb.EnergyUpdateNotify{ .UpdateInfo = update_info });
}

fn setNormalEntry(list: *std.ArrayList(pb.NormalItem), alloc: std.mem.Allocator, id: i32, count: i32) !void {
    for (list.items) |*item| {
        if (item.Id == id) {
            item.Count = count;
            return;
        }
    }
    try list.append(alloc, .{ .Id = id, .Count = count, .ExpireTime = 0 });
}

fn findContentRow(assets: *const Assets, item_id: i32, index: i64) ?ItemExchangeContent {
    var best: ?ItemExchangeContent = null;
    var best_times: i64 = std.math.minInt(i64);
    for (assets.tables.item_exchange_content.items) |row| {
        if (row.ItemId != item_id) continue;
        if (@as(i64, row.Times) > index) continue;
        if (best == null or @as(i64, row.Times) >= best_times) {
            best = row;
            best_times = row.Times;
        }
    }
    return best;
}

fn saveBasic(alloc: mem.Alloc, fs: *FileSystem, basic_comp: *PlayerBasicComponent) !void {
    const path = try std.fmt.allocPrint(alloc.arena, "player/{}/basic_info", .{basic_comp.player_id});
    try comp_util.saveStruct(fs, basic_comp.info, path, alloc.arena);
}

fn saveInventory(alloc: mem.Alloc, fs: *FileSystem, inventory_comp: *PlayerInventoryComponent) !void {
    const path = try std.fmt.allocPrint(alloc.arena, "player/{}/{s}", .{
        inventory_comp.player_id,
        InventoryInfo.data_path,
    });
    try comp_util.saveStruct(fs, inventory_comp.info, path, alloc.arena);
}

pub fn onItemExchangeInfoRequest(
    txn: *Transaction(pb.ItemExchangeInfoRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    item_exchange_comp: *PlayerItemExchangeComponent,
) !void {
    const now = nowSeconds(io);
    const day = DailyResetScheduler.dayIndex(now);
    if (item_exchange_comp.info.ensureDay(day)) {
        item_exchange_comp.save(fs, alloc.arena) catch |err| {
            log.err("failed to save item exchange daily state: {t}", .{err});
        };
    }

    var infos: std.ArrayList(pb.ItemExchangeInfo) = .empty;
    var seen: std.ArrayList(i32) = .empty;
    for (assets.tables.item_exchange_content.items) |row| {
        if (row.ItemId <= 0) continue;
        var already = false;
        for (seen.items) |id| {
            if (id == row.ItemId) {
                already = true;
                break;
            }
        }
        if (already) continue;
        try seen.append(alloc.arena, row.ItemId);

        const entry = item_exchange_comp.info.get(row.ItemId);
        // Client wire mapping: field2=_9n(total times), field3=u9n(today times),
        // field4=Exs(total limit), field5=yxs(daily limit).
        try infos.append(alloc.arena, .{
            .ItemId = row.ItemId,
            .TodayTimes = entry.total_count,
            .TotalTimes = entry.today_count,
            .DailyLimit = 0,
            .TotalLimit = 0,
        });
    }

    txn.respond(.{ .ItemExchangeInfos = infos });
}

pub fn onItemExchangeRequest(
    txn: *Transaction(pb.ItemExchangeRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    reset_comp: *PlayerResetComponent,
    item_exchange_comp: *PlayerItemExchangeComponent,
) !void {
    const req = txn.message;
    if (req.ItemId <= 0 or req.Count <= 0 or @as(i64, req.Count) > max_exchange_count) {
        failExchange(txn, req, .ErrItemExchageParamError);
        return;
    }

    const now = nowSeconds(io);
    const day = DailyResetScheduler.dayIndex(now);
    if (item_exchange_comp.info.ensureDay(day)) {
        item_exchange_comp.save(fs, alloc.arena) catch |err| {
            log.err("failed to save item exchange daily state before exchange: {t}", .{err});
        };
    }

    const current = item_exchange_comp.info.get(req.ItemId);
    var costs: [16]struct { item_id: i32, amount: i64 } = undefined;
    var cost_len: usize = 0;
    var total_gain: i64 = 0;

    var step: i64 = 0;
    while (step < @as(i64, req.Count)) : (step += 1) {
        const index = @as(i64, @max(current.total_count, 0)) + step + 1;
        const row = findContentRow(assets, req.ItemId, index) orelse {
            failExchange(txn, req, .ErrItemExchageConfigNotFound);
            return;
        };
        if (row.GainCount > 0) {
            total_gain += row.GainCount;
            if (total_gain > std.math.maxInt(i32)) {
                failExchange(txn, req, .ErrItemExchageParamError);
                return;
            }
        }
        var it = row.Consume.map.iterator();
        while (it.next()) |kv| {
            const cost_id = kv.key_ptr.*;
            const cost_value = kv.value_ptr.*;
            if (cost_id <= 0 or cost_value <= 0) continue;
            var found = false;
            for (costs[0..cost_len]) |*bucket| {
                if (bucket.item_id == cost_id) {
                    bucket.amount += cost_value;
                    found = true;
                    break;
                }
            }
            if (!found) {
                if (cost_len >= costs.len) {
                    failExchange(txn, req, .ErrItemExchageParamError);
                    return;
                }
                costs[cost_len] = .{ .item_id = cost_id, .amount = cost_value };
                cost_len += 1;
            }
        }
    }
    if (total_gain <= 0) {
        failExchange(txn, req, .ErrItemExchageParamError);
        return;
    }

    if (reset_comp.info.applyEnergyRegen(
        now,
        assets.tables.common_params.renew_energy_timespan,
        assets.tables.common_params.renew_energy_limit,
        assets.tables.common_params.store_energy_timespan,
        assets.tables.common_params.store_energy_limit,
    )) {
        reset_comp.save(fs, alloc.arena) catch |err| {
            log.err("failed to save energy regen before item exchange: {t}", .{err});
        };
    }

    for (costs[0..cost_len]) |cost| {
        if (cost.amount <= 0) continue;
        if (cost.amount > std.math.maxInt(i32)) {
            failExchange(txn, req, .ErrItemExchageParamError);
            return;
        }
        if (basicBalance(basic_comp, cost.item_id) != null) {
            const have = basicBalance(basic_comp, cost.item_id).?;
            if (@as(i64, have) < cost.amount) {
                failExchange(txn, req, .ErrNotEnoughItem);
                return;
            }
        } else if (cost.item_id == item_waveplate) {
            if (@as(i64, reset_comp.info.waveplate) < cost.amount) {
                failExchange(txn, req, .ErrNotEnoughItem);
                return;
            }
        } else if (cost.item_id == item_overflow) {
            if (@as(i64, reset_comp.info.waveplate_overflow) < cost.amount) {
                failExchange(txn, req, .ErrNotEnoughItem);
                return;
            }
        } else {
            if (@as(i64, inventory_comp.info.normalItemCount(cost.item_id)) < cost.amount) {
                failExchange(txn, req, .ErrNotEnoughItem);
                return;
            }
        }
    }

    var attrs_changed: u8 = 0;
    var basic_changed = false;
    var inventory_changed = false;
    var reset_changed = false;
    var energy_changed = false;
    var normal_updates: std.ArrayList(pb.NormalItem) = .empty;
    var normal_adds: std.ArrayList(pb.NormalItem) = .empty;

    for (costs[0..cost_len]) |cost| {
        if (cost.amount <= 0) continue;
        if (basicBalance(basic_comp, cost.item_id) != null) {
            if (!deductBasic(basic_comp, cost.item_id, cost.amount)) {
                failExchange(txn, req, .ErrNotEnoughItem);
                return;
            }
            attrs_changed |= attrBitForCurrency(cost.item_id);
            basic_changed = true;
        } else if (cost.item_id == item_waveplate) {
            const amount: i32 = @intCast(cost.amount);
            const spent = ResetInfo.spend(&reset_comp.info, amount, now);
            if (spent < amount) {
                failExchange(txn, req, .ErrNotEnoughItem);
                return;
            }
            reset_changed = true;
            energy_changed = true;
        } else if (cost.item_id == item_overflow) {
            reset_comp.info.waveplate_overflow -= @intCast(cost.amount);
            reset_comp.info.last_overflow_renew = now;
            reset_changed = true;
            energy_changed = true;
        } else {
            const amount: i32 = @intCast(cost.amount);
            if (!(try InventoryInfo.consumeNormalItem(&inventory_comp.info, alloc.gpa, cost.item_id, amount))) {
                failExchange(txn, req, .ErrNotEnoughItem);
                return;
            }
            inventory_changed = true;
            try setNormalEntry(&normal_updates, alloc.arena, cost.item_id, inventory_comp.info.normalItemCount(cost.item_id));
        }
    }

    if (basicBalance(basic_comp, req.ItemId) != null) {
        if (!addBasic(basic_comp, req.ItemId, total_gain)) {
            failExchange(txn, req, .ErrItemExchageParamError);
            return;
        }
        attrs_changed |= attrBitForCurrency(req.ItemId);
        basic_changed = true;
    } else if (req.ItemId == item_waveplate) {
        reset_comp.info.waveplate += @intCast(total_gain);
        reset_changed = true;
        energy_changed = true;
    } else if (req.ItemId == item_overflow) {
        reset_comp.info.waveplate_overflow += @intCast(total_gain);
        reset_changed = true;
        energy_changed = true;
    } else {
        const old_count = inventory_comp.info.normalItemCount(req.ItemId);
        try InventoryInfo.addNormalItem(&inventory_comp.info, alloc.gpa, req.ItemId, @intCast(total_gain));
        inventory_changed = true;
        const new_count = inventory_comp.info.normalItemCount(req.ItemId);
        if (old_count == 0) {
            try setNormalEntry(&normal_adds, alloc.arena, req.ItemId, new_count);
        } else {
            try setNormalEntry(&normal_updates, alloc.arena, req.ItemId, new_count);
        }
    }

    item_exchange_comp.info.add(alloc.gpa, req.ItemId, req.Count) catch |err| {
        log.err("failed to record item exchange count: {t}", .{err});
        return err;
    };

    if (basic_changed) {
        saveBasic(alloc, fs, basic_comp) catch |err| {
            log.err("failed to save basic info after item exchange: {t}", .{err});
        };
    }
    if (inventory_changed) {
        saveInventory(alloc, fs, inventory_comp) catch |err| {
            log.err("failed to save inventory after item exchange: {t}", .{err});
        };
    }
    if (reset_changed) {
        reset_comp.save(fs, alloc.arena) catch |err| {
            log.err("failed to save reset info after item exchange: {t}", .{err});
        };
    }
    item_exchange_comp.save(fs, alloc.arena) catch |err| {
        log.err("failed to save item exchange state: {t}", .{err});
    };

    if (attrs_changed != 0) {
        pushBasicAttrs(txn.conn, alloc, io, basic_comp, attrs_changed) catch |err| {
            log.err("failed to push attr notify after item exchange: {t}", .{err});
        };
    }
    if (normal_updates.items.len != 0) {
        txn.conn.push(alloc.gpa, io, pb.NormalItemUpdateNotify{
            .NormalItemList = normal_updates,
            .NoTips = false,
        }) catch |err| {
            log.err("failed to push normal item update after item exchange: {t}", .{err});
        };
    }
    if (normal_adds.items.len != 0) {
        txn.conn.push(alloc.gpa, io, pb.NormalItemAddNotify{
            .NormalItemList = normal_adds,
            .NoTips = false,
            .Reason = 0,
        }) catch |err| {
            log.err("failed to push normal item add after item exchange: {t}", .{err});
        };
    }
    if (energy_changed) {
        pushEnergyNotify(txn.conn, alloc, io, reset_comp) catch |err| {
            log.err("failed to push energy notify after item exchange: {t}", .{err});
        };
    }

    txn.respond(.{
        .ErrorCode = .Success,
        .ItemId = req.ItemId,
        .GainCount = @intCast(total_gain),
    });
}

fn failExchange(txn: anytype, req: pb.ItemExchangeRequest, code: pb.ErrorCode) void {
    txn.respond(.{ .ErrorCode = code, .ItemId = req.ItemId, .GainCount = 0 });
}
