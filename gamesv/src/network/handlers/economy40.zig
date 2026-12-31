const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const mem = @import("../../mem.zig");
const Assets = @import("../../data/Assets.zig");
const Connection = @import("../../network/Connection.zig");
const Transaction = @import("../handlers.zig").Transaction;
const PlayerBasicComponent = @import("../../logic/component/player/PlayerBasicComponent.zig");
const PlayerInventoryComponent = @import("../../logic/component/player/PlayerInventoryComponent.zig");
const PlayerResetComponent = @import("../../logic/component/player/PlayerResetComponent.zig");
const PlayerItemExchangeComponent = @import("../../logic/component/player/PlayerItemExchangeComponent.zig");
const ResetInfo = @import("../../fs/ResetInfo.zig");
const InventoryInfo = @import("../../fs/InventoryInfo.zig");
const ItemExchangeInfo = @import("../../fs/ItemExchangeInfo.zig");
const ItemExchangeContent = @import("../../data/tables/ItemExchangeContent.zig");
const DailyResetScheduler = @import("../../logic/schedulers/DailyResetScheduler.zig");
const item_txn = @import("../../logic/helpers/item_txn.zig");
const file_util = @import("../../fs/file_util.zig");
const log_capture = @import("../../log_capture.zig");

const FileSystem = common.FileSystem;

const item_waveplate: i32 = 5;
const item_overflow: i32 = 6;
const max_exchange_count: i64 = 99999;
const day_ms_anchor: i64 = 4 * 60 * 60;

fn nowSeconds(io: std.Io) i64 {
    return (std.Io.Clock.real).now(io).toSeconds();
}

fn clampTimestamp(unix_seconds: i64) i32 {
    if (unix_seconds <= 0) return 0;
    return std.math.cast(i32, unix_seconds) orelse std.math.maxInt(i32);
}

fn energyList(alloc: mem.Alloc, reset_info: ResetInfo) !std.ArrayList(pb.EnergyInfo) {
    var list: std.ArrayList(pb.EnergyInfo) = .empty;
    try list.append(alloc.arena, .{
        .EnergyCount = reset_info.waveplate,
        .LastRenewEnergyTime = clampTimestamp(reset_info.last_energy_renew),
        .EnergyType = item_waveplate,
    });
    try list.append(alloc.arena, .{
        .EnergyCount = reset_info.waveplate_overflow,
        .LastRenewEnergyTime = clampTimestamp(reset_info.last_overflow_renew),
        .EnergyType = item_overflow,
    });
    return list;
}

fn pushEnergy(conn: *Connection, alloc: mem.Alloc, io: std.Io, reset_info: ResetInfo) void {
    const list = energyList(alloc, reset_info) catch return;
    conn.push(alloc.gpa, io, pb.EnergyUpdateNotify{ .UpdateInfo = list }) catch |err|
        log_capture.err(.economy40, "failed to push energy update notify: {t}", .{err});
}

