const FileSystem = @This();

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const ArenaAllocator = std.heap.ArenaAllocator;

io: Io,
gpa: Allocator,
root_dir: Io.Dir,
map_lock: Io.Mutex = .init,
reward_recovery: bool = false,
map: std.StringArrayHashMapUnmanaged(FileEntry) = .empty,
watchers_lock: Io.Mutex = .init,
watchers: std.ArrayList(*WatchSubscriber) = .empty,

const FileEntry = struct {
    file_lock: Io.Mutex = .init,
    content: ?[]const u8,
    mtime: i64,
};

const WatchSubscriber = struct {
    basepath: []const u8,
    awaiter: *Io.Queue(Changes),
    dead: bool = false,
};

pub const ReadDir = struct {
    pub const Entry = struct {
        path: []const u8,
        kind: Io.File.Kind,

        pub fn basename(entry: Entry) []const u8 {
            return if (std.mem.findScalarLast(u8, entry.path, '/')) |last_segment_begin|
                entry.path[last_segment_begin + 1 ..]
            else
                entry.path;
        }
    };

    entries: []const Entry,
    arena: ArenaAllocator,

    pub fn deinit(readdir: ReadDir) void {
        readdir.arena.deinit();
    }
};

pub fn init(gpa: Allocator, io: Io, root_path: []const u8) !FileSystem {
    const root_dir = try Io.Dir.cwd().openDir(io, root_path, .{ .iterate = true });
    return .{ .root_dir = root_dir, .gpa = gpa, .io = io };
}

pub fn deinit(fs: *FileSystem) void {
    var iterator = fs.map.iterator();
    while (iterator.next()) |entry| {
        fs.gpa.free(entry.key_ptr.*);

        if (entry.value_ptr.content) |content|
            fs.gpa.free(content);
    }

    for (fs.watchers.items) |watcher| {
        fs.gpa.free(watcher.basepath);
        fs.gpa.destroy(watcher);
    }

    fs.watchers.deinit(fs.gpa);
    fs.map.deinit(fs.gpa);
    fs.root_dir.close(fs.io);
}

pub fn readFile(fs: *FileSystem, caller_gpa: Allocator, path: []const u8) !?[:0]u8 {
    try fs.map_lock.lock(fs.io);
    defer fs.map_lock.unlock(fs.io);
    if (fs.reward_recovery) try fs.recoverRewards();

    if (fs.map.getPtr(path)) |cached| {
        try cached.file_lock.lock(fs.io);
        defer cached.file_lock.unlock(fs.io);

        if (fs.root_dir.statFile(fs.io, path, .{})) |stat| {
            if (stat.mtime.toSeconds() > cached.mtime) {
                const cached_content = (try readEntireFileAlloc(fs.io, fs.root_dir, path, fs.gpa)) orelse return null;
                errdefer fs.gpa.free(cached_content);
                const content = try caller_gpa.dupeZ(u8, cached_content);

                if (cached.content) |old_content|
                    fs.gpa.free(old_content);

                cached.mtime = stat.mtime.toSeconds();
                cached.content = cached_content;
                return content;
            } else return if (cached.content) |content| try caller_gpa.dupeZ(u8, content) else null;
        } else |err| {
            if (err != error.FileNotFound) return err;
            if (cached.content) |content| {
                fs.gpa.free(content);
                cached.content = null;
                cached.mtime = std.math.minInt(i64);
            }

            return null;
        }
    } else {
        const stat = fs.root_dir.statFile(fs.io, path, .{}) catch |err| switch (err) {
            error.FileNotFound => return null,
            else => return err,
        };

        const cached_content = (try readEntireFileAlloc(fs.io, fs.root_dir, path, fs.gpa)) orelse return null;
        errdefer fs.gpa.free(cached_content);

        const key = try fs.gpa.dupe(u8, path);
        errdefer fs.gpa.free(key);
        const result = try caller_gpa.dupeZ(u8, cached_content);
        errdefer caller_gpa.free(result);
        try fs.map.put(fs.gpa, key, .{
            .content = cached_content,
            .mtime = stat.mtime.toSeconds(),
        });
        return result;
    }
}

