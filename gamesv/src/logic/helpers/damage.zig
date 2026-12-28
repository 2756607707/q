const std = @import("std");
const pb = @import("proto").pb;
const mem = @import("../../mem.zig");
const Scene = @import("../../logic/Scene.zig");
const Entity = @import("../../logic/Scene.zig").Entity;
const Assets = @import("../../data/Assets.zig");
const FileSystem = @import("common").FileSystem;
const attributes_helper = @import("../../logic/helpers/attributes.zig");
const gameplay_tags = @import("../../logic/helpers/gameplay_tags.zig");

const RATE_DENOMINATOR: i64 = 10000;
const DEFENSE_SOFTNESS: i64 = 2000;

fn attrValue(attr_comp: *const Entity.AttributeComponent, attr_type: pb.EAttributeType) i32 {
    const idx: usize = @intCast(@intFromEnum(attr_type));
    if (idx >= attr_comp.attributes.len) return 0;
    return attr_comp.attributes[idx].current;
}

// The three lock-life effects of the story Crownless use 49%, 4% and 1 HP.
// A party without a playable execution role must still be able to finish.
fn storyLifeFloor(scene: *const Scene, assets: *const Assets, entity: Entity, max_hp: i32) i32 {
    if (scene.entities.items(.config)[entity.index].config_id != 310000014) return 0;
    const fsm = if (scene.entities.items(.fsm)[entity.index]) |*value| value else return 0;
    const state = fsm.currentState(35) orelse return 0;
    const lock_id: i64 = switch (state) {
        54...57 => 80004023,
        50, 51 => 80004044,
        38...48 => 80004025,
        else => return 0,
    };
    const lock = assets.tables.buff.getDataById(lock_id) orelse return 0;
    if (lock_id == 80004025) {
        const index = std.math.cast(usize, scene.formation_info.cur_formation) orelse return 0;
        if (index >= scene.formation_info.formations.len) return 0;
        for (scene.formation_info.formations[index].roles) |slot| {
            const role = slot orelse continue;
            const id = if (assets.tables.trial_role_info.getDataById(role.role_id)) |trial| trial.ParentId else role.role_id;
            if (id != 1501 and id != 1502) continue;
            const actor = scene.net_id_map.get(role.entity_id) orelse continue;
            const attr = if (scene.entities.items(.attribute)[actor]) |*a| a else continue;
            if (attrValue(attr, .Life) > 0) return lock.ExtraEffectParametersGrow2[0];
        }
        return 0;
    }
    return @intCast(@max(1, @divTrunc(@as(i64, max_hp) * lock.ExtraEffectParametersGrow1[0], RATE_DENOMINATOR)));
}

fn rateAtLevel(rates: []const i32, skill_level: i32) i32 {
    if (rates.len == 0) return 0;
    if (rates.len == 1) return rates[0];

    const max_idx: i32 = @intCast(rates.len - 1);
    const idx = std.math.clamp(skill_level - 1, 0, max_idx);
    return rates[@intCast(idx)];
}

fn averageFluctuation(lower: []const i32, upper: []const i32) i64 {
    const low: i64 = if (lower.len > 0) lower[0] else @intCast(RATE_DENOMINATOR);
    const high: i64 = if (upper.len > 0) upper[0] else low;
    return @divTrunc(low + high, 2);
}

fn rateFraction(value: i64) f64 {
    return @as(f64, @floatFromInt(value)) / RATE_DENOMINATOR;
}

fn applyRatio(value: i64, ratio: i64) i64 {
    return @divTrunc(value * std.math.clamp(ratio, 0, 50000), RATE_DENOMINATOR);
}

