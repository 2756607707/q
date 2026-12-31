const Component = @This();
const std = @import("std");
const pb = @import("proto").pb;

// The actor holding this box keeps the flag; the client renders the carried
// core off it. An actor with no core still publishes the component so the
// client knows the holder exists and is currently empty.
box_id: i32 = 0,

pub const transient = false;

// Owns no allocation; keeps zon.parse.free off the scalar-only payload.
pub fn deinit(comp: *Component, gpa: std.mem.Allocator) void {
    _ = comp;
    _ = gpa;
}

pub fn toProto(comp: Component) pb.ElementalHolderComponentPb {
    return .{ .Enable = comp.box_id != 0 };
}
