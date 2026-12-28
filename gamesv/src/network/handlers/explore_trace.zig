const std = @import("std");
const pb = @import("proto").pb;
const mem = @import("../../mem.zig");
const Transaction = @import("../handlers.zig").Transaction;
const Assets = @import("../../data/Assets.zig");
const WorldIndex = @import("../../data/WorldIndex.zig");
const PlayerWorldComponent = @import("../../logic/component/player/PlayerWorldComponent.zig");

const log = std.log.scoped(.explore_trace_handler);

pub fn onExploreEntityTraceRequest(
    txn: *Transaction(pb.ExploreEntityTraceRequest),
    assets: *const Assets,
    world_comp: *const PlayerWorldComponent,
    alloc: mem.Alloc,
) !void {
    const target_degree = traceDegreeForExploreType(txn.message.ExploreType) orelse {
        txn.respond(.{ .ErrorCode = .Success });
        return;
    };

    const area = assets.tables.area.getDataById(txn.message.AreaId) orelse {
        log.warn("explore trace requested for unknown area {d}", .{txn.message.AreaId});
        txn.respond(.{ .ErrorCode = .RequestParamError });
        return;
    };
    if (area.MapConfigId <= 0) {
        txn.respond(.{ .ErrorCode = .RequestParamError });
        return;
    }

    // Walk the area subtree through WorldIndex's area buckets instead of all
    // ~217k LevelEntityConfig rows: the client re-tracks on every map open.
    const TraceState = struct {
        entity_ids: *std.ArrayList(i32),
        world_comp: @TypeOf(world_comp),
        target_degree: i32,
        map_id: i32,
        alloc: std.mem.Allocator,

        fn collect(self: *@This(), entry: *const WorldIndex.Entry) void {
            if (entry.explore_degree != self.target_degree) return;
            if (self.map_id != 0 and entry.map_id != self.map_id) return;
            if (self.world_comp.isConsumed(entry.map_id, entry.config_id)) return;
            if (entry.config_id <= 0) return;
            for (self.entity_ids.items) |existing| {
                if (existing == entry.config_id) return;
            }
            self.entity_ids.append(self.alloc, entry.config_id) catch {};
        }
    };

    var entity_ids: std.ArrayList(i32) = .empty;
    var state: TraceState = .{
        .entity_ids = &entity_ids,
        .world_comp = world_comp,
        .target_degree = target_degree,
        .map_id = area.MapConfigId,
        .alloc = alloc.arena,
    };
    WorldIndex.forEachAreaInSubtree(&assets.world, &assets.tables, txn.message.AreaId, &state, TraceState.collect);

    txn.respond(.{
        .EntityIds = entity_ids,
        .ErrorCode = .Success,
    });
}

/// The client sends `ExploreAreaItemData.SubTypes[0]` — the first key of its
/// ExploreProgress row's SubTypeScore map. Those keys are the
/// ExploratoryDegree itself (1..14 chest tiers, 7 鸣素体, 8 声匣, 9 观景点,
/// 17 water dragon bug, ...), not an ExploreType id. Mapping ExploreType ids
/// here (4->9, 5->7, 9->17) matched nothing the client ever sent and left
/// casket tracking (degree 8) permanently empty.
fn traceDegreeForExploreType(sub_type: i32) ?i32 {
    if (sub_type <= 0) return null;
    return sub_type;
}
