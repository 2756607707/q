const Component = @This();
const pb = @import("proto").pb;
const mem = @import("../../../mem.zig");
const std = @import("std");
const sliceToArrayList = @import("EntityComponentStorage.zig").sliceToArrayList;

pub const Entry = struct {
    Type: i32,
    EntityId: i64 = 0,
};

list: []Entry = &.{},

pub fn toProto(comp: Component, alloc: mem.Alloc) !pb.FollowerComponentPb {
    var follower_list = std.ArrayList(pb.FollowerList).empty;
    const FollowerType = @FieldType(pb.FollowerList, "Type");
    const EnumType = if (@typeInfo(FollowerType) == .optional) @typeInfo(FollowerType).optional.child else FollowerType;
    for (comp.list) |item| {
        const kind = std.enums.fromInt(EnumType, item.Type) orelse continue;
        try follower_list.append(alloc.arena, .{
            .Type = kind,
            .EntityId = item.EntityId,
        });
    }
    return .{
        .FollowerList = follower_list,
    };
}
