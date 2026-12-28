const std = @import("std");
const pb = @import("proto").pb;
const Assets = @import("data/Assets.zig");
const Tx = @import("network/handlers.zig").Transaction;
const expect = std.testing.expect;
const io = std.testing.io;

// Offline reward-consistency fixture. Everything lives inside tmpDir; Assets
// load from the suite directory the test binary is launched from.

pub const Frame = @import("network.zig").OwnedFrame;

pub const Harness = struct {
    temp: std.testing.TmpDir,
    pool: std.heap.ArenaAllocator,
    assets_value: Assets,
    assets: *Assets,
    fs: @import("common").FileSystem,
    alloc: @import("mem.zig").Alloc,
    out_buf: *[2048]Frame,
    out: *std.Io.Queue(Frame),
    work: *std.Io.Event,
    conn: *@import("network/Connection.zig"),

    pub fn init(gpa: std.mem.Allocator) !*Harness {
        // Heap-allocated on purpose: `assets` points back into this struct, so
        // returning it by value would leave a dangling self-reference the
        // moment the caller stores the copy.
        const self = try gpa.create(Harness);
        self.temp = std.testing.tmpDir(.{});
        self.assets_value = try Assets.init(gpa, io);
        self.assets = &self.assets_value;
        self.pool = std.heap.ArenaAllocator.init(gpa);
        const pa = self.pool.allocator();
        self.alloc = .{ .arena = pa, .gpa = pa };
        self.fs = try @import("common").FileSystem.init(
            pa,
            io,
            try std.fmt.allocPrint(pa, ".zig-cache/tmp/{s}", .{self.temp.sub_path}),
        );
        self.out_buf = try pa.create([2048]Frame);
        self.out = try pa.create(std.Io.Queue(Frame));
        self.out.* = std.Io.Queue(Frame).init(self.out_buf);
        self.work = try pa.create(std.Io.Event);
        self.work.* = .unset;
        self.conn = try pa.create(@import("network/Connection.zig"));
        self.conn.* = .{ .outbound = self.out, .transport_work = self.work };
        return self;
    }

    pub fn deinit(self: *Harness, gpa: std.mem.Allocator) void {
        self.fs.deinit();
        self.assets_value.deinit();
        self.temp.cleanup();
        // The pool backs every component and the arena the tests borrow from,
        // so it must be the last thing released.
        self.pool.deinit();
        gpa.destroy(self);
    }

    // Replaces the file at `path` with a directory of the same name.
    // fs.writeFile to that path then fails inside makeDirAndWriteFile (it
    // cannot create the file), while fs.readFile keeps serving the cached
    // copy. This is a real, observable I/O failure; no product code is patched.
    // The previous file is renamed to "<path>.backup" first, so the last
    // successfully persisted state stays readable for a restart comparison.
    pub fn breakWrites(self: *Harness, path: []const u8) !void {
        const backup = try std.fmt.allocPrint(self.pool.allocator(), "{s}.backup", .{path});
        self.fs.root_dir.rename(path, self.fs.root_dir, backup, io) catch |err| switch (err) {
            error.FileNotFound => {},
            error.NotDir => {}, // an earlier breach never got repaired
            else => return err,
        };
        // Do not call fs.deleteFile here: the cache entry for this path was
        // created by the bootstrap write and the file is already renamed away.
        // FileSystem.deleteFile frees the cached content and nulls the entry,
        // then a later read re-uses it - a test-artifact double free. The path
        // no longer exists, so a plain directory remove is enough and keeps
        // product code untouched.
        self.fs.root_dir.deleteFile(io, path) catch |err| switch (err) {
            error.FileNotFound => {},
            else => return err,
        };
        try self.fs.root_dir.createDirPath(io, path);
        try self.fs.root_dir.createDirPath(io, try std.fmt.allocPrint(self.pool.allocator(), "{s}/occupied", .{path}));
    }

    // Removes the breach directory so later writes succeed again.
    pub fn repairWrites(self: *Harness, path: []const u8) !void {
        try self.fs.root_dir.deleteDir(io, try std.fmt.allocPrint(self.pool.allocator(), "{s}/occupied", .{path}));
        try self.fs.root_dir.deleteDir(io, path);
        try self.fs.deleteFile(try std.fmt.allocPrint(self.pool.allocator(), "{s}.backup", .{path}));
    }

    // The path of the last successfully persisted copy made by breakWrites.
    pub fn backupPath(self: *Harness, path: []const u8) ![]const u8 {
        return std.fmt.allocPrint(self.pool.allocator(), "{s}.backup", .{path});
    }

    // Reads the persisted file straight off disk, bypassing the cache.
    pub fn readPersisted(self: *Harness, arena: std.mem.Allocator, path: []const u8) !?[]u8 {
        return self.fs.root_dir.readFileAlloc(io, path, arena, .unlimited) catch |err| switch (err) {
            error.FileNotFound, error.IsDir => null,
            else => err,
        };
    }

    // Parses the file on disk with a total-only peak, independent of the
    // FileSystem cache, so a failed write is visible as a restart would see it.
    pub fn loadPersisted(self: *Harness, comptime T: type, path: []const u8) !?T {
        const bytes = try self.readPersisted(self.pool.allocator(), path) orelse return null;
        const zero: [:0]const u8 = try self.pool.allocator().dupeZ(u8, bytes);
        return @import("fs/file_util.zig").parseZon(
            T,
            self.pool.allocator(),
            zero,
            path,
        ) catch null;
    }

    pub fn drainFrames(self: *Harness) !usize {
        var frames: [512]Frame = undefined;
        var total: usize = 0;
        while (true) {
            const n = try self.out.get(io, &frames, 0);
            if (n == 0) return total;
            total += n;
        }
    }

    // A test that hands frames their own allocator still owns them; free them
    // once it is done reading, or the leak checker fails the run.
    pub fn freeFrames(self: *Harness, gpa: std.mem.Allocator) !void {
        var frames: [512]Frame = undefined;
        while (true) {
            const n = try self.out.get(io, &frames, 0);
            if (n == 0) return;
            for (frames[0..n]) |frame| gpa.free(frame.bytes);
        }
    }
};

// ---------------------------------------------------------------------------
// 24034 MailBindRewardRequest
// ---------------------------------------------------------------------------

