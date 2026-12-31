const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const mem = @import("../../mem.zig");
const Transaction = @import("../handlers.zig").Transaction;
const Assets = @import("../../data/Assets.zig");
const FileSystem = common.FileSystem;
const EventQueue = @import("../../logic/EventQueue.zig");
const PlayerBasicComponent = @import("../../logic/component/player/PlayerBasicComponent.zig");
const PlayerInventoryComponent = @import("../../logic/component/player/PlayerInventoryComponent.zig");
const PlayerRoleComponent = @import("../../logic/component/player/PlayerRoleComponent.zig");
const PlayerWeaponComponent = @import("../../logic/component/player/PlayerWeaponComponent.zig");
const PlayerEchoComponent = @import("../../logic/component/player/PlayerEchoComponent.zig");
const PlayerQuestComponent = @import("../../logic/component/player/PlayerQuestComponent.zig");
const PlayerSideQuestComponent = @import("../../logic/component/player/PlayerSideQuestComponent.zig");
const PlayerDungeonComponent = @import("../../logic/component/player/PlayerDungeonComponent.zig");
const simple_activity2 = @import("../../logic/helpers/simple_activity2.zig");
const activity_leftover_l3 = @import("../../logic/helpers/activity_leftover_l3.zig");

const log = std.log.scoped(.ciaccona40);

fn makeCtx(
    txn: anytype,
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    events: *EventQueue,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    role_comp: *PlayerRoleComponent,
    weapon_comp: *PlayerWeaponComponent,
    echo_comp: *PlayerEchoComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
    dungeon_comp: *const PlayerDungeonComponent,
) simple_activity2.Ctx {
    return .{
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
        .dungeon_comp = dungeon_comp,
    };
}

fn buildContext(ctx: simple_activity2.Ctx, activity_id: i32) simple_activity2.BuildContext {
    return .{
        .allocator = ctx.alloc.arena,
        .assets = ctx.assets,
        .fs = ctx.fs,
        .player_id = ctx.player_id,
        .activity_id = activity_id,
        .now = std.Io.Clock.real.now(ctx.io).toSeconds(),
        .basic_comp = ctx.basic_comp,
        .inventory_comp = ctx.inventory_comp,
        .quest_comp = ctx.quest_comp,
        .side_quest_comp = ctx.side_quest_comp,
        .echo_comp = ctx.echo_comp,
        .dungeon_comp = ctx.dungeon_comp,
    };
}

const Snapshot = struct {
    chapters: std.ArrayList(pb.CiacconaChapterPbData) = .empty,
    schedule: std.ArrayList(pb.CiacconaScheduleRewardPbData) = .empty,
    results: std.ArrayList(pb.CiacconaActivityResultPbData) = .empty,
    inspiration: pb.CiacconaInspirationPbData = .{},
    state1_unlock: bool = false,
    state2_unlock: bool = false,
};

fn takeSnapshot(ctx: simple_activity2.Ctx, activity_id: i32) ?Snapshot {
    const built = activity_leftover_l3.buildCiaccona(buildContext(ctx, activity_id)) catch |err| {
        log.warn("build ciaccona snapshot failed for activity {d}: {t}", .{ activity_id, err });
        return null;
    };
    var snap: Snapshot = .{};
    snap.chapters = activity_leftover_l3.ciacconaChapters40(ctx.alloc.arena, built.ChapterData.items) catch return null;
    snap.schedule = activity_leftover_l3.ciacconaScheduleRewards40(ctx.alloc.arena, built.ProgressRewardData.items) catch return null;
    snap.results = activity_leftover_l3.ciacconaActivityResults40(ctx.alloc.arena, built.EndingData.items) catch return null;
    if (built.CiacconaGalInspirationData) |insp| snap.inspiration = activity_leftover_l3.ciacconaInspiration40(insp);
    snap.state1_unlock = built.State2Unlock;
    snap.state2_unlock = built.State3Unlock;
    return snap;
}

fn pushChapters(txn: anytype, ctx: simple_activity2.Ctx, activity_id: i32) void {
    const snap = takeSnapshot(ctx, activity_id) orelse return;
    txn.conn.push(ctx.alloc.gpa, ctx.io, pb.ChapterUpdateNotify{
        .ActivityId = activity_id,
        .ChapterDatas = snap.chapters,
    }) catch |err| log.warn("push ChapterUpdateNotify failed: {t}", .{err});
}

fn pushInspiration(txn: anytype, ctx: simple_activity2.Ctx, activity_id: i32) void {
    const snap = takeSnapshot(ctx, activity_id) orelse return;
    txn.conn.push(ctx.alloc.gpa, ctx.io, pb.InspirationUpdateNotify{
        .ActivityId = activity_id,
        .InspirationData = snap.inspiration,
    }) catch |err| log.warn("push InspirationUpdateNotify failed: {t}", .{err});
}

fn pushSchedule(txn: anytype, ctx: simple_activity2.Ctx, activity_id: i32) void {
    const snap = takeSnapshot(ctx, activity_id) orelse return;
    txn.conn.push(ctx.alloc.gpa, ctx.io, pb.ScheduleRewardUpdateNotify{
        .ActivityId = activity_id,
        .ScheduleRewardDatas = snap.schedule,
    }) catch |err| log.warn("push ScheduleRewardUpdateNotify failed: {t}", .{err});
}

