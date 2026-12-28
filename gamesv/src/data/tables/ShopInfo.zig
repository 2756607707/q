const std = @import("std");

Id: i32,
ShopType: i32 = 0,
ShopName: []const u8 = "",
OpenId: i32 = 0,
ShowCurrency: []const i32 = &.{},
DialogueText: []const u8 = "",
UiCamera: []const u8 = "",
