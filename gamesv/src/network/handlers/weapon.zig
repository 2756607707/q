const std = @import("std");
const pb = @import("proto").pb;
const Transaction = @import("../handlers.zig").Transaction;
const FileSystem = @import("common").FileSystem;
const Assets = @import("../../data/Assets.zig");
const Scene = @import("../../logic/Scene.zig");
const mem = @import("../../mem.zig");
const PlayerWeaponComponent = @import("../../logic/component/player/PlayerWeaponComponent.zig");
const PlayerRoleComponent = @import("../../logic/component/player/PlayerRoleComponent.zig");
const PlayerEchoComponent = @import("../../logic/component/player/PlayerEchoComponent.zig");
const PlayerInventoryComponent = @import("../../logic/component/player/PlayerInventoryComponent.zig");
const PlayerBasicComponent = @import("../../logic/component/player/PlayerBasicComponent.zig");
const InventoryInfo = @import("../../fs/InventoryInfo.zig");
const WeaponItem = @import("../../fs/WeaponItem.zig");
const comp_util = @import("../../logic/component/comp_util.zig");
const FightBuffComponent = @import("../../logic/component/entity/FightBuffComponent.zig");
const EventQueue = @import("../../logic/EventQueue.zig");
const RoleAttributeSync = @import("../helpers/role_attribute_sync.zig");
const BuffTimerScheduler = @import("../../logic/schedulers/BuffTimerScheduler.zig");
const buff_helper = @import("../../logic/helpers/buff.zig");
const condition_eval = @import("../../logic/helpers/condition_eval.zig");
const daily_progress = @import("../../logic/helpers/daily_progress.zig");

fn appendEquipTakeOnData(
    list: *std.ArrayList(pb.RoleLoadEquipData),
    arena: std.mem.Allocator,
    role_id: i32,
    equip_inc_id: i32,
    pos: pb.EquipPos,
) !void {
    try list.append(arena, .{
        .RoleId = role_id,
        .Pos = pos,
        .EquipIncId = equip_inc_id,
    });
}

fn syncWeaponPassiveBuffs(
    txn: anytype,
    alloc: mem.Alloc,
    scene: *Scene,
    assets: *const Assets,
    fs: *FileSystem,
    buff_timers: *BuffTimerScheduler,
    io: std.Io,
    now_ms: i64,
    entity: Scene.Entity,
    buffs: *FightBuffComponent,
    remove_ids: []const i64,
    add_ids: []const i64,
) !bool {
    try buff_timers.ensureEntityRegistered(
        alloc.gpa,
        scene,
        assets,
        entity.net_id,
        now_ms,
    );
    var notify: pb.CombatReceivePackNotify = .{};

    for (remove_ids) |buff_id| {
        const buff = buffs.getByBuffId(buff_id) orelse continue;
        const handle_id = buff.HandleId;
        const stack_count = buff.StackCount;
        buff_timers.cancelHandle(entity.net_id, handle_id);
        buffs.removeByHandleId(alloc.gpa, handle_id);
        try notify.Data.append(alloc.arena, .{ .Message = .{
            .CombatNotifyData = .{
                .CombatCommon = .{ .EntityId = entity.net_id },
                .Message = .{
                    .RemoveBuffS2cRequestNotify = .{
                        .Handle = handle_id,
                        .StackCount = stack_count,
                        .Reason = 41,
                        .InstigatorId = entity.net_id,
                    },
                },
            },
        } });
    }

    for (add_ids) |buff_id| {
        if (buffs.getByBuffId(buff_id) != null) continue;
        const buff_data = assets.tables.buff.getDataById(buff_id) orelse continue;
        scene.instance.buff_handle += 1;
        buffs.fight_buff_infos = try alloc.gpa.realloc(buffs.fight_buff_infos, buffs.fight_buff_infos.len + 1);
        const buff_info = Assets.DataTables.createBuffInformation(scene.instance.buff_handle, buff_id, entity.net_id, entity.net_id, true);
        buffs.fight_buff_infos[buffs.fight_buff_infos.len - 1] = buff_info;
        try buff_timers.scheduleNewBuff(alloc.gpa, buff_info, &buff_data, entity.net_id, now_ms);
        try notify.Data.append(alloc.arena, .{ .Message = .{
            .CombatNotifyData = .{
                .CombatCommon = .{ .EntityId = entity.net_id },
                .Message = .{
                    .ApplyBuffS2cRequestNotify = .{
                        .Id = buff_id,
                        .Level = buff_info.Level,
                        .InstigatorId = entity.net_id,
                        .ApplyType = buff_info.ApplyType orelse .Common,
                        .ServerId = buff_info.ServerId,
                        .StackCount = buff_info.StackCount,
                        .IsIterable = true,
                        .Reason = 12,
                    },
                },
            },
        } });
        const disposition = BuffTimerScheduler.applicationDisposition(&buff_data, true, false, true);
        if (disposition.execute_periodic_now) {
            try scene.saveComponents(fs, alloc.gpa, entity, &.{Scene.Entity.FightBuffComponent});
            const effect_query: Scene.Query(&.{
                Scene.Entity,
                *Scene.Entity.FightBuffComponent,
                ?*Scene.Entity.AttributeComponent,
            }) = .{ .iterator = .{ .entities = &scene.entities } };
            try buff_helper.execute_periodic_buff_effects(
                &notify.Data,
                entity.net_id,
                entity.net_id,
                &buff_data,
                scene,
                fs,
                io,
                effect_query,
                alloc,
            );
        }
    }

    if (notify.Data.items.len == 0) return false;
    try txn.conn.push(alloc.gpa, io, notify);
    try scene.markFsmDirty(alloc.gpa, entity.net_id, Scene.Entity.FsmComponent.WakeReason.buff);
    return true;
}