pub fn onWaveplateSpendRequest(
    txn: *Transaction(pb.WaveplateSpendRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    reset_comp: *PlayerResetComponent,
) !void {
    const amount = txn.message.Amount;
    if (amount <= 0) {
        txn.respond(.{ .ErrorCode = .RequestParamError });
        return;
    }
    const now = nowSeconds(io);
    const common_params = assets.tables.common_params;
    var next = reset_comp.info;
    _ = ResetInfo.applyEnergyRegen(
        &next,
        now,
        common_params.renew_energy_timespan,
        common_params.renew_energy_limit,
        common_params.store_energy_timespan,
        common_params.store_energy_limit,
    );
    const spent = ResetInfo.spend(&next, amount, now);
    if (spent < amount) {
        txn.respond(.{ .ErrorCode = .EnergyNotEnough });
        return;
    }
    const save: FileSystem.Save = .{
        .path = try std.fmt.allocPrint(alloc.arena, "player/{d}/{s}", .{ reset_comp.player_id, ResetInfo.data_path }),
        .content = try file_util.serializeZon(alloc.arena, next),
    };
    fs.writeRewards(&.{save}) catch |err| {
        log_capture.err(.economy40, "failed to commit waveplate spend for player {d}: {t}", .{ reset_comp.player_id, err });
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };
    reset_comp.info = next;
    pushEnergy(txn.conn, alloc, io, reset_comp.info);
    txn.respond(.{
        .ErrorCode = .Success,
        .SyncInfo = try energyList(alloc, reset_comp.info),
        .WaveplateSpentToday = reset_comp.info.waveplate_spent_today,
    });
}

fn findContentRow(assets: *const Assets, item_id: i32, index: i64) ?ItemExchangeContent {
    var best: ?ItemExchangeContent = null;
    var best_times: i64 = std.math.minInt(i64);
    var max_times: i64 = std.math.minInt(i64);
    for (assets.tables.item_exchange_content.items) |row| {
        if (row.ItemId != item_id) continue;
        if (@as(i64, row.Times) > max_times) max_times = row.Times;
        if (@as(i64, row.Times) > index) continue;
        if (best == null or @as(i64, row.Times) >= best_times) {
            best = row;
            best_times = row.Times;
        }
    }
    if (best != null and index > max_times) return null;
    return best;
}

fn satAdd(value: i32, delta: i32) i32 {
    return std.math.add(i32, value, delta) catch std.math.maxInt(i32);
}

fn basicBalance(basic_comp: *const PlayerBasicComponent, id: i32) ?i32 {
    const attrs = basic_comp.info.attributes;
    return switch (id) {
        1 => attrs.exp,
        2 => attrs.coin,
        3 => attrs.cash_coin,
        4 => attrs.rare_coin,
        else => null,
    };
}

const Cost = struct { item_id: i32, amount: i64 };

/// 4.0 dropped the 3.8 ItemExchangeRequest wire message while keeping the
/// ItemExchangeContent/Limit tables. This restores the exchange with the 3.8
/// semantics on the 4.0 tables, committed as one atomic writeRewards batch.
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
    if (req.ItemId <= 0 or req.ExchangeTimes <= 0 or @as(i64, req.ExchangeTimes) > max_exchange_count) {
        txn.respond(.{ .ErrorCode = .ErrItemExchageParamError, .ItemId = req.ItemId });
        return;
    }
    const now = nowSeconds(io);
    const day = DailyResetScheduler.dayIndex(now);
    const state_before = item_exchange_comp.info;
    const same_day = state_before.last_day == day;
    const current = state_before.get(req.ItemId);
    const current_total: i64 = @max(current.total_count, 0);

    var costs: [16]Cost = undefined;
    var cost_len: usize = 0;
    var total_gain: i64 = 0;
    var step: i64 = 0;
    while (step < @as(i64, req.ExchangeTimes)) : (step += 1) {
        const index = current_total + step + 1;
        const row = findContentRow(assets, req.ItemId, index) orelse {
            txn.respond(.{ .ErrorCode = .ErrItemExchageConfigNotFound, .ItemId = req.ItemId });
            return;
        };
        if (row.GainCount > 0) {
            total_gain += row.GainCount;
            if (total_gain > std.math.maxInt(i32) or total_gain <= 0) {
                txn.respond(.{ .ErrorCode = .ErrItemExchageParamError, .ItemId = req.ItemId });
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
                    bucket.amount = std.math.add(i64, bucket.amount, cost_value) catch {
                        txn.respond(.{ .ErrorCode = .ErrItemExchageParamError, .ItemId = req.ItemId });
                        return;
                    };
                    found = true;
                    break;
                }
            }
            if (!found) {
                if (cost_len >= costs.len) {
                    txn.respond(.{ .ErrorCode = .ErrItemExchageParamError, .ItemId = req.ItemId });
                    return;
                }
                costs[cost_len] = .{ .item_id = cost_id, .amount = cost_value };
                cost_len += 1;
            }
        }
    }
    if (total_gain <= 0) {
        txn.respond(.{ .ErrorCode = .ErrItemExchageParamError, .ItemId = req.ItemId });
        return;
    }

    const common_params = assets.tables.common_params;
    var next_reset = reset_comp.info;
    var reset_changed = ResetInfo.applyEnergyRegen(
        &next_reset,
        now,
        common_params.renew_energy_timespan,
        common_params.renew_energy_limit,
        common_params.store_energy_timespan,
        common_params.store_energy_limit,
    );

    for (costs[0..cost_len]) |cost| {
        if (cost.amount <= 0) continue;
        if (cost.amount > std.math.maxInt(i32)) {
            txn.respond(.{ .ErrorCode = .ErrItemExchageParamError, .ItemId = req.ItemId });
            return;
        }
        if (basicBalance(basic_comp, cost.item_id)) |have| {
            if (@as(i64, have) < cost.amount) {
                txn.respond(.{ .ErrorCode = .ErrNotEnoughItem, .ItemId = req.ItemId });
                return;
            }
        } else if (cost.item_id == item_waveplate) {
            if (@as(i64, next_reset.waveplate) < cost.amount) {
                txn.respond(.{ .ErrorCode = .ErrNotEnoughItem, .ItemId = req.ItemId });
                return;
            }
        } else if (cost.item_id == item_overflow) {
            if (@as(i64, next_reset.waveplate_overflow) < cost.amount) {
                txn.respond(.{ .ErrorCode = .ErrNotEnoughItem, .ItemId = req.ItemId });
                return;
            }
        } else if (@as(i64, inventory_comp.info.normalItemCount(cost.item_id)) < cost.amount) {
            txn.respond(.{ .ErrorCode = .ErrNotEnoughItem, .ItemId = req.ItemId });
            return;
        }
    }

    var txn_consumes: std.ArrayList(item_txn.Item) = .empty;
    for (costs[0..cost_len]) |cost| {
        if (cost.amount <= 0) continue;
        const amount: i32 = @intCast(cost.amount);
        if (cost.item_id == item_waveplate) {
            if (ResetInfo.spend(&next_reset, amount, now) < amount) {
                txn.respond(.{ .ErrorCode = .ErrNotEnoughItem, .ItemId = req.ItemId });
                return;
            }
            reset_changed = true;
        } else if (cost.item_id == item_overflow) {
            next_reset.waveplate_overflow -= amount;
            next_reset.last_overflow_renew = now;
            reset_changed = true;
        } else {
            try txn_consumes.append(alloc.arena, .{ .id = cost.item_id, .count = amount });
        }
    }

    const gain_i32: i32 = @intCast(total_gain);
    var txn_grants: std.ArrayList(item_txn.Item) = .empty;
    if (req.ItemId == item_waveplate) {
        next_reset.waveplate = satAdd(next_reset.waveplate, gain_i32);
        reset_changed = true;
    } else if (req.ItemId == item_overflow) {
        next_reset.waveplate_overflow = satAdd(next_reset.waveplate_overflow, gain_i32);
        reset_changed = true;
    } else {
        try txn_grants.append(alloc.arena, .{ .id = req.ItemId, .count = gain_i32 });
    }

    // Stage the next exchange state in gpa memory so it can become the live
    // slice after the transaction commits.
    var has_entry = false;
    for (state_before.entries) |entry| {
        if (entry.item_id == req.ItemId) {
            has_entry = true;
            break;
        }
    }
    const next_entries = try alloc.gpa.alloc(ItemExchangeInfo.Entry, state_before.entries.len + @as(usize, if (has_entry) 0 else 1));
    errdefer alloc.gpa.free(next_entries);
    var write_index: usize = 0;
    var updated = false;
    for (state_before.entries) |entry| {
        var next_entry = entry;
        if (!same_day) next_entry.today_count = 0;
        if (next_entry.item_id == req.ItemId) {
            next_entry.today_count = satAdd(next_entry.today_count, req.ExchangeTimes);
            next_entry.total_count = satAdd(next_entry.total_count, req.ExchangeTimes);
            updated = true;
        }
        next_entries[write_index] = next_entry;
        write_index += 1;
    }
    if (!updated) {
        next_entries[write_index] = .{
            .item_id = req.ItemId,
            .today_count = req.ExchangeTimes,
            .total_count = req.ExchangeTimes,
        };
        write_index += 1;
    }
    var next_exchange = state_before;
    next_exchange.entries = next_entries[0..write_index];
    next_exchange.last_day = day;

    var extra_saves: std.ArrayList(FileSystem.Save) = .empty;
    try extra_saves.append(alloc.arena, .{
        .path = try std.fmt.allocPrint(alloc.arena, "player/{d}/{s}", .{ item_exchange_comp.player_id, ItemExchangeInfo.data_path }),
        .content = try file_util.serializeZon(alloc.arena, next_exchange),
    });
    if (reset_changed) try extra_saves.append(alloc.arena, .{
        .path = try std.fmt.allocPrint(alloc.arena, "player/{d}/{s}", .{ reset_comp.player_id, ResetInfo.data_path }),
        .content = try file_util.serializeZon(alloc.arena, next_reset),
    });

    const result = item_txn.transact(
        alloc,
        fs,
        txn.conn,
        io,
        assets,
        inventory_comp,
        basic_comp,
        txn_consumes.items,
        txn_grants.items,
        extra_saves.items,
    ) catch |err| {
        alloc.gpa.free(next_entries);
        log_capture.err(.economy40, "failed to commit item exchange for player {d}: {t}", .{ basic_comp.player_id, err });
        txn.respond(.{
            .ErrorCode = if (err == error.ConsumeNotEnough) .ErrNotEnoughItem else .InternalError,
            .ItemId = req.ItemId,
        });
        return;
    };
    _ = result;

    if (state_before.entries.len != 0) alloc.gpa.free(state_before.entries);
    item_exchange_comp.info.entries = next_entries[0..write_index];
    item_exchange_comp.info.last_day = day;
    if (reset_changed) {
        reset_comp.info = next_reset;
        pushEnergy(txn.conn, alloc, io, reset_comp.info);
    }

    const final_count: i32 = if (basicBalance(basic_comp, req.ItemId)) |value|
        value
    else if (req.ItemId == item_waveplate)
        reset_comp.info.waveplate
    else if (req.ItemId == item_overflow)
        reset_comp.info.waveplate_overflow
    else
        inventory_comp.info.normalItemCount(req.ItemId);

    txn.respond(.{
        .ErrorCode = .Success,
        .ItemId = req.ItemId,
        .ItemCount = final_count,
    });
}
