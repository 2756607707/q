const std = @import("std");
const pb = @import("proto").pb;
const Transaction = @import("../handlers.zig").Transaction;
const mem = @import("../../mem.zig");
const FileSystem = @import("common").FileSystem;
const Assets = @import("../../data/Assets.zig");
const comp_util = @import("../../logic/component/comp_util.zig");
const GachaInfo = @import("../../fs/GachaInfo.zig");
const GachaViewInfo = @import("../../data/tables/GachaViewInfo.zig");
const PlayerGachaComponent = @import("../../logic/component/player/PlayerGachaComponent.zig");
const inventory_helper = @import("../../logic/helpers/inventory.zig");
const InventoryInfo = @import("../../fs/InventoryInfo.zig");
const RoleInfo = @import("../../fs/RoleInfo.zig");
const WeaponItem = @import("../../fs/WeaponItem.zig");
const special_item_incr = @import("../../fs/special_item_incr.zig");
const PlayerInventoryComponent = @import("../../logic/component/player/PlayerInventoryComponent.zig");
const PlayerRoleComponent = @import("../../logic/component/player/PlayerRoleComponent.zig");
const PlayerWeaponComponent = @import("../../logic/component/player/PlayerWeaponComponent.zig");
const PlayerEchoComponent = @import("../../logic/component/player/PlayerEchoComponent.zig");
const RoleHelper = @import("../../logic/helpers/role.zig");
const RoleStats = @import("../../logic/helpers/role_stats.zig");
const quest_reward = @import("../../logic/helpers/quest_reward.zig");
const file_util = @import("../../fs/file_util.zig");
const EventQueue = @import("../../logic/EventQueue.zig");
const DailyResetScheduler = @import("../../logic/schedulers/DailyResetScheduler.zig");
const log_capture = @import("../../log_capture.zig");
const daily_progress = @import("../../logic/helpers/daily_progress.zig");

const Io = std.Io;
const gacha_rates = Assets.DataTables.Config.gacha_rates;

fn nowSeconds(io: Io) i64 {
    const realtime_clock: std.Io.Clock = .real;
    return realtime_clock.now(io).toSeconds();
}

fn refreshDaily(banner: *GachaInfo.Banner, now: i64) void {
    const day = DailyResetScheduler.dayIndex(now);
    if (banner.day_index != day) {
        banner.day_index = day;
        banner.daily_pulls = 0;
    }
}

const GachaViewType = struct {
    const novice = 1;
    const featured_role = 2;
    const featured_weapon = 3;
    const standard_role = 4;
    const standard_weapon = 5;
    const beginner_choice = 6;
    const anniversary_role = 7;
    const anniversary_weapon = 8;
    const new_voyage_role = 9;
    const new_voyage_weapon = 10;
    const collab_role = 11;
    const collab_weapon = 12;
};

fn saveGachaInfo(alloc: mem.Alloc, fs: *FileSystem, comp: *PlayerGachaComponent) !void {
    const path = try std.fmt.allocPrint(alloc.arena, "player/{}/{s}", .{ comp.player_id, GachaInfo.data_path });
    try comp_util.saveStruct(fs, comp.info, path, alloc.arena);
}

fn gachaInfoView(
    info: GachaInfo,
    work_banner: GachaInfo.Banner,
    work_bucket: GachaInfo.Bucket,
    arena: std.mem.Allocator,
) !GachaInfo {
    var view = info;
    const banners = try arena.dupe(GachaInfo.Banner, info.banners);
    for (banners) |*banner| {
        if (banner.id == work_banner.id) banner.* = work_banner;
    }
    const buckets = try arena.dupe(GachaInfo.Bucket, info.buckets);
    for (buckets) |*bucket| {
        if (bucket.id == work_bucket.id) bucket.* = work_bucket;
    }
    view.banners = banners;
    view.buckets = buckets;
    return view;
}

fn firstPoolId(assets: *const Assets, gacha_id: i32) i32 {
    var best_id: i32 = 0;
    var best_sort: i32 = std.math.maxInt(i32);
    for (assets.tables.gacha_pool.items) |pool| {
        if (pool.GachaId != gacha_id) continue;
        if (pool.Sort < best_sort or (pool.Sort == best_sort and (best_id == 0 or pool.Id < best_id))) {
            best_id = pool.Id;
            best_sort = pool.Sort;
        }
    }
    return best_id;
}

fn gachaRuleGroupId(assets: *const Assets, gacha_id: i32) i32 {
    if (assets.tables.gacha.getDataById(gacha_id)) |gacha| {
        if (gacha.RuleGroupId != 0) return gacha.RuleGroupId;
    }
    return gacha_id;
}

fn poolBelongsToGacha(assets: *const Assets, gacha_id: i32, pool_id: i32) bool {
    for (assets.tables.gacha_pool.items) |pool| {
        if (pool.GachaId == gacha_id and pool.Id == pool_id) return true;
    }
    return false;
}

fn selectedPoolView(assets: *const Assets, banner: *GachaInfo.Banner) ?GachaViewInfo {
    const pool_id = if (banner.selected_pool_id != 0 and poolBelongsToGacha(assets, banner.id, banner.selected_pool_id))
        banner.selected_pool_id
    else
        firstPoolId(assets, banner.id);
    if (pool_id == 0) return null;
    banner.selected_pool_id = pool_id;
    return assets.tables.gacha_view_info.getDataById(pool_id);
}

fn appendI32List(list: *std.ArrayList(i32), arena: std.mem.Allocator, values: []const i32) !void {
    try list.ensureUnusedCapacity(arena, values.len);
    for (values) |value| list.appendAssumeCapacity(value);
}

fn poolTitle(view_type: i32) []const u8 {
    return switch (view_type) {
        GachaViewType.novice => "Novice Convene",
        GachaViewType.featured_role, GachaViewType.anniversary_role, GachaViewType.new_voyage_role, GachaViewType.collab_role => "Featured Resonator Convene",
        GachaViewType.featured_weapon, GachaViewType.anniversary_weapon, GachaViewType.new_voyage_weapon, GachaViewType.collab_weapon => "Featured Weapon Convene",
        GachaViewType.standard_role => "Standard Resonator Convene",
        GachaViewType.standard_weapon => "Standard Weapon Convene",
        GachaViewType.beginner_choice => "Beginner's Choice Convene",
        else => "Convene",
    };
}

fn poolDescription(view_type: i32) []const u8 {
    return switch (view_type) {
        GachaViewType.novice => "Novice Convene",
        GachaViewType.featured_role, GachaViewType.anniversary_role, GachaViewType.new_voyage_role, GachaViewType.collab_role => "Every 10 Convenes guarantees a\n4-Star or above item.\nA 5-Star Character is guaranteed\nwithin 80 Convenes.",
        GachaViewType.featured_weapon, GachaViewType.anniversary_weapon, GachaViewType.new_voyage_weapon, GachaViewType.collab_weapon => "Featured Weapon Convene Event",
        GachaViewType.standard_role => "Standard Resonator Convene",
        GachaViewType.standard_weapon => "Standard Weapon Convene",
        GachaViewType.beginner_choice => "Beginner's Choice Convene",
        else => "Convene Event",
    };
}

