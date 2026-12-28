const std = @import("std");
const pb = @import("proto").pb;
const mem = @import("../../mem.zig");
const Transaction = @import("../handlers.zig").Transaction;
const Assets = @import("../../data/Assets.zig");
const PlayerRoleComponent = @import("../../logic/component/player/PlayerRoleComponent.zig");
const PlayerWeaponComponent = @import("../../logic/component/player/PlayerWeaponComponent.zig");

fn roleLessThan(_: void, lhs: pb.RoleHandbookInfo, rhs: pb.RoleHandbookInfo) bool {
    return lhs.RoleId < rhs.RoleId;
}

fn weaponLessThan(_: void, lhs: pb.WeaponHandbookInfo, rhs: pb.WeaponHandbookInfo) bool {
    return lhs.WeaponId < rhs.WeaponId;
}

pub fn onRoleIllustratedInfoRequest(
    txn: *Transaction(pb.RoleIllustratedInfoRequest),
    assets: *const Assets,
    alloc: mem.Alloc,
    role_comp: *PlayerRoleComponent,
    weapon_comp: *PlayerWeaponComponent,
) !void {
    var roles: std.ArrayList(pb.RoleHandbookInfo) = .empty;
    var role_iterator = role_comp.role_map.iterator();
    while (role_iterator.next()) |entry| {
        const role_id = entry.key_ptr.*;
        if (assets.tables.role_info.getDataById(role_id)) |config| {
            if (config.IsTrial) continue;
        }
        try roles.append(alloc.arena, .{
            .RoleId = role_id,
            .UnlockTime = @intCast(entry.value_ptr.create_time),
        });
    }
    std.mem.sort(pb.RoleHandbookInfo, roles.items, {}, roleLessThan);

    var weapons: std.ArrayList(pb.WeaponHandbookInfo) = .empty;
    var weapon_iterator = weapon_comp.weapon_map.iterator();
    while (weapon_iterator.next()) |entry| {
        const weapon_id = entry.value_ptr.id;
        if (weapon_id == 0) continue;

        var seen = false;
        for (weapons.items) |existing| {
            if (existing.WeaponId == weapon_id) {
                seen = true;
                break;
            }
        }
        if (seen) continue;

        try weapons.append(alloc.arena, .{
            .WeaponId = weapon_id,
            .UnlockTime = 0,
        });
    }
    std.mem.sort(pb.WeaponHandbookInfo, weapons.items, {}, weaponLessThan);

    txn.respond(.{
        .Roles = roles,
        .Weapons = weapons,
    });
}
