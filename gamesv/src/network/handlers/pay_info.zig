const std = @import("std");
const pb = @import("proto").pb;
const mem = @import("../../mem.zig");
const Transaction = @import("../handlers.zig").Transaction;
const Assets = @import("../../data/Assets.zig");

fn findPay(assets: *const Assets, pay_id: i32) ?Assets.DataTables.Pay {
    var fallback: ?Assets.DataTables.Pay = null;
    for (assets.tables.pay.items) |row| {
        if (row.PayId != pay_id) continue;
        if (std.mem.eql(u8, row.Region, "China")) return row;
        if (fallback == null) fallback = row;
    }
    return fallback;
}

pub fn onPayInfoRequest(
    txn: *Transaction(pb.PayInfoRequest),
    assets: *const Assets,
    alloc: mem.Alloc,
) !void {
    var infos: std.ArrayList(pb.PayItemInfo) = .empty;
    for (assets.tables.pay_item.items) |item| {
        const pay = findPay(assets, item.PayId) orelse continue;
        try infos.append(alloc.arena, .{
            .Id = item.Id,
            .PayId = item.PayId,
            .ItemId = item.ItemId,
            .ItemCount = item.ItemCount,
            .BonusItemCount = item.BonusItemCount,
            .SpecialBonusItemCount = item.SpecialBonusItemCount,
            .CanSpecialBonus = item.SpecialBonusItemCount > 0,
            .StageImage = item.StageImage,
            .ProductId = pay.ProductId,
            .Amount = try std.fmt.allocPrint(alloc.arena, "{d}", .{pay.Amount}),
            .ComplianceDetail = "",
            .Quality = 0,
        });
    }

    txn.respond(.{
        .Infos = infos,
        .Version = txn.message.Version,
        .ErrorCode = .Success,
    });
}
