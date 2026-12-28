const std = @import("std");
const pb = @import("proto").pb;
const mem = @import("../../mem.zig");
const EventQueue = @import("../EventQueue.zig");
const Connection = @import("../../network/Connection.zig");
const PlayerTouchUiEditComponent = @import("../component/player/PlayerTouchUiEditComponent.zig");
const TouchUiEditInfo = @import("../../fs/TouchUiEditInfo.zig");

const log = std.log.scoped(.touch_ui_edit);

pub fn pushTouchUiEdit(
    _: EventQueue.Dequeue(.push_data),
    conn: *Connection,
    touch_comp: *const PlayerTouchUiEditComponent,
    alloc: mem.Alloc,
    io: std.Io,
) !void {
    if (touch_comp.info.items.len == 0) return;

    const items = TouchUiEditInfo.toPbItems(touch_comp.info, alloc.arena) catch |err| {
        log.err("failed to build touch ui layout push for {d}: {t}", .{ touch_comp.player_id, err });
        return;
    };

    conn.push(alloc.gpa, io, pb.TouchUiEditUpdateNotify{
        .Items = items,
    }) catch |err| {
        log.err("failed to push touch ui layout for {d}: {t}", .{ touch_comp.player_id, err });
    };
}
