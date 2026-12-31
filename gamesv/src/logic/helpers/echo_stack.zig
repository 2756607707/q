const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const mem = @import("../../mem.zig");
const Assets = @import("../../data/Assets.zig");
const PlayerEchoComponent = @import("../component/player/PlayerEchoComponent.zig");
const EchoInfo = @import("../../fs/EchoInfo.zig");
const special_item_incr = @import("../../fs/special_item_incr.zig");
const comp_util = @import("../component/comp_util.zig");

const FileSystem = common.FileSystem;
const log = std.log.scoped(.echo_stack);

pub const AddOutcome = struct {
    incr_id: i32,
    proto: pb.PhantomItem,
    merged: bool,
    prev_stack_count: i32 = 0,
};

pub const SplitOutcome = struct {
    split: pb.PhantomStackSplitInfo,
    merge: ?pb.PhantomStackMergeInfo = null,
    remainder_incr_id: i32 = 0,
};

pub fn stackable(item: EchoInfo) bool {
    return item.level == 0 and item.exp == 0 and item.role_id == null and item.equipped_pos < 0;
}

pub fn canStack(item: EchoInfo) bool {
    return stackable(item) and item.stackCount() >= 1;
}

pub fn sameSpec(a: EchoInfo, b: EchoInfo) bool {
    if (a.id != b.id or a.func_value != b.func_value or a.level != b.level or a.exp != b.exp) return false;
    if (a.fetter_group_id != b.fetter_group_id or a.skin_id != b.skin_id) return false;
    if (!propsEqual(a.main_prop, b.main_prop)) return false;
    if (!propsEqual(a.sub_prop, b.sub_prop)) return false;
    if (!propsEqual(a.unack_sub_prop, b.unack_sub_prop)) return false;
    if (!intsEqual(a.lock_prop_index, b.lock_prop_index)) return false;
    return true;
}

fn propsEqual(a: []const EchoInfo.Prop, b: []const EchoInfo.Prop) bool {
    if (a.len != b.len) return false;
    for (a, b) |left, right| {
        if (left.id != right.id or left.value != right.value) return false;
    }
    return true;
}

fn intsEqual(a: []const i32, b: []const i32) bool {
    if (a.len != b.len) return false;
    for (a, b) |left, right| {
        if (left != right) return false;
    }
    return true;
}

fn isExcluded(incr_id: i32, exclude_ids: []const i32) bool {
    for (exclude_ids) |excluded| {
        if (excluded == incr_id) return true;
    }
    return false;
}

fn findMergeTarget(
    echo_comp: *PlayerEchoComponent,
    source_id: i32,
    spec: EchoInfo,
    exclude_ids: []const i32,
) ?i32 {
    var best: i32 = 0;
    var iterator = echo_comp.echo_map.iterator();
    while (iterator.next()) |kv| {
        const incr_id = kv.key_ptr.*;
        if (incr_id <= 0 or incr_id == source_id) continue;
        if (isExcluded(incr_id, exclude_ids)) continue;
        const candidate = kv.value_ptr.*;
        if (!canStack(candidate)) continue;
        if (!sameSpec(candidate, spec)) continue;
        if (best == 0 or incr_id < best) best = incr_id;
    }
    return if (best == 0) null else best;
}

pub fn saveEchoFile(
    alloc: mem.Alloc,
    fs: *FileSystem,
    echo_comp: *PlayerEchoComponent,
    incr_id: i32,
    echo: EchoInfo,
) !void {
    if (echo_comp.stage != null) return;
    const path = try std.fmt.allocPrint(alloc.arena, "player/{d}/{s}/{d}", .{
        echo_comp.player_id,
        EchoInfo.data_dir,
        incr_id,
    });
    try comp_util.saveStruct(fs, echo, path, alloc.arena);
}

pub fn deleteEchoFile(alloc: mem.Alloc, fs: *FileSystem, echo_comp: *PlayerEchoComponent, incr_id: i32) void {
    if (echo_comp.stage != null) return;
    const player_id = echo_comp.player_id;
    const path = std.fmt.allocPrint(alloc.arena, "player/{d}/{s}/{d}", .{
        player_id,
        EchoInfo.data_dir,
        incr_id,
    }) catch return;
    fs.deleteFile(path) catch |err| {
        log.warn("failed to delete echo {d} for player {d}: {t}", .{ incr_id, player_id, err });
        const tombstone = std.fmt.allocPrint(alloc.arena, "{s}.deleted", .{path}) catch return;
        fs.root_dir.rename(path, fs.root_dir, tombstone, fs.io) catch |rename_err| {
            log.err("failed to tombstone echo {d} for player {d}: {t}", .{ incr_id, player_id, rename_err });
        };
    };
}

