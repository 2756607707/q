const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const mem = @import("../../mem.zig");
const Transaction = @import("../handlers.zig").Transaction;
const Assets = @import("../../data/Assets.zig");
const PlayerInventoryComponent = @import("../../logic/component/player/PlayerInventoryComponent.zig");
const PlayerResetComponent = @import("../../logic/component/player/PlayerResetComponent.zig");
const InventoryInfo = @import("../../fs/InventoryInfo.zig");
const comp_util = @import("../../logic/component/comp_util.zig");
const shop = @import("shop.zig");
const daily_progress = @import("../../logic/helpers/daily_progress.zig");
const achievement = @import("../../logic/helpers/achievement.zig");

const FileSystem = common.FileSystem;
const log = std.log.scoped(.item_use_handler);

fn nowSeconds(io: std.Io) i64 {
    return (std.Io.Clock.real).now(io).toSeconds();
}

// Recipe items are the only server-visible trace of synthesis/cooking: the 3.8
// client crafts entirely locally and never sends a craft RPC, but it does
// consume the recipe item (ItemType 60000 cook book / 60002 forge formula /
// 60003 synthesis formula) when the player learns a formula. Counting that use
// is the closest server-side proxy for "通过合成/烹饪获得道具".
const craft_recipe_item_types = [_]i32{ 60000, 60002, 60003 };

// "进行20/50/100次合成" ladder; NextLink inheritance carries the running total.
const craft_count_achievements = [_]i32{ 100423, 100424, 100425 };

fn bumpCraftRecipeUse(
    assets: *const Assets,
    alloc: mem.Alloc,
    fs: *FileSystem,
    inventory_comp: *const PlayerInventoryComponent,
    item_id: i32,
    count: i32,
) void {
    const row = assets.tables.item_info.getDataById(item_id) orelse return;
    for (craft_recipe_item_types) |recipe_type| {
        if (row.ItemType == recipe_type) {
            daily_progress.bump(.{
                .gpa = alloc.gpa,
                .arena = alloc.arena,
                .fs = fs,
                .player_id = inventory_comp.player_id,
            }, .craft_item, count);
            daily_progress.bump(.{
                .gpa = alloc.gpa,
                .arena = alloc.arena,
                .fs = fs,
                .player_id = inventory_comp.player_id,
            }, .craft_operation, count);
            achievement.advanceSilent(
                alloc.gpa,
                fs,
                assets,
                inventory_comp.player_id,
                &craft_count_achievements,
                count,
            );
            return;
        }
    }
}

fn saveInventory(fs: *FileSystem, alloc: mem.Alloc, inventory_comp: *const PlayerInventoryComponent) void {
    const path = std.fmt.allocPrint(alloc.arena, "player/{}/{s}", .{
        inventory_comp.player_id,
        InventoryInfo.data_path,
    }) catch |err| {
        log.err("failed to build inventory path after item use: {t}", .{err});
        return;
    };
    comp_util.saveStruct(fs, inventory_comp.info, path, alloc.arena) catch |err| {
        log.err("failed to save inventory after item use: {t}", .{err});
    };
}

pub fn onItemUseRequest(
    txn: *Transaction(pb.ItemUseRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    inventory_comp: *PlayerInventoryComponent,
    reset_comp: *PlayerResetComponent,
) !void {
    const item_id = txn.message.ItemId;
    const count = txn.message.Count;
    if (item_id <= 0 or count <= 0) {
        txn.respond(.{ .ErrorCode = .ErrItemInvalidParams });
        return;
    }
    if (inventory_comp.info.normalItemCount(item_id) < count) {
        txn.respond(.{ .ErrorCode = .ErrItemNotEnough });
        return;
    }

    if (item_id == shop.power_item_id) {
        const now = nowSeconds(io);
        const params = assets.tables.common_params;
        if (reset_comp.info.applyEnergyRegen(
            now,
            params.renew_energy_timespan,
            params.renew_energy_limit,
            params.store_energy_timespan,
            params.store_energy_limit,
        )) {
            reset_comp.save(fs, alloc.arena) catch |err| {
                log.err("failed to save energy regen before item use: {t}", .{err});
            };
        }

        const gain_per_item = shop.waveplateGainPerPowerItem(assets);
        const gain_i64 = std.math.mul(i64, @as(i64, gain_per_item), @as(i64, count)) catch {
            txn.respond(.{ .ErrorCode = .ErrEnergyMaxCharge });
            return;
        };
        const charge_limit: i32 = if (params.charge_energy_limit > 0) params.charge_energy_limit else 2400;
        if (gain_i64 <= 0 or
            @as(i64, reset_comp.info.waveplate) + gain_i64 > @as(i64, charge_limit))
        {
            txn.respond(.{ .ErrorCode = .ErrEnergyMaxCharge });
            return;
        }
        if (!(try InventoryInfo.consumeNormalItem(&inventory_comp.info, alloc.gpa, item_id, count))) {
            txn.respond(.{ .ErrorCode = .ErrItemNotEnough });
            return;
        }
        reset_comp.info.waveplate += @intCast(gain_i64);
        saveInventory(fs, alloc, inventory_comp);
        daily_progress.bump(.{
            .gpa = alloc.gpa,
            .arena = alloc.arena,
            .fs = fs,
            .player_id = inventory_comp.player_id,
        }, .item_use, count);
        reset_comp.save(fs, alloc.arena) catch |err| {
            log.err("failed to save reset info after power item use: {t}", .{err});
        };

        var updates: std.ArrayList(pb.NormalItem) = .empty;
        try updates.append(alloc.arena, .{
            .Id = item_id,
            .Count = inventory_comp.info.normalItemCount(item_id),
            .ExpireTime = 0,
        });
        txn.conn.push(alloc.gpa, io, pb.NormalItemUpdateNotify{
            .NormalItemList = updates,
            .NoTips = false,
        }) catch |err| {
            log.err("failed to push item update after power item use: {t}", .{err});
        };
        shop.pushEnergyNotify(txn.conn, alloc, io, reset_comp) catch |err| {
            log.err("failed to push energy notify after power item use: {t}", .{err});
        };
        txn.respond(.{ .ErrorCode = .Success });
        return;
    }

    if (!(try InventoryInfo.consumeNormalItem(&inventory_comp.info, alloc.gpa, item_id, count))) {
        txn.respond(.{ .ErrorCode = .ErrItemNotEnough });
        return;
    }
    saveInventory(fs, alloc, inventory_comp);
    daily_progress.bump(.{
        .gpa = alloc.gpa,
        .arena = alloc.arena,
        .fs = fs,
        .player_id = inventory_comp.player_id,
    }, .item_use, count);
    bumpCraftRecipeUse(assets, alloc, fs, inventory_comp, item_id, count);

    var updates: std.ArrayList(pb.NormalItem) = .empty;
    try updates.append(alloc.arena, .{
        .Id = item_id,
        .Count = inventory_comp.info.normalItemCount(item_id),
        .ExpireTime = 0,
    });
    txn.conn.push(alloc.gpa, io, pb.NormalItemUpdateNotify{
        .NormalItemList = updates,
        .NoTips = false,
    }) catch |err| {
        log.err("failed to push item update after item use: {t}", .{err});
    };
    txn.respond(.{ .ErrorCode = .Success });
}
