const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const mem = @import("../../../mem.zig");
const Transaction = @import("../../handlers.zig").Transaction;
const Assets = @import("../../../data/Assets.zig");
const PlayerEchoComponent = @import("../../../logic/component/player/PlayerEchoComponent.zig");
const Connection = @import("../../Connection.zig");
const EchoInfo = @import("../../../fs/EchoInfo.zig");
const special_item_incr = @import("../../../fs/special_item_incr.zig");
const comp_util = @import("../../../logic/component/comp_util.zig");
const DailyResetScheduler = @import("../../../logic/schedulers/DailyResetScheduler.zig");
const echo_stack = @import("../../../logic/helpers/echo_stack.zig");
const echo_stage = @import("../../../logic/helpers/echo_stage.zig");
const log_capture = @import("../../../log_capture.zig");

const FileSystem = common.FileSystem;
const log = std.log.scoped(.echo_refining);

const RefineOutcome = struct {
    error_code: ?pb.ErrorCode = null,
    items: std.ArrayList(pb.AddCountItemInfo) = .empty,
    extra_items: std.ArrayList(pb.AddCountItemInfo) = .empty,
    cost_phantoms: std.ArrayList(pb.PhantomItem) = .empty,
    added_phantoms: std.ArrayList(pb.PhantomItem) = .empty,
    removed_phantoms: std.ArrayList(i32) = .empty,
};

const PartialChange = struct {
    incr_id: i32,
    before: i32,
};

pub fn onPhantomRefiningRequest(
    txn: *Transaction(pb.PhantomRefiningRequest),
    alloc: mem.Alloc,
    fs: *FileSystem,
    assets: *const Assets,
    echo_comp: *PlayerEchoComponent,
    io: std.Io,
) !void {
    var stage = try echo_stage.Stage.begin(alloc, fs, echo_comp.player_id, echo_comp.echo_map, echo_comp.preset_info, echo_comp.calabash_info);
    echo_comp.stage = &stage;
    var stage_committed = false;
    defer if (!stage_committed) stage.abort(echo_comp);

    const outcome = try executeRefine(
        alloc,
        fs,
        assets,
        echo_comp,
        txn.message.StackEntries.items,
        null,
        randomSeed(fs),
    );
    if (outcome.error_code) |code| {
        txn.respond(.{ .ErrorCode = code });
        return;
    }
    const saves = try stage.buildSaves(alloc, echo_comp.echo_map, echo_comp.preset_info, echo_comp.calabash_info);
    if (saves.len != 0) {
        fs.writeRewards(saves) catch |err| {
            log_capture.err(.echo_refining, "failed to commit phantom refining: {t}", .{err});
            txn.respond(.{ .ErrorCode = .InternalError });
            return;
        };
    }
    stage.commitSuccess(echo_comp);
    stage_committed = true;

    try pushPhantomChanges(txn.conn, alloc, io, outcome.added_phantoms, outcome.removed_phantoms);
    txn.respond(.{
        .ErrorCode = .Success,
        .Items = outcome.items,
        .ExtraItems = outcome.extra_items,
        .CostPhantoms = outcome.cost_phantoms,
    });
}

pub fn onCalabashBatchRefiningRequest(
    txn: *Transaction(pb.CalabashBatchRefiningRequest),
    alloc: mem.Alloc,
    fs: *FileSystem,
    assets: *const Assets,
    echo_comp: *PlayerEchoComponent,
    io: std.Io,
) !void {
    var stage = try echo_stage.Stage.begin(alloc, fs, echo_comp.player_id, echo_comp.echo_map, echo_comp.preset_info, echo_comp.calabash_info);
    echo_comp.stage = &stage;
    var stage_committed = false;
    defer if (!stage_committed) stage.abort(echo_comp);

    const outcome = try executeRefine(
        alloc,
        fs,
        assets,
        echo_comp,
        txn.message.StackEntries.items,
        null,
        randomSeed(fs),
    );
    if (outcome.error_code) |code| {
        txn.respond(.{ .ErrorCode = code });
        return;
    }
    const saves = try stage.buildSaves(alloc, echo_comp.echo_map, echo_comp.preset_info, echo_comp.calabash_info);
    if (saves.len != 0) {
        fs.writeRewards(saves) catch |err| {
            log_capture.err(.echo_refining, "failed to commit calabash batch refining: {t}", .{err});
            txn.respond(.{ .ErrorCode = .InternalError });
            return;
        };
    }
    stage.commitSuccess(echo_comp);
    stage_committed = true;

    try pushPhantomChanges(txn.conn, alloc, io, outcome.added_phantoms, outcome.removed_phantoms);
    txn.respond(.{
        .ErrorCode = .Success,
        .Items = outcome.items,
        .ExtraItems = outcome.extra_items,
        .CostPhantoms = outcome.cost_phantoms,
    });
}

