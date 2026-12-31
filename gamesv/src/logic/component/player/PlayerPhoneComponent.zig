const PlayerPhoneComponent = @This();
const std = @import("std");
const common = @import("common");
const file_util = @import("../../../fs/file_util.zig");

const PhoneInfo = @import("../../../fs/PhoneInfo.zig");
const Allocator = std.mem.Allocator;
const FileSystem = common.FileSystem;

player_id: i32,
info: PhoneInfo,

pub fn init(gpa: Allocator, fs: *FileSystem, player_id: i32) !PlayerPhoneComponent {
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const loaded = file_util.loadZon(
        PhoneInfo,
        gpa,
        arena,
        fs,
        "player/{}/{s}",
        .{ player_id, PhoneInfo.data_path },
    ) catch |err| blk: {
        std.log.scoped(.phone).err("failed to load phone info for {d}: {t}", .{ player_id, err });
        break :blk null;
    };

    return .{
        .player_id = player_id,
        .info = loaded orelse .{},
    };
}

pub fn deinit(comp: *PlayerPhoneComponent, gpa: Allocator) void {
    comp.info.deinit(gpa);
}

/// Creates and persists an unread message entry when it is not known yet.
/// Returns true only when a new entry was committed, so the caller pushes the
/// update notify exactly once per message.
pub fn ensureMessage(
    comp: *PlayerPhoneComponent,
    fs: *FileSystem,
    arena: Allocator,
    gpa: Allocator,
    config_id: i32,
    now: i64,
) !bool {
    if (config_id <= 0) return false;
    if (PhoneInfo.find(&comp.info, config_id) != null) return false;

    const next = try PhoneInfo.withAdded(comp.info, gpa, .{
        .config_id = config_id,
        .is_received = true,
        .is_read = false,
        .is_finish = false,
        .unlock_time = now,
    });
    var next_info = comp.info;
    next_info.messages = next;
    const path = try std.fmt.allocPrint(arena, "player/{d}/{s}", .{ comp.player_id, PhoneInfo.data_path });
    fs.writeFile(path, try file_util.serializeZon(arena, next_info)) catch |err| {
        gpa.free(next);
        return err;
    };
    if (comp.info.messages.len != 0) gpa.free(comp.info.messages);
    comp.info.messages = next;
    return true;
}
