const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const mem = @import("../../mem.zig");
const Transaction = @import("../handlers.zig").Transaction;
const Connection = @import("../../network/Connection.zig");
const Assets = @import("../../data/Assets.zig");
const ShopFixed = @import("../../data/tables/ShopFixed.zig");
const PlayerBasicComponent = @import("../../logic/component/player/PlayerBasicComponent.zig");
const PlayerInventoryComponent = @import("../../logic/component/player/PlayerInventoryComponent.zig");
const PlayerResetComponent = @import("../../logic/component/player/PlayerResetComponent.zig");
const PlayerShopComponent = @import("../../logic/component/player/PlayerShopComponent.zig");
const InventoryInfo = @import("../../fs/InventoryInfo.zig");
const ResetInfo = @import("../../fs/ResetInfo.zig");
const condition_eval = @import("../../logic/helpers/condition_eval.zig");
const comp_util = @import("../../logic/component/comp_util.zig");

const FileSystem = common.FileSystem;
const log = std.log.scoped(.shop_handler);

pub const shop_version = "1";
pub const power_item_id: i32 = 10800;
pub const waveplate_per_power_item_default: i32 = 60;

const currency_exp: i32 = 1;
const currency_coin: i32 = 2;
const currency_cash_coin: i32 = 3;
const currency_rare_coin: i32 = 4;
const item_waveplate: i32 = 5;
const item_overflow: i32 = 6;

fn nowSeconds(io: std.Io) i64 {
    return (std.Io.Clock.real).now(io).toSeconds();
}

fn clampTimestamp(unix_seconds: i64) i32 {
    if (unix_seconds <= 0) return 0;
    return std.math.cast(i32, unix_seconds) orelse std.math.maxInt(i32);
}

pub fn buildCtx(
    assets: *const Assets,
    basic_comp: *const PlayerBasicComponent,
    inventory_comp: *const PlayerInventoryComponent,
    shop_comp: *const PlayerShopComponent,
) condition_eval.Ctx {
    return .{
        .assets = assets,
        .basic_comp = basic_comp,
        .inventory_comp = inventory_comp,
        .shop_comp = shop_comp,
    };
}

fn jsonInt(value: std.json.Value) ?i32 {
    return switch (value) {
        .integer => |number| std.math.cast(i32, number),
        .float => |number| blk: {
            if (number < @as(f64, @floatFromInt(std.math.minInt(i32))) or
                number > @as(f64, @floatFromInt(std.math.maxInt(i32))))
            {
                break :blk null;
            }
            break :blk @intFromFloat(number);
        },
        .string => |text| std.fmt.parseInt(i32, text, 10) catch null,
        .number_string => |text| std.fmt.parseInt(i32, text, 10) catch null,
        else => null,
    };
}

fn priceList(alloc: std.mem.Allocator, value: std.json.Value) !std.ArrayList(pb.ShopPriceInfo) {
    var list: std.ArrayList(pb.ShopPriceInfo) = .empty;
    const obj = switch (value) {
        .object => |object| object,
        else => return list,
    };
    var iterator = obj.iterator();
    while (iterator.next()) |entry| {
        const id = std.fmt.parseInt(i32, entry.key_ptr.*, 10) catch continue;
        const amount = jsonInt(entry.value_ptr.*) orelse continue;
        if (id <= 0 or amount <= 0) continue;
        try list.append(alloc, .{ .ijn = id, .Wqs = amount });
    }
    return list;
}

fn priceFor(row: ShopFixed, currency_id: i32) ?i32 {
    const obj = switch (row.Price) {
        .object => |object| object,
        else => return null,
    };
    var iterator = obj.iterator();
    while (iterator.next()) |entry| {
        const id = std.fmt.parseInt(i32, entry.key_ptr.*, 10) catch continue;
        if (id != currency_id) continue;
        const amount = jsonInt(entry.value_ptr.*) orelse return null;
        if (amount <= 0) return null;
        return amount;
    }
    return null;
}

pub fn waveplateGainPerPowerItem(assets: *const Assets) i32 {
    for (assets.tables.shop_fixed.items) |row| {
        if (row.ItemId != item_waveplate or row.ItemNum <= 0) continue;
        const price = priceFor(row, power_item_id) orelse continue;
        if (price <= 0) continue;
        return @max(@divTrunc(row.ItemNum, price), 1);
    }
    return waveplate_per_power_item_default;
}

