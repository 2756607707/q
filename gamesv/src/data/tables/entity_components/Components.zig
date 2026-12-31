const std = @import("std");
const TargetGear = @import("TargetGear.zig");

pub const Reward = struct {
    RewardId: ?i32 = null,
    RewardType: ?i32 = null,
    Disabled: ?bool = null,
};

pub const Interact = struct {
    Range: ?i32 = null,
    Disabled: ?bool = null,
    Options: ?[]const std.json.Value = null,
};

pub const Visible = struct {
    Disabled: ?bool = null,
    VisibleConditions: ?[]const std.json.Value = null,
};

pub const ConditionListener = struct {
    Disabled: ?bool = null,
    Listeners: ?[]const std.json.Value = null,
};

pub const Trigger = struct {
    Disabled: ?bool = null,
    Actions: ?[]const std.json.Value = null,
    Condition: ?std.json.Value = null,
    Match: ?std.json.Value = null,
    MaxTriggerTimes: ?i32 = null,
    ExitConfig: ?struct {
        Actions: ?[]const std.json.Value = null,
        Condition: ?std.json.Value = null,
        ExitByNotEnterCondition: ?bool = null,
    } = null,
};

// The client's ResurrectionComponent: a region whose position becomes the
// player's revive point (SetReviveRegion) and the ExecResurrection action that
// respawns a dead player there. LevelEntityConfig rows carry Disabled /
// TeleportPos / TriggerShape / ReviveId in practice; TriggerShape is kept raw
// so the anchor scanner can tell a spawn-area bead (Radius only) from a
// boundary latch (explicit Center, or no Radius at all).
pub const Resurrection = struct {
    Disabled: ?bool = null,
    TeleportPos: ?struct {
        X: ?f32 = null,
        Y: ?f32 = null,
        Z: ?f32 = null,
        A: ?f32 = null,
    } = null,
    TriggerShape: ?std.json.Value = null,
    ReviveId: ?i32 = null,
};

// ElementalHolderComponent: the actor that picks the box up and carries it
// through its own Range. AbilityConfig.StateEnableConfigs decides per target
// state whether the elemental capability is on; the client only renders the
// carried core, the server owns which actor holds it.
pub const ElementalHolder = struct {
    Enable: ?bool = null,
    IsInitialActive: ?bool = null,
    Range: ?std.json.Value = null,
    StateEnableConfigs: ?[]const std.json.Value = null,
    AbilityConfig: ?struct {
        StateEnableConfigs: ?[]const std.json.Value = null,
        Range: ?std.json.Value = null,
        // Authored on the AbilityConfig layer for the 25 map-912 rows that
        // actually start active; the top-level copy above is the other shape.
        IsInitialActive: ?bool = null,
    } = null,
};

// ElementalBoxFoundationComponent: the "底座" that a player takes a core out of
// and puts it back into. InitialActiveElementalBoxId names the core it starts
// with; the On*NucleusActions fire when the player takes it out / returns it.
pub const ElementalBoxFoundation = struct {
    InitialActiveElementalBoxId: ?i32 = null,
    MaxCarryRange: ?i32 = null,
    LoopTeleportMappingFoundationId: ?i32 = null,
    OnObtainNucleusActions: ?[]const std.json.Value = null,
    OnReturnNucleusActions: ?[]const std.json.Value = null,
};

// SceneItemAttributeComponent: the client's attribute-tag holder. AttributeType
// names the authored mechanic ("包围禁锢机关", "鱼群" ...), and DefaultTags lists
// the attribute tag ids it starts with (AttributeIdsComponentPb #54).
pub const SceneItemAttribute = struct {
    Disabled: ?bool = null,
    AttributeType: ?[]const u8 = null,
    DefaultTags: ?[]const i32 = null,
};

// RangeComponent: the authored proximity region a ReachArea gate points at
// (`RangeEntityId`). The 3.8 client's ReachAreaBehaviorNode positions itself
// from the anchor's Transform plus this shape (Sphere/Cylinder/Box radius or
// size) and submits the node when the player is inside, so the server must
// judge the same shape, not the play's own EnterRadius (77 of 85 authored
// gates are narrower than the play radius).
pub const Range = struct {
    Disabled: ?bool = null,
    Shape: ?struct {
        Type: ?[]const u8 = null,
        Radius: ?f32 = null,
        Height: ?f32 = null,
        InnerRadius: ?f32 = null,
        Center: ?struct {
            X: ?f32 = null,
            Y: ?f32 = null,
            Z: ?f32 = null,
        } = null,
        Size: ?struct {
            X: ?f32 = null,
            Y: ?f32 = null,
            Z: ?f32 = null,
        } = null,
        Rotator: ?struct {
            X: ?f32 = null,
            Y: ?f32 = null,
            Z: ?f32 = null,
        } = null,
    } = null,
};