/// True when the entity's white bar is the boss Rage gauge rather than
/// Hardness. The client picks Proto_Rage once the entity carries the
/// 功能.功能制作.狂暴生效 gameplay tag (HeadStateViewBase.RefreshHardnessAttributeId);
/// the server issues that tag through the active buff whose GrantedTags list it.
fn usesRageBar(
    assets: *const Assets,
    buffs: ?*Entity.FightBuffComponent,
    remaps: *const Assets.DataTables.GameplayTagRemapTable,
    tag_parents: *const Assets.DataTables.GameplayTagParentTable,
    target: *const Entity.AttributeComponent,
) bool {
    const rage_tag = gameplay_tags.idFromName(remaps, "功能.功能制作.狂暴生效") catch 0;
    const bar_tag = gameplay_tags.idFromName(remaps, "功能.功能制作.白条生效") catch 0;

    var has_rage = false;
    var has_bar = false;
    if (buffs) |component| {
        for (component.fight_buff_infos) |info| {
            if (!info.IsActive) continue;
            const buff_data = assets.tables.buff.getDataById(info.BuffId) orelse continue;
            for (buff_data.GrantedTags) |tag_name| {
                const tag_id = gameplay_tags.idFromName(remaps, tag_name) catch continue;
                if (tag_id == 0) continue;
                if (gameplay_tags.contains(tag_parents, tag_id, rage_tag)) has_rage = true;
                if (bar_tag != 0 and gameplay_tags.contains(tag_parents, tag_id, bar_tag)) has_bar = true;
            }
        }
    }

    if (has_rage) return true;
    if (has_bar) return false;
    return attrValue(target, .HardnessMax) <= 0 and attrValue(target, .RageMax) > 0;
}

/// Use the hit's level-specific break points. HardnessLv is commonly 10000
/// even on multi-hit attacks, so apply it as a multiplier. Keep Tough client-owned.
fn reduceWhiteBar(
    target: *Entity.AttributeComponent,
    attacker: *const Entity.AttributeComponent,
    use_rage: bool,
    hardness_lv: i32,
    tough_lv: i32,
    changes: *std.ArrayList(pb.EAttributeType),
    alloc: mem.Alloc,
) !void {
    const bar: pb.EAttributeType = if (use_rage) .Rage else .Hardness;
    const change_attr: pb.EAttributeType = if (use_rage) .RageChange else .HardnessChange;
    const reduce_attr: pb.EAttributeType = if (use_rage) .RageReduce else .HardnessReduce;

    const current = attrValue(target, bar);
    if (current <= 0 or hardness_lv <= 0 or tough_lv <= 0) return;
    const ch = attrValue(attacker, change_attr);
    const rd = attrValue(target, reduce_attr);
    if (ch <= 0 or rd <= 0) return;

    var amount: i128 = @divTrunc(@as(i128, tough_lv) * hardness_lv, RATE_DENOMINATOR) * ch;
    amount = @divTrunc(amount, RATE_DENOMINATOR);
    amount = @divTrunc(amount * rd, RATE_DENOMINATOR);
    if (amount <= 0) {
        amount = 1;
    }
    const drain: i32 = @intCast(@min(amount, current));
    const delta = try attributes_helper.change_attr(
        target,
        bar,
        .Delta,
        .Current,
        -drain,
        alloc,
    );
    try changes.appendSlice(alloc.arena, delta.items);
}

fn abilityBonusAttr(ability_type: i32) ?pb.EAttributeType {
    return switch (ability_type) {
        0 => .DamageChangeAuto,
        1 => .DamageChangeCast,
        2 => .DamageChangeUltra,
        3 => .DamageChangeQte,
        4 => .DamageChangeNormalSkill,
        5 => .DamageChangePhantom,
        else => null,
    };
}

fn rollCrit(request: pb.DamageExecuteRequest, crit_rate: i32) bool {
    if (request.ForceCritical) return true;
    if (crit_rate <= 0) return false;

    var seed: u64 = @bitCast(@as(i64, request.RandomSeed));
    seed = seed *% 6364136223846793005 +% 1442695040888963407;
    const roll: i64 = @intCast(@mod(seed >> 33, @as(u64, @intCast(RATE_DENOMINATOR))));
    return roll < crit_rate;
}

fn snapshotAttr(
    attacker_attr: *const Entity.AttributeComponent,
    target_attr: ?*Entity.AttributeComponent,
    attr_id: i32,
    use_target: i32,
) i32 {
    const max_attr: i32 = @intCast(@intFromEnum(pb.EAttributeType.MAX));
    if (attr_id <= 0 or attr_id >= max_attr) return 0;
    const attr_type: pb.EAttributeType = @enumFromInt(attr_id);
    if (use_target != 0) {
        if (target_attr) |target| return attrValue(target, attr_type);
        return 0;
    }
    return attrValue(attacker_attr, attr_type);
}