fn displayText(key: []const u8, fallback: []const u8) []const u8 {
    return if (std.mem.startsWith(u8, key, "Text_")) fallback else key;
}

fn buildPoolInfo(arena: std.mem.Allocator, view: GachaViewInfo) !pb.GachaPoolInfo {
    var show_ids: std.ArrayList(i32) = .empty;
    var up_ids: std.ArrayList(i32) = .empty;
    var preview_ids: std.ArrayList(i32) = .empty;
    try appendI32List(&show_ids, arena, view.ShowIdList);
    try appendI32List(&up_ids, arena, view.UpList);
    try appendI32List(&preview_ids, arena, view.PreviewIdList);

    return .{
        .Id = view.Id,
        .BeginTime = 0,
        .EndTime = 0,
        .Title = displayText(view.SummaryTitle, poolTitle(view.Type)),
        .Description = displayText(view.SummaryDescribe, poolDescription(view.Type)),
        .UiType = view.Type,
        .ThemeColor = view.ThemeColor,
        .ShowIdList = show_ids,
        .UpList = up_ids,
        .PreviewIdList = preview_ids,
        .ComplianceDetail = "",
    };
}

fn isBeginnerChoice(gacha_id: i32, view_type: i32) bool {
    return view_type == GachaViewType.beginner_choice and gacha_id == 5;
}

fn gachaConsumes(arena: std.mem.Allocator, gacha_id: i32, view_type: i32) !std.ArrayList(pb.GachaConsume) {
    var consumes: std.ArrayList(pb.GachaConsume) = .empty;
    if (view_type == GachaViewType.novice) {
        try consumes.append(arena, .{ .Times = 10, .Consume = 8 });
    } else if (isBeginnerChoice(gacha_id, view_type)) {
        try consumes.append(arena, .{ .Times = 1, .Consume = 1 });
    } else {
        try consumes.append(arena, .{ .Times = 1, .Consume = 1 });
        try consumes.append(arena, .{ .Times = 10, .Consume = 10 });
    }
    return consumes;
}

fn resourcesId(view_type: i32) []const u8 {
    return switch (view_type) {
        GachaViewType.featured_role, GachaViewType.anniversary_role, GachaViewType.new_voyage_role, GachaViewType.collab_role => "UiItem_RoleUpGachaPool",
        GachaViewType.featured_weapon, GachaViewType.anniversary_weapon, GachaViewType.new_voyage_weapon, GachaViewType.collab_weapon => "UiItem_WeaponGachaPool",
        GachaViewType.novice => "UiItem_NewPlayerGachaPool",
        else => "UiItem_BaseGachaPool",
    };
}

fn buildGachaInfo(
    alloc: mem.Alloc,
    assets: *const Assets,
    gacha_comp: *PlayerGachaComponent,
    gacha_id: i32,
    now: i64,
) !?pb.GachaInfo {
    const first_pool_id = firstPoolId(assets, gacha_id);
    const banner = try gacha_comp.info.ensureBanner(alloc.gpa, gacha_id, first_pool_id);
    refreshDaily(banner, now);
    const view = selectedPoolView(assets, banner) orelse return null;

    var pools: std.ArrayList(pb.GachaPoolInfo) = .empty;
    for (assets.tables.gacha_pool.items) |pool| {
        if (pool.GachaId != gacha_id) continue;
        const pool_view = assets.tables.gacha_view_info.getDataById(pool.Id) orelse continue;
        try pools.append(alloc.arena, try buildPoolInfo(alloc.arena, pool_view));
    }
    if (pools.items.len == 0) return null;

    return .{
        .Id = gacha_id,
        .TodayTimes = banner.daily_pulls,
        .TotalTimes = banner.total_pulls,
        .ItemId = inventory_helper.gachaCurrencyItemId(gacha_id, view.Type),
        .GachaConsumes = try gachaConsumes(alloc.arena, gacha_id, view.Type),
        .UsePoolId = banner.selected_pool_id,
        .Pools = pools,
        .BeginTime = 0,
        .EndTime = 0,
        .DailyLimitTimes = 0,
        .TotalLimitTimes = 0,
        .ResourcesId = resourcesId(view.Type),
    };
}

pub fn onGachaInfoRequest(
    txn: *Transaction(pb.GachaInfoRequest),
    alloc: mem.Alloc,
    io: Io,
    fs: *FileSystem,
    assets: *const Assets,
    gacha_comp: *PlayerGachaComponent,
) !void {
    const now = nowSeconds(io);
    var infos: std.ArrayList(pb.GachaInfo) = .empty;
    for (assets.tables.gacha.items) |gacha| {
        if (try buildGachaInfo(alloc, assets, gacha_comp, gacha.Id, now)) |info| {
            try infos.append(alloc.arena, info);
        }
    }
    std.mem.sort(pb.GachaInfo, infos.items, assets, gachaInfoOlderFirst);
    try saveGachaInfo(alloc, fs, gacha_comp);

    txn.respond(.{
        .ErrorCode = .Success,
        .GachaInfos = infos,
        .DailyTotalLeftTimes = -1,
    });
}

fn gachaSortValue(assets: *const Assets, gacha_id: i32) i32 {
    if (assets.tables.gacha.getDataById(gacha_id)) |gacha| return gacha.Sort;
    return std.math.maxInt(i32);
}

fn gachaViewType(assets: *const Assets, gacha_id: i32) i32 {
    const pool_id = firstPoolId(assets, gacha_id);
    if (pool_id == 0) return 0;
    if (assets.tables.gacha_view_info.getDataById(pool_id)) |view| return view.Type;
    return 0;
}

fn gachaFamilyRank(view_type: i32) i32 {
    return switch (view_type) {
        GachaViewType.featured_role,
        GachaViewType.anniversary_role,
        GachaViewType.new_voyage_role,
        GachaViewType.collab_role,
        => 10,
        GachaViewType.featured_weapon,
        GachaViewType.anniversary_weapon,
        GachaViewType.new_voyage_weapon,
        GachaViewType.collab_weapon,
        => 20,
        GachaViewType.novice => 30,
        GachaViewType.beginner_choice => 40,
        GachaViewType.standard_role => 50,
        GachaViewType.standard_weapon => 60,
        else => 100,
    };
}

fn gachaSubRank(view_type: i32) i32 {
    return switch (view_type) {
        GachaViewType.collab_role,
        GachaViewType.collab_weapon,
        => 1,
        else => 0,
    };
}

