const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const mem = @import("../../mem.zig");
const Transaction = @import("../handlers.zig").Transaction;
const FileSystem = common.FileSystem;
const Assets = @import("../../data/Assets.zig");
const PlayerRoleComponent = @import("../../logic/component/player/PlayerRoleComponent.zig");
const RoleDevelopInfo = @import("../../fs/RoleDevelopInfo.zig");
const comp_util = @import("../../logic/component/comp_util.zig");

const log = std.log.scoped(.role_develop);

fn buildPropsConfig(alloc: mem.Alloc, assets: *const Assets) !std.ArrayList(pb.RoleDevPropsConfig) {
    var list: std.ArrayList(pb.RoleDevPropsConfig) = .empty;
    try list.ensureTotalCapacity(alloc.arena, assets.tables.role_dev_pros_list.items.len);
    for (assets.tables.role_dev_pros_list.items) |row| {
        var pairs: std.ArrayList(pb.SpecialGachaPair) = .empty;
        try pairs.ensureTotalCapacity(alloc.arena, row.SpecialGachaId.len);
        for (row.SpecialGachaId) |pair| {
            pairs.appendAssumeCapacity(.{
                .TypeId = pair.Item1,
                .GachaId = pair.Item2,
            });
        }
        list.appendAssumeCapacity(.{
            .Id = row.Id,
            .ProspectBeginTime = 0,
            .ProspectEndTime = 0,
            .TypeId = row.TypeId,
            .GachaId = row.GachaId,
            .SpecialGachaPair = pairs,
            .SortId = row.SortId,
        });
    }
    return list;
}

fn buildProjectConfig(alloc: mem.Alloc, assets: *const Assets) !std.ArrayList(pb.RoleDevPropsProjectConfig) {
    var list: std.ArrayList(pb.RoleDevPropsProjectConfig) = .empty;
    try list.ensureTotalCapacity(alloc.arena, assets.tables.role_dev_pros_project.items.len);
    for (assets.tables.role_dev_pros_project.items) |row| {
        var role_item_group: std.ArrayList(i32) = .empty;
        try role_item_group.appendSlice(alloc.arena, row.RoleItemGroup);
        var weapon_breach: std.ArrayList(i32) = .empty;
        try weapon_breach.appendSlice(alloc.arena, row.WeaponBreachItemGroup);
        var skill_item: std.ArrayList(i32) = .empty;
        try skill_item.appendSlice(alloc.arena, row.SkillItemGroup);
        var prefect_skill: std.ArrayList(i32) = .empty;
        try prefect_skill.appendSlice(alloc.arena, row.PrefectSkillLevel);
        list.appendAssumeCapacity(.{
            .Id = row.Id,
            .ElementId = row.ElementId,
            .RoleName = try alloc.arena.dupe(u8, row.RoleName),
            .RoleExperience = row.RoleExperience,
            .RoleGoalLevel = row.RoleGoalLevel,
            .WeaponGoalLevel = row.WeaponGoalLevel,
            .WeaponExperience = row.WeaponExperience,
            .RoleItemGroup = role_item_group,
            .WeaponBreachItemGroup = weapon_breach,
            .WeaponType = row.WeaponType,
            .SkillItemGroup = skill_item,
            .PrefectSkillLevel = prefect_skill,
            .RoleHeadIcon = try alloc.arena.dupe(u8, row.RoleHeadIcon),
            .RoleHeadIconSmall = try alloc.arena.dupe(u8, row.RoleHeadIconSmall),
            .FormationRoleCard = try alloc.arena.dupe(u8, row.FormationRoleCard),
        });
    }
    return list;
}

pub fn onRoleDevelopConfigRequest(
    txn: *Transaction(pb.RoleDevelopConfigRequest),
    alloc: mem.Alloc,
    assets: *const Assets,
    role_comp: *PlayerRoleComponent,
) !void {
    const configs = pb.RoleDevelopConfigs{
        .DevPropsList = try buildPropsConfig(alloc, assets),
        .DevTargetRole = role_comp.develop_info.role_id,
        .DevPropsProjectList = try buildProjectConfig(alloc, assets),
        .Version = "1",
        .DevTargetPlanId = role_comp.develop_info.plan_id,
        .DevTargetFirstPhantomId = role_comp.develop_info.first_vision_monster_id,
    };
    txn.respond(.{
        .Configs = configs,
        .ErrorCode = .Success,
    });
}

pub fn onRoleUpdateDevelopTargetRequest(
    txn: *Transaction(pb.RoleUpdateDevelopTargetRequest),
    alloc: mem.Alloc,
    fs: *FileSystem,
    assets: *const Assets,
    role_comp: *PlayerRoleComponent,
    io: std.Io,
) !void {
    var info = role_comp.develop_info;
    const role_id = txn.message.RoleId;
    if (role_id == 0 or assets.tables.role_info.getDataById(role_id) != null) {
        info.role_id = role_id;
        info.plan_id = txn.message.PlanId;
        info.first_vision_monster_id = txn.message.FirstVisionMonsterId;
    }
    const path = try std.fmt.allocPrint(alloc.arena, "player/{}/{s}", .{ role_comp.player_id, RoleDevelopInfo.data_path });
    comp_util.saveStruct(fs, info, path, alloc.arena) catch |err| {
        log.err("failed to save role develop info for {d}: {t}", .{ role_comp.player_id, err });
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };
    role_comp.develop_info = info;

    txn.respond(.{ .ErrorCode = .Success });
    txn.conn.push(alloc.gpa, io, pb.RoleUpdateDevelopTargetNotify{
        .RoleId = info.role_id,
        .PlanId = info.plan_id,
        .FirstVisionMonsterId = info.first_vision_monster_id,
    }) catch |err| {
        log.err("failed to push role develop target notify for {d}: {t}", .{ role_comp.player_id, err });
    };
}
