const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const mem = @import("../../mem.zig");
const Assets = @import("../../data/Assets.zig");
const Connection = @import("../../network/Connection.zig");
const EventQueue = @import("../EventQueue.zig");
const PlayerInventoryComponent = @import("../component/player/PlayerInventoryComponent.zig");
const PlayerBasicComponent = @import("../component/player/PlayerBasicComponent.zig");
const PlayerRoleComponent = @import("../component/player/PlayerRoleComponent.zig");
const PlayerWeaponComponent = @import("../component/player/PlayerWeaponComponent.zig");
const PlayerEchoComponent = @import("../component/player/PlayerEchoComponent.zig");
const quest_reward = @import("quest_reward.zig");
const RoleStats = @import("role_stats.zig");

const FileSystem = common.FileSystem;
const log = std.log.scoped(.activity_reward);

pub const Components = struct {
    conn: *Connection,
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    events: *EventQueue,
    inventory_comp: *PlayerInventoryComponent,
    basic_comp: *PlayerBasicComponent,
    role_comp: *PlayerRoleComponent,
    weapon_comp: *PlayerWeaponComponent,
    echo_comp: *PlayerEchoComponent,
};

pub const ItemGrant = struct {
    id: i32 = 0,
    count: i32 = 0,
};

pub fn grantDrop(c:
    Components, drop_id: i32) !bool {
    if (drop_id <= 0) return false;
    var out: quest_reward.Outcome = .{};
    const granted = try quest_reward.grant(
        c.alloc,
        c.fs,
        c.assets,
        c.events,
        c.inventory_comp,
        c.basic_comp,
        c.role_comp,
        c.weapon_comp,
        drop_id,
        &out,
    );
    if (!granted) return false;
    try finishOutcome(c, &out);
    return true;
}

pub fn grantItems(c: Components, items: []const ItemGrant) !bool {
    var out: quest_reward.Outcome = .{};
    var granted = false;
    for (items) |item| {
        if (item.id <= 0 or item.count <= 0) continue;
        granted = true;
        out.mutated = true;
        try quest_reward.grantItem(
            c.alloc,
            c.fs,
            c.assets,
            c.events,
            c.inventory_comp,
            c.basic_comp,
            c.role_comp,
            c.weapon_comp,
            item.id,
            item.count,
            &out,
        );
    }
    if (!granted) return false;
    try finishOutcome(c, &out);
    return true;
}

fn finishOutcome(c: Components, out: *quest_reward.Outcome) !void {
    try quest_reward.saveInventory(c.alloc, c.fs, c.inventory_comp);
    if (out.basic_mutated) try quest_reward.saveBasic(c.alloc, c.fs, c.basic_comp);
    try quest_reward.pushOutcome(out, c.conn, c.alloc, c.io, c.basic_comp);

    if (out.new_roles.items.len != 0) {
        var role_list: std.ArrayList(pb.RoleInfo) = .empty;
        for (out.new_roles.items) |role_id| {
            const role_info = c.role_comp.role_map.getPtr(role_id) orelse continue;
            try role_list.append(c.alloc.arena, try RoleStats.toClientRoleInfo(
                c.alloc.gpa,
                c.alloc.arena,
                c.assets,
                c.role_comp,
                role_id,
                role_info,
                c.weapon_comp,
                c.echo_comp,
            ));
        }
        if (role_list.items.len != 0) {
            try c.conn.push(c.alloc.gpa, c.io, pb.PbGetRoleListNotify{ .RoleList = role_list });
        }
    }
}

pub fn saveInventoryPublic(
    alloc: mem.Alloc,
    fs: *FileSystem,
    inventory_comp: *PlayerInventoryComponent,
) !void {
    try quest_reward.saveInventory(alloc, fs, inventory_comp);
}

pub fn grantDropOrLog(c: Components, drop_id: i32, context: []const u8) void {
    _ = grantDrop(c, drop_id) catch |err| {
        log.err("failed to grant {s} drop {d}: {t}", .{ context, drop_id, err });
    };
}