fn conditionMet(ctx: condition_eval.Ctx, group_id: i32) bool {
    if (group_id == 0) return true;
    return condition_eval.evaluateGroup(ctx, group_id);
}

fn buildShopInfo(
    alloc: std.mem.Allocator,
    assets: *const Assets,
    shop_comp: *const PlayerShopComponent,
    ctx: condition_eval.Ctx,
    shop_id: i32,
) !?pb.ShopInfo {
    _ = assets.tables.shop_info.getDataById(shop_id) orelse return null;

    var items: std.ArrayList(pb.ShopItemInfo) = .empty;
    for (assets.tables.shop_fixed.items) |row| {
        if (row.ShopId != shop_id) continue;
        if (!row.Show) continue;
        if (!conditionMet(ctx, row.VisableCondition)) continue;

        const locked = !conditionMet(ctx, row.CondId) or !conditionMet(ctx, row.DisableCondition);
        try items.append(alloc, .{
            .s5n = row.Id,
            .X7n = shop_comp.info.count(row.ShopId, row.Id),
            .Z6n = locked,
            .L8n = row.ItemId,
            .UVn = row.ItemNum,
            .Kqs = "",
            .Qqs = try priceList(alloc, row.Price),
            .cps = 0,
            .dps = 0,
            .Xqs = row.LimitNum,
            .Yqs = try priceList(alloc, row.OriginalPrice),
            .Jqs = row.Label,
            .zqs = row.SwitchText,
            .Zqs = row.PurchaseText,
            .Wj1 = row.CondId,
            .lZc = row.SortIndex,
        });
    }

    return .{
        .tjn = shop_id,
        .Lxs = 0,
        .eGs = items,
    };
}

