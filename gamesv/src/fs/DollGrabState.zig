const DollGrabState = @This();
const std = @import("std");

pub const default: DollGrabState = .{};
pub const data_path = "doll_grab_info";

pub const MachineState = struct {
    entity_id: i32 = 0,
    session_score: i32 = 0,
    high_score: i32 = 0,
    accumulated_score: i32 = 0,
    paused: bool = false,
    playing: bool = false,
    pending_item_ids: []i32 = &.{},
};

pub const DeliveryState = struct {
    showcase_entity_id: i32 = 0,
    doll_ids: []i32 = &.{},
};

pub const ItemCount = struct {
    item_id: i32 = 0,
    count: i32 = 0,
};

machines: []MachineState = &.{},
deliveries: []DeliveryState = &.{},
collected: []ItemCount = &.{},
