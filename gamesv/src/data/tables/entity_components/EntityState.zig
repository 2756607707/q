const std = @import("std");

Type: ?[]const u8 = null,
State: ?[]const u8 = null,
StateChangeCondition: ?std.json.Value = null,
StateChangeBehaviors: ?[]StateChangeBehavior = null,
InstantActionsOnStateChange: ?bool = null,
LockConfig: ?struct {
    LockType: ?[]const u8 = null,
    IsInitLock: ?bool = null,
} = null,

pub const StateChangeBehavior = struct {
    State: ?[]const u8 = null,
    PendingConditionAvailable: ?bool = null,
    Action: ?[]const std.json.Value = null,
    ConditionAction: ?[]const std.json.Value = null,
    DelayChangeState: ?std.json.Value = null,
};

fn fillOptional(comptime T: type, template: *const T, target: *T) void {
    inline for (comptime std.meta.fields(T)) |field| {
        if (@typeInfo(field.type) == .optional and @field(target, field.name) == null) {
            @field(target, field.name) = @field(template, field.name);
        }
    }
}

pub fn mergeFromTemplate(template: *const @This(), target: *@This()) void {
    fillOptional(@This(), template, target);
    const target_behaviors = if (target.StateChangeBehaviors) |*behaviors| behaviors else return;
    const template_behaviors = template.StateChangeBehaviors orelse return;
    for (target_behaviors.*) |*behavior| {
        const state = behavior.State orelse continue;
        for (template_behaviors) |template_behavior| {
            const template_state = template_behavior.State orelse continue;
            if (!std.mem.eql(u8, state, template_state)) continue;
            fillOptional(StateChangeBehavior, &template_behavior, behavior);
            break;
        }
    }
}
