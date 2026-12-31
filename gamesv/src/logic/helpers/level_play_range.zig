const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const Assets = @import("../../data/Assets.zig");
const Scene = @import("../../logic/Scene.zig");
const mem = @import("../../mem.zig");
const Connection = @import("../../network/Connection.zig");
const PlayerBasicComponent = @import("../component/player/PlayerBasicComponent.zig");
const PlayerDungeonComponent = @import("../component/player/PlayerDungeonComponent.zig");
const PlayerInventoryComponent = @import("../component/player/PlayerInventoryComponent.zig");
const PlayerQuestComponent = @import("../component/player/PlayerQuestComponent.zig");
const PlayerSideQuestComponent = @import("../component/player/PlayerSideQuestComponent.zig");
const PlayerWorldComponent = @import("../component/player/PlayerWorldComponent.zig");
const quest_conditions = @import("quest_conditions.zig");
const quest_spawn = @import("quest_spawn.zig");
const log = std.log.scoped(.level_play_range);

// The 4.0 data authors an EnterRadius on 6905 of 7149 plays; a row with 0 or
// none has no range and must never enter on proximity alone.
const leave_fallback_ratio: f32 = 1.25;
const max_radius: f32 = 500_000;

pub const Ctx = struct {
    scene: *Scene,
    world_comp: *PlayerWorldComponent,
    basic_comp: *const PlayerBasicComponent,
    qc: *const PlayerQuestComponent,
    side: *const PlayerSideQuestComponent,
    dungeon_comp: *const PlayerDungeonComponent,
    inventory_comp: *const PlayerInventoryComponent,
    conn: *Connection,
    fs: *common.FileSystem,
    assets: *const Assets,
    alloc: mem.Alloc,
    io: std.Io,
};

fn playerLocation(ctx: Ctx) ?[3]f32 {
    for (ctx.scene.instance.players) |player| {
        if (player.id == ctx.world_comp.player_id) return player.location;
    }
    if (ctx.scene.instance.players.len > 0) return ctx.scene.instance.players[0].location;
    return null;
}

/// New inside state for one play, or null when it should not change. Split
/// out so the radius/hysteresis rule is testable without a scene: a play the
/// gate has not opened never enters, and once inside it stays until the
/// player passes the (wider) leave radius.
pub fn transition(was_inside: bool, satisfied: bool, dist: ?f32, enter_radius: f32, leave_radius: f32) ?bool {
    const d = dist orelse return if (was_inside) false else null;
    const inside = satisfied and d <= (if (was_inside) leave_radius else enter_radius);
    if (inside == was_inside) return null;
    return inside;
}