pub fn readDir(fs: *FileSystem, path: []const u8) !?ReadDir {
    var dir = fs.root_dir.openDir(fs.io, path, .{ .iterate = true }) catch |err| switch (err) {
        error.FileNotFound => return null,
        else => return err,
    };

    defer dir.close(fs.io);

    var arena = ArenaAllocator.init(fs.gpa);
    errdefer arena.deinit();

    var entries: std.ArrayList(ReadDir.Entry) = .empty;

    var walker = try Io.Dir.walk(dir, fs.gpa);
    defer walker.deinit();

    while (try walker.next(fs.io)) |entry| {
        try entries.append(arena.allocator(), .{
            .path = try std.fmt.allocPrint(arena.allocator(), "{s}/{s}", .{ path, entry.path }),
            .kind = entry.kind,
        });
    }

    return .{
        .entries = entries.items,
        .arena = arena,
    };
}

fn readEntireFileAlloc(io: Io, dir: Io.Dir, sub_path: []const u8, a: Allocator) !?[]u8 {
    var file = dir.openFile(io, sub_path, .{}) catch |err| switch (err) {
        error.FileNotFound => return null,
        else => return err,
    };

    defer file.close(io);

    var reader = file.reader(io, "");
    return try reader.interface.allocRemaining(a, .unlimited);
}

pub fn writeFile(fs: *FileSystem, path: []const u8, content: []const u8) !void {
    try fs.map_lock.lock(fs.io);
    defer fs.map_lock.unlock(fs.io);
    if (fs.reward_recovery) try fs.recoverRewards();

    const copy = try fs.gpa.dupe(u8, content);
    errdefer fs.gpa.free(copy);
    if (fs.map.getPtr(path)) |cached| {
        try cached.file_lock.lock(fs.io);
        defer cached.file_lock.unlock(fs.io);
        try makeDirAndWriteFile(fs.io, fs.root_dir, path, content);
        if (cached.content) |old| fs.gpa.free(old);
        cached.content = copy;
        cached.mtime = Io.Clock.real.now(fs.io).toSeconds();
    } else {
        const key = try fs.gpa.dupe(u8, path);
        errdefer fs.gpa.free(key);
        try fs.map.ensureUnusedCapacity(fs.gpa, 1);
        try makeDirAndWriteFile(fs.io, fs.root_dir, path, content);
        fs.map.putAssumeCapacity(key, .{ .content = copy, .mtime = Io.Clock.real.now(fs.io).toSeconds() });
    }
}

pub fn deleteFile(fs: *FileSystem, path: []const u8) !void {
    try fs.map_lock.lock(fs.io);
    defer fs.map_lock.unlock(fs.io);
    if (fs.reward_recovery) try fs.recoverRewards();
    const cached = fs.map.getPtr(path);
    if (cached) |entry| try entry.file_lock.lock(fs.io);
    defer if (cached) |entry| entry.file_lock.unlock(fs.io);
    try deleteIfPresent(fs, path);
    if (cached) |entry| {
        if (entry.content) |bytes| fs.gpa.free(bytes);
        entry.content = null;
        entry.mtime = std.math.minInt(i64);
    }
}

fn deleteIfPresent(fs: *FileSystem, path: []const u8) !void {
    fs.root_dir.deleteFile(fs.io, path) catch |err| switch (err) {
        error.FileNotFound => {},
        else => return err,
    };
}

pub const Changes = struct {
    files: []const File,
    arena: ArenaAllocator,

    pub const File = struct {
        path: []const u8,

        pub fn basename(file: File) []const u8 {
            return if (std.mem.findScalarLast(u8, file.path, '/')) |last_segment_begin|
                file.path[last_segment_begin + 1 ..]
            else
                file.path;
        }
    };

    pub fn deinit(changes: Changes) void {
        changes.arena.deinit();
    }
};

pub fn waitForChanges(fs: *FileSystem, base_path: []const u8) !Changes {
    // wait through a oneshot queue, similar to a channel

    var queue_buffer: [1]Changes = undefined;
    var awaiter = Io.Queue(Changes).init(queue_buffer[0..]);

    const watcher_ptr = blk: {
        try fs.watchers_lock.lock(fs.io);
        defer fs.watchers_lock.unlock(fs.io);

        const watcher = try fs.gpa.create(WatchSubscriber);
        errdefer fs.gpa.destroy(watcher);
        watcher.* = .{
            .basepath = try fs.gpa.dupe(u8, base_path),
            .awaiter = &awaiter,
        };
        errdefer fs.gpa.free(watcher.basepath);
        try fs.watchers.append(fs.gpa, watcher);
        break :blk watcher;
    };

    return awaiter.getOne(fs.io) catch |err| {
        @atomicStore(bool, &watcher_ptr.dead, true, .seq_cst);
        return err;
    };
}

