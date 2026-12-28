const Connection = @This();
const std = @import("std");
const proto = @import("proto");
const common = @import("common");
const auth = @import("handlers/auth.zig");
const net_handlers = @import("handlers.zig");
const logic_handlers = @import("../logic/handlers.zig");
const time_handlers = @import("handlers/time.zig");

const log = std.log.scoped(.connection);

const Io = std.Io;
const State = @import("State.zig");
const Allocator = std.mem.Allocator;
const FileSystem = common.FileSystem;
const Message = @import("Message.zig");
const Assets = @import("../data/Assets.zig");
const EventQueue = @import("../logic/EventQueue.zig");
const DailyResetScheduler = @import("../logic/schedulers/DailyResetScheduler.zig");
const OwnedMessage = @import("../network.zig").OwnedMessage;
const OwnedFrame = @import("../network.zig").OwnedFrame;
const ConnectionHandle = @import("../network.zig").ConnectionHandle;
const SessionManager = @import("../network.zig").SessionManager;
const PlayerComponentStorage = @import("../logic/component/player/PlayerComponentStorage.zig");

outbound: *Io.Queue(OwnedFrame),
transport_work: *Io.Event,
session_key: ?[32]u8 = null,
seq: u32 = 0,
patches_sent: bool = false,

pub const GameplayState = struct {
    connection: Connection,
    state: ?State = null,
    claimed_player_id: ?i32 = null,

    pub fn init(handle: *ConnectionHandle) GameplayState {
        return .{
            .connection = .{
                .outbound = &handle.outbound,
                .transport_work = handle.transport_work,
            },
        };
    }
};

const gameplay_event_limit = 64;
const gameplay_time_limit_ns = 2 * std.time.ns_per_ms;

const request_response_table = blk: {
    @setEvalBranchQuota(100_000);

    const request_suffix = "Request";
    var table: [std.math.maxInt(u16)]?u16 = @splat(null);

    for (std.meta.declarations(proto.pb_desc)) |decl| {
        if (@hasDecl(@field(proto.pb_desc, decl.name), "msg_id")) {
            if (std.mem.endsWith(u8, decl.name, request_suffix)) {
                const response_name = decl.name[0 .. decl.name.len - request_suffix.len] ++ "Response";
                if (@hasDecl(proto.pb_desc, response_name)) {
                    if (@hasDecl(@field(proto.pb_desc, response_name), "msg_id")) {
                        table[@field(proto.pb_desc, decl.name).msg_id] = @field(proto.pb_desc, response_name).msg_id;
                    }
                }
            }
        }
    }

    break :blk table;
};

const msg_id_name_table = blk: {
    @setEvalBranchQuota(100_000);

    var table: [std.math.maxInt(u16)]?[]const u8 = @splat(null);

    for (std.meta.declarations(proto.pb_desc)) |decl| {
        if (@hasDecl(@field(proto.pb_desc, decl.name), "msg_id")) {
            table[@field(proto.pb_desc, decl.name).msg_id] = decl.name;
        }
    }

    break :blk table;
};

const GameplayWake = struct {
    inbound_ready: ?OwnedMessage = null,
    gameplay_deadline: bool = false,
    closed: bool = false,
};

const GameplaySelectResult = union(enum) {
    inbound_ready: (Io.QueueClosedError || Io.Cancelable)!OwnedMessage,
    gameplay_deadline: Io.Cancelable!void,
    closed: Io.Cancelable!void,
};

const GameplayBudget = struct {
    started_ns: i96,
    completed_events: usize = 0,

    fn init(started_ns: i96) GameplayBudget {
        return .{ .started_ns = started_ns };
    }

    fn canStart(budget: GameplayBudget, now_ns: i96) bool {
        if (budget.completed_events == 0) return true;
        return budget.completed_events < gameplay_event_limit and
            now_ns - budget.started_ns < gameplay_time_limit_ns;
    }

    fn complete(budget: *GameplayBudget) void {
        budget.completed_events += 1;
    }
};

fn waitForInbound(io: Io, handle: *ConnectionHandle) (Io.QueueClosedError || Io.Cancelable)!OwnedMessage {
    const message = try handle.inbound.getOne(io);
    handle.signalTransportWork(io);
    return message;
}

