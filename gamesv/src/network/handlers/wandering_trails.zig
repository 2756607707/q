const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const Transaction = @import("../handlers.zig").Transaction;
const mem = @import("../../mem.zig");
const Assets = @import("../../data/Assets.zig");
const PlayerBasicComponent = @import("../../logic/component/player/PlayerBasicComponent.zig");
const PlayerInventoryComponent = @import("../../logic/component/player/PlayerInventoryComponent.zig");
const PlayerQuestComponent = @import("../../logic/component/player/PlayerQuestComponent.zig");
const PlayerSideQuestComponent = @import("../../logic/component/player/PlayerSideQuestComponent.zig");
const PlayerEchoComponent = @import("../../logic/component/player/PlayerEchoComponent.zig");
const PlayerWorldComponent = @import("../../logic/component/player/PlayerWorldComponent.zig");
const wandering_trails = @import("../../logic/helpers/wandering_trails.zig");

const FileSystem = common.FileSystem;

pub fn onWanderingTrailsDataRequest(
    txn: *Transaction(pb.WanderingTrailsDataRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    quest_comp: *PlayerQuestComponent,
    side_quest_comp: *PlayerSideQuestComponent,
    echo_comp: *PlayerEchoComponent,
    world_comp: *PlayerWorldComponent,
) !void {
    _ = fs;
    const now_ms = (std.Io.Clock.real).now(io).toMilliseconds();
    const ctx: wandering_trails.Context = .{
        .assets = assets,
        .basic_comp = basic_comp,
        .inventory_comp = inventory_comp,
        .quest_comp = quest_comp,
        .side_quest_comp = side_quest_comp,
        .echo_comp = echo_comp,
        .world_comp = world_comp,
        .now_ms = now_ms,
    };

    var zones: std.ArrayList(pb.WanderingTrailsZoneInfo) = .empty;
    for (assets.tables.wandering_trails_zone.items) |row| {
        try zones.append(alloc.arena, .{
            .Id = row.Id,
            .State = wandering_trails.zoneState(&ctx, row.Id, row.UnlockConditionGroup),
            .FinishedConditionIds = try wandering_trails.finishedConditionIds(
                &ctx,
                alloc.arena,
                row.UnlockConditionGroup,
            ),
        });
    }

    var branches: std.ArrayList(pb.WanderingTrailsBranchInfo) = .empty;
    for (assets.tables.wandering_trails_branch.items) |row| {
        try branches.append(alloc.arena, .{
            .Id = row.Id,
            .State = wandering_trails.branchState(&ctx, row.Id, row.UnlockConditionGroup),
            .FinishedConditionIds = try wandering_trails.finishedConditionIds(
                &ctx,
                alloc.arena,
                row.UnlockConditionGroup,
            ),
        });
    }

    var fun_facts: std.ArrayList(pb.WanderingTrailsFunFactInfo) = .empty;
    for (assets.tables.wandering_trails_fun_fact.items) |row| {
        try fun_facts.append(alloc.arena, .{
            .Id = row.Id,
            .State = wandering_trails.funFactState(
                &ctx,
                row.UnlockConditionGroup,
                row.FinishConditionGroup,
            ),
            .UnlockFinishedConditionIds = try wandering_trails.finishedConditionIds(
                &ctx,
                alloc.arena,
                row.UnlockConditionGroup,
            ),
        });
    }

    txn.respond(.{
        .ErrorCode = .Success,
        .Zones = zones,
        .Branches = branches,
        .FunFacts = fun_facts,
    });
}
