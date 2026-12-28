const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const mem = @import("../../mem.zig");
const Transaction = @import("../handlers.zig").Transaction;
const Assets = @import("../../data/Assets.zig");
const PlayerSheriffComponent = @import("../../logic/component/player/PlayerSheriffComponent.zig");
const PlayerBasicComponent = @import("../../logic/component/player/PlayerBasicComponent.zig");
const PlayerInventoryComponent = @import("../../logic/component/player/PlayerInventoryComponent.zig");
const PlayerQuestComponent = @import("../../logic/component/player/PlayerQuestComponent.zig");
const PlayerSideQuestComponent = @import("../../logic/component/player/PlayerSideQuestComponent.zig");
const PlayerEchoComponent = @import("../../logic/component/player/PlayerEchoComponent.zig");
const PlayerRoleComponent = @import("../../logic/component/player/PlayerRoleComponent.zig");
const PlayerWeaponComponent = @import("../../logic/component/player/PlayerWeaponComponent.zig");
const EventQueue = @import("../../logic/EventQueue.zig");
const sheriff_helper = @import("../../logic/helpers/sheriff.zig");
const simple2 = @import("../../logic/helpers/simple_activity2.zig");

const FileSystem = common.FileSystem;
const log = std.log.scoped(.sheriff_handler);

pub fn onSheriffInferenceFinishRequest(
    txn: *Transaction(pb.SheriffInferenceFinishRequest),
    assets: *const Assets,
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    events: *EventQueue,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
    echo_comp: *PlayerEchoComponent,
    role_comp: *PlayerRoleComponent,
    weapon_comp: *PlayerWeaponComponent,
    sheriff_comp: *PlayerSheriffComponent,
) !void {
    const request = txn.message;

    const response: pb.SheriffInferenceFinishResponse = blk: {
        if (request.GameplayType == 5) {
            const ctx: simple2.Ctx = .{
                .alloc = alloc,
                .io = io,
                .fs = fs,
                .assets = assets,
                .events = events,
                .conn = txn.conn,
                .player_id = basic_comp.player_id,
                .basic_comp = basic_comp,
                .inventory_comp = inventory_comp,
                .role_comp = role_comp,
                .weapon_comp = weapon_comp,
                .echo_comp = echo_comp,
                .quest_comp = quest_comp,
                .side_quest_comp = side_quest_comp,
            };
            const code = simple2.completeLifePointChallenge(ctx) catch |err| {
                log.err("failed to complete lifepoint challenge: {t}", .{err});
                break :blk .{ .ErrorCode = .InternalError };
            };
            break :blk .{ .ErrorCode = code };
        }
        if (request.GameplayType != 0 and request.GameplayType != 9) {
            break :blk .{ .ErrorCode = .RequestParamError };
        }
        const trimmed = std.mem.trim(u8, request.GameplayId, " \t\r\n");
        const question_id = std.fmt.parseInt(i32, trimmed, 10) catch
            break :blk .{ .ErrorCode = .RequestParamError };

        const ctx: sheriff_helper.Context = .{
            .alloc = alloc,
            .fs = fs,
            .assets = assets,
            .conn = txn.conn,
            .io = io,
            .sheriff_comp = sheriff_comp,
            .basic_comp = basic_comp,
            .inventory_comp = inventory_comp,
            .quest_comp = quest_comp,
            .side_quest_comp = side_quest_comp,
            .echo_comp = echo_comp,
        };
        const anomaly_id = sheriff_helper.anomalyIdForQuestion(&ctx, question_id) orelse
            break :blk .{ .ErrorCode = .SheriffNoConfig };

        const finish_data = request.FinishData orelse {
            // A finish without data is how the 3.8 client reports a failed
            // deduction; that is the only failure signal the server ever sees.
            const granted = sheriff_helper.applySoftPity(&ctx, anomaly_id, question_id) catch |err| {
                log.err("failed to apply sheriff soft pity for anomaly {d}: {t}", .{ anomaly_id, err });
                break :blk .{ .ErrorCode = .InternalError };
            };
            if (granted) sheriff_helper.pushAnomalyInfos(&ctx, &.{anomaly_id});
            break :blk .{ .ErrorCode = .SheriffClueNotUnlock };
        };
        const result = finish_data.Result orelse break :blk .{ .ErrorCode = .RequestParamError };

        const realtime_clock: std.Io.Clock = .real;
        const now = realtime_clock.now(io).toSeconds();
        const code = sheriff_helper.completeInference(
            &ctx,
            anomaly_id,
            result.EndingId,
            result.CaseProgressId,
            now,
        ) catch |err| {
            log.err("failed to complete sheriff inference for anomaly {d}: {t}", .{ anomaly_id, err });
            break :blk .{ .ErrorCode = .InternalError };
        };
        break :blk .{ .ErrorCode = code };
    };

    txn.respond(response);
}
