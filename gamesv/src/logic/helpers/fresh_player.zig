const std = @import("std");
const common = @import("common");
const Assets = @import("../../data/Assets.zig");
const comp_util = @import("../component/comp_util.zig");
const file_util = @import("../../fs/file_util.zig");
const BasicInfo = @import("../../fs/BasicInfo.zig");
const RoleInfo = @import("../../fs/RoleInfo.zig");
const WeaponItem = @import("../../fs/WeaponItem.zig");
const InventoryInfo = @import("../../fs/InventoryInfo.zig");
const CosmeticInfo = @import("../../fs/CosmeticInfo.zig");
const MotorInfo = @import("../../fs/MotorInfo.zig");
const MechaInfo = @import("../../fs/MechaInfo.zig");
const EchoInfo = @import("../../fs/EchoInfo.zig");
const PlayerSettingsInfo = @import("../../fs/PlayerSettingsInfo.zig");
const special_item_incr = @import("../../fs/special_item_incr.zig");
const player_level = @import("player_level.zig");
const FormationInfo = @import("../../fs/FormationInfo.zig");

const FileSystem = common.FileSystem;
const Allocator = std.mem.Allocator;
const legacy_default_formation_roles = [_]i32{ 1506, 1512, 1412 };

/// 3.8 LoginDefine.ELoginSex: Girl = 0, Boy = 1. 4.0 removed the
/// CreateCharacterRequest (msg 101) from the protocol, so a fresh account
/// starts on the server-side default gender index of `initial_role`.
pub const default_sex: i32 = 0;

pub fn basicInfoPath(arena: Allocator, player_id: i32) ![]const u8 {
    return std.fmt.allocPrint(arena, "player/{}/basic_info", .{player_id});
}

pub fn initialRoleId(assets: *const Assets, sex: i32) ?i32 {
    const params = assets.tables.common_params;
    if (sex >= 0 and @as(usize, @intCast(sex)) < params.initial_role.len) {
        const role_id = params.initial_role[@intCast(sex)];
        if (assets.tables.role_info.getDataById(role_id) != null) return role_id;
    }
    for (assets.tables.main_role_config.items) |config| {
        if (config.Gender == sex and config.UnlockCondition == 0) {
            if (assets.tables.role_info.getDataById(config.Id) != null) return config.Id;
        }
    }
    for (assets.tables.main_role_config.items) |config| {
        if (config.Gender == sex) {
            if (assets.tables.role_info.getDataById(config.Id) != null) return config.Id;
        }
    }
    return null;
}

pub fn initialFormationRoles(assets: *const Assets, sex: i32) []const i32 {
    const params = assets.tables.common_params;
    return if (sex == 0) params.initial_female_formation else params.initial_male_formation;
}

pub fn ensureValidFormation(formation_info: *FormationInfo, assets: *const Assets, sex: i32) void {
    const first = &formation_info.formations[0];
    const is_empty = for (first.roles) |maybe_role| {
        if (maybe_role != null) break false;
    } else true;

    if (is_empty) {
        var fallback: [1]i32 = .{0};
        var roles = initialFormationRoles(assets, sex);
        if (roles.len == 0) {
            if (initialRoleId(assets, sex)) |role_id| {
                fallback[0] = role_id;
                roles = fallback[0..1];
            } else {
                roles = &legacy_default_formation_roles;
            }
        }
        first.cur_role = roles[0];
        for (roles, 0..) |role_id, i| {
            if (i >= first.roles.len) break;
            first.roles[i] = .{
                .role_id = role_id,
                .entity_id = -1,
                .on_stage_without_control = false,
            };
        }
        formation_info.cur_formation = 0;
    } else if (formation_info.cur_formation < 0 or
        formation_info.cur_formation >= 20)
    {
        formation_info.cur_formation = 0;
    }
}

fn initialHeadPhoto(assets: *const Assets, role_id: i32) i32 {
    const role = assets.tables.role_info.getDataById(role_id) orelse return 0;
    var best_id: i32 = 0;
    var best_sort: i32 = std.math.maxInt(i32);
    for (assets.tables.player_head_re.items) |head| {
        if (head.RoleSkinId != role.SkinId) continue;
        if (best_id == 0 or head.SortIndex < best_sort) {
            best_id = head.Id;
            best_sort = head.SortIndex;
        }
    }
    return best_id;
}

