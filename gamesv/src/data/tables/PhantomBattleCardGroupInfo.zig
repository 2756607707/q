const std = @import("std");
Id: i32,
Name: []const u8 = "",
CoreSlotLocked: bool = false,
CoreCardCountLimit: i32 = 0,
FieldCardCountLimit: i32 = 0,
ItemCardCountLimit: i32 = 0,
NormalCardCountLimit: i32 = 0,
ElementCountLimit: i32 = 0,
