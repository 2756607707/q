const pb = @import("proto").pb;
const common = @import("common");
const mem = @import("../../mem.zig");
const Transaction = @import("../handlers.zig").Transaction;
const PlayerWorldComponent = @import("../../logic/component/player/PlayerWorldComponent.zig");

const FileSystem = common.FileSystem;

// 4.0 ReadDisplayInfoRequest 18549 / Response 28940: sent by info display
// views when the player closes an InformationView board; persists which
// display ids were viewed so InformationViewCheck quest conditions resolve.
pub fn onReadDisplayInfoRequest(
    txn: *Transaction(pb.ReadDisplayInfoRequest),
    alloc: mem.Alloc,
    fs: *FileSystem,
    world_comp: *PlayerWorldComponent,
) !void {
    const display_id = txn.message.DisplayId;
    if (display_id <= 0) {
        txn.respond(.{ .ErrorCode = .RequestParamError });
        return;
    }
    const changed = try world_comp.markReadDisplay(alloc.gpa, display_id);
    if (changed) try world_comp.save(fs, alloc.arena);
    txn.respond(.{ .ErrorCode = .Success });
}

// 4.0 OpenSystemBoardResultRequest 22488 / Response 22843: the client reports
// the closed state of a client-opened system board; the server keeps no board
// state, so acknowledging with Success is the complete contract.
pub fn onOpenSystemBoardResultRequest(
    txn: *Transaction(pb.OpenSystemBoardResultRequest),
) !void {
    txn.respond(.{ .Code = .Success });
}