fn gachaInfoOlderFirst(assets: *const Assets, lhs: pb.GachaInfo, rhs: pb.GachaInfo) bool {
    const lhs_type = gachaViewType(assets, lhs.Id);
    const rhs_type = gachaViewType(assets, rhs.Id);
    const lhs_family = gachaFamilyRank(lhs_type);
    const rhs_family = gachaFamilyRank(rhs_type);
    if (lhs_family != rhs_family) return lhs_family < rhs_family;

    const lhs_sub = gachaSubRank(lhs_type);
    const rhs_sub = gachaSubRank(rhs_type);
    if (lhs_sub != rhs_sub) return lhs_sub < rhs_sub;

    const lhs_sort = gachaSortValue(assets, lhs.Id);
    const rhs_sort = gachaSortValue(assets, rhs.Id);
    if (lhs_sort != rhs_sort) return lhs_sort < rhs_sort;

    return lhs.Id < rhs.Id;
}

pub fn onGachaUsePoolRequest(
    txn: *Transaction(pb.GachaUsePoolRequest),
    alloc: mem.Alloc,
    fs: *FileSystem,
    assets: *const Assets,
    gacha_comp: *PlayerGachaComponent,
) !void {
    const request = txn.message;
    if (!poolBelongsToGacha(assets, request.GachaId, request.PoolId)) {
        txn.respond(.{ .ErrorCode = .ErrGachaPoolConfigNotFound });
        return;
    }

    const banner = try gacha_comp.info.ensureBanner(alloc.gpa, request.GachaId, request.PoolId);
    banner.selected_pool_id = request.PoolId;
    try saveGachaInfo(alloc, fs, gacha_comp);

    txn.respond(.{ .ErrorCode = .Success });
}

fn appendDetailItems(
    arena: std.mem.Allocator,
    assets: *const Assets,
    list: *std.ArrayList(pb.GachaItem),
    values: []const i32,
    view_type: i32,
    quality: i32,
    is_up: bool,
) !void {
    for (values) |item_id| {
        if (containsDetailItem(list.items, item_id)) continue;
        if (itemQuality(assets, item_id) == quality and itemMatchesBanner(assets, item_id, view_type, quality)) {
            try list.append(arena, .{ .ItemId = item_id, .IsUp = is_up });
        }
    }
}

fn appendDetailItemsExcluding(
    arena: std.mem.Allocator,
    assets: *const Assets,
    list: *std.ArrayList(pb.GachaItem),
    values: []const i32,
    exclude_a: []const i32,
    exclude_b: []const i32,
    view_type: i32,
    quality: i32,
    is_up: bool,
) !void {
    for (values) |item_id| {
        if (containsI32(exclude_a, item_id) or containsI32(exclude_b, item_id)) continue;
        if (containsDetailItem(list.items, item_id)) continue;
        if (itemQuality(assets, item_id) == quality and itemMatchesBanner(assets, item_id, view_type, quality)) {
            try list.append(arena, .{ .ItemId = item_id, .IsUp = is_up });
        }
    }
}

fn buildUpDetailList(
    arena: std.mem.Allocator,
    assets: *const Assets,
    view: GachaViewInfo,
    quality: i32,
) !std.ArrayList(pb.GachaItem) {
    var list: std.ArrayList(pb.GachaItem) = .empty;
    if (!isFeaturedView(view.Type)) return list;
    try appendDetailItems(arena, assets, &list, view.ShowIdList, view.Type, quality, true);
    try appendDetailItems(arena, assets, &list, view.UpList, view.Type, quality, true);
    return list;
}

fn buildRegularDetailList(
    arena: std.mem.Allocator,
    assets: *const Assets,
    view: GachaViewInfo,
    quality: i32,
) !std.ArrayList(pb.GachaItem) {
    var list: std.ArrayList(pb.GachaItem) = .empty;
    const exclude_show = if (isFeaturedView(view.Type) and quality >= 4) view.ShowIdList else &.{};
    const exclude_up = if (isFeaturedView(view.Type) and quality >= 4) view.UpList else &.{};
    try appendDetailItemsExcluding(arena, assets, &list, view.PreviewIdList, exclude_show, exclude_up, view.Type, quality, false);
    if (list.items.len == 0) {
        try appendFallbackDetailItems(arena, assets, &list, view.Type, quality, exclude_show, exclude_up);
    }
    return list;
}

fn buildConfiguredDetailList(
    arena: std.mem.Allocator,
    assets: *const Assets,
    view: GachaViewInfo,
    quality: i32,
    is_up: bool,
) !std.ArrayList(pb.GachaItem) {
    var list: std.ArrayList(pb.GachaItem) = .empty;
    try appendDetailItems(arena, assets, &list, view.ShowIdList, view.Type, quality, is_up);
    try appendDetailItems(arena, assets, &list, view.UpList, view.Type, quality, is_up);
    try appendDetailItems(arena, assets, &list, view.PreviewIdList, view.Type, quality, is_up);
    return list;
}

fn buildStandardFiveStarResonatorDetailList(
    arena: std.mem.Allocator,
    assets: *const Assets,
) !std.ArrayList(pb.GachaItem) {
    var list: std.ArrayList(pb.GachaItem) = .empty;
    const standard = try buildStandardFiveStarResonators(arena, assets);
    for (standard.items) |item_id| {
        try list.append(arena, .{ .ItemId = item_id, .IsUp = false });
    }
    return list;
}

fn buildFiveStarRoleDetailList(
    arena: std.mem.Allocator,
    assets: *const Assets,
    view: GachaViewInfo,
) !std.ArrayList(pb.GachaItem) {
    if (isFeaturedResonatorView(view.Type)) return buildUpDetailList(arena, assets, view, 5);
    return switch (view.Type) {
        GachaViewType.standard_role,
        GachaViewType.novice,
        GachaViewType.beginner_choice,
        => buildConfiguredDetailList(arena, assets, view, 5, false),
        else => .empty,
    };
}

fn buildFiveStarWeaponDetailList(
    arena: std.mem.Allocator,
    assets: *const Assets,
    view: GachaViewInfo,
) !std.ArrayList(pb.GachaItem) {
    if (isFeaturedWeaponView(view.Type)) return buildUpDetailList(arena, assets, view, 5);
    if (isFeaturedResonatorView(view.Type)) return buildStandardFiveStarResonatorDetailList(arena, assets);
    if (view.Type == GachaViewType.standard_weapon) return buildConfiguredDetailList(arena, assets, view, 5, false);
    return .empty;
}

fn buildThreeStarDetailList(
    arena: std.mem.Allocator,
    assets: *const Assets,
    view: GachaViewInfo,
) !std.ArrayList(pb.GachaItem) {
    var list: std.ArrayList(pb.GachaItem) = .empty;
    try appendDetailItems(arena, assets, &list, view.PreviewIdList, view.Type, 3, false);
    if (list.items.len == 0) {
        try appendFallbackDetailItems(arena, assets, &list, view.Type, 3, &.{}, &.{});
    }
    return list;
}