pub fn onWeaponItemRequest(
    txn: *Transaction(pb.WeaponItemRequest),
    alloc: mem.Alloc,
    weapon_comp: *PlayerWeaponComponent,
) !void {
    var list: std.ArrayList(pb.WeaponItem) = .empty;
    try list.ensureTotalCapacity(alloc.arena, weapon_comp.weapon_map.count());

    var iterator = weapon_comp.weapon_map.iterator();
    while (iterator.next()) |kv| {
        list.appendAssumeCapacity(kv.value_ptr.toProto(kv.key_ptr.*));
    }

    txn.respond(.{ .WeaponItemList = list });
}

fn weaponLevelExp(assets: *const Assets, level_id: i32, level: i32) i32 {
    for (assets.tables.weapon_level.items) |entry| {
        if (entry.LevelId == level_id and entry.Level == level) return entry.Exp;
    }
    return 0;
}

fn weaponLevelLimit(assets: *const Assets, breach_id: i32, breach: i32) i32 {
    for (assets.tables.weapon_breach.items) |entry| {
        if (entry.BreachId == breach_id and entry.Level == breach) return entry.LevelLimit;
    }
    return 90;
}

fn weaponBreachRow(assets: *const Assets, breach_id: i32, level: i32) ?Assets.DataTables.WeaponBreach {
    for (assets.tables.weapon_breach.items) |entry| {
        if (entry.BreachId == breach_id and entry.Level == level) return entry;
    }
    return null;
}

fn saveWeaponSync(alloc: mem.Alloc, fs: *FileSystem, weapon_comp: *PlayerWeaponComponent, incr_id: i32) !void {
    const weapon = weapon_comp.weapon_map.getPtr(incr_id) orelse return;
    const path = try std.fmt.allocPrint(alloc.arena, "player/{}/weapon/{}", .{ weapon_comp.player_id, incr_id });
    try comp_util.saveStruct(fs, weapon.*, path, alloc.arena);
}

fn commitWeaponUpgrade(
    alloc: mem.Alloc,
    fs: *FileSystem,
    basic: *PlayerBasicComponent,
    inventory: *PlayerInventoryComponent,
    weapons: *PlayerWeaponComponent,
    id: i32,
    upgraded: WeaponItem,
    costs: *const std.AutoHashMapUnmanaged(i32, i32),
    updates: *std.ArrayList(pb.MapEntry(i32, i32)),
) !void {
    const log = std.log.scoped(.weapon);
    const role_helper = @import("../../logic/helpers/role.zig");
    var staged = inventory.*;
    staged.info.normal_items = try alloc.gpa.dupe(InventoryInfo.NormalItem, inventory.info.normal_items);
    errdefer alloc.gpa.free(staged.info.normal_items);
    var balance = basic.*;
    var spent = false;
    try @import("role.zig").consumeCosts(&balance, &staged, alloc, costs, updates, &spent);

    const inv_path = try std.fmt.allocPrint(alloc.arena, "player/{d}/{s}", .{ inventory.player_id, InventoryInfo.data_path });
    const path = try weaponPath(alloc, weapons, id);
    const current = weapons.weapon_map.getPtr(id).?;
    errdefer comp_util.saveStruct(fs, inventory.info, inv_path, alloc.arena) catch |e| log.err("inventory rollback failed: {t}", .{e});
    try comp_util.saveStruct(fs, staged.info, inv_path, alloc.arena);
    errdefer if (spent) {
        role_helper.saveBasicInfo(fs, alloc.arena, basic) catch |e| log.err("balance rollback failed: {t}", .{e});
    };
    if (spent) try role_helper.saveBasicInfo(fs, alloc.arena, &balance);
    errdefer comp_util.saveStruct(fs, current.*, path, alloc.arena) catch |e| log.err("weapon rollback failed: {t}", .{e});
    try comp_util.saveStruct(fs, upgraded, path, alloc.arena);
    alloc.gpa.free(inventory.info.normal_items);
    inventory.info = staged.info;
    basic.* = balance;
    current.* = upgraded;
}