fn waitForDeadline(io: Io, delay_ms: i64) Io.Cancelable!void {
    const sleep_ms = if (delay_ms > 0) delay_ms else 0;
    try io.sleep(.fromMilliseconds(sleep_ms), .awake);
}

fn waitForClosed(io: Io, handle: *ConnectionHandle) Io.Cancelable!void {
    try handle.closed_event.wait(io);
}

fn applyGameplaySelectResult(wake: *GameplayWake, result: GameplaySelectResult) void {
    switch (result) {
        .inbound_ready => |frame_result| {
            wake.inbound_ready = frame_result catch |err| switch (err) {
                error.Canceled => return,
                error.Closed => {
                    wake.closed = true;
                    return;
                },
            };
        },
        .gameplay_deadline => |deadline_result| {
            deadline_result catch |err| switch (err) {
                error.Canceled => return,
            };
            wake.gameplay_deadline = true;
        },
        .closed => |closed_result| {
            closed_result catch |err| switch (err) {
                error.Canceled => return,
            };
            wake.closed = true;
        },
    }
}

fn waitGameplayWake(
    io: Io,
    handle: *ConnectionHandle,
    gpa: Allocator,
    gameplay_delay_ms: ?i64,
) (Io.ConcurrentError || Io.Cancelable)!GameplayWake {
    var buffer: [3]GameplaySelectResult = undefined;
    var select: Io.Select(GameplaySelectResult) = .init(io, &buffer);
    errdefer {
        while (select.cancel()) |result| {
            switch (result) {
                .inbound_ready => |message_result| {
                    if (message_result) |message| {
                        gpa.free(message.bytes);
                    } else |_| {}
                },
                .gameplay_deadline, .closed => {},
            }
        }
    }

    try select.concurrent(.inbound_ready, waitForInbound, .{ io, handle });
    if (gameplay_delay_ms) |delay_ms| {
        try select.concurrent(.gameplay_deadline, waitForDeadline, .{ io, delay_ms });
    }
    try select.concurrent(.closed, waitForClosed, .{ io, handle });

    const first = try select.await();

    var wake: GameplayWake = .{};
    applyGameplaySelectResult(&wake, first);
    while (select.cancel()) |extra| {
        applyGameplaySelectResult(&wake, extra);
    }

    return wake;
}