pub fn onGachaPoolDetailRequest(
    txn: *Transaction(pb.GachaPoolDetailRequest),
    alloc: mem.Alloc,
    assets: *const Assets,
) !void {
    const view = assets.tables.gacha_view_info.getDataById(txn.message.PoolId) orelse {
        txn.respond(.{ .ErrorCode = .ErrGachaPoolConfigNotFound });
        return;
    };

    txn.respond(.{
        .ErrorCode = .Success,
        .GachaPoolDetail = .{
            .Text = displayText(view.SummaryDescribe, poolDescription(view.Type)),
            .FiveStarRoles = try buildFiveStarRoleDetailList(alloc.arena, assets, view),
            .FiveStarWeapons = try buildFiveStarWeaponDetailList(alloc.arena, assets, view),
            .FourStarRoles = try buildUpDetailList(alloc.arena, assets, view, 4),
            .FourStarWeapons = try buildRegularDetailList(alloc.arena, assets, view, 4),
            .ThreeStarRoles = try buildThreeStarDetailList(alloc.arena, assets, view),
            .FiveStarTitle = "5-Star Convene Items",
            .FileStarDetail = "Featured 5-Star",
            .FourStarTitle = "4-Star Convene Items",
            .FourStarDetail = "Featured 4-Star",
            .ThreeStarTitle = "3-Star Convene Items",
            .ThreeStarDetail = "Available 3-Star",
        },
    });
}

fn secureRandomLessThan(io: Io, less_than: u64) !u64 {
    if (less_than == 0) return 0;

    const bound: u128 = less_than;
    const range = @as(u128, 1) << 64;
    const limit = range - (range % bound);

    while (true) {
        var value: u64 = undefined;
        try io.randomSecure(std.mem.asBytes(&value));
        const wide_value: u128 = value;
        if (wide_value < limit) return @intCast(wide_value % bound);
    }
}

fn roll(io: Io, less_than: i32) !i32 {
    return @intCast(try secureRandomLessThan(io, @intCast(less_than)));
}

fn chooseFrom(io: Io, values: []const i32) !i32 {
    if (values.len == 0) return 0;
    return values[@intCast(try secureRandomLessThan(io, @intCast(values.len)))];
}

fn rollRatio(io: Io, numerator: i32, denominator: i32) !bool {
    if (denominator <= 0 or numerator <= 0) return false;
    if (numerator >= denominator) return true;
    return (try roll(io, denominator)) < numerator;
}

fn containsI32(values: []const i32, value: i32) bool {
    for (values) |item| {
        if (item == value) return true;
    }
    return false;
}

fn containsDetailItem(values: []const pb.GachaItem, item_id: i32) bool {
    for (values) |item| {
        if (item.ItemId == item_id) return true;
    }
    return false;
}

fn fiveStarHardPity(view_type: i32) i32 {
    return if (view_type == GachaViewType.novice) gacha_rates.novice.five_star_hard_pity_pull else gacha_rates.normal.five_star_hard_pity_pull;
}

fn normalFiveStarRate(pull_number: i32) i32 {
    if (pull_number >= gacha_rates.normal.five_star_soft_pity_force_pull) return gacha_rates.rate_denominator;
    if (pull_number < gacha_rates.normal.five_star_soft_pity_start_pull) return gacha_rates.five_star_base_rate;

    if (pull_number <= gacha_rates.normal.five_star_soft_pity_phase_one_end_pull) {
        return gacha_rates.five_star_base_rate + gacha_rates.normal.five_star_soft_pity_phase_one_step * (pull_number - gacha_rates.normal.five_star_soft_pity_start_pull + 1);
    }
    if (pull_number <= gacha_rates.normal.five_star_soft_pity_phase_two_end_pull) {
        const phase_one_rate = gacha_rates.five_star_base_rate + gacha_rates.normal.five_star_soft_pity_phase_one_step * (gacha_rates.normal.five_star_soft_pity_phase_one_end_pull - gacha_rates.normal.five_star_soft_pity_start_pull + 1);
        return phase_one_rate + gacha_rates.normal.five_star_soft_pity_phase_two_step * (pull_number - gacha_rates.normal.five_star_soft_pity_phase_one_end_pull);
    }

    const phase_one_rate = gacha_rates.five_star_base_rate + gacha_rates.normal.five_star_soft_pity_phase_one_step * (gacha_rates.normal.five_star_soft_pity_phase_one_end_pull - gacha_rates.normal.five_star_soft_pity_start_pull + 1);
    const phase_two_rate = phase_one_rate + gacha_rates.normal.five_star_soft_pity_phase_two_step * (gacha_rates.normal.five_star_soft_pity_phase_two_end_pull - gacha_rates.normal.five_star_soft_pity_phase_one_end_pull);
    return phase_two_rate + gacha_rates.normal.five_star_soft_pity_phase_three_step * (pull_number - gacha_rates.normal.five_star_soft_pity_phase_two_end_pull);
}

fn noviceFiveStarRate(pull_number: i32) i32 {
    if (pull_number < gacha_rates.novice.five_star_soft_pity_start_pull) return gacha_rates.five_star_base_rate;
    return @min(gacha_rates.rate_denominator, gacha_rates.five_star_base_rate + gacha_rates.novice.five_star_soft_pity_step * (pull_number - gacha_rates.novice.five_star_soft_pity_start_pull + 1));
}

fn fiveStarRate(view_type: i32, pull_number: i32) i32 {
    return if (view_type == GachaViewType.novice)
        noviceFiveStarRate(pull_number)
    else
        normalFiveStarRate(pull_number);
}

fn determineRarity(io: Io, bucket: *GachaInfo.Bucket, view_type: i32, batch_four_streak: i32) !i32 {
    const pull_number = bucket.pull_count + 1;
    if (pull_number >= fiveStarHardPity(view_type)) return 5;
    // The authored guarantee is one 4-star per ten-pull block. bucket.pity_four
    // counts a running 3-star streak and resets on any 4-star, so a 4-star in
    // the middle of a ten-pull would re-arm the guarantee and the block could
    // pay two. The in-batch streak keeps it to one.
    if (bucket.pity_four + 1 >= 10 and batch_four_streak == 0) return 4;
    if (batch_four_streak >= 9) return 4;

    const five_rate = fiveStarRate(view_type, pull_number);
    const value = try roll(io, gacha_rates.rate_denominator);
    if (value < five_rate) return 5;
    if (value < five_rate + gacha_rates.four_star_base_rate) return 4;
    return 3;
}

fn updatePity(bucket: *GachaInfo.Bucket, banner: *GachaInfo.Banner, rarity: i32) void {
    if (rarity == 5) {
        bucket.pull_count = 0;
        bucket.pity_four = 0;
    } else {
        bucket.pull_count += 1;
        bucket.pity_four = if (rarity == 4) 0 else bucket.pity_four + 1;
    }
    banner.daily_pulls += 1;
    banner.total_pulls += 1;
}

fn isFeaturedResonatorView(view_type: i32) bool {
    return view_type == GachaViewType.featured_role or
        view_type == GachaViewType.anniversary_role or
        view_type == GachaViewType.new_voyage_role or
        view_type == GachaViewType.collab_role;
}

