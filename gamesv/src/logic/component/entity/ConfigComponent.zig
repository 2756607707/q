camp: i32,
config_id: i32,
config_type: ConfigType,
entity_type: EntityType,
entity_sub_type: EntitySubType = .common,
state: EntityState,
has_condition_listener: bool = false,

pub const EntityType = enum(i32) {
    player = 0,
    npc = 1,
    monster = 2,
    scene_item = 5,
    custom = 6,
    vision = 7,
    animal = 8,
    client_only = 9,
    vehicle = 10,
    player_entity = 11,
    scene_entity = 12,
};

pub const EntitySubType = enum(i32) {
    common = 0x20,
    phantom = 0x30,
    execute = 0x40,
    @"test" = 0x50,
    common_not_show = 0x60,
    dark_tide = 0x70,
    mecha = 0x80,
    flower = 0x90,
};

pub const EntityState = enum(i32) {
    default = 0,
    sleep = 1,
    born = 2,
    other = 3,
};

pub const ConfigType = enum(i32) {
    old_entity = 0,
    level = 1,
    global = 2,
    character = 3,
    template = 4,
    prefab = 5,
};
