const PlayerSideQuestComponent = @This();
const std = @import("std");
const common = @import("common");
const PlayerQuestComponent = @import("PlayerQuestComponent.zig");

const Allocator = std.mem.Allocator;
const FileSystem = common.FileSystem;

pub const data_path = "side_quest_info";

player_id: i32,
quest: PlayerQuestComponent,

pub fn init(gpa: Allocator, fs: *FileSystem, player_id: i32) !PlayerSideQuestComponent {
    var quest = try PlayerQuestComponent.initPath(gpa, fs, player_id, data_path);
    // Keep side flow inc ids disjoint from the main story's; both engines see
    // every FlowEndRequest and match by inc id.
    if (quest.info.flow_inc < 1_000_000) quest.info.flow_inc = 1_000_000;
    return .{
        .player_id = player_id,
        .quest = quest,
    };
}

pub fn deinit(comp: *PlayerSideQuestComponent, gpa: Allocator) void {
    comp.quest.deinit(gpa);
}