fn drainGameplayDeadlines(state: *State, gpa: Allocator, io: Io, now_ms: i64) bool {
    const clock: Io.Clock = .awake;
    var budget = GameplayBudget.init(clock.now(io).toNanoseconds());
    var scheduled_changed = false;

    const real_now_s = (Io.Clock.real).now(io).toSeconds();
    const real_now_ms = real_now_s * 1000;
    if (DailyResetScheduler.dailyDue(state.player_components.reset.info, real_now_s) and
        budget.canStart(clock.now(io).toNanoseconds()))
    {
        var event_queue: EventQueue = .{ .arena = state.arena.allocator() };
        var enqueued = true;
        event_queue.enqueue(.daily_reset_due, .{ .now_ms = real_now_ms }) catch |err| {
            std.log.scoped(.connection).err("failed to schedule daily reset: {t}", .{err});
            _ = state.arena.reset(.free_all);
            enqueued = false;
        };
        if (enqueued) {
            drainEventChain(state, gpa, io, &event_queue);
            budget.complete();
            scheduled_changed = true;
        }
    }

    if (DailyResetScheduler.weeklyDue(state.player_components.reset.info, real_now_s) and
        budget.canStart(clock.now(io).toNanoseconds()))
    {
        var event_queue: EventQueue = .{ .arena = state.arena.allocator() };
        var enqueued = true;
        event_queue.enqueue(.weekly_reset_due, .{ .now_ms = real_now_ms }) catch |err| {
            std.log.scoped(.connection).err("failed to schedule weekly reset: {t}", .{err});
            _ = state.arena.reset(.free_all);
            enqueued = false;
        };
        if (enqueued) {
            drainEventChain(state, gpa, io, &event_queue);
            budget.complete();
            scheduled_changed = true;
        }
    }

    if (state.dirty_saves.isDue(now_ms) and budget.canStart(clock.now(io).toNanoseconds())) {
        var event_queue: EventQueue = .{ .arena = state.arena.allocator() };
        if (state.dirty_saves.enqueueDue(&event_queue, now_ms)) |dirty_due| {
            if (dirty_due) {
                drainEventChain(state, gpa, io, &event_queue);
                budget.complete();
                scheduled_changed = true;
            }
        } else |err| {
            std.log.scoped(.connection).err("failed to schedule dirty save: {t}", .{err});
            _ = state.arena.reset(.free_all);
        }
    }

    if (state.scene) |*scene| {
        if (!budget.canStart(clock.now(io).toNanoseconds())) return scheduled_changed;

        if (time_handlers.expiringTimeStops(scene, io)) scheduled_changed = true;

        var buffs_ready = true;
        state.buff_timers.ensureInitialized(
            gpa,
            scene,
            state.assets,
            now_ms,
        ) catch |err| {
            std.log.scoped(.connection).err("failed to initialize buff timers: {t}", .{err});
            buffs_ready = false;
        };

        if (buffs_ready and
            buffDeadlineDue(&state.buff_timers, now_ms) and
            budget.canStart(clock.now(io).toNanoseconds()))
        {
            var event_queue: EventQueue = .{ .arena = state.arena.allocator() };
            event_queue.enqueue(.buff_timers_due, .{ .now_ms = now_ms }) catch |err| {
                std.log.scoped(.connection).err("failed to schedule buff timer: {t}", .{err});
                _ = state.arena.reset(.free_all);
                buffs_ready = false;
            };
            if (buffs_ready) {
                drainEventChain(state, gpa, io, &event_queue);
                budget.complete();
                scheduled_changed = true;
            }
        }

        if (deadlineDue(scene.fsm_wakes.nextWakeDelayMs(now_ms)) and
            budget.canStart(clock.now(io).toNanoseconds()))
        {
            var event_queue: EventQueue = .{ .arena = state.arena.allocator() };
            event_queue.enqueue(.fsm_wake, .{ .now_ms = now_ms }) catch |err| {
                std.log.scoped(.connection).err("failed to schedule FSM work: {t}", .{err});
                _ = state.arena.reset(.free_all);
                return scheduled_changed;
            };
            drainEventChain(state, gpa, io, &event_queue);
            budget.complete();
            scheduled_changed = true;
        }

        if (now_ms >= state.quest_next_tick_ms and
            budget.canStart(clock.now(io).toNanoseconds()))
        {
            state.quest_next_tick_ms = now_ms + 500;
            var event_queue: EventQueue = .{ .arena = state.arena.allocator() };
            event_queue.enqueue(.quest_tick, .{ .now_ms = now_ms }) catch |err| {
                std.log.scoped(.connection).err("failed to schedule quest tick: {t}", .{err});
                _ = state.arena.reset(.free_all);
                return scheduled_changed;
            };
            drainEventChain(state, gpa, io, &event_queue);
            budget.complete();
            scheduled_changed = true;
        }

        if (now_ms >= state.keepalive_next_ms and
            budget.canStart(clock.now(io).toNanoseconds()))
        {
            state.keepalive_next_ms = now_ms + 10_000;
            const rtc: Io.Clock = .real;
            const real_now = rtc.now(io).toMilliseconds();
            state.conn.push(gpa, io, proto.pb.TimeCheckNotify{
                .ClientTime = 0,
                .ServerTime = real_now,
                .ServerCombatTime = real_now,
                .ServerStopTime = real_now,
                .ServerFlowTimestamp = scene.scene_time.currentFlowTimestamp(now_ms),
            }) catch |err| {
                std.log.scoped(.connection).err("failed to push keepalive: {t}", .{err});
            };
            budget.complete();
            scheduled_changed = true;
        }

        if (deadlineDue(scene.pendingUpdateWakeDelayMs()) and
            budget.canStart(clock.now(io).toNanoseconds()))
        {
            var event_queue: EventQueue = .{ .arena = state.arena.allocator() };
            event_queue.enqueue(.scene_pending_updates, .{ .now_ms = now_ms }) catch |err| {
                std.log.scoped(.connection).err("failed to schedule scene pending updates: {t}", .{err});
                _ = state.arena.reset(.free_all);
                return scheduled_changed;
            };
            drainEventChain(state, gpa, io, &event_queue);
            budget.complete();
            scheduled_changed = true;
        }

        while (buffs_ready and
            buffDeadlineDue(&state.buff_timers, now_ms) and
            budget.canStart(clock.now(io).toNanoseconds()))
        {
            var event_queue: EventQueue = .{ .arena = state.arena.allocator() };
            event_queue.enqueue(.buff_timers_due, .{ .now_ms = now_ms }) catch |err| {
                std.log.scoped(.connection).err("failed to continue buff timers: {t}", .{err});
                _ = state.arena.reset(.free_all);
                break;
            };
            drainEventChain(state, gpa, io, &event_queue);
            budget.complete();
            scheduled_changed = true;
        }
    }

    return scheduled_changed;
}

