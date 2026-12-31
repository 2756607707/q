const std = @import("std");
const pb = @import("proto").pb;
const mem = @import("../../mem.zig");
const Scene = @import("../../logic/Scene.zig");
const Entity = Scene.Entity;
const FileSystem = @import("common").FileSystem;
const EventQueue = @import("../../logic/EventQueue.zig");
const PlayerID = @import("../../logic/PlayerID.zig");
const Assets = @import("../../data/Assets.zig");
const BuffTimerScheduler = @import("../../logic/schedulers/BuffTimerScheduler.zig");
const buff_helper = @import("../../logic/helpers/buff.zig");

const log = std.log.scoped(.combat_push);
const CombatNotifyMessage = @typeInfo(@FieldType(pb.CombatNotifyData, "Message")).optional.child;

fn ignored(comptime name: []const u8, common: ?pb.CombatCommon) void {
    const entity_id = if (common) |c| c.EntityId else 0;
    log.debug("client push {s} is presentation/AI-only; state unchanged (entity={d})", .{ name, entity_id });
}

fn appendPushNotify(
    receive_data_pack: *std.ArrayList(pb.CombatReceiveData),
    alloc: mem.Alloc,
    entity_id: i64,
    message: CombatNotifyMessage,
) !void {
    try receive_data_pack.append(alloc.arena, .{ .Message = .{
        .CombatNotifyData = .{
            .CombatCommon = .{ .EntityId = entity_id },
            .Message = message,
        },
    } });
}

fn finiteVector(v: pb.Vector) bool {
    return std.math.isFinite(v.X) and std.math.isFinite(v.Y) and std.math.isFinite(v.Z);
}

fn teleportEntity(
    entity_id: i64,
    pos: pb.Vector,
    movable_entities: Scene.Query(&.{ Entity, *Entity.PositionComponent }),
    controlled_entities: Scene.Query(&.{ Entity, *Entity.DirectControlMarker }),
    scene: *Scene,
    sender: PlayerID,
    events: *EventQueue,
) !void {
    if (entity_id <= 0 or !finiteVector(pos)) return;
    const entity, const position_comp = movable_entities.byNetId(entity_id) orelse {
        log.debug("drown teleport for unknown/movable-less entity {d}", .{entity_id});
        return;
    };
    const controlled_by_player = controlled_entities.byNetId(entity_id) != null;
    if (controlled_by_player) {
        for (scene.instance.players) |*player| {
            if (player.id == sender.id) player.location = .{ pos.X, pos.Y, pos.Z };
        }
    }
    position_comp.location = .{ pos.X, pos.Y, pos.Z };
    try events.enqueue(.entity_movement, .{ .entity = entity });
}

pub fn ApplyBuffS2cResponsePush(
    push: pb.ApplyBuffS2cResponsePush,
    common: ?pb.CombatCommon,
) !void {
    const ok = push.ErrorCode == null or push.ErrorCode.? == .Success;
    if (!ok) {
        log.warn("client rejected S2C apply buff handle={d} entity={d} error={?}", .{
            push.Handle,
            if (common) |c| c.EntityId else 0,
            push.ErrorCode,
        });
    } else {
        log.debug("S2C apply buff acknowledged handle={d} active={}", .{ push.Handle, push.IsActive });
    }
}

pub fn RemoveBuffS2cResponsePush(
    push: pb.RemoveBuffS2cResponsePush,
    common: ?pb.CombatCommon,
) !void {
    const ok = push.ErrorCode == null or push.ErrorCode.? == .Success;
    if (!ok) {
        log.warn("client rejected S2C remove buff entity={d} error={?}", .{
            if (common) |c| c.EntityId else 0,
            push.ErrorCode,
        });
    }
}

pub fn RemoveBuffByIdS2cResponsePush(
    push: pb.RemoveBuffByIdS2cResponsePush,
    common: ?pb.CombatCommon,
) !void {
    const ok = push.ErrorCode == null or push.ErrorCode.? == .Success;
    if (!ok) {
        log.warn("client rejected S2C remove buff by id entity={d} error={?}", .{
            if (common) |c| c.EntityId else 0,
            push.ErrorCode,
        });
    }
}

