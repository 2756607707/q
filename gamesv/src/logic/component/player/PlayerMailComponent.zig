const PlayerMailComponent = @This();
const std = @import("std");
const common = @import("common");
const file_util = @import("../../../fs/file_util.zig");

const MailInfo = @import("../../../fs/MailInfo.zig");
const Allocator = std.mem.Allocator;
const FileSystem = common.FileSystem;

player_id: i32,
info: MailInfo,

pub fn init(gpa: Allocator, fs: *FileSystem, player_id: i32) !PlayerMailComponent {
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const loaded = file_util.loadZon(
        MailInfo,
        gpa,
        arena,
        fs,
        "player/{}/{s}",
        .{ player_id, MailInfo.data_path },
    ) catch |err| blk: {
        std.log.scoped(.mail).err("failed to load mail info for {d}: {t}", .{ player_id, err });
        break :blk null;
    };

    return .{
        .player_id = player_id,
        .info = loaded orelse .{},
    };
}

pub fn deinit(comp: *PlayerMailComponent, gpa: Allocator) void {
    comp.info.deinit(gpa);
}

pub fn save(comp: *PlayerMailComponent, fs: *FileSystem, arena: Allocator) !void {
    const path = try std.fmt.allocPrint(arena, "player/{}/{s}", .{ comp.player_id, MailInfo.data_path });
    const serialized = try file_util.serializeZon(arena, comp.info);
    try fs.writeFile(path, serialized);
}

pub fn ensureBindWindow(comp: *PlayerMailComponent, fs: *FileSystem, arena: Allocator, now: i64) !void {
    if (comp.info.bind_close_time != 0) return;
    comp.info.bind_close_time = now + 30 * 24 * 60 * 60;
    try comp.save(fs, arena);
}
