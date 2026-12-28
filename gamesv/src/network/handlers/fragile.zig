const std = @import("std");
const pb = @import("proto").pb;
const mem = @import("../../mem.zig");
const Scene = @import("../../logic/Scene.zig");
const Entity = @import("../../logic/Scene.zig").Entity;
const FileSystem = @import("common").FileSystem;
const attributes_helper = @import("../../logic/helpers/attributes.zig");
const gameplay_tags = @import("../../logic/helpers/gameplay_tags.zig");
const Assets = @import("../../data/Assets.zig");

const CombatRequestTxn = @import("combat.zig").CombatRequestTxn;

// FragileChangeRequest (22818) is the client's break-window notification:
// BaseDamageComponent.Uqr() sends Flag=true when the target's Proto_Tough empties
// and Flag=false when the WeakTime stun ends. Proto_Tough and its auto-recover
// are client-owned (IsWritableAttribute + AutoRecoverAttr) but the white bar
// (Proto_Hardness, or Proto_Rage on rage-bar bosses) is server-authored and has
// no client auto-recover entry (attrsAutoRecoverSpeedMap only lists
// Hardness/Tough/ParalysisTime), so the server must refill the white bar when
// the stun ends. Refilling Proto_Tough here as well was wrong: the client keeps
// its own Tough, and overwriting it reset every break cycle back to full.
pub fn FragileChangeRequest(
    txn: *CombatRequestTxn(.FragileChangeRequest),
    scene: *Scene,
    fs: *FileSystem,
    assets: *const Assets,
    io: std.Io,
    query: Scene.Query(&.{ Entity, *Entity.AttributeComponent }),
    alloc: mem.Alloc,
) !void {
    const request: pb.FragileChangeRequest = txn.payload;
    _ = assets;

    if (!request.Flag) {
        if (query.byNetId(request.EntityId)) |comps| {
            const target_entity: Entity, const target_attr: *Entity.AttributeComponent = comps;
            // This boss has both bars. Its phase FSM owns the refill on
            // re-entry to state 38, independently of the client's Tough timer.
            if (scene.entities.items(.config)[target_entity.index].config_id == 310000014) {
                if (scene.entities.items(.fsm)[target_entity.index]) |*fsm| {
                    const state = fsm.currentState(35) orelse 0;
                    if (state >= 38 and state <= 48) {
                        txn.respond(.{ .ErrorCode = .Success });
                        return;
                    }
                }
            }
            const use_rage = attrValue(target_attr, .HardnessMax) <= 0 and attrValue(target_attr, .RageMax) > 0;
            const bar: pb.EAttributeType = if (use_rage) .Rage else .Hardness;
            const max_bar: pb.EAttributeType = if (use_rage) .RageMax else .HardnessMax;
            const white_max = attrValue(target_attr, max_bar);
            const current = attrValue(target_attr, bar);
            if (white_max > 0 and current == 0 and attrValue(target_attr, .Life) > 0) {
                var changes: std.ArrayList(pb.EAttributeType) = .empty;
                const delta = try attributes_helper.change_attr(
                    target_attr,
                    bar,
                    .Override,
                    .Current,
                    white_max,
                    alloc,
                );
                try changes.appendSlice(alloc.arena, delta.items);
                if (changes.items.len != 0) {
                    try attributes_helper.generate_attr_messages(
                        txn.receive_data_pack,
                        request.EntityId,
                        target_attr,
                        &changes,
                        alloc,
                        io,
                    );
                    try scene.saveComponents(fs, alloc.gpa, target_entity, &.{Entity.AttributeComponent});
                }
            }
        }
    }

    txn.respond(.{ .ErrorCode = .Success });
}

fn attrValue(attr_comp: *const Entity.AttributeComponent, attr_type: pb.EAttributeType) i32 {
    const idx: usize = @intCast(@intFromEnum(attr_type));
    if (idx >= attr_comp.attributes.len) return 0;
    return attr_comp.attributes[idx].current;
}