pub fn onWeaponLevelUpRequest(
    txn: *Transaction(pb.WeaponLevelUpRequest),
    events: *EventQueue,
    alloc: mem.Alloc,
    fs: *FileSystem,
    scene: *Scene,
    stat_query: Scene.Query(&.{
        Scene.Entity,
        *Scene.Entity.ConfigComponent,
        *Scene.Entity.AttributeComponent,
    }),
    assets: *const Assets,
    role_comp: *PlayerRoleComponent,
    weapon_comp: *PlayerWeaponComponent,
    echo_comp: *PlayerEchoComponent,
    inventory_comp: *PlayerInventoryComponent,
    basic_comp: *PlayerBasicComponent,
    io: std.Io,
) !void {
    const request = txn.message;
    const weapon = weapon_comp.weapon_map.getPtr(request.IncId) orelse {
        txn.respond(.{ .ErrorCode = .ErrWeaponConsumeItemNotFound });
        return;
    };
    const config = assets.tables.weapon_conf.getDataById(weapon.id) orelse {
        txn.respond(.{ .ErrorCode = .ErrWeaponResonConfigNotFound });
        return;
    };

    const limit = weaponLevelLimit(assets, config.BreachId, weapon.breach);
    if (weapon.level >= limit) {
        txn.respond(.{
            .ErrorCode = .ErrWeaponLevelLimit,
            .IncId = request.IncId,
            .WeaponLevel = weapon.level,
            .WeaponExp = weapon.exp,
        });
        return;
    }

    var costs: std.AutoHashMapUnmanaged(i32, i32) = .empty;
    defer costs.deinit(alloc.gpa);
    var gained_exp: i64 = 0;
    var fee: i64 = 0;
    for (request.ConsumeList.items) |item| {
        if (item.ItemId == 0 or item.Count <= 0) continue;
        const material = assets.tables.weapon_exp_item.getDataById(item.ItemId) orelse continue;
        if (material.BasicExp <= 0) continue;
        gained_exp += @as(i64, material.BasicExp) * item.Count;
        fee += @as(i64, material.Cost) * item.Count;
        if (gained_exp > std.math.maxInt(i32) - weapon.exp or fee > std.math.maxInt(i32)) {
            txn.respond(.{ .ErrorCode = .ErrWeaponConsumeInvalid, .IncId = request.IncId });
            return;
        }
        const gop = try costs.getOrPut(alloc.gpa, item.ItemId);
        if (!gop.found_existing) gop.value_ptr.* = 0;
        gop.value_ptr.* = std.math.add(i32, gop.value_ptr.*, item.Count) catch {
            txn.respond(.{
                .ErrorCode = .ErrWeaponLevelUpNoExp,
                .IncId = request.IncId,
                .WeaponLevel = weapon.level,
                .WeaponExp = weapon.exp,
            });
            return;
        };
    }

    if (gained_exp <= 0) {
        txn.respond(.{
            .ErrorCode = .ErrWeaponLevelUpNoExp,
            .IncId = request.IncId,
            .WeaponLevel = weapon.level,
            .WeaponExp = weapon.exp,
        });
        return;
    }

    if (fee > 0) try costs.put(alloc.gpa, 2, @intCast(fee));
    const old_level = weapon.level;
    var upgraded = weapon.*;
    upgraded.exp += @intCast(gained_exp);
    while (upgraded.level < limit) {
        const needed_exp = weaponLevelExp(assets, config.LevelId, upgraded.level);
        if (needed_exp <= 0 or upgraded.exp < needed_exp) break;
        upgraded.exp -= needed_exp;
        upgraded.level += 1;
    }
    if (upgraded.level >= limit) upgraded.exp = 0;

    var item_map: std.ArrayList(pb.MapEntry(i32, i32)) = .empty;
    commitWeaponUpgrade(alloc, fs, basic_comp, inventory_comp, weapon_comp, request.IncId, upgraded, &costs, &item_map) catch |err| {
        if (err == error.ConsumeNotEnough) {
            txn.respond(.{ .ErrorCode = .ErrConsumeNotEnough, .IncId = request.IncId });
        } else {
            std.log.scoped(.weapon).err("failed to upgrade weapon {d}: {t}", .{ request.IncId, err });
            txn.respond(.{ .ErrorCode = .ErrWeaponConsumeInvalid, .IncId = request.IncId });
        }
        return;
    };
    try @import("role.zig").notifyItemBalances(txn.conn, alloc, io, item_map.items);
    try events.enqueue(.weapon_info_modified, .{ .incr_id = request.IncId });
    if (weapon.level > old_level) {
        daily_progress.bump(.{
            .gpa = alloc.gpa,
            .arena = alloc.arena,
            .fs = fs,
            .player_id = weapon_comp.player_id,
        }, .weapon_levelup, 1);
    }
    if (weapon.role_id) |role_id| {
        try RoleAttributeSync.refreshRole(txn, alloc, fs, scene, assets, role_comp, weapon_comp, echo_comp, stat_query, role_id, io);
    }

    txn.respond(.{
        .ErrorCode = .Success,
        .IncId = request.IncId,
        .WeaponLevel = weapon.level,
        .WeaponExp = weapon.exp,
        .ItemMap = item_map,
    });
}

