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
const PlayerSettingsComponent = @import("../component/player/PlayerSettingsComponent.zig");
const phantom_projector = @import("../helpers/phantom_projector.zig");
const echo_growth = @import("../helpers/echo_growth.zig");
const ResetInfo = @import("../../fs/ResetInfo.zig");
const file_util = @import("../../fs/file_util.zig");
const FileSystem = @import("common").FileSystem;

const log = std.log.scoped(.misc);

pub fn pushData(
    _: EventQueue.Dequeue(.push_data),
    conn: *Connection,
    alloc: mem.Alloc,
    assets: *const Assets,
    fs: *FileSystem,
    role_comp: *PlayerRoleComponent,
    echo_comp: *PlayerEchoComponent,
    cosmetic_comp: *PlayerCosmeticComponent,
    reset_comp: *PlayerResetComponent,
    settings_comp: *PlayerSettingsComponent,
    mail_comp: *@import("../component/player/PlayerMailComponent.zig"),
    world_comp: *@import("../component/player/PlayerWorldComponent.zig"),
    io: std.Io,
) !void {
    const realtime_clock: std.Io.Clock = .real;
    const now = realtime_clock.now(io).toSeconds();
    const common_params = assets.tables.common_params;
    var next_reset = reset_comp.info;
    if (ResetInfo.applyEnergyRegen(
        &next_reset,
        now,
        common_params.renew_energy_timespan,
        common_params.renew_energy_limit,
        common_params.store_energy_timespan,
        common_params.store_energy_limit,
    )) {
        const reset_path = std.fmt.allocPrint(alloc.arena, "player/{d}/{s}", .{
            reset_comp.player_id,
            ResetInfo.data_path,
        }) catch |err| {
            log.err("failed to build reset info path at login: {t}", .{err});
            return;
        };
        const reset_serialized = file_util.serializeZon(alloc.arena, next_reset) catch |err| {
            log.err("failed to serialize reset info at login: {t}", .{err});
            return;
        };
        fs.writeFile(reset_path, reset_serialized) catch |err| {
            log.err("failed to save reset info at login: {t}", .{err});
            return;
        };
        reset_comp.info = next_reset;
    }
    var role_notify: pb.RoleConfigInfoNotify = .default;
    var iterator = role_comp.role_map.iterator();

    while (iterator.next()) |role| {
        try role_notify.RoleConfigs.append(alloc.arena, pb.RoleConfigInfo{ .RoleId = role.key_ptr.*, .SkillBranch = role.value_ptr.skill_branch });
    }

    try conn.push(alloc.gpa, io, role_notify);
    var notify: pb.FuncOpenNotify = .default;

    for (assets.tables.function_condition.items) |config| {
        try notify.Func.append(alloc.arena, .{
            .Id = config.FunctionId,
            .Flag = 2,
        });
    }

    try conn.push(alloc.gpa, io, notify);

    try conn.push(alloc.gpa, io, pb.AdviceSettingNotify{ .IsShow = settings_comp.info.advice_show });
    try conn.push(alloc.gpa, io, pb.ControlInfoNotify{});
    try conn.push(alloc.gpa, io, pb.InstDataNotify{});
    echo_growth.ensureMigrated(alloc.gpa, fs, assets, echo_comp) catch |err| {
        std.log.err("failed to migrate calabash info at login: {t}", .{err});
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
    // An empty LevelPlayInfoNotify at login left every claimed 玩法 reading
    // State=Close on the client, so CheckLevelPlayState / reward UI never saw
    // progress that the server had actually recorded.
    var level_play_infos: std.ArrayList(pb.LevelPlayInfo) = .empty;
    for (world_comp.info.level_play_claims) |claim| {
        if (claim.level_play_id <= 0 or claim.claim_count <= 0) continue;
        level_play_infos.append(alloc.arena, .{
            .Id = claim.level_play_id,
            .IsFirst = claim.first_claimed,
            .State = 2,
            .UpdateTime = claim.last_claim_time,
            .GetRewardCount = claim.claim_count,
        }) catch |err| {
            log.warn("failed to build login level play info for {d}: {t}", .{ claim.level_play_id, err });
        };
    }
    try conn.push(alloc.gpa, io, pb.LevelPlayInfoNotify{ .LevelPlayInfo = level_play_infos });
    try conn.push(alloc.gpa, io, pb.PlayerVarNotify{});
    try conn.push(alloc.gpa, io, pb.RoguelikeCurrencyNotify{});
    try conn.push(alloc.gpa, io, pb.PassiveSkillNotify{});
    try conn.push(alloc.gpa, io, try @import("../../network/handlers/mail.zig").buildMailInfosNotify(alloc, mail_comp, fs, now));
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

fn clampTimestamp(unix_seconds: i64) i32 {
    if (unix_seconds <= 0) return 0;
    return std.math.cast(i32, unix_seconds) orelse std.math.maxInt(i32);
}
