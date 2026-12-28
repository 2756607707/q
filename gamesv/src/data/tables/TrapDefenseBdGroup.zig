const std = @import("std");
Id: i32,
BelongBd: i32 = 0,
ShopPrice: i32 = 0,
Quality: i32 = 0,
PreorderBdGroupIds: []const std.json.Value = &.{},
