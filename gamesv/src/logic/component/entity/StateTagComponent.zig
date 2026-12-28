const Component = @This();
const pb = @import("proto").pb;
const mem = @import("../../../mem.zig");

state_tag_id: i32 = 0,
lift_floor: i32 = 0,
beacon_tracking: ?bool = null,
position_sender: i32 = 0,

pub fn toProto(comp: Component) !pb.StateTagComponentPb {
    return .{ .StateTagId = comp.state_tag_id };
}