fn pushResults(txn: anytype, ctx: simple_activity2.Ctx, activity_id: i32) void {
    const snap = takeSnapshot(ctx, activity_id) orelse return;
    txn.conn.push(ctx.alloc.gpa, ctx.io, pb.ActivityResultUpdateNotify{
        .ActivityId = activity_id,
        .ActivityResultDatas = snap.results,
    }) catch |err| log.warn("push ActivityResultUpdateNotify failed: {t}", .{err});
}

pub fn onAddChapterResultRequest(
    txn: *Transaction(pb.AddChapterResultRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    events: *EventQueue,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    role_comp: *PlayerRoleComponent,
    weapon_comp: *PlayerWeaponComponent,
    echo_comp: *PlayerEchoComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
    dungeon_comp: *const PlayerDungeonComponent,
) !void {
    const ctx = makeCtx(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp, dungeon_comp);
    const result = try activity_leftover_l3.finishCiacconaSubEnding(
        ctx,
        txn.message.ActivityId,
        txn.message.ChapterId,
        txn.message.ResultId,
    );
    if (result.code == .Success) {
        const activity_id = activity_leftover_l3.resolveCiacconaActivityId(assets, txn.message.ActivityId);
        pushChapters(txn, ctx, activity_id);
    }
    txn.respond(.{ .ErrorCode = result.code });
}

pub fn onChapterResultRewardRequest(
    txn: *Transaction(pb.ChapterResultRewardRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    events: *EventQueue,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    role_comp: *PlayerRoleComponent,
    weapon_comp: *PlayerWeaponComponent,
    echo_comp: *PlayerEchoComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
    dungeon_comp: *const PlayerDungeonComponent,
) !void {
    const ctx = makeCtx(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp, dungeon_comp);
    const result = try activity_leftover_l3.claimCiacconaSubEndingReward(
        ctx,
        txn.message.ActivityId,
        txn.message.ChapterId,
        txn.message.ResultId,
    );
    if (result.code == .Success) {
        const activity_id = activity_leftover_l3.resolveCiacconaActivityId(assets, txn.message.ActivityId);
        pushChapters(txn, ctx, activity_id);
    }
    txn.respond(.{ .ErrorCode = result.code });
}

pub fn onInspirationUnlockChoiceRequest(
    txn: *Transaction(pb.InspirationUnlockChoiceRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    events: *EventQueue,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    role_comp: *PlayerRoleComponent,
    weapon_comp: *PlayerWeaponComponent,
    echo_comp: *PlayerEchoComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
    dungeon_comp: *const PlayerDungeonComponent,
) !void {
    const ctx = makeCtx(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp, dungeon_comp);
    const result = try activity_leftover_l3.unlockCiacconaChoice(
        ctx,
        txn.message.ActivityId,
        txn.message.ChapterId,
        txn.message.ChoiceId,
    );
    if (result.code == .Success) {
        const activity_id = activity_leftover_l3.resolveCiacconaActivityId(assets, txn.message.ActivityId);
        pushInspiration(txn, ctx, activity_id);
        pushChapters(txn, ctx, activity_id);
    }
    txn.respond(.{ .ErrorCode = result.code });
}

pub fn onActivityResultRewardRequest(
    txn: *Transaction(pb.ActivityResultRewardRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    events: *EventQueue,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    role_comp: *PlayerRoleComponent,
    weapon_comp: *PlayerWeaponComponent,
    echo_comp: *PlayerEchoComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
    dungeon_comp: *const PlayerDungeonComponent,
) !void {
    const ctx = makeCtx(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp, dungeon_comp);
    const result = try activity_leftover_l3.claimCiacconaEndingReward(
        ctx,
        txn.message.ActivityId,
        txn.message.ResultId,
    );
    if (result.code == .Success) {
        const activity_id = activity_leftover_l3.resolveCiacconaActivityId(assets, txn.message.ActivityId);
        pushResults(txn, ctx, activity_id);
    }
    txn.respond(.{
        .ErrorCode = result.code,
        .TakeRewardResultIds = result.claimed_ids,
    });
}

pub fn onScheduleRewardRequest(
    txn: *Transaction(pb.ScheduleRewardRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    events: *EventQueue,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    role_comp: *PlayerRoleComponent,
    weapon_comp: *PlayerWeaponComponent,
    echo_comp: *PlayerEchoComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
    dungeon_comp: *const PlayerDungeonComponent,
) !void {
    const ctx = makeCtx(txn, alloc, io, fs, assets, events, basic_comp, inventory_comp, role_comp, weapon_comp, echo_comp, quest_comp, side_quest_comp, dungeon_comp);
    const result = try activity_leftover_l3.claimCiacconaProgressReward(
        ctx,
        txn.message.ActivityId,
        txn.message.RewardId,
    );
    if (result.code == .Success) {
        const activity_id = activity_leftover_l3.resolveCiacconaActivityId(assets, txn.message.ActivityId);
        pushSchedule(txn, ctx, activity_id);
    }
    txn.respond(.{ .ErrorCode = result.code });
}