fn isFeaturedWeaponView(view_type: i32) bool {
    return view_type == GachaViewType.featured_weapon or
        view_type == GachaViewType.anniversary_weapon or
        view_type == GachaViewType.new_voyage_weapon or
        view_type == GachaViewType.collab_weapon;
}

fn isFeaturedView(view_type: i32) bool {
    return isFeaturedResonatorView(view_type) or isFeaturedWeaponView(view_type);
}

fn itemQuality(assets: *const Assets, item_id: i32) i32 {
    if (assets.tables.role_info.getDataById(item_id)) |role| return role.QualityId;
    if (assets.tables.weapon_conf.getDataById(item_id)) |weapon| return weapon.QualityId;
    return 0;
}

fn hasGachaTexture(assets: *const Assets, item_id: i32) bool {
    return assets.tables.gacha_texture_info.getDataById(item_id) != null;
}

fn itemMatchesBanner(assets: *const Assets, item_id: i32, view_type: i32, quality: i32) bool {
    const is_role = assets.tables.role_info.getDataById(item_id) != null;
    const is_weapon = assets.tables.weapon_conf.getDataById(item_id) != null;
    if (!hasGachaTexture(assets, item_id)) return false;
    if (quality < 5) return is_role or is_weapon;

    return switch (view_type) {
        GachaViewType.featured_role,
        GachaViewType.standard_role,
        GachaViewType.anniversary_role,
        GachaViewType.new_voyage_role,
        GachaViewType.collab_role,
        GachaViewType.novice,
        GachaViewType.beginner_choice,
        => is_role,
        GachaViewType.featured_weapon,
        GachaViewType.standard_weapon,
        GachaViewType.anniversary_weapon,
        GachaViewType.new_voyage_weapon,
        GachaViewType.collab_weapon,
        => is_weapon,
        else => is_role or is_weapon,
    };
}

fn appendQualityItems(
    arena: std.mem.Allocator,
    assets: *const Assets,
    list: *std.ArrayList(i32),
    values: []const i32,
    view_type: i32,
    quality: i32,
) !void {
    for (values) |item_id| {
        if (containsI32(list.items, item_id)) continue;
        if (itemQuality(assets, item_id) == quality and itemMatchesBanner(assets, item_id, view_type, quality)) {
            try list.append(arena, item_id);
        }
    }
}

fn appendQualityItemsExcluding(
    arena: std.mem.Allocator,
    assets: *const Assets,
    list: *std.ArrayList(i32),
    values: []const i32,
    exclude_a: []const i32,
    exclude_b: []const i32,
    view_type: i32,
    quality: i32,
) !void {
    for (values) |item_id| {
        if (containsI32(exclude_a, item_id) or containsI32(exclude_b, item_id)) continue;
        if (containsI32(list.items, item_id)) continue;
        if (itemQuality(assets, item_id) == quality and itemMatchesBanner(assets, item_id, view_type, quality)) {
            try list.append(arena, item_id);
        }
    }
}

fn appendFallbackQualityItems(
    arena: std.mem.Allocator,
    assets: *const Assets,
    list: *std.ArrayList(i32),
    view_type: i32,
    quality: i32,
    exclude_a: []const i32,
    exclude_b: []const i32,
) !void {
    if (quality == 3) {
        for (assets.tables.weapon_conf.items) |weapon| {
            if (containsI32(exclude_a, weapon.ItemId) or containsI32(exclude_b, weapon.ItemId)) continue;
            if (containsI32(list.items, weapon.ItemId)) continue;
            if (weapon.QualityId == quality and hasGachaTexture(assets, weapon.ItemId)) {
                try list.append(arena, weapon.ItemId);
            }
        }
        return;
    }

    if (quality == 4) {
        for (assets.tables.role_info.items) |role| {
            if (containsI32(exclude_a, role.Id) or containsI32(exclude_b, role.Id)) continue;
            if (containsI32(list.items, role.Id)) continue;
            if (!role.IsTrial and itemQuality(assets, role.Id) == quality and hasGachaTexture(assets, role.Id)) {
                try list.append(arena, role.Id);
            }
        }
        for (assets.tables.weapon_conf.items) |weapon| {
            if (containsI32(exclude_a, weapon.ItemId) or containsI32(exclude_b, weapon.ItemId)) continue;
            if (containsI32(list.items, weapon.ItemId)) continue;
            if (weapon.QualityId == quality and hasGachaTexture(assets, weapon.ItemId)) {
                try list.append(arena, weapon.ItemId);
            }
        }
        return;
    }

    switch (view_type) {
        GachaViewType.featured_role,
        GachaViewType.standard_role,
        GachaViewType.anniversary_role,
        GachaViewType.new_voyage_role,
        GachaViewType.collab_role,
        GachaViewType.novice,
        GachaViewType.beginner_choice,
        => for (assets.tables.role_info.items) |role| {
            if (containsI32(exclude_a, role.Id) or containsI32(exclude_b, role.Id)) continue;
            if (containsI32(list.items, role.Id)) continue;
            if (!role.IsTrial and itemQuality(assets, role.Id) == quality and hasGachaTexture(assets, role.Id)) {
                try list.append(arena, role.Id);
            }
        },
        GachaViewType.featured_weapon,
        GachaViewType.standard_weapon,
        GachaViewType.anniversary_weapon,
        GachaViewType.new_voyage_weapon,
        GachaViewType.collab_weapon,
        => for (assets.tables.weapon_conf.items) |weapon| {
            if (containsI32(exclude_a, weapon.ItemId) or containsI32(exclude_b, weapon.ItemId)) continue;
            if (containsI32(list.items, weapon.ItemId)) continue;
            if (weapon.QualityId == quality and hasGachaTexture(assets, weapon.ItemId)) {
                try list.append(arena, weapon.ItemId);
            }
        },
        else => {},
    }
}

fn appendFallbackDetailItems(
    arena: std.mem.Allocator,
    assets: *const Assets,
    list: *std.ArrayList(pb.GachaItem),
    view_type: i32,
    quality: i32,
    exclude_a: []const i32,
    exclude_b: []const i32,
) !void {
    var candidates: std.ArrayList(i32) = .empty;
    try appendFallbackQualityItems(arena, assets, &candidates, view_type, quality, exclude_a, exclude_b);
    for (candidates.items) |item_id| {
        try list.append(arena, .{ .ItemId = item_id, .IsUp = false });
    }
}

fn buildFeaturedRewardCandidates(
    arena: std.mem.Allocator,
    assets: *const Assets,
    view: GachaViewInfo,
    quality: i32,
) !std.ArrayList(i32) {
    var candidates: std.ArrayList(i32) = .empty;
    if (!isFeaturedView(view.Type)) return candidates;

    if (quality == 5) {
        try appendQualityItems(arena, assets, &candidates, view.ShowIdList, view.Type, quality);
        try appendQualityItems(arena, assets, &candidates, view.UpList, view.Type, quality);
    } else if (quality == 4) {
        try appendQualityItems(arena, assets, &candidates, view.UpList, view.Type, quality);
    }
    return candidates;
}

