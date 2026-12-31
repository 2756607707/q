const PlayerSettingsInfo = @This();
const std = @import("std");

pub const data_path = "player/{}/settings/general";

pub const KeyScaleEntry = struct {
    key: []const u8 = "",
    value: i32 = 0,
};

pub const CombinationKey = struct {
    KeyNameList: []const []const u8 = &.{},
};

pub const InputAction = struct {
    ActionName: []const u8 = "",
    KeyNameList: []const []const u8 = &.{},
    Version: i32 = 0,
    InputType: i32 = 0,
};

pub const InputAxis = struct {
    AxisName: []const u8 = "",
    KeyScaleMap: []const KeyScaleEntry = &.{},
    Version: i32 = 0,
    InputType: i32 = 0,
};

pub const CombinationAction = struct {
    ActionName: []const u8 = "",
    CombinationKeyList: []const CombinationKey = &.{},
    Version: i32 = 0,
    InputType: i32 = 0,
};

pub const CombinationAxis = struct {
    AxisName: []const u8 = "",
    CombinationKeyList: []const CombinationKey = &.{},
    Version: i32 = 0,
    InputType: i32 = 0,
};

pub const DeviceInputSetting = struct {
    Device: i32 = 0,
    DeviceSubType: []const u8 = "",
    InputAction: []const InputAction = &.{},
    InputAxis: []const InputAxis = &.{},
    InputCombinationAction: []const CombinationAction = &.{},
    InputCombinationAxis: []const CombinationAxis = &.{},
};

pub const InputSettingData = struct {
    InputSettings: []const DeviceInputSetting = &.{},
};

pub const MobileButtonSetting = struct {
    Id: i32 = 0,
    Size: f32 = 0,
    Transparency: f32 = 0,
    ScreenX: f32 = 0,
    ScreenY: f32 = 0,
    ButtonLevel: i32 = 0,
    PanelLevel: i32 = 0,
};

pub const RoleVoiceEntry = struct {
    RoleId: i32 = 0,
    VoiceLanguage: i32 = 0,
};

input: InputSettingData = .{},
mobile_buttons: []const MobileButtonSetting = &.{},
language: i32 = -1,
role_voices: []const RoleVoiceEntry = &.{},
advice_show: bool = true,

pub const default: PlayerSettingsInfo = .{};

pub fn deinit(info: PlayerSettingsInfo, gpa: std.mem.Allocator) void {
    std.zon.parse.free(gpa, info);
}