fn allocateIncrId(alloc: mem.Alloc, fs: *FileSystem, echo_comp: *PlayerEchoComponent) !i32 {
    if (echo_comp.stage) |stage| return stage.allocateNextId();
    return special_item_incr.next(alloc.gpa, fs, echo_comp.player_id);
}

pub fn removeEchoEntry(
    alloc: mem.Alloc,
    fs: *FileSystem,
    echo_comp: *PlayerEchoComponent,
    incr_id: i32,
) void {
    if (echo_comp.echo_map.getPtr(incr_id)) |stored| stored.deinit(alloc.gpa);
    _ = echo_comp.echo_map.orderedRemove(incr_id);
    deleteEchoFile(alloc, fs, echo_comp, incr_id);
}

/// Takes ownership of `echo`, including on failure.
pub fn addOrMergeEcho(
    alloc: mem.Alloc,
    fs: *FileSystem,
    echo_comp: *PlayerEchoComponent,
    echo: EchoInfo,
) !AddOutcome {
    const gpa = alloc.gpa;
    var item = echo;
    var owned = true;
    errdefer if (owned) item.deinit(gpa);

    if (canStack(item)) {
        if (findMergeTarget(echo_comp, 0, item, &.{})) |target_id| {
            const target = echo_comp.echo_map.getPtr(target_id).?;
            const before = target.stackCount();
            const added = item.stackCount();
            const new_count = std.math.add(i32, before, added) catch return error.PhantomMaxStackCount;
            target.stack_count = new_count;
            const proto = target.toProto(target_id, alloc.arena) catch |err| {
                target.stack_count = before;
                return err;
            };
            saveEchoFile(alloc, fs, echo_comp, target_id, target.*) catch |err| {
                target.stack_count = before;
                return err;
            };
            item.deinit(gpa);
            owned = false;
            return .{
                .incr_id = target_id,
                .proto = proto,
                .merged = true,
                .prev_stack_count = before,
            };
        }
    }

    item.stack_count = item.stackCount();
    const incr_id = try allocateIncrId(alloc, fs, echo_comp);
    const proto = try item.toProto(incr_id, alloc.arena);
    saveEchoFile(alloc, fs, echo_comp, incr_id, item) catch |err| {
        deleteEchoFile(alloc, fs, echo_comp, incr_id);
        return err;
    };
    echo_comp.echo_map.put(gpa, incr_id, item) catch |err| {
        deleteEchoFile(alloc, fs, echo_comp, incr_id);
        return err;
    };
    owned = false;
    return .{
        .incr_id = incr_id,
        .proto = proto,
        .merged = false,
    };
}

pub fn rollbackAdd(
    alloc: mem.Alloc,
    fs: *FileSystem,
    echo_comp: *PlayerEchoComponent,
    outcome: AddOutcome,
) void {
    if (outcome.merged) {
        const target = echo_comp.echo_map.getPtr(outcome.incr_id) orelse return;
        target.stack_count = if (outcome.prev_stack_count > 0) outcome.prev_stack_count else 1;
        saveEchoFile(alloc, fs, echo_comp, outcome.incr_id, target.*) catch |err| {
            log.err("failed to roll back merged echo stack {d} for player {d}: {t}", .{
                outcome.incr_id,
                echo_comp.player_id,
                err,
            });
        };
        return;
    }
    removeEchoEntry(alloc, fs, echo_comp, outcome.incr_id);
}

