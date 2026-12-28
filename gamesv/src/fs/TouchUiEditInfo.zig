const TouchUiEditInfo = @This();
const std = @import("std");
const pb = @import("proto").pb;

const Allocator = std.mem.Allocator;

pub const default: TouchUiEditInfo = .{};
pub const data_path = "touch_ui_edit";

pub const Item = struct {
    storage_id: i32 = 0,
    scale: f32 = 0,
    alpha: f32 = 0,
    offset_x: f32 = 0,
    offset_y: f32 = 0,
    hierarchy_index: i32 = 0,

    pub fn fromPb(src: pb.TouchUiEditItem) Item {
        return .{
            .storage_id = src.StorageId,
            .scale = src.Scale,
            .alpha = src.Alpha,
            .offset_x = src.OffsetX,
            .offset_y = src.OffsetY,
            .hierarchy_index = src.HierarchyIndex,
        };
    }
};

items: []Item = &.{},

pub fn findItemIndex(items: []const Item, storage_id: i32) ?usize {
    if (storage_id <= 0) return null;
    for (items, 0..) |item, index| {
        if (item.storage_id == storage_id) return index;
    }
    return null;
}

pub fn toPbItems(info: TouchUiEditInfo, arena: Allocator) !std.ArrayList(pb.TouchUiEditItem) {
    var out: std.ArrayList(pb.TouchUiEditItem) = .empty;
    try out.ensureTotalCapacity(arena, info.items.len);
    for (info.items) |item| {
        out.appendAssumeCapacity(.{
            .StorageId = item.storage_id,
            .Scale = item.scale,
            .Alpha = item.alpha,
            .OffsetX = item.offset_x,
            .OffsetY = item.offset_y,
            .HierarchyIndex = item.hierarchy_index,
            .LegacyHierarchyIndex = item.hierarchy_index,
        });
    }
    return out;
}

pub fn deinit(info: TouchUiEditInfo, gpa: Allocator) void {
    std.zon.parse.free(gpa, info);
}