fn drainEventChain(state: *State, gpa: Allocator, io: Io, event_queue: *EventQueue) void {
    logic_handlers.drainEventQueueBestEffort(event_queue, state, gpa, io);
    _ = state.arena.reset(.free_all);
}

fn buffDeadlineDue(scheduler: *const @import("../logic/schedulers/BuffTimerScheduler.zig"), now_ms: i64) bool {
    const due_ms = scheduler.peekDueMs() orelse return false;
    return due_ms <= now_ms;
}

fn deadlineDue(delay_ms: ?i64) bool {
    return if (delay_ms) |delay| delay <= 0 else false;
}

fn nextGameplayWakeDelayMs(state: ?*const State, now_ms: i64, real_now_ms: i64) ?i64 {
    const s = state orelse return null;
    const scene = if (s.scene) |*scene| scene else null;
    var delay = gameplayWakeDelayMs(
        if (scene != null) s.buff_timers.nextWakeDelayMs(now_ms) else null,
        if (scene) |active_scene| active_scene.fsm_wakes.nextWakeDelayMs(now_ms) else null,
        if (scene) |active_scene| active_scene.pendingUpdateWakeDelayMs() else null,
        s.dirty_saves.nextWakeDelayMs(now_ms),
    );
    const reset_delay = DailyResetScheduler.nextWakeDelayMs(
        s.player_components.reset.info,
        real_now_ms,
    );
    if (reset_delay) |rd| delay = if (delay) |current| @min(current, rd) else rd;
    if (scene != null) {
        const quest_delay = @max(s.quest_next_tick_ms - now_ms, 0);
        delay = if (delay) |current| @min(current, quest_delay) else quest_delay;
        const keepalive_delay = @max(s.keepalive_next_ms - now_ms, 0);
        delay = if (delay) |current| @min(current, keepalive_delay) else keepalive_delay;
    }
    return delay;
}

fn gameplayWakeDelayMs(
    buff_delay_ms: ?i64,
    fsm_delay_ms: ?i64,
    pending_update_delay_ms: ?i64,
    dirty_delay_ms: ?i64,
) ?i64 {
    var delay_ms: ?i64 = null;
    for ([_]?i64{ buff_delay_ms, fsm_delay_ms, pending_update_delay_ms, dirty_delay_ms }) |candidate| {
        if (candidate) |delay| delay_ms = if (delay_ms) |current| @min(current, delay) else delay;
    }
    return delay_ms;
}

