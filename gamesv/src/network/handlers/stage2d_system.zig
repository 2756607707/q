const pb = @import("proto").pb;
const Transaction = @import("../handlers.zig").Transaction;

pub fn onAdviceSetRequest(txn: *Transaction(pb.AdviceSetRequest)) !void {
    txn.respond(.{
        .IsShow = txn.message.IsShow,
        .ErrorCode = .Success,
    });
}

pub fn onLobbyListRequest(txn: *Transaction(pb.LobbyListRequest)) !void {
    txn.respond(.{
        .ErrorCode = .Success,
        .ItemList = .empty,
    });
}

pub fn onTeleportFinishRequest(
    txn: *Transaction(pb.TeleportFinishRequest),
    quest_comp: *@import("../../logic/component/player/PlayerQuestComponent.zig"),
) !void {
    if (quest_comp.transition_deadline_ms != 0) quest_comp.transition_deadline_ms = 1;
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn onMonsterBoomRequest(txn: *Transaction(pb.MonsterBoomRequest)) !void {
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn onMonsterDrownRequest(txn: *Transaction(pb.MonsterDrownRequest)) !void {
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn onDrownRequest(txn: *Transaction(pb.DrownRequest)) !void {
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn onDrownEndTeleportRequest(txn: *Transaction(pb.DrownEndTeleportRequest)) !void {
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn onCaughtRequest(txn: *Transaction(pb.CaughtRequest)) !void {
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn onUpdatePlayStationBlockAccountRequest(txn: *Transaction(pb.UpdatePlayStationBlockAccountRequest)) !void {
    txn.respond(.{});
}

pub fn onPlayerXboxBlockListRequest(txn: *Transaction(pb.PlayerXboxBlockListRequest)) !void {
    txn.respond(.{});
}
