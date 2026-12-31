const std = @import("std");

// ElementalBoxDefine.json: what a held elemental core *is*. The box id travels
// on the wire as FoundationCoreInfo.ElementalBoxId and decides both the carried
// ElementalType and which holder may accept it.
Id: i32,
ElementalType: []const u8,
Priority: i32 = 1,
InitState: []const u8 = "",
CustomBoxPrefab: []const u8 = "",