test "mail bind reward: grant failure must not consume the claim" {
    const h = try Harness.init(std.testing.allocator);
    defer h.deinit(std.testing.allocator);
    const a = h.alloc.arena;

    var mail = try @import("logic/component/player/PlayerMailComponent.zig").init(a, &h.fs, 42);
    defer mail.deinit(a);
    var inv = try @import("logic/component/player/PlayerInventoryComponent.zig").init(a, &h.fs, h.assets, 42);
    defer inv.deinit(a);
    var basic = try @import("logic/component/player/PlayerBasicComponent.zig").init(a, &h.fs, 42);
    defer basic.deinit(a);

    // Bind first so the reward path is reachable. bindCloseTimeMs multiplies by
    // 1000, so keep the close time far below the i64 limit. The window is
    // expired on purpose: the handler's pre-grant refresh branch is what makes
    // the existing rollback incomplete.
    mail.info.bind_is_bind = true;
    mail.info.bind_close_time = 4_000_000_000;

    const inv_path = try std.fmt.allocPrint(a, "player/42/{s}", .{@import("fs/InventoryInfo.zig").data_path});

    const bind_reward: i32 = h.assets.tables.common_params.MailBindReward;
    try expect(bind_reward > 0);
    try expect(h.assets.tables.drop_package.getDataById(bind_reward) != null);
    // drop 5070010 preview = {2: 40000, 3: 60, 43010003: 3}; 2 is the coin currency.

    const coin_before = basic.info.attributes.coin;
    const coin3_before = basic.info.attributes.cash_coin;
    const inv_len_before = inv.info.normal_items.len;

    var tx: Tx(pb.MailBindRewardRequest) = .{ .conn = h.conn, .rpc_id = 1, .message = .{}, .response = null };

    // 1. The claim flag save succeeds first (persisted claimed=true).
    // 2. The grant's inventory save is the one that fails.
    try h.breakWrites(inv_path);
    @import("network/handlers/mail.zig").onMailBindRewardRequest(
        &tx, &mail, &inv, &basic, &h.fs, h.assets, h.alloc, io,
    ) catch |err| {
        std.debug.print("MAIL_BIND handler returned error: {t}\n", .{err});
    };
    try expect(tx.response != null);
    const code: ?pb.ErrorCode = tx.response.?.ErrorCode;
    std.debug.print(
        "MAIL_BIND response={s} memory_claimed={} coin_before={d} coin_after={d} inv_len_before={d} inv_len_after={d}\n",
        .{ if (code) |c| @tagName(c) else "null", mail.info.bind_is_reward, coin_before, basic.info.attributes.coin, inv_len_before, inv.info.normal_items.len },
    );
    // The not-yet-saved inventory half must be rolled back to exactly what is
    // on disk, or the session would hold items a restart cannot restore.
    const len_at_response = inv.info.normal_items.len;
    std.debug.print("MAIL_BIND inv len at first response={d} before={d}\n", .{ len_at_response, inv_len_before });
    try expect(len_at_response == inv_len_before);
    // Persisted claim state: reload the mail component like a reconnect would.
    // Snapshot the claim right after the failed request; the retry later sets
    // it legitimately, so this value must be read here.
    const claim_at_response = mail.info.bind_is_reward;
    const reloaded_mail = try @import("logic/component/player/PlayerMailComponent.zig").init(a, &h.fs, 42);
    std.debug.print("MAIL_BIND reloaded_claim={} memory_claim={}\n", .{
        reloaded_mail.info.bind_is_reward,
        mail.info.bind_is_reward,
    });
    // The claim is reported successful even though no reward reached the disk.
    const coin_granted = basic.info.attributes.coin - coin_before;
    const coin3_granted = basic.info.attributes.cash_coin - coin3_before;
    std.debug.print("MAIL_BIND coin_granted={d} cash_coin_granted={d}\n", .{ coin_granted, coin3_granted });

    if (code == .Success and coin_granted > 0) {
        std.debug.print("MAIL_BIND DEFECT REPRODUCED\n", .{});
    }

    // Exactly-once across a retry: after the reported failure heals, the same
    // request must pay once and only once.
    try h.repairWrites(inv_path);
    const coin_before_retry = basic.info.attributes.coin;
    const coin3_before_retry = basic.info.attributes.cash_coin;
    var retry: Tx(pb.MailBindRewardRequest) = .{ .conn = h.conn, .rpc_id = 2, .message = .{}, .response = null };
    @import("network/handlers/mail.zig").onMailBindRewardRequest(
        &retry, &mail, &inv, &basic, &h.fs, h.assets, h.alloc, io,
    ) catch |err| std.debug.print("MAIL_BIND retry error: {t}\n", .{err});
    const retry_code: ?pb.ErrorCode = if (retry.response) |r| r.ErrorCode else null;
    const retry_coin = basic.info.attributes.coin - coin_before_retry;
    const retry_coin3 = basic.info.attributes.cash_coin - coin3_before_retry;
    std.debug.print("MAIL_BIND retry code={s} coin_gained={d} cash_gained={d} claimed={}\n", .{
        if (retry_code) |c| @tagName(c) else "null",
        retry_coin,
        retry_coin3,
        mail.info.bind_is_reward,
    });

    try check(code != .Success, "MAIL_BIND code", .{@tagName(code.?)});
    try check(!claim_at_response, "MAIL_BIND memory_claim", .{claim_at_response});
    // A committed claim would survive a reload, so the reloaded copy must not
    // carry the reward flag either.
    try check(!reloaded_mail.info.bind_is_reward, "MAIL_BIND reloaded_claim", .{reloaded_mail.info.bind_is_reward});
    // Measured shape of the failure: a half payment would be paid twice after
    // the caller reports the failure and the client retries, so the currency
    // that reached disk is compensated back as well. Memory and disk both hold
    // the pre-request values, and the claim stays open, so the retry pays the
    // package exactly once.
    try check(coin_granted == 0, "MAIL_BIND coin_granted", .{coin_granted});
    try check(coin3_granted == 0, "MAIL_BIND cash_coin_granted", .{coin3_granted});
    try check(retry_code == .Success, "MAIL_BIND retry_code", .{});
    try check(retry_coin == 40000, "MAIL_BIND retry_coin", .{retry_coin});
    try check(retry_coin3 == 60, "MAIL_BIND retry_cash", .{retry_coin3});
}

// ---------------------------------------------------------------------------
// 27840 RoleSkinTrialRewardRequest
// ---------------------------------------------------------------------------

pub const SKIN_TRIAL_ID: i32 = 81011304; // activity 103500001, drop 102101 {3: 20, 43010003: 2, 43020003: 2}

