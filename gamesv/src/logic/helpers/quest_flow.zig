const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const Assets = @import("../../data/Assets.zig");
const StoryPlan = Assets.StoryPlan;
const Scene = @import("../Scene.zig");
const QuestUiInfo = @import("../../fs/QuestUiInfo.zig");
const FlowInfo = @import("../../fs/FlowInfo.zig");
const file_util = @import("../../fs/file_util.zig");
const comp_util = @import("../component/comp_util.zig");
const condition_eval = @import("condition_eval.zig");
const quest_conditions = @import("quest_conditions.zig");
const PlayerBasicComponent = @import("../component/player/PlayerBasicComponent.zig");
const PlayerQuestComponent = @import("../component/player/PlayerQuestComponent.zig");
const PlayerSideQuestComponent = @import("../component/player/PlayerSideQuestComponent.zig");
const PlayerInventoryComponent = @import("../component/player/PlayerInventoryComponent.zig");
const PlayerEchoComponent = @import("../component/player/PlayerEchoComponent.zig");
const PlayerShopComponent = @import("../component/player/PlayerShopComponent.zig");
const Connection = @import("../../network/Connection.zig");
const mem = @import("../../mem.zig");
const FileSystem = common.FileSystem;

const log = std.log.scoped(.quest_flow);

pub const ConditionParts = struct {
    inventory_comp: ?*const PlayerInventoryComponent = null,
    echo_comp: ?*const PlayerEchoComponent = null,
    shop_comp: ?*const PlayerShopComponent = null,
};

pub fn nowMs(io: std.Io) i64 {
    return (std.Io.Clock.awake).now(io).toMilliseconds();
}

pub fn loadUi(gpa: std.mem.Allocator, arena: std.mem.Allocator, fs: *FileSystem, player_id: i32) !QuestUiInfo {
    return try file_util.loadOrCreateZon(
        QuestUiInfo,
        gpa,
        arena,
        fs,
        "player/{}/quest_ui_info",
        .{player_id},
    );
}

pub fn saveUi(fs: *FileSystem, ui: QuestUiInfo, arena: std.mem.Allocator, player_id: i32) !void {
    const path = try std.fmt.allocPrint(arena, "player/{}/quest_ui_info", .{player_id});
    try comp_util.saveStruct(fs, ui, path, arena);
}

pub fn loadFlow(gpa: std.mem.Allocator, arena: std.mem.Allocator, fs: *FileSystem, player_id: i32) !FlowInfo {
    return try file_util.loadOrCreateZon(
        FlowInfo,
        gpa,
        arena,
        fs,
        "player/{}/flow_info",
        .{player_id},
    );
}

pub fn saveFlow(fs: *FileSystem, info: FlowInfo, arena: std.mem.Allocator, player_id: i32) !void {
    const path = try std.fmt.allocPrint(arena, "player/{}/flow_info", .{player_id});
    try comp_util.saveStruct(fs, info, path, arena);
}

pub fn makeConditionCtx(
    assets: *const Assets,
    basic_comp: *const PlayerBasicComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest: *const PlayerSideQuestComponent,
    extra: ConditionParts,
) condition_eval.Ctx {
    return .{
        .assets = assets,
        .basic_comp = basic_comp,
        .inventory_comp = extra.inventory_comp,
        .quest_comp = quest_comp,
        .side_quest_comp = side_quest,
        .echo_comp = extra.echo_comp,
        .shop_comp = extra.shop_comp,
    };
}

fn hasInt(values: []const i32, needle: i32) bool {
    for (values) |value| {
        if (value == needle) return true;
    }
    return false;
}

pub fn pageTimepointUnlocked(
    assets: *const Assets,
    ctx: condition_eval.Ctx,
    page_id: i32,
) bool {
    var found = false;
    for (assets.tables.quest_time_point_config.items) |tp| {
        if (tp.BranchPage != page_id) continue;
        found = true;
        if (tp.UnlockCondition == 0 or condition_eval.evaluateGroup(ctx, tp.UnlockCondition)) return true;
    }
    return !found;
}

pub fn branchPageUnlocked(
    assets: *const Assets,
    ctx: condition_eval.Ctx,
    page_id: i32,
) bool {
    return pageTimepointUnlocked(assets, ctx, page_id);
}