// Sets up the filesystem watcher. Meant to be ran concurrently.
pub fn watch(fs: *FileSystem) !void {
    const io = fs.io;
    const realtime_clock: Io.Clock = .real;
    const loop_interval = Io.Duration.fromMilliseconds(1000);
    const deprecated_dir = std.fs.Dir.adaptFromNewApi(fs.root_dir);

    while (!io.cancelRequested()) {
        try io.sleep(loop_interval, realtime_clock);

        try fs.watchers_lock.lock(fs.io);
        defer fs.watchers_lock.unlock(fs.io);

        for (fs.watchers.items) |watcher| {
            if (watcher.dead) continue;

            var arena = ArenaAllocator.init(fs.gpa);
            errdefer arena.deinit();

            var changes: std.ArrayList(Changes.File) = .empty;

            var walker = try deprecated_dir.walk(fs.gpa);
            defer walker.deinit();

            while (try walker.next()) |entry| {
                if (entry.kind != .file) continue;
                if (std.mem.startsWith(u8, entry.path, watcher.basepath)) {
                    const file_stat = fs.root_dir.statPath(fs.io, entry.path, .{}) catch continue;
                    if (!(try fs.isChangeAcknowledged(entry.path, file_stat.mtime.toSeconds()))) {
                        try changes.append(arena.allocator(), .{
                            .path = try arena.allocator().dupe(u8, entry.path),
                        });
                    }
                }
            }

            if (changes.items.len > 0) {
                watcher.dead = true;
                try watcher.awaiter.putOne(fs.io, .{
                    .files = changes.items,
                    .arena = arena,
                });
            }
        }

        var i: usize = 0;
        while (i < fs.watchers.items.len) {
            if (fs.watchers.items[i].dead) {
                fs.gpa.free(fs.watchers.items[i].basepath);
                fs.gpa.destroy(fs.watchers.items[i]);
                _ = fs.watchers.swapRemove(i);
            } else i += 1;
        }
    }
}

fn isChangeAcknowledged(fs: *FileSystem, path: []const u8, mtime: i64) !bool {
    try fs.map_lock.lock(fs.io);
    defer fs.map_lock.unlock(fs.io);

    const entry = fs.map.getPtr(path) orelse return false;
    return entry.mtime >= mtime;
}

fn makeDirAndWriteFile(io: Io, dir: Io.Dir, sub_path: []const u8, content: []const u8) !void {
    var file = try dir.createFileAtomic(io, sub_path, .{ .make_path = true, .replace = true });
    defer file.deinit(io);
    try file.file.writeStreamingAll(io, content);
    try file.replace(io);
}

// One gamesv owns player saves. Its map lock serializes all writes and reads
// while this undo record exists. Deleting the record commits the whole grant.
const undo_path = ".reward-undo.zon";
const max_reward_files = 512;
const Previous = struct { path: []const u8, content: ?[]const u8 };
pub const Save = struct { path: []const u8, content: []const u8 = "", delete: bool = false };

const state_file_names = [_][]const u8{
    "basic_info",        "inventory_info",     "tutorial_info",     "liveness_info",
    "quest_info",        "side_quest_info",    "map_info",          "motor_info",
    "gacha_info",        "battle_pass_info",   "mail_info",         "achievement_info",
    "month_card_info",   "cosmetic_info",      "mecha_info",        "mecha_sync_info", "quest_ui_info",
    "activity_extra_info", "activity_progress_info", "babel_tower",  "building_info",
    "client_storage",    "dungeon_info",       "echo_drops",        "phantom_manage_config",
    "echo_manage_plan",  "fight_photo",        "flow_info",         "guide_info",
    "illustrated_info",  "item_exchange_info", "moon_team_info",    "music_info",
    "phantom_collect",   "photo_memory_info",  "region_activity",   "reset_info_v2",
    "rogue_weekly_info", "role_develop_info",  "role_tower",        "sheriff",
    "shop_state",        "sign_info",          "slash_tower",       "teleport_state",
    "tower_info",        "weekly_framework_info", "world_state",
    "honami_story",      "doll_grab_info",    "red_name",          "adventure_info",
    "phone_info",        "dart_state",
};