test "role skin trial reward: grant failure must not consume the claim" {
    const h = try Harness.init(std.testing.allocator);
    defer h.deinit(std.testing.allocator);
    const a = h.alloc.arena;

    var activity_extra = try @import("logic/component/player/PlayerActivityExtraComponent.zig").init(a, &h.fs, 42);
    defer activity_extra.deinit(a);
    var inv = try @import("logic/component/player/PlayerInventoryComponent.zig").init(a, &h.fs, h.assets, 42);
    defer inv.deinit(a);
    var basic = try @import("logic/component/player/PlayerBasicComponent.zig").init(a, &h.fs, 42);
    defer basic.deinit(a);

    // The handler gates on level >= 8 and on a visible RoleSkinTrial activity.
    basic.info.attributes.level = 8;
    try expect(@import("logic/helpers/role_trial.zig").roleSkinTrialActivityForId(h.assets, SKIN_TRIAL_ID) != null);

    const extra_path = "player/42/" ++ @import("fs/ActivityExtraInfo.zig").data_path;
    const inv_path = try std.fmt.allocPrint(a, "player/42/{s}", .{@import("fs/InventoryInfo.zig").data_path});

    // Persist the fixtures once while I/O is healthy, so a later failed save
    // cannot be confused with the initial bootstrap write. The inventory
    // component has no save helper; serialize it the same way reward.zig does.
    try activity_extra.applyInfo(&h.fs, a, a, activity_extra.info);
    try @import("logic/component/comp_util.zig").saveStruct(&h.fs, inv.info, inv_path, a);

    // Prove the disk-truth reader works on a known-good file before relying on
    // it to report a failed write.
    const healthy_disk = try h.loadPersisted(@import("fs/InventoryInfo.zig"), inv_path) orelse
        return error.DiskTruthReaderBroken;
    std.debug.print("SKIN_TRIAL disk reader self-check items={d} path={s}\n", .{ healthy_disk.normal_items.len, inv_path });

    const item_id: i32 = 43010003; // an inventory item from drop 102101; must be counted by normalItemCount
    const before_count = inv.info.normalItemCount(item_id);
    const coin_before = basic.info.attributes.cash_coin; // drop 102101 pays item 3 = cash_coin

    try expect(!@import("fs/ActivityExtraInfo.zig").isRoleSkinTrialClaimed(activity_extra.info, SKIN_TRIAL_ID));

    // One of the granted items needs the inventory save, and that save is made
    // to fail while the claim marker save still succeeds.
    try h.breakWrites(inv_path);
    var tx: Tx(pb.RoleSkinTrialRewardRequest) = .{ .conn = h.conn, .rpc_id = 2, .message = .{ .Id = SKIN_TRIAL_ID }, .response = null };
    @import("network/handlers/role_trial.zig").onRoleSkinTrialRewardRequest(
        &tx, &activity_extra, h.assets, &inv, &basic, &h.fs, h.alloc, io,
    ) catch |err| {
        std.debug.print("SKIN_TRIAL handler returned error: {t}\n", .{err});
    };
    std.debug.print("SKIN_TRIAL handler done response={}\n", .{tx.response != null});

    const code: ?pb.ErrorCode = if (tx.response) |r| r.ErrorCode else null;
    std.debug.print(
        "SKIN_TRIAL response={s} memory_claimed={} item_before={d} item_after={d} coin_before={d} coin_after={d}\n",
        .{ if (code) |c| @tagName(c) else "null", @import("fs/ActivityExtraInfo.zig").isRoleSkinTrialClaimed(activity_extra.info, SKIN_TRIAL_ID), before_count, inv.info.normalItemCount(item_id), coin_before, basic.info.attributes.cash_coin },
    );

    const extra_disk = try h.readPersisted(a, extra_path) orelse "";
    const claim_persisted = std.mem.indexOf(u8, extra_disk, ".role_skin_trial_claimed_ids = .{") != null and
        std.mem.indexOf(u8, extra_disk, "81011304") != null;

    // Reload the inventory from disk exactly like a reconnect would, and
    // compare it with the in-memory copy.
    const reloaded_inv = try @import("logic/component/player/PlayerInventoryComponent.zig").init(a, &h.fs, h.assets, 42);
    // FileSystem.readFile prefers its cache when the on-disk mtime did not
    // advance, so reloading through the component can hide a failed write.
    // Read the last successfully persisted copy to see what a restart loads.
    const backup_path = try h.backupPath(inv_path);
    const disk_inv = try h.loadPersisted(@import("fs/InventoryInfo.zig"), backup_path);
    const disk_item = if (disk_inv) |info| info.normalItemCount(item_id) else -1;
    std.debug.print("SKIN_TRIAL persisted_claim={} reloaded_item={d} disk_item={d} memory_item={d}\n", .{
        claim_persisted,
        reloaded_inv.info.normalItemCount(item_id),
        disk_item,
        inv.info.normalItemCount(item_id),
    });
    // A restart would load the last saved file, which never saw the reward.
    try expect(disk_item == before_count);
    try expect(reloaded_inv.info.normalItemCount(item_id) == before_count);

    // The in-memory inventory must be rolled back to exactly what is on disk:
    // a reported failure may not leave a half-granted item behind.
    const memory_gain = inv.info.normalItemCount(item_id) - before_count;
    std.debug.print("SKIN_TRIAL memory_gain={d} coin_memory_gain={d}\n", .{ memory_gain, basic.info.attributes.cash_coin - coin_before });
    try expect(memory_gain == 0);
    // Same shape as the mail path: the currency written before the failing
    // inventory step is compensated back, so nothing is half-paid and the
    // retry pays the package exactly once.
    try expect(basic.info.attributes.cash_coin - coin_before == 0);

    if (code == .Success) {
        std.debug.print("SKIN_TRIAL DEFECT REPRODUCED (Success with broken inventory save)\n", .{});
    }

    try expect(code != .Success);
    try expect(!@import("fs/ActivityExtraInfo.zig").isRoleSkinTrialClaimed(activity_extra.info, SKIN_TRIAL_ID));
    try expect(!claim_persisted);
}

test "role skin trial reward: retry after a reported failure pays exactly once" {
    const h = try Harness.init(std.testing.allocator);
    defer h.deinit(std.testing.allocator);
    const a = h.alloc.arena;

    var activity_extra = try @import("logic/component/player/PlayerActivityExtraComponent.zig").init(a, &h.fs, 42);
    defer activity_extra.deinit(a);
    var inv = try @import("logic/component/player/PlayerInventoryComponent.zig").init(a, &h.fs, h.assets, 42);
    defer inv.deinit(a);
    var basic = try @import("logic/component/player/PlayerBasicComponent.zig").init(a, &h.fs, 42);
    defer basic.deinit(a);
    basic.info.attributes.level = 8;

    const inv_path = try std.fmt.allocPrint(a, "player/42/{s}", .{@import("fs/InventoryInfo.zig").data_path});
    const item_id: i32 = 43010003;

    // First request: inventory save fails, so it must be reported as failed
    // and the trial must stay claimable.
    try h.breakWrites(inv_path);
    var first: Tx(pb.RoleSkinTrialRewardRequest) = .{ .conn = h.conn, .rpc_id = 3, .message = .{ .Id = SKIN_TRIAL_ID }, .response = null };
    @import("network/handlers/role_trial.zig").onRoleSkinTrialRewardRequest(
        &first, &activity_extra, h.assets, &inv, &basic, &h.fs, h.alloc, io,
    ) catch |err| std.debug.print("SKIN_TRIAL retry first error: {t}\n", .{err});
    const first_code: ?pb.ErrorCode = if (first.response) |r| r.ErrorCode else null;
    std.debug.print("SKIN_TRIAL retry first_code={s} claimed={}\n", .{
        if (first_code) |c| @tagName(c) else "null",
        @import("fs/ActivityExtraInfo.zig").isRoleSkinTrialClaimed(activity_extra.info, SKIN_TRIAL_ID),
    });

    // The client reconnects and retries the same request after the I/O healed.
    try h.repairWrites(inv_path);
    const count_before_retry = inv.info.normalItemCount(item_id);
    var second: Tx(pb.RoleSkinTrialRewardRequest) = .{ .conn = h.conn, .rpc_id = 4, .message = .{ .Id = SKIN_TRIAL_ID }, .response = null };
    @import("network/handlers/role_trial.zig").onRoleSkinTrialRewardRequest(
        &second, &activity_extra, h.assets, &inv, &basic, &h.fs, h.alloc, io,
    ) catch |err| std.debug.print("SKIN_TRIAL retry second error: {t}\n", .{err});
    const second_code: ?pb.ErrorCode = if (second.response) |r| r.ErrorCode else null;
    std.debug.print(
        "SKIN_TRIAL retry second_code={s} granted={d} claimed={}\n",
        .{
            if (second_code) |c| @tagName(c) else "null",
            inv.info.normalItemCount(item_id) - count_before_retry,
            @import("fs/ActivityExtraInfo.zig").isRoleSkinTrialClaimed(activity_extra.info, SKIN_TRIAL_ID),
        },
    );

    // A third request must be a no-op now that the trial is claimed.
    const count_before_third = inv.info.normalItemCount(item_id);
    var third: Tx(pb.RoleSkinTrialRewardRequest) = .{ .conn = h.conn, .rpc_id = 5, .message = .{ .Id = SKIN_TRIAL_ID }, .response = null };
    @import("network/handlers/role_trial.zig").onRoleSkinTrialRewardRequest(
        &third, &activity_extra, h.assets, &inv, &basic, &h.fs, h.alloc, io,
    ) catch |err| std.debug.print("SKIN_TRIAL retry third error: {t}\n", .{err});
    std.debug.print("SKIN_TRIAL retry third granted={d}\n", .{inv.info.normalItemCount(item_id) - count_before_third});

    try expect(first_code != .Success);
    try expect(second_code == .Success);
    try expect(inv.info.normalItemCount(item_id) - count_before_retry > 0);
    try expect(inv.info.normalItemCount(item_id) - count_before_third == 0);
}