pub fn buildBranchInfo(
    arena: std.mem.Allocator,
    assets: *const Assets,
    ui: *const QuestUiInfo,
    ctx: condition_eval.Ctx,
) !pb.QuestBranchInfo {
    var infos: std.ArrayList(pb.OneQuestBranchPageInfo) = .empty;
    var unlock_tp: std.ArrayList(i32) = .empty;
    var unlock_groups: std.ArrayList(i32) = .empty;

    for (assets.tables.quest_branch_page_config.items) |page| {
        const selection = ui.findBranchConst(page.Id);
        const cur_branch: i32 = if (selection) |sel| sel.cur_branch else 0;
        var complete: std.ArrayList(i32) = .empty;
        for (page.Branch) |branch_id| {
            const cfg = assets.tables.quest_branch_config.getDataById(branch_id) orelse continue;
            if (cfg.CompleteCondition == 0) continue;
            if (condition_eval.evaluateGroup(ctx, cfg.CompleteCondition)) {
                try complete.append(arena, branch_id);
            }
        }
        try infos.append(arena, .{
            .id = page.Id,
            .CurBranch = cur_branch,
            .CompleteBranches = complete,
        });
    }

    for (assets.tables.quest_time_point_config.items) |tp| {
        if (tp.UnlockCondition == 0 or condition_eval.evaluateGroup(ctx, tp.UnlockCondition)) {
            if (!hasInt(unlock_tp.items, tp.Id)) try unlock_tp.append(arena, tp.Id);
        }
        for (tp.ComponentGroup) |group_id| {
            const group = assets.tables.quest_branch_component_group.getDataById(group_id) orelse continue;
            if (group.UnlockCondition == 0 or condition_eval.evaluateGroup(ctx, group.UnlockCondition)) {
                if (!hasInt(unlock_groups.items, group_id)) try unlock_groups.append(arena, group_id);
            }
        }
    }
    for (assets.tables.quest_branch_component_group.items) |group| {
        if (group.UnlockCondition == 0 or condition_eval.evaluateGroup(ctx, group.UnlockCondition)) {
            // Component groups not referenced by an unlocked timepoint still
            // advertise their unlock state so the client can refresh later.
            if (!hasInt(unlock_groups.items, group.Id) and group.UnlockCondition != 0) {
                try unlock_groups.append(arena, group.Id);
            }
        }
    }

    return .{
        .QuestBranchInfos = infos,
        .UnlockTimePoints = unlock_tp,
        .UnlockBranchComponentsGroup = unlock_groups,
    };
}

fn questFinished(quest_comp: *const PlayerQuestComponent, side_quest: *const PlayerSideQuestComponent, quest_id: i32) bool {
    return quest_comp.info.hasFinished(quest_id) or side_quest.quest.info.hasFinished(quest_id);
}

fn questActive(quest_comp: *const PlayerQuestComponent, side_quest: *const PlayerSideQuestComponent, quest_id: i32) bool {
    return quest_comp.info.current == quest_id or side_quest.quest.info.current == quest_id;
}

const ChapterProgress = struct {
    total: usize = 0,
    finished: usize = 0,
    active: bool = false,
};

fn chapterProgress(assets: *const Assets, quest_comp: *const PlayerQuestComponent, side_quest: *const PlayerSideQuestComponent, chapter_id: i32) ChapterProgress {
    var result: ChapterProgress = .{};
    for (assets.tables.quest_tree_node.items) |node| {
        if (node.ChapterId != chapter_id) continue;
        for (node.QuestArray) |quest_id| {
            result.total += 1;
            if (questFinished(quest_comp, side_quest, quest_id)) {
                result.finished += 1;
            } else if (questActive(quest_comp, side_quest, quest_id)) {
                result.active = true;
            }
        }
    }
    return result;
}

fn lineNodeIds(arena: std.mem.Allocator, assets: *const Assets, line_id: i32) ![]i32 {
    var ids: std.ArrayList(i32) = .empty;
    for (assets.tables.quest_review_node.items) |node| {
        if (node.QuestLine == line_id) try ids.append(arena, node.Id);
    }
    // Order nodes by PosIndex along the configured chain.
    if (ids.items.len > 1) {
        var i: usize = 1;
        while (i < ids.items.len) : (i += 1) {
            var j = i;
            while (j > 0) : (j -= 1) {
                const a = assets.tables.quest_review_node.getDataById(ids.items[j - 1]) orelse break;
                const b = assets.tables.quest_review_node.getDataById(ids.items[j]) orelse break;
                if (a.PosIndex <= b.PosIndex) break;
                const tmp = ids.items[j - 1];
                ids.items[j - 1] = ids.items[j];
                ids.items[j] = tmp;
            }
        }
    }
    return ids.items;
}

