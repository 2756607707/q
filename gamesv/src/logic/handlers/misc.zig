const pb = @import("proto").pb;
const std = @import("std");
const mem = @import("../../mem.zig");
const Assets = @import("../../data/Assets.zig");
const EventQueue = @import("../EventQueue.zig");
const Connection = @import("../../network/Connection.zig");
const PlayerRoleComponent = @import("../component/player/PlayerRoleComponent.zig");
const PlayerEchoComponent = @import("../component/player/PlayerEchoComponent.zig");
const PlayerCosmeticComponent = @import("../component/player/PlayerCosmeticComponent.zig");
const PlayerResetComponent = @import("../component/player/PlayerResetComponent.zig");
const PlayerMailComponent = @import("../component/player/PlayerMailComponent.zig");
const PlayerBasicComponent = @import("../component/player/PlayerBasicComponent.zig");
const PlayerInventoryComponent = @import("../component/player/PlayerInventoryComponent.zig");
const PlayerQuestComponent = @import("../component/player/PlayerQuestComponent.zig");
const PlayerSideQuestComponent = @import("../component/player/PlayerSideQuestComponent.zig");
const PlayerWorldComponent = @import("../component/player/PlayerWorldComponent.zig");
const phantom_projector = @import("../helpers/phantom_projector.zig");
const function_unlock = @import("../helpers/function_unlock.zig");
const condition_eval = @import("../helpers/condition_eval.zig");
const echo_growth = @import("../helpers/echo_growth.zig");
const FileSystem = @import("common").FileSystem;
const mail_handlers = @import("../../network/handlers/mail.zig");
const log = std.log.scoped(.misc);