fn validateSavePath(path: []const u8) !i32 {
    var it = std.mem.splitScalar(u8, path, '/');
    if (!std.mem.eql(u8, it.next().?, "player")) return error.BadRewardPath;
    const owner = try std.fmt.parseInt(i32, it.next() orelse return error.BadRewardPath, 10);
    if (owner <= 0) return error.BadRewardPath;
    const name = it.next() orelse return error.BadRewardPath;
    if (std.mem.eql(u8, name, "scene")) {
        // Party revival saves only the attributes for the affected actors.
        const scene_id = it.next() orelse return error.BadRewardPath;
        if (!std.mem.eql(u8, it.next() orelse return error.BadRewardPath, "entity")) return error.BadRewardPath;
        const net_id = it.next() orelse return error.BadRewardPath;
        if (!std.mem.eql(u8, it.next() orelse return error.BadRewardPath, "attribute") or it.next() != null) return error.BadRewardPath;
        for ([_][]const u8{ scene_id, net_id }) |digits| {
            if (digits.len == 0 or digits[0] == '0') return error.BadRewardPath;
            for (digits) |c| if (!std.ascii.isDigit(c)) return error.BadRewardPath;
        }
        _ = try std.fmt.parseInt(i32, scene_id, 10);
        _ = try std.fmt.parseInt(i64, net_id, 10);
        return owner;
    }
    if (std.mem.eql(u8, name, "weapon") or std.mem.eql(u8, name, "role")) {
        const id = try std.fmt.parseInt(i32, it.next() orelse return error.BadRewardPath, 10);
        if (id <= 0 or it.next() != null) return error.BadRewardPath;
        return owner;
    }
    if (std.mem.eql(u8, name, "special_item")) {
        const leaf = it.next() orelse return error.BadRewardPath;
        if (!std.mem.eql(u8, leaf, "next") or it.next() != null) return error.BadRewardPath;
        return owner;
    }
    if (std.mem.eql(u8, name, "echo")) {
        const leaf = it.next() orelse return error.BadRewardPath;
        if (std.mem.eql(u8, leaf, "presets") or std.mem.eql(u8, leaf, "calabash")) {
            if (it.next() != null) return error.BadRewardPath;
            return owner;
        }
        const id = try std.fmt.parseInt(i32, leaf, 10);
        if (id <= 0 or it.next() != null) return error.BadRewardPath;
        return owner;
    }
    if (std.mem.eql(u8, name, "settings")) {
        const leaf = it.next() orelse return error.BadRewardPath;
        if (!std.mem.eql(u8, leaf, "general") or it.next() != null) return error.BadRewardPath;
        return owner;
    }
    if (it.next() != null) return error.BadRewardPath;
    for (state_file_names) |allowed| {
        if (std.mem.eql(u8, name, allowed)) return owner;
    }
    return error.BadRewardPath;
}

fn validateSaveBatch(saves: anytype) !void {
    if (saves.len == 0 or saves.len > max_reward_files) return error.InvalidRewardBatch;
    var owner: i32 = 0;
    for (saves, 0..) |save, i| {
        const save_owner = try validateSavePath(save.path);
        if (i == 0) owner = save_owner else if (save_owner != owner) return error.BadRewardPath;
        for (saves[0..i]) |prior| {
            if (std.mem.eql(u8, prior.path, save.path)) return error.DuplicateRewardPath;
        }
    }
}

// Called at gamesv startup before binding, or under map_lock after a failed undo.
pub fn recoverRewards(fs: *FileSystem) !void {
    var pool = ArenaAllocator.init(fs.gpa);
    defer pool.deinit();
    const a = pool.allocator();
    const bytes = (try readEntireFileAlloc(fs.io, fs.root_dir, undo_path, a)) orelse {
        fs.reward_recovery = false;
        return;
    };
    const previous = try std.zon.parse.fromSliceAlloc([]const Previous, a, try a.dupeZ(u8, bytes), null, .{});
    try validateSaveBatch(previous);
    for (previous) |save| {
        if (save.content) |data| {
            try makeDirAndWriteFile(fs.io, fs.root_dir, save.path, data);
        } else try fs.deleteIfPresent(save.path);
        if (fs.map.getPtr(save.path)) |entry| entry.mtime = std.math.minInt(i64);
    }
    try fs.root_dir.deleteFile(fs.io, undo_path);
    fs.reward_recovery = false;
}

