const std = @import("std");
const Assets = @import("data/Assets.zig");
const world_reward = @import("logic/helpers/world_reward.zig");
const world_index = @import("data/WorldIndex.zig");
const expect = std.testing.expect;
const io = std.testing.io;

// The 4.0 asset set ships whole id bands whose drop rows exist but whose
// DropPreview was stripped when the client was packaged. Before the band table
// these opened/were killed and paid nothing; the index also refused to spawn
// them ("no resolvable reward source"). This locks the last tier in place.

test "4.0 stripped reward bands resolve to items and are still indexed" {
    const gpa = std.testing.allocator;
    var assets_value = try Assets.init(gpa, io);
    defer assets_value.deinit();
    const assets = &assets_value;
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    // Every band id must pay through the band table. Some ids name a drop row
    // whose preview was stripped (animals, Map 906 monsters, chests); others
    // (boss repeat packs 201-220/301/10100-10240 and silent areas
    // 14001001-14001141) have no drop row at all. Both are the same symptom to
    // the player, so the resolver must pay both.
    const bands = [_]i32{
        2604, 2605, 2777, 52001011, 201, 210, 211, 220, 301, 10100,
        10110, 10120, 10150, 10160, 10170, 10190, 10200, 10230, 10240,
        10101, 10111, 10121, 10151, 10161, 10171, 10191, 10201, 10231, 10241,
        14001001, 14001029, 14001101, 14001141, 1004, 1408, 1409, 145000100,
    };
    var resolved: usize = 0;
    for (bands) |id| {
        const has_row = assets.tables.drop_package.getDataById(id) != null;
        var items: std.ArrayList(world_reward.Item) = .empty;
        try world_reward.resolveReward(assets, id, &items, arena);
        var pays = false;
        for (items.items) |it| {
            if (it.id > 0 and it.count > 0) pays = true;
        }
        const band = world_reward.bandFallback(id);
        std.debug.print("BAND {d} row={} band_items={d} pays={} guarded={}\n", .{
            id, has_row, band.len, pays, world_reward.hasResolvableSource(assets, id),
        });
        try expect(band.len != 0);
        try expect(pays);
        try expect(world_reward.hasResolvableSource(assets, id));
        resolved += 1;
    }
    try expect(resolved == bands.len);

    // A reward id with no band and no preview must stay unresolvable: the
    // fallback must not turn "nothing" into a payment.
    try expect(world_reward.bandFallback(999999999).len == 0);
    try expect(!world_reward.hasResolvableSource(assets, 999999999));
}

test "hasResolvableSource agrees with resolveReward for every shipped package" {
    const gpa = std.testing.allocator;
    var assets_value = try Assets.init(gpa, io);
    defer assets_value.deinit();
    const assets = &assets_value;
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var checked: usize = 0;
    for (assets.tables.drop_package.items) |package| {
        var items: std.ArrayList(world_reward.Item) = .empty;
        try world_reward.resolveReward(assets, package.Id, &items, arena);

        var pays = false;
        for (items.items) |item| {
            if (item.id > 0 and item.count > 0) pays = true;
        }
        const guarded = world_reward.hasResolvableSource(assets, package.Id);
        std.debug.print("AGREE {d} pays={} guarded={}\n", .{ package.Id, pays, guarded });
        try expect(guarded == pays);
        checked += 1;
    }
    try expect(checked == assets.tables.drop_package.items.len);
}
