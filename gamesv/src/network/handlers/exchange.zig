const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const mem = @import("../../mem.zig");
const Transaction = @import("../handlers.zig").Transaction;
const Assets = @import("../../data/Assets.zig");
const PlayerItemExchangeComponent = @import("../../logic/component/player/PlayerItemExchangeComponent.zig");
const PlayerDungeonComponent = @import("../../logic/component/player/PlayerDungeonComponent.zig");
const DungeonInfo = @import("../../fs/DungeonInfo.zig");
const ItemExchangeInfo = @import("../../fs/ItemExchangeInfo.zig");
const file_util = @import("../../fs/file_util.zig");
const DailyResetScheduler = @import("../../logic/schedulers/DailyResetScheduler.zig");
const log_capture = @import("../../log_capture.zig");

const FileSystem = common.FileSystem;
const log = std.log.scoped(.exchange_handler);

fn nowSeconds(io: std.Io) i64 {
    return (std.Io.Clock.real).now(io).toSeconds();
}

pub fn onItemExchangeInfoRequest(
    txn: *Transaction(pb.ItemExchangeInfoRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    item_exchange_comp: *PlayerItemExchangeComponent,
) !void {
    const day = DailyResetScheduler.dayIndex(nowSeconds(io));
    if (item_exchange_comp.info.last_day != day) {
        if (alloc.gpa.dupe(ItemExchangeInfo.Entry, item_exchange_comp.info.entries)) |new_entries| {
            var next = item_exchange_comp.info;
            next.entries = new_entries;
            _ = next.ensureDay(day);
            const path = try std.fmt.allocPrint(alloc.arena, "player/{d}/{s}", .{
                item_exchange_comp.player_id,
                ItemExchangeInfo.data_path,
            });
            const serialized = try file_util.serializeZon(alloc.arena, next);
            fs.writeFile(path, serialized) catch |err| {
                log_capture.err(.exchange_handler, "failed to save item exchange daily state: {t}", .{err});
                alloc.gpa.free(new_entries);
                try respondItemExchangeInfo(txn, alloc, assets, item_exchange_comp);
                return;
            };
            const old_entries = item_exchange_comp.info.entries;
            item_exchange_comp.info = next;
            if (old_entries.len != 0) alloc.gpa.free(old_entries);
        } else |err| {
            log_capture.err(.exchange_handler, "failed to allocate item exchange daily state: {t}", .{err});
        }
    }
    try respondItemExchangeInfo(txn, alloc, assets, item_exchange_comp);
}

fn respondItemExchangeInfo(
    txn: *Transaction(pb.ItemExchangeInfoRequest),
    alloc: mem.Alloc,
    assets: *const Assets,
    item_exchange_comp: *PlayerItemExchangeComponent,
) !void {

    var infos: std.ArrayList(pb.ItemExchangeInfo) = .empty;
    var seen: std.ArrayList(i32) = .empty;
    for (assets.tables.item_exchange_content.items) |row| {
        if (row.ItemId <= 0) continue;
        var already = false;
        for (seen.items) |id| {
            if (id == row.ItemId) {
                already = true;
                break;
            }
        }
        if (already) continue;
        try seen.append(alloc.arena, row.ItemId);

        const entry = item_exchange_comp.info.get(row.ItemId);
        try infos.append(alloc.arena, .{
            .ItemId = row.ItemId,
            .TodayTimes = entry.today_count,
            .TotalTimes = entry.total_count,
            .DailyLimit = 0,
            .TotalLimit = 0,
        });
    }

    txn.respond(.{ .ItemExchangeInfos = infos });
}

fn cycleForResetTime(reset_time_id: i32, now: i64) i64 {
    return switch (reset_time_id) {
        2 => DailyResetScheduler.weekIndex(now),
        else => DailyResetScheduler.dayIndex(now),
    };
}

fn enterResetCycle(row: Assets.DataTables.InstanceEnterControl, now: i64) i64 {
    if (row.EnterCountConsumeType == 2) return DailyResetScheduler.dayIndex(now);
    return 0;
}

fn enterEffectiveCount(info: *const DungeonInfo, assets: *const Assets, control_id: i32, now: i64) i32 {
    const count = DungeonInfo.getCount(info.enter_counts, control_id);
    const row = assets.tables.instance_enter_control.getDataById(control_id) orelse return count;
    const current = enterResetCycle(row, now);
    if (current == 0) return count;
    const cycle = DungeonInfo.getCycle(info.enter_cycles, control_id);
    if (cycle != 0 and cycle != current) return 0;
    return count;
}

fn refreshCycles(info: *DungeonInfo, gpa: std.mem.Allocator, assets: *const Assets, now: i64) !bool {
    var changed = false;
    const week = DailyResetScheduler.weekIndex(now);

    var i: usize = 0;
    while (i < info.reward_cycles.len) : (i += 1) {
        const entry = info.reward_cycles[i];
        if (entry.value == week) continue;
        try DungeonInfo.setCount(&info.reward_counts, gpa, entry.key, 0);
        info.reward_cycles[i].value = week;
        changed = true;
    }

    i = 0;
    while (i < info.shared_cycles.len) : (i += 1) {
        const key = info.shared_cycles[i].key;
        const row = assets.tables.exchange_shared.getDataById(key) orelse continue;
        const current = cycleForResetTime(row.ResetTimeId, now);
        if (info.shared_cycles[i].value == current) continue;
        try DungeonInfo.setCount(&info.shared_counts, gpa, key, 0);
        info.shared_cycles[i].value = current;
        changed = true;
    }

    i = 0;
    while (i < info.enter_cycles.len) : (i += 1) {
        const key = info.enter_cycles[i].key;
        const row = assets.tables.instance_enter_control.getDataById(key) orelse continue;
        const current = enterResetCycle(row, now);
        if (current == 0) continue;
        if (info.enter_cycles[i].value == current) continue;
        try DungeonInfo.setCount(&info.enter_counts, gpa, key, 0);
        info.enter_cycles[i].value = current;
        changed = true;
    }

    return changed;
}

fn cloneDungeonInfo(gpa: std.mem.Allocator, src: *const DungeonInfo) !DungeonInfo {
    var out: DungeonInfo = src.*;
    out.reward_counts = &.{};
    out.reward_cycles = &.{};
    out.shared_counts = &.{};
    out.shared_cycles = &.{};
    out.enter_counts = &.{};
    out.enter_cycles = &.{};
    out.finish_counts = &.{};
    out.finish_runs = &.{};
    out.node_states = &.{};
    errdefer std.zon.parse.free(gpa, out);
    if (src.reward_counts.len != 0) out.reward_counts = try gpa.dupe(DungeonInfo.CountEntry, src.reward_counts);
    if (src.reward_cycles.len != 0) out.reward_cycles = try gpa.dupe(DungeonInfo.CycleEntry, src.reward_cycles);
    if (src.shared_counts.len != 0) out.shared_counts = try gpa.dupe(DungeonInfo.CountEntry, src.shared_counts);
    if (src.shared_cycles.len != 0) out.shared_cycles = try gpa.dupe(DungeonInfo.CycleEntry, src.shared_cycles);
    if (src.enter_counts.len != 0) out.enter_counts = try gpa.dupe(DungeonInfo.CountEntry, src.enter_counts);
    if (src.enter_cycles.len != 0) out.enter_cycles = try gpa.dupe(DungeonInfo.CycleEntry, src.enter_cycles);
    if (src.finish_counts.len != 0) out.finish_counts = try gpa.dupe(DungeonInfo.CountEntry, src.finish_counts);
    if (src.finish_runs.len != 0) out.finish_runs = try gpa.dupe(DungeonInfo.CycleEntry, src.finish_runs);
    if (src.node_states.len != 0) out.node_states = try gpa.dupe(DungeonInfo.NodeStateEntry, src.node_states);
    return out;
}

pub fn onExchangeRewardRequest(
    txn: *Transaction(pb.ExchangeRewardRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    dungeon_comp: *PlayerDungeonComponent,
) !void {
    const now = nowSeconds(io);
    if (cloneDungeonInfo(alloc.gpa, &dungeon_comp.info)) |candidate| {
        var staged = candidate;
        var committed = false;
        defer if (!committed) std.zon.parse.free(alloc.gpa, staged);
        const changed = refreshCycles(&staged, alloc.gpa, assets, now) catch |err| blk: {
            log_capture.err(.exchange_handler, "exchange reward cycle refresh failed: {t}", .{err});
            break :blk false;
        };
        if (changed) {
            const path = try std.fmt.allocPrint(alloc.arena, "player/{d}/{s}", .{
                dungeon_comp.player_id,
                DungeonInfo.data_path,
            });
            const serialized = try file_util.serializeZon(alloc.arena, staged);
            var saved = true;
            fs.writeFile(path, serialized) catch |err| {
                log_capture.err(.exchange_handler, "exchange reward save failed: {t}", .{err});
                saved = false;
            };
            if (saved) {
                const old = dungeon_comp.info;
                dungeon_comp.info = staged;
                committed = true;
                std.zon.parse.free(alloc.gpa, old);
            }
        }
    } else |err| {
        log_capture.err(.exchange_handler, "failed to allocate exchange reward cycle state: {t}", .{err});
    }

    var reward_entries: std.ArrayList(pb.MapEntry(i32, i32)) = .empty;
    for (dungeon_comp.info.reward_counts) |entry| {
        if (entry.value == 0) continue;
        try reward_entries.append(alloc.arena, .{ .key = entry.key, .value = entry.value });
    }
    var share_entries: std.ArrayList(pb.MapEntry(i32, i32)) = .empty;
    for (dungeon_comp.info.shared_counts) |entry| {
        if (entry.value == 0) continue;
        try share_entries.append(alloc.arena, .{ .key = entry.key, .value = entry.value });
    }

    txn.respond(.{
        .ExchangeShareData = share_entries,
        .ExchangeRewardData = reward_entries,
    });

    var enter_infos: std.ArrayList(pb.InstEnterInfoPb) = .empty;
    try enter_infos.ensureTotalCapacity(alloc.arena, assets.tables.instance_enter_control.items.len);
    for (assets.tables.instance_enter_control.items) |row| {
        enter_infos.appendAssumeCapacity(.{
            .Id = row.Id,
            .ChallengedTimes = enterEffectiveCount(&dungeon_comp.info, assets, row.Id, now),
        });
    }
    txn.conn.push(alloc.gpa, io, pb.InstDataNotify{ .EnterInfos = enter_infos }) catch |err| {
        log.err("failed to push inst data notify: {t}", .{err});
    };
}