pub fn onPhantomBatchDirectRefiningRequest(
    txn: *Transaction(pb.PhantomBatchDirectRefiningRequest),
    alloc: mem.Alloc,
    fs: *FileSystem,
    assets: *const Assets,
    echo_comp: *PlayerEchoComponent,
    io: std.Io,
) !void {
    const params = assets.tables.common_params;
    const now = (std.Io.Clock.real).now(io).toSeconds();
    const week = DailyResetScheduler.weekIndex(now);

    var stage = try echo_stage.Stage.begin(alloc, fs, echo_comp.player_id, echo_comp.echo_map, echo_comp.preset_info, echo_comp.calabash_info);
    echo_comp.stage = &stage;
    var stage_committed = false;
    defer if (!stage_committed) stage.abort(echo_comp);

    if (echo_comp.calabash_info.direct_refine_week_index != week) {
        echo_comp.calabash_info.direct_refine_week_index = week;
        echo_comp.calabash_info.direct_refine_week_times = 0;
    }

    const input_units = stackEntryUnitCount(txn.message.StackEntries.items) orelse {
        txn.respond(.{
            .ErrorCode = .ErrRefiningPhantomStackKey,
            .DirectRefineWeekTimes = echo_comp.calabash_info.direct_refine_week_times,
        });
        return;
    };
    if (refiningCountError(params, input_units)) |code| {
        txn.respond(.{
            .ErrorCode = code,
            .DirectRefineWeekTimes = echo_comp.calabash_info.direct_refine_week_times,
        });
        return;
    }
    const outputs = refiningOutputCount(params, input_units) orelse {
        txn.respond(.{
            .ErrorCode = .ErrPhantomRefiningCount,
            .DirectRefineWeekTimes = echo_comp.calabash_info.direct_refine_week_times,
        });
        return;
    };

    const week_limit = params.PhantomDirectRefiningWeekTimes;
    const used_for_request: i32 = @intCast(outputs);
    if (week_limit > 0 and echo_comp.calabash_info.direct_refine_week_times + used_for_request > week_limit) {
        txn.respond(.{
            .ErrorCode = .PhantomDirectRefiningWeekTimesLimit,
            .DirectRefineWeekTimes = echo_comp.calabash_info.direct_refine_week_times,
        });
        return;
    }

    echo_comp.calabash_info.direct_refine_week_times += used_for_request;

    const outcome = try executeRefine(
        alloc,
        fs,
        assets,
        echo_comp,
        txn.message.StackEntries.items,
        txn.message.TargetFetterGroupId,
        randomSeed(fs),
    );
    if (outcome.error_code) |code| {
        txn.respond(.{
            .ErrorCode = code,
            .DirectRefineWeekTimes = echo_comp.calabash_info.direct_refine_week_times,
        });
        return;
    }
    const saves = try stage.buildSaves(alloc, echo_comp.echo_map, echo_comp.preset_info, echo_comp.calabash_info);
    if (saves.len != 0) {
        fs.writeRewards(saves) catch |err| {
            log_capture.err(.echo_refining, "failed to commit direct refining: {t}", .{err});
            txn.respond(.{
                .ErrorCode = .InternalError,
                .DirectRefineWeekTimes = echo_comp.calabash_info.direct_refine_week_times,
            });
            return;
        };
    }
    stage.commitSuccess(echo_comp);
    stage_committed = true;

    try pushPhantomChanges(txn.conn, alloc, io, outcome.added_phantoms, outcome.removed_phantoms);
    txn.respond(.{
        .ErrorCode = .Success,
        .Items = outcome.items,
        .CostPhantoms = outcome.cost_phantoms,
        .DirectRefineWeekTimes = echo_comp.calabash_info.direct_refine_week_times,
    });
}

