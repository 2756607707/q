const std = @import("std");
const pb = @import("proto").pb;
const Transaction = @import("../../handlers.zig").Transaction;
const mem = @import("../../../mem.zig");
const FileSystem = @import("common").FileSystem;
const Assets = @import("../../../data/Assets.zig");
const Scene = @import("../../../logic/Scene.zig");
const PlayerRoleComponent = @import("../../../logic/component/player/PlayerRoleComponent.zig");
const PlayerEchoComponent = @import("../../../logic/component/player/PlayerEchoComponent.zig");
const PlayerWeaponComponent = @import("../../../logic/component/player/PlayerWeaponComponent.zig");
const PlayerInventoryComponent = @import("../../../logic/component/player/PlayerInventoryComponent.zig");
const PlayerBasicComponent = @import("../../../logic/component/player/PlayerBasicComponent.zig");
const EchoInfo = @import("../../../fs/EchoInfo.zig");
const echo_stage = @import("../../../logic/helpers/echo_stage.zig");
const item_txn = @import("../../../logic/helpers/item_txn.zig");
const log_capture = @import("../../../log_capture.zig");
const Entity = Scene.Entity;
const BuffTimerScheduler = @import("../../../logic/schedulers/BuffTimerScheduler.zig");
const shared = @import("shared.zig");
const echo_stack = @import("../../../logic/helpers/echo_stack.zig");
const daily_progress = @import("../../../logic/helpers/daily_progress.zig");
const achievement = @import("../../../logic/helpers/achievement.zig");
const achievement_families = @import("../../../logic/helpers/achievement_families.zig");

const addConsume = shared.addConsume;
const tunerCost = shared.tunerCost;
const highestPhantomLevel = shared.highestPhantomLevel;
const phantomLevelExp = shared.phantomLevelExp;
const rolesEquippingEcho = shared.rolesEquippingEcho;
const appendRolesEquippingEcho = shared.appendRolesEquippingEcho;
const pushRolePropUpdate = shared.pushRolePropUpdate;
const refreshRoleEntities = shared.refreshRoleEntities;

fn refreshRoleEntitiesCompat(
    txn: anytype,
    alloc: mem.Alloc,
    fs: *FileSystem,
    assets: *const Assets,
    scene: *Scene,
    role_comp: *PlayerRoleComponent,
    echo_comp: *PlayerEchoComponent,
    weapon_comp: *PlayerWeaponComponent,
    query: anytype,
    changed_roles: std.array_hash_map.Auto(i32, void),
    buff_timers: *BuffTimerScheduler,
    io: std.Io,
    now_ms: i64,
) !void {
    const mechas: Scene.Query(&.{ Scene.Entity, *Scene.Entity.MechaComponent, *Scene.Entity.ConfigComponent, *Scene.Entity.PlayerIDComponent }) = .{ .iterator = .{ .entities = &scene.entities } };
    try refreshRoleEntities(txn, alloc, fs, assets, scene, role_comp, echo_comp, weapon_comp, query, mechas, changed_roles, buff_timers, io, now_ms);
}

fn addConsumeChecked(
    gpa: std.mem.Allocator,
    consumes: *std.array_hash_map.Auto(i32, i32),
    item_id: i32,
    count: i32,
) !void {
    if (item_id <= 0 or count <= 0) return error.InvalidConsume;
    const current = consumes.get(item_id) orelse 0;
    const total = std.math.add(i32, current, count) catch return error.ConsumeOverflow;
    try consumes.put(gpa, item_id, total);
}