pub fn runGameplay(
    io: Io,
    handle: *ConnectionHandle,
    session_manager: *SessionManager,
    gpa: Allocator,
    fs: *FileSystem,
    assets: *const Assets,
    gameplay: *GameplayState,
) void {
    var player_id: ?i32 = null;
    var enter: bool = false;
    var pending_reconnect: ?auth.PendingReconnect = null;

    while (true) {
        const wait_now_ms = (Io.Clock.awake).now(io).toMilliseconds();
        const real_now_ms = (Io.Clock.real).now(io).toMilliseconds();
        const state_ptr: ?*const State = if (gameplay.state) |*s| s else null;
        const wake = waitGameplayWake(
            io,
            handle,
            gpa,
            nextGameplayWakeDelayMs(state_ptr, wait_now_ms, real_now_ms),
        ) catch |err| {
            log.err("failed to wait for gameplay work: {t}", .{err});
            break;
        };

        if (wake.closed) {
            if (wake.inbound_ready) |message| gpa.free(message.bytes);
            return;
        }

        if (wake.inbound_ready) |owned_message| {
            defer gpa.free(owned_message.bytes);

            var reader = Io.Reader.fixed(owned_message.bytes);
            var ready_message = Message.decode(&reader) catch |err| {
                log.err("failed to decode application message: {t}, disconnecting", .{err});
                return;
            };
            if (gameplay.connection.session_key) |key| ready_message.decrypt(key);

            if (gameplay.state) |*s| {
                net_handlers.dispatchMessage(s, gpa, io, ready_message) catch |err| switch (err) {
                    error.HandlerNotFound => {
                        if (std.meta.activeTag(ready_message.header) == .request) {
                            if (request_response_table[ready_message.header.getMessageId()]) |response_id| {
                                gameplay.connection.respondWithMessageId(
                                    gpa,
                                    io,
                                    ready_message.header.request.rpc_id,
                                    response_id,
                                    proto.pb.HeartbeatResponse{},
                                ) catch |send_err| switch (send_err) {
                                    error.Closed, error.Canceled => return,
                                    else => {},
                                };
                            }
                        }

                        const msg_id = ready_message.header.getMessageId();
                        const tag = std.meta.activeTag(ready_message.header);
                        const rpc = switch (ready_message.header) {
                            .request => |r| r.rpc_id,
                            .response => |r| r.rpc_id,
                            else => 0,
                        };
                        if (msg_id_name_table[msg_id]) |name| {
                            log.warn("no handler for {s} (msg_id: {d}) kind {s} rpc {d}", .{ name, msg_id, @tagName(tag), rpc });
                        } else {
                            var hex_buf: [1400]u8 = undefined;
                            const hex = std.fmt.bufPrint(&hex_buf, "{x}", .{ready_message.payload}) catch "?";
                            log.warn("no handler for unknown message (msg_id: {d}) kind {s} rpc {d} len {d} hex {s}", .{ msg_id, @tagName(tag), rpc, ready_message.payload.len, hex });
                        }
                    },
                    error.Closed, error.Canceled => return,
                    else => {
                        log.err("failed to dispatch application message: {t}, disconnecting", .{err});
                        return;
                    },
                };
                _ = s.arena.reset(.free_all);
            } else {
                auth.handleAuthGroupRequest(
                    ready_message,
                    &gameplay.connection,
                    fs,
                    gpa,
                    io,
                    &player_id,
                    &enter,
                    &pending_reconnect,
                ) catch |err| {
                    log.err("failed to handle auth request: {t}, disconnecting", .{err});
                    return;
                };

                if (enter) if (player_id) |id| { // Auth step finished. Initialize the state.
                    session_manager.acquire(io, gpa, handle, id) catch |err| {
                        log.err("failed to acquire player session: {t}, disconnecting", .{err});
                        return;
                    };
                    gameplay.claimed_player_id = id;
                    handle.markAuthenticated(io);

                    if (pending_reconnect) |reconnect| {
                        gameplay.connection.respond(gpa, io, reconnect.rpc_id, proto.pb.ReconnectResponse{
                            .ErrorCode = .Success,
                            .LastRecvSeqNo = reconnect.last_server_seq_no,
                            .Timestamp = Io.Clock.real.now(fs.io).toMilliseconds(),
                        }) catch |err| {
                            log.err("failed to send reconnect response: {t}, disconnecting", .{err});
                            return;
                        };
                        pending_reconnect = null;
                        // The client process keeps its JS runtime across a network
                        // reconnect, so the join-scene patches it already received
                        // must not be pushed again (they are large enough to stall
                        // the ordered KCP stream and delay heartbeat responses).
                        gameplay.connection.patches_sent = true;
                    }

                    const player_components = PlayerComponentStorage.init(gpa, fs, assets, id) catch |err| {
                        log.err("failed to init player component storage: {t}, disconnecting", .{err});
                        return;
                    };

                    gameplay.state = .init(
                        gpa,
                        fs,
                        &gameplay.connection,
                        assets,
                        player_components,
                        id,
                    );

                    var event_queue: EventQueue = .{ .arena = gameplay.state.?.arena.allocator() };
                    event_queue.enqueue(.enter_game, .{}) catch |err| {
                        log.err("failed to enqueue enter game event: {t}, disconnecting", .{err});
                        return;
                    };

                    logic_handlers.drainEventQueue(&event_queue, &gameplay.state.?, gpa, io) catch |err| {
                        log.err("failed to execute initial event chain: {t}, disconnecting", .{err});
                        return;
                    };
                    _ = gameplay.state.?.arena.reset(.free_all);
                };
            }
        }

        if (wake.gameplay_deadline) {
            if (gameplay.state) |*s| {
                _ = drainGameplayDeadlines(s, gpa, io, (Io.Clock.awake).now(io).toMilliseconds());
            }
        }
    }
}