fn buildRegularRewardCandidates(
    arena: std.mem.Allocator,
    assets: *const Assets,
    view: GachaViewInfo,
    quality: i32,
) !std.ArrayList(i32) {
    var candidates: std.ArrayList(i32) = .empty;
    const exclude_show = if (isFeaturedView(view.Type) and quality >= 4) view.ShowIdList else &.{};
    const exclude_up = if (isFeaturedView(view.Type) and quality >= 4) view.UpList else &.{};

    try appendQualityItemsExcluding(arena, assets, &candidates, view.PreviewIdList, exclude_show, exclude_up, view.Type, quality);
    if (candidates.items.len == 0) {
        try appendFallbackQualityItems(arena, assets, &candidates, view.Type, quality, exclude_show, exclude_up);
    }
    return candidates;
}

fn buildRewardCandidates(
    arena: std.mem.Allocator,
    assets: *const Assets,
    view: GachaViewInfo,
    quality: i32,
) !std.ArrayList(i32) {
    if (isFeaturedView(view.Type) and quality == 5) {
        var candidates = try buildFeaturedRewardCandidates(arena, assets, view, quality);
        if (candidates.items.len == 0) {
            try appendFallbackQualityItems(arena, assets, &candidates, view.Type, quality, &.{}, &.{});
        }
        return candidates;
    }

    return buildRegularRewardCandidates(arena, assets, view, quality);
}

fn buildStandardFiveStarResonators(arena: std.mem.Allocator, assets: *const Assets) !std.ArrayList(i32) {
    var candidates: std.ArrayList(i32) = .empty;
    for (assets.tables.gacha_view_info.items) |view| {
        if (view.Type != GachaViewType.standard_role) continue;
        try appendQualityItems(arena, assets, &candidates, view.PreviewIdList, view.Type, 5);
        if (candidates.items.len != 0) break;
    }
    return candidates;
}

fn chooseFeaturedResonatorFiveStar(
    io: Io,
    arena: std.mem.Allocator,
    assets: *const Assets,
    view: GachaViewInfo,
    bucket: *GachaInfo.Bucket,
) !i32 {
    const featured = try buildRewardCandidates(arena, assets, view, 5);
    if (featured.items.len == 0) return error.GachaRewardCandidateNotFound;

    if (bucket.guarantee_five or try rollRatio(io, gacha_rates.featured_five_star_win_numerator, gacha_rates.featured_five_star_win_denominator)) {
        bucket.guarantee_five = false;
        return chooseFrom(io, featured.items);
    }

    const standard = try buildStandardFiveStarResonators(arena, assets);
    if (standard.items.len == 0) {
        bucket.guarantee_five = false;
        return chooseFrom(io, featured.items);
    }

    bucket.guarantee_five = true;
    return chooseFrom(io, standard.items);
}

fn chooseFeaturedFourStar(
    io: Io,
    arena: std.mem.Allocator,
    assets: *const Assets,
    view: GachaViewInfo,
    bucket: *GachaInfo.Bucket,
) !i32 {
    const up = try buildFeaturedRewardCandidates(arena, assets, view, 4);
    if (up.items.len == 0) {
        const regular = try buildRegularRewardCandidates(arena, assets, view, 4);
        if (regular.items.len == 0) return error.GachaRewardCandidateNotFound;
        return chooseFrom(io, regular.items);
    }

    if (bucket.guarantee_four or try rollRatio(io, gacha_rates.featured_four_star_win_numerator, gacha_rates.featured_four_star_win_denominator)) {
        bucket.guarantee_four = false;
        return chooseFrom(io, up.items);
    }

    const regular = try buildRegularRewardCandidates(arena, assets, view, 4);
    if (regular.items.len == 0) {
        bucket.guarantee_four = false;
        return chooseFrom(io, up.items);
    }

    bucket.guarantee_four = true;
    return chooseFrom(io, regular.items);
}

fn chooseReward(
    io: Io,
    arena: std.mem.Allocator,
    assets: *const Assets,
    view: GachaViewInfo,
    banner: *GachaInfo.Banner,
    bucket: *GachaInfo.Bucket,
    rarity: i32,
) !i32 {
    if (rarity == 5 and isBeginnerChoice(banner.id, view.Type) and view.ShowIdList.len != 0) {
        return view.ShowIdList[0];
    }

    if (rarity == 5 and isFeaturedResonatorView(view.Type)) {
        return try chooseFeaturedResonatorFiveStar(io, arena, assets, view, bucket);
    }

    if (rarity == 4 and isFeaturedView(view.Type)) {
        return try chooseFeaturedFourStar(io, arena, assets, view, bucket);
    }

    const candidates = try buildRewardCandidates(arena, assets, view, rarity);
    if (candidates.items.len == 0) return error.GachaRewardCandidateNotFound;
    return chooseFrom(io, candidates.items);
}

fn gachaCost(arena: std.mem.Allocator, gacha_id: i32, view_type: i32, times: i32) !?i32 {
    const consumes = try gachaConsumes(arena, gacha_id, view_type);
    for (consumes.items) |consume| {
        if (consume.Times == times) return consume.Consume;
    }
    return null;
}

const InventoryGrant = struct {
    changed: std.ArrayList(pb.NormalItem) = .empty,
    new_ids: std.ArrayList(i32) = .empty,
};

fn markInventoryChange(
    grant: *InventoryGrant,
    info: InventoryInfo,
    arena: std.mem.Allocator,
    item_id: i32,
) !void {
    const count = info.normalItemCount(item_id);
    for (grant.changed.items) |*item| {
        if (item.Id == item_id) {
            item.Count = count;
            return;
        }
    }
    try grant.changed.append(arena, .{ .Id = item_id, .Count = count, .ExpireTime = 0 });
}

fn markNewItem(grant: *InventoryGrant, arena: std.mem.Allocator, item_id: i32) !void {
    for (grant.new_ids.items) |id| {
        if (id == item_id) return;
    }
    try grant.new_ids.append(arena, item_id);
}

fn addInventoryItem(
    grant: *InventoryGrant,
    info: *InventoryInfo,
    gpa: std.mem.Allocator,
    arena: std.mem.Allocator,
    item_id: i32,
    count: i32,
) !void {
    if (count <= 0) return;
    if (info.normalItemCount(item_id) == 0) try markNewItem(grant, arena, item_id);
    try InventoryInfo.addNormalItem(info, gpa, item_id, count);
    try markInventoryChange(grant, info.*, arena, item_id);
}

fn saveInventory(alloc: mem.Alloc, fs: *FileSystem, comp: *PlayerInventoryComponent) !void {
    const path = try std.fmt.allocPrint(alloc.arena, "player/{d}/{s}", .{ comp.player_id, InventoryInfo.data_path });
    try comp_util.saveStruct(fs, comp.info, path, alloc.arena);
}