pub fn onPhantomLevelUpRequest(
    txn: *Transaction(pb.PhantomLevelUpRequest),
    alloc: mem.Alloc,
    fs: *FileSystem,
    assets: *const Assets,
    scene: *Scene,
    role_comp: *PlayerRoleComponent,
    echo_comp: *PlayerEchoComponent,
    inventory_comp: *PlayerInventoryComponent,
    basic_comp: *PlayerBasicComponent,
    weapon_comp: *PlayerWeaponComponent,
    query: Scene.Query(&.{
        Entity,
        *Entity.ConfigComponent,
        *Entity.VisionSkillComponent,
        *Entity.ConcomitantComponent,
        *Entity.AttributeComponent,
        *Entity.FightBuffComponent,
    }),
    buff_timers: *BuffTimerScheduler,
    io: std.Io,
) !void {
    const now_ms = (std.Io.Clock.awake).now(io).toMilliseconds();
    const item = echo_comp.echo_map.getPtr(txn.message.IncId) orelse {
        txn.respond(.{ .ErrorCode = .ErrPhantomItemNotExist });
        return;
    };
    const item_config = assets.tables.phantom_item.getDataById(item.id) orelse {
        txn.respond(.{ .ErrorCode = .ErrPhantomConfigNotFound });
        return;
    };
    const quality = assets.tables.phantom_quality.getDataById(item_config.QualityId) orelse {
        txn.respond(.{ .ErrorCode = .ErrPhantomQaulityNotExist });
        return;
    };
    const highest_level = @min(quality.LevelLimit, highestPhantomLevel(assets, item_config.LevelUpGroupId) orelse {
        txn.respond(.{ .ErrorCode = .ErrPhantomLevelConfigNotExist });
        return;
    });

    const slot_count = if (txn.message.SlotCount > 0) txn.message.SlotCount else 0;
    if (slot_count > 0) {
        const max_sub_props = EchoInfo.maxUnlockedSubPropCount(assets, item_config.QualityId) orelse {
            txn.respond(.{ .ErrorCode = .ErrPhantomSubPropNotEnough });
            return;
        };
        if (item.sub_prop.len >= max_sub_props or item.sub_prop.len + @as(usize, @intCast(slot_count)) > max_sub_props) {
            txn.respond(.{ .ErrorCode = .ErrPhantomSubPropNotEnough });
            return;
        }
    } else if (item.level >= highest_level) {
        txn.respond(.{ .ErrorCode = .ErrPhantomLvupMax });
        return;
    }

    var consumes: std.array_hash_map.Auto(i32, i32) = .empty;
    defer consumes.deinit(alloc.gpa);
    var phantom_consumes: std.array_hash_map.Auto(i32, i32) = .empty;
    defer phantom_consumes.deinit(alloc.gpa);

    var exp_total: i64 = 0;
    for (txn.message.ConsumeList.items) |consume| {
        if (consume.Count <= 0) {
            txn.respond(.{ .ErrorCode = .ErrPhantomConsumeItemCount });
            return;
        }
        if (consume.IncId != 0) {
            if (consume.IncId == txn.message.IncId) {
                txn.respond(.{ .ErrorCode = .ErrPhantomConsumeItem });
                return;
            }
            const material = echo_comp.echo_map.get(consume.IncId) orelse {
                txn.respond(.{ .ErrorCode = .ErrPhantomItemNotExist });
                return;
            };
            if (consume.ItemId != material.id) {
                txn.respond(.{ .ErrorCode = .ErrPhantomConsumeItem });
                return;
            }
            if (material.role_id != null) {
                txn.respond(.{ .ErrorCode = .ErrPhantomEquiped });
                return;
            }
            if (assets.tables.phantom_item.getDataById(material.id) == null) {
                txn.respond(.{ .ErrorCode = .ErrPhantomConfigNotFound });
                return;
            }
            const eat_exp = echo_stack.phantomEatExp(assets, material);
            if (eat_exp <= 0) {
                txn.respond(.{ .ErrorCode = .ErrPhantomConsumeItem });
                return;
            }
            const previous = phantom_consumes.get(consume.IncId) orelse 0;
            const total_count = std.math.add(i32, previous, consume.Count) catch {
                txn.respond(.{ .ErrorCode = .ErrPhantomConsumeItemCount });
                return;
            };
            if (total_count > material.stackCount()) {
                txn.respond(.{ .ErrorCode = .ErrConsumePhantomStackKey });
                return;
            }
            try phantom_consumes.put(alloc.gpa, consume.IncId, total_count);
            const gained = std.math.mul(i64, eat_exp, @as(i64, consume.Count)) catch {
                txn.respond(.{ .ErrorCode = .ErrPhantomConsumeItemCount });
                return;
            };
            exp_total = std.math.add(i64, exp_total, gained) catch {
                txn.respond(.{ .ErrorCode = .ErrPhantomConsumeItemCount });
                return;
            };
            if (exp_total > std.math.maxInt(i32)) {
                txn.respond(.{ .ErrorCode = .ErrPhantomConsumeItemCount });
                return;
            }
            continue;
        }
        addConsumeChecked(alloc.gpa, &consumes, consume.ItemId, consume.Count) catch {
            txn.respond(.{ .ErrorCode = .ErrPhantomConsumeItemCount });
            return;
        };
        // Only echo exp materials may be spent: a non-exp ItemId would be
        // destroyed without granting any exp.
        const exp_item = assets.tables.phantom_exp_item.getDataById(consume.ItemId) orelse {
            txn.respond(.{ .ErrorCode = .ErrPhantomConsumeItem });
            return;
        };
        const gained = std.math.mul(i64, @as(i64, exp_item.Exp), @as(i64, consume.Count)) catch {
            txn.respond(.{ .ErrorCode = .ErrPhantomConsumeItemCount });
            return;
        };
        exp_total = std.math.add(i64, exp_total, gained) catch {
            txn.respond(.{ .ErrorCode = .ErrPhantomConsumeItemCount });
            return;
        };
        if (exp_total > std.math.maxInt(i32)) {
            txn.respond(.{ .ErrorCode = .ErrPhantomConsumeItemCount });
            return;
        }
    }

    if (slot_count > 0) {
        const tuner_cost = tunerCost(assets, item_config.QualityId) orelse {
            txn.respond(.{ .ErrorCode = .ErrPhantomQaulityNotExist });
            return;
        };
        const slot_total = std.math.mul(i32, slot_count, tuner_cost.count) catch {
            txn.respond(.{ .ErrorCode = .ErrPhantomConsumeItemCount });
            return;
        };
        addConsumeChecked(alloc.gpa, &consumes, tuner_cost.item_id, slot_total) catch {
            txn.respond(.{ .ErrorCode = .ErrPhantomConsumeItemCount });
            return;
        };
    }

    if (exp_total == 0 and slot_count == 0) {
        txn.respond(.{ .ErrorCode = .ErrPhantomConsumeNoExp });
        return;
    }

    var check_iterator = consumes.iterator();
    while (check_iterator.next()) |consume| {
        if (inventory_comp.info.normalItemCount(consume.key_ptr.*) < consume.value_ptr.*) {
            txn.respond(.{ .ErrorCode = .ErrItemNotEnough });
            return;
        }
    }

    // Preview the level this exp reaches so the sub-prop slot limit is
    // validated before any material is deducted; a failure afterwards would
    // charge the player for an upgrade the echo cannot receive.
    var preview_level = item.level;
    if (exp_total > 0) {
        var preview_total: i64 = @as(i64, item.exp) + exp_total;
        while (preview_level < highest_level) {
            const next_level = preview_level + 1;
            const next_exp = phantomLevelExp(assets, item_config.LevelUpGroupId, next_level) orelse break;
            if (preview_total < next_exp) break;
            preview_level = next_level;
            preview_total -= next_exp;
        }
    }
    if (slot_count > 0) {
        const unlocked_preview = EchoInfo.unlockedSubPropCount(assets, item_config.QualityId, preview_level) orelse {
            txn.respond(.{ .ErrorCode = .ErrPhantomSubPropNotEnough });
            return;
        };
        if (item.sub_prop.len + @as(usize, @intCast(slot_count)) > unlocked_preview) {
            txn.respond(.{ .ErrorCode = .ErrPhantomSubPropNotEnough });
            return;
        }
    }

    var stage = try echo_stage.Stage.begin(alloc, fs, echo_comp.player_id, echo_comp.echo_map, echo_comp.preset_info, echo_comp.calabash_info);
    echo_comp.stage = &stage;
    var stage_committed = false;
    defer if (!stage_committed) stage.abort(echo_comp);

    var stack_split_info: ?pb.PhantomStackSplitInfo = null;
    {
        const current_item = echo_comp.echo_map.get(txn.message.IncId) orelse {
            txn.respond(.{ .ErrorCode = .ErrPhantomItemNotExist });
            return;
        };
        if (current_item.stackCount() > 1) {
            if (try echo_stack.splitForOperation(alloc, fs, echo_comp, txn.message.IncId, 1, false, &.{})) |split_outcome| {
                stack_split_info = split_outcome.split;
            }
        }
    }
    const target_item = echo_comp.echo_map.getPtr(txn.message.IncId) orelse {
        txn.respond(.{ .ErrorCode = .ErrPhantomItemNotExist });
        return;
    };

    if (exp_total > 0) {
        var total: i64 = @as(i64, target_item.exp) + exp_total;
        while (target_item.level < highest_level) {
            const next_level = target_item.level + 1;
            const next_exp = phantomLevelExp(assets, item_config.LevelUpGroupId, next_level) orelse break;
            if (total < next_exp) break;
            target_item.level = next_level;
            total -= next_exp;
        }
        target_item.exp = if (target_item.level >= highest_level) 0 else @intCast(@min(total, std.math.maxInt(i32)));
        target_item.refreshMainPropValues(assets);
    }

    if (slot_count > 0) {
        const unlocked_sub_props = EchoInfo.unlockedSubPropCount(assets, item_config.QualityId, target_item.level) orelse {
            txn.respond(.{ .ErrorCode = .ErrPhantomSubPropNotEnough });
            return;
        };
        _ = try target_item.appendSubProps(
            alloc.gpa,
            assets,
            item_config.QualityId,
            unlocked_sub_props,
            @intCast(slot_count),
            randomSeed(fs),
        );
    }

    var exhausted_phantom_ids: std.ArrayList(i32) = .empty;
    defer exhausted_phantom_ids.deinit(alloc.gpa);
    var phantom_iterator = phantom_consumes.iterator();
    while (phantom_iterator.next()) |kv| {
        const material_id = kv.key_ptr.*;
        const consume_count = kv.value_ptr.*;
        const material = echo_comp.echo_map.getPtr(material_id) orelse continue;
        const before = material.stackCount();
        if (consume_count >= before) {
            try exhausted_phantom_ids.append(alloc.gpa, material_id);
        } else {
            material.stack_count = before - consume_count;
        }
    }

    for (exhausted_phantom_ids.items) |material_id| {
        if (echo_comp.echo_map.getPtr(material_id)) |material| material.deinit(alloc.gpa);
        _ = echo_comp.echo_map.orderedRemove(material_id);
        echo_stack.deleteEchoFile(alloc, fs, echo_comp, material_id);
    }
    if (exhausted_phantom_ids.items.len != 0) {
        echo_stack.clearPresetRefs(alloc, fs, echo_comp, exhausted_phantom_ids.items);
    }
    var phantom_added: std.ArrayList(pb.PhantomItem) = .empty;
    var phantom_removed: std.ArrayList(i32) = .empty;
    var phantom_notify_iterator = phantom_consumes.iterator();
    while (phantom_notify_iterator.next()) |kv| {
        if (echo_comp.echo_map.get(kv.key_ptr.*)) |material| {
            try phantom_added.append(alloc.arena, try material.toProto(kv.key_ptr.*, alloc.arena));
        } else {
            try phantom_removed.append(alloc.arena, kv.key_ptr.*);
        }
    }

    var transaction_items: std.ArrayList(item_txn.Item) = .empty;
    var spend_iterator = consumes.iterator();
    while (spend_iterator.next()) |consume| {
        if (consume.value_ptr.* <= 0) continue;
        try transaction_items.append(alloc.arena, .{ .id = consume.key_ptr.*, .count = consume.value_ptr.* });
    }
    const echo_saves = try stage.buildSaves(alloc, echo_comp.echo_map, echo_comp.preset_info, echo_comp.calabash_info);
    _ = item_txn.transact(
        alloc,
        fs,
        txn.conn,
        io,
        assets,
        inventory_comp,
        basic_comp,
        transaction_items.items,
        &.{},
        echo_saves,
    ) catch |err| {
        log_capture.err(.echo_upgrade, "failed to commit echo upgrade {d}: {t}", .{ txn.message.IncId, err });
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };
    stage.commitSuccess(echo_comp);
    stage_committed = true;

    if (phantom_added.items.len != 0) {
        txn.conn.push(alloc.gpa, io, pb.PhantomItemAddNotify{ .PhantomItemList = phantom_added }) catch |err|
            log_capture.err(.echo_upgrade, "failed to push phantom add notify: {t}", .{err});
    }
    if (phantom_removed.items.len != 0) {
        txn.conn.push(alloc.gpa, io, pb.PhantomItemRemoveNotify{ .PhantomItemIncrIdList = phantom_removed }) catch |err|
            log_capture.err(.echo_upgrade, "failed to push phantom remove notify: {t}", .{err});
    }

    var changed_roles = try rolesEquippingEcho(echo_comp, alloc.gpa, txn.message.IncId);
    defer changed_roles.deinit(alloc.gpa);
    if (changed_roles.count() != 0) {
        try pushRolePropUpdate(txn, alloc, assets, role_comp, echo_comp, weapon_comp, changed_roles, io);
        try refreshRoleEntitiesCompat(txn, alloc, fs, assets, scene, role_comp, echo_comp, weapon_comp, query, changed_roles, buff_timers, io, now_ms);
    }

    const final_item = echo_comp.echo_map.getPtr(txn.message.IncId) orelse {
        txn.respond(.{ .ErrorCode = .ErrPhantomItemNotExist });
        return;
    };
    daily_progress.bump(.{
        .gpa = alloc.gpa,
        .arena = alloc.arena,
        .fs = fs,
        .player_id = inventory_comp.player_id,
    }, .echo_levelup, 1);
    txn.respond(.{
        .ErrorCode = .Success,
        .UpdateInfo = try final_item.toProto(txn.message.IncId, alloc.arena),
        .StackSplitInfo = stack_split_info,
    });
}

