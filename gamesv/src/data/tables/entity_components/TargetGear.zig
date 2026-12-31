const std = @import("std");

Disabled: ?bool = null,
Type: ?[]const u8 = null,
IsCycle: ?bool = null,
CycleInterval: ?f32 = null,
CycleStates: ?[]const []const u8 = null,
HitBullet: ?HitBulletConfig = null,
HitLogicType: ?HitLogicTypeConfig = null,
HitCd: ?f32 = null,

pub const HitBulletConfig = struct {
    Type: ?[]const u8 = null,
    BulletId: ?[]const i64 = null,
};

pub const HitLogicTypeConfig = struct {
    Type: ?[]const u8 = null,
    TargetState: ?[]const u8 = null,
    TargetBulletHitConfigs: ?[]const std.json.Value = null,
    OtherBulletsHitConfig: ?[]const std.json.Value = null,
    PartHitConfig: ?[]const std.json.Value = null,
    Configs: ?[]const std.json.Value = null,
};

fn fillOptional(comptime T: type, template: *const T, target: *T) void {
    inline for (comptime std.meta.fields(T)) |field| {
        if (@typeInfo(field.type) == .optional and @field(target, field.name) == null) {
            @field(target, field.name) = @field(template, field.name);
        }
    }
}

pub fn mergeFromTemplate(template: *const @This(), target: *@This()) void {    fillOptional(@This(), template, target);

    if (target.HitBullet) |*hit_bullet| {
        if (template.HitBullet) |template_bullet| fillOptional(HitBulletConfig, &template_bullet, hit_bullet);
    } else {
        target.HitBullet = template.HitBullet;
    }

    if (target.HitLogicType) |*logic| {
        if (template.HitLogicType) |template_logic| fillOptional(HitLogicTypeConfig, &template_logic, logic);
    } else {
        target.HitLogicType = template.HitLogicType;
    }
}
