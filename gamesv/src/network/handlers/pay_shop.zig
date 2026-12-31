const std = @import("std");
const pb = @import("proto").pb;
const mem = @import("../../mem.zig");
const Transaction = @import("../handlers.zig").Transaction;
const Assets = @import("../../data/Assets.zig");

pub fn onPayShopInfoRequest(
    txn: *Transaction(pb.PayShopInfoRequest),
    assets: *const Assets,
    alloc: mem.Alloc,
) !void {
    var infos: std.ArrayList(pb.PayShopInfo) = .empty;
    for (assets.tables.pay_shop.items) |row| {
        var money: std.ArrayList(i32) = .empty;
        for (row.Money) |value| try money.append(alloc.arena, value);

        try infos.append(alloc.arena, .{
            .Id = row.Id,
            .ShopTabViewType = row.ShopTabViewType,
            .DynamicTabId = row.DynamicTabId,
            .Sort = row.Sort,
            .Money = money,
            .SortRule = row.SortRule,
            .PayShopTabTogContent = row.Name,
        });
    }

    var tabs: std.ArrayList(pb.ShopTab) = .empty;
    for (assets.tables.pay_shop_tab.items) |row| {
        try tabs.append(alloc.arena, .{
            .ShopId = row.ShopId,
            .TabId = row.TabId,
            .Sort = row.Sort,
            .name = row.Name,
            .Logic = row.Logic,
            .Enable = row.Enable,
        });
    }

    var recommends: std.ArrayList(pb.ShopRecommend) = .empty;
    for (assets.tables.pay_shop_recommend.items) |row| {
        const texture: []const u8 = if (row.RecommendTexture == .string) row.RecommendTexture.string else "";
        try recommends.append(alloc.arena, .{
            .Id = row.Id,
            .RecommendType = row.RecommendType,
            .RecommendId = row.RecommendId,
            .TabName = row.TabName,
            .PrefabPath = row.PrefabPath,
            .Sort = row.Sort,
            .Show = row.Show,
            .TabImage = texture,
        });
    }

    var gifts: std.ArrayList(pb.PayGiftInfo) = .empty;
    for (assets.tables.pay_gift.items) |row| {
        try gifts.append(alloc.arena, .{
            .Id = row.Id,
            .PayId = 0,
            .ItemId = row.ItemId,
            .ItemCount = 1,
        });
    }

    txn.respond(.{
        .Infos = infos,
        .Version = txn.message.Version,
        .ErrorCode = .Success,
        .PayGiftShopInfo = .{ .Gifts = gifts, .Version = "" },
        .PayShopTabData = tabs,
        .PayShopRecommendData = recommends,
    });
}

pub fn onPayShopUpdateRequest(
    txn: *Transaction(pb.PayShopUpdateRequest),
    assets: *const Assets,
) !void {
    const code: pb.ErrorCode = if (assets.tables.pay_shop.getDataById(txn.message.Id) != null)
        .ErrPayShopGoodsNotExists
    else
        .ErrPayShopNotExists;
    txn.respond(.{ .ErrorCode = code });
}

pub fn onPayShopItemUpdateRequest(
    txn: *Transaction(pb.PayShopItemUpdateRequest),
) !void {
    txn.respond(.{ .ErrorCode = .ErrPayShopGoodsNotExists });
}

pub fn onPayShopBuyRequest(
    txn: *Transaction(pb.PayShopBuyRequest),
) !void {
    txn.respond(.{ .ErrorCode = .ErrPayShopGoodsNotExists });
}

pub fn onPayShopDirectBuyRequest(
    txn: *Transaction(pb.PayShopDirectBuyRequest),
) !void {
    txn.respond(.{ .ErrorCode = .ErrPayShopGoodsNotExists });
}
