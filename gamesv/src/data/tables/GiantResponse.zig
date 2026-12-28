const std = @import("std");
pub const GiantResponse_TriggerConditions_ConditionsEntry_StableValueOption_Range_MinValue = struct {
    Boundary: []const u8 = "",
    Value: i32 = 0,
};
pub const GiantResponse_TriggerConditions_ConditionsEntry_StableValueOption_Range_MaxValue = struct {
    Boundary: []const u8 = "",
    Value: i32 = 0,
};
pub const GiantResponse_TriggerConditions_ConditionsEntry_StableValueOption_Range = struct {
    MinValue: GiantResponse_TriggerConditions_ConditionsEntry_StableValueOption_Range_MinValue = .{},
    MaxValue: GiantResponse_TriggerConditions_ConditionsEntry_StableValueOption_Range_MaxValue = .{},
};
pub const GiantResponse_TriggerConditions_ConditionsEntry_StableValueOption = struct {
    Type: []const u8 = "",
    Range: GiantResponse_TriggerConditions_ConditionsEntry_StableValueOption_Range = .{},
    EcoType: []const u8 = "",
};
pub const GiantResponse_TriggerConditions_ConditionsEntry = struct {
    Type: []const u8 = "",
    RoleState: []const u8 = "",
    StableValueOption: GiantResponse_TriggerConditions_ConditionsEntry_StableValueOption = .{},
    AreaId: i32 = 0,
};
pub const GiantResponse_TriggerConditions = struct {
    Type: i32 = 0,
    Conditions: []const GiantResponse_TriggerConditions_ConditionsEntry = &.{},
};
pub const GiantResponse_ResponseFunctionsEntry_FlowConfig = struct {
    FlowListName: []const u8 = "",
    FlowId: i32 = 0,
    StateId: i32 = 0,
};
pub const GiantResponse_ResponseFunctionsEntry = struct {
    Type: []const u8 = "",
    FlowConfig: GiantResponse_ResponseFunctionsEntry_FlowConfig = .{},
};

Id: i32,
Desc: []const u8 = "",
TriggerConditions: GiantResponse_TriggerConditions = .{},
ResponseFunctions: []const GiantResponse_ResponseFunctionsEntry = &.{},
