const IntMap = @import("int_map.zig").IntMap;
Id: i32,
TrialMechaId: i32 = 0,
PartTypeId: i32 = 0,
PartId: i32 = 0,
DyeZoneColors: IntMap(i32, i32) = .{},
ChromaId: i32 = 0,