pub fn nextSeqNo(conn: *Connection) u32 {
    conn.seq += 1;
    return conn.seq;
}

fn enqueue(conn: *Connection, gpa: Allocator, io: Io, header: Message.Header, message: anytype) !void {
    const bytes = try Message.encodeAlloc(header, message, gpa, conn.session_key);
    errdefer gpa.free(bytes);
    try conn.outbound.putOne(io, .{ .bytes = bytes });
    conn.transport_work.set(io);
}

pub fn push(conn: *Connection, gpa: Allocator, io: Io, message: anytype) !void {
    const name = @typeName(@TypeOf(message))[3..];
    if (!@hasDecl(proto.pb_desc, name)) {
        // Verified 2026-12-21: on every EXISTING call site this branch is
        // comptime-eliminated (the generic's `name` is a comptime constant and
        // the declaration is present) - an unconditional std.debug.print placed
        // here still produced no string in the artifact. But do not read that as
        // "a mismatch is a compile error": with the real proto module and
        // ReleaseSafe, a NAME pb_desc lacks COMPILES and silently no-ops here
        // (proven by probe), while a name it has but whose type lacks `msg_id`
        // is a compile error at the `@field` below. Case A has no runtime signal,
        // so the only guard is the compile-time list in
        // tests/connection_types.zig - add every new pushed type there.
        return;
    }

    const header: Message.Header.Push = .{
        .seq_no = conn.nextSeqNo(),
        .msg_id = @field(proto.pb_desc, name).msg_id,
    };

    try conn.enqueue(gpa, io, .{ .push = header }, message);
}

pub fn respond(conn: *Connection, gpa: Allocator, io: Io, rpc_id: u16, response: anytype) !void {
    const name = @typeName(@TypeOf(response))[3..];
    if (!@hasDecl(proto.pb_desc, name)) {
        // Verified 2026-12-21 with the real proto module and ReleaseSafe:
        //   A) a NAME pb_desc lacks  -> COMPILES and silently no-ops at runtime
        //      (`@hasDecl` is false, early return, no log, no frame). There is
        //      no runtime signal at all for this case.
        //   B) a name pb_desc HAS but whose type lacks `msg_id` -> COMPILE ERROR
        //      at the `@field(...).msg_id` below (proven: ActPb_DGs, a nested
        //      payload type that is declared but has no msg_id).
        // So case A can only be caught by a compile-time assertion listing every
        // pushed/responded type: tests/connection_types.zig. Add a new type there
        // when you add a call site, or a typo will ship silently.
        return;
    }
    try conn.respondWithMessageId(gpa, io, rpc_id, @field(proto.pb_desc, name).msg_id, response);
}

fn respondWithMessageId(conn: *Connection, gpa: Allocator, io: Io, rpc_id: u16, message_id: u16, response: anytype) !void {
    const header: Message.Header.Response = .{
        .rpc_id = rpc_id,
        .seq_no = conn.nextSeqNo(),
        .msg_id = message_id,
    };
    try conn.enqueue(gpa, io, .{ .response = header }, response);
}

pub fn respondRaw(conn: *Connection, gpa: Allocator, io: Io, rpc_id: u16, message_id: u16, payload: []const u8) !void {
    const header: Message.Header.Response = .{
        .rpc_id = rpc_id,
        .seq_no = conn.nextSeqNo(),
        .msg_id = message_id,
    };
    const bytes = try Message.encodeRawAlloc(.{ .response = header }, payload, gpa, conn.session_key);
    errdefer gpa.free(bytes);
    try conn.outbound.putOne(io, .{ .bytes = bytes });
    conn.transport_work.set(io);
}

fn decodeOwnedFrame(frame: OwnedFrame, key: ?[32]u8) !Message {
    var reader = Io.Reader.fixed(frame.bytes[3..]);
    var message = try Message.decode(&reader);
    if (key) |session_key| message.decrypt(session_key);
    return message;
}

