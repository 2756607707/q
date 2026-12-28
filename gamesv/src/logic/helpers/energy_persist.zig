const std = @import("std");
const pb = @import("proto").pb;
const Scene = @import("../Scene.zig");
const PlayerRoleComponent = @import("../component/player/PlayerRoleComponent.zig");

const energy_index: usize = @intCast(@intFromEnum(pb.EAttributeType.Energy));

/// Copies the live Energy of a spawned role entity into its RoleInfo so the
/// liberation gauge survives relogs and scene changes; the attribute itself
/// only lives on the entity, which is discarded on scene teardown.
/// Returns whether a value was written.
pub fn persistRoleEnergy(role_comp: *PlayerRoleComponent, scene: *Scene, role_id: i32) bool {
    const role_info = role_comp.role_map.getPtr(role_id) orelse return false;
    const slice = scene.entities.slice();
    for (slice.items(.config), 0..) |config, i| {
        if (config.entity_type != .player or config.config_id != role_id) continue;
        const attr = slice.items(.attribute)[i] orelse return false;
        if (energy_index >= attr.attributes.len) return false;
        role_info.energy = @max(attr.attributes[energy_index].current, 0);
        return true;
    }
    return false;
}

pub fn persistTeam(role_comp: *PlayerRoleComponent, scene: *Scene, dirty: *@import("../schedulers/DirtySaveQueue.zig"), gpa: std.mem.Allocator, now_ms: i64) !void {
    const formation = scene.formation_info.formations[@intCast(scene.formation_info.cur_formation)];
    for (formation.roles) |slot| {
        const role = slot orelse continue;
        if (persistRoleEnergy(role_comp, scene, role.role_id)) try dirty.markRole(gpa, role.role_id, now_ms);
    }
}
