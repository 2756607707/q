const std = @import("std");
const proto = @import("proto");
const State = @import("State.zig");
const Message = @import("Message.zig");
const Connection = @import("Connection.zig");
const EventQueue = @import("../logic/EventQueue.zig");
const logic_handlers = @import("../logic/handlers.zig");

const Io = std.Io;

const log = std.log.scoped(.net_handler);

const net_namespaces: []const type = &.{
    @import("handlers/player.zig"),
    @import("handlers/profile.zig"),
    @import("handlers/scene.zig"),
    @import("handlers/formation.zig"),
    @import("handlers/weapon.zig"),
    @import("handlers/guide.zig"),
    @import("handlers/role_illustrated.zig"),
    @import("handlers/adventure.zig"),
    @import("handlers/quest.zig"),
    @import("handlers/map.zig"),
    @import("handlers/teleport.zig"),
    @import("handlers/explore.zig"),
    @import("handlers/voxel.zig"),
    @import("handlers/settings.zig"),
    @import("handlers/mail.zig"),
    @import("handlers/access_path.zig"),
    @import("handlers/loading.zig"),
    @import("handlers/music.zig"),
    @import("handlers/direct_train.zig"),
    @import("handlers/lord_gym.zig"),
    @import("handlers/tower.zig"),
    @import("handlers/battle_pass.zig"),
    @import("handlers/fishing.zig"),
    @import("handlers/rhythm.zig"),
    @import("handlers/trap_defense.zig"),
    @import("handlers/condition_group.zig"),
    @import("handlers/track_moon.zig"),
    @import("handlers/activity_rewards.zig"),
    @import("handlers/abyss.zig"),
    @import("handlers/activity_signs.zig"),
    @import("handlers/combat.zig"),
    @import("handlers/role.zig"),
    @import("handlers/role_growth.zig"),
    @import("handlers/chat.zig"),
    @import("handlers/friend.zig"),
    @import("handlers/damage.zig"),
    @import("handlers/flow.zig"),
    @import("handlers/buff.zig"),
    @import("handlers/time.zig"),
    @import("handlers/skin.zig"),
    @import("handlers/inventory.zig"),
    @import("handlers/motor.zig"),
    @import("handlers/gacha.zig"),
    @import("handlers/minimal.zig"),
    @import("handlers/echo.zig"),
    @import("handlers/echo/caught.zig"),
    @import("handlers/echo/presets.zig"),
    @import("handlers/echo/upgrade.zig"),
    @import("handlers/echo/calabash.zig"),
    @import("handlers/echo/refine.zig"),
    @import("handlers/echo/manage.zig"),
    @import("handlers/echo/projector.zig"),
    @import("handlers/camera.zig"),
    @import("handlers/mecha.zig"),
    @import("handlers/activity.zig"),
    @import("handlers/remaining_misc.zig"),
    @import("handlers/achievement.zig"),
    @import("handlers/month_card.zig"),
    @import("handlers/photo_memory.zig"),
    @import("handlers/role_develop.zig"),
    @import("handlers/pay_info.zig"),
    @import("handlers/pay_shop.zig"),
    @import("handlers/forge.zig"),
    @import("handlers/exchange.zig"),
    @import("handlers/economy40.zig"),
    @import("handlers/honami.zig"),
    @import("handlers/honami4.zig"),
    @import("handlers/doll.zig"),
    @import("handlers/liveness.zig"),
    @import("handlers/slash_tower.zig"),
    @import("handlers/sheriff.zig"),
    @import("handlers/wandering_trails.zig"),
    @import("handlers/activity_extra40.zig"),
    @import("handlers/travel_progression.zig"),
    @import("handlers/ciaccona40.zig"),
    @import("handlers/newtower40.zig"),
    @import("handlers/turntable40.zig"),
    @import("handlers/dungeon40.zig"),
    @import("handlers/red_name.zig"),
    @import("handlers/outer_pushes.zig"),
    @import("handlers/phone.zig"),
    @import("handlers/tags40.zig"),
    @import("handlers/infodisplay40.zig"),
    @import("handlers/foundation.zig"),
    @import("handlers/hold_hand.zig"),
    @import("handlers/simple_combat.zig"),
    @import("handlers/level_play.zig"),
    @import("handlers/dart.zig"),
};

pub fn Transaction(comptime T: type) type {
    return struct {
        pub const MessagePB = T;

        pub const Response = blk: {
            const message_name = @typeName(T)[3..];
            if (!(std.mem.endsWith(u8, message_name, "Request"))) break :blk void;
            const response_name = message_name[0 .. message_name.len - 7] ++ "Response";
            if (!@hasDecl(proto.pb, response_name)) break :blk void;
            break :blk @field(proto.pb, response_name);
        };

        conn: *Connection,
        message: T,
        response: ?Response,

        pub fn respond(txn: *@This(), response: Response) void {
            // A second respond is a handler bug, not a reason to kill the whole
            // process for every connected player: keep the first response (it is
            // already the one the client is waiting on) and record the fault.
            if (txn.response != null) {
                std.log.scoped(.network).warn("{s} answered twice; keeping the first response", .{@typeName(T)});
                return;
            }
            txn.response = response;
        }
    };
}

