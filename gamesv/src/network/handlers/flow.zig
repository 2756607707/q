const std = @import("std");
const pb = @import("proto").pb;
const Transaction = @import("../handlers.zig").Transaction;
const FileSystem = @import("common").FileSystem;
const Connection = @import("../../network/Connection.zig");
const mem = @import("../../mem.zig");
const Io = std.Io;
const Scene = @import("../../logic/Scene.zig");
const EventQueue = @import("../../logic/EventQueue.zig");
const Assets = @import("../../data/Assets.zig");
const quest_runner = @import("../../logic/quest_runner.zig");
const quest_flow = @import("../../logic/helpers/quest_flow.zig");
const FlowInfo = @import("../../fs/FlowInfo.zig");
const FlowServerActionTable = @import("../../data/FlowServerActionTable.zig");
const PlayerQuestComponent = @import("../../logic/component/player/PlayerQuestComponent.zig");
const PlayerSideQuestComponent = @import("../../logic/component/player/PlayerSideQuestComponent.zig");
const PlayerSceneComponent = @import("../../logic/component/player/PlayerSceneComponent.zig");
const PlayerBasicComponent = @import("../../logic/component/player/PlayerBasicComponent.zig");
const PlayerInventoryComponent = @import("../../logic/component/player/PlayerInventoryComponent.zig");
const PlayerWorldComponent = @import("../../logic/component/player/PlayerWorldComponent.zig");
const PlayerDungeonComponent = @import("../../logic/component/player/PlayerDungeonComponent.zig");

const log = std.log.scoped(.flow);

fn playerPosition(scene: *const Scene) ?pb.Vector {
    const slice = scene.entities.slice();
    const pids = slice.items(.player_id);
    const positions = slice.items(.position);
    for (pids, 0..) |maybe_pid, i| {
        const pid = maybe_pid orelse continue;
        if (pid.id != scene.player_id) continue;
        const pos = positions[i] orelse continue;
        return .{ .X = pos.location[0], .Y = pos.location[1], .Z = pos.location[2] };
    }
    return null;
}

fn configPosition(scene: *const Scene, config_id: i64) ?pb.Vector {
    const slice = scene.entities.slice();
    const configs = slice.items(.config);
    const positions = slice.items(.position);
    for (configs, 0..) |config, i| {
        if (@as(i64, config.config_id) != config_id) continue;
        const pos = positions[i] orelse continue;
        return .{ .X = pos.location[0], .Y = pos.location[1], .Z = pos.location[2] };
    }
    return null;
}

pub fn onBlackScreenStatePush(
    txn: *Transaction(pb.BlackScreenStatePush),
    io: Io,
    quest_comp: *PlayerQuestComponent,
    side_quest: *PlayerSideQuestComponent,
) !void {
    const msg = txn.message;
    for ([_]*PlayerQuestComponent{ quest_comp, &side_quest.quest }) |comp| {
        comp.jump_fade_ms = 0;
        if (!msg.IsOpen) {
            comp.plot_faded = false;
        } else if (comp.flowBusy()) {
            // The client owns its cover and only lowers it on FadeOutScreen or
            // a server lift. When the running clip has dialogue under a cover
            // it never lifts, release it here, or the whole cutscene plays
            // black. This is also what a skipped sequence leaves behind.
            comp.plot_faded = true;
            if (comp.plot_cue) |cue| {
                if (cue.talk_black or std.mem.eql(u8, msg.BlackScreenReason, "SequenceJumpToEnd"))
                    comp.jump_fade_ms = std.Io.Clock.awake.now(io).toMilliseconds() + 1500;
            }
        }
    }
}

