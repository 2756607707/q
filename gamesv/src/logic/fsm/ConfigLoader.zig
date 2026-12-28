const Assets = @import("../../data/Assets.zig");

const AiStateMachineConfig = Assets.DataTables.AiStateMachineConfig;

pub fn fromAiBaseId(
    comptime Component: type,
    ai_id: ?i32,
    assets: *const Assets,
) ?Component {
    const graph = findAiStateMachineGraph(ai_id, assets) orelse return null;
    return .{
        .graph = graph,
        .tag_parents = &assets.tables.gameplay_tag_parent,
    };
}

pub fn hasUsableAiBaseId(ai_id: ?i32, assets: *const Assets) bool {
    return findAiStateMachineGraph(ai_id, assets) != null;
}

pub fn fromStateMachineId(
    comptime Component: type,
    id: []const u8,
    assets: *const Assets,
) !Component {
    const graph = assets.fsm_graphs.get(id) orelse return error.InvalidFsmConfiguration;
    return .{
        .graph = graph,
        .tag_parents = &assets.tables.gameplay_tag_parent,
    };
}

pub fn getCommonFsm(assets: *const Assets) ?AiStateMachineConfig {
    return assets.tables.ai_state_machine_config.getDataById("SM_Common");
}

/// Why a specific AiBase produced no graph, or null when it resolves fine.
/// Spawn uses this to tell the "no AiComponent at all" case (npc/vision props,
/// expected) apart from the "AiBase exists but the graph is missing" case,
/// which is a data bug that would otherwise leave a monster standing still.
pub const AiGraphMiss = enum {
    non_positive_ai_id,
    no_ai_base_row,
    empty_state_machine,
    graph_not_registered,
};

pub fn diagnoseAiBaseId(ai_id: i32, assets: *const Assets) ?AiGraphMiss {
    if (ai_id <= 0) return .non_positive_ai_id;
    const ai_base = assets.tables.ai_base.getDataById(ai_id) orelse return .no_ai_base_row;
    if (ai_base.StateMachine.len == 0) return .empty_state_machine;
    if (assets.fsm_graphs.get(ai_base.StateMachine) == null) return .graph_not_registered;
    return null;
}

/// Resolve the graph for an AiBase, falling back to SM_Common when the named
/// state machine is missing. A common graph still gives the entity a runnable
/// initial state, which beats the silent no-AI spawn we had before.
pub fn findAiStateMachineGraphWithFallback(
    ai_id: ?i32,
    assets: *const Assets,
) ?*const Assets.FsmGraphRegistry.Graph {
    if (findAiStateMachineGraph(ai_id, assets)) |graph| return graph;
    return assets.fsm_graphs.get("SM_Common");
}

fn findAiStateMachineGraph(ai_id: ?i32, assets: *const Assets) ?*const Assets.FsmGraphRegistry.Graph {
    const id = ai_id orelse return null;
    if (id <= 0) return null;

    const ai_base = assets.tables.ai_base.getDataById(id) orelse return null;
    if (ai_base.StateMachine.len == 0) return null;
    return assets.fsm_graphs.get(ai_base.StateMachine);
}