/// Mirrors the FormulaType branch of CharacterDamageCalculations.CalculateFormula.
/// FormulaType 0 is handled separately with CureBaseValue/RateLv. Unknown
/// formula types yield 0, matching the client, which logs and returns 0.
fn healByFormula(
    damage: *const Assets.DataTables.Damage,
    attacker_attr: *const Entity.AttributeComponent,
    target_attr: *Entity.AttributeComponent,
    skill_level: i32,
    life_before: i32,
) i64 {
    const p1 = rateAtLevel(damage.FormulaParam1, skill_level);
    const p2 = rateAtLevel(damage.FormulaParam2, skill_level);
    const p3 = rateAtLevel(damage.FormulaParam3, skill_level);
    const p4 = rateAtLevel(damage.FormulaParam4, skill_level);
    const p5 = rateAtLevel(damage.FormulaParam5, skill_level);
    const p6 = rateAtLevel(damage.FormulaParam6, skill_level);

    switch (damage.FormulaType) {
        2 => {
            const threshold: i64 = @divTrunc(
                @as(i64, snapshotAttr(attacker_attr, target_attr, p1, p2)) * @as(i64, p3),
                RATE_DENOMINATOR,
            ) + @as(i64, p4);
            return @max(threshold - @as(i64, life_before), 0);
        },
        3 => {
            const full: i64 = @divTrunc(
                @as(i64, snapshotAttr(attacker_attr, target_attr, p1, p2)) * @as(i64, p3),
                RATE_DENOMINATOR,
            ) + @as(i64, p4);
            return @max(full, 0);
        },
        5 => {
            // LifeMax * Param1 / 10000 + Param2
            const full: i64 = @divTrunc(
                @as(i64, attrValue(target_attr, .LifeMax)) * @as(i64, p1),
                RATE_DENOMINATOR,
            ) + @as(i64, p2);
            return @max(full, 0);
        },
        6 => {
            const full: i64 = @divTrunc(
                @as(i64, snapshotAttr(attacker_attr, target_attr, p1, p2)) * @as(i64, p3),
                RATE_DENOMINATOR,
            ) + @divTrunc(
                @as(i64, snapshotAttr(attacker_attr, target_attr, p4, p5)) * @as(i64, p6),
                RATE_DENOMINATOR,
            );
            return @max(full, 0);
        },
        7 => {
            const cap: i64 = @divTrunc(
                @as(i64, snapshotAttr(attacker_attr, target_attr, p1, p2)) * @as(i64, p3),
                RATE_DENOMINATOR,
            ) + @as(i64, p4);
            const threshold: i64 = @divTrunc(
                @as(i64, attrValue(target_attr, .LifeMax)) * @as(i64, p5),
                RATE_DENOMINATOR,
            ) + @as(i64, p6);
            const room = @as(i64, life_before) - threshold;
            return @max(@min(cap, room), 0);
        },
        else => {
            std.log.scoped(.damage_math).warn("unsupported heal formula {d} for damage {d}", .{
                damage.FormulaType,
                damage.Id,
            });
            return 0;
        },
    }
}