pub fn RemoveGameplayEffectPush(
    push: pb.RemoveGameplayEffectPush,
    common: ?pb.CombatCommon,
    events: *EventQueue,
    scene: *Scene,
    alloc: mem.Alloc,
    query: Scene.Query(&.{ Entity, *Entity.FightBuffComponent }),
) !void {
    const entity_id: i64 = if (push.EntityId != 0)
        push.EntityId
    else if (common) |c|
        c.EntityId
    else
        @intCast(scene.player_id);
    const comps = query.byNetId(entity_id) orelse return;
    if (comps[1].getByHandleId(push.Handle) == null) return;
    const handles = try alloc.arena.alloc(i32, 1);
    handles[0] = push.Handle;
    try events.enqueue(.buff_removal, .{
        .entity = comps[0],
        .handle_ids = handles,
    });
}

pub fn PartUpdatePush(
    push: pb.PartUpdatePush,
    common: ?pb.CombatCommon,
    scene: *Scene,
    fs: *FileSystem,
    alloc: mem.Alloc,
    query: Scene.Query(&.{ Entity, *Entity.PartComponent, ?*Entity.TagComponent }),
    receive_data_pack: *std.ArrayList(pb.CombatReceiveData),
) !void {
    _ = common;
    const comps = query.byNetId(push.EntityId) orelse {
        log.debug("PartUpdatePush for unknown entity {d}", .{push.EntityId});
        return;
    };
    const entity: Entity = comps[0];
    const part_comp = comps[1];
    const maybe_tag = comps[2];
    for (push.PartUpdateInfos.items) |update| {
        for (part_comp.parts) |*part| {
            if (part.index != update.PartIndex) continue;
            if (update.Reset) {
                part.life = part.max_life;
                part.activated = part.birth_activated;
            } else {
                part.activated = update.Activated;
            }
            break;
        }
    }
    try part_comp.syncActiveTags(maybe_tag, alloc.gpa);
    if (maybe_tag) |tag_comp| {
        for (part_comp.parts) |part| {
            if (part.active_tag_id == 0) continue;
            std.log.scoped(.route_trace).info("tag_change source=part_push entity={d} scene={d} tag={d} count={d}", .{
                push.EntityId,
                scene.instance_id,
                part.active_tag_id,
                tag_comp.gameplayTagCount(part.active_tag_id),
            });
        }
    }
    var part_infos: std.ArrayList(pb.PartInformation) = .empty;
    for (part_comp.parts) |part| {
        try part_infos.append(alloc.arena, .{
            .PartIndex = part.index,
            .LifeValue = part.life,
            .LifeMax = part.max_life,
            .Activated = part.activated,
            .PartTag = part.part_tag_id,
        });
    }
    try appendPushNotify(receive_data_pack, alloc, push.EntityId, .{ .PartUpdateNotify = .{
        .EntityId = push.EntityId,
        .PartInfos = part_infos,
    } });
    if (maybe_tag != null) {
        try scene.saveComponents(fs, alloc.gpa, entity, &.{ Entity.PartComponent, Entity.TagComponent });
    } else {
        try scene.saveComponents(fs, alloc.gpa, entity, &.{Entity.PartComponent});
    }
}

pub fn EntityIsVisiblePush(
    push: pb.EntityIsVisiblePush,
    common: ?pb.CombatCommon,
    scene: *Scene,
) !void {
    const entity_id = if (push.Id != 0) push.Id else if (common) |c| c.EntityId else 0;
    const index = scene.net_id_map.get(entity_id) orelse {
        log.debug("EntityIsVisiblePush for unknown entity {d}", .{entity_id});
        return;
    };
    scene.entities.slice().items(.visible)[index] = if (push.IsVisible) .{} else null;
}