pub fn writeRewards(fs: *FileSystem, saves: []const Save) !void {
    try validateSaveBatch(saves);
    if (saves.len == 1 and !saves[0].delete) return fs.writeFile(saves[0].path, saves[0].content);
    try fs.map_lock.lock(fs.io);
    defer fs.map_lock.unlock(fs.io);
    if (fs.reward_recovery) try fs.recoverRewards();
    var pool = ArenaAllocator.init(fs.gpa);
    defer pool.deinit();
    const a = pool.allocator();
    const old = try a.alloc(Previous, saves.len);
    for (saves, old) |save, *prev| {
        prev.* = .{ .path = save.path, .content = try readEntireFileAlloc(fs.io, fs.root_dir, save.path, a) };
    }
    var buf = Io.Writer.Allocating.init(a);
    try std.zon.stringify.serialize(@as([]const Previous, old), .{}, &buf.writer);
    try makeDirAndWriteFile(fs.io, fs.root_dir, undo_path, buf.written());
    fs.reward_recovery = true;
    errdefer fs.recoverRewards() catch |err| std.log.err("pending reward rollback: {t}", .{err});
    for (saves) |save| {
        if (save.delete) try fs.deleteIfPresent(save.path) else try makeDirAndWriteFile(fs.io, fs.root_dir, save.path, save.content);
    }
    try fs.root_dir.deleteFile(fs.io, undo_path);
    fs.reward_recovery = false;
    for (saves) |save| {
        if (fs.map.getPtr(save.path)) |entry| entry.mtime = std.math.minInt(i64);
    }
}

pub const FileLock = struct {
    fs: *FileSystem,
    path: []const u8,
    content: []const u8,
    mutex: *Io.Mutex,

    pub fn unlock(lock: *FileLock, replace_with: ?[]const u8) !void {
        lock.mutex.unlock(lock.fs.io);

        if (replace_with) |new_content| {
            try lock.fs.writeFile(lock.path, new_content);
        }
    }
};

pub fn lockFile(fs: *FileSystem, path: []const u8) !?FileLock {
    try fs.map_lock.lock(fs.io);
    defer fs.map_lock.unlock(fs.io);
    if (fs.reward_recovery) try fs.recoverRewards();

    if (fs.map.getPtr(path)) |cached| {
        try cached.file_lock.lock(fs.io);
        errdefer cached.file_lock.unlock(fs.io);

        if (fs.root_dir.statFile(fs.io, path, .{})) |stat| {
            if (stat.mtime.toSeconds() > cached.mtime) {
                const content = (try readEntireFileAlloc(fs.io, fs.root_dir, path, fs.gpa)) orelse {
                    cached.file_lock.unlock(fs.io);
                    return null;
                };
                errdefer fs.gpa.free(content);

                if (cached.content) |old_content|
                    fs.gpa.free(old_content);

                cached.mtime = stat.mtime.toSeconds();
                cached.content = content;
                return .{
                    .fs = fs,
                    .path = path,
                    .content = cached.content.?,
                    .mutex = &cached.file_lock,
                };
            } else return if (cached.content) |content| {
                return .{
                    .fs = fs,
                    .path = path,
                    .content = content,
                    .mutex = &cached.file_lock,
                };
            } else {
                cached.file_lock.unlock(fs.io);
                return null;
            };
        } else |err| {
            if (err != error.FileNotFound) return err;
            if (cached.content) |content| {
                fs.gpa.free(content);
                cached.content = null;
                cached.mtime = std.math.minInt(i64);
            }
            cached.file_lock.unlock(fs.io);
            return null;
        }
    } else {
        const stat = fs.root_dir.statFile(fs.io, path, .{}) catch |err| switch (err) {
            error.FileNotFound => return null,
            else => return err,
        };

        const content = (try readEntireFileAlloc(fs.io, fs.root_dir, path, fs.gpa)) orelse return null;
        errdefer fs.gpa.free(content);

        try fs.map.put(fs.gpa, try fs.gpa.dupe(u8, path), .{
            .content = content,
            .mtime = stat.mtime.toSeconds(),
        });

        const cached = fs.map.getPtr(path).?;
        try cached.file_lock.lock(fs.io);

        return .{
            .fs = fs,
            .path = path,
            .content = cached.content.?,
            .mutex = &cached.file_lock,
        };
    }
}
