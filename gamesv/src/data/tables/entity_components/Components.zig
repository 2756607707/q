const std = @import("std");

pub const Reward = struct {
    RewardId: ?i32 = null,
    RewardType: ?i32 = null,
    Disabled: ?bool = null,
};

pub const Interact = struct {
    Range: ?i32 = null,
    Disabled: ?bool = null,
};

pub const Visible = struct {
    Disabled: ?bool = null,
    VisibleConditions: ?[]const std.json.Value = null,
};

BaseInfoComponent: ?@import("BaseInfo.zig") = null,
AiComponent: ?@import("Ai.zig") = null,
AttributeComponent: ?@import("Attribute.zig") = null,
ModelComponent: ?@import("Model.zig") = null,
MonsterComponent: ?@import("Monster.zig") = null,
LiftComponent: ?struct { InitialFloor: ?i32 = null, Disabled: ?bool = null } = null,
EntityStateComponent: ?@import("EntityState.zig") = null,
VisionCaptureComponent: ?@import("VisionCapture.zig") = null,
RewardComponent: ?Reward = null,
InteractComponent: ?Interact = null,
EntityVisibleComponent: ?Visible = null,

fn mergeComponentField(comptime field_name: []const u8, template: *const @This(), target: *@This()) void {
    if (@field(target, field_name)) |*target_comp| {
        const template_comp = @field(template, field_name) orelse return;

        inline for (comptime std.meta.fields(@TypeOf(target_comp.*))) |field| {
            switch (@typeInfo(field.type)) {
                .optional => {
                    if (@field(target_comp, field.name) == null) {
                        @field(target_comp, field.name) = @field(template_comp, field.name);
                    }
                },
                else => {},
            }
        }
    } else {
        @field(target, field_name) = @field(template, field_name);
    }
}

pub fn mergeInto(template: *const @This(), target: *@This()) void {
    mergeComponentField("LiftComponent", template, target);
    mergeComponentField("BaseInfoComponent", template, target);
    mergeComponentField("AiComponent", template, target);
    mergeComponentField("AttributeComponent", template, target);
    mergeComponentField("ModelComponent", template, target);
    mergeComponentField("MonsterComponent", template, target);
    mergeComponentField("VisionCaptureComponent", template, target);
    mergeComponentField("RewardComponent", template, target);
    mergeComponentField("InteractComponent", template, target);
    mergeComponentField("EntityVisibleComponent", template, target);
}
