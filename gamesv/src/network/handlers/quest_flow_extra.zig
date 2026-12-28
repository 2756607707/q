const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const Transaction = @import("../handlers.zig").Transaction;
const Connection = @import("../Connection.zig");
const mem = @import("../../mem.zig");
const Assets = @import("../../data/Assets.zig");
const FileSystem = common.FileSystem;
const PlayerSceneComponent = @import("../../logic/component/player/PlayerSceneComponent.zig");
const PlayerQuestComponent = @import("../../logic/component/player/PlayerQuestComponent.zig");
const PlayerSideQuestComponent = @import("../../logic/component/player/PlayerSideQuestComponent.zig");
const PlayerBasicComponent = @import("../../logic/component/player/PlayerBasicComponent.zig");
const PlayerInventoryComponent = @import("../../logic/component/player/PlayerInventoryComponent.zig");
const PlayerEchoComponent = @import("../../logic/component/player/PlayerEchoComponent.zig");
const PlayerShopComponent = @import("../../logic/component/player/PlayerShopComponent.zig");
const QuestUiInfo = @import("../../fs/QuestUiInfo.zig");
const quest_flow = @import("../../logic/helpers/quest_flow.zig");
const condition_eval = @import("../../logic/helpers/condition_eval.zig");
const quest_runner = @import("../../logic/quest_runner.zig");

const log = std.log.scoped(.quest_flow);

fn hasInt(values: []const i32, needle: i32) bool {
    for (values) |value| {
        if (value == needle) return true;
    }
    return false;
}