pub fn onWeaponBreachRequest(
    txn: *Transaction(pb.WeaponBreachRequest),
    events: *EventQueue,
    alloc: mem.Alloc,
    fs: *FileSystem,
    scene: *Scene,
    query: Scene.Query(&.{
        Scene.Entity,
        *Scene.Entity.ConfigComponent,
        *Scene.Entity.EquipComponent,
    }),
    stat_query: Scene.Query(&.{
        Scene.Entity,
        *Scene.Entity.ConfigComponent,
        *Scene.Entity.AttributeComponent,
    }),
    assets: *const Assets,
    role_comp: *PlayerRoleComponent,
    weapon_comp: *PlayerWeaponComponent,
    echo_comp: *PlayerEchoComponent,
    inventory_comp: *PlayerInventoryComponent,
    basic_comp: *PlayerBasicComponent,
    io: std.Io,
) !void {
    const request = txn.message;
    const weapon = weapon_comp.weapon_map.getPtr(request.IncId) orelse {
        txn.respond(.{ .ErrorCode = .ErrWeaponConsumeItemNotFound });
        return;
    };
    const config = assets.tables.weapon_conf.getDataById(weapon.id) orelse {
        txn.respond(.{ .ErrorCode = .ErrWeaponResonConfigNotFound });
        return;
    };
    if (weaponBreachRow(assets, config.BreachId, weapon.breach + 1) == null) {
        // No next breach row means the weapon is already at its cap; the old
        // Success response let the client show a phantom upgrade.
        txn.respond(.{
            .ErrorCode = .ErrWeaponLevelLimit,
            .IncId = request.IncId,
            .WeaponBreach = weapon.breach,
        });
        return;
    }
    // WeaponDataBase reads requirements and costs from the current tier.
    const breach = weaponBreachRow(assets, config.BreachId, weapon.breach) orelse {
        txn.respond(.{ .ErrorCode = .ErrWeaponBreachLimit, .IncId = request.IncId });
        return;
    };
    if (breach.ConditionId > 0 and !condition_eval.evaluateCondition(.{
        .assets = assets, .basic_comp = basic_comp,
    }, breach.ConditionId, 0)) {
        txn.respond(.{ .ErrorCode = .ErrWeaponBreachLimit, .IncId = request.IncId });
        return;
    }
    if (weapon.level < breach.LevelLimit) {
        txn.respond(.{ .ErrorCode = .ErrWeaponLevelLimit, .IncId = request.IncId });
        return;
    }

    var costs: std.AutoHashMapUnmanaged(i32, i32) = .empty;
    defer costs.deinit(alloc.gpa);
    // WeaponBreach rows carry a flat gold fee next to the material map; the
    // cost loop only read Consume, so breaches were free of that fee.
    if (breach.GoldConsume > 0) {
        try costs.put(alloc.gpa, 2, breach.GoldConsume);
    }
    var cost_iterator = breach.Consume.map.iterator();
    while (cost_iterator.next()) |cost| {
        const gop = try costs.getOrPut(alloc.gpa, cost.key_ptr.*);
        if (!gop.found_existing) gop.value_ptr.* = 0;
        gop.value_ptr.* = std.math.add(i32, gop.value_ptr.*, cost.value_ptr.*) catch {
            txn.respond(.{ .ErrorCode = .ErrWeaponConsumeInvalid });
            return;
        };
    }

    var upgraded = weapon.*;
    upgraded.breach += 1;
    var item_map: std.ArrayList(pb.MapEntry(i32, i32)) = .empty;
    commitWeaponUpgrade(alloc, fs, basic_comp, inventory_comp, weapon_comp, request.IncId, upgraded, &costs, &item_map) catch |err| {
        if (err == error.ConsumeNotEnough) {
            txn.respond(.{ .ErrorCode = .ErrConsumeNotEnough, .IncId = request.IncId });
        } else {
            std.log.scoped(.weapon).err("failed to upgrade weapon {d}: {t}", .{ request.IncId, err });
            txn.respond(.{ .ErrorCode = .ErrWeaponConsumeInvalid, .IncId = request.IncId });
        }
        return;
    };
    try @import("role.zig").notifyItemBalances(txn.conn, alloc, io, item_map.items);
    try events.enqueue(.weapon_info_modified, .{ .incr_id = request.IncId });

    var it = query.iterator;
    while (it.next()) |item| {
        const entity, const config_item, const equip = item;
        if (config_item.config_id != weapon.role_id) continue;

        equip.weapon_breach_level = weapon.breach;

        try txn.conn.push(alloc.gpa, io, pb.EntityEquipChangeNotify{
            .EntityId = entity.net_id,
            .EquipComponent = try equip.toProto(),
        });
        try RoleAttributeSync.refreshRole(txn, alloc, fs, scene, assets, role_comp, weapon_comp, echo_comp, stat_query, config_item.config_id, io);
        break;
    }

    try events.enqueue(.update_formations, .{});
    txn.respond(.{
        .ErrorCode = .Success,
        .IncId = request.IncId,
        .WeaponBreach = weapon.breach,
    });
}

