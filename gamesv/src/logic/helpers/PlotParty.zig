const std = @import("std");
const pb = @import("proto").pb;
const Ctx = @import("../quest_runner.zig").Ctx;
const Role = @import("role.zig");

// The component pointers belong to the same player session as this scene.
roles: *@import("../component/player/PlayerRoleComponent.zig"),
weapons: *@import("../component/player/PlayerWeaponComponent.zig"),
echoes: *@import("../component/player/PlayerEchoComponent.zig"),
active: i32 = 0,
owner_side: bool = false,
temporary: []const i64 = &.{},

fn sendGroup(ctx: Ctx, current: i32, roles: std.ArrayList(pb.FightRoleInfo)) !void {
    var group: pb.GroupFormation = .{ .PlayerId = ctx.scene.player_id, .CurrentGroupType = 1 };
    try group.FightRoleInfos.append(ctx.alloc.arena, .{
        .GroupType = 1, .FightRoleInfos = roles, .CurRole = current, .LivingStatus = .Alive,
    });
    var msg: pb.UpdateGroupFormationNotify = .{};
    try msg.GroupFormation.append(ctx.alloc.arena, group);
    try ctx.conn.push(ctx.alloc.gpa, ctx.io, msg);
}

// Only the scene group changes. Never write the player's saved formation.
pub fn begin(ctx: Ctx) !void {
    const scene = ctx.scene;
    const party = if (scene.plot_party) |*v| v else return;
    if (party.active != 0 or scene.instance.players.len != 1) return;
    const cur_idx = std.math.cast(usize, scene.formation_info.cur_formation) orelse return;
    if (cur_idx >= scene.formation_info.formations.len) return;
    const team = &scene.formation_info.formations[cur_idx];
    const gender = ctx.basic_comp.info.attributes.sex;
    const hero = Role.currentFormationMainRoleId(ctx.assets, scene, gender) orelse
        Role.selectedMainRoleId(ctx.assets, party.roles, gender, ctx.basic_comp.info.selected_main_role_id) orelse return;
    // Stage the protagonist alone for the clip. The client keeps the scene
    // group, not the saved formation, so the whole team has to be replaced
    // even when the player already has the protagonist selected -- the group
    // still lists every teammate and the client shows them in the dialogue.
    var actor: i64 = 0;
    for (team.roles) |slot| {
        const member = slot orelse continue;
        if (member.role_id == hero) actor = member.entity_id;
    }
    const start = scene.entities.len;
    errdefer {
        while (scene.entities.len > start) {
            const id = scene.entities.items(.entity_id)[scene.entities.len - 1].net_id;
            scene.rollbackSpawn(ctx.alloc.gpa, ctx.fs, id) catch break;
        }
        ctx.alloc.gpa.free(party.temporary);
        party.temporary = &.{};
    }
    if (actor == 0) {
        const role = party.roles.role_map.get(hero) orelse return;
        if (!party.weapons.weapon_map.contains(role.weapon)) return;
        const dungeon = ctx.assets.tables.instance_dungeon.getDataById(scene.instance_id) orelse return;
        const entity = try @import("../templates/RoleEntityTemplates.zig").createRoleEntity(
            ctx.fs, scene, ctx.alloc, scene.player_id, ctx.assets, party.roles, party.weapons, party.echoes, dungeon, hero,
        );
        actor = entity.net_id;
        const ids = try ctx.alloc.gpa.alloc(i64, scene.entities.len - start);
        party.temporary = ids;
        var add: pb.EntityAddNotify = .{};
        for (start..scene.entities.len, 0..) |index, i| {
            ids[i] = scene.entities.items(.entity_id)[index].net_id;
            const storage = scene.entities.get(index);
            try add.EntityPbs.append(ctx.alloc.arena, try storage.entityToProto(ids[i], ctx.alloc, ctx.assets));
        }
        try ctx.conn.push(ctx.alloc.gpa, ctx.io, add);
    }
    var cast: std.ArrayList(pb.FightRoleInfo) = .empty;
    try cast.append(ctx.alloc.arena, .{ .RoleId = hero, .EntityId = actor });
    try sendGroup(ctx, hero, cast);
    party.active = hero;
    party.owner_side = ctx.side;
}

pub fn restore(ctx: Ctx) !void {
    const scene = ctx.scene;
    const party = if (scene.plot_party) |*v| v else return;
    if (party.active == 0 or party.owner_side != ctx.side) return;
    const cur_idx = std.math.cast(usize, scene.formation_info.cur_formation) orelse return;
    if (cur_idx >= scene.formation_info.formations.len) return;
    const team = &scene.formation_info.formations[cur_idx];
    var original: std.ArrayList(pb.FightRoleInfo) = .empty;
    for (team.roles) |slot| {
        const member = slot orelse continue;
        try original.append(ctx.alloc.arena, .{
            .RoleId = member.role_id, .EntityId = member.entity_id, .OnStageWithoutControl = member.on_stage_without_control,
        });
    }
    const slice = scene.entities.slice();
    for (slice.items(.entity_id), slice.items(.config), slice.items(.mecha), slice.items(.player_id)) |eid, cfg, maybe_mecha, maybe_pid| {
        if (maybe_mecha == null) continue;
        const pid = maybe_pid orelse continue;
        if (pid.id != scene.player_id) continue;
        try original.append(ctx.alloc.arena, .{
            .RoleId = cfg.config_id,
            .EntityId = eid.net_id,
            .OnStageWithoutControl = false,
        });
    }
    try sendGroup(ctx, team.cur_role, original);
    party.active = 0;
    defer {
        ctx.alloc.gpa.free(party.temporary);
        party.temporary = &.{};
    }
    var remove: pb.EntityRemoveNotify = .{ .IsRemove = true };
    for (party.temporary) |id| {
        try remove.RemoveInfos.append(ctx.alloc.arena, .{ .EntityId = id });
        scene.rollbackSpawn(ctx.alloc.gpa, ctx.fs, id) catch |err| std.log.warn("plot actor removal {d}: {t}", .{ id, err });
    }
    if (remove.RemoveInfos.items.len > 0) try ctx.conn.push(ctx.alloc.gpa, ctx.io, remove);
}