pub fn buildReviewNotify(
    arena: std.mem.Allocator,
    assets: *const Assets,
    quest_comp: *const PlayerQuestComponent,
    side_quest: *const PlayerSideQuestComponent,
) !pb.QuestReviewDataNotify {
    var entries: std.ArrayList(pb.QuestReviewItemA) = .empty;
    var tabs: std.ArrayList(pb.QuestReviewItemB) = .empty;
    var nodes: std.ArrayList(pb.QuestReviewItemC) = .empty;
    var lines: std.ArrayList(pb.QuestReviewItemD) = .empty;

    var unlocked_tabs: [64]i32 = undefined;
    var unlocked_tab_count: usize = 0;

    for (assets.tables.quest_review_entry.items) |entry| {
        var unlocked = false;
        if (entry.RelatedQuest.len > 0) {
            unlocked = true;
            for (entry.RelatedQuest) |qid| {
                if (!questFinished(quest_comp, side_quest, qid)) {
                    unlocked = false;
                    break;
                }
            }
        }
        try entries.append(arena, .{
            .cJ1 = entry.Id,
            ._J1 = unlocked,
            .dJ1 = false,
        });
        if (unlocked) {
            for (entry.QuestTabs) |tab_id| {
                if (unlocked_tab_count < unlocked_tabs.len and !hasInt(unlocked_tabs[0..unlocked_tab_count], tab_id)) {
                    unlocked_tabs[unlocked_tab_count] = tab_id;
                    unlocked_tab_count += 1;
                }
            }
        }
    }

    for (assets.tables.quest_review_tab.items) |tab| {
        const prog = chapterProgress(assets, quest_comp, side_quest, tab.QuestTree);
        const unlocked = hasInt(unlocked_tabs[0..unlocked_tab_count], tab.Id) or
            prog.finished > 0 or prog.active;
        try tabs.append(arena, .{
            .mBs = tab.Id,
            .sJ1 = unlocked,
        });
        if (!unlocked) continue;

        const tree = assets.tables.quest_review_tree.getDataById(tab.QuestTree);
        const all_done = prog.total > 0 and prog.finished >= prog.total;
        if (tree) |t| {
            for (t.QuestLines) |line_id| {
                const line = assets.tables.quest_review_line.getDataById(line_id) orelse continue;
                const node_ids = try lineNodeIds(arena, assets, line_id);
                const node_count = node_ids.len;
                if (node_count == 0) {
                    try lines.append(arena, .{ .lJ1 = line.Id, ._J1 = true, .uJ1 = all_done });
                    continue;
                }
                const done_nodes: usize = if (all_done)
                    node_count
                else if (prog.total > 0)
                    @min(node_count, (prog.finished * node_count) / prog.total)
                else
                    0;
                const line_active = done_nodes > 0 or prog.finished > 0 or prog.active or all_done;
                const line_destroyed = done_nodes >= node_count;
                if (line_active) {
                    try lines.append(arena, .{
                        .lJ1 = line.Id,
                        ._J1 = true,
                        .uJ1 = line_destroyed,
                    });
                }
                for (node_ids, 0..) |node_id, idx| {
                    const cfg = assets.tables.quest_review_node.getDataById(node_id) orelse continue;
                    const completed = idx < done_nodes;
                    const active = !completed and idx == done_nodes and
                        (prog.active or all_done or (prog.finished > 0 and prog.finished < prog.total));
                    try nodes.append(arena, .{
                        .b5n = cfg.Id,
                        .sJ1 = completed or active,
                        .aJ1 = active,
                        .hJ1 = completed,
                    });
                }
            }
        }
    }

    return .{
        .ListA = entries,
        .ListB = tabs,
        .ListC = nodes,
        .ListD = lines,
    };
}

