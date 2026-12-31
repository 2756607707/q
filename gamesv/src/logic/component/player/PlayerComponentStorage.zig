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
illustrated: @import("PlayerIllustratedComponent.zig"),
map: @import("PlayerMapComponent.zig"),
music: @import("PlayerMusicComponent.zig"),
scene: @import("PlayerSceneComponent.zig"),
motor: @import("PlayerMotorComponent.zig"),
settings: @import("PlayerSettingsComponent.zig"),
mecha: @import("PlayerMechaComponent.zig"),
quest: @import("PlayerQuestComponent.zig"),
side_quest: @import("PlayerSideQuestComponent.zig"),
dungeon: @import("PlayerDungeonComponent.zig"),
world: @import("PlayerWorldComponent.zig"),
shop: @import("PlayerShopComponent.zig"),
liveness: @import("PlayerLivenessComponent.zig"),
battle_pass: @import("PlayerBattlePassComponent.zig"),
reset: @import("PlayerResetComponent.zig"),
item_exchange: @import("PlayerItemExchangeComponent.zig"),
client_storage: @import("PlayerClientStorageComponent.zig"),
photo_memory: @import("PlayerPhotoMemoryComponent.zig"),
sheriff: @import("PlayerSheriffComponent.zig"),
mail: @import("PlayerMailComponent.zig"),
babel_tower: @import("PlayerBabelTowerComponent.zig"),
activity_extra: @import("PlayerActivityExtraComponent.zig"),
fight_photo: @import("PlayerFightPhotoComponent.zig"),
sign: @import("PlayerSignComponent.zig"),
regional_activity: @import("PlayerRegionalActivityComponent.zig"),
phone: @import("PlayerPhoneComponent.zig"),

pub fn init(gpa: Allocator, fs: *FileSystem, assets: *const Assets, player_id: i32) !PlayerComponentStorage {
    var probe_arena_state = std.heap.ArenaAllocator.init(gpa);
    defer probe_arena_state.deinit();
    const probe_arena = probe_arena_state.allocator();
    const fresh_player = @import("../../helpers/fresh_player.zig");
    const fresh = (try fs.readFile(probe_arena, try fresh_player.basicInfoPath(probe_arena, player_id))) == null;
    if (fresh) try fresh_player.bootstrap(gpa, fs, assets, player_id);

    var role = try @import("PlayerRoleComponent.zig").init(gpa, fs, assets, player_id);
    errdefer role.deinit(gpa);
    var weapon = try @import("PlayerWeaponComponent.zig").init(gpa, fs, assets, player_id);
    errdefer weapon.deinit(gpa);
    var echo = try @import("PlayerEchoComponent.zig").init(gpa, fs, assets, player_id);
    errdefer echo.deinit(gpa);
    var dungeon = try @import("PlayerDungeonComponent.zig").init(gpa, fs, player_id);
    errdefer dungeon.deinit(gpa);
    var world = try @import("PlayerWorldComponent.zig").init(gpa, fs, player_id);
    errdefer world.deinit(gpa);
    var shop = try @import("PlayerShopComponent.zig").init(gpa, fs, player_id);
    errdefer shop.deinit(gpa);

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
        .illustrated = try .init(gpa, fs, player_id),
        .map = try .init(gpa, fs, player_id),
        .music = try .init(gpa, fs, player_id),
        .scene = try .init(gpa, fs, player_id),
        .motor = try .init(gpa, fs, assets, player_id),
        .settings = try .init(gpa, fs, player_id),
        .mecha = try .init(gpa, fs, assets, player_id),
        .quest = try .init(gpa, fs, player_id),
        .side_quest = try .init(gpa, fs, player_id),
        .dungeon = try .init(gpa, fs, player_id),
        .world = try .init(gpa, fs, player_id),
        .shop = try .init(gpa, fs, player_id),
        .liveness = try .init(gpa, fs, player_id),
        .battle_pass = try .init(gpa, fs, player_id),
        .reset = try .init(gpa, fs, player_id),
        .item_exchange = try .init(gpa, fs, player_id),
        .client_storage = try .init(gpa, fs, player_id),
        .photo_memory = try .init(gpa, fs, player_id),
        .sheriff = try .init(gpa, fs, player_id),
        .mail = try .init(gpa, fs, player_id),
        .babel_tower = try .init(gpa, fs, player_id),
        .activity_extra = try .init(gpa, fs, player_id),
        .fight_photo = try .init(gpa, fs, player_id),
        .sign = try .init(gpa, fs, player_id),
        .regional_activity = try .init(gpa, fs, player_id),
        .phone = try .init(gpa, fs, player_id),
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
    pcs.illustrated.deinit(gpa);
    pcs.map.deinit(gpa);
    pcs.music.deinit(gpa);
    pcs.scene.deinit(gpa);
    pcs.motor.deinit(gpa);
    pcs.settings.deinit(gpa);
    pcs.mecha.deinit(gpa);
    pcs.quest.deinit(gpa);
    pcs.side_quest.deinit(gpa);
    pcs.dungeon.deinit(gpa);
    pcs.world.deinit(gpa);
    pcs.shop.deinit(gpa);
    pcs.liveness.deinit(gpa);
    pcs.battle_pass.deinit(gpa);
    pcs.reset.deinit(gpa);
    pcs.item_exchange.deinit(gpa);
    pcs.client_storage.deinit(gpa);
    pcs.photo_memory.deinit(gpa);
    pcs.sheriff.deinit(gpa);
    pcs.mail.deinit(gpa);
    pcs.babel_tower.deinit(gpa);
    pcs.activity_extra.deinit(gpa);
    pcs.fight_photo.deinit(gpa);
    pcs.sign.deinit(gpa);
    pcs.regional_activity.deinit(gpa);
    pcs.phone.deinit(gpa);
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
