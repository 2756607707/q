const std = @import("std");
const common = @import("common");
const FileSystem = common.FileSystem;
const QuestUiInfo = @import("../../fs/QuestUiInfo.zig");
const file_util = @import("../../fs/file_util.zig");

/// Server-side authority for CheckIsTrackingCurrentQuest: the tracked quest id
/// onQuestTraceRequest persists through quest_flow.saveUi. A missing or
/// unparsable file is "nothing tracked" (null), so a caller can still fall back
/// to the tree it is evaluating. The read parses with `gpa` and frees the
/// parsed copy before returning, so a per-tick caller leaks nothing.
pub fn readTracked(gpa: std.mem.Allocator, arena: std.mem.Allocator, fs: *FileSystem, player_id: i32) ?i32 {
    const path = std.fmt.allocPrint(arena, "player/{d}/{s}", .{ player_id, QuestUiInfo.data_path }) catch return null;
    const data = (fs.readFile(arena, path) catch return null) orelse return null;
    var info = file_util.parseZon(QuestUiInfo, gpa, data, path) catch return null;
    const tracked = info.tracked_quest_id;
    info.deinit(gpa);
    return if (tracked != 0) tracked else null;
}