fn refiningPerOutput(params: Assets.DataTables.CommonParam) usize {
    return if (params.PhantomRefiningCount > 0) @intCast(params.PhantomRefiningCount) else 5;
}

fn refiningMaxInput(params: Assets.DataTables.CommonParam) usize {
    return if (params.PhantomRefiningMaxCount > 0) @intCast(params.PhantomRefiningMaxCount) else 100;
}

fn refiningCountError(params: Assets.DataTables.CommonParam, input_count: usize) ?pb.ErrorCode {
    const per_output = refiningPerOutput(params);
    if (input_count == 0 or input_count < per_output or input_count % per_output != 0) {
        return .ErrPhantomRefiningCount;
    }
    if (input_count > refiningMaxInput(params)) return .ErrPhantomRefiningMaxCount;
    return null;
}

fn refiningOutputCount(params: Assets.DataTables.CommonParam, input_count: usize) ?usize {
    if (refiningCountError(params, input_count) != null) return null;
    return input_count / refiningPerOutput(params);
}

fn stackEntryUnitCount(entries: []const pb.PhantomStackConsumeEntry) ?usize {
    var total: usize = 0;
    for (entries) |entry| {
        if (entry.Count <= 0) return null;
        total = std.math.add(usize, total, @intCast(entry.Count)) catch return null;
    }
    return total;
}