/// Splits `keep_count` units off a stack and keeps the original IncrId on the
/// operated units. The remainder either becomes a new IncrId or, when
/// `allow_merge` is set, is merged into an existing matching stack and
/// reported through `merge`.
pub fn splitForOperation(
    alloc: mem.Alloc,
    fs: *FileSystem,
    echo_comp: *PlayerEchoComponent,
    source_id: i32,
    keep_count: i32,
    allow_merge: bool,
    exclude_merge_ids: []const i32,
) !?SplitOutcome {
    const gpa = alloc.gpa;
    const source_initial = echo_comp.echo_map.getPtr(source_id) orelse return null;
    const before = source_initial.stackCount();
    if (keep_count == before) return null;
    if (keep_count <= 0 or keep_count > before) return error.InvalidSplitCount;
    const remainder_count = before - keep_count;

    var remainder = try source_initial.clone(gpa);
    var remainder_owned = true;
    errdefer if (remainder_owned) remainder.deinit(gpa);
    remainder.stack_count = remainder_count;
    remainder.role_id = null;
    remainder.equipped_pos = -1;

    var merge_target_id: i32 = 0;
    if (allow_merge) {
        if (findMergeTarget(echo_comp, source_id, remainder, exclude_merge_ids)) |target_id| {
            const target_count = echo_comp.echo_map.get(target_id).?.stackCount();
            if (std.math.add(i32, target_count, remainder_count)) |_| {
                merge_target_id = target_id;
            } else |_| {}
        }
    }

    if (merge_target_id != 0) {
        const temp_remainder_id = try allocateIncrId(alloc, fs, echo_comp);
        const remainder_proto = try remainder.toProto(temp_remainder_id, alloc.arena);
        const source = echo_comp.echo_map.getPtr(source_id).?;
        const target = echo_comp.echo_map.getPtr(merge_target_id).?;
        const target_before = target.stackCount();
        const target_after = std.math.add(i32, target_before, remainder_count) catch return error.PhantomMaxStackCount;

        source.stack_count = keep_count;
        const operate_proto = source.toProto(source_id, alloc.arena) catch |err| {
            source.stack_count = before;
            return err;
        };
        target.stack_count = target_after;
        const rep_proto = target.toProto(merge_target_id, alloc.arena) catch |err| {
            source.stack_count = before;
            target.stack_count = target_before;
            return err;
        };
        saveEchoFile(alloc, fs, echo_comp, source_id, source.*) catch |err| {
            source.stack_count = before;
            target.stack_count = target_before;
            return err;
        };
        saveEchoFile(alloc, fs, echo_comp, merge_target_id, target.*) catch |err| {
            source.stack_count = before;
            target.stack_count = target_before;
            saveEchoFile(alloc, fs, echo_comp, source_id, source.*) catch {};
            return err;
        };
        remainder.deinit(gpa);
        remainder_owned = false;
        return .{
            .split = .{
                .OperateItem = operate_proto,
                .OperateBeforeCount = before,
                .RemainderItem = remainder_proto,
            },
            .merge = .{
                .MergedIncrId = temp_remainder_id,
                .RepresentativeItem = rep_proto,
            },
            .remainder_incr_id = 0,
        };
    }

    const remainder_id = try allocateIncrId(alloc, fs, echo_comp);
    const remainder_proto = try remainder.toProto(remainder_id, alloc.arena);
    saveEchoFile(alloc, fs, echo_comp, remainder_id, remainder) catch |err| {
        deleteEchoFile(alloc, fs, echo_comp, remainder_id);
        return err;
    };
    echo_comp.echo_map.put(gpa, remainder_id, remainder) catch |err| {
        deleteEchoFile(alloc, fs, echo_comp, remainder_id);
        return err;
    };
    remainder_owned = false;

    const source = echo_comp.echo_map.getPtr(source_id) orelse {
        removeEchoEntry(alloc, fs, echo_comp, remainder_id);
        return error.EchoSourceMissing;
    };
    source.stack_count = keep_count;
    const operate_proto = source.toProto(source_id, alloc.arena) catch |err| {
        source.stack_count = before;
        removeEchoEntry(alloc, fs, echo_comp, remainder_id);
        return err;
    };
    saveEchoFile(alloc, fs, echo_comp, source_id, source.*) catch |err| {
        source.stack_count = before;
        removeEchoEntry(alloc, fs, echo_comp, remainder_id);
        return err;
    };
    return .{
        .split = .{
            .OperateItem = operate_proto,
            .OperateBeforeCount = before,
            .RemainderItem = remainder_proto,
        },
        .merge = null,
        .remainder_incr_id = remainder_id,
    };
}

