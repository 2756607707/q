const std = @import("std");

pub const DangoBrawlItem_Attr = struct {
    ProId: i32 = 0,
    IsPer: bool = false,
    ProValue: i32 = 0,
};

pub const DangoBrawlItem_IntArray = struct {
    ArrayInt: []const i32 = &.{},
};

pub const DangoBrawlItem_StrArray = struct {
    ArrayString: []const []const u8 = &.{},
};

Id: i32,
ActiveSkill: i32 = 0,
AddAttr: []const DangoBrawlItem_Attr = &.{},
CDMaskRange: []const DangoBrawlItem_IntArray = &.{},
Cd: i32 = 0,
Cost: i32 = 0,
Damage: i32 = 0,
EffectItemTag: []const i32 = &.{},
EffectNoSameItem: bool = false,
Icon: []const u8 = "",
IconBackpackScale: f32 = 0,
IconBattleScale: f32 = 0,
IconCombineScale: f32 = 0,
IconHandBook: []const u8 = "",
IconHandBookScale: f32 = 0,
IconHandBookScale2: f32 = 0,
IconOccupationScale: f32 = 0,
IconOccupationScale2: f32 = 0,
IconRaycast: []const u8 = "",
IconRoleDetailScale: f32 = 0,
IconRoleScale: f32 = 0,
IconShopScale: f32 = 0,
IsBlockSell: bool = false,
IsShowInHandBook: bool = false,
IsSpeItem: bool = false,
ItemTags: []const i32 = &.{},
Name: []const u8 = "",
OccupationId: i32 = 0,
Price: i32 = 0,
Quality: i32 = 0,
RecommendOccupation: []const i32 = &.{},
ShapeTemplateId: i32 = 0,
SpeEffectDesc: []const []const u8 = &.{},
SpeEffectDescParam: []const DangoBrawlItem_StrArray = &.{},
StarDesc: []const u8 = "",
StarDescParam: []const []const u8 = &.{},
SubType: i32 = 0,
Type: i32 = 0,
UIAnimSeqName: []const u8 = "",
UIAnimShowType: i32 = 0,
UINiagaraPath: []const u8 = "",
UINiagaraType: i32 = 0,
