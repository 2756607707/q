const PlayerComponentStorage = @This();
const std = @import("std");
const common = @import("common");
const Assets = @import("../../../data/Assets.zig");
const EchoInfo = @import("../../../fs/EchoInfo.zig");
const PlayerID = @import("../../PlayerID.zig");
const special_item_incr = @import("../../../fs/special_item_incr.zig");

const Allocator = std.mem.Allocator;
const FileSystem = common.FileSystem;

fs: *FileSystem,
id: PlayerID,
basic: @import("PlayerBasicComponent.zig"),
role: @import("PlayerRoleComponent.zig"),
weapon: @import("PlayerWeaponComponent.zig"),
echo: @import("PlayerEchoComponent.zig"),
cosmetic: @import("PlayerCosmeticComponent.zig"),
inventory: @import("PlayerInventoryComponent.zig"),
gacha: @import("PlayerGachaComponent.zig"),
guide: @import("PlayerGuideComponent.zig"),
map: @import("PlayerMapComponent.zig"),
music: @import("PlayerMusicComponent.zig"),
scene: @import("PlayerSceneComponent.zig"),
motor: @import("PlayerMotorComponent.zig"),
settings: @import("PlayerSettingsComponent.zig"),
quest: @import("PlayerQuestComponent.zig"),
side_quest: @import("PlayerSideQuestComponent.zig"),
client_storage: @import("PlayerClientStorageComponent.zig"),
liveness: @import("PlayerLivenessComponent.zig"),
sign: @import("PlayerSignComponent.zig"),
battle_pass: @import("PlayerBattlePassComponent.zig"),
reset: @import("PlayerResetComponent.zig"),
mail: @import("PlayerMailComponent.zig"),
photo_memory: @import("PlayerPhotoMemoryComponent.zig"),
shop: @import("PlayerShopComponent.zig"),
dungeon: @import("PlayerDungeonComponent.zig"),
world: @import("PlayerWorldComponent.zig"),
fight_photo: @import("PlayerFightPhotoComponent.zig"),
babel_tower: @import("PlayerBabelTowerComponent.zig"),
sheriff: @import("PlayerSheriffComponent.zig"),
item_exchange: @import("PlayerItemExchangeComponent.zig"),
weather: @import("PlayerWeatherComponent.zig"),
touch_ui_edit: @import("PlayerTouchUiEditComponent.zig"),
illustrated: @import("PlayerIllustratedComponent.zig"),
activity_extra: @import("PlayerActivityExtraComponent.zig"),