pub fn onPhantomIdentifyRequest(
    txn: *Transaction(pb.PhantomIdentifyRequest),
    alloc: mem.Alloc,
    fs: *FileSystem,
    assets: *const Assets,
    scene: *Scene,
    role_comp: *PlayerRoleComponent,
    echo_comp: *PlayerEchoComponent,
    inventory_comp: *PlayerInventoryComponent,
    basic_comp: *PlayerBasicComponent,
    weapon_comp: *PlayerWeaponComponent,
    query: Scene.Query(&.{
        Entity,
        *Entity.ConfigComponent,
        *Entity.VisionSkillComponent,
        *Entity.ConcomitantComponent,
        *Entity.AttributeComponent,
        *Entity.FightBuffComponent,
    }),
    buff_timers: *BuffTimerScheduler,
    io: std.Io,
) !void {
    const now_ms = (std.Io.Clock.awake).now(io).toMilliseconds();
    if (txn.message.Count <= 0) {
        txn.respond(.{ .ErrorCode = .ErrPhantomConsumeItemCount });
        return;
    }
    const item = echo_comp.echo_map.getPtr(txn.message.IncrId) orelse {
        txn.respond(.{ .ErrorCode = .ErrPhantomItemNotExist });
        return;
    };
    const item_config = assets.tables.phantom_item.getDataById(item.id) orelse {
        txn.respond(.{ .ErrorCode = .ErrPhantomConfigNotFound });
        return;
    };
    const max_sub_props = EchoInfo.maxUnlockedSubPropCount(assets, item_config.QualityId) orelse {
        txn.respond(.{ .ErrorCode = .ErrPhantomSubPropNotEnough });
        return;
    };
    if (item.sub_prop.len >= max_sub_props or item.sub_prop.len +| @as(usize, @intCast(txn.message.Count)) > max_sub_props) {
        txn.respond(.{ .ErrorCode = .ErrPhantomSubPropNotEnough });
        return;
    }
    const unlocked_sub_props = EchoInfo.unlockedSubPropCount(assets, item_config.QualityId, item.level) orelse {
        txn.respond(.{ .ErrorCode = .ErrPhantomSubPropNotEnough });
        return;
    };
    if (item.sub_prop.len +| @as(usize, @intCast(txn.message.Count)) > unlocked_sub_props) {
        txn.respond(.{ .ErrorCode = .ErrPhantomSubPropNotEnough });
        return;
    }

    const quality_config = assets.tables.phantom_quality.getDataById(item_config.QualityId) orelse {
        txn.respond(.{ .ErrorCode = .ErrPhantomQaulityNotExist });
        return;
    };
    var identify_costs: std.array_hash_map.Auto(i32, i32) = .empty;
    defer identify_costs.deinit(alloc.gpa);
    var cost_iterator = quality_config.IdentifyCost.map.iterator();
    while (cost_iterator.next()) |entry| {
        const total_cost = std.math.mul(i32, entry.value_ptr.*, txn.message.Count) catch {
            txn.respond(.{ .ErrorCode = .ErrPhantomConsumeItemCount });
            return;
        };
        addConsumeChecked(alloc.gpa, &identify_costs, entry.key_ptr.*, total_cost) catch {
            txn.respond(.{ .ErrorCode = .ErrPhantomConsumeItemCount });
            return;
        };
    }
    var check_iterator = identify_costs.iterator();
    while (check_iterator.next()) |cost| {
        if (inventory_comp.info.normalItemCount(cost.key_ptr.*) < cost.value_ptr.*) {
            txn.respond(.{ .ErrorCode = .ErrItemNotEnough });
            return;
        }
    }

    var stage = try echo_stage.Stage.begin(alloc, fs, echo_comp.player_id, echo_comp.echo_map, echo_comp.preset_info, echo_comp.calabash_info);
    echo_comp.stage = &stage;
    var stage_committed = false;
    defer if (!stage_committed) stage.abort(echo_comp);

    const added = try item.appendSubProps(
        alloc.gpa,
        assets,
        item_config.QualityId,
        unlocked_sub_props,
        @intCast(txn.message.Count),
        randomSeed(fs),
    );
    if (added == 0) {
        txn.respond(.{ .ErrorCode = .ErrPhantomSubPropRandomErr });
        return;
    }

    var transaction_items: std.ArrayList(item_txn.Item) = .empty;
    var spend_iterator = identify_costs.iterator();
    while (spend_iterator.next()) |cost| {
        if (cost.value_ptr.* <= 0) continue;
        try transaction_items.append(alloc.arena, .{ .id = cost.key_ptr.*, .count = cost.value_ptr.* });
    }
    const echo_saves = try stage.buildSaves(alloc, echo_comp.echo_map, echo_comp.preset_info, echo_comp.calabash_info);
    _ = item_txn.transact(
        alloc,
        fs,
        txn.conn,
        io,
        assets,
        inventory_comp,
        basic_comp,
        transaction_items.items,
        &.{},
        echo_saves,
    ) catch |err| {
        log_capture.err(.echo_upgrade, "failed to commit echo identify {d}: {t}", .{ txn.message.IncrId, err });
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };
    stage.commitSuccess(echo_comp);
    stage_committed = true;

    var changed_roles = try rolesEquippingEcho(echo_comp, alloc.gpa, txn.message.IncrId);
    defer changed_roles.deinit(alloc.gpa);
    if (changed_roles.count() != 0) {
        try pushRolePropUpdate(txn, alloc, assets, role_comp, echo_comp, weapon_comp, changed_roles, io);
        try refreshRoleEntitiesCompat(txn, alloc, fs, assets, scene, role_comp, echo_comp, weapon_comp, query, changed_roles, buff_timers, io, now_ms);
    }

    txn.respond(.{
        .ErrorCode = .Success,
        .UpdateInfo = try item.toProto(txn.message.IncrId, alloc.arena),
    });
}

