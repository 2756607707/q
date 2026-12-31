const HonamiStoryState = @This();
const std = @import("std");

pub const default: HonamiStoryState = .{};
pub const data_path = "honami_story";

pub const AreaState = struct {
    id: i32 = 0,
    cleared: bool = false,
    secret_claimed: bool = false,
    danger_level: i32 = 0,
};

pub const CountState = struct {
    id: i32 = 0,
    count: i32 = 0,
};

pub const TowerState = struct {
    floor: i32 = 0,
    cleared: bool = false,
    danger_level: i32 = 0,
};

pub const BagItemState = struct {
    incr_id: i32 = 0,
    item_id: i32 = 0,
    pos: i32 = -1,
    is_cross: bool = false,
    func_value: i32 = 0,
    main_prop_library_id: i32 = 0,
    ori_buff_temp_ids: []i32 = &.{},
    child_buff_temp_ids: []i32 = &.{},
};

pub const RoleState = struct {
    role_id: i32 = 0,
    unlocked_slots: []i32 = &.{},
    dress_weapon: i32 = 0,
};

pub const ShopBuyState = struct {
    id: i32 = 0,
    count: i32 = 0,
};

activity_id: i32 = 0,
areas: []AreaState = &.{},
mascot_claimed: []i32 = &.{},
collection: []CountState = &.{},
collection_claimed: []i32 = &.{},
score_claimed: []i32 = &.{},
resident_claimed: []i32 = &.{},
limit_claimed: []i32 = &.{},
area_task_claimed: []i32 = &.{},
talents: []i32 = &.{},
life_support_level: i32 = 0,
tower: []TowerState = &.{},
tower_danger_level: i32 = 0,
initialized: bool = false,
next_incr_id: i32 = 1,
bag_items: []BagItemState = &.{},
roles: []RoleState = &.{},
unlocked_weapons: []i32 = &.{},
limit_shop_consumed: i32 = 0,
total_revenue: i32 = 0,
shop_bought: []ShopBuyState = &.{},
