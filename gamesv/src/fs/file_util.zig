const std = @import("std");
const common = @import("common");
const zon = std.zon;
const Allocator = std.mem.Allocator;
const FileSystem = common.FileSystem;

pub fn parseZon(comptime T: type, gpa: Allocator, content: [:0]const u8, path: ?[]const u8) !T {
    @setEvalBranchQuota(100_000);
    var diagnostics: zon.parse.Diagnostics = .{};
    defer diagnostics.deinit(gpa);

    // Saves are versioned by field presence, not by an explicit schema: a
    // saved struct that drops a field (like WorldState's session-only
    // level_play_inside) must still load into the new shape instead of
    // failing the whole file and wiping the player's consumptions/claims.
    return zon.parse.fromSliceAlloc(T, gpa, content, &diagnostics, .{ .ignore_unknown_fields = true }) catch {
        const hint = path orelse @typeName(T);
        std.log.err("failed to parse {s}:\n{f}", .{ hint, diagnostics });
        return error.ParseFailed;
    };
}

pub fn serializeZon(arena: Allocator, data: anytype) ![:0]u8 {
    @setEvalBranchQuota(100_000);
    var allocating = std.Io.Writer.Allocating.init(arena);
    try zon.stringify.serialize(data, .{}, &allocating.writer);
    return allocating.toOwnedSliceSentinel(0);
}

pub fn loadZon(
    comptime T: type,
    gpa: Allocator,
    arena: Allocator,
    fs: *FileSystem,
    comptime path_fmt: []const u8,
    fmt_args: anytype,
) !?T {
    const path = try std.fmt.allocPrint(arena, path_fmt, fmt_args);
    if (try fs.readFile(arena, path)) |data| {
        return try parseZon(T, gpa, data, path);
    } else return null;
}

pub fn loadOrCreateZon(
    comptime T: type,
    gpa: Allocator,
    arena: Allocator,
    fs: *FileSystem,
    comptime path_fmt: []const u8,
    fmt_args: anytype,
) !T {
    const path = try std.fmt.allocPrint(arena, path_fmt, fmt_args);
    if (try fs.readFile(arena, path)) |data| {
        return try parseZon(T, gpa, data, path);
    } else {
        const info: T = .default;
        const serialized = try serializeZon(arena, info);
        try fs.writeFile(path, serialized);

        return try parseZon(T, gpa, serialized, null); // an owned instance to free it later
    }
}