pub fn onPhantomPolishRequest(
    txn: *Transaction(pb.PhantomPolishRequest),
    alloc: mem.Alloc,
    fs: *FileSystem,
    assets: *const Assets,
    scene: *Scene,
    role_comp: *PlayerRoleComponent,
    echo_comp: *PlayerEchoComponent,
    weapon_comp: *PlayerWeaponComponent,
    inventory_comp: *PlayerInventoryComponent,
    basic_comp: *PlayerBasicComponent,
    query: Scene.Query(&.{
        Entity,
        *Entity.ConfigComponent,
        *Entity.VisionSkillComponent,
        *Entity.ConcomitantComponent,
        *Entity.AttributeComponent,
        *Entity.FightBuffComponent,
    }),
    buff_timers: *BuffTimerScheduler,
    io: std.Io,
) !void {
    const now_ms = (std.Io.Clock.awake).now(io).toMilliseconds();
    const item = echo_comp.echo_map.getPtr(txn.message.IncrId) orelse {
        txn.respond(.{ .ErrorCode = .ErrPhantomItemNotExist });
        return;
    };
    const item_config = assets.tables.phantom_item.getDataById(item.id) orelse {
        txn.respond(.{ .ErrorCode = .ErrPhantomConfigNotFound });
        return;
    };
    if (validateMainPropPolish(assets, item, item_config, txn.message.PhantomMainPropItemId)) |err| {
        txn.respond(.{ .ErrorCode = err });
        return;
    }

    // Main-prop polish is charged like sub-prop polish: PhantomVicePolishConfig
    // keys on the number of locked props (0..4), which here is 0 because the
    // main prop cannot be locked.
    const main_polish_cost = assets.tables.phantom_vice_polish_config.getDataById(@intCast(item.lock_prop_index.len)) orelse {
        txn.respond(.{ .ErrorCode = .ErrPhantomVicePolishLimit });
        return;
    };
    var main_polish_costs: std.array_hash_map.Auto(i32, i32) = .empty;
    defer main_polish_costs.deinit(alloc.gpa);
    var main_cost_iterator = main_polish_cost.Cost.map.iterator();
    while (main_cost_iterator.next()) |entry| {
        addConsumeChecked(alloc.gpa, &main_polish_costs, entry.key_ptr.*, entry.value_ptr.*) catch {
            txn.respond(.{ .ErrorCode = .ErrPhantomConsumeItemCount });
            return;
        };
    }
    var main_check_iterator = main_polish_costs.iterator();
    while (main_check_iterator.next()) |cost| {
        if (inventory_comp.info.normalItemCount(cost.key_ptr.*) < cost.value_ptr.*) {
            txn.respond(.{ .ErrorCode = .ErrItemNotEnough });
            return;
        }
    }

    var stage = try echo_stage.Stage.begin(alloc, fs, echo_comp.player_id, echo_comp.echo_map, echo_comp.preset_info, echo_comp.calabash_info);
    echo_comp.stage = &stage;
    var stage_committed = false;
    defer if (!stage_committed) stage.abort(echo_comp);

    var stack_split_info: ?pb.PhantomStackSplitInfo = null;
    var stack_merge_info: ?pb.PhantomStackMergeInfo = null;
    if (item.stackCount() > 1) {
        if (try echo_stack.splitForOperation(alloc, fs, echo_comp, txn.message.IncrId, 1, true, &.{})) |split_outcome| {
            stack_split_info = split_outcome.split;
            stack_merge_info = split_outcome.merge;
        }
    }
    const polished_item = echo_comp.echo_map.getPtr(txn.message.IncrId) orelse {
        txn.respond(.{ .ErrorCode = .ErrPhantomItemNotExist });
        return;
    };
    if (try applyMainPropPolish(alloc.gpa, assets, polished_item, item_config, txn.message.PhantomMainPropItemId)) |err| {
        txn.respond(.{ .ErrorCode = err });
        return;
    }

    var transaction_items: std.ArrayList(item_txn.Item) = .empty;
    var main_spend_iterator = main_polish_costs.iterator();
    while (main_spend_iterator.next()) |cost| {
        if (cost.value_ptr.* <= 0) continue;
        try transaction_items.append(alloc.arena, .{ .id = cost.key_ptr.*, .count = cost.value_ptr.* });
    }
    const echo_saves = try stage.buildSaves(alloc, echo_comp.echo_map, echo_comp.preset_info, echo_comp.calabash_info);
    _ = item_txn.transact(
        alloc,
        fs,
        txn.conn,
        io,
        assets,
        inventory_comp,
        basic_comp,
        transaction_items.items,
        &.{},
        echo_saves,
    ) catch |err| {
        log_capture.err(.echo_upgrade, "failed to commit echo main polish {d}: {t}", .{ txn.message.IncrId, err });
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };
    stage.commitSuccess(echo_comp);
    stage_committed = true;

    var changed_roles = try rolesEquippingEcho(echo_comp, alloc.gpa, txn.message.IncrId);
    defer changed_roles.deinit(alloc.gpa);
    if (changed_roles.count() != 0) {
        try pushRolePropUpdate(txn, alloc, assets, role_comp, echo_comp, weapon_comp, changed_roles, io);
        try refreshRoleEntitiesCompat(txn, alloc, fs, assets, scene, role_comp, echo_comp, weapon_comp, query, changed_roles, buff_timers, io, now_ms);
    }

    daily_progress.bump(.{
        .gpa = alloc.gpa,
        .arena = alloc.arena,
        .fs = fs,
        .player_id = echo_comp.player_id,
    }, .echo_tune, 1);
    achievement.advanceSilent(
        alloc.gpa,
        fs,
        assets,
        echo_comp.player_id,
        &achievement_families.tune_achievements,
        1,
    );

    txn.respond(.{
        .ErrorCode = .Success,
        .UpdateInfo = try polished_item.toProto(txn.message.IncrId, alloc.arena),
        .StackSplitInfo = stack_split_info,
        .StackMergeInfos = stack_merge_info,
    });
}

