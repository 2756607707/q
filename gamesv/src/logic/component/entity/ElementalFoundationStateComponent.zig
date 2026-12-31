const Component = @This();
const std = @import("std");
const pb = @import("proto").pb;

// The core currently shaken out of this 底座 (0 while the box is still inside).
elemental_box_id: i32 = 0,
source_entity_id: i32 = 0,
state: []const u8 = "",
elemental_type: []const u8 = "",
priority: i32 = 1,

pub const transient = false;

// `state`/`elemental_type` are borrowed from the asset table (or an arena
// copy written by takeOut/putBack), never gpa-owned, so `std.zon.parse.free`
// applied to this component would free a literal. Own nothing; own the free.
pub fn deinit(comp: *Component, gpa: std.mem.Allocator) void {
    _ = comp;
    _ = gpa;
}

pub fn toProto(comp: Component, alloc: std.mem.Allocator) !?pb.EntityFoundationComponentPb {
    _ = alloc;
    if (comp.elemental_box_id == 0) return null;
    return .{ .egM = .{ .FoundationCoreInfo = .{
        .SourceEntityId = comp.source_entity_id,
        .ElementalBoxId = comp.elemental_box_id,
        .State = comp.state,
        .ElementalType = comp.elemental_type,
        .Priority = comp.priority,
        .EntityId = comp.source_entity_id,
    } } };
}