pub fn ActorVisiblePush(
    push: pb.ActorVisiblePush,
    scene: *Scene,
) !void {
    const index = scene.net_id_map.get(push.Id) orelse {
        log.debug("ActorVisiblePush for unknown entity {d}", .{push.Id});
        return;
    };
    scene.entities.slice().items(.actor_visible)[index] = if (push.IsActorVisible) .{} else null;
}

pub fn SwitchCharacterStatePush(
    push: pb.SwitchCharacterStatePush,
    common: ?pb.CombatCommon,
    scene: *Scene,
    fs: *FileSystem,
    alloc: mem.Alloc,
    query: Scene.Query(&.{ Entity, *Entity.ConfigComponent }),
) !void {
    const entity_id = if (push.Id != 0) push.Id else if (common) |c| c.EntityId else 0;
    const new_state = push.NewState orelse return;
    const state = std.enums.fromInt(Entity.ConfigComponent.EntityState, @intFromEnum(new_state)) orelse return;
    const comps = query.byNetId(entity_id) orelse return;
    if (comps[1].state == state) return;
    comps[1].state = state;
    try scene.saveComponents(fs, alloc.gpa, comps[0], &.{Entity.ConfigComponent});
}

pub fn DrownPush(
    _: pb.DrownPush,
    common: ?pb.CombatCommon,
) !void {
    ignored("DrownPush", common);
}

// Client-reported scripted battle-net event (battle module side channel). The
// server has no battle-net state to advance, so keep the exhaustive-set test
// honest with an explicit no-op instead of leaving the variant unhandled.
pub fn BattleNetEventPush(
    _: pb.BattleNetEventPush,
    common: ?pb.CombatCommon,
) !void {
    ignored("BattleNetEventPush", common);
}

pub fn DrownEndTeleportPush(
    push: pb.DrownEndTeleportPush,
    common: ?pb.CombatCommon,
    movable_entities: Scene.Query(&.{ Entity, *Entity.PositionComponent }),
    controlled_entities: Scene.Query(&.{ Entity, *Entity.DirectControlMarker }),
    scene: *Scene,
    sender: PlayerID,
    events: *EventQueue,
) !void {
    const entity_id = if (common) |c| c.EntityId else 0;
    const payload = push.ycu orelse return;
    switch (payload) {
        .TeleportPos => |maybe_pos| {
            const pos = maybe_pos orelse return;
            try teleportEntity(entity_id, pos, movable_entities, controlled_entities, scene, sender, events);
        },
    }
}

pub fn MonsterDrownPush(
    push: pb.MonsterDrownPush,
    common: ?pb.CombatCommon,
    movable_entities: Scene.Query(&.{ Entity, *Entity.PositionComponent }),
    controlled_entities: Scene.Query(&.{ Entity, *Entity.DirectControlMarker }),
    scene: *Scene,
    sender: PlayerID,
    events: *EventQueue,
) !void {
    const entity_id = if (common) |c| c.EntityId else 0;
    const pos = push.Pos orelse return;
    try teleportEntity(entity_id, pos, movable_entities, controlled_entities, scene, sender, events);
}

pub fn RoleTagChangePush(
    push: pb.RoleTagChangePush,
    common: ?pb.CombatCommon,
    scene: *Scene,
    fs: *FileSystem,
    alloc: mem.Alloc,
    query: Scene.Query(&.{ Entity, *Entity.TagComponent }),
) !void {
    const entity_id = if (common) |c| c.EntityId else 0;
    if (entity_id == 0 or push.TagId == 0) return;
    const comps = query.byNetId(entity_id) orelse return;
    try comps[1].setGameplayTagCount(alloc.gpa, push.TagId, @max(push.TagCount, 0));
    std.log.scoped(.route_trace).info("tag_change source=role_push scene={d} entity={d} config={d} tag={d} count={d}", .{
        scene.instance_id,
        entity_id,
        scene.entities.items(.config)[comps[0].index].config_id,
        push.TagId,
        comps[1].gameplayTagCount(push.TagId),
    });
    try scene.queueFsmSync(alloc.gpa, entity_id);
    try scene.saveComponents(fs, alloc.gpa, comps[0], &.{Entity.TagComponent});
}

