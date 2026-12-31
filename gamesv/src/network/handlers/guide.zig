const std = @import("std");
const pb = @import("proto").pb;
const Transaction = @import("../handlers.zig").Transaction;
const FileSystem = @import("common").FileSystem;
const mem = @import("../../mem.zig");
const Assets = @import("../../data/Assets.zig");
const comp_util = @import("../../logic/component/comp_util.zig");
const GuideInfo = @import("../../fs/GuideInfo.zig");
const PlayerGuideComponent = @import("../../logic/component/player/PlayerGuideComponent.zig");
const PlayerIllustratedComponent = @import("../../logic/component/player/PlayerIllustratedComponent.zig");
const PlayerInventoryComponent = @import("../../logic/component/player/PlayerInventoryComponent.zig");
const handbook_catalog = @import("../../logic/helpers/handbook_catalog.zig");

const finished_by_default = [_]i32{
    10116, 10193, 10194,
    10120, 10175, 10270,
    10285,
};

pub fn onGuideInfoRequest(
    txn: *Transaction(pb.GuideInfoRequest),
    guide_comp: *PlayerGuideComponent,
    assets: *const Assets,
    alloc: mem.Alloc,
) !void {
    var finished: std.ArrayList(i32) = .empty;
    if (Assets.DataTables.Config.autocomplete_guides) {
        for (assets.tables.guide_group.items) |group| {
            try finished.append(alloc.arena, group.Id);
        }
    } else {
        for (finished_by_default) |group_id| {
            if (!guide_comp.info.hasFinished(group_id)) try finished.append(alloc.arena, group_id);
        }
        try finished.appendSlice(alloc.arena, guide_comp.info.finished_groups);
    }
    txn.respond(.{ .GuideGroupFinishList = finished });
}

pub fn onGuideTriggerRequest(txn: *Transaction(pb.GuideTriggerRequest)) !void {
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn onGuideFinishRequest(
    txn: *Transaction(pb.GuideFinishRequest),
    guide_comp: *PlayerGuideComponent,
    fs: *FileSystem,
    alloc: mem.Alloc,
) !void {
    try guide_comp.info.addFinished(alloc.gpa, txn.message.GroupId);
    const path = try std.fmt.allocPrint(alloc.arena, "player/{}/{s}", .{ guide_comp.player_id, GuideInfo.data_path });
    try comp_util.saveStruct(fs, guide_comp.info, path, alloc.arena);
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn onIllustratedInfoRequest(
    txn: *Transaction(pb.IllustratedInfoRequest),
    illustrated_comp: *const PlayerIllustratedComponent,
    inventory_comp: *const PlayerInventoryComponent,
    alloc: mem.Alloc,
    assets: *const Assets,
) !void {
    var classes: std.ArrayList(pb.IllustratedClass) = .empty;

    for (txn.message.TypeList.items) |illustrated_type| {
        var entries: std.ArrayList(pb.IllustratedEntry) = .empty;
        const type_value = @intFromEnum(illustrated_type);

        const seeds = try handbook_catalog.seedEntriesForType(
            type_value,
            alloc.arena,
            assets,
            inventory_comp,
        );
        for (seeds.items) |seed| {
            if (illustrated_comp.info.findIndex(type_value, seed.Id)) |record_index| {
                try entries.append(alloc.arena, handbook_catalog.toPbEntry(
                    assets,
                    type_value,
                    illustrated_comp.info.records[record_index],
                ));
            } else {
                try entries.append(alloc.arena, seed);
            }
        }

        for (illustrated_comp.info.records) |record| {
            if (record.illustrated_type != type_value) continue;
            if (handbook_catalog.isCatalogId(type_value, record.id, assets)) continue;
            try entries.append(alloc.arena, handbook_catalog.toPbEntry(assets, type_value, record));
        }

        try classes.append(alloc.arena, .{
            .Type = illustrated_type,
            .IllustratedEntryList = entries,
        });
    }

    txn.respond(.{
        .ErrorCode = .Success,
        .IllustratedClassList = classes,
    });
}

pub fn onIllustratedRedDotRequest(
    txn: *Transaction(pb.IllustratedRedDotRequest),
    illustrated_comp: *const PlayerIllustratedComponent,
    alloc: mem.Alloc,
) !void {
    var result: pb.IllustratedRedDotResponse = .{};
    for (illustrated_comp.info.records) |record| {
        if (record.is_read or record.id <= 0) continue;
        const kind = std.enums.fromInt(pb.IllustratedType, record.illustrated_type) orelse continue;
        if (std.mem.indexOfScalar(pb.IllustratedType, result.RedDotList.items, kind) == null)
            try result.RedDotList.append(alloc.arena, kind);
    }
    txn.respond(result);
}