// ---------------------------------------------------------------------------
// FileSystem cache coherence
// ---------------------------------------------------------------------------

test "filesystem: a failed write leaves the cache and disk identical" {
    const h = try Harness.init(std.testing.allocator);
    defer h.deinit(std.testing.allocator);
    const a = h.alloc.arena;
    const path = "player/42/cache_probe";

    try h.fs.writeFile(path, "alpha");
    std.debug.print("CACHE seed disk={s} cache={s}\n", .{
        (try h.readPersisted(a, path)) orelse "",
        (try h.fs.readFile(a, path)) orelse "",
    });
    try h.breakWrites(path);
    h.fs.writeFile(path, "beta") catch |err| {
        std.debug.print("CACHE write failed as designed: {t}\n", .{err});
    };
    // The cache used to be updated before the disk, so a later read could hand
    // back the new content or a freed copy of the old one. Both must now show
    // the last successfully persisted value.
    const cached_after = try h.fs.readFile(a, path) orelse "";
    const backup = try h.backupPath(path);
    const disk_after = try h.readPersisted(a, backup) orelse "";
    std.debug.print("CACHE after failed write disk={s} cached={s}\n", .{ disk_after, cached_after });
    try expect(std.mem.eql(u8, cached_after, "alpha"));
    try expect(std.mem.eql(u8, disk_after, "alpha"));

    // A healed write must then land and be visible through the cache too.
    try h.repairWrites(path);
    try h.fs.writeFile(path, "gamma");
    try expect(std.mem.eql(u8, (try h.fs.readFile(a, path)) orelse "", "gamma"));
    try expect(std.mem.eql(u8, (try h.readPersisted(a, path)) orelse "", "gamma"));
}

test "filesystem: an allocation failure in writeFile leaves disk and cache agreeing" {
    const h = try Harness.init(std.testing.allocator);
    defer h.deinit(std.testing.allocator);
    const a = h.alloc.arena;
    const path = "player/42/cache_oom";

    // The batch1 ordering wrote the disk first and duplicated the cache copy
    // afterwards, so an OOM at that point left the file new and the cache old.
    // Swapping the FileSystem's allocator for a failing one reproduces exactly
    // that allocation without touching product code.
    try h.fs.writeFile(path, "alpha");

    // One allocator instance for the whole test: the cache entry created above
    // was allocated through std.testing.allocator, so every round must free
    // through the same identity. Only fail_index moves between rounds.
    var failing = std.testing.FailingAllocator.init(h.fs.gpa, .{ .fail_index = std.math.maxInt(usize) });
    const good_gpa = h.fs.gpa;

    var induced: usize = 0;
    var fail_index: usize = 0;
    while (fail_index < 8) : (fail_index += 1) {
        failing.fail_index = fail_index;
        failing.alloc_index = 0;
        failing.has_induced_failure = false;
        h.fs.gpa = failing.allocator();

        var write_err: ?anyerror = null;
        h.fs.writeFile(path, "beta") catch |err| {
            write_err = err;
        };
        // Restore the real allocator before reading: readFile allocates cache
        // entries through fs.gpa as well.
        h.fs.gpa = good_gpa;
        if (write_err == null) {
            // This index did not hit the allocation; undo the write.
            try h.fs.writeFile(path, "alpha");
            continue;
        }
        try expect(failing.has_induced_failure);
        induced += 1;

        const cached = try h.fs.readFile(a, path) orelse "";
        const disk = (try h.readPersisted(a, path)) orelse "";
        std.debug.print("CACHE_OOM fail_index={d} err={s} disk={s} cached={s}\n", .{
            fail_index, @errorName(write_err.?), disk, cached,
        });
        // Both sides must hold the same value after the failed write. With the
        // batch1 ordering the disk said beta while the cache said alpha.
        try expect(std.mem.eql(u8, cached, disk));
        try expect(std.mem.eql(u8, disk, "alpha"));
    }

    h.fs.gpa = good_gpa;
    std.debug.print("CACHE_OOM induced={d}\n", .{induced});
    try expect(induced != 0);
}

// ---------------------------------------------------------------------------
// D. basic persisted, inventory not: the failure must not leave half a package
// ---------------------------------------------------------------------------