pub fn buildTreeUnlock(
    arena: std.mem.Allocator,
    assets: *const Assets,
    quest_comp: *const PlayerQuestComponent,
    side_quest: *const PlayerSideQuestComponent,
) !struct { nodes: []i32, chapters: []i32 } {
    var unlocked_nodes: std.ArrayList(i32) = .empty;
    var unlocked_chapters: std.ArrayList(i32) = .empty;

    for (assets.tables.quest_tree_node.items) |node| {
        if (node.UnlockConditions.len == 0) continue;
        var ok = true;
        for (node.UnlockConditions) |cond_id| {
            const cfg = assets.tables.quest_tree_node_unlock.getDataById(cond_id) orelse {
                ok = false;
                break;
            };
            if (cfg.QuestID != 0 and !questFinished(quest_comp, side_quest, cfg.QuestID)) {
                ok = false;
                break;
            }
        }
        if (ok) try unlocked_nodes.append(arena, node.Id);
    }
    for (assets.tables.quest_tree_chapter.items) |chapter| {
        const prog = chapterProgress(assets, quest_comp, side_quest, chapter.Id);
        if (prog.finished > 0 or prog.active) try unlocked_chapters.append(arena, chapter.Id);
    }
    return .{ .nodes = unlocked_nodes.items, .chapters = unlocked_chapters.items };
}

const FlowSpec = struct {
    inc_id: i64,
    ns: []const u8,
    flow_id: i32,
    state_id: i32,
};

fn currentStepOf(assets: *const Assets, qc: *const PlayerQuestComponent) ?*const StoryPlan.Step {
    const quest = assets.story.get(qc.info.current) orelse return null;
    const idx = qc.step_index;
    if (idx < 0) return null;
    const uidx: usize = @intCast(idx);
    if (uidx >= quest.steps.len) return null;
    return &quest.steps[uidx];
}

fn activeFlowSpec(assets: *const Assets, qc: *const PlayerQuestComponent) ?FlowSpec {
    if (qc.finish_flow_pending and qc.finish_flow_inc != 0) {
        const step = currentStepOf(assets, qc) orelse return null;
        const fi = qc.info.finish_flow_index;
        if (fi < 0) return null;
        const ufi: usize = @intCast(fi);
        if (ufi >= step.finish_flows.len) return null;
        const ref = step.finish_flows[ufi];
        return .{ .inc_id = qc.finish_flow_inc, .ns = ref.ns, .flow_id = ref.id, .state_id = ref.state };
    }
    if (qc.waiting_flow and qc.pending_flow_inc != 0) {
        const step = currentStepOf(assets, qc) orelse return null;
        const ref = qc.selected_flow orelse if (step.flows.len > 0) step.flows[0] else return null;
        return .{ .inc_id = qc.pending_flow_inc, .ns = ref.ns, .flow_id = ref.id, .state_id = ref.state };
    }
    return null;
}

pub fn detectFlowStart(
    assets: *const Assets,
    gpa: std.mem.Allocator,
    fs: *FileSystem,
    arena: std.mem.Allocator,
    player_id: i32,
    quest_comp: *const PlayerQuestComponent,
    side_quest: *const PlayerSideQuestComponent,
    io: std.Io,
) void {
    const spec_main = activeFlowSpec(assets, quest_comp);
    const spec_side = activeFlowSpec(assets, &side_quest.quest);
    const spec = spec_main orelse spec_side;
    var info = loadFlow(gpa, arena, fs, player_id) catch |err| {
        log.warn("failed to load flow info: {t}", .{err});
        return;
    };
    defer info.deinit(gpa);
    var changed = false;
    if (spec) |s| {
        if (info.active_inc != s.inc_id) {
            const idx = FlowInfo.ensureEntry(&info, gpa, s.inc_id) catch return;
            var entry = &info.entries[idx];
            if (entry.started_ms == 0) entry.started_ms = nowMs(io);
            if (s.ns.len != 0) FlowInfo.setFlowName(entry, gpa, s.ns);
            if (s.flow_id != 0) entry.flow_id = s.flow_id;
            if (s.state_id != 0) entry.state_id = s.state_id;
            entry.ended = false;
            entry.ended_ms = 0;
            info.active_inc = s.inc_id;
            changed = true;
        }
    } else if (info.active_inc != 0) {
        if (FlowInfo.findIndex(&info, info.active_inc)) |idx| {
            if (!info.entries[idx].ended) {
                info.entries[idx].ended = true;
                info.entries[idx].ended_ms = nowMs(io);
                changed = true;
            }
        }
        info.active_inc = 0;
        changed = true;
    }
    if (changed) {
        saveFlow(fs, info, arena, player_id) catch |err| {
            log.warn("failed to save flow info: {t}", .{err});
        };
    }
}

