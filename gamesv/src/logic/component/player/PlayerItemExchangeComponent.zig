const PlayerItemExchangeComponent = @This();
const std = @import("std");
const common = @import("common");
const file_util = @import("../../../fs/file_util.zig");

const ItemExchangeInfo = @import("../../../fs/ItemExchangeInfo.zig");
const Allocator = std.mem.Allocator;
const FileSystem = common.FileSystem;

player_id: i32,
info: ItemExchangeInfo,

pub fn init(gpa: Allocator, fs: *FileSystem, player_id: i32) !PlayerItemExchangeComponent {
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const loaded = file_util.loadZon(
        ItemExchangeInfo,
        gpa,
        arena,
        fs,
        "player/{}/{s}",
        .{ player_id, ItemExchangeInfo.data_path },
    ) catch |err| blk: {
        std.log.scoped(.item_exchange).err("failed to load item exchange state for {d}: {t}", .{ player_id, err });
        break :blk null;
    };

    return .{
        .player_id = player_id,
        .info = loaded orelse .{},
    };
}

pub fn deinit(comp: *PlayerItemExchangeComponent, gpa: Allocator) void {
    comp.info.deinit(gpa);
}

pub fn save(comp: *PlayerItemExchangeComponent, fs: *FileSystem, arena: Allocator) !void {
    const path = try std.fmt.allocPrint(arena, "player/{}/{s}", .{ comp.player_id, ItemExchangeInfo.data_path });
    const serialized = try file_util.serializeZon(arena, comp.info);
    try fs.writeFile(path, serialized);
}
