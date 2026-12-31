const Account = @This();
const std = @import("std");
const common = @import("common");
const zon = std.zon;

const Io = std.Io;
const Allocator = std.mem.Allocator;
const FileSystem = common.FileSystem;

user_id: []const u8,
user_name: []const u8,
token: []const u8,
sex: i32 = 0,

fn validateUserId(user_id: []const u8) !void {
    if (user_id.len == 0 or user_id.len > 64) return error.InvalidUserId;
    if (std.mem.eql(u8, user_id, ".") or std.mem.eql(u8, user_id, "..")) return error.InvalidUserId;
    for (user_id) |c| {
        const ok = (c >= 'A' and c <= 'Z') or (c >= 'a' and c <= 'z') or (c >= '0' and c <= '9') or c == '.' or c == '_' or c == '-';
        if (!ok) return error.InvalidUserId;
    }
}

pub fn loadOrCreate(
    arena: Allocator,
    fs: *FileSystem,
    user_id: []const u8,
    user_name: []const u8,
    token: []const u8,
) !Account {
    const log = std.log.scoped(.account);
    try validateUserId(user_id);

    const path = try std.fmt.allocPrint(arena, "account/{s}", .{user_id});
    if (try fs.readFile(arena, path)) |account_data| {
        var diagnostics: zon.parse.Diagnostics = .{};

        const account = zon.parse.fromSliceAlloc(Account, arena, account_data, &diagnostics, .{}) catch {
            log.err("failed to parse account file:\n{s}:{f}", .{ path, diagnostics });
            return error.ParseFailed;
        };

        if (!std.mem.eql(u8, account.token, token)) return error.TokenMismatch;
        return account;
    } else {
        const account: Account = .{
            .user_id = user_id,
            .user_name = user_name,
            .token = token,
        };

        var allocating = std.Io.Writer.Allocating.init(arena);
        try zon.stringify.serialize(account, .{}, &allocating.writer);
        try fs.writeFile(path, allocating.written());

        return account;
    }
}
