const std = @import("std");
pub const DropCatchDropItem_EffectCommandsEntry_Params = struct {
    Score: i32 = 0,
    Type: []const u8 = "",
    Value: f64 = 0,
    Duration: i32 = 0,
    UseChangeColor: bool = false,
    HexColor: []const u8 = "",
    TextId: []const u8 = "",
    Icon: []const u8 = "",
    Time: i32 = 0,
};
pub const DropCatchDropItem_EffectCommandsEntry = struct {
    CommandName: []const u8 = "",
    Params: DropCatchDropItem_EffectCommandsEntry_Params = .{},
};

Id: i32,
MoveSpeed: f64 = 0,
Size: []const i32 = &.{},
EffectCommands: []const DropCatchDropItem_EffectCommandsEntry = &.{},
Score: i32 = 0,
Energy: i32 = 0,
EffectType: i32 = 0,
Name: []const u8 = "",
Desc: []const u8 = "",
Icon: []const u8 = "",
Priority: i32 = 0,
NiagaraType: i32 = 0,
ItemTemplate: i32 = 0,
