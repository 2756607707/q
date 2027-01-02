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
const EchoInfo = @import("../../../fs/EchoInfo.zig");
const special_item_incr = @import("../../../fs/special_item_incr.zig");
const echo_stack = @import("../../../logic/helpers/echo_stack.zig");
const Entity = Scene.Entity;
const shared = @import("shared.zig");
const BuffTimerScheduler = @import("../../../logic/schedulers/BuffTimerScheduler.zig");

const visionEquipGroupList = shared.visionEquipGroupList;
const phantomEquipGroupList = shared.phantomEquipGroupList;
const changedEquipInfoList = shared.changedEquipInfoList;
const pushRolePropUpdate = shared.pushRolePropUpdate;
const refreshRoleEntities = shared.refreshRoleEntities;

pub fn onVisionEquipGroupInfoRequest(
    txn: *Transaction(pb.PhantomEquipGroupInfosRequest),
    alloc: mem.Alloc,
    echo_comp: *PlayerEchoComponent,
) !void {
    txn.respond(.{
        .ErrorCode = .Success,
        .PhantomEquipGroupInfos = try phantomEquipGroupList(echo_comp, alloc.arena),
    });
}

pub fn onAddVisionEquipGroupRequest(
    txn: *Transaction(pb.AddPhantomEquipGroupRequest),
    alloc: mem.Alloc,
    fs: *FileSystem,
    role_comp: *PlayerRoleComponent,
    echo_comp: *PlayerEchoComponent,
) !void {
    if (role_comp.role_map.get(txn.message.RoleId) == null) {
        txn.respond(.{ .ErrorCode = .RequestParamError });
        return;
    }
    const equip = echo_comp.roleEquip(txn.message.RoleId);
    if (echo_comp.preset_info.groups.len >= 20) {
        txn.respond(.{ .ErrorCode = .ErrVisionSkillSlotNotFound });
        return;
    }

    const incr_id = try special_item_incr.next(alloc.gpa, fs, echo_comp.player_id);
    try appendVisionGroup(alloc.gpa, echo_comp, incr_id, txn.message.Name, equip.slots);
    try PlayerEchoComponent.savePresets(alloc.gpa, fs, echo_comp.player_id, echo_comp.preset_info);

    txn.respond(.{
        .ErrorCode = .Success,
        .PhantomEquipGroupInfos = try phantomEquipGroupList(echo_comp, alloc.arena),
    });
}

