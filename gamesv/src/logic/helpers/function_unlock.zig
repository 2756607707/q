const std = @import("std");
const pb = @import("proto").pb;
const mem = @import("../../mem.zig");
const Connection = @import("../../network/Connection.zig");
const PlayerResetComponent = @import("../component/player/PlayerResetComponent.zig");
const condition_eval = @import("condition_eval.zig");

pub fn buildFlags(alloc: mem.Alloc, ctx: condition_eval.Ctx) !std.ArrayList(pb.Function) {
    var list: std.ArrayList(pb.Function) = .empty;
    try list.ensureTotalCapacity(alloc.arena, ctx.assets.tables.function_condition.items.len);
    for (ctx.assets.tables.function_condition.items) |config| {
        const open = config.IsOn and
            (config.OpenConditionId == 0 or condition_eval.evaluateGroup(ctx, config.OpenConditionId));
        list.appendAssumeCapacity(.{
            .Id = config.FunctionId,
            // bit0 show + bit1 open; locked functions stay hidden/closed.
            .Flag = if (open) 3 else 0,
        });
    }
    return list;
}

// The function table order is fixed for the lifetime of the connection.
fn remember(reset: *PlayerResetComponent, flags: []const pb.Function) void {
    for (flags, 0..) |flag, i| reset.func_flags.items[i] = flag.Flag;
}

/// Full login roster. Client message 19093 replaces its local function map.
pub fn pushFull(
    conn: *Connection,
    alloc: mem.Alloc,
    io: std.Io,
    ctx: condition_eval.Ctx,
    reset_comp: *PlayerResetComponent,
) !void {
    const flags = try buildFlags(alloc, ctx);
    try reset_comp.func_flags.resize(alloc.gpa, flags.items.len);
    try conn.push(alloc.gpa, io, pb.FuncOpenNotify{ .Func = flags });
    remember(reset_comp, flags.items);
}

/// Recomputes unlock flags and pushes only when the roster actually changed.
/// Returns true when a notification was sent.
pub fn pushUpdateIfChanged(
    conn: *Connection,
    alloc: mem.Alloc,
    io: std.Io,
    ctx: condition_eval.Ctx,
    reset_comp: *PlayerResetComponent,
) !bool {
    const flags = try buildFlags(alloc, ctx);
    const previous = reset_comp.func_flags.items;
    if (previous.len != flags.items.len) {
        try pushFull(conn, alloc, io, ctx, reset_comp);
        return true;
    }

    // The client queues a popup for every open entry in an incremental packet.
    var changed: std.ArrayList(pb.Function) = .empty;
    for (flags.items, previous) |flag, old| {
        if (flag.Flag != old) try changed.append(alloc.arena, flag);
    }
    if (changed.items.len == 0) return false;
    try conn.push(alloc.gpa, io, pb.FuncOpenUpdateNotify{
        .SuppressPopup = false,
        .Funcs = changed,
    });
    remember(reset_comp, flags.items);
    return true;
}
