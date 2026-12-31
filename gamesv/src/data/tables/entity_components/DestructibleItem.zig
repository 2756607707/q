const std = @import("std");

Disabled: ?bool = null,
HitBullet: ?HitBulletConfig = null,
DurabilityId: ?i32 = null,
Durability: ?i32 = null,
DurabilityStateConfig: ?DurabilityStateConfigType = null,
SkillDamage: ?SkillDamageConfig = null,
WeaponDamage: ?WeaponDamageConfig = null,

pub const HitBulletConfig = struct {
    Type: ?[]const u8 = null,
    BulletId: ?[]const i64 = null,
};

pub const DurabilityStateConfigType = struct {
    NonDestructable: ?bool = null,
    DurabilityStates: ?[]const DurabilityState = null,
};

pub const DurabilityState = struct {
    Durability: ?i32 = null,
    State: ?[]const u8 = null,
};

pub const SkillDamageConfig = struct {
    DefaultValue: ?i32 = null,
    NormalAttack: ?i32 = null,
    AccumulatorAttack: ?i32 = null,
    SuperSkill: ?i32 = null,
    QteAttack: ?i32 = null,
    NormalSkill: ?i32 = null,
    FightVersion: ?i32 = null,
    ExploreVersion: ?i32 = null,
};

pub const WeaponDamageConfig = struct {
    DefaultValue: ?i32 = null,
    GreatSword: ?i32 = null,
    Dagger: ?i32 = null,
    Pistol: ?i32 = null,
    Pugilism: ?i32 = null,
    Ring: ?i32 = null,
};
