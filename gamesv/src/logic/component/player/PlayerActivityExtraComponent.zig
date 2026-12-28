const PlayerActivityExtraComponent = @This();
const std = @import("std");
const common = @import("common");
const file_util = @import("../../../fs/file_util.zig");
const ActivityExtraInfo = @import("../../../fs/ActivityExtraInfo.zig");

const Allocator = std.mem.Allocator;
const FileSystem = common.FileSystem;

player_id: i32,
info: ActivityExtraInfo,

pub fn init(gpa: Allocator, fs: *FileSystem, player_id: i32) !PlayerActivityExtraComponent {
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    return .{
        .player_id = player_id,
        .info = try file_util.loadOrCreateZon(
            ActivityExtraInfo,
            gpa,
            arena,
            fs,
            "player/{}/{s}",
            .{ player_id, ActivityExtraInfo.data_path },
        ),
    };
}

pub fn deinit(comp: *PlayerActivityExtraComponent, gpa: Allocator) void {
    comp.info.deinit(gpa);
}

// A serialized snapshot already decoded into an owned copy. Building one
// touches no disk, so a caller that pays out before claiming can prepare
// first: an allocation or parse failure then happens before anything is paid
// and before anything is written.
pub const Prepared = struct {
    path: []const u8,
    serialized: []const u8,
    owned: ActivityExtraInfo,
};

pub fn prepareInfo(
    comp: *PlayerActivityExtraComponent,
    gpa: Allocator,
    arena: Allocator,
    next: ActivityExtraInfo,
) !Prepared {
    const path = try std.fmt.allocPrint(arena, "player/{}/{s}", .{ comp.player_id, ActivityExtraInfo.data_path });
    const serialized = try file_util.serializeZon(arena, next);
    const owned = try file_util.parseZon(ActivityExtraInfo, gpa, serialized, null);
    return .{ .path = path, .serialized = serialized, .owned = owned };
}

pub fn discardPrepared(prepared: Prepared, gpa: Allocator) void {
    prepared.owned.deinit(gpa);
}

// Installs the prepared copy as the live one. It owns all of its memory, so
// this is valid whether or not the write succeeded and outlives the arena the
// caller built `next` on.
pub fn adoptPrepared(comp: *PlayerActivityExtraComponent, gpa: Allocator, prepared: Prepared) void {
    const old = comp.info;
    comp.info = prepared.owned;
    old.deinit(gpa);
}

pub fn commitPrepared(
    comp: *PlayerActivityExtraComponent,
    fs: *FileSystem,
    gpa: Allocator,
    prepared: Prepared,
) !void {
    try fs.writeFile(prepared.path, prepared.serialized);
    comp.adoptPrepared(gpa, prepared);
}

// Serializes `next` (which may borrow arena memory), parses it back into an
// owned copy, and only then writes the file. Parsing first keeps the failure
// direction safe: if the owned copy cannot be built the disk is untouched and
// the old in-memory info stays, so a reload and the live session agree.
pub fn applyInfo(
    comp: *PlayerActivityExtraComponent,
    fs: *FileSystem,
    gpa: Allocator,
    arena: Allocator,
    next: ActivityExtraInfo,
) !void {
    const prepared = try comp.prepareInfo(gpa, arena, next);
    comp.commitPrepared(fs, gpa, prepared) catch |err| {
        PlayerActivityExtraComponent.discardPrepared(prepared, gpa);
        return err;
    };
}