/// Per-tick range detector for LevelPlay. Its notifications are the only
/// server path that puts a play into the client's processing set
/// (LevelPlayModel `$pi`), which drives play tracking, the entry hint and
/// audio; without them an open play stays invisible to the client even though
/// the server gate says it is open. Only plays whose open gate is already
/// satisfied can enter, so the client never receives a play it cannot open.
pub fn tick(ctx: Ctx) !void {
    const center = playerLocation(ctx) orelse return;
    const map_id = quest_spawn.resolveMapId(ctx.assets, ctx.scene.instance_id);
    if (map_id == 0) return;

    const arena = ctx.alloc.arena;
    var ids: std.ArrayList(u32) = .empty;
    defer ids.deinit(arena);
    try ctx.assets.world.collectLevelPlayIdsNear(map_id, center[0], center[1], max_radius, &ids, arena);
    if (ids.items.len == 0) return;

    const gate_ctx = quest_conditions.Ctx{
        .assets = ctx.assets,
        .qc = ctx.qc,
        .sibling = &ctx.side.quest,
        .basic_comp = ctx.basic_comp,
        .world_comp = ctx.world_comp,
        .dungeon_comp = ctx.dungeon_comp,
        .inventory_comp = ctx.inventory_comp,
        .scene = ctx.scene,
        .scene_id = ctx.scene.instance_id,
        .player_pos = center,
    };

    for (ids.items) |level_play_id_raw| {
        const level_play_id: i32 = @intCast(level_play_id_raw);
        const row = ctx.assets.tables.level_play_data.getDataById(level_play_id) orelse continue;
        const enter_radius = row.Data.EnterRadius orelse continue;
        if (enter_radius <= 0) continue;
        // EntityId is unique only per map (36700000 carries rows on 12 maps at
        // different positions). An anchor collected here may belong to another
        // map's play, so a play whose InstanceId resolves to a different map is
        // never entered from this scene (4 authored plays collide today).
        if (!playBelongsToMap(ctx.assets, row, map_id)) continue;
        const verdict = quest_conditions.levelPlayGate(gate_ctx, row);
        const leave_radius = if (row.Data.LeaveRadius) |authored| @max(authored, enter_radius) else enter_radius * leave_fallback_ratio;
        // A play gated on ReachArea enters by the gate's own shape answer
        // (reachShapeReached over the anchor's RangeComponent), not by the
        // distance to the play's tracking anchor: the two differ in 77 of 85
        // authored gates. Plays without a ReachArea term keep using the
        // tracking-anchor distance, and a known "outside the shape" answer
        // (arrived == false) keeps the play closed even when the gate's other
        // conditions pass.
        const dist: ?f32 = if (verdict.arrived) |inside|
            (if (inside) @as(f32, 0) else null)
        else
            verdict.anchor_dist;
        const was_inside = ctx.world_comp.levelPlayInside(level_play_id);
        const inside = transition(was_inside, verdict.satisfied, dist, enter_radius, leave_radius) orelse continue;
        if (inside) {
            // Hpi does `l.UpdateState(e.Y4n)` and `l.UpdateCanGetReward(e.Txs)`
            // (3.8 LevelPlayController.js): leaving them at the wire default
            // makes PlayState 0 (Close), which locks tracking and the map mark.
            // The reward half must follow the claim ledger, or a re-entry after
            // claiming flips CanGetReward back to true (which RequestReceiveReward
            // set false in 3.8) and the client shows a claimable play that the
            // claim handler then rejects.
            const claimed = ctx.world_comp.levelPlayClaimed(level_play_id);
            ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.EnterLevelPlayNotify{
                .Id = level_play_id,
                .State = if (claimed) 3 else 2,
                .CanGetReward = !claimed,
            }) catch |err| {
                // Not recorded: an unrecorded entry is retried on the next
                // tick, while recording it first would strand the play outside
                // the client for the rest of the session.
                log.warn("failed to push enter level play {d}: {t}", .{ level_play_id, err });
                continue;
            };
        } else {
            ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.LeaveLevelPlayNotify{ .Id = level_play_id }) catch |err| {
                log.warn("failed to push leave level play {d}: {t}", .{ level_play_id, err });
                continue;
            };
        }
        if (!try ctx.world_comp.setLevelPlayInside(ctx.alloc.gpa, level_play_id, inside)) continue;
    }
}

/// Whether this play may be entered from the map the player is on.
/// A play with an InstanceId resolves through InstanceDungeon.MapConfigId.
/// A play without one has no authored scene, and `Data.LevelId` then carries
/// its world map: all 5,509 radius-bearing InstanceId=null plays name one of
/// their anchor's own maps there, so a play authored for map A must not enter
/// on a neighbouring map B where its anchor entity also has a row (the same
/// entity id is reused per map, often kilometres apart, and 1,229 plays are
/// bound to 2..17 maps), or tracking/map marks start on the wrong map.
fn playBelongsToMap(assets: *const Assets, row: anytype, map_id: i32) bool {
    if (@field(row.Data, "InstanceId")) |instance_id| {
        const instance = assets.tables.instance_dungeon.getDataById(instance_id) orelse return true;
        return instance.MapConfigId == map_id;
    }
    const own = @field(row.Data, "LevelId");
    if (own == 0) return true;
    return own == map_id;
}

/// The authored map position of one play's anchor. Linear over the anchor
/// index, so it is for tests and diagnostics, never the per-tick path.
pub fn anchorPositionFor(assets: *const Assets, level_play_id: i32) ?[2]f32 {
    const world_index = @import("../../data/WorldIndex.zig");
    for (assets.world.level_play_anchors, 0..) |anchor, i| {
        for (world_index.levelPlayIds(&assets.world, @intCast(i))) |id| {
            if (id == level_play_id) return world_index.levelPlayAnchorPosition(anchor);
        }
    }
    return null;
}