fn executeRefine(
    alloc: mem.Alloc,
    fs: *FileSystem,
    assets: *const Assets,
    echo_comp: *PlayerEchoComponent,
    entries: []const pb.PhantomStackConsumeEntry,
    target_set: ?i32,
    seed: u64,
) !RefineOutcome {
    var outcome: RefineOutcome = .{};
    const params = assets.tables.common_params;
    const input_units = stackEntryUnitCount(entries) orelse {
        outcome.error_code = .ErrRefiningPhantomStackKey;
        return outcome;
    };
    if (refiningCountError(params, input_units)) |code| {
        outcome.error_code = code;
        return outcome;
    }
    const outputs = refiningOutputCount(params, input_units) orelse {
        outcome.error_code = .ErrPhantomRefiningCount;
        return outcome;
    };

    var seen: std.hash_map.AutoHashMapUnmanaged(i32, void) = .empty;
    defer seen.deinit(alloc.gpa);

    var max_cost: i32 = 0;
    var max_quality: i32 = 0;
    for (entries) |entry| {
        if (entry.IncrId == 0) {
            outcome.error_code = .ErrPhantomItemNotExist;
            return outcome;
        }
        if (entry.Count <= 0) {
            outcome.error_code = .ErrRefiningPhantomStackKey;
            return outcome;
        }
        const gop = try seen.getOrPut(alloc.gpa, entry.IncrId);
        if (gop.found_existing) {
            outcome.error_code = .ErrPhantomRefiningDulplicate;
            return outcome;
        }

        const echo = echo_comp.echo_map.get(entry.IncrId) orelse {
            outcome.error_code = .ErrPhantomItemNotExist;
            return outcome;
        };
        if (entry.Count > echo.stackCount()) {
            outcome.error_code = .ErrRefiningPhantomStackKey;
            return outcome;
        }
        if (echo.role_id != null) {
            outcome.error_code = .ErrPhantomEquiped;
            return outcome;
        }
        if (echo.level > 0 or echo.exp > 0) {
            outcome.error_code = .ErrPhantomRefiningDeveloped;
            return outcome;
        }
        const item = assets.tables.phantom_item.getDataById(echo.id) orelse {
            outcome.error_code = .ErrPhantomConfigNotFound;
            return outcome;
        };
        if (item.PhantomType != 1) {
            outcome.error_code = .ErrPhantomNotNormal;
            return outcome;
        }
        const rarity = assets.tables.phantom_rarity.getDataById(item.Rarity) orelse {
            outcome.error_code = .ErrPhantomConfigNotFound;
            return outcome;
        };
        if (rarity.Cost > max_cost) max_cost = rarity.Cost;
        if (item.QualityId > max_quality) max_quality = item.QualityId;
        if (target_set != null and params.PhantomDirectRefiningQuality > 0 and
            item.QualityId != params.PhantomDirectRefiningQuality)
        {
            outcome.error_code = .DirectRefiningQualityErr;
            return outcome;
        }
    }
    if (max_cost <= 0) {
        outcome.error_code = .ErrPhantomConfigNotFound;
        return outcome;
    }

    if (target_set) |set_id| {
        if (!isDirectTarget(assets, set_id) or !hasRefinableItem(assets, set_id, max_cost)) {
            outcome.error_code = .PhantomDirectRefiningFetterNotFound;
            return outcome;
        }
    } else if (!hasAnySet(assets, max_cost)) {
        outcome.error_code = .FetterGroupConfigErr;
        return outcome;
    }

    var applied: std.ArrayList(echo_stack.AddOutcome) = .empty;
    defer applied.deinit(alloc.gpa);
    errdefer rollbackApplied(alloc, fs, echo_comp, applied.items);

    var prng = std.Random.DefaultPrng.init(seed);
    const rng = prng.random();

    const extra_output = target_set == null and rng.uintLessThan(u8, 100) < 10;
    const total_outputs = outputs + @as(usize, if (extra_output) 1 else 0);
    var produced: usize = 0;
    while (produced < total_outputs) : (produced += 1) {
        const set_id = target_set orelse pickSet(assets, max_cost, rng) orelse {
            rollbackApplied(alloc, fs, echo_comp, applied.items);
            outcome.error_code = .FetterGroupConfigErr;
            return outcome;
        };
        const output_quality = if (target_set == null)
            rollRefineQuality(assets, echo_comp, max_quality, rng)
        else
            max_quality;
        const echo = (try buildRefinedEcho(alloc, assets, set_id, max_cost, output_quality, rng)) orelse {
            rollbackApplied(alloc, fs, echo_comp, applied.items);
            outcome.error_code = .FetterGroupConfigErr;
            return outcome;
        };

        const add_outcome = echo_stack.addOrMergeEcho(alloc, fs, echo_comp, echo) catch |err| {
            rollbackApplied(alloc, fs, echo_comp, applied.items);
            if (err == error.PhantomMaxStackCount) {
                outcome.error_code = .ErrPhantomMaxStackCount;
                return outcome;
            }
            return err;
        };
        applied.append(alloc.gpa, add_outcome) catch |err| {
            echo_stack.rollbackAdd(alloc, fs, echo_comp, add_outcome);
            rollbackApplied(alloc, fs, echo_comp, applied.items);
            return err;
        };
        try outcome.added_phantoms.append(alloc.arena, add_outcome.proto);
        const output_entry: pb.AddCountItemInfo = .{
            .Id = add_outcome.proto.Id,
            .Count = 1,
            .IncrId = add_outcome.incr_id,
        };
        if (produced < outputs) {
            try outcome.items.append(alloc.arena, output_entry);
        } else {
            try outcome.extra_items.append(alloc.arena, output_entry);
        }
    }

    for (entries) |entry| {
        const echo = echo_comp.echo_map.get(entry.IncrId) orelse continue;
        var proto = try echo.toProto(entry.IncrId, alloc.arena);
        proto.StackCount = entry.Count;
        try outcome.cost_phantoms.append(alloc.arena, proto);
    }

    var partial_changes: std.ArrayList(PartialChange) = .empty;
    defer partial_changes.deinit(alloc.gpa);
    errdefer rollbackPartialChanges(alloc, fs, echo_comp, partial_changes.items);

    var full_ids: std.ArrayList(i32) = .empty;
    defer full_ids.deinit(alloc.gpa);
    for (entries) |entry| {
        const echo = echo_comp.echo_map.getPtr(entry.IncrId) orelse continue;
        const before = echo.stackCount();
        if (entry.Count >= before) {
            try full_ids.append(alloc.gpa, entry.IncrId);
            continue;
        }
        try partial_changes.append(alloc.gpa, .{ .incr_id = entry.IncrId, .before = before });
        echo.stack_count = before - entry.Count;
        const remaining_proto = echo.toProto(entry.IncrId, alloc.arena) catch |err| {
            echo.stack_count = before;
            return err;
        };
        echo_stack.saveEchoFile(alloc, fs, echo_comp, entry.IncrId, echo.*) catch |err| {
            echo.stack_count = before;
            return err;
        };
        try outcome.added_phantoms.append(alloc.arena, remaining_proto);
    }

    for (full_ids.items) |incr_id| {
        if (echo_comp.echo_map.getPtr(incr_id)) |echo| echo.deinit(alloc.gpa);
        _ = echo_comp.echo_map.orderedRemove(incr_id);
        echo_stack.deleteEchoFile(alloc, fs, echo_comp, incr_id);
        try outcome.removed_phantoms.append(alloc.arena, incr_id);
    }
    echo_stack.clearPresetRefs(alloc, fs, echo_comp, outcome.removed_phantoms.items);

    return outcome;
}

