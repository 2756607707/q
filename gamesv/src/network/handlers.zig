const std = @import("std");
const proto = @import("proto");
const State = @import("State.zig");
const Message = @import("Message.zig");
const Connection = @import("Connection.zig");
const EventQueue = @import("../logic/EventQueue.zig");
const logic_handlers = @import("../logic/handlers.zig");
const activity_fallback = @import("activity_fallback.zig");

const Io = std.Io;

const log = std.log.scoped(.net_handler);

const net_namespaces: []const type = &.{
    @import("handlers/player.zig"),
    @import("handlers/profile.zig"),
    @import("handlers/scene.zig"),
    @import("handlers/formation.zig"),
    @import("handlers/weapon.zig"),
    @import("handlers/guide.zig"),
    @import("handlers/illustrated.zig"),
    @import("handlers/adventure.zig"),
    @import("handlers/weekly_framework.zig"),
    @import("handlers/quest.zig"),
    @import("handlers/quest_flow_extra.zig"),
    @import("handlers/awake_entity.zig"),
    @import("handlers/world_level.zig"),
    @import("handlers/map.zig"),
    @import("handlers/teleport.zig"),
    @import("handlers/explore.zig"),
    @import("handlers/explore_trace.zig"),
    @import("handlers/voxel.zig"),
    @import("handlers/settings.zig"),
    @import("handlers/touch_ui_edit.zig"),
    @import("handlers/mail.zig"),
    @import("handlers/access_path.zig"),
    @import("handlers/loading.zig"),
    @import("handlers/music.zig"),
    @import("handlers/direct_train.zig"),
    @import("handlers/lord_gym.zig"),
    @import("handlers/tower.zig"),
    @import("handlers/fishing.zig"),
    @import("handlers/combat.zig"),
    @import("handlers/role.zig"),
    @import("handlers/chat.zig"),
    @import("handlers/friend.zig"),
    @import("handlers/damage.zig"),
    @import("handlers/flow.zig"),
    @import("handlers/buff.zig"),
    @import("handlers/time.zig"),
    @import("handlers/skin.zig"),
    @import("handlers/inventory.zig"),
    @import("handlers/dungeon.zig"),
    @import("handlers/motor.zig"),
    @import("handlers/gacha.zig"),
    @import("handlers/minimal.zig"),
    @import("handlers/stubs.zig"),
    @import("handlers/echo.zig"),
    @import("handlers/echo/presets.zig"),
    @import("handlers/echo/upgrade.zig"),
    @import("handlers/echo/calabash.zig"),
    @import("handlers/echo/projector.zig"),
    @import("handlers/echo/refine.zig"),
    @import("handlers/echo/loop.zig"),
    @import("handlers/echo/manage.zig"),
    @import("handlers/phantom_collect.zig"),
    @import("handlers/role_develop.zig"),
    @import("handlers/misc_extra.zig"),
    @import("handlers/fight_photo.zig"),
    @import("handlers/babel_tower.zig"),
    @import("handlers/slash_tower.zig"),
    @import("handlers/resource_package.zig"),
    @import("handlers/photo_memory.zig"),
    @import("handlers/camera.zig"),
    @import("handlers/activity.zig"),
    @import("handlers/rogue_weekly.zig"),
    @import("handlers/week_card.zig"),
    @import("handlers/activity_extra.zig"),
    @import("handlers/travel_activity.zig"),
    @import("handlers/role_trial.zig"),
    @import("handlers/batch4_activity.zig"),
    @import("handlers/batch5_extra.zig"),
    @import("handlers/sheriff.zig"),
    @import("handlers/sheriff_inference.zig"),
    @import("handlers/pay_shop.zig"),
    @import("handlers/forge.zig"),
    @import("handlers/item_exchange.zig"),
    @import("handlers/shop.zig"),
    @import("handlers/item_use.zig"),
    @import("handlers/achievement.zig"),
    @import("handlers/weather.zig"),
    @import("handlers/liveness.zig"),
    @import("handlers/battle_pass.zig"),
    @import("handlers/sign_activity.zig"),
    @import("handlers/role_illustrated.zig"),
    @import("handlers/role_tower.zig"),
    @import("handlers/pay_info.zig"),
    @import("handlers/stage2d_system.zig"),
    @import("handlers/pay_gift.zig"),
    @import("handlers/month_card.zig"),
    @import("handlers/scratch_card.zig"),
    @import("handlers/time_point_reward.zig"),
    @import("handlers/simple_activity.zig"),
    @import("handlers/simple_activity2.zig"),
    @import("handlers/activity_mid_m1_handler.zig"),
    @import("handlers/activity_mid_m2_handler.zig"),
    @import("handlers/activity_mid_m3_handler.zig"),
    @import("handlers/activity_mid_m4_handler.zig"),
    @import("handlers/activity_heavy_h1_handler.zig"),
 @import("handlers/activity_leftover_l1_handler.zig"),
 @import("handlers/activity_leftover_l2_handler.zig"),
 @import("handlers/activity_leftover_l3_handler.zig"),
 @import("handlers/activity_leftover_l4_handler.zig"),
    @import("handlers/activity_heavy_h2_handler.zig"),
    @import("handlers/wheel_tower_handler.zig"),
    @import("handlers/activity_heavy_h3_handler.zig"),
@import("handlers/activity_claims_b2_handler.zig"),
    @import("handlers/storage.zig"),
    @import("handlers/bt_extra.zig"),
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
        rpc_id: u16,
        response_sent: bool = false,

        pub fn respond(txn: *@This(), response: Response) void {
            if (txn.response != null or txn.response_sent) unreachable;
            txn.response = response;
        }

        pub fn respondNow(txn: *@This(), gpa: std.mem.Allocator, io: Io, response: Response) !void {
            if (txn.response != null or txn.response_sent) unreachable;
            try txn.conn.respond(gpa, io, txn.rpc_id, response);
            txn.response_sent = true;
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
            .rpc_id = rpc_id,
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
            if (!txn.response_sent) {
                if (txn.response) |response| {
                    try txn.conn.respond(gpa, io, rpc_id, response);
                } else log.err("response of type {s} is not set", .{@typeName(Txn.Response)});
            }
        }
    }
};

