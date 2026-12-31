const std = @import("std");
const pb = @import("proto").pb;
const dispatch = @import("combat.zig");
const mem = @import("../../mem.zig");
const Scene = @import("../../logic/Scene.zig");
const Entity = Scene.Entity;
const FileSystem = @import("common").FileSystem;
const EventQueue = @import("../../logic/EventQueue.zig");

const CombatNotifyMessage = @typeInfo(@FieldType(pb.CombatNotifyData, "Message")).optional.child;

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

fn appendNotify(
    txn: anytype,
    alloc: mem.Alloc,
    entity_id: i64,
    message: CombatNotifyMessage,
) !void {
    try appendPushNotify(txn.receive_data_pack, alloc, entity_id, message);
}

pub fn ANStartRequest(txn: *dispatch.CombatRequestTxn(.ANStartRequest)) !void {
    const resp: pb.ANStartResponse = .{
        .SkillId = txn.payload.SkillId,
        .MontageIndex = txn.payload.MontageIndex,
        .AnIndex = txn.payload.AnIndex,
        .Error = .{ .ErrorCode = .Success },
    };
    txn.respond(resp);
}

pub fn UseSkillFailRequest(txn: *dispatch.CombatRequestTxn(.UseSkillFailRequest)) !void {
    const resp: pb.UseSkillFailResponse = .{
        .SkillId = txn.payload.SkillId,
        .Error = .{ .ErrorCode = .Success },
    };
    txn.respond(resp);
}

pub fn InterruptSkillInDelayRequest(
    txn: *dispatch.CombatRequestTxn(.InterruptSkillInDelayRequest),
) !void {
    txn.respond(.{
        .SkillId = txn.payload.SkillId,
        .ErrorCode = .Success,
    });
}

pub fn ClientCurrentRoleReportRequest(
    txn: *dispatch.CombatRequestTxn(.ClientCurrentRoleReportRequest),
) !void {
    txn.respond(.{
        .PlayerId = txn.payload.PlayerId,
        .CurrentEntityId = txn.payload.CurrentEntityId,
        .ErrorCode = .Success,
    });
}

pub fn RemoveGameplayEffectRequest(
    txn: *dispatch.CombatRequestTxn(.RemoveGameplayEffectRequest),
    events: *EventQueue,
    scene: *Scene,
    alloc: mem.Alloc,
    query: Scene.Query(&.{ Entity, *Entity.FightBuffComponent }),
) !void {
    const req = txn.payload;
    const entity_id: i64 = if (req.EntityId != 0)
        req.EntityId
    else if (txn.common) |common|
        common.EntityId
    else
        @as(i64, @intCast(scene.player_id));
    if (query.byNetId(entity_id)) |comps| {
        if (comps[1].getByHandleId(req.Handle) != null) {
            const handles = try alloc.arena.alloc(i32, 1);
            handles[0] = req.Handle;
            try events.enqueue(.buff_removal, .{
                .entity = comps[0],
                .handle_ids = handles,
            });
        }
    }
    txn.respond(.{ .ErrorCode = .Success, .Handle = req.Handle });
}

