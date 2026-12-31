const std = @import("std");
const Components = @import("entity_components/Components.zig");

Id: i32,
BlueprintType: []const u8,
Name: std.json.Value = .null,
ComponentsData: Components,
