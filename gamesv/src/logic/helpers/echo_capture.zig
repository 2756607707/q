const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const Assets = @import("../../data/Assets.zig");
const mem = @import("../../mem.zig");
const Connection = @import("../../network/Connection.zig");
const PlayerEchoComponent = @import("../component/player/PlayerEchoComponent.zig");
const PlayerBasicComponent = @import("../component/player/PlayerBasicComponent.zig");
const PlayerInventoryComponent = @import("../component/player/PlayerInventoryComponent.zig");
const EchoInfo = @import("../../fs/EchoInfo.zig");
const echo_growth = @import("echo_growth.zig");
const echo_stack = @import("echo_stack.zig");
const daily_progress = @import("daily_progress.zig");
const achievement = @import("achievement.zig");
const achievement_families = @import("achievement_families.zig");

const FileSystem = common.FileSystem;
const log = std.log.scoped(.echo_capture);

pub const CaptureResult = struct {
    incr_id: i32,
    item_id: i32,
    quality: i32,
    absorb: echo_growth.AbsorbOutcome,
};

/// Captures one wild monster echo: absorbs it into data bank growth and
/// materializes a random echo item into the player's echo bag.
pub fn captureMonster(
    alloc: mem.Alloc,
    fs: *FileSystem,
    conn: *Connection,
    io: std.Io,
    assets: *const Assets,
    echo_comp: *PlayerEchoComponent,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    monster_id: i32,
    quality_override: ?i32,
    low_cost: bool,
) !CaptureResult {
    const gpa = alloc.gpa;
    if (monster_id == 0) return error.InvalidMonster;

    var seed_bytes: [8]u8 = undefined;
    std.Io.random(io, &seed_bytes);
    const nonce = std.mem.readInt(u64, &seed_bytes, .little);

    const quality = if (quality_override) |override_quality| override_quality else blk: {
        var prng = std.Random.DefaultPrng.init(nonce);
        break :blk echo_growth.rollQualityForMonster(assets, echo_comp.calabash_info.level, monster_id, prng.random());
    };
    const phantom = echo_growth.findPhantomItemForQuality(assets, monster_id, quality) orelse {
        return error.NoPhantomItemForMonster;
    };

    const echo = try EchoInfo.buildRandomEcho(gpa, assets, phantom, nonce ^ 0x9e3779b97f4a7c15);
    const echo_id = echo.id;
    const add_outcome = echo_stack.addOrMergeEcho(alloc, fs, echo_comp, echo) catch |err| {
        log.err("failed to persist captured echo for player {d}: {t}", .{ echo_comp.player_id, err });
        return err;
    };
    var keep_added = false;
    errdefer if (!keep_added) echo_stack.rollbackAdd(alloc, fs, echo_comp, add_outcome);

    const absorb = echo_growth.absorbMonster(
        alloc,
        fs,
        conn,
        io,
        assets,
        echo_comp,
        basic_comp,
        inventory_comp,
        monster_id,
        quality,
        low_cost,
    ) catch |err| {
        log.err("failed to absorb captured echo for player {d}: {t}", .{ echo_comp.player_id, err });
        return err;
    };

    var added: std.ArrayList(pb.PhantomItem) = .empty;
    try added.append(alloc.arena, add_outcome.proto);
    try conn.push(gpa, io, pb.PhantomItemAddNotify{ .PhantomItemList = added });

    daily_progress.bump(.{
        .gpa = alloc.gpa,
        .arena = alloc.arena,
        .fs = fs,
        .player_id = echo_comp.player_id,
    }, .echo_gain, 1);
    reportAbsorb(alloc, fs, assets, basic_comp, quality);

    keep_added = true;
    return .{
        .incr_id = add_outcome.incr_id,
        .item_id = echo_id,
        .quality = quality,
        .absorb = absorb,
    };
}

fn reportAbsorb(
    alloc: mem.Alloc,
    fs: *FileSystem,
    assets: *const Assets,
    basic_comp: *PlayerBasicComponent,
    quality: i32,
) void {
    var ids: std.ArrayList(i32) = .empty;
    defer ids.deinit(alloc.gpa);
    for (achievement_families.absorb_total_achievements) |id| ids.append(alloc.gpa, id) catch return;
    for (achievement_families.absorbStarIds(quality)) |id| ids.append(alloc.gpa, id) catch return;
    if (ids.items.len == 0) return;
    achievement.advanceSilent(alloc.gpa, fs, assets, basic_comp.player_id, ids.items, 1);
}