pub fn onPhantomBatchPolishRequest(
    txn: *Transaction(pb.PhantomBatchPolishRequest),
    alloc: mem.Alloc,
    fs: *FileSystem,
    assets: *const Assets,
    scene: *Scene,
    role_comp: *PlayerRoleComponent,
    echo_comp: *PlayerEchoComponent,
    inventory_comp: *PlayerInventoryComponent,
    basic_comp: *PlayerBasicComponent,
    weapon_comp: *PlayerWeaponComponent,
    query: Scene.Query(&.{
        Entity,
        *Entity.ConfigComponent,
        *Entity.VisionSkillComponent,
        *Entity.ConcomitantComponent,
        *Entity.AttributeComponent,
        *Entity.FightBuffComponent,
    }),
    buff_timers: *BuffTimerScheduler,
    io: std.Io,
) !void {
    const now_ms = (std.Io.Clock.awake).now(io).toMilliseconds();
    if (txn.message.StackEntries.items.len == 0) {
        txn.respond(.{ .ErrorCode = .ErrPhantomBatchPolishCount });
        return;
    }

    var seen: std.hash_map.AutoHashMapUnmanaged(i32, void) = .empty;
    defer seen.deinit(alloc.gpa);
    var batch_ids: std.ArrayList(i32) = .empty;
    defer batch_ids.deinit(alloc.gpa);

    for (txn.message.StackEntries.items) |stack| {
        const inc_id = stack.IncrId;
        if (inc_id == 0) {
            txn.respond(.{ .ErrorCode = .ErrPhantomItemNotExist });
            return;
        }
        if (seen.contains(inc_id)) {
            txn.respond(.{ .ErrorCode = .ErrPhantomBatchPolishDuplicate });
            return;
        }
        try seen.put(alloc.gpa, inc_id, {});
        try batch_ids.append(alloc.gpa, inc_id);

        const item = echo_comp.echo_map.getPtr(inc_id) orelse {
            txn.respond(.{ .ErrorCode = .ErrPhantomItemNotExist });
            return;
        };
        const item_config = assets.tables.phantom_item.getDataById(item.id) orelse {
            txn.respond(.{ .ErrorCode = .ErrPhantomConfigNotFound });
            return;
        };
        if (stack.Count <= 0 or stack.Count > item.stackCount()) {
            txn.respond(.{ .ErrorCode = .ErrBatchPolishPhantomStackKey });
            return;
        }
        if (validateMainPropPolish(assets, item, item_config, txn.message.PhantomMainPropItemId)) |err| {
            txn.respond(.{ .ErrorCode = err });
            return;
        }
    }

    var stage = try echo_stage.Stage.begin(alloc, fs, echo_comp.player_id, echo_comp.echo_map, echo_comp.preset_info, echo_comp.calabash_info);
    echo_comp.stage = &stage;
    var stage_committed = false;
    defer if (!stage_committed) stage.abort(echo_comp);

    var split_infos: std.ArrayList(pb.PhantomStackSplitInfo) = .empty;
    var merge_infos: std.ArrayList(pb.PhantomStackMergeInfo) = .empty;
    var changed_roles: std.array_hash_map.Auto(i32, void) = .empty;
    defer changed_roles.deinit(alloc.gpa);
    var update_infos: std.ArrayList(pb.PhantomItem) = .empty;

    for (txn.message.StackEntries.items) |stack| {
        const inc_id = stack.IncrId;
        const before_item = echo_comp.echo_map.get(inc_id) orelse {
            txn.respond(.{ .ErrorCode = .ErrPhantomItemNotExist });
            return;
        };
        if (before_item.stackCount() > stack.Count) {
            if (try echo_stack.splitForOperation(alloc, fs, echo_comp, inc_id, stack.Count, true, batch_ids.items)) |split_outcome| {
                try split_infos.append(alloc.arena, split_outcome.split);
                if (split_outcome.merge) |merge_info| {
                    try merge_infos.append(alloc.arena, merge_info);
                }
            }
        }
        const item = echo_comp.echo_map.getPtr(inc_id) orelse {
            txn.respond(.{ .ErrorCode = .ErrPhantomItemNotExist });
            return;
        };
        const item_config = assets.tables.phantom_item.getDataById(item.id) orelse {
            txn.respond(.{ .ErrorCode = .ErrPhantomConfigNotFound });
            return;
        };
        if (try applyMainPropPolish(alloc.gpa, assets, item, item_config, txn.message.PhantomMainPropItemId)) |err| {
            txn.respond(.{ .ErrorCode = err });
            return;
        }

        try appendRolesEquippingEcho(echo_comp, alloc.gpa, inc_id, &changed_roles);
        try update_infos.append(alloc.arena, try item.toProto(inc_id, alloc.arena));
    }

    const echo_saves = try stage.buildSaves(alloc, echo_comp.echo_map, echo_comp.preset_info, echo_comp.calabash_info);
    if (echo_saves.len != 0) {
        _ = item_txn.transact(
            alloc,
            fs,
            txn.conn,
            io,
            assets,
            inventory_comp,
            basic_comp,
            &.{},
            &.{},
            echo_saves,
        ) catch |err| {
            log_capture.err(.echo_upgrade, "failed to commit batch polish: {t}", .{err});
            txn.respond(.{ .ErrorCode = .InternalError });
            return;
        };
    }
    stage.commitSuccess(echo_comp);
    stage_committed = true;

    if (changed_roles.count() != 0) {
        try pushRolePropUpdate(txn, alloc, assets, role_comp, echo_comp, weapon_comp, changed_roles, io);
        try refreshRoleEntitiesCompat(txn, alloc, fs, assets, scene, role_comp, echo_comp, weapon_comp, query, changed_roles, buff_timers, io, now_ms);
    }

    txn.respond(.{
        .ErrorCode = .Success,
        .UpdateInfos = update_infos,
        .StackSplitInfos = split_infos,
        .StackMergeInfos = merge_infos,
    });
}