test "mail bind reward: a failed inventory save after a committed basic save pays exactly once overall" {
    const h = try Harness.init(std.testing.allocator);
    defer h.deinit(std.testing.allocator);
    const a = h.alloc.arena;

    var mail = try @import("logic/component/player/PlayerMailComponent.zig").init(a, &h.fs, 42);
    defer mail.deinit(a);
    var inv = try @import("logic/component/player/PlayerInventoryComponent.zig").init(a, &h.fs, h.assets, 42);
    defer inv.deinit(a);
    var basic = try @import("logic/component/player/PlayerBasicComponent.zig").init(a, &h.fs, 42);
    defer basic.deinit(a);

    mail.info.bind_is_bind = true;
    mail.info.bind_close_time = 4_000_000_000;

    const reward_id: i32 = h.assets.tables.common_params.MailBindReward;
    try expect(reward_id > 0);
    const package = h.assets.tables.drop_package.getDataById(reward_id).?;
    // This shape needs both halves: a currency row into basic_info and at least
    // one inventory row, so the second save can fail after the first landed.
    var has_currency = false;
    var has_item = false;
    var it = package.DropPreview.map.iterator();
    while (it.next()) |entry| {
        const id = entry.key_ptr.*;
        const count = entry.value_ptr.*;
        if (id <= 0 or count <= 0) continue;
        if (id >= 1 and id <= 4) has_currency = true else has_item = true;
    }
    try expect(has_currency and has_item);

    const basic_path = "player/42/basic_info";
    const inv_path = try std.fmt.allocPrint(a, "player/42/{s}", .{@import("fs/InventoryInfo.zig").data_path});
    try @import("logic/component/comp_util.zig").saveStruct(&h.fs, basic.info, basic_path, a);
    try @import("logic/component/comp_util.zig").saveStruct(&h.fs, inv.info, inv_path, a);

    const coin_before = basic.info.attributes.coin;
    const cash_before = basic.info.attributes.cash_coin;
    const exp_before = basic.info.attributes.exp;
    const inv_len_before = inv.info.normal_items.len;
    const disk_basic_before = try h.loadPersisted(@import("fs/BasicInfo.zig"), basic_path) orelse return error.MissingBasic;
    const disk_inv_before = try h.loadPersisted(@import("fs/InventoryInfo.zig"), inv_path) orelse return error.MissingInv;

    // Only the inventory path breaks: basic_info writes normally.
    try h.breakWrites(inv_path);
    var first: Tx(pb.MailBindRewardRequest) = .{ .conn = h.conn, .rpc_id = 21, .message = .{}, .response = null };
    @import("network/handlers/mail.zig").onMailBindRewardRequest(
        &first, &mail, &inv, &basic, &h.fs, h.assets, h.alloc, io,
    ) catch |err| std.debug.print("SPLIT first handler error: {t}\n", .{err});
    const first_code: ?pb.ErrorCode = if (first.response) |r| r.ErrorCode else null;

    const disk_basic_after = try h.loadPersisted(@import("fs/BasicInfo.zig"), basic_path) orelse return error.MissingBasic;
    // breakWrites renames the file aside, so the last persisted copy lives at
    // its backup path; the live path is a directory at this point.
    const disk_inv_after = try h.loadPersisted(@import("fs/InventoryInfo.zig"), try h.backupPath(inv_path)) orelse
        return error.MissingInv;
    const basic_disk_changed = disk_basic_after.attributes.coin != disk_basic_before.attributes.coin or
        disk_basic_after.attributes.cash_coin != disk_basic_before.attributes.cash_coin or
        disk_basic_after.attributes.exp != disk_basic_before.attributes.exp;
    std.debug.print("SPLIT first_code={s} claim={} basic_disk_changed={} inv_disk_changed={} memory_coin_delta={d}\n", .{
        if (first_code) |c| @tagName(c) else "null",
        mail.info.bind_is_reward,
        basic_disk_changed,
        disk_inv_after.normal_items.len != disk_inv_before.normal_items.len,
        basic.info.attributes.coin - coin_before,
    });
    // The whole request is reported as a failure and must be free of side
    // effects - including the currency the first save already put on disk.
    try expect(first_code != null and first_code.? != .Success);
    try expect(!mail.info.bind_is_reward);
    try expect(!basic_disk_changed);
    try expect(disk_inv_after.normal_items.len == disk_inv_before.normal_items.len);
    try expect(basic.info.attributes.coin == coin_before);
    try expect(basic.info.attributes.cash_coin == cash_before);
    try expect(basic.info.attributes.exp == exp_before);
    try expect(inv.info.normal_items.len == inv_len_before);

    // The client retries after the I/O heals: exactly one package in total.
    try h.repairWrites(inv_path);
    const coin_retry_before = basic.info.attributes.coin;
    const cash_retry_before = basic.info.attributes.cash_coin;
    var second: Tx(pb.MailBindRewardRequest) = .{ .conn = h.conn, .rpc_id = 22, .message = .{}, .response = null };
    @import("network/handlers/mail.zig").onMailBindRewardRequest(
        &second, &mail, &inv, &basic, &h.fs, h.assets, h.alloc, io,
    ) catch |err| std.debug.print("SPLIT retry handler error: {t}\n", .{err});
    const retry_code: ?pb.ErrorCode = if (second.response) |r| r.ErrorCode else null;
    const total_coin = basic.info.attributes.coin - coin_before;
    const total_cash = basic.info.attributes.cash_coin - cash_before;
    std.debug.print("SPLIT retry_code={s} total_coin={d} total_cash={d} retry_coin={d} retry_cash={d}\n", .{
        if (retry_code) |c| @tagName(c) else "null",
        total_coin,
        total_cash,
        basic.info.attributes.coin - coin_retry_before,
        basic.info.attributes.cash_coin - cash_retry_before,
    });
    try expect(retry_code == .Success);
    // Exactly one package from first request to retry, not two.
    try expect(total_coin == 40000);
    try expect(total_cash == 60);

    // A reload must agree with the session: one package, claim spent.
    const reloaded_basic = try @import("logic/component/player/PlayerBasicComponent.zig").init(a, &h.fs, 42);
    const reloaded_inv = try @import("logic/component/player/PlayerInventoryComponent.zig").init(a, &h.fs, h.assets, 42);
    const reloaded_mail = try @import("logic/component/player/PlayerMailComponent.zig").init(a, &h.fs, 42);
    std.debug.print("SPLIT reload coin={d} cash={d} inv_len={d} claim={}\n", .{
        reloaded_basic.info.attributes.coin, reloaded_basic.info.attributes.cash_coin,
        reloaded_inv.info.normal_items.len, reloaded_mail.info.bind_is_reward,
    });
    try expect(reloaded_basic.info.attributes.coin == basic.info.attributes.coin);
    try expect(reloaded_basic.info.attributes.cash_coin == basic.info.attributes.cash_coin);
    try expect(reloaded_inv.info.normal_items.len == inv.info.normal_items.len);
    try expect(reloaded_mail.info.bind_is_reward);
}

// std.testing.allocator binds its leak bookkeeping to the allocator value,
// which changes whenever an allocator is returned from a struct field. Routing
// through a stable proxy keeps alloc and free on the same bookkeeping entry.
const ProxyAllocator = struct {
    child: std.mem.Allocator,

    fn allocator(self: *ProxyAllocator) std.mem.Allocator {
        return .{
            .ptr = self,
            .vtable = &.{
                .alloc = alloc,
                .resize = resize,
                .remap = remap,
                .free = free,
            },
        };
    }

    fn alloc(ctx: *anyopaque, len: usize, alignment: std.mem.Alignment, ra: usize) ?[*]u8 {
        const self: *ProxyAllocator = @ptrCast(@alignCast(ctx));
        return self.child.rawAlloc(len, alignment, ra);
    }

    fn resize(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ra: usize) bool {
        const self: *ProxyAllocator = @ptrCast(@alignCast(ctx));
        return self.child.rawResize(memory, alignment, new_len, ra);
    }

    fn remap(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ra: usize) ?[*]u8 {
        const self: *ProxyAllocator = @ptrCast(@alignCast(ctx));
        return self.child.rawRemap(memory, alignment, new_len, ra);
    }

    fn free(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, ra: usize) void {
        const self: *ProxyAllocator = @ptrCast(@alignCast(ctx));
        self.child.rawFree(memory, alignment, ra);
    }
};

fn check(ok: bool, comptime name: []const u8, args: anytype) !void {    if (!ok) {
        std.debug.print("CHECK-FAIL {s} ", .{name});
        std.debug.print("{any}\n", .{args});
    }
    try expect(ok);
}

// ---------------------------------------------------------------------------
// A. Empty package must not spend a one-time claim
// ---------------------------------------------------------------------------