pub fn ClientCurrentRoleReportPush(
    push: pb.ClientCurrentRoleReportPush,
    scene: *Scene,
    fs: *FileSystem,
    alloc: mem.Alloc,
    assets: *const Assets,
    buff_timers: *BuffTimerScheduler,
    io: std.Io,
) !void {
    if (push.PlayerId != 0 and push.PlayerId != scene.player_id) return;
    const formation_index = std.math.cast(usize, scene.formation_info.cur_formation) orelse return;
    if (formation_index >= scene.formation_info.formations.len) return;
    const formation = &scene.formation_info.formations[formation_index];
    if (push.CurrentRoleId == 0) return;

    var valid_role = false;
    for (formation.roles) |maybe_role| {
        const role = maybe_role orelse continue;
        if (role.role_id == push.CurrentRoleId) {
            valid_role = true;
            break;
        }
    }
    if (!valid_role) return;

    if (push.CurrentEntityId > 0) {
        if (scene.net_id_map.get(push.CurrentEntityId)) |entity_index| {
            const config = scene.entities.items(.config)[entity_index];
            if (config.config_id == push.CurrentRoleId) {
                for (&formation.roles) |*maybe_role| {
                    const role = if (maybe_role.*) |*r| r else continue;
                    if (role.role_id == push.CurrentRoleId) role.entity_id = push.CurrentEntityId;
                }
            }
        }
    }

    const previous_role = formation.cur_role;
    if (previous_role == push.CurrentRoleId) return;
    formation.cur_role = push.CurrentRoleId;
    const slice = scene.entities.slice();
    for (slice.items(.config), 0..) |config, index| {
        if (config.config_id == previous_role) {
            slice.items(.visible)[index] = null;
        } else if (config.config_id == push.CurrentRoleId) {
            slice.items(.visible)[index] = .{};
        }
    }
    const now_ms = (std.Io.Clock.awake).now(io).toMilliseconds();
    try buff_timers.ensureAllRegistered(alloc.gpa, scene, assets, now_ms);
    buff_timers.syncAllLeftDurations(scene, now_ms);
    try scene.save(fs, alloc.gpa);
}

pub fn RefreshBuffDurationPush(
    push: pb.RefreshBuffDurationPush,
    common: ?pb.CombatCommon,
    assets: *const Assets,
    buff_timers: *BuffTimerScheduler,
    io: std.Io,
    alloc: mem.Alloc,
    query: Scene.Query(&.{ Entity, *Entity.FightBuffComponent }),
) !void {
    const entity_id = if (common) |c| c.EntityId else 0;
    if (entity_id == 0) return;
    const comps = query.byNetId(entity_id) orelse return;
    const now_ms = (std.Io.Clock.awake).now(io).toMilliseconds();
    for (comps[1].fight_buff_infos) |*buff| {
        if (std.mem.indexOfScalar(i64, push.BuffIds.items, buff.BuffId) == null) continue;
        const buff_data = assets.tables.buff.getDataById(buff.BuffId) orelse continue;
        if (buff_data.DurationPolicy != .HasDuration) continue;
        const duration = buff_helper.configured_duration_seconds(&buff_data);
        if (duration <= 0) continue;
        buff.LeftDuration = duration;
        try buff_timers.refreshBuff(
            alloc.gpa,
            buff.*,
            &buff_data,
            entity_id,
            now_ms,
            .{ .refresh_duration = true, .reset_period = false, .execute_periodic_now = false },
        );
    }
}