const WeaponDuplicate = struct {
    incr_id: i32,
    item: WeaponItem,
};

fn weaponPath(alloc: mem.Alloc, weapon_comp: *PlayerWeaponComponent, incr_id: i32) ![]const u8 {
    return std.fmt.allocPrint(alloc.arena, "player/{}/weapon/{}", .{ weapon_comp.player_id, incr_id });
}

// Take one unequipped duplicate of the same weapon out of the map and off
// disk. On a failed delete the map entry is restored, so the caller can abort
// with the duplicate still owned.
fn takeDuplicate(
    alloc: mem.Alloc,
    fs: *FileSystem,
    weapon_comp: *PlayerWeaponComponent,
    target_id: i32,
    weapon_id: i32,
    consume_id: i32,
) !?WeaponDuplicate {
    if (consume_id == target_id) return null;
    const consumed = weapon_comp.weapon_map.get(consume_id) orelse return null;
    if (consumed.id != weapon_id or consumed.role_id != null) return null;

    const taken = consumed;
    _ = weapon_comp.weapon_map.orderedRemove(consume_id);
    fs.deleteFile(try weaponPath(alloc, weapon_comp, consume_id)) catch |err| {
        weapon_comp.weapon_map.put(alloc.gpa, consume_id, taken) catch {};
        return err;
    };
    return .{ .incr_id = consume_id, .item = taken };
}

fn restoreDuplicate(
    alloc: mem.Alloc,
    fs: *FileSystem,
    weapon_comp: *PlayerWeaponComponent,
    duplicate: WeaponDuplicate,
) void {
    weapon_comp.weapon_map.put(alloc.gpa, duplicate.incr_id, duplicate.item) catch |err| {
        std.log.scoped(.weapon).err("failed to restore weapon duplicate {d}: {t}", .{ duplicate.incr_id, err });
        return;
    };
    const path = weaponPath(alloc, weapon_comp, duplicate.incr_id) catch return;
    comp_util.saveStruct(fs, duplicate.item, path, alloc.arena) catch |err| {
        std.log.scoped(.weapon).err("failed to restore weapon file {d}: {t}", .{ duplicate.incr_id, err });
    };
}