pub fn fillFlowEntryFromActive(
    assets: *const Assets,
    gpa: std.mem.Allocator,
    info: *FlowInfo,
    inc_id: i64,
    quest_comp: *const PlayerQuestComponent,
    side_quest: *const PlayerSideQuestComponent,
) void {
    const spec = activeFlowSpec(assets, quest_comp) orelse activeFlowSpec(assets, &side_quest.quest) orelse return;
    if (spec.inc_id != inc_id) return;
    const idx = FlowInfo.ensureEntry(info, gpa, inc_id) catch return;
    var entry = &info.entries[idx];
    if (spec.ns.len != 0) FlowInfo.setFlowName(entry, gpa, spec.ns);
    if (spec.flow_id != 0) entry.flow_id = spec.flow_id;
    if (spec.state_id != 0) entry.state_id = spec.state_id;
}

pub const InteractReady = struct {
    quest_id: i32,
    giver_entity_id: i64,
};

pub fn questPrereqsDone(
    assets: *const Assets,
    basic_comp: *const PlayerBasicComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest: *const PlayerSideQuestComponent,
    quest: *const StoryPlan.Quest,
) bool {
    const ctx: quest_conditions.Ctx = .{
        .assets = assets,
        .basic_comp = basic_comp,
        .qc = quest_comp,
        .sibling = &side_quest.quest,
    };
    return quest_conditions.provideDone(ctx, quest);
}

pub fn giverEntityFor(assets: *const Assets, quest_id: i32) ?i64 {
    if (assets.tables.quest_data.getDataById(quest_id)) |row| {
        if (row.Data.AddInteractOption) |opt| {
            if (opt.EntityId > 0) return opt.EntityId;
        }
    }
    if (assets.story.get(quest_id)) |quest| {
        if (quest.giver_entity_id > 0) return quest.giver_entity_id;
    }
    return null;
}

const PlayerWorldComponent = @import("../component/player/PlayerWorldComponent.zig");

pub fn canAcceptHeld(quest: *const StoryPlan.Quest, assets: *const Assets, main: *const PlayerQuestComponent, side: *const PlayerQuestComponent, basic: *const PlayerBasicComponent, world: *const PlayerWorldComponent, scene_id: i32) bool {
    if (!quest.side or quest.steps.len == 0 or quest.steps[0].scene_id == 0 or !std.mem.eql(u8, quest.distribute, "Hold")) return false;
    if (side.info.current != 0 or main.flowBusy() or quest.dungeon != scene_id) return false;
    if (main.info.hasFinished(quest.id) or side.info.hasFinished(quest.id)) return false;
    return quest_conditions.provideDone(.{
        .assets = assets, .basic_comp = basic, .qc = side, .sibling = main, .side = true, .world_comp = world,
    }, quest);
}

pub fn findReadyInteractQuests(
    arena: std.mem.Allocator,
    assets: *const Assets,
    basic_comp: *const PlayerBasicComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest: *const PlayerSideQuestComponent,
    ui: *const QuestUiInfo,
    scene_instance_id: i32,
    offer_held: ?*const PlayerWorldComponent,
) ![]InteractReady {
    var ready: std.ArrayList(InteractReady) = .empty;
    for (assets.story.quests) |*quest| {
        if (!quest.side) continue;
        // Only the quest UI requests held offers. NPC lookups never accept them.
        if (offer_held) |world| {
            if (canAcceptHeld(quest, assets, quest_comp, &side_quest.quest, basic_comp, world, scene_instance_id) and
                !QuestUiInfo.contains(ui.abandoned_quests, quest.id))
            {
                try ready.append(arena, .{ .quest_id = quest.id, .giver_entity_id = 0 });
                continue;
            }
        }
        if (!std.mem.eql(u8, quest.distribute, "Interact")) continue;
        if (quest.dungeon != scene_instance_id) continue;
        if (quest_comp.info.hasFinished(quest.id) or side_quest.quest.info.hasFinished(quest.id)) continue;
        if (side_quest.quest.info.current == quest.id) continue;
        if (QuestUiInfo.contains(ui.abandoned_quests, quest.id)) continue;
        if (!questPrereqsDone(assets, basic_comp, quest_comp, side_quest, quest)) continue;
        const giver = giverEntityFor(assets, quest.id) orelse continue;
        try ready.append(arena, .{ .quest_id = quest.id, .giver_entity_id = giver });
    }
    return ready.items;
}