pub fn CreateBulletResponsePush(_: pb.CreateBulletResponsePush, common: ?pb.CombatCommon) !void {
    ignored("CreateBulletResponsePush", common);
}
pub fn DestroyBulletResponsePush(_: pb.DestroyBulletResponsePush, common: ?pb.CombatCommon) !void {
    ignored("DestroyBulletResponsePush", common);
}
pub fn MaterialPush(_: pb.MaterialPush, common: ?pb.CombatCommon) !void {
    ignored("MaterialPush", common);
}
pub fn GameplayCuePush(_: pb.GameplayCuePush, common: ?pb.CombatCommon) !void {
    ignored("GameplayCuePush", common);
}
pub fn AnimationStateChangedPush(_: pb.AnimationStateChangedPush, common: ?pb.CombatCommon) !void {
    ignored("AnimationStateChangedPush", common);
}
pub fn AnimationStateInitPush(_: pb.AnimationStateInitPush, common: ?pb.CombatCommon) !void {
    ignored("AnimationStateInitPush", common);
}
pub fn ModifyBulletParamsPush(_: pb.ModifyBulletParamsPush, common: ?pb.CombatCommon) !void {
    ignored("ModifyBulletParamsPush", common);
}
pub fn AiInformationPush(_: pb.AiInformationPush, common: ?pb.CombatCommon) !void {
    ignored("AiInformationPush", common);
}
pub fn ToughCalcExtraRatioChangePush(_: pb.ToughCalcExtraRatioChangePush, common: ?pb.CombatCommon) !void {
    ignored("ToughCalcExtraRatioChangePush", common);
}
pub fn BoneVisibleChangePush(_: pb.BoneVisibleChangePush, common: ?pb.CombatCommon) !void {
    ignored("BoneVisibleChangePush", common);
}
pub fn AiBlackboardsPush(_: pb.AiBlackboardsPush, common: ?pb.CombatCommon) !void {
    ignored("AiBlackboardsPush", common);
}
pub fn AiBlackboardCdPush(_: pb.AiBlackboardCdPush, common: ?pb.CombatCommon) !void {
    ignored("AiBlackboardCdPush", common);
}
pub fn MonsterBoomPush(_: pb.MonsterBoomPush, common: ?pb.CombatCommon) !void {
    ignored("MonsterBoomPush", common);
}
pub fn EntityStaticHookMovePush(
    msg: pb.EntityStaticHookMovePush,
    common: ?pb.CombatCommon,
    scene: *Scene,
    qc: *@import("../../logic/component/player/PlayerQuestComponent.zig"),
    dc: *@import("../../logic/component/player/PlayerDungeonComponent.zig"),
) !void {
    if (common) |source| {
        if (source.EntityId != msg.EntityId) return;
    }
    const target = msg.Target orelse return;
    if ((msg.HookMoveType orelse .Hook) != .Hook) return;
    switch (target) {
        .TargetEntityId => |net| @import("../../logic/quest_runner.zig").onDungeonHookTarget(scene, qc, dc, msg.EntityId, net, null),
        .TargetPos => |maybe_pos| {
            const pos = maybe_pos orelse return;
            @import("../../logic/quest_runner.zig").onDungeonHookTarget(scene, qc, dc, msg.EntityId, 0, .{ pos.X, pos.Y, pos.Z });
        },
    }
}
pub fn ANStartPush(_: pb.ANStartPush, common: ?pb.CombatCommon) !void {
    ignored("ANStartPush", common);
}
pub fn UseSkillFailPush(_: pb.UseSkillFailPush, common: ?pb.CombatCommon) !void {
    ignored("UseSkillFailPush", common);
}
pub fn EnterViewDirectionPush(_: pb.EnterViewDirectionPush, common: ?pb.CombatCommon) !void {
    ignored("EnterViewDirectionPush", common);
}
pub fn ExitViewDirectionPush(_: pb.ExitViewDirectionPush, common: ?pb.CombatCommon) !void {
    ignored("ExitViewDirectionPush", common);
}
pub fn PassiveSkillAddPush(_: pb.PassiveSkillAddPush, common: ?pb.CombatCommon) !void {
    ignored("PassiveSkillAddPush", common);
}
pub fn InterruptSkillInDelayPush(_: pb.InterruptSkillInDelayPush, common: ?pb.CombatCommon) !void {
    ignored("InterruptSkillInDelayPush", common);
}
pub fn TriggerExitSkillPush(_: pb.TriggerExitSkillPush, common: ?pb.CombatCommon) !void {
    ignored("TriggerExitSkillPush", common);
}
pub fn BuffEffectPush(_: pb.BuffEffectPush, common: ?pb.CombatCommon) !void {
    ignored("BuffEffectPush", common);
}
pub fn PassiveSkillRemovePush(_: pb.PassiveSkillRemovePush, common: ?pb.CombatCommon) !void {
    ignored("PassiveSkillRemovePush", common);
}
pub fn RTimeStopInstPush(_: pb.RTimeStopInstPush, common: ?pb.CombatCommon) !void {
    ignored("RTimeStopInstPush", common);
}
pub fn TsAnimNotifyStateAbsoluteTimeStopPush(
    _: pb.TsAnimNotifyStateAbsoluteTimeStopPush,
    common: ?pb.CombatCommon,
) !void {
    ignored("TsAnimNotifyStateAbsoluteTimeStopPush", common);
}
pub fn ExecuteQtePush(_: pb.ExecuteQtePush, common: ?pb.CombatCommon) !void {
    ignored("ExecuteQtePush", common);
}
pub fn MontagePlayPush(_: pb.MontagePlayPush, common: ?pb.CombatCommon) !void {
    ignored("MontagePlayPush", common);
}
pub fn CounterAttackPush(_: pb.CounterAttackPush, common: ?pb.CombatCommon) !void {
    ignored("CounterAttackPush", common);
}
pub fn NewLinkBurstPush(_: pb.NewLinkBurstPush, common: ?pb.CombatCommon) !void {
    ignored("NewLinkBurstPush", common);
}
pub fn RoleGoDownPush(_: pb.RoleGoDownPush, common: ?pb.CombatCommon) !void {
    ignored("RoleGoDownPush", common);
}
pub fn BuffEffectExecutePush(_: pb.BuffEffectExecutePush, common: ?pb.CombatCommon) !void {
    ignored("BuffEffectExecutePush", common);
}
pub fn VisionTriggerPush(_: pb.VisionTriggerPush, common: ?pb.CombatCommon) !void {
    ignored("VisionTriggerPush", common);
}
pub fn MotorIsEnablePush(_: pb.MotorIsEnablePush, common: ?pb.CombatCommon) !void {
    ignored("MotorIsEnablePush", common);
}
pub fn MotorSummonAndRidePush(_: pb.MotorSummonAndRidePush, common: ?pb.CombatCommon) !void {
    ignored("MotorSummonAndRidePush", common);
}
pub fn BulletPatternPush(_: pb.BulletPatternPush, common: ?pb.CombatCommon) !void {
    ignored("BulletPatternPush", common);
}
pub fn QuickHackRamVerifyPush(_: pb.QuickHackRamVerifyPush, common: ?pb.CombatCommon) !void {
    ignored("QuickHackRamVerifyPush", common);
}
pub fn QuickHackOpenPush(_: pb.QuickHackOpenPush, common: ?pb.CombatCommon) !void {
    ignored("QuickHackOpenPush", common);
}
pub fn DodgeInfoPush(_: pb.DodgeInfoPush, common: ?pb.CombatCommon) !void {
    ignored("DodgeInfoPush", common);
}
pub fn RoleTrialSceneRollbackPush(_: pb.RoleTrialSceneRollbackPush, common: ?pb.CombatCommon) !void {
    ignored("RoleTrialSceneRollbackPush", common);
}
pub fn AiTakeControlPush(_: pb.AiTakeControlPush, common: ?pb.CombatCommon) !void {
    ignored("AiTakeControlPush", common);
}
pub fn ActivateLimitResourcePush(_: pb.ActivateLimitResourcePush, common: ?pb.CombatCommon) !void {
    ignored("ActivateLimitResourcePush", common);
}
pub fn SwitchMechaModePush(_: pb.SwitchMechaModePush, common: ?pb.CombatCommon) !void {
    ignored("SwitchMechaModePush", common);
}