pub const NetEventHandler = struct {
    namespace: type,
    Message: type,
    Txn: type,
    name: []const u8,

    pub inline fn invoke(
        comptime handler: NetEventHandler,
        state: *State,
        gpa: std.mem.Allocator,
        io: Io,
        message: handler.Message,
        rpc_id: u16,
    ) !void {
        const Txn = handler.Txn;
        var txn: Txn = .{
            .conn = state.conn,
            .message = message,
            .response = null,
        };

        var event_queue: EventQueue = .{ .arena = state.arena.allocator() };

        const target_fn = @field(handler.namespace, handler.name);
        const Args = std.meta.ArgsTuple(@TypeOf(target_fn));

        var args: Args = undefined;
        args[0] = &txn;

        inline for (comptime std.meta.fields(Args)[1..], 1..) |param, i| {
            if (param.type == *EventQueue)
                args[i] = &event_queue
            else
                args[i] = try state.extract(gpa, io, param.type);
        }

        try @call(.auto, target_fn, args);

        try logic_handlers.drainEventQueue(&event_queue, state, gpa, io);

        if (Txn.Response != void) {
            if (txn.response) |response| {
                try txn.conn.respond(gpa, io, rpc_id, response);
            } else {
                log.err("response of type {s} is not set", .{@typeName(Txn.Response)});
                var fallback: Txn.Response = .{};
                if (@hasField(Txn.Response, "ErrorCode")) fallback.ErrorCode = .InternalError;
                if (@hasField(Txn.Response, "ErrorId")) fallback.ErrorId = .InternalError;
                if (@hasField(Txn.Response, "errCode")) fallback.errCode = .InternalError;
                try txn.conn.respond(gpa, io, rpc_id, fallback);
            }
        }
    }
};

const HandlerFn = *const fn (*State, std.mem.Allocator, Io, Message) error{ Closed, Canceled }!void;

fn Thunk(comptime handler: NetEventHandler) type {
    return struct {
        fn call(state: *State, gpa: std.mem.Allocator, io: Io, message: Message) error{ Closed, Canceled }!void {
            const rpc_id = switch (message.header) {
                .request => |request| request.rpc_id,
                else => 0,
            };

            var reader = Io.Reader.fixed(message.payload);
            const msg = proto.decodeMessage(&reader, state.arena.allocator(), handler.Message, proto.pb_desc) catch |err| {
                log.err("failed to decode message of type {s}: {}", .{ @typeName(handler.Message), err });
                return;
            };

            handler.invoke(state, gpa, io, msg, rpc_id) catch |err| switch (err) {
                error.Closed, error.Canceled => |e| return e,
                else => {
                    log.err("failed to handle message of type {s}: {}", .{ @typeName(handler.Message), err });
                    if (comptime handler.Txn.Response != void) {
                        var fallback: handler.Txn.Response = .{};
                        if (@hasField(handler.Txn.Response, "ErrorCode")) fallback.ErrorCode = .InternalError;
                        if (@hasField(handler.Txn.Response, "ErrorId")) fallback.ErrorId = .InternalError;
                        if (@hasField(handler.Txn.Response, "errCode")) fallback.errCode = .InternalError;
                        state.conn.respond(gpa, io, rpc_id, fallback) catch {};
                    }
                    return;
                },
            };
        }
    };
}

const registry = blk: {
    @setEvalBranchQuota(1_000_000);

    var table: [std.math.maxInt(u16) + 1]?HandlerFn = @splat(null);
    var len: usize = 0;
    var names: []const []const u8 = &.{};

    for (net_namespaces) |namespace| {
        for (std.meta.declarations(namespace)) |decl| {
            const info = @typeInfo(@TypeOf(@field(namespace, decl.name)));
            if (info != .@"fn" or info.@"fn".params.len == 0) continue;

            const Param = info.@"fn".params[0].type orelse continue;
            if (@typeInfo(Param) != .pointer) continue;
            const Txn = @typeInfo(Param).pointer.child;
            if (!@hasDecl(Txn, "MessagePB")) continue;

            const message_name = @typeName(Txn.MessagePB)[3..];
            if (!@hasDecl(proto.pb_desc, message_name)) continue;
            const desc = @field(proto.pb_desc, message_name);
            if (!@hasDecl(desc, "msg_id")) continue;

            const id: usize = desc.msg_id;
            if (table[id] != null) @compileError("duplicate handler for " ++ message_name);

            table[id] = &Thunk(.{
                .namespace = namespace,
                .Message = Txn.MessagePB,
                .Txn = Txn,
                .name = decl.name,
            }).call;
            names = names ++ .{message_name};
            len = @max(len, id + 1);
        }
    }

    break :blk .{ .table = table[0..len].*, .names = names };
};

const dispatch_table = registry.table;

// The offline registry check exports the same names and IDs as the dispatcher.
const MessageId = build_enum: {
    @setEvalBranchQuota(500_000);
    var ids: [registry.names.len]u16 = undefined;
    for (registry.names, 0..) |name, i| ids[i] = @field(proto.pb_desc, name).msg_id;
    break :build_enum @Enum(u16, .exhaustive, registry.names, &ids);
};

pub fn dispatchMessage(
    state: *State,
    gpa: std.mem.Allocator,
    io: Io,
    message: Message,
) !void {
    const id = message.header.getMessageId();
    if (id >= dispatch_table.len) return error.HandlerNotFound;
    const handler_fn = dispatch_table[id] orelse return error.HandlerNotFound;
    return handler_fn(state, gpa, io, message);
}