BaseInfoComponent: ?@import("BaseInfo.zig") = null,
AiComponent: ?@import("Ai.zig") = null,
AttributeComponent: ?@import("Attribute.zig") = null,
ModelComponent: ?@import("Model.zig") = null,
MonsterComponent: ?@import("Monster.zig") = null,
LiftComponent: ?struct { InitialFloor: ?i32 = null, Disabled: ?bool = null } = null,
EntityStateComponent: ?@import("EntityState.zig") = null,
ConditionListenerComponent: ?ConditionListener = null,
VisionCaptureComponent: ?@import("VisionCapture.zig") = null,
RewardComponent: ?Reward = null,
InteractComponent: ?Interact = null,
EntityVisibleComponent: ?Visible = null,
TurntableControlComponent: ?struct {
    Disabled: ?bool = null,
    Config: ?std.json.Value = null,
} = null,
TargetGearComponent: ?@import("TargetGear.zig") = null,
DestructibleItem: ?@import("DestructibleItem.zig") = null,
TriggerComponent: ?Trigger = null,
ResurrectionComponent: ?Resurrection = null,
ElementalHolderComponent: ?ElementalHolder = null,
ElementalBoxFoundationComponent: ?ElementalBoxFoundation = null,
SceneItemAttributeComponent: ?SceneItemAttribute = null,
RangeComponent: ?Range = null,

fn mergeComponentField(comptime field_name: []const u8, template: *const @This(), target: *@This()) void {
    if (@field(target, field_name)) |*target_comp| {
        const template_comp = @field(template, field_name) orelse return;

        inline for (comptime std.meta.fields(@TypeOf(target_comp.*))) |field| {
            switch (@typeInfo(field.type)) {
                .optional => {
                    // A nested struct the row authored partially (e.g. a
                    // RangeComponent Shape that only carries Radius) still
                    // inherits each missing leaf from the template, mirroring
                    // the client's recursive applyDiff (js38 IUtil.js).
                    if (@field(target_comp, field.name) == null) {
                        @field(target_comp, field.name) = @field(template_comp, field.name);
                    } else if (comptime isStructOptional(field.type)) {
                        mergeOptionalStructField(field.name, template_comp, target_comp);
                    }
                },
                else => {},
            }
        }
    } else {
        @field(target, field_name) = @field(template, field_name);
    }
}

fn isStructOptional(comptime T: type) bool {
    return switch (@typeInfo(T)) {
        .optional => |opt| switch (@typeInfo(opt.child)) {
            .@"struct" => true,
            else => false,
        },
        else => false,
    };
}

/// One level of the client's recursive applyDiff for a nested optional struct:
/// each absent optional leaf takes the template's value. Nested optionals of
/// structs recurse once more, so a Shape under a struct under a component also
/// inherits (RangeComponent.Shape is the only such case today).
fn mergeOptionalStructField(comptime field_name: []const u8, template_comp: anytype, target_comp: anytype) void {
    if (@field(target_comp, field_name)) |target_child_value| {
        const template_child = @field(template_comp, field_name) orelse return;
        var merged = target_child_value;
        inline for (comptime std.meta.fields(@TypeOf(merged))) |field| {
            switch (@typeInfo(field.type)) {
                .optional => {
                    if (@field(merged, field.name) == null) {
                        @field(merged, field.name) = @field(template_child, field.name);
                    } else if (comptime isStructOptional(field.type)) {
                        mergeOptionalStructValue(field.name, template_child, &merged);
                    }
                },
                else => {},
            }
        }
        @field(target_comp, field_name) = merged;
    }
}

fn mergeOptionalStructValue(comptime field_name: []const u8, template_child: anytype, target_child: anytype) void {
    if (@field(target_child.*, field_name)) |value| {
        const template_grandchild = @field(template_child, field_name) orelse return;
        var merged = value;
        inline for (comptime std.meta.fields(@TypeOf(merged))) |field| {
            switch (@typeInfo(field.type)) {
                .optional => {
                    if (@field(merged, field.name) == null) {
                        @field(merged, field.name) = @field(template_grandchild, field.name);
                    }
                },
                else => {},
            }
        }
        @field(target_child.*, field_name) = merged;
    }
}

// An entity row that defines its own listener list is a full override of the
// template component; inheriting the template's Disabled=true would silently
// drop listeners such as 108700000's PlayPiano finish handler.
fn mergeListenerComponent(comptime field_name: []const u8, template: *const @This(), target: *@This()) void {
    if (@field(target, field_name)) |*target_comp| {
        const template_comp = @field(template, field_name) orelse return;
        const target_listens = if (target_comp.Listeners) |listeners| listeners.len != 0 else false;
        if (target_listens) return;
        if (target_comp.Listeners == null) target_comp.Listeners = template_comp.Listeners;
        if (target_comp.Disabled == null) target_comp.Disabled = template_comp.Disabled;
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
    mergeComponentField("EntityStateComponent", template, target);
    mergeListenerComponent("ConditionListenerComponent", template, target);
    mergeComponentField("TargetGearComponent", template, target);
    mergeComponentField("DestructibleItem", template, target);
    mergeComponentField("TriggerComponent", template, target);
    mergeComponentField("ResurrectionComponent", template, target);
    mergeComponentField("ElementalHolderComponent", template, target);
    mergeComponentField("ElementalBoxFoundationComponent", template, target);
    mergeComponentField("SceneItemAttributeComponent", template, target);
    mergeComponentField("RangeComponent", template, target);
    if (target.EntityStateComponent) |*state| {
        if (template.EntityStateComponent) |*template_state| @import("EntityState.zig").mergeFromTemplate(template_state, state);
    }
    if (target.TargetGearComponent) |*gear| {
        if (template.TargetGearComponent) |*template_gear| TargetGear.mergeFromTemplate(template_gear, gear);
    }
}