pub fn onPhantomVicePolishRequest(
    txn: *Transaction(pb.PhantomVicePolishRequest),
    alloc: mem.Alloc,
    fs: *FileSystem,
    assets: *const Assets,
    echo_comp: *PlayerEchoComponent,
    inventory_comp: *PlayerInventoryComponent,
    basic_comp: *PlayerBasicComponent,
    io: std.Io,
) !void {
    const item = echo_comp.echo_map.getPtr(txn.message.IncrId) orelse {
        txn.respond(.{ .ErrorCode = .ErrPhantomItemNotExist });
        return;
    };
    const item_config = assets.tables.phantom_item.getDataById(item.id) orelse {
        txn.respond(.{ .ErrorCode = .ErrPhantomConfigNotFound });
        return;
    };
    const max_sub_props = EchoInfo.maxUnlockedSubPropCount(assets, item_config.QualityId) orelse {
        txn.respond(.{ .ErrorCode = .ErrPhantomVicePolishItemPropLimit });
        return;
    };
    if (max_sub_props == 0) {
        txn.respond(.{ .ErrorCode = .ErrPhantomVicePolishItemPropLimit });
        return;
    }
    if (item.sub_prop.len == 0) {
        txn.respond(.{ .ErrorCode = .ErrPhantomVicePolishNoneProp });
        return;
    }
    const unlocked_sub_props = EchoInfo.unlockedSubPropCount(assets, item_config.QualityId, item.level) orelse {
        txn.respond(.{ .ErrorCode = .ErrPhantomVicePolishItemLevelLimit });
        return;
    };
    if (unlocked_sub_props < max_sub_props) {
        txn.respond(.{ .ErrorCode = .ErrPhantomVicePolishItemLevelLimit });
        return;
    }
    if (item.sub_prop.len < max_sub_props) {
        txn.respond(.{ .ErrorCode = .ErrPhantomVicePolishItemPropLimit });
        return;
    }

    var lock_indices = validatedLockPropIndexes(alloc.gpa, item.sub_prop.len, txn.message.LockPropIndex.items) catch {
        txn.respond(.{ .ErrorCode = .ErrPhantomVicePolishParam });
        return;
    };
    defer lock_indices.deinit(alloc.gpa);
    const polish_config = assets.tables.phantom_vice_polish_config.getDataById(@intCast(lock_indices.count())) orelse {
        txn.respond(.{ .ErrorCode = .ErrPhantomVicePolishLimit });
        return;
    };
    var polish_costs: std.array_hash_map.Auto(i32, i32) = .empty;
    defer polish_costs.deinit(alloc.gpa);
    var cost_iterator = polish_config.Cost.map.iterator();
    while (cost_iterator.next()) |entry| {
        addConsumeChecked(alloc.gpa, &polish_costs, entry.key_ptr.*, entry.value_ptr.*) catch {
            txn.respond(.{ .ErrorCode = .ErrPhantomConsumeItemCount });
            return;
        };
    }
    var check_iterator = polish_costs.iterator();
    while (check_iterator.next()) |cost| {
        if (inventory_comp.info.normalItemCount(cost.key_ptr.*) < cost.value_ptr.*) {
            txn.respond(.{ .ErrorCode = .ErrItemNotEnough });
            return;
        }
    }

    var stage = try echo_stage.Stage.begin(alloc, fs, echo_comp.player_id, echo_comp.echo_map, echo_comp.preset_info, echo_comp.calabash_info);
    echo_comp.stage = &stage;
    var stage_committed = false;
    defer if (!stage_committed) stage.abort(echo_comp);

    const new_props = try buildVicePolishProps(alloc.gpa, assets, item.*, item_config, lock_indices, randomSeed(fs));
    replacePropSlice(alloc.gpa, &item.unack_sub_prop, new_props);
    try replaceIntSlice(alloc.gpa, &item.lock_prop_index, txn.message.LockPropIndex.items);

    var transaction_items: std.ArrayList(item_txn.Item) = .empty;
    var spend_iterator = polish_costs.iterator();
    while (spend_iterator.next()) |cost| {
        if (cost.value_ptr.* <= 0) continue;
        try transaction_items.append(alloc.arena, .{ .id = cost.key_ptr.*, .count = cost.value_ptr.* });
    }
    const echo_saves = try stage.buildSaves(alloc, echo_comp.echo_map, echo_comp.preset_info, echo_comp.calabash_info);
    _ = item_txn.transact(
        alloc,
        fs,
        txn.conn,
        io,
        assets,
        inventory_comp,
        basic_comp,
        transaction_items.items,
        &.{},
        echo_saves,
    ) catch |err| {
        log_capture.err(.echo_upgrade, "failed to commit vice polish {d}: {t}", .{ txn.message.IncrId, err });
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };
    stage.commitSuccess(echo_comp);
    stage_committed = true;

    txn.respond(.{
        .ErrorCode = .Success,
        .PhantomSubProp = try propList(item.unack_sub_prop, alloc.arena),
    });
}

