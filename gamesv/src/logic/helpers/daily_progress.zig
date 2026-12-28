const std = @import("std");
const common = @import("common");
const mem = @import("../../mem.zig");
const Assets = @import("../../data/Assets.zig");
const PlayerBasicComponent = @import("../component/player/PlayerBasicComponent.zig");
const PlayerInventoryComponent = @import("../component/player/PlayerInventoryComponent.zig");
const comp_util = @import("../component/comp_util.zig");
const file_util = @import("../../fs/file_util.zig");
const LivenessInfo = @import("../../fs/LivenessInfo.zig");

const FileSystem = common.FileSystem;
const log = std.log.scoped(.daily_progress);

/// Daily progress counters fed from gameplay events. They live in
/// LivenessInfo so both the liveness task pool and the battle-pass daily
/// rows share one durable tally, resetting at the 04:00 daily rotation.
pub const Kind = enum(u8) {
    kill,
    collect,
    chest,
    beacon,
    echo_gain,
    echo_levelup,
    echo_tune,
    weapon_levelup,
    role_levelup,
    item_use,
    quest_tide,
    quest_story,
    quest_hazard,
    tower_floor,
    rogue_clear,
    daily_task_claim,
    variation_skill,
    dodge_counter,
    liberation_skill,
    tacet_field,
    gacha_pull,
    craft_item,
    craft_operation,
};

pub const Ctx = struct {
    gpa: std.mem.Allocator,
    arena: std.mem.Allocator,
    fs: *FileSystem,
    player_id: i32,
};

pub fn counterPtr(info: *LivenessInfo, kind: Kind) *i32 {
    return switch (kind) {
        .kill => &info.kill_count,
        .collect => &info.collect_count,
        .chest => &info.chest_count,
        .beacon => &info.beacon_count,
        .echo_gain => &info.echo_gain_count,
        .echo_levelup => &info.echo_levelup_count,
        .echo_tune => &info.echo_tune_count,
        .weapon_levelup => &info.weapon_levelup_count,
        .role_levelup => &info.role_levelup_count,
        .item_use => &info.item_use_count,
        .quest_tide => &info.quest_tide_count,
        .quest_story => &info.quest_story_count,
        .quest_hazard => &info.quest_hazard_count,
        .tower_floor => &info.tower_floor_count,
        .rogue_clear => &info.rogue_clear_count,
        .daily_task_claim => &info.daily_task_claim_count,
        .variation_skill => &info.variation_skill_count,
        .dodge_counter => &info.dodge_counter_count,
        .liberation_skill => &info.liberation_skill_count,
        .tacet_field => &info.tacet_field_count,
        .gacha_pull => &info.gacha_pull_count,
        .craft_item => &info.craft_item_count,
        .craft_operation => &info.craft_operation_count,
    };
}

pub fn counterValue(info: *const LivenessInfo, kind: Kind) i32 {
    return switch (kind) {
        .kill => info.kill_count,
        .collect => info.collect_count,
        .chest => info.chest_count,
        .beacon => info.beacon_count,
        .echo_gain => info.echo_gain_count,
        .echo_levelup => info.echo_levelup_count,
        .echo_tune => info.echo_tune_count,
        .weapon_levelup => info.weapon_levelup_count,
        .role_levelup => info.role_levelup_count,
        .item_use => info.item_use_count,
        .quest_tide => info.quest_tide_count,
        .quest_story => info.quest_story_count,
        .quest_hazard => info.quest_hazard_count,
        .tower_floor => info.tower_floor_count,
        .rogue_clear => info.rogue_clear_count,
        .daily_task_claim => info.daily_task_claim_count,
        .variation_skill => info.variation_skill_count,
        .dodge_counter => info.dodge_counter_count,
        .liberation_skill => info.liberation_skill_count,
        .tacet_field => info.tacet_field_count,
        .gacha_pull => info.gacha_pull_count,
        .craft_item => info.craft_item_count,
        .craft_operation => info.craft_operation_count,
    };
}

/// Adds `delta` to the durable daily counter for `kind`. Scalar-only, so it
/// is safe to call from any gameplay handler without dragging in the full
/// liveness component graph.
pub fn bump(ctx: Ctx, kind: Kind, delta: i32) void {
    if (delta <= 0) return;
    const path = std.fmt.allocPrint(ctx.arena, "player/{d}/{s}", .{ ctx.player_id, LivenessInfo.data_path }) catch return;

    var scratch_state = std.heap.ArenaAllocator.init(ctx.gpa);
    defer scratch_state.deinit();

    var info = file_util.loadOrCreateZon(
        LivenessInfo,
        ctx.gpa,
        scratch_state.allocator(),
        ctx.fs,
        "player/{d}/{s}",
        .{ ctx.player_id, LivenessInfo.data_path },
    ) catch |err| {
        log.warn("failed to load liveness info for progress bump: {t}", .{err});
        return;
    };
    defer info.deinit(ctx.gpa);

    const ptr = counterPtr(&info, kind);
    ptr.* = std.math.add(i32, ptr.*, delta) catch std.math.maxInt(i32);

    comp_util.saveStruct(ctx.fs, info, path, ctx.arena) catch |err| {
        log.err("failed to save liveness progress for player {d}: {t}", .{ ctx.player_id, err });
    };
}
