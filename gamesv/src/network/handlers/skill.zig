const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const mem = @import("../../mem.zig");
const Scene = @import("../../logic/Scene.zig");
const Assets = @import("../../data/Assets.zig");
const dispatch = @import("combat.zig");
const daily_progress = @import("../../logic/helpers/daily_progress.zig");
const PlayerBasicComponent = @import("../../logic/component/player/PlayerBasicComponent.zig");

const FileSystem = common.FileSystem;
const PlayerQuestComponent = @import("../../logic/component/player/PlayerQuestComponent.zig");
const quest_runner = @import("../../logic/quest_runner.zig");

// SkillType enum (SkillType.json): 3 = 共鸣解放, 5 = 变奏技能.
const skill_type_liberation: i32 = 3;
const skill_type_variation: i32 = 5;

pub fn SkillRequest(
    txn: *dispatch.CombatRequestTxn(.SkillRequest),
    scene: *Scene,
    assets: *const Assets,
    basic_comp: *const PlayerBasicComponent,
    fs: *FileSystem,
    alloc: mem.Alloc,
    quest: *PlayerQuestComponent,
    dungeon: *@import("../../logic/component/player/PlayerDungeonComponent.zig"),
) !void {
    if (commonEntityId(txn.common)) |entity| {
        if (skillId(txn.payload.UseSkillInfo)) |id| {
            _ = try quest_runner.onQuestSkill(quest, scene, assets, basic_comp, fs, alloc, entity, id);
            quest_runner.onDungeonSkill(quest, scene, dungeon, assets, entity, id);
        }
    }
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn UseSkillRequest(
    txn: *dispatch.CombatRequestTxn(.UseSkillRequest),
    scene: *Scene,
    io: std.Io,
    alloc: mem.Alloc,
    fs: *FileSystem,
    assets: *const Assets,
    basic_comp: *const PlayerBasicComponent,
    quest: *PlayerQuestComponent,
    dungeon: *@import("../../logic/component/player/PlayerDungeonComponent.zig"),
) !void {
    const request: pb.UseSkillRequest = txn.payload;
    var skill_id: ?i32 = null;
    if (commonEntityId(txn.common)) |entity_id| {
        if (skillId(request.UseSkillInfo)) |id| {
            skill_id = id;
            _ = try quest_runner.onQuestSkill(quest, scene, assets, basic_comp, fs, alloc, entity_id, id);
            quest_runner.onDungeonSkill(quest, scene, dungeon, assets, entity_id, id);
            try scene.noteFsmSkillStart(alloc.gpa, entity_id, id, queryNow(io));
        }
    }
    if (skill_id) |id| {
        const row = assets.tables.skill.getDataById(id) orelse null;
        if (row) |config| {
            const kind: ?daily_progress.Kind = switch (config.SkillType) {
                skill_type_variation => .variation_skill,
                skill_type_liberation => .liberation_skill,
                else => null,
            };
            if (kind) |counter_kind| {
                daily_progress.bump(.{
                    .gpa = alloc.gpa,
                    .arena = alloc.arena,
                    .fs = fs,
                    .player_id = basic_comp.player_id,
                }, counter_kind, 1);
            }
        }
    }
    txn.respond(.{
        .ErrorCode = .Success,
        .UseSkillInfo = request.UseSkillInfo,
        .SkillSingleId = request.SkillSingleId,
    });
}

pub fn EndSkillRequest(
    txn: *dispatch.CombatRequestTxn(.EndSkillRequest),
    scene: *Scene,
    io: std.Io,
    alloc: mem.Alloc,
) !void {
    const request: pb.EndSkillRequest = txn.payload;
    if (commonEntityId(txn.common)) |entity_id| {
        if (skillId(request.UseSkillInfo)) |skill_id| {
            try scene.signalFsmSkillEnd(alloc.gpa, entity_id, skill_id, queryNow(io));
        }
    }
    txn.respond(.{
        .ErrorCode = .Success,
        .UseSkillInfo = request.UseSkillInfo,
        .SkillSingleId = request.SkillSingleId,
    });
}

pub fn EndSkillPush(
    push: pb.EndSkillPush,
    combat_common: ?pb.CombatCommon,
    scene: *Scene,
    io: std.Io,
    alloc: mem.Alloc,
) !void {
    const entity_id = commonEntityId(combat_common) orelse return;
    const skill_id = skillId(push.UseSkillInfo) orelse return;
    try scene.signalFsmSkillEnd(alloc.gpa, entity_id, skill_id, queryNow(io));
}

fn skillId(info: ?pb.UseSkillInformation) ?i32 {
    const value = info orelse return null;
    if (value.SkillId <= 0) return null;
    return std.math.cast(i32, value.SkillId);
}

fn commonEntityId(combat_common: ?pb.CombatCommon) ?i64 {
    const value = combat_common orelse return null;
    if (value.EntityId == 0) return null;
    return value.EntityId;
}

fn queryNow(io: std.Io) i64 {
    const rtc: std.Io.Clock = .awake;
    return rtc.now(io).toMilliseconds();
}
