Id: i32,
TypeId: i32 = 0,
RoleProspectTimeId: i32 = 0,
GachaId: i32 = 0,
SpecialGachaId: []const Pair = &.{},
SortId: i32 = 0,

pub const Pair = struct {
    Item1: i32 = 0,
    Item2: i32 = 0,
};
