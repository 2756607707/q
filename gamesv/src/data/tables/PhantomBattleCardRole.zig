const std = @import("std");
pub const PhantomBattleCardRole_SkillDescParamsListEntry = struct {
    ArrayString: []const []const u8 = &.{},
};
pub const PhantomBattleCardRole_PassiveSkillDescParamsListEntry = struct {
    ArrayString: []const []const u8 = &.{},
};

Id: i32,
ActivityId: i32 = 0,
RoleConfigId: i32 = 0,
Type: i32 = 0,
DropId: i32 = 0,
ActiveSkillId: []const i32 = &.{},
PassiveSkillId: []const i32 = &.{},
SkillIconList: []const []const u8 = &.{},
SkillNameList: []const []const u8 = &.{},
SkillDescList: []const []const u8 = &.{},
SkillDescParamsList: []const PhantomBattleCardRole_SkillDescParamsListEntry = &.{},
PassiveSkillIconList: []const []const u8 = &.{},
PassiveSkillNameList: []const []const u8 = &.{},
PassiveSkillDescList: []const []const u8 = &.{},
PassiveSkillDescParamsList: []const PhantomBattleCardRole_PassiveSkillDescParamsListEntry = &.{},
UnlockConditionTip: []const u8 = "",
RoleSkillTexture: []const u8 = "",
RoleHeadTexture: []const u8 = "",
RoleSpinePrefabPath: []const u8 = "",
RoleTexture: []const u8 = "",
RoleMaskTexture: []const u8 = "",
LightTextureColor: []const u8 = "",
RolePreviewTexture: []const u8 = "",
IsTrail: bool = false,
BgDesc: []const u8 = "",