test "mail bind reward: a package that resolves to nothing is rejected, not claimed" {
    const h = try Harness.init(std.testing.allocator);
    defer h.deinit(std.testing.allocator);
    const a = h.alloc.arena;

    var mail = try @import("logic/component/player/PlayerMailComponent.zig").init(a, &h.fs, 42);
    defer mail.deinit(a);
    var inv = try @import("logic/component/player/PlayerInventoryComponent.zig").init(a, &h.fs, h.assets, 42);
    defer inv.deinit(a);
    var basic = try @import("logic/component/player/PlayerBasicComponent.zig").init(a, &h.fs, 42);
    defer basic.deinit(a);

    mail.info.bind_is_bind = true;
    mail.info.bind_close_time = 4_000_000_000;

    // Baseline note (measured by the reversal control): mail.zig already
    // rejected empty packages through hasRewardItems before batch2, so this
    // path was never able to burn the claim. The test is kept as a guard;
    // the skin-trial path is the one that could, see below.
    const empty_id: i32 = 1001;
    try expect(h.assets.tables.drop_package.getDataById(empty_id) != null);
    const package = h.assets.tables.drop_package.getDataById(empty_id).?;
    try expect(package.DropPreview.map.count() == 0);
    h.assets.tables.common_params.MailBindReward = empty_id;

    const coin_before = basic.info.attributes.coin;
    const inv_len_before = inv.info.normal_items.len;
    var tx: Tx(pb.MailBindRewardRequest) = .{ .conn = h.conn, .rpc_id = 11, .message = .{}, .response = null };
    @import("network/handlers/mail.zig").onMailBindRewardRequest(
        &tx, &mail, &inv, &basic, &h.fs, h.assets, h.alloc, io,
    ) catch |err| std.debug.print("MAIL_EMPTY handler error: {t}\n", .{err});

    const code: ?pb.ErrorCode = if (tx.response) |r| r.ErrorCode else null;
    const claim_at_response = mail.info.bind_is_reward;
    std.debug.print("MAIL_EMPTY response={s} claim={} coin_delta={d} inv_delta={d}\n", .{
        if (code) |c| @tagName(c) else "null",
        claim_at_response,
        basic.info.attributes.coin - coin_before,
        @as(i64, @intCast(inv.info.normal_items.len)) - @as(i64, @intCast(inv_len_before)),
    });

    try expect(code != null and code.? != .Success);
    try expect(!claim_at_response);
    try expect(basic.info.attributes.coin == coin_before);
    try expect(inv.info.normal_items.len == inv_len_before);

    // The claim must also still be open on disk, so a reconnect can retry it.
    const reloaded = try @import("logic/component/player/PlayerMailComponent.zig").init(a, &h.fs, 42);
    try expect(!reloaded.info.bind_is_reward);
}

test "role skin trial reward: a package that resolves to nothing is rejected, not claimed" {
    const h = try Harness.init(std.testing.allocator);
    defer h.deinit(std.testing.allocator);
    const a = h.alloc.arena;

    var activity_extra = try @import("logic/component/player/PlayerActivityExtraComponent.zig").init(a, &h.fs, 42);
    defer activity_extra.deinit(a);
    var inv = try @import("logic/component/player/PlayerInventoryComponent.zig").init(a, &h.fs, h.assets, 42);
    defer inv.deinit(a);
    var basic = try @import("logic/component/player/PlayerBasicComponent.zig").init(a, &h.fs, 42);
    defer basic.deinit(a);
    basic.info.attributes.level = 8;

    const trial = h.assets.tables.role_skin_trial_info.getDataById(SKIN_TRIAL_ID).?;
    const empty_id: i32 = 1001;
    try expect(h.assets.tables.drop_package.getDataById(empty_id) != null);
    try expect(h.assets.tables.drop_package.getDataById(empty_id).?.DropPreview.map.count() == 0);
    // `items` is []const T, so the row cannot be edited in place. Point the
    // table at a one-row copy instead; the handler resolves via getDataById.
    const SkinTrial = @import("data/tables/RoleSkinTrialInfo.zig");
    var empty_row = trial;
    empty_row.DropId = empty_id;
    const shadow = try a.alloc(SkinTrial, 1);
    shadow[0] = empty_row;
    h.assets.tables.role_skin_trial_info.items = shadow;
    var shadow_index: std.array_hash_map.Auto(i32, usize) = .empty;
    try shadow_index.put(a, trial.Id, 0);
    h.assets.tables.role_skin_trial_info.index = shadow_index;
    std.debug.print("SKIN_EMPTY drop {d} -> {d}\n", .{ trial.DropId, empty_id });

    const cash_before = basic.info.attributes.cash_coin;
    const inv_len_before = inv.info.normal_items.len;
    var tx: Tx(pb.RoleSkinTrialRewardRequest) = .{ .conn = h.conn, .rpc_id = 12, .message = .{ .Id = SKIN_TRIAL_ID }, .response = null };
    @import("network/handlers/role_trial.zig").onRoleSkinTrialRewardRequest(
        &tx, &activity_extra, h.assets, &inv, &basic, &h.fs, h.alloc, io,
    ) catch |err| std.debug.print("SKIN_EMPTY handler error: {t}\n", .{err});

    const code: ?pb.ErrorCode = if (tx.response) |r| r.ErrorCode else null;
    const claimed = @import("fs/ActivityExtraInfo.zig").isRoleSkinTrialClaimed(activity_extra.info, SKIN_TRIAL_ID);
    std.debug.print("SKIN_EMPTY response={s} claimed={} cash_delta={d} inv_delta={d}\n", .{
        if (code) |c| @tagName(c) else "null",
        claimed,
        basic.info.attributes.cash_coin - cash_before,
        @as(i64, @intCast(inv.info.normal_items.len)) - @as(i64, @intCast(inv_len_before)),
    });

    try expect(code != null and code.? != .Success);
    try expect(!claimed);
    try expect(basic.info.attributes.cash_coin == cash_before);
    try expect(inv.info.normal_items.len == inv_len_before);
}

// ---------------------------------------------------------------------------
// B. Mid-loop allocation failure rolls back the already-applied half
// ---------------------------------------------------------------------------

fn findMixedPackage(assets: *const Assets) ?struct { id: i32, currency_id: i32, currency_count: i32, currency_at: usize, item_id: i32, item_at: usize } {
    // Deterministic order: DropPreview iterates its insertion order, and the
    // grant loop walks it in that order.
    for (assets.tables.drop_package.items) |package| {
        var cur: ?struct { id: i32, count: i32, at: usize } = null;
        var itm: ?struct { id: i32, at: usize } = null;
        var iterator = package.DropPreview.map.iterator();
        var at: usize = 0;
        while (iterator.next()) |entry| {
            const id = entry.key_ptr.*;
            const count = entry.value_ptr.*;
            at += 1;
            if (id <= 0 or count <= 0) continue;
            if (id >= 1 and id <= 4) {
                if (cur == null) cur = .{ .id = id, .count = count, .at = at };
            } else if (itm == null) {
                itm = .{ .id = id, .at = at };
            }
        }
        if (cur != null and itm != null) return .{
            .id = package.Id,
            .currency_id = cur.?.id,
            .currency_count = cur.?.count,
            .currency_at = cur.?.at,
            .item_id = itm.?.id,
            .item_at = itm.?.at,
        };
    }
    return null;
}

