Id: i32,
Branch: []const i32 = &.{},
QuestNodes: []const QuestNodeCoord = &.{},

pub const QuestNodeCoord = struct {
    X: i32 = 0,
    Y: i32 = 0,
};
