const std = @import("std");
pub const TetrisMap_Column1 = struct {
    Color: i32 = 0,
    Gem: i32 = 0,
    Seal: i32 = 0,
    Block: bool = false,
};
pub const TetrisMap_Column2 = struct {
    Color: i32 = 0,
    Gem: i32 = 0,
    Seal: i32 = 0,
    Block: bool = false,
};
pub const TetrisMap_Column3 = struct {
    Color: i32 = 0,
    Gem: i32 = 0,
    Seal: i32 = 0,
    Block: bool = false,
};
pub const TetrisMap_Column4 = struct {
    Color: i32 = 0,
    Gem: i32 = 0,
    Seal: i32 = 0,
    Block: bool = false,
};
pub const TetrisMap_Column5 = struct {
    Color: i32 = 0,
    Gem: i32 = 0,
    Seal: i32 = 0,
    Block: bool = false,
};
pub const TetrisMap_Column6 = struct {
    Color: i32 = 0,
    Gem: i32 = 0,
    Seal: i32 = 0,
    Block: bool = false,
};
pub const TetrisMap_Column7 = struct {
    Color: i32 = 0,
    Gem: i32 = 0,
    Seal: i32 = 0,
    Block: bool = false,
};
pub const TetrisMap_Column8 = struct {
    Color: i32 = 0,
    Gem: i32 = 0,
    Seal: i32 = 0,
    Block: bool = false,
};

Id: i32,
MapID: i32 = 0,
Column1: TetrisMap_Column1 = .{},
Column2: TetrisMap_Column2 = .{},
Column3: TetrisMap_Column3 = .{},
Column4: TetrisMap_Column4 = .{},
Column5: TetrisMap_Column5 = .{},
Column6: TetrisMap_Column6 = .{},
Column7: TetrisMap_Column7 = .{},
Column8: TetrisMap_Column8 = .{},