test "grant reward: an allocation failure mid-loop leaves memory and disk as before" {
    const h = try Harness.init(std.testing.allocator);
    defer h.deinit(std.testing.allocator);
    const a = h.alloc.arena;

    // The components live on std.testing.allocator, not on the harness arena:
    // InventoryInfo.addNormalItem hands the old slice straight back to gpa, and
    // an arena cannot free a single sub-slice.
    const gpa = std.testing.allocator;
    const InvComp = @import("logic/component/player/PlayerInventoryComponent.zig");
    const BasicComp = @import("logic/component/player/PlayerBasicComponent.zig");
    var inv = try InvComp.init(gpa, &h.fs, h.assets, 42);
    defer inv.deinit(gpa);
    var basic = try BasicComp.init(gpa, &h.fs, 42);
    defer basic.deinit(gpa);
    // Persist both stores once while I/O is healthy: the injection is about
    // allocation, not about a broken disk.
    const basic_path = "player/42/basic_info";
    try @import("logic/component/comp_util.zig").saveStruct(&h.fs, basic.info, basic_path, a);
    const inv_path = try std.fmt.allocPrint(a, "player/42/{s}", .{@import("fs/InventoryInfo.zig").data_path});
    try @import("logic/component/comp_util.zig").saveStruct(&h.fs, inv.info, inv_path, a);

    const mixed = findMixedPackage(h.assets) orelse return error.NoMixedPackage;
    std.debug.print("OOM package {d} currency {d}x{d}@{d} item {d}@{d}\n", .{
        mixed.id, mixed.currency_id, mixed.currency_count, mixed.currency_at, mixed.item_id, mixed.item_at,
    });
    try expect(mixed.item_at > mixed.currency_at);

    const cash_before = basic.info.attributes.cash_coin;
    const coin_before = basic.info.attributes.coin;
    const exp_before = basic.info.attributes.exp;
    const item_before = inv.info.normalItemCount(mixed.item_id);
    _ = .{ cash_before, coin_before, exp_before, item_before };

    // The arena stays healthy on purpose: only the gpa used for inventory rows
    // fails. addCurrency runs before any gpa allocation, so at fail_index = 0
    // the currency is already credited when addNormalItem fails - exactly the
    // half-applied state the rollback has to undo.
    var induced_count: usize = 0;
    var currency_rolled_back_at_first_alloc: bool = false;
    var fail_index: usize = 0;
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const fail_arena = arena_state.allocator();
    // One FailingAllocator per round, all backed by std.testing.allocator so
    // memory from any round is still releasable. fail_index moves because a
    // failed allocation does not advance alloc_index: reusing one instance
    // would keep failing at the same point after the first round.
    while (fail_index < 16) : (fail_index += 1) {
        var failing = std.testing.FailingAllocator.init(std.testing.allocator, .{ .fail_index = fail_index });

        inv.deinit(gpa);
        basic.deinit(gpa);
        inv = try InvComp.init(gpa, &h.fs, h.assets, 42);
        basic = try BasicComp.init(gpa, &h.fs, 42);
        const exp_at_start = basic.info.attributes.exp;
        const coin_at_start = basic.info.attributes.coin;
        const cash_at_start = basic.info.attributes.cash_coin;
        const item_at_start = inv.info.normalItemCount(mixed.item_id);
        var result_err: ?anyerror = null;
        @import("logic/helpers/reward.zig").grantReward(
            &h.fs, h.conn, io,
            .{ .gpa = failing.allocator(), .arena = fail_arena },
            h.assets, &inv, &basic, mixed.id,
        ) catch |err| {
            result_err = err;
        };
        if (result_err == null) {
            // A large enough index completes the grant; the next round reloads
            // from disk, so its persisted effect becomes that round's baseline.
            // (The pushes inside also allocate through the injected gpa, so
            // has_induced_failure can be set even on a completed round.)
            continue;
        }
        try expect(failing.has_induced_failure);
        induced_count += 1;
        // fail_index = 0 is the round that matters: addCurrency has already
        // credited the currency (it allocates nothing) and only the item
        // allocation fails, so this proves the currency half alone is undone.
        if (fail_index == 0) currency_rolled_back_at_first_alloc = true;
        const currency_paid_after_failure = switch (mixed.currency_id) {
            1 => basic.info.attributes.exp - exp_at_start,
            2 => basic.info.attributes.coin - coin_at_start,
            else => 0,
        };
        std.debug.print("OOM fail_index={d} err={s} allocations={d} currency_left={d} item_left={d}\n", .{
            fail_index,
            @errorName(result_err.?),
            failing.allocations,
            currency_paid_after_failure,
            inv.info.normalItemCount(mixed.item_id) - item_at_start,
        });
        // Layer 2: whatever half was applied must be gone again.
        try expect(basic.info.attributes.exp == exp_at_start);
        try expect(basic.info.attributes.coin == coin_at_start);
        try expect(basic.info.attributes.cash_coin == cash_at_start);
        try expect(inv.info.normalItemCount(mixed.item_id) == item_at_start);
    }
    // Layer 3: no failed attempt wrote anything. A completed round did persist
    // its grant, so the disk is compared with the live copy instead of with the
    // very first snapshot.
    const disk_basic = try h.loadPersisted(@import("fs/BasicInfo.zig"), basic_path) orelse return error.MissingBasic;
    const disk_inv = try h.loadPersisted(@import("fs/InventoryInfo.zig"), inv_path) orelse return error.MissingInv;
    std.debug.print("OOM induced={d} first_alloc_round={} disk coin={d} cash={d} exp={d} item={d} len={d}\n", .{
        induced_count, currency_rolled_back_at_first_alloc,
        disk_basic.attributes.coin, disk_basic.attributes.cash_coin, disk_basic.attributes.exp,
        disk_inv.normalItemCount(mixed.item_id), disk_inv.normal_items.len,
    });
    try expect(induced_count != 0);
    try expect(currency_rolled_back_at_first_alloc);
    // The disk copy must match the in-memory one that a restart would keep.
    try expect(disk_basic.attributes.coin == basic.info.attributes.coin);
    try expect(disk_basic.attributes.cash_coin == basic.info.attributes.cash_coin);
    try expect(disk_basic.attributes.exp == basic.info.attributes.exp);
    try expect(disk_inv.normalItemCount(mixed.item_id) == inv.info.normalItemCount(mixed.item_id));

    // Layer 4: replaying with a healthy allocator pays the package exactly once.
    // The inventory rows stay on std.testing.allocator so the defers at the top
    // free them; only the request arena is swapped in.
    const exp_replay = basic.info.attributes.exp;
    const coin_replay = basic.info.attributes.coin;
    const cash_replay = basic.info.attributes.cash_coin;
    const item_replay = inv.info.normalItemCount(mixed.item_id);
    var replay: ?anyerror = null;
    @import("logic/helpers/reward.zig").grantReward(
        &h.fs, h.conn, io,
        .{ .gpa = std.testing.allocator, .arena = h.alloc.arena },
        h.assets, &inv, &basic, mixed.id,
    ) catch |err| {
        replay = err;
    };
    try expect(replay == null);
    const currency_paid = switch (mixed.currency_id) {
        1 => basic.info.attributes.exp - exp_replay,
        2 => basic.info.attributes.coin - coin_replay,
        3 => basic.info.attributes.cash_coin - cash_replay,
        else => 0,
    };
    std.debug.print("OOM replay currency_paid={d} (expected {d}) item_paid={d} (expected >0)\n", .{
        currency_paid, mixed.currency_count, inv.info.normalItemCount(mixed.item_id) - item_replay,
    });
    try expect(currency_paid == mixed.currency_count);
    try expect(inv.info.normalItemCount(mixed.item_id) > item_replay);

    // Every push in this test went through std.testing.allocator; release the
    // queued frames so the test ends without a leak.
    try h.freeFrames(std.testing.allocator);
}

// ---------------------------------------------------------------------------
// E. hasResolvableItems must agree with resolveReward on every shipped package
// ---------------------------------------------------------------------------