pub fn onApplyVisionGroupRequest(
    txn: *Transaction(pb.UsePhantomEquipGroupRequest),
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
    mechas: Scene.Query(&.{ Scene.Entity, *Scene.Entity.MechaComponent, *Scene.Entity.ConfigComponent, *Scene.Entity.PlayerIDComponent }),
    buff_timers: *BuffTimerScheduler,
    io: std.Io,
) !void {
    const now_ms = (std.Io.Clock.awake).now(io).toMilliseconds();
    if (txn.message.Index < 0 or txn.message.Index >= echo_comp.preset_info.groups.len) {
        txn.respond(.{ .ErrorCode = .ErrVisionSkillSlotNotFound });
        return;
    }
    const group = echo_comp.preset_info.groups[@intCast(txn.message.Index)];

    var seen: std.hash_map.AutoHashMapUnmanaged(i32, void) = .empty;
    defer seen.deinit(alloc.gpa);
    for (group.slots) |inc_id| {
        if (inc_id == 0) continue;
        if (echo_comp.echo_map.get(inc_id) == null or seen.contains(inc_id)) {
            txn.respond(.{ .ErrorCode = .ErrPhantomItemNotExist });
            return;
        }
        try seen.put(alloc.gpa, inc_id, {});
    }

    var group_ids: std.ArrayList(i32) = .empty;
    defer group_ids.deinit(alloc.gpa);
    for (group.slots) |inc_id| {
        if (inc_id != 0) try group_ids.append(alloc.gpa, inc_id);
    }

    var split_infos: std.ArrayList(pb.PhantomStackSplitInfo) = .empty;
    var merge_infos: std.ArrayList(pb.PhantomStackMergeInfo) = .empty;
    for (group.slots) |inc_id| {
        if (inc_id == 0) continue;
        const item = echo_comp.echo_map.getPtr(inc_id) orelse continue;
        if (item.stackCount() > 1 and item.role_id == null and item.equipped_pos < 0) {
            if (try echo_stack.splitForOperation(alloc, fs, echo_comp, inc_id, 1, true, group_ids.items)) |split_outcome| {
                try split_infos.append(alloc.arena, split_outcome.split);
                if (split_outcome.merge) |merge_info| {
                    try merge_infos.append(alloc.arena, merge_info);
                }
            }
        }
    }

    var changed_roles: std.array_hash_map.Auto(i32, void) = .empty;
    defer changed_roles.deinit(alloc.gpa);
    try changed_roles.put(alloc.gpa, txn.message.RoleId, {});

    var unequipped_to_bag: std.ArrayList(i32) = .empty;
    defer unequipped_to_bag.deinit(alloc.gpa);
    var iterator = echo_comp.echo_map.iterator();
    while (iterator.next()) |kv| {
        const role_id = kv.value_ptr.role_id;
        const equipped_pos = kv.value_ptr.equipped_pos;
        if (role_id == null or equipped_pos < 0 or equipped_pos >= 5) continue;
        if (role_id.? == txn.message.RoleId or seen.contains(kv.key_ptr.*)) {
            try changed_roles.put(alloc.gpa, role_id.?, {});
            kv.value_ptr.role_id = null;
            kv.value_ptr.equipped_pos = -1;
            if (role_id.? == txn.message.RoleId and !seen.contains(kv.key_ptr.*)) {
                try unequipped_to_bag.append(alloc.gpa, kv.key_ptr.*);
            }
        }
    }
    for (group.slots, 0..) |inc_id, index| {
        if (inc_id == 0) continue;
        const item = echo_comp.echo_map.getPtr(inc_id).?;
        item.role_id = txn.message.RoleId;
        item.equipped_pos = @intCast(index);
    }
    for (unequipped_to_bag.items) |inc_id| {
        const item = echo_comp.echo_map.get(inc_id) orelse continue;
        if (item.role_id != null or item.equipped_pos >= 0) continue;
        if (try echo_stack.tryMergeIntoBagStack(alloc, fs, echo_comp, inc_id)) |merge_info| {
            try merge_infos.append(alloc.arena, merge_info);
        }
    }

    try PlayerEchoComponent.saveAll(alloc.gpa, fs, echo_comp.player_id, echo_comp.echo_map);
    try pushRolePropUpdate(txn, alloc, assets, role_comp, echo_comp, weapon_comp, changed_roles, io);
    try refreshRoleEntities(txn, alloc, fs, assets, scene, role_comp, echo_comp, weapon_comp, query, mechas, changed_roles, buff_timers, io, now_ms);

    txn.respond(.{
        .ErrorCode = .Success,
        .EquipInfoList = try changedEquipInfoList(echo_comp, changed_roles, alloc.arena),
        .StackSplitInfos = split_infos,
        .StackMergeInfos = merge_infos,
    });
}

pub fn onPutVisionGroupToTopRequest(
    txn: *Transaction(pb.TopPhantomEquipGroupRequest),
    alloc: mem.Alloc,
    fs: *FileSystem,
    echo_comp: *PlayerEchoComponent,
) !void {
    if (txn.message.Index < 0 or txn.message.Index >= echo_comp.preset_info.groups.len) {
        txn.respond(.{ .ErrorCode = .ErrVisionSkillSlotNotFound });
        return;
    }
    const index: usize = @intCast(txn.message.Index);
    if (index != 0) {
        const group = echo_comp.preset_info.groups[index];
        std.mem.copyBackwards(EchoInfo.VisionGroup, echo_comp.preset_info.groups[1 .. index + 1], echo_comp.preset_info.groups[0..index]);
        echo_comp.preset_info.groups[0] = group;
        try PlayerEchoComponent.savePresets(alloc.gpa, fs, echo_comp.player_id, echo_comp.preset_info);
    }

    txn.respond(.{
        .ErrorCode = .Success,
        .PhantomEquipGroupInfos = try phantomEquipGroupList(echo_comp, alloc.arena),
    });
}