pub fn onPhantomVicePolishAckRequest(
    txn: *Transaction(pb.PhantomVicePolishAckRequest),
    alloc: mem.Alloc,
    fs: *FileSystem,
    assets: *const Assets,
    scene: *Scene,
    role_comp: *PlayerRoleComponent,
    echo_comp: *PlayerEchoComponent,
    weapon_comp: *PlayerWeaponComponent,
    query: Scene.Query(&.{
        Entity,
        *Entity.ConfigComponent,
        *Entity.VisionSkillComponent,
        *Entity.ConcomitantComponent,
        *Entity.AttributeComponent,
        *Entity.FightBuffComponent,
    }),
    buff_timers: *BuffTimerScheduler,
    io: std.Io,
) !void {
    const now_ms = (std.Io.Clock.awake).now(io).toMilliseconds();
    const item = echo_comp.echo_map.getPtr(txn.message.IncrId) orelse {
        txn.respond(.{ .ErrorCode = .ErrPhantomItemNotExist });
        return;
    };
    if (item.unack_sub_prop.len == 0) {
        txn.respond(.{ .ErrorCode = .ErrPhantomVicePolishNoAck });
        return;
    }

    var stage = try echo_stage.Stage.begin(alloc, fs, echo_comp.player_id, echo_comp.echo_map, echo_comp.preset_info, echo_comp.calabash_info);
    echo_comp.stage = &stage;
    var stage_committed = false;
    defer if (!stage_committed) stage.abort(echo_comp);

    if (txn.message.Ack) {
        clearPropSlice(alloc.gpa, &item.sub_prop);
        item.sub_prop = item.unack_sub_prop;
        item.unack_sub_prop = &.{};
    } else {
        clearPropSlice(alloc.gpa, &item.unack_sub_prop);
    }
    clearIntSlice(alloc.gpa, &item.lock_prop_index);

    const echo_saves = try stage.buildSaves(alloc, echo_comp.echo_map, echo_comp.preset_info, echo_comp.calabash_info);
    if (echo_saves.len != 0) {
        fs.writeRewards(echo_saves) catch |err| {
            log_capture.err(.echo_upgrade, "failed to commit vice polish ack {d}: {t}", .{ txn.message.IncrId, err });
            txn.respond(.{ .ErrorCode = .InternalError });
            return;
        };
    }
    stage.commitSuccess(echo_comp);
    stage_committed = true;

    if (txn.message.Ack) {
        var changed_roles = try rolesEquippingEcho(echo_comp, alloc.gpa, txn.message.IncrId);
        defer changed_roles.deinit(alloc.gpa);
        if (changed_roles.count() != 0) {
            try pushRolePropUpdate(txn, alloc, assets, role_comp, echo_comp, weapon_comp, changed_roles, io);
            try refreshRoleEntitiesCompat(txn, alloc, fs, assets, scene, role_comp, echo_comp, weapon_comp, query, changed_roles, buff_timers, io, now_ms);
        }
    }

    txn.respond(.{
        .ErrorCode = .Success,
        .UpdateInfo = try item.toProto(txn.message.IncrId, alloc.arena),
    });
}

fn validateMainPropPolish(
    assets: *const Assets,
    item: *const EchoInfo,
    item_config: Assets.DataTables.PhantomItem,
    prop_item_id: i32,
) ?pb.ErrorCode {
    _ = findMainPropertyWithProp(assets, item_config.MainProp.RandGroupId, prop_item_id) orelse {
        return .ErrPhantomBatchPolishPropNotMatch;
    };
    if (containsProp(item.main_prop, prop_item_id)) return .PhantomPolishSamePro;
    return null;
}