test "hasResolvableItems agrees with resolveReward for every drop package" {
    const h = try Harness.init(std.testing.allocator);
    defer h.deinit(std.testing.allocator);
    const a = h.alloc.arena;
    const reward = @import("logic/helpers/reward.zig");
    const Item = reward.Item;

    // The claim-bearing handlers ask hasResolvableItems before spending the
    // claim; resolveReward is what actually pays. If the two ever disagree the
    // guard either burns a claim for nothing or refuses a real reward, so the
    // predicate is checked against the resolver on the shipped table rather
    // than argued from the code.
    var packages: usize = 0;
    var payable: usize = 0;
    var empty: usize = 0;
    var disagreements: usize = 0;
    var zero_id_paid: usize = 0;
    for (h.assets.tables.drop_package.items) |package| {
        packages += 1;
        var items: std.ArrayList(Item) = .empty;
        try reward.resolveReward(h.assets, package.Id, &items, a);

        // resolveReward drops ids <= 0 when it pays (grantReward skips them),
        // so the payable question is "does the list contain something a grant
        // would actually credit".
        var pays = false;
        for (items.items) |item| {
            if (item.id > 0 and item.count > 0) {
                pays = true;
                break;
            }
        }
        if (pays) payable += 1 else empty += 1;

        const guarded = reward.hasResolvableItems(h.assets, package.Id);
        if (guarded != pays) {
            disagreements += 1;
            if (disagreements <= 5) std.debug.print(
                "RESOLVABLE MISMATCH id={d} guarded={} pays={} preview={any}\n",
                .{ package.Id, guarded, pays, package.DropPreview.map.count() },
            );
        }

        // A key of 0 is skipped by resolveReward, so it must not make the
        // package look payable on its own.
        if (package.DropPreview.map.contains(0)) {
            var only_zero = true;
            var it = package.DropPreview.map.iterator();
            while (it.next()) |entry| {
                if (entry.key_ptr.* != 0) only_zero = false;
            }
            if (only_zero) zero_id_paid += 1;
        }
    }
    std.debug.print(
        "RESOLVABLE packages={d} payable={d} empty={d} disagreements={d} zero_key_only={d}\n",
        .{ packages, payable, empty, disagreements, zero_id_paid },
    );
    try expect(packages == h.assets.tables.drop_package.items.len);
    try expect(disagreements == 0);
}

// ---------------------------------------------------------------------------
// C. applyInfo is all-or-nothing
// ---------------------------------------------------------------------------
test "applyInfo: a failed write leaves the disk and the live info unchanged" {
    const h = try Harness.init(std.testing.allocator);
    defer h.deinit(std.testing.allocator);
    const a = h.alloc.arena;
    const Info = @import("fs/ActivityExtraInfo.zig");

    var comp = try @import("logic/component/player/PlayerActivityExtraComponent.zig").init(a, &h.fs, 42);
    defer comp.deinit(a);
    const path = "player/42/" ++ Info.data_path;

    // Persist the fixture while I/O is healthy.
    try comp.applyInfo(&h.fs, a, a, comp.info);

    try h.breakWrites(path);
    const before_ids = comp.info.role_skin_trial_claimed_ids.len;
    const next = try Info.withRoleSkinTrialClaimed(a, comp.info, SKIN_TRIAL_ID);
    var apply_err: ?anyerror = null;
    comp.applyInfo(&h.fs, a, a, next) catch |err| {
        apply_err = err;
    };
    const disk = try h.backupPath(path);
    const disk_text = try h.readPersisted(a, disk) orelse "";
    const disk_has_claim = std.mem.indexOf(u8, disk_text, ".role_skin_trial_claimed_ids = .{\n        81011304") != null or
        std.mem.indexOf(u8, disk_text, "81011304") != null;
    std.debug.print("APPLYINFO write failure err={s} memory_claimed={} disk_claimed={s} ids_before={d} ids_after={d}\n", .{
        if (apply_err) |e| @errorName(e) else "none",
        Info.isRoleSkinTrialClaimed(comp.info, SKIN_TRIAL_ID),
        if (disk_has_claim) "yes" else "no",
        before_ids,
        comp.info.role_skin_trial_claimed_ids.len,
    });
    // Layer 1/2: the call reports failure and memory keeps the old claim list.
    try expect(apply_err != null);
    try expect(!Info.isRoleSkinTrialClaimed(comp.info, SKIN_TRIAL_ID));
    try expect(comp.info.role_skin_trial_claimed_ids.len == before_ids);
    // Layer 3: the disk still holds the last successful copy.
    try expect(!disk_has_claim);

    // Layer 2b (the one that separates adopt-before-write from the fixed
    // order): what the session serializes must equal what the disk holds. A
    // component that adopted the new info before the write failed still looks
    // claimless above (the freed arena leaves an empty list), but its
    // serialization differs from the file.
    const memory_snapshot = try @import("fs/file_util.zig").serializeZon(a, comp.info);
    std.debug.print("APPLYINFO memory_vs_disk identical={} mem_len={d} disk_len={d}\n", .{
        std.mem.eql(u8, memory_snapshot, disk_text),
        memory_snapshot.len,
        disk_text.len,
    });
    try expect(std.mem.eql(u8, memory_snapshot, disk_text));

    // Layer 4: after the I/O heals, the same change applies once and reloads.
    try h.repairWrites(path);
    try comp.applyInfo(&h.fs, a, a, next);
    try expect(Info.isRoleSkinTrialClaimed(comp.info, SKIN_TRIAL_ID));
    const reloaded = try @import("logic/component/player/PlayerActivityExtraComponent.zig").init(a, &h.fs, 42);
    std.debug.print("APPLYINFO healed reload_claimed={}\n", .{Info.isRoleSkinTrialClaimed(reloaded.info, SKIN_TRIAL_ID)});
    try expect(Info.isRoleSkinTrialClaimed(reloaded.info, SKIN_TRIAL_ID));
}

test "applyInfo: an allocation failure while building the owned copy touches no disk" {
    const h = try Harness.init(std.testing.allocator);
    defer h.deinit(std.testing.allocator);
    const a = h.alloc.arena;
    const Info = @import("fs/ActivityExtraInfo.zig");

    var comp = try @import("logic/component/player/PlayerActivityExtraComponent.zig").init(a, &h.fs, 42);
    defer comp.deinit(a);
    const path = "player/42/" ++ Info.data_path;
    try comp.applyInfo(&h.fs, a, a, comp.info);
    const disk_before = try h.readPersisted(a, path) orelse return error.MissingExtra;

    const next = try Info.withRoleSkinTrialClaimed(a, comp.info, SKIN_TRIAL_ID);
    var failing = std.testing.FailingAllocator.init(std.testing.allocator, .{ .fail_index = 0 });
    var apply_err: ?anyerror = null;
    comp.applyInfo(&h.fs, failing.allocator(), a, next) catch |err| {
        apply_err = err;
    };
    const disk_after = try h.readPersisted(a, path) orelse return error.MissingExtra;
    std.debug.print("APPLYINFO oom err={s} disk_unchanged={} memory_claimed={}\n", .{
        if (apply_err) |e| @errorName(e) else "none",
        std.mem.eql(u8, disk_before, disk_after),
        Info.isRoleSkinTrialClaimed(comp.info, SKIN_TRIAL_ID),
    });
    try expect(apply_err != null);
    try expect(std.mem.eql(u8, disk_before, disk_after));
    try expect(!Info.isRoleSkinTrialClaimed(comp.info, SKIN_TRIAL_ID));
}