pub fn damageEntity(
    combat_receive_pack: *std.ArrayList(pb.CombatReceiveData),
    request: pb.DamageExecuteRequest,
    damage: *const Assets.DataTables.Damage,
    assets: *const Assets,
    scene: *Scene,
    fs: *FileSystem,
    io: std.Io,
    query: Scene.Query(&.{
        Entity,
        *Entity.FightBuffComponent,
        *Entity.AttributeComponent,
    }),
    alloc: mem.Alloc,
) !pb.DamageExecuteNotify {
    const log = std.log.scoped(.damage_math);
    const attacker_entity: Entity, _, const attacker_attr: *Entity.AttributeComponent = blk: {
        if (query.byNetId(request.AttackerEntityId)) |comps| {
            break :blk comps;
        } else {
            log.debug("couldnt find attacker entity {d}", .{request.AttackerEntityId});
            return pb.DamageExecuteNotify{
                .DamageId = request.DamageId,
                .AttackerEntityId = request.AttackerEntityId,
                .TargetEntityId = request.TargetEntityId,
                .Damage = if (damage.CalculateType != 0) 0 else 1,
                .PartIndex = request.PartIndex,
                .SkillLevel = request.SkillLevel,
                .ElementType = damage.Element,
            };
        }
    };

    const concerto: i32 = blk: {
        const base = if (damage.ElementPower.len > 0) damage.ElementPower[0] else break :blk 0;
        const eff_idx = @intFromEnum(pb.EAttributeType.ElementEfficiency);
        if (attacker_attr.attributes.len > eff_idx) {
            const concerto_eff = attacker_attr.attributes[eff_idx].current;
            break :blk @divTrunc(base * concerto_eff, 10000);
        }
        break :blk 0;
    };

    const change = try attributes_helper.change_attr(
        attacker_attr,
        .ElementEnergy,
        .Delta,
        .Current,
        concerto,
        alloc,
    );

    try attributes_helper.generate_attr_messages(
        combat_receive_pack,
        request.AttackerEntityId,
        attacker_attr,
        &change,
        alloc,
        io,
    );

    const target = query.byNetId(request.TargetEntityId);
    const target_attr: ?*Entity.AttributeComponent = if (target) |comps| comps[2] else null;
    const target_alive = if (target_attr) |target_attributes| attrValue(target_attributes, .Life) > 0 else false;

    const energy_rate = rateAtLevel(damage.Energy, request.SkillLevel);
    const energy_efficiency = attrValue(attacker_attr, .EnergyEfficiency);
    const energy_gain: i32 = @intCast(@divTrunc(
        @as(i64, energy_rate) * @as(i64, energy_efficiency),
        RATE_DENOMINATOR,
    ));

    var e_change: std.ArrayList(pb.EAttributeType) = .empty;
    var energy_applied = false;
    if (request.IsAddEnergy and target_alive and energy_gain > 0) {
        e_change = try attributes_helper.change_attr(
            attacker_attr,
            .Energy,
            .Delta,
            .Current,
            energy_gain,
            alloc,
        );
        energy_applied = true;
    }
    if (concerto != 0 or energy_applied) {
        try scene.markFsmDirty(
            alloc.gpa,
            attacker_entity.net_id,
            Entity.FsmComponent.WakeReason.attribute,
        );
        try scene.saveComponents(fs, alloc.gpa, attacker_entity, &.{Entity.AttributeComponent});
    }

    if (e_change.items.len != 0) {
        try attributes_helper.generate_attr_messages(
            combat_receive_pack,
            request.AttackerEntityId,
            attacker_attr,
            &e_change,
            alloc,
            io,
        );
    }

    if (damage.CalculateType != 0) {
        var heal_value: i64 = 0;
        var life_before: i32 = 0;

        if (target_attr) |target_attributes| {
            life_before = attrValue(target_attributes, .Life);
            if (life_before > 0) {
                if (damage.FormulaType == 0) {
                    const base: i64 = rateAtLevel(damage.CureBaseValue, request.SkillLevel);
                    var related_property: i32 = damage.RelatedProperty;
                    const max_attr: i32 = @intCast(@intFromEnum(pb.EAttributeType.MAX));
                    if (related_property <= 0 or related_property >= max_attr) {
                        related_property = @intFromEnum(pb.EAttributeType.Atk);
                    }
                    const stat: i64 = attrValue(attacker_attr, @enumFromInt(related_property));
                    const rate: i64 = rateAtLevel(damage.RateLv, request.SkillLevel);

                    var value: i64 = base + @divTrunc(stat * rate, RATE_DENOMINATOR);
                    // The client applies HealChange and HealedChange additively.
                    const heal_ratio: i64 = RATE_DENOMINATOR +
                        @as(i64, attrValue(attacker_attr, .HealChange)) +
                        @as(i64, attrValue(target_attributes, .HealedChange));
                    value = @divTrunc(value * @max(heal_ratio, 0), RATE_DENOMINATOR);
                    heal_value = @max(value, 0);
                } else {
                    heal_value = healByFormula(
                        damage,
                        attacker_attr,
                        target_attributes,
                        request.SkillLevel,
                        life_before,
                    );
                }
            }
        }

        var change_life: i32 = 0;
        if (heal_value > 0) {
            const target_attributes = target_attr.?;
            const requested: i32 = @intCast(@min(heal_value, @as(i64, std.math.maxInt(i32))));
            const target_change = try attributes_helper.change_attr(
                target_attributes,
                .Life,
                .Delta,
                .Current,
                requested,
                alloc,
            );
            if (target_change.items.len != 0) {
                change_life = attrValue(target_attributes, .Life) - life_before;
                if (change_life != 0) {
                    try attributes_helper.generate_attr_messages(
                        combat_receive_pack,
                        request.TargetEntityId,
                        target_attributes,
                        &target_change,
                        alloc,
                        io,
                    );
                    const target_entity: Entity, _, _ = target.?;
                    try scene.saveComponents(fs, alloc.gpa, target_entity, &.{Entity.AttributeComponent});
                }
            }
        }

        return pb.DamageExecuteNotify{
            .DamageId = request.DamageId,
            .AttackerEntityId = request.AttackerEntityId,
            .TargetEntityId = request.TargetEntityId,
            .Damage = change_life,
            .PartIndex = request.PartIndex,
            .IsCrit = false,
            .KilledTarget = false,
            .SkillLevel = request.SkillLevel,
            .ElementType = damage.Element,
            .ChangeLife = change_life,
        };
    }

    var related_property: i32 = damage.RelatedProperty;
    const max_attr: i32 = @intCast(@intFromEnum(pb.EAttributeType.MAX));
    if (related_property <= 0 or related_property >= max_attr) {
        related_property = @intFromEnum(pb.EAttributeType.Atk);
    }

    const stat: i64 = attrValue(attacker_attr, @enumFromInt(related_property));
    const rate: i64 = rateAtLevel(damage.RateLv, request.SkillLevel);

    const is_crit = rollCrit(request, attrValue(attacker_attr, .Crit));
    const crit = attrValue(attacker_attr, .CritDamage);
    const multiplier: i64 = if (!is_crit) RATE_DENOMINATOR else if (crit > 0) crit else 15000;
    const general: i64 = attrValue(attacker_attr, .DamageChange);
    const element: i64 = attrValue(attacker_attr, attributes_helper.get_element_bonus(damage.Element));
    const ability: i64 = if (abilityBonusAttr(damage.Type)) |key| attrValue(attacker_attr, key) else 0;
    var damage_value: i64 = applyRatio(@divTrunc(stat * rate, RATE_DENOMINATOR), multiplier);
    var bar: pb.EAttributeType = .None;
    var bar_before: i32 = 0;
    var killed_target = false;
    var change_life: i32 = 0;

    if (target_attr) |target_attributes| {
        const defense: i64 = attrValue(target_attributes, .Def);
        const resistance: i64 = attrValue(target_attributes, attributes_helper.get_element_res(damage.Element));
        const reduce: i64 = attrValue(target_attributes, .DamageReduce);
        const element_reduce: i64 = attrValue(target_attributes, attributes_helper.get_element_reduce(damage.Element));
        if (damage.FormulaType == 0) {
            // Match CalculateHurt for standard hits. Round once after all multipliers.
            const scale = 800.0 + 8.0 * @as(f64, @floatFromInt(attrValue(attacker_attr, .Lv)));
            const ignore = rateFraction(attrValue(attacker_attr, .IgnoreDefRate));
            const def = @min(2.0, 1.0 / (1.0 + @as(f64, @floatFromInt(defense)) * (1.0 - ignore) / scale));
            const res = rateFraction(resistance - attrValue(attacker_attr, attributes_helper.get_element_pen(damage.Element)));
            const resist = if (res <= 0) 1.0 - res / 2.0 else if (res < 0.8) 1.0 - res else 1.0 / (1.0 + 5.0 * res);
            const bonus = 1.0 + rateFraction(general + element + ability);
            const special = 1.0 + rateFraction(attrValue(attacker_attr, .SpecialDamageChange));
            const hit = @as(f64, @floatFromInt(stat)) * rateFraction(rate) * rateFraction(multiplier) * def * bonus * resist *
                @max(0.0, 1.0 - rateFraction(reduce)) * @max(0.0, 1.0 - rateFraction(element_reduce)) * special;
            damage_value = @intFromFloat(std.math.clamp(hit, 0.0, @as(f64, std.math.maxInt(i32))));
        } else {
            damage_value = applyRatio(damage_value, RATE_DENOMINATOR + general);
            damage_value = applyRatio(damage_value, RATE_DENOMINATOR + element);
            damage_value = applyRatio(damage_value, RATE_DENOMINATOR + ability);
            if (defense > 0) damage_value = @divTrunc(damage_value * DEFENSE_SOFTNESS, DEFENSE_SOFTNESS + defense);
            damage_value = applyRatio(damage_value, RATE_DENOMINATOR - resistance);
            damage_value = applyRatio(damage_value, RATE_DENOMINATOR - reduce - element_reduce);
        }

        damage_value = @divTrunc(damage_value * averageFluctuation(damage.FluctuationLower, damage.FluctuationUpper), RATE_DENOMINATOR);
        damage_value = @max(damage_value, 1);

        const life_before = attrValue(target_attributes, .Life);
        if (life_before > 0) {
            const floor = storyLifeFloor(scene, assets, target.?[0], attrValue(target_attributes, .LifeMax));
            if (floor > 0) damage_value = @min(damage_value, @max(0, life_before - floor));
            const applied: i32 = @intCast(@min(damage_value, @as(i64, life_before)));
            var changes: std.ArrayList(pb.EAttributeType) = .empty;
            const target_change = try attributes_helper.change_attr(
                target_attributes,
                .Life,
                .Delta,
                .Current,
                -applied,
                alloc,
            );
            try changes.appendSlice(alloc.arena, target_change.items);

            // The client owns Proto_Tough (local ToughCalculation + WeakTime
            // stun); only the white bar is ours. See reduceWhiteBar.
            const use_rage = usesRageBar(
                assets,
                target.?[1],
                &assets.tables.gameplay_tag_remap,
                &assets.tables.gameplay_tag_parent,
                target_attributes,
            );
            bar = if (use_rage) .Rage else .Hardness;
            bar_before = attrValue(target_attributes, bar);
            try reduceWhiteBar(
                target_attributes,
                attacker_attr,
                use_rage,
                rateAtLevel(damage.HardnessLv, request.SkillLevel),
                rateAtLevel(damage.ToughLv, request.SkillLevel),
                &changes,
                alloc,
            );

            // Schedule only the transition to zero. Further hits cannot postpone recovery.
            const victim = scene.entities.items(.config)[target.?[0].index];
            if (victim.entity_type == .monster and bar_before > 0 and attrValue(target_attributes, bar) == 0 and
                attrValue(target_attributes, .Life) > 0)
            {
                const window = attrValue(target_attributes, .ParalysisTimeMax);
                try scene.fsm_wakes.upsert(alloc.gpa, .{
                    .entity_id = request.TargetEntityId,
                    .kind = if (use_rage) .rage_refill else .hardness_refill,
                    .due_ms = (std.Io.Clock.awake).now(io).toMilliseconds() + @as(i64, if (window > 0) window else 5000),
                });
            }

            if (changes.items.len != 0) {
                try attributes_helper.generate_attr_messages(
                    combat_receive_pack,
                    request.TargetEntityId,
                    target_attributes,
                    &changes,
                    alloc,
                    io,
                );
            }

            const life_after = attrValue(target_attributes, .Life);
            change_life = life_after - life_before;
            killed_target = life_after <= 0;

            const target_entity: Entity, _, _ = target.?;
            try scene.saveComponents(fs, alloc.gpa, target_entity, &.{Entity.AttributeComponent});

            if (changes.items.len != 0) {
                scene.markFsmDirty(
                    alloc.gpa,
                    request.TargetEntityId,
                    Entity.FsmComponent.WakeReason.attribute,
                ) catch {};
            }

            if (killed_target) {
                scene.markFsmDirty(
                    alloc.gpa,
                    request.TargetEntityId,
                    Entity.FsmComponent.WakeReason.attribute,
                ) catch {};
            }
        }
    } else {
        log.warn("damage {d}: target entity {d} not found in scene; no life change applied", .{
            request.DamageId, request.TargetEntityId,
        });
        damage_value = @max(damage_value, 1);
    }

    const final_damage: i32 = @intCast(@min(damage_value, @as(i64, std.math.maxInt(i32))));
    if (target_attr != null) {
        log.info("damage {d} attacker={d} target={d} calc={d} value={d} kill={} life={d}/{d} crit={} bar={s} {d}->{d}", .{
            request.DamageId,
            request.AttackerEntityId,
            request.TargetEntityId,
            damage.CalculateType,
            final_damage,
            killed_target,
            attrValue(target_attr.?, .Life),
            attrValue(target_attr.?, .LifeMax),
            is_crit,
            @tagName(bar),
            bar_before,
            attrValue(target_attr.?, bar),
        });
    }

    return pb.DamageExecuteNotify{
        .DamageId = request.DamageId,
        .AttackerEntityId = request.AttackerEntityId,
        .TargetEntityId = request.TargetEntityId,
        .Damage = final_damage,
        .PartIndex = request.PartIndex,
        .IsCrit = is_crit,
        .KilledTarget = killed_target,
        .SkillLevel = request.SkillLevel,
        .ElementType = damage.Element,
        .ChangeLife = change_life,
    };
}