pub fn requestEntityMatches(scene: *const Scene, request_entity_id: i64, config_id: i64) bool {
    if (request_entity_id == config_id) return true;
    if (scene.net_id_map.get(request_entity_id)) |index| {
        const slice = scene.entities.slice();
        return slice.items(.config)[index].config_id == @as(i32, @intCast(config_id));
    }
    return false;
}

pub fn acceptInteractQuest(
    gpa: std.mem.Allocator,
    fs: *FileSystem,
    arena: std.mem.Allocator,
    side_quest: *PlayerSideQuestComponent,
    quest: *const StoryPlan.Quest,
    scene_instance_id: i32,
    io: std.Io,
) !void {
    const qc = &side_quest.quest;
    qc.info.current = quest.id;
    qc.info.step = quest.first_step;
    qc.info.step_action = 0;
    qc.info.finish_flow_index = 0;
    qc.active = false;
    qc.step_index = qc.info.step;
    qc.start_delay_ms = nowMs(io) + 300;
    qc.last_scene_instance = scene_instance_id;
    qc.resetStepRuntime(gpa);
    const path = try std.fmt.allocPrint(arena, "player/{}/{s}", .{ qc.player_id, qc.data_path });
    try comp_util.saveStruct(fs, qc.info, path, arena);
}

fn intList(arena: std.mem.Allocator, values: []const i32) std.ArrayList(i32) {
    var list: std.ArrayList(i32) = .empty;
    list.appendSlice(arena, values) catch {};
    return list;
}

pub fn notifyFlowAbort(
    conn: *Connection,
    alloc: mem.Alloc,
    io: std.Io,
    inc: i64,
    ns: []const u8,
    flow_id: i32,
    state_id: i32,
) void {
    if (inc <= 0) return;
    conn.push(alloc.gpa, io, pb.FlowEndNotify{ .FlowIncId = inc }) catch {};
    conn.push(alloc.gpa, io, pb.FlowSkipBlackScreenNotify{
        .StateId = state_id,
        .FlowListName = ns,
        .FlowId = flow_id,
        .FadeOutScreen = true,
    }) catch {};
}

pub fn syncLogin(
    arena: std.mem.Allocator,
    gpa: std.mem.Allocator,
    fs: *FileSystem,
    assets: *const Assets,
    conn: *Connection,
    io: std.Io,
    player_id: i32,
    quest_comp: *const PlayerQuestComponent,
    side_quest: *const PlayerSideQuestComponent,
) void {
    var ui = loadUi(gpa, arena, fs, player_id) catch return;
    defer ui.deinit(gpa);

    const review = buildReviewNotify(arena, assets, quest_comp, side_quest) catch null;
    if (review) |notify| {
        conn.push(gpa, io, notify) catch {};
    }
    ui.review_last_finished_count = @intCast(quest_comp.info.finished.len);
    ui.review_last_current = quest_comp.info.current;
    ui.review_last_side_finished_count = @intCast(side_quest.quest.info.finished.len);

    if (ui.red_dots.len != 0) {
        conn.push(gpa, io, pb.QuestRedDotNotify{ .QuestId = intList(arena, ui.red_dots) }) catch {};
    }
    if (ui.tracked_quest_id != 0) {
        conn.push(gpa, io, pb.TraceQuestNotify{ .QuestId = ui.tracked_quest_id }) catch {};
    }
    if (ui.focus_quest_id != 0) {
        conn.push(gpa, io, pb.FocusQuestSetNotify{
            .FocusQuestId = ui.focus_quest_id,
            .Reason = .Inherit,
        }) catch {};
    }

    const tree = buildTreeUnlock(arena, assets, quest_comp, side_quest) catch null;
    if (tree) |t| {
        _ = QuestUiInfo.replaceIntList(&ui.tree_nodes_unlocked, gpa, t.nodes) catch false;
        _ = QuestUiInfo.replaceIntList(&ui.tree_chapters_unlocked, gpa, t.chapters) catch false;
        conn.push(gpa, io, pb.QuestTreeServerUnlockNotify{
            .ListA = intList(arena, t.nodes),
            .ListB = intList(arena, t.chapters),
        }) catch {};
    }
    saveUi(fs, ui, arena, player_id) catch {};
}