pub fn onWeaponResonUpRequest(
    txn: *Transaction(pb.WeaponResonUpRequest),
    events: *EventQueue,
    alloc: mem.Alloc,
    fs: *FileSystem,
    scene: *Scene,
    query: Scene.Query(&.{
        Scene.Entity,
        *Scene.Entity.ConfigComponent,
        *Scene.Entity.FightBuffComponent,
    }),
    assets: *const Assets,
    weapon_comp: *PlayerWeaponComponent,
    buff_timers: *BuffTimerScheduler,
    io: std.Io,
) !void {
    const now_ms = (std.Io.Clock.awake).now(io).toMilliseconds();
    const request = txn.message;
    const weapon = weapon_comp.weapon_map.getPtr(request.IncId) orelse {
        txn.respond(.{ .ErrorCode = .ErrWeaponConsumeItemNotFound });
        return;
    };
    const config = assets.tables.weapon_conf.getDataById(weapon.id) orelse {
        txn.respond(.{ .ErrorCode = .ErrWeaponResonConfigNotFound });
        return;
    };

    if (weapon.reson_level >= config.ResonLevelLimit) {
        txn.respond(.{ .ErrorCode = .ErrWeaponResonLevelLimit, .IncId = request.IncId, .ResonLevel = weapon.reson_level });
        return;
    }

    // Map removals/inserts can rehash and invalidate `weapon`; keep the ids
    // and level needed after the consume loops.
    const target_weapon_id = weapon.id;
    const base_reson_level = weapon.reson_level;

    var removed_ids: std.ArrayList(i32) = .empty;
    var duplicate: ?WeaponDuplicate = null;
    for (request.ConsumeList.items) |consume_id| {
        const maybe_duplicate = takeDuplicate(alloc, fs, weapon_comp, request.IncId, target_weapon_id, consume_id) catch |err| {
            std.log.scoped(.weapon).err("failed to remove weapon duplicate {d}: {t}", .{ consume_id, err });
            txn.respond(.{ .ErrorCode = .ErrWeaponResonConsumeItem, .IncId = request.IncId, .ResonLevel = base_reson_level });
            return;
        };
        duplicate = maybe_duplicate orelse continue;
        try removed_ids.append(alloc.arena, duplicate.?.incr_id);
        break;
    }
    if (duplicate == null) {
        for (request.ConsumeItemList.items) |item| {
            const maybe_duplicate = takeDuplicate(alloc, fs, weapon_comp, request.IncId, target_weapon_id, item.IncId) catch |err| {
                std.log.scoped(.weapon).err("failed to remove weapon duplicate {d}: {t}", .{ item.IncId, err });
                txn.respond(.{ .ErrorCode = .ErrWeaponResonConsumeItem, .IncId = request.IncId, .ResonLevel = base_reson_level });
                return;
            };
            duplicate = maybe_duplicate orelse continue;
            try removed_ids.append(alloc.arena, duplicate.?.incr_id);
            break;
        }
    }

    if (duplicate == null) {
        txn.respond(.{ .ErrorCode = .ErrWeaponResonConsumeItem, .IncId = request.IncId, .ResonLevel = base_reson_level });
        return;
    }

    const target_weapon = weapon_comp.weapon_map.getPtr(request.IncId) orelse {
        restoreDuplicate(alloc, fs, weapon_comp, duplicate.?);
        txn.respond(.{ .ErrorCode = .ErrWeaponConsumeItemNotFound });
        return;
    };
    target_weapon.reson_level += 1;
    saveWeaponSync(alloc, fs, weapon_comp, request.IncId) catch |err| {
        target_weapon.reson_level -= 1;
        // The duplicate file is already gone; put it back so a failed save
        // never consumes the material without granting the resonance.
        restoreDuplicate(alloc, fs, weapon_comp, duplicate.?);
        std.log.scoped(.weapon).err("failed to save weapon {d} after reson up: {t}", .{ request.IncId, err });
        txn.respond(.{ .ErrorCode = .ErrWeaponConsumeItemNotFound });
        return;
    };
    try events.enqueue(.weapon_info_modified, .{ .incr_id = request.IncId });
    try txn.conn.push(alloc.gpa, io, pb.WeaponItemRemoveNotify{ .WeaponItemIncrIdList = removed_ids });

    if (target_weapon.role_id) |role_id| {
        const old_reson = assets.tables.getWeaponReson(config.ResonId, target_weapon.reson_level - 1);
        const new_reson = assets.tables.getWeaponReson(config.ResonId, target_weapon.reson_level);

        var it = query.iterator;
        while (it.next()) |item| {
            const entity, const config_item, const buffs = item;
            if (config_item.config_id != role_id) continue;

            const changed = try syncWeaponPassiveBuffs(
                txn,
                alloc,
                scene,
                assets,
                fs,
                buff_timers,
                io,
                now_ms,
                entity,
                buffs,
                if (old_reson) |old| old.Effect else &.{},
                if (new_reson) |new| new.Effect else &.{},
            );
            if (changed) {
                buff_timers.syncEntityLeftDurations(scene, entity.net_id, now_ms);
                try scene.saveComponents(fs, alloc.gpa, entity, &.{Scene.Entity.FightBuffComponent});
            }
            break;
        }
    }

    txn.respond(.{
        .ErrorCode = .Success,
        .IncId = request.IncId,
        .ResonLevel = target_weapon.reson_level,
    });
}