fn applyMainPropPolish(
    gpa: std.mem.Allocator,
    assets: *const Assets,
    item: *EchoInfo,
    item_config: Assets.DataTables.PhantomItem,
    prop_item_id: i32,
) !?pb.ErrorCode {
    const main_property = findMainPropertyWithProp(assets, item_config.MainProp.RandGroupId, prop_item_id) orelse {
        return .ErrPhantomBatchPolishPropNotMatch;
    };
    if (containsProp(item.main_prop, prop_item_id)) return .PhantomPolishSamePro;

    var props: std.ArrayList(EchoInfo.Prop) = .empty;
    errdefer props.deinit(gpa);
    try props.ensureTotalCapacity(gpa, main_property.PropGroup.len);
    for (main_property.PropGroup) |main_prop_item_id| {
        const prop_item = assets.tables.phantom_main_prop_item.getDataById(main_prop_item_id) orelse continue;
        props.appendAssumeCapacity(.{
            .id = prop_item.Id,
            .value = mainPropValue(assets, prop_item, item.level),
        });
    }

    replacePropSlice(gpa, &item.main_prop, try props.toOwnedSlice(gpa));
    clearPropSlice(gpa, &item.unack_sub_prop);
    clearIntSlice(gpa, &item.lock_prop_index);
    return null;
}

fn findMainPropertyWithProp(
    assets: *const Assets,
    rand_group_id: i32,
    prop_item_id: i32,
) ?Assets.DataTables.PhantomMainProperty {
    for (assets.tables.phantom_main_property.items) |entry| {
        if (entry.RandGroupId != rand_group_id) continue;
        for (entry.PropGroup) |entry_prop_id| {
            if (entry_prop_id == prop_item_id) return entry;
        }
    }
    return null;
}

fn mainPropValue(assets: *const Assets, prop: Assets.DataTables.PhantomMainPropItem, level: i32) i32 {
    var growth: i32 = 10000;
    for (assets.tables.phantom_growth.items) |entry| {
        if (entry.GrowthId == prop.GrowthId and entry.Level == level) {
            growth = entry.Value;
            break;
        }
    }
    return @divTrunc(prop.StandardProperty * growth, 10000);
}

fn validatedLockPropIndexes(
    gpa: std.mem.Allocator,
    prop_count: usize,
    indexes: []const i32,
) !std.array_hash_map.Auto(usize, void) {
    var lock_indices: std.array_hash_map.Auto(usize, void) = .empty;
    errdefer lock_indices.deinit(gpa);

    for (indexes) |index| {
        if (index < 0 or index >= @as(i32, @intCast(prop_count))) return error.InvalidLockIndex;
        const index_usize: usize = @intCast(index);
        if (lock_indices.contains(index_usize)) return error.DuplicateLockIndex;
        try lock_indices.put(gpa, index_usize, {});
    }

    return lock_indices;
}

fn randomSeed(fs: *FileSystem) u64 {
    var seed_bytes: [8]u8 = undefined;
    std.Io.random(fs.io, &seed_bytes);
    return std.mem.readInt(u64, &seed_bytes, .little);
}

fn buildVicePolishProps(
    gpa: std.mem.Allocator,
    assets: *const Assets,
    item: EchoInfo,
    item_config: Assets.DataTables.PhantomItem,
    lock_indices: std.array_hash_map.Auto(usize, void),
    random_seed: u64,
) ![]EchoInfo.Prop {
    var prng = std.Random.DefaultPrng.init(random_seed);
    const rng = prng.random();

    var props: std.ArrayList(EchoInfo.Prop) = .empty;
    errdefer props.deinit(gpa);
    try props.ensureTotalCapacity(gpa, item.sub_prop.len);

    var used_props: std.ArrayList(EchoInfo.Prop) = .empty;
    defer used_props.deinit(gpa);
    try used_props.ensureTotalCapacity(gpa, item.sub_prop.len);
    for (item.sub_prop, 0..) |old_prop, index| {
        if (lock_indices.contains(index)) used_props.appendAssumeCapacity(old_prop);
    }

    for (item.sub_prop, 0..) |old_prop, index| {
        if (lock_indices.contains(index)) {
            props.appendAssumeCapacity(old_prop);
        } else {
            const replacement = pickReplacementSubProp(
                assets,
                used_props.items,
                old_prop,
                item_config.QualityId,
                rng,
            );
            props.appendAssumeCapacity(replacement);
            used_props.appendAssumeCapacity(replacement);
        }
    }

    return props.toOwnedSlice(gpa);
}

fn pickReplacementSubProp(
    assets: *const Assets,
    current: []const EchoInfo.Prop,
    old_prop: EchoInfo.Prop,
    quality: i32,
    rng: std.Random,
) EchoInfo.Prop {
    const prop = EchoInfo.pickRandomSubProperty(assets, current, rng) orelse return old_prop;
    return .{ .id = prop.Id, .value = EchoInfo.randomSubPropValue(quality, prop, rng) };
}

fn propList(data: []const EchoInfo.Prop, arena: std.mem.Allocator) !std.ArrayList(pb.PhantomPropInfo) {
    var result: std.ArrayList(pb.PhantomPropInfo) = .empty;
    try result.ensureTotalCapacity(arena, data.len);
    for (data) |prop| {
        result.appendAssumeCapacity(.{ .PhantomPropId = prop.id, .Value = prop.value });
    }
    return result;
}

fn containsProp(props: []const EchoInfo.Prop, id: i32) bool {
    for (props) |prop| {
        if (prop.id == id) return true;
    }
    return false;
}

fn replacePropSlice(gpa: std.mem.Allocator, target: *[]EchoInfo.Prop, data: []EchoInfo.Prop) void {
    clearPropSlice(gpa, target);
    target.* = data;
}

fn clearPropSlice(gpa: std.mem.Allocator, target: *[]EchoInfo.Prop) void {
    if (target.*.len != 0) gpa.free(target.*);
    target.* = &.{};
}

fn replaceIntSlice(gpa: std.mem.Allocator, target: *[]i32, data: []const i32) !void {
    const next = try gpa.dupe(i32, data);
    clearIntSlice(gpa, target);
    target.* = next;
}

fn clearIntSlice(gpa: std.mem.Allocator, target: *[]i32) void {
    if (target.*.len != 0) gpa.free(target.*);
    target.* = &.{};
}
