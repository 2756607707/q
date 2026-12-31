const Component = @This();
const std = @import("std");
const pb = @import("proto").pb;

// Scene-item attribute tags (the same set 3.8 renders in
// AttributesIdsComponentPb). Kept on its own entity component so a state tag
// change never collides with CheckEntityHasSceneItemAttributeTag, which reads
// exactly this list; ModifySceneItemAttributeTag and the authored
// SceneItemAttribute AttributeType/template feed it.
attribute_ids: std.ArrayListUnmanaged(i32) = .empty,

pub const transient = false;

pub fn deinit(comp: *Component, gpa: std.mem.Allocator) void {
    comp.attribute_ids.deinit(gpa);
}

pub fn toProto(comp: Component, alloc: std.mem.Allocator) !?pb.AttributesIdsComponentPb {
    if (comp.attribute_ids.items.len == 0) return null;
    var list: std.ArrayList(i32) = .empty;
    try list.appendSlice(alloc, comp.attribute_ids.items);
    return .{ .PbSceneItemAttributeIds = list };
}

pub fn has(comp: *const Component, tag: i32) bool {
    return std.mem.indexOfScalar(i32, comp.attribute_ids.items, tag) != null;
}

pub fn add(comp: *Component, gpa: std.mem.Allocator, tag: i32) !bool {
    if (comp.has(tag)) return false;
    try comp.attribute_ids.append(gpa, tag);
    return true;
}

pub fn remove(comp: *Component, tag: i32) bool {
    const i = std.mem.indexOfScalar(i32, comp.attribute_ids.items, tag) orelse return false;
    _ = comp.attribute_ids.orderedRemove(i);
    return true;
}