pub fn pushEnergyNotify(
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

fn attrBitForCurrency(currency_id: i32) u8 {
    return switch (currency_id) {
        1 => 1,
        2 => 2,
        3 => 4,
        4 => 8,
        else => 0,
    };
}

fn deductCurrency(basic_comp: *PlayerBasicComponent, currency_id: i32, amount: i32) bool {
    if (amount <= 0) return false;
    const attrs = &basic_comp.info.attributes;
    switch (currency_id) {
        1 => {
            if (attrs.exp < amount) return false;
            attrs.exp -= amount;
        },
        2 => {
            if (attrs.coin < amount) return false;
            attrs.coin -= amount;
        },
        3 => {
            if (attrs.cash_coin < amount) return false;
            attrs.cash_coin -= amount;
        },
        4 => {
            if (attrs.rare_coin < amount) return false;
            attrs.rare_coin -= amount;
        },
        else => return false,
    }
    return true;
}

fn addCurrency(basic_comp: *PlayerBasicComponent, currency_id: i32, amount: i32) bool {
    if (amount <= 0) return false;
    const attrs = &basic_comp.info.attributes;
    // Saturating: buying a large stack used to overflow i32 and wrap the
    // balance negative (a crash on the next spend check).
    switch (currency_id) {
        1 => attrs.exp +|= amount,
        2 => attrs.coin +|= amount,
        3 => attrs.cash_coin +|= amount,
        4 => attrs.rare_coin +|= amount,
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

fn setNormalEntry(list: *std.ArrayList(pb.NormalItem), alloc: std.mem.Allocator, id: i32, count: i32) !void {
    for (list.items) |*item| {
        if (item.Id == id) {
            item.Count = count;
            return;
        }
    }
    try list.append(alloc, .{ .Id = id, .Count = count, .ExpireTime = 0 });
}

fn failBuy(
    txn: anytype,
    shop_comp: *const PlayerShopComponent,
    req: pb.ShopBuyRequest,
    error_code: pb.ErrorCode,
) void {
    txn.respond(.{
        .GoodsId = req.GoodsId,
        .ErrorCode = error_code,
        .ShopId = req.ShopId,
        .BuyCount = shop_comp.info.count(req.ShopId, req.GoodsId),
    });
}

pub fn onShopInfoRequest(
    txn: *Transaction(pb.ShopInfoRequest),
    alloc: mem.Alloc,
    assets: *const Assets,
    basic_comp: *const PlayerBasicComponent,
    inventory_comp: *const PlayerInventoryComponent,
    shop_comp: *const PlayerShopComponent,
) !void {
    _ = txn.message.Version;
    const ctx = buildCtx(assets, basic_comp, inventory_comp, shop_comp);
    var infos: std.ArrayList(pb.ShopInfo) = .empty;
    for (assets.tables.shop_info.items) |shop_cfg| {
        const info = try buildShopInfo(alloc.arena, assets, shop_comp, ctx, shop_cfg.Id) orelse continue;
        try infos.append(alloc.arena, info);
    }
    txn.respond(.{
        .ShopInfos = infos,
        .Version = shop_version,
        .ErrorCode = .Success,
    });
}

pub fn onShopUpdateRequest(
    txn: *Transaction(pb.ShopUpdateRequest),
    alloc: mem.Alloc,
    assets: *const Assets,
    basic_comp: *const PlayerBasicComponent,
    inventory_comp: *const PlayerInventoryComponent,
    shop_comp: *const PlayerShopComponent,
) !void {
    const ctx = buildCtx(assets, basic_comp, inventory_comp, shop_comp);
    const info = try buildShopInfo(alloc.arena, assets, shop_comp, ctx, txn.message.ShopId) orelse {
        txn.respond(.{ .ErrorCode = .ErrShopIdNotExit, .ShopInfo = null });
        return;
    };
    txn.respond(.{ .ErrorCode = .Success, .ShopInfo = info });
}

pub fn onShopBuyRequest(
    txn: *Transaction(pb.ShopBuyRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    reset_comp: *PlayerResetComponent,
    shop_comp: *PlayerShopComponent,
) !void {
    const req = txn.message;
    if (req.ShopId <= 0 or req.GoodsId <= 0 or req.BuyCount <= 0) {
        failBuy(txn, shop_comp, req, .ErrShopIlligalParam);
        return;
    }
    if (assets.tables.shop_info.getDataById(req.ShopId) == null) {
        failBuy(txn, shop_comp, req, .ErrShopIdNotExit);
        return;
    }
    const row = assets.tables.shop_fixed.getDataById(req.GoodsId) orelse {
        failBuy(txn, shop_comp, req, .ErrShopFixeNotExist);
        return;
    };
    if (row.ShopId != req.ShopId or !row.Show) {
        failBuy(txn, shop_comp, req, .ErrShopFixeNotExist);
        return;
    }
    if (row.ItemId <= 0 or row.ItemNum <= 0) {
        failBuy(txn, shop_comp, req, .ErrShopIlligalParam);
        return;
    }

    const ctx = buildCtx(assets, basic_comp, inventory_comp, shop_comp);
    if (!conditionMet(ctx, row.VisableCondition)) {
        failBuy(txn, shop_comp, req, .ErrShopGoodsVisibleCondition);
        return;
    }
    if (!conditionMet(ctx, row.CondId) or !conditionMet(ctx, row.DisableCondition)) {
        failBuy(txn, shop_comp, req, .ErrShopCondLimit);
        return;
    }

    const params = assets.tables.common_params;
    const single_limit: i32 = if (params.ShopSinglePurchaseLimit > 0) params.ShopSinglePurchaseLimit else 99999;
    if (req.BuyCount > single_limit) {
        failBuy(txn, shop_comp, req, .ErrShopIllegalBuyCount);
        return;
    }
    const bought = shop_comp.info.count(req.ShopId, req.GoodsId);
    if (row.LimitNum > 0 and @as(i64, bought) + @as(i64, req.BuyCount) > @as(i64, row.LimitNum)) {
        failBuy(txn, shop_comp, req, .ErrShopNumLimit);
        return;
    }

    const currency = if (req.ItemId > 0) req.ItemId else blk: {
        var first: i32 = 0;
        switch (row.Price) {
            .object => |object| {
                var iterator = object.iterator();
                while (iterator.next()) |entry| {
                    const id = std.fmt.parseInt(i32, entry.key_ptr.*, 10) catch continue;
                    first = id;
                    break;
                }
            },
            else => {},
        }
        break :blk first;
    };
    if (currency <= 0) {
        failBuy(txn, shop_comp, req, .ErrShopMoneyId);
        return;
    }
    const unit_price = priceFor(row, currency) orelse {
        failBuy(txn, shop_comp, req, .ErrShopMoneyId);
        return;
    };
    const total_cost_i64 = std.math.mul(i64, @as(i64, unit_price), @as(i64, req.BuyCount)) catch {
        failBuy(txn, shop_comp, req, .ErrShopBuyCountOverFlow);
        return;
    };
    const total_item_i64 = std.math.mul(i64, @as(i64, row.ItemNum), @as(i64, req.BuyCount)) catch {
        failBuy(txn, shop_comp, req, .ErrShopBuyCountOverFlow);
        return;
    };
    if (total_cost_i64 <= 0 or total_cost_i64 > std.math.maxInt(i32) or
        total_item_i64 <= 0 or total_item_i64 > std.math.maxInt(i32))
    {
        failBuy(txn, shop_comp, req, .ErrShopBuyCountOverFlow);
        return;
    }
    const total_cost: i32 = @intCast(total_cost_i64);
    const total_item: i32 = @intCast(total_item_i64);

    const now = nowSeconds(io);
    if (reset_comp.info.applyEnergyRegen(
        now,
        params.renew_energy_timespan,
        params.renew_energy_limit,
        params.store_energy_timespan,
        params.store_energy_limit,
    )) {
        reset_comp.save(fs, alloc.arena) catch |err| {
            log.err("failed to save energy regen before shop buy: {t}", .{err});
        };
    }

    const charge_limit: i32 = if (params.charge_energy_limit > 0) params.charge_energy_limit else 2400;
    const store_limit: i32 = if (params.store_energy_limit > 0) params.store_energy_limit else 480;
    if (row.ItemId == item_waveplate) {
        if (@as(i64, reset_comp.info.waveplate) + @as(i64, total_item) > @as(i64, charge_limit)) {
            failBuy(txn, shop_comp, req, .ErrEnergyMaxCharge);
            return;
        }
    } else if (row.ItemId == item_overflow) {
        if (@as(i64, reset_comp.info.waveplate_overflow) + @as(i64, total_item) > @as(i64, store_limit)) {
            failBuy(txn, shop_comp, req, .ErrEnergyMaxCharge);
            return;
        }
    }

    var attrs_changed: u8 = 0;
    var basic_changed = false;
    var inventory_changed = false;
    var reset_changed = false;
    var energy_changed = false;
    var normal_updates: std.ArrayList(pb.NormalItem) = .empty;
    var normal_adds: std.ArrayList(pb.NormalItem) = .empty;

    switch (currency) {
        1, 2, 3, 4 => {
            if (!deductCurrency(basic_comp, currency, total_cost)) {
                failBuy(txn, shop_comp, req, .ErrNotEnoughItem);
                return;
            }
            attrs_changed |= attrBitForCurrency(currency);
            basic_changed = true;
        },
        5 => {
            const available = @as(i64, reset_comp.info.waveplate) + @as(i64, reset_comp.info.waveplate_overflow);
            if (available < @as(i64, total_cost)) {
                failBuy(txn, shop_comp, req, .ErrNotEnoughItem);
                return;
            }
            const spent = ResetInfo.spend(&reset_comp.info, total_cost, now);
            if (spent < total_cost) {
                failBuy(txn, shop_comp, req, .ErrNotEnoughItem);
                return;
            }
            reset_changed = true;
            energy_changed = true;
        },
        6 => {
            if (reset_comp.info.waveplate_overflow < total_cost) {
                failBuy(txn, shop_comp, req, .ErrNotEnoughItem);
                return;
            }
            reset_comp.info.waveplate_overflow -= total_cost;
            reset_comp.info.last_overflow_renew = now;
            reset_changed = true;
            energy_changed = true;
        },
        else => {
            const have = inventory_comp.info.normalItemCount(currency);
            if (have < total_cost) {
                failBuy(txn, shop_comp, req, .ErrNotEnoughItem);
                return;
            }
            if (!(try InventoryInfo.consumeNormalItem(&inventory_comp.info, alloc.gpa, currency, total_cost))) {
                failBuy(txn, shop_comp, req, .ErrNotEnoughItem);
                return;
            }
            inventory_changed = true;
            try setNormalEntry(&normal_updates, alloc.arena, currency, inventory_comp.info.normalItemCount(currency));
        },
    }

    if (row.ItemId == item_waveplate) {
        reset_comp.info.waveplate += total_item;
        reset_changed = true;
        energy_changed = true;
    } else if (row.ItemId == item_overflow) {
        reset_comp.info.waveplate_overflow += total_item;
        reset_changed = true;
        energy_changed = true;
    } else if (row.ItemId >= currency_exp and row.ItemId <= currency_rare_coin) {
        if (!addCurrency(basic_comp, row.ItemId, total_item)) {
            failBuy(txn, shop_comp, req, .ErrShopIlligalParam);
            return;
        }
        attrs_changed |= attrBitForCurrency(row.ItemId);
        basic_changed = true;
    } else {
        const old_count = inventory_comp.info.normalItemCount(row.ItemId);
        try InventoryInfo.addNormalItem(&inventory_comp.info, alloc.gpa, row.ItemId, total_item);
        inventory_changed = true;
        const new_count = inventory_comp.info.normalItemCount(row.ItemId);
        if (old_count == 0) {
            try setNormalEntry(&normal_adds, alloc.arena, row.ItemId, new_count);
        } else {
            try setNormalEntry(&normal_updates, alloc.arena, row.ItemId, new_count);
        }
    }

    if (basic_changed) {
        const path = try std.fmt.allocPrint(alloc.arena, "player/{}/basic_info", .{basic_comp.player_id});
        comp_util.saveStruct(fs, basic_comp.info, path, alloc.arena) catch |err| {
            log.err("failed to save basic info after shop buy: {t}", .{err});
        };
    }
    if (inventory_changed) {
        const path = try std.fmt.allocPrint(alloc.arena, "player/{}/{s}", .{
            inventory_comp.player_id,
            InventoryInfo.data_path,
        });
        comp_util.saveStruct(fs, inventory_comp.info, path, alloc.arena) catch |err| {
            log.err("failed to save inventory after shop buy: {t}", .{err});
        };
    }
    if (reset_changed) {
        reset_comp.save(fs, alloc.arena) catch |err| {
            log.err("failed to save reset info after shop buy: {t}", .{err});
        };
    }

    const new_bought = shop_comp.info.add(alloc.gpa, req.ShopId, req.GoodsId, req.BuyCount) catch |err| {
        log.err("failed to record shop purchase: {t}", .{err});
        return err;
    };
    shop_comp.save(fs, alloc.arena) catch |err| {
        log.err("failed to save shop state after purchase: {t}", .{err});
    };

    if (attrs_changed != 0) {
        pushBasicAttrs(txn.conn, alloc, io, basic_comp, attrs_changed) catch |err| {
            log.err("failed to push attr notify after shop buy: {t}", .{err});
        };
    }
    if (normal_updates.items.len != 0) {
        txn.conn.push(alloc.gpa, io, pb.NormalItemUpdateNotify{
            .NormalItemList = normal_updates,
            .NoTips = false,
        }) catch |err| {
            log.err("failed to push normal item update after shop buy: {t}", .{err});
        };
    }
    if (normal_adds.items.len != 0) {
        txn.conn.push(alloc.gpa, io, pb.NormalItemAddNotify{
            .NormalItemList = normal_adds,
            .NoTips = false,
            .Reason = 0,
        }) catch |err| {
            log.err("failed to push normal item add after shop buy: {t}", .{err});
        };
    }
    if (energy_changed) {
        pushEnergyNotify(txn.conn, alloc, io, reset_comp) catch |err| {
            log.err("failed to push energy notify after shop buy: {t}", .{err});
        };
    }
    const ctx_after = buildCtx(assets, basic_comp, inventory_comp, shop_comp);
    if (buildShopInfo(alloc.arena, assets, shop_comp, ctx_after, req.ShopId) catch null) |shop_info| {
        txn.conn.push(alloc.gpa, io, pb.ShopUpdateNotify{ .ShopInfo = shop_info }) catch |err| {
            log.err("failed to push shop update notify after shop buy: {t}", .{err});
        };
    }

    txn.respond(.{
        .GoodsId = req.GoodsId,
        .ErrorCode = .Success,
        .ShopId = req.ShopId,
        .BuyCount = new_bought,
    });
}