pub fn pushData(
    _: EventQueue.Dequeue(.push_data),
    conn: *Connection,
    alloc: mem.Alloc,
    assets: *const Assets,
    role_comp: *PlayerRoleComponent,
    echo_comp: *PlayerEchoComponent,
    cosmetic_comp: *PlayerCosmeticComponent,
    reset_comp: *PlayerResetComponent,
    mail_comp: *PlayerMailComponent,
    basic_comp: *PlayerBasicComponent,
    world_comp: *const PlayerWorldComponent,
    inventory_comp: *PlayerInventoryComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest: *const PlayerSideQuestComponent,
    fs: *FileSystem,
    io: std.Io,
) !void {
    const realtime_clock: std.Io.Clock = .real;
    const now = realtime_clock.now(io).toSeconds();
    const common_params = assets.tables.common_params;
    if (reset_comp.info.applyEnergyRegen(
        now,
        common_params.renew_energy_timespan,
        common_params.renew_energy_limit,
        common_params.store_energy_timespan,
        common_params.store_energy_limit,
    )) {
        reset_comp.save(fs, alloc.arena) catch |err| {
            log.err("failed to save reset info at login: {t}", .{err});
        };
    }
    var role_notify: pb.RoleConfigInfoNotify = .default;
    var iterator = role_comp.role_map.iterator();

    while (iterator.next()) |role| {
        try role_notify.RoleConfigs.append(alloc.arena, pb.RoleConfigInfo{ .RoleId = role.key_ptr.*, .SkillBranch = role.value_ptr.skill_branch });
    }

    try conn.push(alloc.gpa, io, role_notify);
    const condition_ctx: condition_eval.Ctx = .{
        .assets = assets,
        .basic_comp = basic_comp,
        .inventory_comp = inventory_comp,
        .quest_comp = quest_comp,
        .side_quest_comp = side_quest,
        .echo_comp = echo_comp,
    };
    try function_unlock.pushFull(conn, alloc, io, condition_ctx, reset_comp);

    try conn.push(alloc.gpa, io, pb.AdviceSettingNotify{ .IsShow = false });
    try conn.push(alloc.gpa, io, pb.ControlInfoNotify{});
    try conn.push(alloc.gpa, io, pb.InstDataNotify{});
    echo_growth.ensureMigrated(alloc.gpa, fs, assets, echo_comp) catch |err| {
        log.err("failed to migrate calabash info at login: {t}", .{err});
    };
    try conn.push(alloc.gpa, io, try echo_growth.buildMsgNotify(alloc, assets, echo_comp));
    try conn.push(alloc.gpa, io, try phantom_projector.buildUnlockNotify(alloc, assets, echo_comp.calabash_info, cosmetic_comp.info));
    try conn.push(alloc.gpa, io, pb.CalabashLevelsRewardNotify{
        .RewardedLevels = try intList(echo_comp.calabash_info.rewarded_levels, alloc.arena),
    });

    var open_pkg: std.ArrayList(i32) = .empty;
    defer open_pkg.deinit(alloc.gpa);
    for (0..8) |i| {
        try open_pkg.append(alloc.gpa, @intCast(i));
    }
    try conn.push(alloc.gpa, io, pb.ItemPkgOpenNotify{
        .OpenPkg = open_pkg,
    });

    try conn.push(alloc.gpa, io, pb.BuffItemNotify{});

    var update_info: std.ArrayList(pb.EnergyInfo) = .empty;
    defer update_info.deinit(alloc.gpa);
    try update_info.append(alloc.gpa, .{
        .EnergyCount = reset_comp.info.waveplate,
        .LastRenewEnergyTime = clampTimestamp(reset_comp.info.last_energy_renew),
        .EnergyType = 5,
    });
    try update_info.append(alloc.gpa, .{
        .EnergyCount = reset_comp.info.waveplate_overflow,
        .LastRenewEnergyTime = clampTimestamp(reset_comp.info.last_overflow_renew),
        .EnergyType = 6,
    });
    try conn.push(alloc.gpa, io, pb.EnergyUpdateNotify{
        .UpdateInfo = update_info,
    });
    var level_play_infos: std.ArrayList(pb.LevelPlayInfo) = .empty;
    for (assets.tables.level_play_data.items) |row| {
        const reward_config = row.Data.LevelPlayRewardConfig orelse continue;
        const reward_entity_id = reward_config.RewardEntityId orelse 0;
        if (reward_entity_id == 0) continue;
        const claim = world_comp.findLevelPlayClaim(row.LevelPlayId);
        const first_claimed = if (claim) |c| c.first_claimed else false;
        const claim_count = if (claim) |c| c.claim_count else 0;
        const last_claim_time = if (claim) |c| c.last_claim_time else 0;
        const open_default = levelPlayOpenByDefault(row);
        try level_play_infos.append(alloc.arena, .{
            .Id = row.LevelPlayId,
            .IsFirst = first_claimed,
            .State = if (open_default or claim_count > 0) 2 else 0,
            .UpdateTime = last_claim_time,
            .GetRewardCount = claim_count,
        });
    }
    try conn.push(alloc.gpa, io, pb.LevelPlayInfoNotify{ .LevelPlayInfo = level_play_infos });
    try conn.push(alloc.gpa, io, pb.PlayerVarNotify{});
    try conn.push(alloc.gpa, io, pb.RoguelikeCurrencyNotify{});
    try conn.push(alloc.gpa, io, pb.PassiveSkillNotify{});
    const expired_mails = mail_comp.info.expire(alloc.gpa, now, null) catch |err| blk: {
        log.err("failed to expire mails at login: {t}", .{err});
        break :blk 0;
    };
    if (expired_mails != 0) {
        mail_comp.save(fs, alloc.arena) catch |err| {
            log.err("failed to save mail state after login expiry: {t}", .{err});
        };
    }
    mail_handlers.autoCollectExpiredMails(conn, alloc, io, fs, assets, mail_comp, inventory_comp, basic_comp, now) catch |err| {
        log.err("failed to auto-collect expired mail attachments at login: {t}", .{err});
    };
    try conn.push(alloc.gpa, io, pb.MailInfosNotify{
        .MailInfos = try mail_comp.info.listPb(alloc.arena, now),
    });
    try conn.push(alloc.gpa, io, pb.SettingNotify{});
    try conn.push(alloc.gpa, io, pb.MoonChasingTrackMoonHandbookRewardNotify{});
    try conn.push(alloc.gpa, io, pb.MoonChasingTargetGetCountNotify{});
    try conn.push(alloc.gpa, io, pb.SilenceNpcNotify{});
}

fn intList(values: []const i32, arena: std.mem.Allocator) !std.ArrayList(i32) {
    var list: std.ArrayList(i32) = .empty;
    try list.appendSlice(arena, values);
    return list;
}

fn levelPlayOpenByDefault(row: anytype) bool {
    const condition = row.Data.LevelPlayOpenCondition orelse return true;
    const conditions = condition.Conditions orelse return true;
    return conditions.len == 0;
}

fn clampTimestamp(unix_seconds: i64) i32 {
    if (unix_seconds <= 0) return 0;
    return std.math.cast(i32, unix_seconds) orelse std.math.maxInt(i32);
}
