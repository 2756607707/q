const std = @import("std");
const pb = @import("proto").pb;
const Scene = @import("../Scene.zig");
const Assets = @import("../../data/Assets.zig");
const quest_spawn = @import("quest_spawn.zig");

/// Why the client needs this push: in 3.8 the DeadReviveController registered
/// PlayerDeadNotify (23671) and only then filled DeadReviveModel from
/// ReviveId / ReviveLimitTime / IsShowRevive / IsAutoRevive; the revive flow
/// itself (22493) is what teleports the player back. 4.0 keeps the same
/// contract in PlayerDeadNotify 29078 / PlayerReviveNotify 16188. Two shapes
/// exist:
///   * InstType-2 instance death: a revive window (IsShowRevive) in which the
///     dead party is healed and the player is asked to revive.
///   * Non-instance death (the open world): the client's
///     GameModeController.IsInInstance() is false, so it never opens a view; it
///     auto-revives after DelaySeconds and teleports to the server's notify
///     location. Without any push at all the control role just lies dead.
pub const DeathInfo = struct {
    revive_id: i32,
    is_show_revive: bool,
    is_auto_revive: bool,
    delay_seconds: i32,
};

/// Revive.json row fields that drive PlayerDeadNotify. Id 8 (the login/enter
/// revive: ReviveTimes 0) is used when the instance has no revive config of
/// its own. Every other row here has ReviveTimes -1 and no item/delay overrides,
/// so the practical split is IsAutoRevive per mode, not per row.
pub fn deathInfoFor(assets: *const Assets, instance_id: i32) ?DeathInfo {
    const inst = assets.tables.instance_dungeon.getDataById(instance_id) orelse return null;
    if (inst.ReviveId == 0) return null;
    if (inst.InstType == 2) {
        // The instance revive window: unlimited revives that heal the party.
        return .{ .revive_id = inst.ReviveId, .is_show_revive = true, .is_auto_revive = false, .delay_seconds = 0 };
    }
    // The 3.8 overworld path is unconditional auto-revive: ReviveMode 0 plus
    // IsAutoRevive makes a0a call DoDeadFinish -> ReviveRequest(false) with no
    // view (ULc returns no view name when the client is not in an instance).
    // The client's IsInInstance() is InstanceType >= NormalInstance(2), so
    // InstType 1 (BigWorldInstance -- the 109 story/overworld instances) falls
    // into this same auto path, never the revive-window one.
    return .{ .revive_id = inst.ReviveId, .is_show_revive = false, .is_auto_revive = true, .delay_seconds = 3 };
}

/// True when this net id is the currently controlled character of the player,
/// which is the one whose death the client turns into its death screen. Role
/// identity here follows the scene's own rule (Scene.currentRoleEntityId):
/// a formation slot is the controlled role when its role_id equals the
/// formation's cur_role.
pub fn isCurrentPlayerRole(scene: *const Scene, net_id: i64) bool {
    if (!scene.net_id_map.contains(net_id)) return false;
    const formation_index = std.math.cast(usize, scene.formation_info.cur_formation) orelse return false;
    if (formation_index >= scene.formation_info.formations.len) return false;
    const formation = scene.formation_info.formations[formation_index];
    for (formation.roles) |maybe_role| {
        const role = maybe_role orelse continue;
        if (role.role_id == formation.cur_role and role.entity_id == net_id) return true;
    }
    return false;
}

pub fn notifyFor(assets: *const Assets, scene: *const Scene, net_id: i64) ?pb.PlayerDeadNotify {
    if (!isCurrentPlayerRole(scene, net_id)) return null;
    const info = deathInfoFor(assets, scene.instance_id) orelse return null;
    return .{
        .PlayerId = scene.player_id,
        .ReviveId = info.revive_id,
        .IsAutoRevive = info.is_auto_revive,
        .IsShowRevive = info.is_show_revive,
        .IsLogin = false,
        .DelaySeconds = info.delay_seconds,
    };
}

pub const RevivePoint = struct {
    pos: [3]f32,
    rot: f32,
};