pub fn bootstrap(gpa: Allocator, fs: *FileSystem, assets: *const Assets, player_id: i32) !void {
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const params = &assets.tables.common_params;

    const role_id = initialRoleId(assets, default_sex) orelse return error.NoInitialRole;
    const role_config = assets.tables.role_info.getDataById(role_id) orelse return error.NoInitialRole;

    var role = try RoleInfo.createFresh(gpa, assets, role_id);
    defer role.deinit(gpa);
    // Reuse an existing starter weapon on interrupted-bootstrap retry so the
    // account never accumulates duplicate starter weapons.
    var weapon_incr: i32 = 0;
    const weapon_dir = try std.fmt.allocPrint(arena, "player/{}/weapon", .{player_id});
    if (try fs.readDir(weapon_dir)) |readdir| {
        defer readdir.deinit();
        for (readdir.entries) |entry| if (entry.kind == .file) {
            const name = entry.basename();
            const parsed_id = std.fmt.parseInt(i32, name, 10) catch continue;
            const existing = (file_util.loadZon(WeaponItem, arena, arena, fs, "{s}/{s}", .{ weapon_dir, name }) catch continue) orelse continue;
            if (existing.id == role_config.InitWeaponItemId and existing.role_id == role_id) {
                weapon_incr = parsed_id;
                break;
            }
        };
    }
    if (weapon_incr == 0) {
        weapon_incr = try special_item_incr.next(gpa, fs, player_id);
        const weapon: WeaponItem = .{
            .id = role_config.InitWeaponItemId,
            .func_value = WeaponItem.defaultFuncValue(assets, role_config.InitWeaponItemId),
            .role_id = role_id,
        };
        try comp_util.saveStruct(fs, weapon, try std.fmt.allocPrint(arena, "player/{}/weapon/{d}", .{ player_id, weapon_incr }), arena);
    }
    role.weapon = weapon_incr;
    try comp_util.saveStruct(fs, role, try std.fmt.allocPrint(arena, "player/{}/role/{d}", .{ player_id, role_id }), arena);

    try comp_util.saveStruct(fs, InventoryInfo{}, try std.fmt.allocPrint(arena, "player/{}/{s}", .{ player_id, InventoryInfo.data_path }), arena);
    try comp_util.saveStruct(fs, CosmeticInfo{}, try std.fmt.allocPrint(arena, "player/{}/{s}", .{ player_id, CosmeticInfo.data_path }), arena);
    try comp_util.saveStruct(fs, MotorInfo{}, try std.fmt.allocPrint(arena, "player/{}/{s}", .{ player_id, MotorInfo.data_path }), arena);
    try comp_util.saveStruct(fs, MechaInfo{}, try std.fmt.allocPrint(arena, "player/{}/{s}", .{ player_id, MechaInfo.data_path }), arena);

    var calabash = try EchoInfo.defaultCalabashInfo(gpa, assets);
    defer calabash.deinit(gpa);
    try comp_util.saveStruct(fs, calabash, try std.fmt.allocPrint(arena, "player/{}/{s}", .{ player_id, EchoInfo.calabash_data_path }), arena);

    const settings: PlayerSettingsInfo = .{ .advice_show = params.AdviceDefaultShowSetting };
    try comp_util.saveStruct(fs, settings, try std.fmt.allocPrint(arena, PlayerSettingsInfo.data_path, .{player_id}), arena);

    var basic: BasicInfo = .default;
    const world_level = @max(player_level.worldLevelMinId(assets), 1);
    basic.attributes.level = 1;
    basic.attributes.exp = 0;
    basic.attributes.coin = 0;
    basic.attributes.rare_coin = 0;
    basic.attributes.cash_coin = 0;
    basic.attributes.head_photo = initialHeadPhoto(assets, role_id);
    basic.attributes.head_frame = 0;
    basic.attributes.area_id = if (params.default_area_id > 0) params.default_area_id else params.init_area_id;
    basic.attributes.name = if (params.default_name_prefix.len != 0) params.default_name_prefix else "Rover";
    basic.attributes.sign = "";
    basic.attributes.sex = default_sex;
    basic.attributes.origin_world_level = world_level;
    basic.attributes.cur_world_level = world_level;
    basic.attributes.world_level_time_stamp = 0;
    basic.attributes.world_permission = 0;
    basic.selected_main_role_id = 0;
    basic.role_show_list = &.{};
    basic.cur_card_id = params.default_background_card;
    basic.cur_player_title_id = 0;
    basic.last_modify_name_time = 0;
    basic.birthday = 0;
    basic.display_birthday = false;

    // Written last: `basic_info` existing is what marks the account as
    // initialized on the next login, so an interrupted bootstrap is retried
    // instead of falling through to the legacy dev defaults.
    try comp_util.saveStruct(fs, basic, try basicInfoPath(arena, player_id), arena);
}
