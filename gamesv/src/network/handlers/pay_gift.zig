const std = @import("std");
const pb = @import("proto").pb;
const mem = @import("../../mem.zig");
const Transaction = @import("../handlers.zig").Transaction;
const Assets = @import("../../data/Assets.zig");
const common = @import("common");
const FileSystem = common.FileSystem;
const PlayerBasicComponent = @import("../../logic/component/player/PlayerBasicComponent.zig");
const PlayerInventoryComponent = @import("../../logic/component/player/PlayerInventoryComponent.zig");
const week_card = @import("../../logic/helpers/week_card.zig");
const month_card = @import("../../logic/helpers/month_card.zig");
const MonthCardState = @import("../../fs/MonthCardState.zig");
const Reward = @import("../../logic/helpers/reward.zig");

const log = std.log.scoped(.pay_gift);

fn nowSeconds(io: std.Io) i64 {
    const clock: std.Io.Clock = .real;
    return clock.now(io).toSeconds();
}

fn findPay(assets: *const Assets, pay_id: i32) ?Assets.DataTables.Pay {
    var fallback: ?Assets.DataTables.Pay = null;
    for (assets.tables.pay.items) |row| {
        if (row.PayId != pay_id) continue;
        if (std.mem.eql(u8, row.Region, "China")) return row;
        if (fallback == null) fallback = row;
    }
    return fallback;
}

fn findMonthCardPay(assets: *const Assets) ?Assets.DataTables.Pay {
    var fallback: ?Assets.DataTables.Pay = null;
    for (assets.tables.pay.items) |row| {
        if (!std.mem.endsWith(u8, row.ProductId, ".month")) continue;
        if (std.mem.eql(u8, row.Region, "China")) return row;
        if (fallback == null) fallback = row;
    }
    if (fallback != null) return fallback;
    return findPay(assets, 15);
}

pub fn onPayGiftListRequest(
    txn: *Transaction(pb.PayGiftListRequest),
    assets: *const Assets,
    alloc: mem.Alloc,
    io: std.Io,
) !void {
    const now = nowSeconds(io);
    var gifts: std.ArrayList(pb.PayGiftInfo) = .empty;
    for (assets.tables.pay_gift.items) |row| {
        const is_week_card = week_card.findWeekCardByPayGift(assets, row.Id) != null;
        const is_month_card = month_card.isMonthCardPayGift(assets, row.Id);
        const pay = if (is_month_card)
            findMonthCardPay(assets)
        else
            findPay(assets, row.Id);
        try gifts.append(alloc.arena, .{
            .Id = row.Id,
            .PayId = if (pay) |p| p.PayId else 0,
            .ItemId = row.ItemId,
            .ItemCount = 1,
            .ProductId = if (pay) |p| p.ProductId else "",
            .Amount = if (pay) |p| try std.fmt.allocPrint(alloc.arena, "{d}", .{p.Amount}) else "",
            .Type = if (is_week_card) 7 else 3,
            .BeginTime = if (is_week_card) now - 86400 else 0,
            .EndTime = if (is_week_card) now + 365 * 86400 else 0,
            .IsCanBuy = pay != null,
            .ShopId = 3,
        });
    }

    txn.respond(.{
        .Gifts = gifts,
        .Version = if (txn.message.Version.len > 0) txn.message.Version else "1",
        .ErrorCode = .Success,
    });
}

pub fn onPayGiftOrderRequest(
    txn: *Transaction(pb.PayGiftOrderRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
) !void {
    if (month_card.isMonthCardPayGift(assets, txn.message.GoodsId)) {
        const now = nowSeconds(io);
        const state = month_card.loadState(fs, alloc.arena, basic_comp.player_id) catch |err| blk: {
            log.warn("failed to load month card state for player {d}: {t}", .{ basic_comp.player_id, err });
            break :blk MonthCardState{};
        };
        const max_days = assets.tables.common_params.MonthCardMaxDays;
        if (max_days > 0) {
            const current_days = month_card.remainingDays(state, now);
            var add_days: i64 = 30;
            if (month_card.purchaseConfig(assets)) |cfg| {
                if (cfg.Days > 0) add_days = cfg.Days;
            }
            const active_remaining: i64 = if (current_days < 0) 0 else current_days;
            if (current_days >= max_days or active_remaining + add_days > max_days) {
                txn.respond(.{
                    .ErrorCode = .ErrMonthCardDaysMax,
                    .PayParams = "",
                    .OrderId = "0",
                });
                return;
            }
        }
        const next_state = month_card.addDays(assets, state, now);
        month_card.saveState(fs, alloc.arena, basic_comp.player_id, next_state) catch |err| {
            log.err("failed to save month card state for player {d}: {t}", .{ basic_comp.player_id, err });
            txn.respond(.{
                .ErrorCode = .InternalError,
                .PayParams = "",
                .OrderId = "0",
            });
            return;
        };
        const days = month_card.remainingDays(next_state, now);
        if (month_card.purchaseConfig(assets)) |cfg| {
            if (cfg.ItemId > 0 and cfg.Count > 0) {
                Reward.grantItem(
                    fs,
                    txn.conn,
                    io,
                    alloc,
                    assets,
                    inventory_comp,
                    basic_comp,
                    cfg.ItemId,
                    cfg.Count,
                ) catch |err| {
                    log.err("failed to grant month card once reward for player {d}: {t}", .{
                        basic_comp.player_id,
                        err,
                    });
                };
            }
            txn.conn.push(alloc.gpa, io, month_card.buildBuyNotify(days, cfg.ItemId, cfg.Count)) catch |err| {
                log.warn("failed to push month card buy notify: {t}", .{err});
            };
        }
    }

    if (week_card.findWeekCardByPayGift(assets, txn.message.GoodsId)) |cfg| {
        const now = nowSeconds(io);
        const state = week_card.loadState(fs, alloc.arena, basic_comp.player_id) catch |err| {
            log.err("failed to load week card state for player {d}: {t}", .{ basic_comp.player_id, err });
            txn.respond(.{
                .ErrorCode = .WeekCardNoConfig,
                .PayParams = "",
                .OrderId = "0",
            });
            return;
        };
        const already_active = if (state.findCard(cfg.Id)) |card| card.end_ts > now else false;
        if (!already_active) {
            const next_state = week_card.activateCard(
                alloc.arena,
                assets,
                fs,
                basic_comp.player_id,
                state,
                cfg.Id,
                now,
            ) catch |err| {
                log.err("failed to activate week card {d} for player {d}: {t}", .{
                    cfg.Id,
                    basic_comp.player_id,
                    err,
                });
                txn.respond(.{
                    .ErrorCode = .WeekCardNoConfig,
                    .PayParams = "",
                    .OrderId = "0",
                });
                return;
            };
            if (week_card.buildNotify(alloc.arena, assets, next_state, now)) |payload| {
                txn.conn.push(alloc.gpa, io, payload) catch |err| {
                    log.warn("failed to push week card activation: {t}", .{err});
                };
            } else |err| {
                log.warn("failed to build week card activation notify: {t}", .{err});
            }
        }
    }

    txn.respond(.{
        .ErrorCode = .Success,
        .PayParams = "",
        .OrderId = "0",
    });
}