fn rollbackPartialChanges(
    alloc: mem.Alloc,
    fs: *FileSystem,
    echo_comp: *PlayerEchoComponent,
    changes: []const PartialChange,
) void {
    var index: usize = changes.len;
    while (index > 0) {
        index -= 1;
        const change = changes[index];
        if (echo_comp.echo_map.getPtr(change.incr_id)) |echo| {
            echo.stack_count = change.before;
            echo_stack.saveEchoFile(alloc, fs, echo_comp, change.incr_id, echo.*) catch |err| {
                log.err("failed to roll back stack count for echo {d} for player {d}: {t}", .{
                    change.incr_id,
                    echo_comp.player_id,
                    err,
                });
            };
        }
    }
}

fn rollbackApplied(
    alloc: mem.Alloc,
    fs: *FileSystem,
    echo_comp: *PlayerEchoComponent,
    outcomes: []const echo_stack.AddOutcome,
) void {
    var index: usize = outcomes.len;
    while (index > 0) {
        index -= 1;
        echo_stack.rollbackAdd(alloc, fs, echo_comp, outcomes[index]);
    }
}

fn isDirectTarget(assets: *const Assets, set_id: i32) bool {
    for (assets.tables.phantom_direct_refining.items) |row| {
        if (row.FetterGroup == set_id) return true;
    }
    return false;
}

fn hasAnySet(assets: *const Assets, cost: i32) bool {
    for (assets.tables.refine_recommend.items) |row| {
        if (row.Cost == cost and row.FetterArray.len != 0) return true;
    }
    return false;
}

fn hasRefinableItem(assets: *const Assets, set_id: i32, cost: i32) bool {
    for (assets.tables.phantom_item.items) |item| {
        if (refinablePhantomItem(assets, item, set_id, cost)) return true;
    }
    return false;
}

fn propertyPool(assets: *const Assets, cost: i32, set_id: i32) []const i32 {
    for (assets.tables.refine_recommend.items) |row| {
        if (row.Cost != cost) continue;
        if (std.mem.indexOfScalar(i32, row.FetterArray, set_id) == null) continue;
        if (row.PropertyArray.len == 0) continue;
        return row.PropertyArray;
    }
    return &.{};
}

fn pickSet(assets: *const Assets, cost: i32, rng: std.Random) ?i32 {
    var count: usize = 0;
    var chosen: i32 = 0;
    for (assets.tables.refine_recommend.items) |row| {
        if (row.Cost != cost) continue;
        for (row.FetterArray) |set_id| {
            count += 1;
            if (rng.uintLessThan(usize, count) == 0) chosen = set_id;
        }
    }
    return if (count == 0) null else chosen;
}

fn buildRefinedEcho(
    alloc: mem.Alloc,
    assets: *const Assets,
    set_id: i32,
    cost: i32,
    quality: i32,
    rng: std.Random,
) !?EchoInfo {
    const item = pickPhantomItem(assets, set_id, cost, quality, rng) orelse return null;
    const property_pool = propertyPool(assets, cost, set_id);

    var echo: EchoInfo = .{
        .id = item.ItemId,
        .fetter_group_id = set_id,
    };
    if (pickMainPropGroup(assets, item.MainProp.RandGroupId, property_pool, rng)) |prop_group| {
        echo.main_prop = try EchoInfo.buildMainPropsFromGroup(alloc.gpa, assets, prop_group, 0);
    }
    if (echo.main_prop.len == 0) {
        var fallback = try EchoInfo.buildRandomEcho(alloc.gpa, assets, item, rng.int(u64));
        fallback.fetter_group_id = set_id;
        return fallback;
    }
    return echo;
}

fn pickPhantomItem(
    assets: *const Assets,
    set_id: i32,
    cost: i32,
    quality: i32,
    rng: std.Random,
) ?Assets.DataTables.PhantomItem {
    if (pickPhantomItemExact(assets, set_id, cost, quality, rng)) |item| return item;
    return pickPhantomItemAnyQuality(assets, set_id, cost, rng);
}

