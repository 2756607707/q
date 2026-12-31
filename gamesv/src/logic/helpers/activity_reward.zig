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
    var stage = try quest_reward.initStaged(c.alloc.gpa, c.inventory_comp, c.basic_comp);
    defer quest_reward.deinitStage(&stage, c.alloc.gpa);
    const granted = try quest_reward.grantStaged(
        c.alloc,
        c.fs,
        c.assets,
        c.events,
        c.role_comp,
        c.weapon_comp,
        &stage,
        drop_id,
    );
    if (!granted) return false;
    try quest_reward.commitStage(
        c.alloc,
        c.fs,
        c.assets,
        c.events,
        c.inventory_comp,
        c.basic_comp,
        c.role_comp,
        c.weapon_comp,
        &stage,
        &.{},
    );
    try finishOutcome(c, &stage.out);
    return true;
}

pub fn grantDropWithSaves(
    c: Components,
    drop_id: i32,
    extra_saves: []const FileSystem.Save,
) !bool {
    var stage = try quest_reward.initStaged(c.alloc.gpa, c.inventory_comp, c.basic_comp);
    defer quest_reward.deinitStage(&stage, c.alloc.gpa);
    const granted = if (drop_id > 0)
        try quest_reward.grantStaged(
            c.alloc,
            c.fs,
            c.assets,
            c.events,
            c.role_comp,
            c.weapon_comp,
            &stage,
            drop_id,
        )
    else
        false;
    try quest_reward.commitStage(
        c.alloc,
        c.fs,
        c.assets,
        c.events,
        c.inventory_comp,
        c.basic_comp,
        c.role_comp,
        c.weapon_comp,
        &stage,
        extra_saves,
    );
    try finishOutcome(c, &stage.out);
    return granted;
}

pub fn grantDropsWithSaves(
    c: Components,
    drop_ids: []const i32,
    extra_saves: []const FileSystem.Save,
) !bool {
    var stage = try quest_reward.initStaged(c.alloc.gpa, c.inventory_comp, c.basic_comp);
    defer quest_reward.deinitStage(&stage, c.alloc.gpa);
    var granted = false;
    for (drop_ids) |drop_id| {
        if (drop_id <= 0) continue;
        if (try quest_reward.grantStaged(
            c.alloc,
            c.fs,
            c.assets,
            c.events,
            c.role_comp,
            c.weapon_comp,
            &stage,
            drop_id,
        )) granted = true;
    }
    try quest_reward.commitStage(
        c.alloc,
        c.fs,
        c.assets,
        c.events,
        c.inventory_comp,
        c.basic_comp,
        c.role_comp,
        c.weapon_comp,
        &stage,
        extra_saves,
    );
    try finishOutcome(c, &stage.out);
    return granted;
}

pub fn grantDropsAndItemsWithSaves(
    c: Components,
    drop_ids: []const i32,
    items: []const ItemGrant,
    extra_saves: []const FileSystem.Save,
) !bool {
    var stage = try quest_reward.initStaged(c.alloc.gpa, c.inventory_comp, c.basic_comp);
    defer quest_reward.deinitStage(&stage, c.alloc.gpa);
    var granted = false;
    for (drop_ids) |drop_id| {
        if (drop_id <= 0) continue;
        if (try quest_reward.grantStaged(
            c.alloc,
            c.fs,
            c.assets,
            c.events,
            c.role_comp,
            c.weapon_comp,
            &stage,
            drop_id,
        )) granted = true;
    }
    for (items) |item| {
        if (item.id <= 0 or item.count <= 0) continue;
        granted = true;
        try quest_reward.grantStagedItem(
            c.alloc,
            c.fs,
            c.assets,
            c.events,
            c.role_comp,
            c.weapon_comp,
            &stage,
            item.id,
            item.count,
        );
    }
    try quest_reward.commitStage(
        c.alloc,
        c.fs,
        c.assets,
        c.events,
        c.inventory_comp,
        c.basic_comp,
        c.role_comp,
        c.weapon_comp,
        &stage,
        extra_saves,
    );
    try finishOutcome(c, &stage.out);
    return granted;
}

pub fn grantItemsWithSaves(
    c: Components,
    items: []const ItemGrant,
    extra_saves: []const FileSystem.Save,
) !bool {
    var stage = try quest_reward.initStaged(c.alloc.gpa, c.inventory_comp, c.basic_comp);
    defer quest_reward.deinitStage(&stage, c.alloc.gpa);
    var granted = false;
    for (items) |item| {
        if (item.id <= 0 or item.count <= 0) continue;
        granted = true;
        try quest_reward.grantStagedItem(
            c.alloc,
            c.fs,
            c.assets,
            c.events,
            c.role_comp,
            c.weapon_comp,
            &stage,
            item.id,
            item.count,
        );
    }
    try quest_reward.commitStage(
        c.alloc,
        c.fs,
        c.assets,
        c.events,
        c.inventory_comp,
        c.basic_comp,
        c.role_comp,
        c.weapon_comp,
        &stage,
        extra_saves,
    );
    try finishOutcome(c, &stage.out);
    return granted;
}

pub fn grantItems(c: Components, items: []const ItemGrant) !bool {
    var stage = try quest_reward.initStaged(c.alloc.gpa, c.inventory_comp, c.basic_comp);
    defer quest_reward.deinitStage(&stage, c.alloc.gpa);
    var granted = false;
    for (items) |item| {
        if (item.id <= 0 or item.count <= 0) continue;
        granted = true;
        try quest_reward.grantStagedItem(
            c.alloc,
            c.fs,
            c.assets,
            c.events,
            c.role_comp,
            c.weapon_comp,
            &stage,
            item.id,
            item.count,
        );
    }
    if (!granted) return false;
    try quest_reward.commitStage(
        c.alloc,
        c.fs,
        c.assets,
        c.events,
        c.inventory_comp,
        c.basic_comp,
        c.role_comp,
        c.weapon_comp,
        &stage,
        &.{},
    );
    try finishOutcome(c, &stage.out);
    return true;
}

fn finishOutcome(c: Components, out: *quest_reward.Outcome) !void {
    try quest_reward.pushOutcome(out, c.conn, c.alloc, c.io, c.basic_comp);
    quest_reward.pushNewRoles(
        c.alloc,
        c.conn,
        c.io,
        c.assets,
        c.role_comp,
        c.weapon_comp,
        c.echo_comp,
        out.new_roles.items,
    );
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