// TODO: split this into events when implementing role element change
pub fn onEquipTakeOnRequest(
    txn: *Transaction(pb.EquipTakeOnRequest),
    events: *EventQueue,
    alloc: mem.Alloc,
    assets: *const Assets,
    fs: *FileSystem,
    scene: *Scene,
    query: Scene.Query(&.{
        Scene.Entity,
        *Scene.Entity.EquipComponent,
        *Scene.Entity.ConfigComponent,
        *Scene.Entity.FightBuffComponent,
    }),
    stat_query: Scene.Query(&.{
        Scene.Entity,
        *Scene.Entity.ConfigComponent,
        *Scene.Entity.AttributeComponent,
    }),
    role_comp: *PlayerRoleComponent,
    weapon_comp: *PlayerWeaponComponent,
    echo_comp: *PlayerEchoComponent,
    buff_timers: *BuffTimerScheduler,
    io: std.Io,
) !void {
    const now_ms = (std.Io.Clock.awake).now(io).toMilliseconds();
    const data = txn.message.Data orelse return;

    var send_data: std.ArrayList(pb.RoleLoadEquipData) = .empty;
    defer send_data.deinit(alloc.arena);

    // Equip requests carry raw client ids; a missing role/weapon must fail the
    // request, not trap the whole process in ReleaseSafe.
    const current_role = role_comp.role_map.getPtr(data.RoleId) orelse {
        txn.respond(.{ .ErrorCode = .RequestParamError });
        return;
    };
    var weapon = weapon_comp.weapon_map.getPtr(data.EquipIncId) orelse {
        txn.respond(.{ .ErrorCode = .RequestParamError });
        return;
    };
    // A role with an empty weapon slot (weapon == 0, or the stored id no
    // longer exists) must still accept an equip; that used to hard-fail.
    const old_weapon = weapon_comp.weapon_map.getPtr(current_role.weapon);
    const current_weapon_conf = assets.tables.weapon_conf.getDataById(weapon.id) orelse {
        txn.respond(.{ .ErrorCode = .ErrWeaponResonConfigNotFound });
        return;
    };
    const old_weapon_conf = if (old_weapon) |ow|
        (assets.tables.weapon_conf.getDataById(ow.id) orelse {
            txn.respond(.{ .ErrorCode = .ErrWeaponResonConfigNotFound });
            return;
        })
    else
        null;
    const current_weapon_reson = assets.tables.getWeaponReson(current_weapon_conf.ResonId, weapon.reson_level) orelse {
        txn.respond(.{ .ErrorCode = .ErrWeaponResonConfigNotFound });
        return;
    };
    const old_weapon_reson = if (old_weapon) |ow|
        (assets.tables.getWeaponReson(old_weapon_conf.?.ResonId, ow.reson_level) orelse {
            txn.respond(.{ .ErrorCode = .ErrWeaponResonConfigNotFound });
            return;
        })
    else
        null;
    var swapped_role_id: ?i32 = null;

    if (weapon.role_id) |old_role_id| {
        var old_role = role_comp.role_map.getPtr(old_role_id) orelse {
            txn.respond(.{ .ErrorCode = .RequestParamError });
            return;
        };
        swapped_role_id = old_role_id;
        // The incoming weapon waits on this role only when there is a real
        // weapon to swap; with an empty slot the other role just loses one.
        if (old_weapon) |ow| ow.role_id = old_role_id;
        old_role.weapon = if (old_weapon != null) current_role.weapon else 0;

        if (old_weapon != null) {
            try appendEquipTakeOnData(&send_data, alloc.arena, old_role_id, current_role.weapon, .Weapon);
        }
        var iterator = query.iterator;
        while (iterator.next()) |item| {
            const entity, const equip, const config, const buffs: *FightBuffComponent = item;
            if (config.config_id == old_role_id) {
                const buff_changed = try syncWeaponPassiveBuffs(
                    txn,
                    alloc,
                    scene,
                    assets,
                    fs,
                    buff_timers,
                    io,
                    now_ms,
                    entity,
                    buffs,
                    current_weapon_reson.Effect,
                    old_weapon_reson.?.Effect,
                );

                equip.weapon_id = if (old_weapon) |ow| ow.id else 0;
                equip.weapon_breach_level = if (old_weapon) |ow| ow.breach else 0;
                if (buff_changed) {
                    buff_timers.syncEntityLeftDurations(scene, entity.net_id, now_ms);
                    try scene.saveComponents(fs, alloc.gpa, entity, &.{ Scene.Entity.EquipComponent, Scene.Entity.FightBuffComponent });
                } else {
                    try scene.saveComponents(fs, alloc.gpa, entity, &.{Scene.Entity.EquipComponent});
                }

                try txn.conn.push(alloc.gpa, io, pb.EntityEquipChangeNotify{
                    .EntityId = entity.net_id,
                    .EquipComponent = try equip.toProto(),
                });
                break;
            }
            try buff_timers.ensureEntityRegistered(
                alloc.gpa,
                scene,
                assets,
                entity.net_id,
                now_ms,
            );
            buff_timers.syncEntityLeftDurations(scene, entity.net_id, now_ms);
            try scene.saveEntity(fs, alloc.gpa, entity);
        }
        try events.enqueue(.weapon_info_modified, .{ .incr_id = current_role.weapon });
        try events.enqueue(.role_info_modified, .{ .role_id = old_role_id });
    } else {
        if (old_weapon) |ow| ow.role_id = null;
        if (old_weapon != null) {
            try events.enqueue(.weapon_info_modified, .{ .incr_id = current_role.weapon });
            try appendEquipTakeOnData(&send_data, alloc.arena, 0, current_role.weapon, .Weapon);
        }
    }

    weapon.role_id = data.RoleId;
    current_role.weapon = data.EquipIncId;

    try appendEquipTakeOnData(&send_data, alloc.arena, data.RoleId, data.EquipIncId, .Weapon);
    var iterator = query.iterator;
    while (iterator.next()) |item| {
        const entity, const equip, const config, const buffs = item;
        if (config.config_id == data.RoleId) {
            const buff_changed = try syncWeaponPassiveBuffs(
                txn,
                alloc,
                scene,
                assets,
                fs,
                buff_timers,
                io,
                now_ms,
                entity,
                buffs,
                if (old_weapon_reson) |reson| reson.Effect else &.{},
                current_weapon_reson.Effect,
            );

            equip.weapon_id = weapon.id;
            equip.weapon_breach_level = weapon.breach;
            if (buff_changed) {
                buff_timers.syncEntityLeftDurations(scene, entity.net_id, now_ms);
                try scene.saveComponents(fs, alloc.gpa, entity, &.{ Scene.Entity.EquipComponent, Scene.Entity.FightBuffComponent });
            } else {
                try scene.saveComponents(fs, alloc.gpa, entity, &.{Scene.Entity.EquipComponent});
            }

            try txn.conn.push(alloc.gpa, io, pb.EntityEquipChangeNotify{
                .EntityId = entity.net_id,
                .EquipComponent = try equip.toProto(),
            });
            break;
        }
    }

    try events.enqueue(.role_info_modified, .{ .role_id = data.RoleId });
    try events.enqueue(.weapon_info_modified, .{ .incr_id = data.EquipIncId });
    try events.enqueue(.update_formations, .{});
    if (swapped_role_id) |old_role_id| {
        try RoleAttributeSync.refreshRole(txn, alloc, fs, scene, assets, role_comp, weapon_comp, echo_comp, stat_query, old_role_id, io);
    }
    try RoleAttributeSync.refreshRole(txn, alloc, fs, scene, assets, role_comp, weapon_comp, echo_comp, stat_query, data.RoleId, io);
    try txn.conn.push(alloc.gpa, io, pb.EquipTakeOnNotify{ .DataList = send_data });
    txn.respond(.{ .ErrorCode = .Success, .DataList = send_data });
}