pub fn onChangeVisionGroupNameRequest(
    txn: *Transaction(pb.ChangePhantomEquipGroupNameRequest),
    alloc: mem.Alloc,
    fs: *FileSystem,
    echo_comp: *PlayerEchoComponent,
) !void {
    // 4.0 renamed ChangeVisionGroupName(.*) to ChangePhantomEquipGroupName(.*);
    // the request keeps RoleId/Index/Name at #2/#4/#7 and the response's
    // VisionEquipList (#15) became PhantomEquipGroupInfos (same 2 fields).
    if (txn.message.Index < 0 or txn.message.Index >= echo_comp.preset_info.groups.len) {
        txn.respond(.{ .ErrorCode = .ErrVisionSkillSlotNotFound });
        return;
    }
    if (txn.message.Name.len > 64) {
        txn.respond(.{ .ErrorCode = .ErrPhantomSettingNameLength });
        return;
    }
    const index: usize = @intCast(txn.message.Index);
    const next_name = try alloc.gpa.dupe(u8, txn.message.Name);
    if (echo_comp.preset_info.groups[index].name.len != 0) {
        alloc.gpa.free(echo_comp.preset_info.groups[index].name);
    }
    echo_comp.preset_info.groups[index].name = next_name;
    try PlayerEchoComponent.savePresets(alloc.gpa, fs, echo_comp.player_id, echo_comp.preset_info);

    txn.respond(.{
        .ErrorCode = .Success,
        .PhantomEquipGroupInfos = try phantomEquipGroupList(echo_comp, alloc.arena),
    });
}

pub fn onDeleteVisionEquipGroupRequest(
    txn: *Transaction(pb.DeletePhantomEquipGroupRequest),
    alloc: mem.Alloc,
    fs: *FileSystem,
    echo_comp: *PlayerEchoComponent,
) !void {
    if (txn.message.Index < 0 or txn.message.Index >= echo_comp.preset_info.groups.len) {
        txn.respond(.{ .ErrorCode = .ErrVisionSkillSlotNotFound });
        return;
    }
    try removeVisionGroup(alloc.gpa, echo_comp, @intCast(txn.message.Index));
    try PlayerEchoComponent.savePresets(alloc.gpa, fs, echo_comp.player_id, echo_comp.preset_info);

    txn.respond(.{
        .ErrorCode = .Success,
        .PhantomEquipGroupInfos = try phantomEquipGroupList(echo_comp, alloc.arena),
    });
}

fn appendVisionGroup(
    gpa: std.mem.Allocator,
    echo_comp: *PlayerEchoComponent,
    incr_id: i32,
    name: []const u8,
    slots: [5]i32,
) !void {
    const new_groups = try gpa.alloc(EchoInfo.VisionGroup, echo_comp.preset_info.groups.len + 1);
    errdefer gpa.free(new_groups);
    @memcpy(new_groups[0..echo_comp.preset_info.groups.len], echo_comp.preset_info.groups);
    new_groups[echo_comp.preset_info.groups.len] = .{
        .incr_id = incr_id,
        .name = try gpa.dupe(u8, name),
        .slots = slots,
    };

    if (echo_comp.preset_info.groups.len != 0) gpa.free(echo_comp.preset_info.groups);
    echo_comp.preset_info.groups = new_groups;
}

fn removeVisionGroup(
    gpa: std.mem.Allocator,
    echo_comp: *PlayerEchoComponent,
    index: usize,
) !void {
    const new_groups = try gpa.alloc(EchoInfo.VisionGroup, echo_comp.preset_info.groups.len - 1);
    @memcpy(new_groups[0..index], echo_comp.preset_info.groups[0..index]);
    @memcpy(new_groups[index..], echo_comp.preset_info.groups[index + 1 ..]);

    if (echo_comp.preset_info.groups[index].name.len != 0) {
        gpa.free(echo_comp.preset_info.groups[index].name);
    }
    if (echo_comp.preset_info.groups.len != 0) gpa.free(echo_comp.preset_info.groups);
    echo_comp.preset_info.groups = new_groups;
}