pub fn BuffStackCountRequest(
    txn: *dispatch.CombatRequestTxn(.BuffStackCountRequest),
    events: *EventQueue,
    alloc: mem.Alloc,
    query: Scene.Query(&.{ Entity, *Entity.FightBuffComponent }),
) !void {
    const req = txn.payload;
    const entity_id = if (txn.common) |common| common.EntityId else 0;
    const comps = query.byNetId(entity_id) orelse {
        txn.respond(.{ .ErrorCode = .ErrBuffComponentNotExist });
        return;
    };
    const buff = comps[1].getByHandleId(req.HandleId) orelse {
        txn.respond(.{ .ErrorCode = .ErrNotFoundBuffEffect });
        return;
    };
    if (req.NewStackCount <= 0 or req.IsPrematureRemoval) {
        const handles = try alloc.arena.alloc(i32, 1);
        handles[0] = req.HandleId;
        try events.enqueue(.buff_removal, .{
            .entity = comps[0],
            .handle_ids = handles,
        });
    } else {
        buff.StackCount = req.NewStackCount;
        try events.enqueue(.buff_change, .{ .entity = comps[0] });
        try appendNotify(txn, alloc, entity_id, .{ .BuffStackCountNotify = .{
            .HandleId = req.HandleId,
            .NewStackCount = req.NewStackCount,
            .InstigatorId = req.InstigatorId,
            .NotRefreshDuration = true,
            .NotRefreshPeriod = true,
        } });
    }
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn ActivateBuffRequest(
    txn: *dispatch.CombatRequestTxn(.ActivateBuffRequest),
    events: *EventQueue,
    alloc: mem.Alloc,
    query: Scene.Query(&.{ Entity, *Entity.FightBuffComponent }),
) !void {
    const req = txn.payload;
    const entity_id = if (txn.common) |common| common.EntityId else 0;
    const comps = query.byNetId(entity_id) orelse {
        txn.respond(.{ .ErrorCode = .ErrBuffComponentNotExist });
        return;
    };
    const buff = comps[1].getByHandleId(req.Handle) orelse {
        txn.respond(.{ .ErrorCode = .ErrNotFoundBuffEffect });
        return;
    };
    buff.IsActive = req.On;
    try events.enqueue(.buff_change, .{ .entity = comps[0] });
    try appendNotify(txn, alloc, entity_id, .{ .ActivateBuffNotify = .{
        .Handle = req.Handle,
        .On = req.On,
    } });
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn BuffEffectRequest(
    txn: *dispatch.CombatRequestTxn(.BuffEffectRequest),
    query: Scene.Query(&.{ Entity, *Entity.FightBuffComponent }),
) !void {
    const req = txn.payload;
    const entity_id = if (txn.common) |common| common.EntityId else 0;
    const comps = query.byNetId(entity_id) orelse {
        txn.respond(.{ .ErrorCode = .ErrBuffComponentNotExist });
        return;
    };
    if (comps[1].getByHandleId(req.HandleId) == null) {
        txn.respond(.{ .ErrorCode = .ErrNotFoundBuffEffect });
        return;
    }
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn PartUpdateRequest(
    txn: *dispatch.CombatRequestTxn(.PartUpdateRequest),
    scene: *Scene,
    fs: *FileSystem,
    alloc: mem.Alloc,
    query: Scene.Query(&.{ Entity, *Entity.PartComponent, ?*Entity.TagComponent }),
) !void {
    const req = txn.payload;
    const comps = query.byNetId(req.EntityId) orelse {
        txn.respond(.{ .ErrorCode = .ErrCombatPartLifeChangeEntityNotExisted });
        return;
    };
    const entity: Entity = comps[0];
    const part_comp = comps[1];
    const maybe_tag = comps[2];
    for (req.PartUpdateInfos.items) |update| {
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
            std.log.scoped(.route_trace).info("tag_change source=part_update entity={d} scene={d} tag={d} count={d}", .{
                req.EntityId,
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
    try appendNotify(txn, alloc, req.EntityId, .{ .PartUpdateNotify = .{
        .EntityId = req.EntityId,
        .PartInfos = part_infos,
    } });
    if (maybe_tag != null) {
        try scene.saveComponents(fs, alloc.gpa, entity, &.{ Entity.PartComponent, Entity.TagComponent });
    } else {
        try scene.saveComponents(fs, alloc.gpa, entity, &.{Entity.PartComponent});
    }
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn BattleStateChangeRequest(
    txn: *dispatch.CombatRequestTxn(.BattleStateChangeRequest),
    scene: *Scene,
    alloc: mem.Alloc,
) !void {
    const req = txn.payload;
    try scene.setBattleEntityActive(alloc.gpa, req.EntityId, req.InBattle);
    try appendNotify(txn, alloc, req.EntityId, .{ .BattleStateChangeNotify = .{
        .EntityId = req.EntityId,
        .InBattle = req.InBattle,
    } });
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn ActiveBuffPush(
    push: pb.ActiveBuffPush,
    common: ?pb.CombatCommon,
    alloc: mem.Alloc,
    events: *EventQueue,
    receive_data_pack: *std.ArrayList(pb.CombatReceiveData),
    query: Scene.Query(&.{ Entity, *Entity.FightBuffComponent }),
) !void {
    const log = std.log.scoped(.combat_misc);
    const entity_id = if (common) |c| c.EntityId else 0;
    const comps = query.byNetId(entity_id) orelse {
        log.warn("ActiveBuffPush for entity {d} without buff component", .{entity_id});
        return;
    };
    const buff = comps[1].getByHandleId(push.Handle) orelse {
        log.warn("ActiveBuffPush for entity {d} unknown buffer handle {d}", .{ entity_id, push.Handle });
        return;
    };
    buff.IsActive = push.On;
    try events.enqueue(.buff_change, .{ .entity = comps[0] });
    try appendPushNotify(receive_data_pack, alloc, entity_id, .{ .ActivateBuffNotify = .{
        .Handle = push.Handle,
        .On = push.On,
    } });
}

pub fn BuffStackCountPush(
    push: pb.BuffStackCountPush,
    common: ?pb.CombatCommon,
    alloc: mem.Alloc,
    events: *EventQueue,
    receive_data_pack: *std.ArrayList(pb.CombatReceiveData),
    query: Scene.Query(&.{ Entity, *Entity.FightBuffComponent }),
) !void {
    const log = std.log.scoped(.combat_misc);
    const entity_id = if (common) |c| c.EntityId else 0;
    const comps = query.byNetId(entity_id) orelse {
        log.warn("BuffStackCountPush for entity {d} without buff component", .{entity_id});
        return;
    };
    const buff = comps[1].getByHandleId(push.HandleId) orelse {
        log.warn("BuffStackCountPush for entity {d} unknown buffer handle {d}", .{ entity_id, push.HandleId });
        return;
    };
    if (push.NewStackCount <= 0 or push.IsPrematureRemoval) {
        const handles = try alloc.arena.alloc(i32, 1);
        handles[0] = push.HandleId;
        try events.enqueue(.buff_removal, .{
            .entity = comps[0],
            .handle_ids = handles,
        });
        return;
    }
    buff.StackCount = push.NewStackCount;
    try events.enqueue(.buff_change, .{ .entity = comps[0] });
    var notify: pb.BuffStackCountNotify = .{
        .HandleId = push.HandleId,
        .NewStackCount = push.NewStackCount,
        .InstigatorId = push.InstigatorId,
        .NotRefreshDuration = push.NotRefreshDuration,
        .NotRefreshPeriod = push.NotRefreshPeriod,
    };
    if (push.Duration > 0) notify.Time = .{ .Duration = push.Duration };
    try appendPushNotify(receive_data_pack, alloc, entity_id, .{ .BuffStackCountNotify = notify });
}

pub fn BattleStateChangePush(
    push: pb.BattleStateChangePush,
    scene: *Scene,
    alloc: mem.Alloc,
    receive_data_pack: *std.ArrayList(pb.CombatReceiveData),
) !void {
    try scene.setBattleEntityActive(alloc.gpa, push.EntityId, push.InBattle);
    try appendPushNotify(receive_data_pack, alloc, push.EntityId, .{ .BattleStateChangeNotify = .{
        .EntityId = push.EntityId,
        .InBattle = push.InBattle,
    } });
}

pub fn RoleTagChangeRequest(txn: *dispatch.CombatRequestTxn(.RoleTagChangeRequest)) !void {
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn CombatMaxCaseMessageRequest(txn: *dispatch.CombatRequestTxn(.CombatMaxCaseMessageRequest)) !void {
    txn.response = .{
        .CombatCommon = txn.common,
        .RequestId = txn.request_id,
        .Message = .{ .CombatDataMaxResponse = .{} },
    };
}

pub fn RoleTrialSceneRollbackRequest(
    txn: *dispatch.CombatRequestTxn(.RoleTrialSceneRollbackRequest),
) !void {
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn PassiveSkillAddRequest(
    txn: *dispatch.CombatRequestTxn(.PassiveSkillAddRequest),
) !void {
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn PassiveSkillRemoveRequest(
    txn: *dispatch.CombatRequestTxn(.PassiveSkillRemoveRequest),
) !void {
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn ActorVisibleRequest(txn: *dispatch.CombatRequestTxn(.ActorVisibleRequest)) !void {
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn EntityIsVisibleRequest(txn: *dispatch.CombatRequestTxn(.EntityIsVisibleRequest)) !void {
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn BoneVisibleChangeRequest(txn: *dispatch.CombatRequestTxn(.BoneVisibleChangeRequest)) !void {
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn AnimationStateChangedRequest(txn: *dispatch.CombatRequestTxn(.AnimationStateChangedRequest)) !void {
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn AnimationStateInitRequest(txn: *dispatch.CombatRequestTxn(.AnimationStateInitRequest)) !void {
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn EntityStaticHookMoveRequest(
    txn: *dispatch.CombatRequestTxn(.EntityStaticHookMoveRequest),
    scene: *Scene,
    qc: *@import("../../logic/component/player/PlayerQuestComponent.zig"),
    dc: *@import("../../logic/component/player/PlayerDungeonComponent.zig"),
) !void {
    if (txn.common) |source| {
        if (source.EntityId != txn.payload.EntityId) {
            txn.respond(.{ .ErrorCode = .Success });
            return;
        }
    }
    const msg = txn.payload;
    const target = msg.Target orelse {
        txn.respond(.{ .ErrorCode = .Success });
        return;
    };
    if ((msg.HookMoveType orelse .Hook) == .Hook) {
        // A fixed-point hook sends TargetPos instead of TargetEntityId: the
        // client's RoleSceneInteractController.SendHookMovePush chooses that
        // branch whenever IsMovable() is false, and every 1534 hook blueprint is
        // a FixedPointHook without BaseMovementSyncComponent.
        const quest_runner = @import("../../logic/quest_runner.zig");
        switch (target) {
            .TargetEntityId => |net| quest_runner.onDungeonHookTarget(scene, qc, dc, msg.EntityId, net, null),
            .TargetPos => |maybe_pos| {
                if (maybe_pos) |pos| quest_runner.onDungeonHookTarget(scene, qc, dc, msg.EntityId, 0, .{ pos.X, pos.Y, pos.Z });
            },
        }
    }
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn MaterialRequest(txn: *dispatch.CombatRequestTxn(.MaterialRequest)) !void {
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn GameplayCueRequest(txn: *dispatch.CombatRequestTxn(.GameplayCueRequest)) !void {
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn CreateBulletRequest(txn: *dispatch.CombatRequestTxn(.CreateBulletRequest)) !void {
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn DestroyBulletRequest(txn: *dispatch.CombatRequestTxn(.DestroyBulletRequest)) !void {
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn ModifyBulletParamsRequest(txn: *dispatch.CombatRequestTxn(.ModifyBulletParamsRequest)) !void {
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn ExecuteQteRequest(txn: *dispatch.CombatRequestTxn(.ExecuteQteRequest)) !void {
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn TriggerExitSkillRequest(txn: *dispatch.CombatRequestTxn(.TriggerExitSkillRequest)) !void {
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn EnterViewDirectionRequest(txn: *dispatch.CombatRequestTxn(.EnterViewDirectionRequest)) !void {
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn ExitViewDirectionRequest(txn: *dispatch.CombatRequestTxn(.ExitViewDirectionRequest)) !void {
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn GaSwitchCommonEnemyProCampRequest(txn: *dispatch.CombatRequestTxn(.GaSwitchCommonEnemyProCampRequest)) !void {
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn SwitchCharacterStateRequest(txn: *dispatch.CombatRequestTxn(.SwitchCharacterStateRequest)) !void {
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn ToughCalcExtraRatioChangeRequest(txn: *dispatch.CombatRequestTxn(.ToughCalcExtraRatioChangeRequest)) !void {
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn RTimeStopRequest(txn: *dispatch.CombatRequestTxn(.RTimeStopRequest)) !void {
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn RTimeStopInstRequest(txn: *dispatch.CombatRequestTxn(.RTimeStopInstRequest)) !void {
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn TsAnimNotifyStateAbsoluteTimeStopRequest(txn: *dispatch.CombatRequestTxn(.TsAnimNotifyStateAbsoluteTimeStopRequest)) !void {
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn DrownRequest(txn: *dispatch.CombatRequestTxn(.DrownRequest)) !void {
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn DrownEndTeleportRequest(txn: *dispatch.CombatRequestTxn(.DrownEndTeleportRequest)) !void {
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn MonsterDrownRequest(txn: *dispatch.CombatRequestTxn(.MonsterDrownRequest)) !void {
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn MonsterBoomRequest(txn: *dispatch.CombatRequestTxn(.MonsterBoomRequest)) !void {
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn AiInformationRequest(txn: *dispatch.CombatRequestTxn(.AiInformationRequest)) !void {
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn AiBlackboardsRequest(txn: *dispatch.CombatRequestTxn(.AiBlackboardsRequest)) !void {
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn AiBlackboardCdRequest(txn: *dispatch.CombatRequestTxn(.AiBlackboardCdRequest)) !void {
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn ChangeSummonEntityStateRequest(txn: *dispatch.CombatRequestTxn(.ChangeSummonEntityStateRequest)) !void {
    txn.respond(.{ .ErrorCode = .Success });
}