/// Merges an unequipped bag stack into another matching bag stack, removes the
/// source entry and re-points preset references to the representative stack.
pub fn tryMergeIntoBagStack(
    alloc: mem.Alloc,
    fs: *FileSystem,
    echo_comp: *PlayerEchoComponent,
    source_id: i32,
) !?pb.PhantomStackMergeInfo {
    const gpa = alloc.gpa;
    const source = echo_comp.echo_map.get(source_id) orelse return null;
    if (!canStack(source)) return null;
    const target_id = findMergeTarget(echo_comp, source_id, source, &.{}) orelse return null;
    const source_count = source.stackCount();
    const target = echo_comp.echo_map.getPtr(target_id).?;
    const target_before = target.stackCount();
    const target_after = std.math.add(i32, target_before, source_count) catch return null;

    target.stack_count = target_after;
    const rep_proto = target.toProto(target_id, alloc.arena) catch |err| {
        target.stack_count = target_before;
        return err;
    };
    saveEchoFile(alloc, fs, echo_comp, target_id, target.*) catch |err| {
        target.stack_count = target_before;
        return err;
    };

    if (echo_comp.echo_map.getPtr(source_id)) |stored| stored.deinit(gpa);
    _ = echo_comp.echo_map.orderedRemove(source_id);
    deleteEchoFile(alloc, fs, echo_comp, source_id);
    replacePresetRefs(alloc, fs, echo_comp, source_id, target_id);
    return .{
        .MergedIncrId = source_id,
        .RepresentativeItem = rep_proto,
    };
}

pub fn replacePresetRefs(
    alloc: mem.Alloc,
    fs: *FileSystem,
    echo_comp: *PlayerEchoComponent,
    old_id: i32,
    new_id: i32,
) void {
    var changed = false;
    for (echo_comp.preset_info.groups) |*group| {
        for (&group.slots) |*slot| {
            if (slot.* == old_id) {
                slot.* = new_id;
                changed = true;
            }
        }
    }
    if (!changed or echo_comp.stage != null) return;
    PlayerEchoComponent.savePresets(alloc.gpa, fs, echo_comp.player_id, echo_comp.preset_info) catch |err| {
        log.err("failed to update echo presets after stack merge for player {d}: {t}", .{ echo_comp.player_id, err });
    };
}

pub fn clearPresetRefs(
    alloc: mem.Alloc,
    fs: *FileSystem,
    echo_comp: *PlayerEchoComponent,
    removed_ids: []const i32,
) void {
    if (removed_ids.len == 0) return;
    var changed = false;
    for (echo_comp.preset_info.groups) |*group| {
        for (&group.slots) |*slot| {
            if (slot.* == 0) continue;
            for (removed_ids) |removed_id| {
                if (slot.* == removed_id) {
                    slot.* = 0;
                    changed = true;
                    break;
                }
            }
        }
    }
    if (!changed or echo_comp.stage != null) return;
    PlayerEchoComponent.savePresets(alloc.gpa, fs, echo_comp.player_id, echo_comp.preset_info) catch |err| {
        log.err("failed to clear echo presets after stack removal for player {d}: {t}", .{ echo_comp.player_id, err });
    };
}

pub fn phantomExpReturnRatio(assets: *const Assets) i64 {
    const raw = assets.tables.common_params.PhantomExpReturnRatio;
    switch (raw) {
        .string => |value| {
            if (std.fmt.parseInt(i64, value, 10)) |ratio| {
                if (ratio >= 0) return ratio;
            } else |_| {}
        },
        .integer => |ratio| {
            if (ratio >= 0) return ratio;
        },
        .float => |ratio| {
            if (ratio >= 0 and ratio <= 1000000000.0) return @intFromFloat(ratio);
        },
        .number_string => |value| {
            if (std.fmt.parseInt(i64, value, 10)) |ratio| {
                if (ratio >= 0) return ratio;
            } else |_| {}
        },
        else => {},
    }
    return 750;
}

pub fn phantomEatExp(assets: *const Assets, echo: EchoInfo) i64 {
    const config = assets.tables.phantom_item.getDataById(echo.id) orelse return 0;
    var full_exp: i64 = @as(i64, @max(echo.exp, 0));
    if (echo.level > 0) {
        var level: i32 = 1;
        while (level <= echo.level) : (level += 1) {
            for (assets.tables.phantom_level.items) |entry| {
                if (entry.GroupId == config.LevelUpGroupId and entry.Level == level) {
                    full_exp += @as(i64, @max(entry.Exp, 0));
                    break;
                }
            }
        }
    }
    if (full_exp <= 0) return 0;
    const ratio = phantomExpReturnRatio(assets);
    return @divTrunc(full_exp * ratio, 1000);
}