/// Picks the overworld revive point to answer PlayerReviveNotify with. Sources,
/// in order:
///   1. The nearest usable ResurrectionComponent anchor of the same map, when
///      the caller passes the death position. "Usable" means TeleportPos has
///      all of X/Y/Z and the shape is not a ring/bounds latch or centre-pinned
///      boundary region -- pure-radius beads are spawn areas (e.g. 114900201's
///      30000 radius) while a Center means the player stands in that region.
///      Unregistered islands (5 of 86 open-world maps) fall back to 2/3.
///   2. The instance's own BornPosition/BornRotation (also the overworld case:
///      InstanceDungeon rows exist for every open-world map and store its
///      entry point).
/// Returns null when neither source exists.
pub fn revivePointFor(
    assets: *const Assets,
    instance_id: i32,
    death_pos: ?[3]f32,
) ?RevivePoint {
    const map_id = quest_spawn.resolveMapId(assets, instance_id);
    if (death_pos) |here| {
        if (nearestAnchor(assets, map_id, here)) |anchor| return anchor;
    }
    const inst = assets.tables.instance_dungeon.getDataById(instance_id) orelse return null;
    const born = inst.BornPosition;
    if (born[0] == 0 and born[1] == 0 and born[2] == 0) return null;
    return .{
        .pos = .{
            @floatFromInt(born[0]),
            @floatFromInt(born[1]),
            @floatFromInt(born[2]),
        },
        .rot = @floatFromInt(inst.BornRotation[2]),
    };
}

/// The fallback of last resort when the map has neither a usable Resurrection
/// anchor nor a BornPosition: the player's own current position, kept current
/// by Scene/movement pushes. A client that receives (0,0,0) here teleports
/// straight to the world origin, so never answer with a zero vector.
pub fn liveFallback(scene: *const Scene, player_id: i32) ?RevivePoint {
    for (scene.instance.players) |player| {
        if (player.id != player_id) continue;
        const location = player.location;
        if (location[0] == 0 and location[1] == 0 and location[2] == 0) return null;
        return .{ .pos = location, .rot = player.rotation[2] };
    }
    return null;
}

fn nearestAnchor(assets: *const Assets, map_id: i32, here: [3]f32) ?RevivePoint {
    var best: ?RevivePoint = null;
    var best_dist: f64 = std.math.inf(f64);
    var it = assets.lec_by_map_entity.iterator();
    while (it.next()) |entry| {
        const key = entry.key_ptr.*;
        if (key.map_id != map_id) continue;
        const row = assets.tables.level_entity_config.items[entry.value_ptr.*];
        const resurrection = row.ComponentsData.ResurrectionComponent orelse continue;
        if (resurrection.Disabled orelse false) continue;
        const teleport = resurrection.TeleportPos orelse continue;
        const x = teleport.X orelse continue;
        const y = teleport.Y orelse continue;
        const z = teleport.Z orelse continue;
        if (x == 0 and y == 0 and z == 0) continue;
        if (!anchorShapeUsable(resurrection.TriggerShape)) continue;
        const dx: f64 = @floatCast(x - here[0]);
        const dz: f64 = @floatCast(z - here[2]);
        const dy: f64 = @floatCast(y - here[1]);
        const dist = dx * dx + dy * dy + dz * dz;
        if (dist < best_dist) {
            best_dist = dist;
            best = .{
                .pos = .{ x, y, z },
                .rot = teleport.A orelse 0,
            };
        }
    }
    return best;
}

/// A bead whose shape is a pure radius is the spawn area around the anchor. A
/// shape with an explicit Center pins the region to the authored boundary point,
/// and Ring/Bounds-style shapes (no Radius key at all) are level-boundary
/// latches -- neither is a place the player can be respawned.
///
/// Center is an optional VectorInfo on the client's sphere-trigger-shape: an
/// authored `{X:null,Y:null,Z:null}` is the exporter writing an absent centre,
/// not a pinned point, and all 15 of map 903's 大世界复活点 are exactly that
/// (Radius 15000, no fixed centre). Treating that as "pinned" made every one of
/// them unusable and left 903 with BornPosition-only revives.
fn anchorShapeUsable(shape: ?std.json.Value) bool {
    const value = shape orelse return true;
    if (value != .object) return true;
    if (value.object.get("Center")) |center| {
        if (isPinnedCenter(center)) return false;
    }
    if (value.object.get("Radius") != null) return true;
    return false;
}

fn isPinnedCenter(center: std.json.Value) bool {
    if (center != .object) return false;
    const keys = [_][]const u8{ "X", "Y", "Z" };
    var present: usize = 0;
    for (keys) |key| {
        const field_value = center.object.get(key) orelse continue;
        if (field_value == .null) return false;
        present += 1;
    }
    // A centre needs all three components; anything less is an absent one.
    return present == keys.len;
}