fn gachaHasPendingRole(pending_roles: *const std.ArrayList(quest_reward.PendingRole), role_id: i32) bool {
    for (pending_roles.items) |role| {
        if (role.id == role_id) return true;
    }
    return false;
}

fn gachaOwnedWeaponForRole(
    weapon_comp: *const PlayerWeaponComponent,
    pending_weapons: *const std.ArrayList(quest_reward.PendingWeapon),
    role_id: i32,
) ?i32 {
    var iterator = weapon_comp.weapon_map.iterator();
    while (iterator.next()) |kv| {
        if (kv.value_ptr.role_id == null or kv.value_ptr.role_id.? != role_id) continue;
        return kv.key_ptr.*;
    }
    for (pending_weapons.items) |pending| {
        if (pending.item.role_id == null or pending.item.role_id.? != role_id) continue;
        return pending.incr_id;
    }
    return null;
}

fn grantReward(
    alloc: mem.Alloc,
    fs: *FileSystem,
    assets: *const Assets,
    inventory_info: *InventoryInfo,
    role_comp: *PlayerRoleComponent,
    weapon_comp: *PlayerWeaponComponent,
    reward_id: i32,
    grant: *InventoryGrant,
    added_weapons: *std.ArrayList(pb.WeaponItem),
    // 3.8 field 2 is the single TransformReward and field 4 is ExtraRewards,
    // but LTS serializes pb.ExtraRewards to field 2 and pb.TransformRewards to 4.
    transform_reward: *std.ArrayList(pb.GachaReward),
    extra_rewards: *std.ArrayList(pb.GachaReward),
    new_roles: *std.ArrayList(i32),
    pending_roles: *std.ArrayList(quest_reward.PendingRole),
    pending_weapons: *std.ArrayList(quest_reward.PendingWeapon),
) !void {
    if (assets.tables.role_info.getDataById(reward_id)) |role_config| {
        if (role_comp.role_map.get(reward_id) != null or gachaHasPendingRole(pending_roles, reward_id)) {
            var transform_added = false;
            var iterator = role_config.SpilloverItem.map.iterator();
            while (iterator.next()) |entry| {
                const item_id = entry.key_ptr.*;
                const count = entry.value_ptr.*;
                if (count <= 0) continue;
                try addInventoryItem(grant, inventory_info, alloc.gpa, alloc.arena, item_id, count);
                if (!transform_added) {
                    try transform_reward.append(alloc.arena, .{ .ItemId = item_id, .ItemCount = count });
                    transform_added = true;
                } else {
                    try extra_rewards.append(alloc.arena, .{ .ItemId = item_id, .ItemCount = count });
                }
            }
            return;
        }

        var role = try RoleInfo.createDefault(alloc.gpa, assets, reward_id);
        errdefer role.deinit(alloc.gpa);
        if (gachaOwnedWeaponForRole(weapon_comp, pending_weapons, reward_id)) |incr_id| {
            role.weapon = incr_id;
        } else {
            const weapon_incr = try special_item_incr.next(alloc.gpa, fs, weapon_comp.player_id);
            if (weapon_comp.weapon_map.contains(weapon_incr)) return error.DuplicateWeaponId;
            for (pending_weapons.items) |pending| {
                if (pending.incr_id == weapon_incr) return error.DuplicateWeaponId;
            }
            const default_weapon: WeaponItem = .{
                .id = role_config.InitWeaponItemId,
                .func_value = WeaponItem.defaultFuncValue(assets, role_config.InitWeaponItemId),
                .role_id = reward_id,
            };
            try pending_weapons.append(alloc.arena, .{ .incr_id = weapon_incr, .item = default_weapon });
            role.weapon = weapon_incr;
        }
        try pending_roles.append(alloc.arena, .{ .id = reward_id, .info = role });
        try new_roles.append(alloc.arena, reward_id);
        return;
    }

    if (assets.tables.weapon_conf.getDataById(reward_id) != null) {
        const incr_id = try special_item_incr.next(alloc.gpa, fs, weapon_comp.player_id);
        if (weapon_comp.weapon_map.contains(incr_id)) return error.DuplicateWeaponId;
        for (pending_weapons.items) |pending| {
            if (pending.incr_id == incr_id) return error.DuplicateWeaponId;
        }
        const weapon: WeaponItem = .{
            .id = reward_id,
            .func_value = WeaponItem.defaultFuncValue(assets, reward_id),
        };
        try pending_weapons.append(alloc.arena, .{ .incr_id = incr_id, .item = weapon });
        try added_weapons.append(alloc.arena, weapon.toProto(incr_id));
        return;
    }

    try addInventoryItem(grant, inventory_info, alloc.gpa, alloc.arena, reward_id, 1);
}