pub fn syncQuestUiOnTick(
    arena: std.mem.Allocator,
    gpa: std.mem.Allocator,
    fs: *FileSystem,
    assets: *const Assets,
    conn: *Connection,
    io: std.Io,
    player_id: i32,
    basic_comp: *const PlayerBasicComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest: *const PlayerSideQuestComponent,
    scene_instance_id: i32,
    world: *const PlayerWorldComponent,
) void {
    var ui = loadUi(gpa, arena, fs, player_id) catch return;
    defer ui.deinit(gpa);
    var changed = false;

    const ready = findReadyInteractQuests(arena, assets, basic_comp, quest_comp, side_quest, &ui, scene_instance_id, world) catch &.{};
    for (ready) |r| {
        if (!QuestUiInfo.contains(ui.offered_quests, r.quest_id)) {
            QuestUiInfo.addUnique(&ui.offered_quests, gpa, r.quest_id) catch {};
            changed = true;
            conn.push(gpa, io, pb.QuestStateUpdateNotify{
                .Reason = 1,
                .QuestId = r.quest_id,
            }) catch {};
        }
    }
    var idx: usize = 0;
    while (idx < ui.offered_quests.len) {
        const qid = ui.offered_quests[idx];
        var still_ready = false;
        for (ready) |r| {
            if (r.quest_id == qid) {
                still_ready = true;
                break;
            }
        }
        if (!still_ready) {
            QuestUiInfo.removeValue(&ui.offered_quests, gpa, qid);
            changed = true;
            conn.push(gpa, io, pb.QuestStateUpdateNotify{
                .Reason = 0,
                .QuestId = qid,
            }) catch {};
            continue;
        }
        idx += 1;
    }

    if (buildTreeUnlock(arena, assets, quest_comp, side_quest)) |tree| {
        var tree_changed = false;
        if (QuestUiInfo.replaceIntList(&ui.tree_nodes_unlocked, gpa, tree.nodes) catch false) tree_changed = true;
        if (QuestUiInfo.replaceIntList(&ui.tree_chapters_unlocked, gpa, tree.chapters) catch false) tree_changed = true;
        if (tree_changed) {
            changed = true;
            conn.push(gpa, io, pb.QuestTreeServerUnlockNotify{
                .ListA = intList(arena, tree.nodes),
                .ListB = intList(arena, tree.chapters),
            }) catch {};
        }
    } else |_| {}

    const cond_ctx = makeConditionCtx(assets, basic_comp, quest_comp, side_quest, .{});
    if (buildBranchInfo(arena, assets, &ui, cond_ctx)) |branch_info| {
        var branch_changed = false;
        if (QuestUiInfo.replaceIntList(&ui.branch_timepoints_unlocked, gpa, branch_info.UnlockTimePoints.items) catch false) branch_changed = true;
        if (QuestUiInfo.replaceIntList(&ui.branch_groups_unlocked, gpa, branch_info.UnlockBranchComponentsGroup.items) catch false) branch_changed = true;
        if (branch_changed) {
            changed = true;
            conn.push(gpa, io, pb.QuestMultiLineAddNotify{
                .BranchInfo = branch_info,
                .ErrorCode = .Success,
            }) catch {};
        }
    } else |_| {}

    const fcount: i32 = @intCast(quest_comp.info.finished.len);
    const scount: i32 = @intCast(side_quest.quest.info.finished.len);
    if (ui.review_last_finished_count != fcount or
        ui.review_last_current != quest_comp.info.current or
        ui.review_last_side_finished_count != scount)
    {
        ui.review_last_finished_count = fcount;
        ui.review_last_current = quest_comp.info.current;
        ui.review_last_side_finished_count = scount;
        changed = true;
        if (buildReviewNotify(arena, assets, quest_comp, side_quest)) |notify| {
            conn.push(gpa, io, notify) catch {};
        } else |_| {}
    }

    if (changed) saveUi(fs, ui, arena, player_id) catch {};
}