fn pickPhantomItemExact(
    assets: *const Assets,
    set_id: i32,
    cost: i32,
    quality: i32,
    rng: std.Random,
) ?Assets.DataTables.PhantomItem {
    var count: usize = 0;
    var chosen: ?Assets.DataTables.PhantomItem = null;
    for (assets.tables.phantom_item.items) |item| {
        if (item.QualityId != quality) continue;
        if (!refinablePhantomItem(assets, item, set_id, cost)) continue;
        count += 1;
        if (rng.uintLessThan(usize, count) == 0) chosen = item;
    }
    return chosen;
}

fn pickPhantomItemAnyQuality(
    assets: *const Assets,
    set_id: i32,
    cost: i32,
    rng: std.Random,
) ?Assets.DataTables.PhantomItem {
    var count: usize = 0;
    var chosen: ?Assets.DataTables.PhantomItem = null;
    for (assets.tables.phantom_item.items) |item| {
        if (!refinablePhantomItem(assets, item, set_id, cost)) continue;
        count += 1;
        if (rng.uintLessThan(usize, count) == 0) chosen = item;
    }
    return chosen;
}

fn refinablePhantomItem(
    assets: *const Assets,
    item: Assets.DataTables.PhantomItem,
    set_id: i32,
    cost: i32,
) bool {
    if (item.PhantomType != 1) return false;
    if (item.ParentMonsterId != 0 or !item.ShowInBag or !item.Destructible) return false;
    if (std.mem.indexOfScalar(i32, item.FetterGroup, set_id) == null) return false;
    const rarity = assets.tables.phantom_rarity.getDataById(item.Rarity) orelse return false;
    return rarity.Cost == cost;
}

fn rollRefineQuality(
    assets: *const Assets,
    echo_comp: *const PlayerEchoComponent,
    fallback: i32,
    rng: std.Random,
) i32 {
    const level = if (echo_comp.calabash_info.level > 0) echo_comp.calabash_info.level else 0;
    const row = assets.tables.calabash_level.getDataById(level) orelse return fallback;
    var total: u64 = 0;
    var weight_iterator = row.QualityDropWeight.map.iterator();
    while (weight_iterator.next()) |entry| {
        if (entry.key_ptr.* <= 0 or entry.value_ptr.* <= 0) continue;
        total += @intCast(entry.value_ptr.*);
    }
    if (total == 0) return fallback;
    var pick = rng.uintLessThan(u64, total);
    weight_iterator = row.QualityDropWeight.map.iterator();
    while (weight_iterator.next()) |entry| {
        if (entry.key_ptr.* <= 0 or entry.value_ptr.* <= 0) continue;
        const weight: u64 = @intCast(entry.value_ptr.*);
        if (pick < weight) return entry.key_ptr.*;
        pick -= weight;
    }
    return fallback;
}

fn pickMainPropGroup(
    assets: *const Assets,
    rand_group_id: i32,
    wanted_props: []const i32,
    rng: std.Random,
) ?[]const i32 {
    _ = wanted_props;
    var count: usize = 0;
    var chosen: ?[]const i32 = null;
    for (assets.tables.phantom_main_property.items) |entry| {
        if (entry.RandGroupId != rand_group_id) continue;
        count += 1;
        if (rng.uintLessThan(usize, count) == 0) chosen = entry.PropGroup;
    }
    return chosen;
}

fn pushPhantomChanges(
    conn: *Connection,
    alloc: mem.Alloc,
    io: std.Io,
    added: std.ArrayList(pb.PhantomItem),
    removed: std.ArrayList(i32),
) !void {
    if (added.items.len != 0) {
        try conn.push(alloc.gpa, io, pb.PhantomItemAddNotify{ .PhantomItemList = added });
    }
    if (removed.items.len != 0) {
        try conn.push(alloc.gpa, io, pb.PhantomItemRemoveNotify{ .PhantomItemIncrIdList = removed });
    }
}

fn randomSeed(fs: *FileSystem) u64 {
    var seed_bytes: [8]u8 = undefined;
    std.Io.random(fs.io, &seed_bytes);
    return std.mem.readInt(u64, &seed_bytes, .little);
}
