const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const mem = @import("../../mem.zig");
const Transaction = @import("../handlers.zig").Transaction;
const PlayerTouchUiEditComponent = @import("../../logic/component/player/PlayerTouchUiEditComponent.zig");
const TouchUiEditInfo = @import("../../fs/TouchUiEditInfo.zig");

const FileSystem = common.FileSystem;
const log = std.log.scoped(.touch_ui_edit_handler);

const max_items: usize = 1024;
const max_scale: f32 = 100.0;
const max_offset: f32 = 100000.0;
const max_hierarchy_index: i32 = 10000;

pub fn onTouchUiEditSaveRequest(
    txn: *Transaction(pb.TouchUiEditSaveRequest),
    touch_comp: *PlayerTouchUiEditComponent,
    fs: *FileSystem,
    alloc: mem.Alloc,
    io: std.Io,
) !void {
    const incoming = txn.message.Items.items;
    if (!validateIncoming(incoming)) {
        txn.respond(.{ .ErrorCode = .RequestParamError });
        return;
    }

    const stored = touch_comp.info.items;
    if (stored.len > max_items) {
        log.err("stored touch ui layout is invalid for {d}: {} items", .{ touch_comp.player_id, stored.len });
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    }

    var merged: std.ArrayList(TouchUiEditInfo.Item) = .empty;
    try merged.ensureTotalCapacity(alloc.arena, stored.len + incoming.len);
    for (stored) |item| merged.appendAssumeCapacity(item);
    for (incoming) |src| {
        const item = TouchUiEditInfo.Item.fromPb(src);
        if (TouchUiEditInfo.findItemIndex(merged.items, item.storage_id)) |index| {
            merged.items[index] = item;
        } else {
            merged.appendAssumeCapacity(item);
        }
    }

    if (merged.items.len > max_items) {
        txn.respond(.{ .ErrorCode = .RequestParamError });
        return;
    }

    var next = touch_comp.info;
    next.items = merged.items;
    touch_comp.applyInfo(fs, alloc.gpa, alloc.arena, next) catch |err| {
        log.err("failed to save touch ui layout for {d}: {t}", .{ touch_comp.player_id, err });
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };

    const notify_items = TouchUiEditInfo.toPbItems(touch_comp.info, alloc.arena) catch |err| {
        log.err("failed to build touch ui layout notify for {d}: {t}", .{ touch_comp.player_id, err });
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };

    txn.respond(.{ .ErrorCode = .Success });
    txn.conn.push(alloc.gpa, io, pb.TouchUiEditUpdateNotify{
        .Items = notify_items,
    }) catch |err| {
        log.err("failed to push touch ui layout for {d}: {t}", .{ touch_comp.player_id, err });
    };
}

fn validateIncoming(items: []const pb.TouchUiEditItem) bool {
    if (items.len > max_items) return false;
    for (items, 0..) |src, index| {
        if (src.StorageId <= 0) return false;
        for (items[0..index]) |prev| {
            if (prev.StorageId == src.StorageId) return false;
        }
        if (!std.math.isFinite(src.Scale) or src.Scale <= 0 or src.Scale > max_scale) return false;
        if (!std.math.isFinite(src.Alpha) or src.Alpha < 0 or src.Alpha > 1) return false;
        if (!std.math.isFinite(src.OffsetX) or !std.math.isFinite(src.OffsetY)) return false;
        if (src.OffsetX < -max_offset or src.OffsetX > max_offset) return false;
        if (src.OffsetY < -max_offset or src.OffsetY > max_offset) return false;
        if (src.HierarchyIndex < 0 or src.HierarchyIndex > max_hierarchy_index) return false;
    }
    return true;
}