test "connection queues owned push and response frames in sequence order" {
    var outbound_buffer: [4]OwnedFrame = undefined;
    var outbound = Io.Queue(OwnedFrame).init(&outbound_buffer);
    var transport_work: Io.Event = .unset;
    var conn: Connection = .{
        .outbound = &outbound,
        .transport_work = &transport_work,
    };

    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const content = try arena.allocator().dupe(u8, "owned after arena reset");
    try conn.push(std.testing.allocator, std.testing.io, proto.pb.JSPatchNotify{ .Content = content });
    _ = arena.reset(.free_all);
    try conn.respond(std.testing.allocator, std.testing.io, 77, proto.pb.HeartbeatResponse{});
    try conn.respondWithMessageId(std.testing.allocator, std.testing.io, 88, 1234, proto.pb.HeartbeatResponse{});

    const push_frame = try outbound.getOne(std.testing.io);
    defer std.testing.allocator.free(push_frame.bytes);
    const response_frame = try outbound.getOne(std.testing.io);
    defer std.testing.allocator.free(response_frame.bytes);
    const fallback_frame = try outbound.getOne(std.testing.io);
    defer std.testing.allocator.free(fallback_frame.bytes);

    const push_message = try decodeOwnedFrame(push_frame, null);
    const response_message = try decodeOwnedFrame(response_frame, null);
    const fallback_message = try decodeOwnedFrame(fallback_frame, null);
    try std.testing.expectEqual(@as(u32, 1), push_message.header.getSeqNo());
    try std.testing.expectEqual(@as(u32, 2), response_message.header.getSeqNo());
    try std.testing.expectEqual(@as(u32, 3), fallback_message.header.getSeqNo());
    try std.testing.expectEqual(@as(u16, 77), response_message.header.response.rpc_id);
    try std.testing.expectEqual(@as(u16, 88), fallback_message.header.response.rpc_id);
    try std.testing.expectEqual(@as(u16, 1234), fallback_message.header.response.msg_id);

    var decode_arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer decode_arena.deinit();
    var payload_reader = Io.Reader.fixed(push_message.payload);
    const notify = try proto.decodeMessage(
        &payload_reader,
        decode_arena.allocator(),
        proto.pb.JSPatchNotify,
        proto.pb_desc,
    );
    try std.testing.expectEqualStrings("owned after arena reset", notify.Content);
}

test "queued proto key response retains the old key boundary" {
    var outbound_buffer: [2]OwnedFrame = undefined;
    var outbound = Io.Queue(OwnedFrame).init(&outbound_buffer);
    var transport_work: Io.Event = .unset;
    var conn: Connection = .{
        .outbound = &outbound,
        .transport_work = &transport_work,
    };

    try conn.respond(std.testing.allocator, std.testing.io, 9, proto.pb.ProtoKeyResponse{
        .Type = 2,
        .Key = "unencrypted",
    });

    const session_key: [32]u8 = @splat(0x5a);
    conn.session_key = session_key;
    try conn.push(std.testing.allocator, std.testing.io, proto.pb.JSPatchNotify{ .Content = "encrypted" });

    const key_frame = try outbound.getOne(std.testing.io);
    defer std.testing.allocator.free(key_frame.bytes);
    const encrypted_frame = try outbound.getOne(std.testing.io);
    defer std.testing.allocator.free(encrypted_frame.bytes);

    const key_message = try decodeOwnedFrame(key_frame, null);
    const encrypted_message = try decodeOwnedFrame(encrypted_frame, session_key);
    try std.testing.expectEqual(@as(u32, 1), key_message.header.getSeqNo());
    try std.testing.expectEqual(@as(u32, 2), encrypted_message.header.getSeqNo());

    var decode_arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer decode_arena.deinit();
    var key_payload_reader = Io.Reader.fixed(key_message.payload);
    const key_response = try proto.decodeMessage(
        &key_payload_reader,
        decode_arena.allocator(),
        proto.pb.ProtoKeyResponse,
        proto.pb_desc,
    );
    try std.testing.expectEqualStrings("unencrypted", key_response.Key);

    var payload_reader = Io.Reader.fixed(encrypted_message.payload);
    const notify = try proto.decodeMessage(
        &payload_reader,
        decode_arena.allocator(),
        proto.pb.JSPatchNotify,
        proto.pb_desc,
    );
    try std.testing.expectEqualStrings("encrypted", notify.Content);
}

