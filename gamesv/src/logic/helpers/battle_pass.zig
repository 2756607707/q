const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const mem = @import("../../mem.zig");
const Connection = @import("../../network/Connection.zig");
const PlayerBattlePassComponent = @import("../component/player/PlayerBattlePassComponent.zig");

const FileSystem = common.FileSystem;
const log = std.log.scoped(.battle_pass);

pub fn payStatusOf(bp_comp: *const PlayerBattlePassComponent) pb.BattlePassPayStatus {
    return std.enums.fromInt(pb.BattlePassPayStatus, bp_comp.info.pay_status) orelse .NoPaid;
}

/// Sets paid track status (Paid / Advanced) and pushes BattlePassPayStatusNotify.
/// Intended to be called from the PayShop payment callback once the order is paid.
pub fn activatePayStatus(
    conn: *Connection,
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    bp_comp: *PlayerBattlePassComponent,
    status: pb.BattlePassPayStatus,
) !pb.ErrorCode {
    const current = payStatusOf(bp_comp);
    if (status == .NoPaid) return .RequestParamError;
    if (current == .Advanced) return .ErrBattlePassIsAdvanced;
    if (current == status) return .ErrBattlePassCanNotRepeatActive;
    bp_comp.info.pay_status = @intFromEnum(status);
    try bp_comp.save(fs, alloc.arena);
    conn.push(alloc.gpa, io, pb.BattlePassPayStatusNotify{ .PayStatus = status }) catch |err| {
        log.err("failed to push battle pass pay status notify: {t}", .{err});
    };
    return .Success;
}