pub fn onQuestTrackAssistantRequest(
    txn: *Transaction(pb.QuestTrackAssistantRequest),
    fs: *FileSystem,
    alloc: mem.Alloc,
    io: std.Io,
    conn: *Connection,
    scene_comp: *PlayerSceneComponent,
    assets: *const Assets,
) !void {
    const quest_id = txn.message.QuestId;
    const quest = assets.story.get(quest_id) orelse {
        txn.respond(.{ .ErrorCode = .QuestConfigNotExist });
        return;
    };
    if (quest.type != 15) {
        txn.respond(.{ .ErrorCode = .ErrQuestNotActiveId });
        return;
    }
    if (txn.message.ParamA != 1 and txn.message.ParamA != 2) {
        txn.respond(.{ .ErrorCode = .ErrQuestTraceType });
        return;
    }
    var ui = quest_flow.loadUi(alloc.gpa, alloc.arena, fs, scene_comp.player_id) catch {
        txn.respond(.{ .ErrorCode = .QuestDataNotExist });
        return;
    };
    defer ui.deinit(alloc.gpa);
    if (txn.message.ParamA == 1) {
        ui.tracked_quest_id = quest_id;
        quest_flow.saveUi(fs, ui, alloc.arena, scene_comp.player_id) catch |err| {
            log.err("failed to save recall assistant track: {t}", .{err});
            txn.respond(.{ .ErrorCode = .QuestDataNotExist });
            return;
        };
        try conn.push(alloc.gpa, io, pb.TraceQuestNotify{ .QuestId = quest_id });
    } else if (ui.tracked_quest_id == quest_id or quest_id == 0) {
        ui.tracked_quest_id = 0;
        quest_flow.saveUi(fs, ui, alloc.arena, scene_comp.player_id) catch {};
    }
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn onQuestMultiLineSelectBranchRequest(
    txn: *Transaction(pb.QuestMultiLineSelectBranchRequest),
    fs: *FileSystem,
    alloc: mem.Alloc,
    io: std.Io,
    conn: *Connection,
    scene_comp: *PlayerSceneComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest: *const PlayerSideQuestComponent,
    basic_comp: *const PlayerBasicComponent,
    inventory_comp: *const PlayerInventoryComponent,
    echo_comp: *const PlayerEchoComponent,
    shop_comp: *const PlayerShopComponent,
    assets: *const Assets,
) !void {
    // Proto field names are swapped relative to the wire semantics:
    // QuestId(wire6) is the branch id, BranchId(wire13) is the page id.
    const branch_id = txn.message.QuestId;
    const page_id = txn.message.BranchId;

    const page = assets.tables.quest_branch_page_config.getDataById(page_id) orelse {
        txn.respond(.{ .ErrorCode = .ErrQuestBranchPageNotFound });
        return;
    };
    if (!hasInt(page.Branch, branch_id) or assets.tables.quest_branch_config.getDataById(branch_id) == null) {
        txn.respond(.{ .ErrorCode = .ErrQuestBranchConfig });
        return;
    }

    var ui = quest_flow.loadUi(alloc.gpa, alloc.arena, fs, scene_comp.player_id) catch {
        txn.respond(.{ .ErrorCode = .QuestDataNotExist });
        return;
    };
    defer ui.deinit(alloc.gpa);

    const cond_ctx = quest_flow.makeConditionCtx(assets, basic_comp, quest_comp, side_quest, .{
        .inventory_comp = inventory_comp,
        .echo_comp = echo_comp,
        .shop_comp = shop_comp,
    });
    if (!quest_flow.branchPageUnlocked(assets, cond_ctx, page_id)) {
        txn.respond(.{ .ErrorCode = .ErrQuestBranchQuestState });
        return;
    }

    var complete: std.ArrayList(i32) = .empty;
    for (page.Branch) |bid| {
        const cfg = assets.tables.quest_branch_config.getDataById(bid) orelse continue;
        if (cfg.CompleteCondition != 0 and condition_eval.evaluateGroup(cond_ctx, cfg.CompleteCondition)) {
            if (!hasInt(complete.items, bid)) try complete.append(alloc.arena, bid);
        }
    }
    if (ui.findBranchConst(page_id)) |sel| {
        for (sel.complete_branches) |bid| {
            if (!hasInt(complete.items, bid)) try complete.append(alloc.arena, bid);
        }
        if (sel.cur_branch != 0 and sel.cur_branch != branch_id) {
            txn.respond(.{ .ErrorCode = .ErrQuestBranchComplete });
            return;
        }
        if (sel.cur_branch == branch_id) {
            quest_flow.saveUi(fs, ui, alloc.arena, scene_comp.player_id) catch {};
            txn.respond(.{
                .ErrorCode = .Success,
                .BranchInfo = .{
                    .id = page_id,
                    .CurBranch = branch_id,
                    .CompleteBranches = complete,
                },
            });
            return;
        }
    }
    if (hasInt(complete.items, branch_id)) {
        txn.respond(.{ .ErrorCode = .ErrQuestBranchComplete });
        return;
    }

    const selection = ui.findBranch(page_id);
    if (selection) |sel| {
        sel.cur_branch = branch_id;
        _ = QuestUiInfo.replaceIntList(&sel.complete_branches, alloc.gpa, complete.items) catch false;
    } else {
        ui.setBranch(alloc.gpa, page_id, branch_id, complete.items) catch |err| {
            log.err("failed to persist branch selection: {t}", .{err});
            txn.respond(.{ .ErrorCode = .QuestDataNotExist });
            return;
        };
    }
    quest_flow.saveUi(fs, ui, alloc.arena, scene_comp.player_id) catch |err| {
        log.err("failed to save branch selection: {t}", .{err});
        txn.respond(.{ .ErrorCode = .QuestDataNotExist });
        return;
    };

    if (quest_flow.buildBranchInfo(alloc.arena, assets, &ui, cond_ctx)) |full| {
        conn.push(alloc.gpa, io, pb.QuestMultiLineAddNotify{
            .BranchInfo = full,
            .ErrorCode = .Success,
        }) catch {};
    } else |_| {}

    txn.respond(.{
        .ErrorCode = .Success,
        .BranchInfo = .{
            .id = page_id,
            .CurBranch = branch_id,
            .CompleteBranches = complete,
        },
    });
}

fn abortActiveFlowFor(
    comp: *PlayerQuestComponent,
    assets: *const Assets,
    conn: *Connection,
    alloc: mem.Alloc,
    io: std.Io,
    quest_id: i32,
) void {
    if (comp.info.current != quest_id) return;
    const quest = assets.story.get(quest_id) orelse return;
    const idx: usize = if (comp.step_index < 0) 0 else @intCast(comp.step_index);
    if (idx >= quest.steps.len) return;
    const step = &quest.steps[idx];
    if (comp.finish_flow_pending and comp.finish_flow_inc != 0) {
        const fi: usize = if (comp.info.finish_flow_index < 0) 0 else @intCast(comp.info.finish_flow_index);
        if (fi < step.finish_flows.len) {
            const ref = step.finish_flows[fi];
            quest_flow.notifyFlowAbort(conn, alloc, io, comp.finish_flow_inc, ref.ns, ref.id, ref.state);
        }
        return;
    }
    if (comp.waiting_flow and comp.pending_flow_inc != 0 and step.flows.len > 0) {
        const ref = step.flows[0];
        quest_flow.notifyFlowAbort(conn, alloc, io, comp.pending_flow_inc, ref.ns, ref.id, ref.state);
    }
}

pub fn onQuestGiveUpRequest(
    txn: *Transaction(pb.QuestGiveUpRequest),
    fs: *FileSystem,
    alloc: mem.Alloc,
    io: std.Io,
    conn: *Connection,
    scene_comp: *PlayerSceneComponent,
    quest_comp: *PlayerQuestComponent,
    side_quest: *PlayerSideQuestComponent,
    assets: *const Assets,
) !void {
    const quest_id = txn.message.QuestId;
    if (quest_id == 0) {
        txn.respond(.{ .ErrorCode = .QuestConfigNotExist });
        return;
    }
    var ui = quest_flow.loadUi(alloc.gpa, alloc.arena, fs, scene_comp.player_id) catch blk: {
        break :blk QuestUiInfo.default;
    };
    defer ui.deinit(alloc.gpa);

    const side_current = side_quest.quest.info.current == quest_id;
    const main_current = quest_comp.info.current == quest_id;
    if (side_current) {
        abortActiveFlowFor(&side_quest.quest, assets, conn, alloc, io, quest_id);
        const qc = &side_quest.quest;
        qc.info.current = 0;
        qc.info.step = 0;
        qc.info.step_action = 0;
        qc.info.finish_flow_index = 0;
        qc.active = false;
        qc.step_index = 0;
        qc.last_scene_instance = -1;
        qc.start_delay_ms = 0;
        qc.resetStepRuntime(alloc.gpa);
        quest_runner.saveQuestInfo(fs, alloc, qc) catch |err| {
            log.err("failed to save given-up side quest: {t}", .{err});
            txn.respond(.{ .ErrorCode = .QuestDataNotExist });
            return;
        };
        QuestUiInfo.addUnique(&ui.abandoned_quests, alloc.gpa, quest_id) catch {};
        QuestUiInfo.removeValue(&ui.offered_quests, alloc.gpa, quest_id);
        quest_flow.saveUi(fs, ui, alloc.arena, scene_comp.player_id) catch {};
        conn.push(alloc.gpa, io, pb.QuestStateUpdateNotify{
            .Reason = 4,
            .QuestId = quest_id,
        }) catch {};
        log.info("side quest {d} given up", .{quest_id});
        txn.respond(.{ .ErrorCode = .Success });
        return;
    }
    if (main_current) {
        abortActiveFlowFor(quest_comp, assets, conn, alloc, io, quest_id);
        quest_comp.active = false;
        quest_comp.step_index = 0;
        quest_comp.info.step = 0;
        quest_comp.info.step_action = 0;
        quest_comp.info.finish_flow_index = 0;
        quest_comp.start_delay_ms = quest_flow.nowMs(io) + 300;
        quest_comp.resetStepRuntime(alloc.gpa);
        quest_runner.saveQuestInfo(fs, alloc, quest_comp) catch |err| {
            log.err("failed to save given-up main quest: {t}", .{err});
            txn.respond(.{ .ErrorCode = .QuestDataNotExist });
            return;
        };
        conn.push(alloc.gpa, io, pb.QuestStateUpdateNotify{
            .Reason = 4,
            .QuestId = quest_id,
        }) catch {};
        log.info("main quest {d} given up and reset", .{quest_id});
        txn.respond(.{ .ErrorCode = .Success });
        return;
    }
    if (QuestUiInfo.contains(ui.abandoned_quests, quest_id) or
        side_quest.quest.info.hasFinished(quest_id) or
        quest_comp.info.hasFinished(quest_id))
    {
        txn.respond(.{ .ErrorCode = .Success });
        return;
    }
    txn.respond(.{ .ErrorCode = .ErrQuestNotActiveId });
}

pub fn onQuestNpcMoveOverRequest(txn: *Transaction(pb.QuestNpcMoveOverRequest)) !void {
    // The client reports that the quest NPC finished moving into position.
    // No server-side escort state machine runs in 3.8 yet; acknowledge the
    // event so the client can continue its interaction flow.
    _ = txn.message.EntityId;
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn onRecallQuestNpcMoveOverRequest(txn: *Transaction(pb.RecallQuestNpcMoveOverRequest)) !void {
    if (txn.message.QuestId == 0) {
        txn.respond(.{ .ErrorCode = .ErrQuestNotActiveId });
        return;
    }
    txn.respond(.{ .ErrorCode = .Success });
}