pub const MessageId = build_enum: {
    @setEvalBranchQuota(1000000);
    var msg_names: []const []const u8 = &.{};

    for (net_namespaces) |namespace| {
        for (std.meta.declarations(namespace)) |decl| {
            switch (@typeInfo(@TypeOf(@field(namespace, decl.name)))) {
                .@"fn" => |fn_info| {
                    if (fn_info.params.len == 0) continue;
                    const param_type = fn_info.params[0].type orelse continue;
                    if (@typeInfo(param_type) != .pointer) continue;
                    const Txn = @typeInfo(param_type).pointer.child;
                    if (!@hasDecl(Txn, "MessagePB")) continue;

                    const MessagePB = Txn.MessagePB;
                    const message_name = @typeName(MessagePB)[3..];
                    if (!@hasDecl(proto.pb_desc, message_name)) continue;

                    const message_desc = @field(proto.pb_desc, message_name);
                    if (!@hasDecl(message_desc, "msg_id")) continue;

                    msg_names = msg_names ++ .{message_name};
                },
                else => {},
            }
        }
    }

    var message_ids: [msg_names.len]u16 = undefined;
    for (msg_names, 0..) |name, i| {
        message_ids[i] = @field(proto.pb_desc, name).msg_id;
    }

    break :build_enum @Enum(u16, .exhaustive, msg_names, &message_ids);
};