pub fn init(gpa: Allocator, fs: *FileSystem, assets: *const Assets, player_id: i32) !PlayerComponentStorage {
    var role = try @import("PlayerRoleComponent.zig").init(gpa, fs, assets, player_id);
    errdefer role.deinit(gpa);
    var weapon = try @import("PlayerWeaponComponent.zig").init(gpa, fs, assets, player_id);
    errdefer weapon.deinit(gpa);
    var echo = try @import("PlayerEchoComponent.zig").init(gpa, fs, assets, player_id);
    errdefer echo.deinit(gpa);

    const next_special_item_id = @max(
        special_item_incr.nextAfterMaps(.{ &weapon.weapon_map, &echo.echo_map }),
        EchoInfo.nextAfterPresetGroups(echo.preset_info.groups),
    );
    try special_item_incr.ensureAtLeast(
        gpa,
        fs,
        player_id,
        next_special_item_id,
    );

    return .{
        .fs = fs,
        .id = .{ .id = player_id },
        .basic = try .init(gpa, fs, player_id),
        .role = role,
        .weapon = weapon,
        .echo = echo,
        .cosmetic = try .init(gpa, fs, assets, player_id),
        .inventory = try .init(gpa, fs, assets, player_id),
        .gacha = try .init(gpa, fs, player_id),
        .guide = try .init(gpa, fs, player_id),
        .map = try .init(gpa, fs, player_id),
        .music = try .init(gpa, fs, player_id),
        .scene = try .init(gpa, fs, player_id),
        .motor = try .init(gpa, fs, assets, player_id),
        .settings = try .init(gpa, fs, player_id),
        .quest = try .init(gpa, fs, player_id),
        .side_quest = try .init(gpa, fs, player_id),
        .client_storage = try .init(gpa, fs, player_id),
        .liveness = try .init(gpa, fs, player_id),
        .sign = try .init(gpa, fs, player_id),
        .battle_pass = try .init(gpa, fs, player_id),
        .reset = try .init(gpa, fs, player_id),
        .mail = try .init(gpa, fs, player_id),
        .photo_memory = try .init(gpa, fs, player_id),
        .shop = try .init(gpa, fs, player_id),
        .dungeon = try .init(gpa, fs, player_id),
        .world = try .init(gpa, fs, player_id),
        .fight_photo = try .init(gpa, fs, player_id),
        .babel_tower = try .init(gpa, fs, player_id),
        .sheriff = try .init(gpa, fs, player_id),
        .item_exchange = try .init(gpa, fs, player_id),
        .weather = try .init(gpa, fs, player_id),
        .touch_ui_edit = try .init(gpa, fs, player_id),
        .illustrated = try .init(gpa, fs, player_id),
        .activity_extra = try .init(gpa, fs, player_id),
    };
}

pub fn deinit(pcs: *PlayerComponentStorage, gpa: Allocator) void {
    pcs.basic.deinit(gpa);
    pcs.role.deinit(gpa);
    pcs.weapon.deinit(gpa);
    pcs.echo.deinit(gpa);
    pcs.cosmetic.deinit(gpa);
    pcs.inventory.deinit(gpa);
    pcs.gacha.deinit(gpa);
    pcs.guide.deinit(gpa);
    pcs.map.deinit(gpa);
    pcs.music.deinit(gpa);
    pcs.scene.deinit(gpa);
    pcs.motor.deinit(gpa);
    pcs.settings.deinit(gpa);
    pcs.quest.deinit(gpa);
    pcs.side_quest.deinit(gpa);
    pcs.client_storage.deinit(gpa);
    pcs.liveness.deinit(gpa);
    pcs.sign.deinit(gpa);
    pcs.battle_pass.deinit(gpa);
    pcs.reset.deinit(gpa);
    pcs.mail.deinit(gpa);
    pcs.photo_memory.deinit(gpa);
    pcs.shop.deinit(gpa);
    pcs.dungeon.deinit(gpa);
    pcs.world.deinit(gpa);
    pcs.fight_photo.deinit(gpa);
    pcs.babel_tower.deinit(gpa);
    pcs.sheriff.deinit(gpa);
    pcs.item_exchange.deinit(gpa);
    pcs.weather.deinit(gpa);
    pcs.touch_ui_edit.deinit(gpa);
    pcs.illustrated.deinit(gpa);
    pcs.activity_extra.deinit(gpa);
}

pub fn hasComponent(comptime Component: type) bool {
    if (comptime std.meta.activeTag(@typeInfo(Component)) != .pointer) return false;

    const ComponentType = comptime std.meta.Child(Component);
    inline for (comptime std.meta.fields(PlayerComponentStorage)) |field| {
        if (field.type == ComponentType) {
            return true;
        }
    }

    return false;
}

pub inline fn extract(pcs: *PlayerComponentStorage, comptime Component: type) Component {
    if (comptime std.meta.activeTag(@typeInfo(Component)) != .pointer) return null;

    const ComponentType = comptime std.meta.Child(Component);
    inline for (comptime std.meta.fields(PlayerComponentStorage)) |field| {
        if (field.type == ComponentType) {
            return &@field(pcs, field.name);
        }
    }

    @compileError("no component of type '" ++ @typeName(Component) ++ "' in PlayerComponentStorage");
}