test "closing a full outbound queue wakes and releases its producer" {
    var outbound_buffer: [1]OwnedFrame = undefined;
    var outbound = Io.Queue(OwnedFrame).init(&outbound_buffer);
    var transport_work: Io.Event = .unset;
    var conn: Connection = .{
        .outbound = &outbound,
        .transport_work = &transport_work,
    };
    try conn.push(std.testing.allocator, std.testing.io, proto.pb.JSPatchNotify{ .Content = "queued" });

    const Producer = struct {
        fn run(connection: *Connection) !void {
            try connection.push(std.testing.allocator, std.testing.io, proto.pb.JSPatchNotify{ .Content = "blocked" });
        }
    };
    const args = .{&conn};
    var producer = std.testing.io.concurrent(Producer.run, args) catch
        std.testing.io.async(Producer.run, args);

    outbound.close(std.testing.io);
    try std.testing.expectError(error.Closed, producer.await(std.testing.io));

    const queued = try outbound.getOne(std.testing.io);
    std.testing.allocator.free(queued.bytes);
    try std.testing.expectError(error.Closed, outbound.getOne(std.testing.io));
}

test "gameplay wake preserves simultaneous completions" {
    var gameplay: GameplayWake = .{};
    const message: OwnedMessage = .{ .bytes = undefined };
    applyGameplaySelectResult(&gameplay, .{ .inbound_ready = message });
    applyGameplaySelectResult(&gameplay, .{ .gameplay_deadline = {} });
    try std.testing.expect(gameplay.inbound_ready != null);
    try std.testing.expect(gameplay.gameplay_deadline);
    try std.testing.expect(!gameplay.closed);
}

test "canceled gameplay waits do not become wake reasons" {
    var gameplay: GameplayWake = .{};
    applyGameplaySelectResult(&gameplay, .{ .inbound_ready = error.Canceled });
    applyGameplaySelectResult(&gameplay, .{ .gameplay_deadline = error.Canceled });
    applyGameplaySelectResult(&gameplay, .{ .closed = error.Canceled });
    try std.testing.expect(gameplay.inbound_ready == null);
    try std.testing.expect(!gameplay.gameplay_deadline);
    try std.testing.expect(!gameplay.closed);
}

test "gameplay queue and explicit closure are terminal" {
    var queue_closed: GameplayWake = .{};
    applyGameplaySelectResult(&queue_closed, .{ .inbound_ready = error.Closed });
    try std.testing.expect(queue_closed.closed);
    var event_closed: GameplayWake = .{};
    applyGameplaySelectResult(&event_closed, .{ .closed = {} });
    try std.testing.expect(event_closed.closed);
}

test "gameplay deadline remains independent from inbound messages" {
    var gameplay_only: GameplayWake = .{};
    applyGameplaySelectResult(&gameplay_only, .{ .gameplay_deadline = {} });
    try std.testing.expect(gameplay_only.gameplay_deadline);
}

test "gameplay budget always starts one chain and then enforces both limits" {
    var timed = GameplayBudget.init(100);
    try std.testing.expect(timed.canStart(100 + gameplay_time_limit_ns));
    timed.complete();
    try std.testing.expect(timed.canStart(100 + gameplay_time_limit_ns - 1));
    try std.testing.expect(!timed.canStart(100 + gameplay_time_limit_ns));

    var counted = GameplayBudget.init(0);
    while (counted.completed_events < gameplay_event_limit) counted.complete();
    try std.testing.expect(!counted.canStart(0));
}

test "gameplay wake selects the earliest exact deadline" {
    try std.testing.expectEqual(@as(?i64, 0), gameplayWakeDelayMs(50, 0, 1_000, 30_000));
    try std.testing.expectEqual(@as(?i64, 25), gameplayWakeDelayMs(50, 100, null, 25));
    try std.testing.expectEqual(@as(?i64, 50), gameplayWakeDelayMs(50, 100, 1_000, null));
    try std.testing.expectEqual(@as(?i64, 1_000), gameplayWakeDelayMs(null, null, 1_000, 30_000));
    try std.testing.expect(gameplayWakeDelayMs(null, null, null, null) == null);
}