pub fn onGachaRequest(
    txn: *Transaction(pb.GachaRequest),
    alloc: mem.Alloc,
    io: Io,
    fs: *FileSystem,
    assets: *const Assets,
    gacha_comp: *PlayerGachaComponent,
    inventory_comp: *PlayerInventoryComponent,
    role_comp: *PlayerRoleComponent,
    weapon_comp: *PlayerWeaponComponent,
    echo_comp: *PlayerEchoComponent,
    events: *EventQueue,
) !void {
    const request = txn.message;
    if (request.GachaTimes != 1 and request.GachaTimes != 10) {
        txn.respond(.{ .ErrorCode = .ErrGachaTimesNonsupport });
        return;
    }
    const default_pool_id = firstPoolId(assets, request.GachaId);
    if (assets.tables.gacha.getDataById(request.GachaId) == null or default_pool_id == 0) {
        txn.respond(.{ .ErrorCode = .ErrGachaConfigNotFound });
        return;
    }

    const banner = try gacha_comp.info.ensureBanner(alloc.gpa, request.GachaId, default_pool_id);
    refreshDaily(banner, nowSeconds(io));
    const bucket = try gacha_comp.info.ensureBucket(alloc.gpa, gachaRuleGroupId(assets, request.GachaId));
    const view = selectedPoolView(assets, banner) orelse {
        txn.respond(.{ .ErrorCode = .ErrGachaConfigNotFound });
        return;
    };

    var work_banner = banner.*;
    var work_bucket = bucket.*;
    var results: std.ArrayList(pb.GachaResult) = .empty;

    var batch_four_streak: i32 = 0;
    for (0..@intCast(request.GachaTimes)) |_| {
        const rarity = try determineRarity(io, &work_bucket, view.Type, batch_four_streak);
        batch_four_streak = if (rarity == 4) 0 else batch_four_streak + 1;
        const reward_id = chooseReward(io, alloc.arena, assets, view, &work_banner, &work_bucket, rarity) catch {
            txn.respond(.{ .ErrorCode = .ErrGachaPoolConfigNotFound });
            return;
        };
        updatePity(&work_bucket, &work_banner, rarity);

        try results.append(alloc.arena, .{
            .GachaReward = .{ .ItemId = reward_id, .ItemCount = 1 },
        });
    }

    const cost = (try gachaCost(alloc.arena, request.GachaId, view.Type, request.GachaTimes)) orelse {
        txn.respond(.{ .ErrorCode = .ErrGachaTimesNonsupport });
        return;
    };
    const currency_id = inventory_helper.gachaCurrencyItemId(request.GachaId, view.Type);
    if (inventory_comp.info.normalItemCount(currency_id) < cost) {
        txn.respond(.{ .ErrorCode = .ErrItemNotEnough });
        return;
    }

    var work_inv = inventory_comp.info;
    const live_items = inventory_comp.info.normal_items;
    work_inv.normal_items = if (live_items.len != 0)
        try alloc.gpa.dupe(InventoryInfo.NormalItem, live_items)
    else
        &.{};
    var work_items_owned = true;
    defer if (work_items_owned and work_inv.normal_items.len != 0) alloc.gpa.free(work_inv.normal_items);
    const consumed = InventoryInfo.consumeNormalItem(&work_inv, alloc.gpa, currency_id, cost) catch false;
    if (!consumed) {
        txn.respond(.{ .ErrorCode = .ErrItemNotEnough });
        return;
    }

    var grant: InventoryGrant = .{};
    try markInventoryChange(&grant, work_inv, alloc.arena, currency_id);

    var pending_roles: std.ArrayList(quest_reward.PendingRole) = .empty;
    defer for (pending_roles.items) |role| role.info.deinit(alloc.gpa);
    var pending_weapons: std.ArrayList(quest_reward.PendingWeapon) = .empty;
    var added_weapons: std.ArrayList(pb.WeaponItem) = .empty;
    var new_roles: std.ArrayList(i32) = .empty;
    for (results.items) |*result| {
        const reward = result.GachaReward orelse continue;
        grantReward(
            alloc,
            fs,
            assets,
            &work_inv,
            role_comp,
            weapon_comp,
            reward.ItemId,
            &grant,
            &added_weapons,
            &result.ExtraRewards,
            &result.TransformRewards,
            &new_roles,
            &pending_roles,
            &pending_weapons,
        ) catch |err| {
            std.log.scoped(.gacha).err("failed to stage gacha reward {d}: {t}", .{ reward.ItemId, err });
            txn.respond(.{ .ErrorCode = .InternalError });
            return;
        };
    }

    if (pending_roles.items.len != 0)
        try role_comp.role_map.ensureUnusedCapacity(alloc.gpa, pending_roles.items.len);
    if (pending_weapons.items.len != 0)
        try weapon_comp.weapon_map.ensureUnusedCapacity(alloc.gpa, pending_weapons.items.len);

    var saves: std.ArrayList(FileSystem.Save) = .empty;
    try saves.append(alloc.arena, .{
        .path = try std.fmt.allocPrint(alloc.arena, "player/{d}/{s}", .{ inventory_comp.player_id, InventoryInfo.data_path }),
        .content = try file_util.serializeZon(alloc.arena, work_inv),
    });
    const gacha_view = try gachaInfoView(gacha_comp.info, work_banner, work_bucket, alloc.arena);
    try saves.append(alloc.arena, .{
        .path = try std.fmt.allocPrint(alloc.arena, "player/{d}/{s}", .{ gacha_comp.player_id, GachaInfo.data_path }),
        .content = try file_util.serializeZon(alloc.arena, gacha_view),
    });
    for (pending_roles.items) |role| try saves.append(alloc.arena, .{
        .path = try std.fmt.allocPrint(alloc.arena, "player/{d}/role/{d}", .{ role_comp.player_id, role.id }),
        .content = try file_util.serializeZon(alloc.arena, role.info),
    });
    for (pending_weapons.items) |weapon| try saves.append(alloc.arena, .{
        .path = try std.fmt.allocPrint(alloc.arena, "player/{d}/weapon/{d}", .{ weapon_comp.player_id, weapon.incr_id }),
        .content = try file_util.serializeZon(alloc.arena, weapon.item),
    });

    // Charge, rewards, new role/weapon files and gacha state commit in one
    // transaction; a failure before this point leaves the live inventory and
    // maps untouched, so no manual refund is needed.
    fs.writeRewards(saves.items) catch |err| {
        log_capture.err(.gacha, "failed to commit gacha pull for player {d}: {t}", .{ gacha_comp.player_id, err });
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };

    inventory_comp.info = work_inv;
    work_items_owned = false;
    if (live_items.len != 0) alloc.gpa.free(live_items);
    banner.* = work_banner;
    bucket.* = work_bucket;
    for (pending_roles.items) |role| {
        role_comp.role_map.putAssumeCapacity(role.id, role.info);
        events.enqueue(.role_info_modified, .{ .role_id = role.id }) catch |err| {
            std.log.scoped(.gacha).err("failed to enqueue role event for {d}: {t}", .{ role.id, err });
        };
    }
    for (pending_weapons.items) |weapon| {
        weapon_comp.weapon_map.putAssumeCapacity(weapon.incr_id, weapon.item);
    }
    pending_roles.items.len = 0;
    pending_weapons.items.len = 0;

    if (grant.changed.items.len != 0) {
        var updated: std.ArrayList(pb.NormalItem) = .empty;
        var added: std.ArrayList(pb.NormalItem) = .empty;
        for (grant.changed.items) |item| {
            if (containsI32(grant.new_ids.items, item.Id)) {
                try added.append(alloc.arena, item);
            } else {
                try updated.append(alloc.arena, item);
            }
        }
        if (updated.items.len != 0) {
            txn.conn.push(alloc.gpa, io, pb.NormalItemUpdateNotify{
                .NormalItemList = updated,
                .NoTips = false,
            }) catch |err| std.log.scoped(.gacha).err("failed to push item update notify: {t}", .{err});
        }
        if (added.items.len != 0) {
            txn.conn.push(alloc.gpa, io, pb.NormalItemAddNotify{
                .NormalItemList = added,
                .NoTips = false,
                .Reason = 0,
            }) catch |err| std.log.scoped(.gacha).err("failed to push item add notify: {t}", .{err});
        }
    }

    if (added_weapons.items.len != 0) {
        txn.conn.push(alloc.gpa, io, pb.WeaponItemAddNotify{
            .WeaponItemList = added_weapons,
            .AddFromRole = false,
            .Reason = 0,
        }) catch |err| std.log.scoped(.gacha).err("failed to push weapon add notify: {t}", .{err});
    }

    quest_reward.pushNewRoles(
        alloc,
        txn.conn,
        io,
        assets,
        role_comp,
        weapon_comp,
        echo_comp,
        new_roles.items,
    );

    daily_progress.bump(.{
        .gpa = alloc.gpa,
        .arena = alloc.arena,
        .fs = fs,
        .player_id = gacha_comp.player_id,
    }, .gacha_pull, request.GachaTimes);

    txn.respond(.{
        .ErrorCode = .Success,
        .GachaResults = results,
    });
}
