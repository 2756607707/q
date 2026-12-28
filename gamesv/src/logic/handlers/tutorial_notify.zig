const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const mem = @import("../../mem.zig");
const EventQueue = @import("../EventQueue.zig");
const Connection = @import("../../network/Connection.zig");
const TutorialState = @import("../../fs/TutorialState.zig");
const file_util = @import("../../fs/file_util.zig");
const PlayerBasicComponent = @import("../component/player/PlayerBasicComponent.zig");

const FileSystem = common.FileSystem;
const log = std.log.scoped(.tutorial_notify);

pub fn pushTutorialUnlocks(
    _: EventQueue.Dequeue(.push_data),
    conn: *Connection,
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    basic_comp: *const PlayerBasicComponent,
) !void {
    var scratch_state = std.heap.ArenaAllocator.init(alloc.gpa);
    defer scratch_state.deinit();
    const loaded = file_util.loadZon(
        TutorialState,
        alloc.gpa,
        scratch_state.allocator(),
        fs,
        "player/{}/{s}",
        .{ basic_comp.player_id, TutorialState.data_path },
    ) catch |err| {
        log.err("failed to load tutorial state for notify: {t}", .{err});
        return;
    };
    const state = loaded orelse return;
    defer state.deinit(alloc.gpa);
    if (state.unlocked.len == 0) return;

    var list: std.ArrayList(pb.TutorialInfo) = .empty;
    try list.ensureTotalCapacity(alloc.arena, state.unlocked.len);
    for (state.unlocked) |entry| {
        list.appendAssumeCapacity(.{
            .Id = entry.Id,
            .CreateTime = entry.CreateTime,
            .GetAward = true,
        });
    }
    conn.push(alloc.gpa, io, pb.TutorialUnlockNotify{
        .UnlockList = list,
    }) catch |err| {
        log.err("failed to push tutorial unlock notify: {t}", .{err});
    };
}