pub fn onFlowEndRequest(
    txn: *Transaction(pb.FlowEndRequest),
    fs: *FileSystem,
    conn: *Connection,
    alloc: mem.Alloc,
    io: Io,
    quest_comp: *PlayerQuestComponent,
    side_quest: *PlayerSideQuestComponent,
    maybe_scene: *?Scene,
    scene_comp: *PlayerSceneComponent,
    basic_comp: *const PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    world_comp: *PlayerWorldComponent,
    dungeon_comp: *PlayerDungeonComponent,
    assets: *const Assets,
    events: *EventQueue,
) !void {
    const inc = txn.message.FlowIncId;
    const run_main = (quest_comp.finish_flow_pending and inc == quest_comp.finish_flow_inc) or
        (quest_comp.waiting_flow and inc == quest_comp.pending_flow_inc);
    const run_side = (side_quest.quest.finish_flow_pending and inc == side_quest.quest.finish_flow_inc) or
        (side_quest.quest.waiting_flow and inc == side_quest.quest.pending_flow_inc);
    if (inc <= 0 or maybe_scene.* == null or
        (run_main and quest_comp.scene_flow != null) or (run_side and side_quest.quest.scene_flow != null))
    {
        txn.respond(.{ .ErrorCode = .Success });
        return;
    }
    const owner = if (run_side) &side_quest.quest else quest_comp;
    if ((run_main or run_side) and txn.message.ClientError) {
        try quest_runner.retryFailedClip(owner, conn, fs, alloc, io);
        txn.respond(.{ .ErrorCode = .Success });
        return;
    }
    var option_count: i32 = 0;
    for (txn.message.OptionInfos.items) |entry| {
        option_count += @intCast(entry.value.OptionIndexList.items.len);
    }

    var duplicate = false;
    {
        var info = quest_flow.loadFlow(alloc.gpa, alloc.arena, fs, scene_comp.player_id) catch |err| blk: {
            log.warn("failed to load flow info: {t}", .{err});
            break :blk FlowInfo{};
        };
        defer info.deinit(alloc.gpa);

        if (!run_main and !run_side and info.active_inc != inc) {
            txn.respond(.{ .ErrorCode = .Success });
            return;
        }

        // Out-of-order repeats must not erase an earlier choice or close the next subtitle.
        const already_ended = if (info.findIndex(inc)) |idx| info.entries[idx].ended else false;
        if (inc != 0 and (info.last_end_inc == inc or already_ended)) {
            duplicate = true;
        } else {
            if (inc != 0) {
                quest_flow.fillFlowEntryFromActive(assets, alloc.gpa, &info, inc, quest_comp, side_quest);
                if (FlowInfo.ensureEntry(&info, alloc.gpa, inc)) |idx| {
                    var entry = &info.entries[idx];
                    entry.ended = true;
                    entry.ended_ms = quest_flow.nowMs(io);
                    entry.is_skip = txn.message.IsSkip;
                    entry.client_error = txn.message.ClientError;
                    entry.option_count = option_count;
                    info.last_end_inc = inc;
                    if (info.active_inc == inc) info.active_inc = 0;
                } else |_| {}
            }
            quest_flow.saveFlow(fs, info, alloc.arena, scene_comp.player_id) catch |err| {
                log.warn("failed to save flow info: {t}", .{err});
            };
        }
    }

    // 4.0 dropped FlowEndNotify and the old flow_ender.js JS patch. The response
    // is what releases the client's flow context, so it is set last: the
    // engine's own pushes and plot-fade rows must go out before the client
    // sees the flow as ended.
    if (!duplicate) {
        if (maybe_scene.*) |*scene| {
            if (run_main) {
                const ctx: quest_runner.Ctx = .{
                    .qc = quest_comp,
                    .scene = scene,
                    .scene_comp = scene_comp,
                    .basic_comp = basic_comp,
                    .conn = conn,
                    .fs = fs,
                    .assets = assets,
                    .events = events,
                    .alloc = alloc,
                    .io = io,
                    .dungeon_comp = dungeon_comp,
                    .inventory_comp = inventory_comp,
                    .world_comp = world_comp,
                    .sibling = &side_quest.quest,
                };
                quest_runner.onFlowEndRequest(ctx, txn.message) catch |err| {
                    log.err("failed to handle flow end: {t}", .{err});
                };
            }

            if (run_side) {
                const side_ctx: quest_runner.Ctx = .{
                    .qc = &side_quest.quest,
                    .scene = scene,
                    .scene_comp = scene_comp,
                    .basic_comp = basic_comp,
                    .conn = conn,
                    .fs = fs,
                    .assets = assets,
                    .events = events,
                    .alloc = alloc,
                    .io = io,
                    .dungeon_comp = dungeon_comp,
                    .inventory_comp = inventory_comp,
                    .world_comp = world_comp,
                    .side = true,
                    .sibling = quest_comp,
                };
                quest_runner.onFlowEndRequest(side_ctx, txn.message) catch |err| {
                    log.err("failed to handle side flow end: {t}", .{err});
                };
            }
        }
    }
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn onFlowActionRequest(
    txn: *Transaction(pb.FlowActionRequest),
    fs: *FileSystem,
    alloc: mem.Alloc,
    io: Io,
    conn: *Connection,
    maybe_scene: *?Scene,
    scene_comp: *PlayerSceneComponent,
    quest_comp: *PlayerQuestComponent,
    side_quest: *PlayerSideQuestComponent,
    assets: *const Assets,
) !void {
    var flow_name: []const u8 = "";
    var flow_id: i32 = 0;
    var state_id: i32 = 0;
    if (txn.message.FlowIncId != 0) {
        var info = quest_flow.loadFlow(alloc.gpa, alloc.arena, fs, scene_comp.player_id) catch null;
        if (info) |*loaded| {
            defer loaded.deinit(alloc.gpa);
            quest_flow.fillFlowEntryFromActive(
                assets,
                alloc.gpa,
                loaded,
                txn.message.FlowIncId,
                quest_comp,
                side_quest,
            );
            if (FlowInfo.ensureEntry(loaded, alloc.gpa, txn.message.FlowIncId)) |idx| {
                var entry = &loaded.entries[idx];
                entry.action_count += 1;
                flow_name = alloc.arena.dupe(u8, entry.flow_list_name) catch "";
                flow_id = entry.flow_id;
                state_id = entry.state_id;
                quest_flow.saveFlow(fs, loaded.*, alloc.arena, scene_comp.player_id) catch {};
            } else |_| {}
        }
    }

    if (maybe_scene.*) |*scene| {
        if (FlowServerActionTable.find(flow_name, flow_id, state_id, txn.message.ActionId)) |entry| {
            if (entry.teleport_type == 0 or entry.teleport_type == 1) {
                // Type 1 places the player at an entity's spot; that entity has
                // to exist in this scene (and the spawn engine must have placed
                // it). Fall back to the current position rather than 0,0,0.
                const target = if (entry.teleport_type == 0 and entry.has_pos)
                    pb.Vector{ .X = entry.x, .Y = entry.y, .Z = entry.z }
                else if (entry.teleport_type == 1)
                    configPosition(scene, entry.entity_id) orelse
                        playerPosition(scene) orelse pb.Vector{ .X = 0, .Y = 0, .Z = 0 }
                else
                    playerPosition(scene) orelse pb.Vector{ .X = 0, .Y = 0, .Z = 0 };
                conn.push(alloc.gpa, io, pb.TeleportNotify{
                    .MapId = scene.instance_id,
                    .Pos = target,
                    .Rot = .{ .Yaw = entry.a },
                    .Reason = .FlowAction,
                    .GameCtx = .{
                        .CtxType = .FlowActionCtx,
                        .CtxInfo = .{ .FlowAction = .{
                            .FlowListName = flow_name,
                            .FlowId = flow_id,
                            .StateId = state_id,
                            .ActionId = txn.message.ActionId,
                        } },
                    },
                    .DisableAutoFade = entry.disable_auto_fade,
                }) catch |err| {
                    log.warn("failed to push flow action teleport for inc {d} action {d}: {t}", .{
                        txn.message.FlowIncId,
                        txn.message.ActionId,
                        err,
                    });
                    txn.respond(.{ .ErrorCode = .ErrFlowActionFail });
                    return;
                };
            }
        } else {
            log.debug("flow action {d} for inc {d} ({s}/{d}/{d}) has no server teleport", .{
                txn.message.ActionId,
                txn.message.FlowIncId,
                flow_name,
                flow_id,
                state_id,
            });
        }
    }
    txn.respond(.{ .ErrorCode = .Success });
}