/// True when `dispatchMessage` will answer this id from a handler, i.e. before
/// `activity_fallback.lookup` is ever consulted.  Same test the dispatcher
/// performs, exposed so the offline suite can assert the fallback table has no
/// entries shadowed by a real handler.
pub fn hasHandler(id: u16) bool {
    return std.enums.fromInt(MessageId, id) != null;
}

pub fn dispatchMessage(
    state: *State,
    gpa: std.mem.Allocator,
    io: Io,
    message: Message,
) !void {
    const rpc_id = switch (message.header) {
        .request => |request| request.rpc_id,
        else => 0,
    };
    const message_id = std.enums.fromInt(MessageId, message.header.getMessageId()) orelse {
        if (message.header == .request) {
            if (activity_fallback.lookup(@intCast(message.header.getMessageId()))) |entry| {
                var payload_buf: [8]u8 = undefined;
                var payload_len: usize = 0;
                if (entry.error_field != 0) {
                    var tag: u32 = @as(u32, entry.error_field) << 3;
                    while (true) {
                        var byte: u8 = @intCast(tag & 0x7f);
                        tag >>= 7;
                        if (tag != 0) byte |= 0x80;
                        payload_buf[payload_len] = byte;
                        payload_len += 1;
                        if (tag == 0) break;
                    }
                    payload_buf[payload_len] = if (entry.failure) 3 else 0;
                    payload_len += 1;
                }
                try state.conn.respondRaw(gpa, io, rpc_id, entry.resp, payload_buf[0..payload_len]);
                return;
            }
        }
        return error.HandlerNotFound;
    };

    const tag = std.meta.activeTag(message.header);
    if (tag == .request) {
        log.info("req id={d} rpc={d} len={d}", .{ message.header.getMessageId(), rpc_id, message.payload.len });
    } else {
        log.info("msg id={d} kind={s} len={d}", .{ message.header.getMessageId(), @tagName(tag), message.payload.len });
    }

    switch (message_id) {
        inline else => |id| {
            const handler = getNetEventHandler(id);

            var reader = Io.Reader.fixed(message.payload);
            const msg = proto.decodeMessage(&reader, state.arena.allocator(), handler.Message, proto.pb_desc) catch |err| {
                log.err("failed to decode message of type {s}: {}", .{ @typeName(handler.Message), err });
                return;
            };

            handler.invoke(state, gpa, io, msg, rpc_id) catch |err| switch (err) {
                error.Closed, error.Canceled => return err,
                else => {
                    log.err("failed to handle message of type {s}: {}", .{ @typeName(handler.Message), err });
                    return;
                },
            };

            // log.debug("handled message of type {s}", .{@typeName(handler.Message)});
        },
    }
}

pub inline fn getNetEventHandler(comptime message_id: MessageId) NetEventHandler {
    @setEvalBranchQuota(2000000);

    inline for (net_namespaces) |namespace| {
        inline for (comptime std.meta.declarations(namespace)) |decl| {
            switch (@typeInfo(@TypeOf(@field(namespace, decl.name)))) {
                .@"fn" => |fn_info| {
                    if (fn_info.params.len == 0) continue;

                    const param_type = fn_info.params[0].type orelse continue;
                    if (@typeInfo(param_type) != .pointer) continue;
                    const Txn = @typeInfo(param_type).pointer.child;
                    if (!@hasDecl(Txn, "MessagePB")) continue;

                    const MessagePB = Txn.MessagePB;
                    const message_name = @typeName(MessagePB)[3..];
                    if (!@hasDecl(proto.pb_desc, message_name)) continue;

                    const message_desc = @field(proto.pb_desc, message_name);
                    if (!@hasDecl(message_desc, "msg_id")) continue;

                    const handler_message_id: MessageId = @enumFromInt(message_desc.msg_id);

                    if (message_id == handler_message_id) {
                        return .{
                            .namespace = namespace,
                            .Message = MessagePB,
                            .Txn = Txn,
                            .name = decl.name,
                        };
                    }
                },
                else => {},
            }
        }
    }
}

