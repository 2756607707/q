// typed no-op handlers for unimplemented client requests so the game doesnt freeze.
const std = @import("std");
const pb = @import("proto").pb;
const Transaction = @import("../handlers.zig").Transaction;
const mem = @import("../../mem.zig");
const FileSystem = @import("common").FileSystem;
const EchoInfo = @import("../../fs/EchoInfo.zig");
const comp_util = @import("../../logic/component/comp_util.zig");
const PlayerEchoComponent = @import("../../logic/component/player/PlayerEchoComponent.zig");

const ph_ba_success_code: pb.ErrorCode = .Success;
const echo_config_log = std.log.scoped(.echo_config);

pub fn onDollSmallMapInfoRequest(
    txn: *Transaction(pb.DollSmallMapInfoRequest),
) !void {
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn onRoleVisionRecommendDataRequest(
    txn: *Transaction(pb.RoleVisionRecommendDataRequest),
) !void {
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn onRoleVisionRecommendAttrRequest(
    txn: *Transaction(pb.RoleVisionRecommendAttrRequest),
) !void {
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn onRoleVisionMainPhantomRequest(
    txn: *Transaction(pb.RoleVisionMainPhantomRequest),
) !void {
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn onPhantomFuncValueBatchRequest(
    txn: *Transaction(pb.PhantomFuncValueBatchRequest),
    alloc: mem.Alloc,
    fs: *FileSystem,
    echo_comp: *PlayerEchoComponent,
) !void {
    // Client omits proto3 default 0 on the wire, so null means Lock.
    const op = txn.message.FuncValue orelse .Locked;
    const new_value: i32 = switch (op) {
        .Locked => 1,
        .Disuse => 2,
        .Reset => 0,
    };

    for (txn.message.IncrId.items) |incr_id| {
        const item = echo_comp.echo_map.getPtr(incr_id) orelse continue;
        if (item.func_value == new_value) continue;
        item.func_value = new_value;
        const path = try std.fmt.allocPrint(alloc.arena, "player/{}/{s}/{}", .{
            echo_comp.player_id,
            EchoInfo.data_dir,
            incr_id,
        });
        comp_util.saveStruct(fs, item.*, path, alloc.arena) catch |err| {
            echo_config_log.err("failed to save echo {d} func value: {t}", .{ incr_id, err });
        };
    }

    txn.respond(.{ .ErrorCode = .Success });
}
