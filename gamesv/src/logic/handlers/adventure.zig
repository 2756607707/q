const std = @import("std");
const common = @import("common");
const mem = @import("../../mem.zig");
const Assets = @import("../../data/Assets.zig");
const EventQueue = @import("../EventQueue.zig");
const PlayerWorldComponent = @import("../component/player/PlayerWorldComponent.zig");
const PlayerBasicComponent = @import("../component/player/PlayerBasicComponent.zig");
const AdventureInfo = @import("../../fs/AdventureInfo.zig");
const file_util = @import("../../fs/file_util.zig");
const comp_util = @import("../component/comp_util.zig");
const log = std.log.scoped(.adventure);

const FileSystem = common.FileSystem;

fn isBlueprintInRow(row: anytype, blueprint: []const u8) bool {
    if (std.mem.eql(u8, row.BlueprintType, blueprint)) return true;
    for (row.BlueprintTypeList) |entry| {
        if (std.mem.eql(u8, entry, blueprint)) return true;
    }
    return false;
}

fn collectCreditedBlueprints(
    assets: *const Assets,
    blueprint: []const u8,
    out: *[16][]const u8,
) usize {
    var count: usize = 0;
    for (assets.tables.monster_detection.items) |row| {
        if (row.LockCon == 0) continue;
        const condition = assets.tables.condition.getDataById(row.LockCon) orelse continue;
        if (!std.mem.eql(u8, condition.Type, "EntityDieByType")) continue;
        if (condition.LimitParams != .object) continue;
        const value = condition.LimitParams.object.get("BpType") orelse continue;
        if (value != .string) continue;
        const target = value.string;
        if (target.len == 0) continue;
        if (!std.mem.eql(u8, target, blueprint) and !isBlueprintInRow(row, blueprint)) continue;

        var seen = false;
        for (out[0..count]) |existing| {
            if (std.mem.eql(u8, existing, target)) {
                seen = true;
                break;
            }
        }
        if (seen) continue;
        if (count == out.len) break;
        out[count] = target;
        count += 1;
    }
    return count;
}

pub fn onQuestEntityDead(
    event: EventQueue.Dequeue(.quest_entity_dead),
    world_comp: *PlayerWorldComponent,
    basic_comp: *const PlayerBasicComponent,
    fs: *FileSystem,
    assets: *const Assets,
    alloc: mem.Alloc,
) !void {
    const spawned = world_comp.findByNet(event.data.net_id) orelse
        world_comp.findByConfig(event.data.config_id) orelse return;
    if (spawned.blueprint_type.len == 0) return;

    var credits: [16][]const u8 = undefined;
    const credit_count = collectCreditedBlueprints(assets, spawned.blueprint_type, &credits);
    if (credit_count == 0) return;

    var arena_state = std.heap.ArenaAllocator.init(alloc.gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var info = file_util.loadZon(
        AdventureInfo,
        arena,
        arena,
        fs,
        "player/{}/{s}",
        .{ basic_comp.player_id, AdventureInfo.data_path },
    ) catch |err| blk: {
        log.warn("failed to load adventure info for player {d}: {t}", .{ basic_comp.player_id, err });
        break :blk AdventureInfo{};
    } orelse AdventureInfo{};

    for (credits[0..credit_count]) |blueprint| {
        try info.recordKill(arena, blueprint);
    }
    const path = try std.fmt.allocPrint(arena, "player/{}/{s}", .{ basic_comp.player_id, AdventureInfo.data_path });
    try comp_util.saveStruct(fs, info, path, arena);
}
