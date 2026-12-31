const std = @import("std");
const common = @import("common");
const mem = @import("../../mem.zig");
const EchoInfo = @import("../../fs/EchoInfo.zig");
const file_util = @import("../../fs/file_util.zig");
const special_item_incr = @import("../../fs/special_item_incr.zig");

const FileSystem = common.FileSystem;

pub const Map = std.array_hash_map.Auto(i32, EchoInfo);

/// Snapshots the echo bag, presets and calabash scalars so a handler can mutate
/// live state through the existing echo_stack helpers while writeRewards is
/// deferred to a single batch. Supports preset slot rewrites and calabash scalar
/// updates (the mutations used by enhance/tune/polish/refine).
pub const Stage = struct {
    gpa: std.mem.Allocator,
    player_id: i32,
    original_map: Map,
    original_groups: []EchoInfo.VisionGroup,
    original_calabash: EchoInfo.CalabashInfo,
    next_id_value: i32,
    next_id_dirty: bool = false,

    pub fn begin(
        alloc: mem.Alloc,
        fs: *FileSystem,
        player_id: i32,
        echo_map: Map,
        preset_info: EchoInfo.PresetInfo,
        calabash_info: EchoInfo.CalabashInfo,
    ) !Stage {
        const gpa = alloc.gpa;
        var original_map: Map = .empty;
        errdefer {
            var cleanup = original_map.iterator();
            while (cleanup.next()) |kv| kv.value_ptr.deinit(gpa);
            original_map.deinit(gpa);
        }
        var iterator = echo_map.iterator();
        while (iterator.next()) |kv| {
            const cloned = try EchoInfo.clone(kv.value_ptr.*, gpa);
            try original_map.put(gpa, kv.key_ptr.*, cloned);
        }
        var groups: []EchoInfo.VisionGroup = &.{};
        if (preset_info.groups.len != 0) {
            groups = try gpa.dupe(EchoInfo.VisionGroup, preset_info.groups);
        }
        const next_id = special_item_incr.current(gpa, fs, player_id) catch 1;
        return .{
            .gpa = gpa,
            .player_id = player_id,
            .original_map = original_map,
            .original_groups = groups,
            .original_calabash = calabash_info,
            .next_id_value = next_id,
        };
    }

    pub fn allocateNextId(self: *Stage) i32 {
        const id = self.next_id_value;
        self.next_id_value += 1;
        self.next_id_dirty = true;
        return id;
    }

    pub fn buildSaves(
        self: *Stage,
        alloc: mem.Alloc,
        live_map: Map,
        preset_info: EchoInfo.PresetInfo,
        calabash_info: EchoInfo.CalabashInfo,
    ) ![]FileSystem.Save {
        var saves: std.ArrayList(FileSystem.Save) = .empty;

        var original_iterator = self.original_map.iterator();
        while (original_iterator.next()) |kv| {
            if (live_map.get(kv.key_ptr.*) != null) continue;
            try saves.append(alloc.arena, .{
                .path = try echoPath(alloc.arena, self.player_id, kv.key_ptr.*),
                .delete = true,
            });
        }

        var live_iterator = live_map.iterator();
        while (live_iterator.next()) |kv| {
            const original = self.original_map.get(kv.key_ptr.*);
            if (original != null and echoEqual(original.?, kv.value_ptr.*)) continue;
            try saves.append(alloc.arena, .{
                .path = try echoPath(alloc.arena, self.player_id, kv.key_ptr.*),
                .content = try file_util.serializeZon(alloc.arena, kv.value_ptr.*),
            });
        }

        if (!presetsEqual(self.original_groups, preset_info.groups)) {
            try saves.append(alloc.arena, .{
                .path = try std.fmt.allocPrint(alloc.arena, "player/{d}/{s}", .{ self.player_id, EchoInfo.preset_data_path }),
                .content = try file_util.serializeZon(alloc.arena, preset_info),
            });
        }

        if (!calabashEqual(self.original_calabash, calabash_info)) {
            try saves.append(alloc.arena, .{
                .path = try std.fmt.allocPrint(alloc.arena, "player/{d}/{s}", .{ self.player_id, EchoInfo.calabash_data_path }),
                .content = try file_util.serializeZon(alloc.arena, calabash_info),
            });
        }

        if (self.next_id_dirty) {
            try saves.append(alloc.arena, .{
                .path = try std.fmt.allocPrint(alloc.arena, "player/{d}/special_item/next", .{self.player_id}),
                .content = try std.fmt.allocPrint(alloc.arena, "{d}\n", .{self.next_id_value}),
            });
        }
        return saves.items;
    }

    pub fn commitSuccess(self: *Stage, echo_comp: anytype) void {
        var iterator = self.original_map.iterator();
        while (iterator.next()) |kv| kv.value_ptr.deinit(self.gpa);
        self.original_map.deinit(self.gpa);
        if (self.original_groups.len != 0) self.gpa.free(self.original_groups);
        echo_comp.stage = null;
    }

    pub fn abort(self: *Stage, echo_comp: anytype) void {
        const gpa = self.gpa;
        var iterator = echo_comp.echo_map.iterator();
        while (iterator.next()) |kv| kv.value_ptr.deinit(gpa);
        echo_comp.echo_map.deinit(gpa);
        echo_comp.echo_map = self.original_map;
        self.original_map = .empty;

        if (echo_comp.preset_info.groups.len != 0) gpa.free(echo_comp.preset_info.groups);
        echo_comp.preset_info.groups = self.original_groups;
        self.original_groups = &.{};
        echo_comp.calabash_info = self.original_calabash;
        echo_comp.stage = null;
    }
};

pub fn echoPath(alloc: std.mem.Allocator, player_id: i32, incr_id: i32) ![]u8 {
    return std.fmt.allocPrint(alloc, "player/{d}/{s}/{d}", .{ player_id, EchoInfo.data_dir, incr_id });
}

fn echoEqual(a: EchoInfo, b: EchoInfo) bool {
    if (a.id != b.id or a.func_value != b.func_value or a.level != b.level or a.exp != b.exp) return false;
    if (a.fetter_group_id != b.fetter_group_id or a.skin_id != b.skin_id) return false;
    if (a.role_id != b.role_id or a.equipped_pos != b.equipped_pos or a.stackCount() != b.stackCount()) return false;
    return propsEqual(a.main_prop, b.main_prop) and
        propsEqual(a.sub_prop, b.sub_prop) and
        propsEqual(a.unack_sub_prop, b.unack_sub_prop) and
        intsEqual(a.lock_prop_index, b.lock_prop_index);
}

fn propsEqual(a: []const EchoInfo.Prop, b: []const EchoInfo.Prop) bool {
    if (a.len != b.len) return false;
    for (a, b) |left, right| {
        if (left.id != right.id or left.value != right.value) return false;
    }
    return true;
}

fn intsEqual(a: []const i32, b: []const i32) bool {
    if (a.len != b.len) return false;
    for (a, b) |left, right| {
        if (left != right) return false;
    }
    return true;
}

fn presetsEqual(a: []const EchoInfo.VisionGroup, b: []const EchoInfo.VisionGroup) bool {
    if (a.len != b.len) return false;
    for (a, b) |left, right| {
        if (left.incr_id != right.incr_id) return false;
        if (!std.mem.eql(u8, left.name, right.name)) return false;
        for (left.slots, right.slots) |l, r| {
            if (l != r) return false;
        }
    }
    return true;
}

fn calabashEqual(a: EchoInfo.CalabashInfo, b: EchoInfo.CalabashInfo) bool {
    if (a.level != b.level or a.exp != b.exp) return false;
    if (a.identify_guarantee_count != b.identify_guarantee_count) return false;
    if (a.low_cost_guarantee_count != b.low_cost_guarantee_count) return false;
    if (a.capture_week_index != b.capture_week_index) return false;
    if (a.pity_4c != b.pity_4c or a.pity_3c != b.pity_3c or a.pity_1c != b.pity_1c) return false;
    if (a.direct_refine_week_index != b.direct_refine_week_index) return false;
    if (a.direct_refine_week_times != b.direct_refine_week_times) return false;
    if (!intsEqual(a.rewarded_levels, b.rewarded_levels)) return false;
    if (a.develop_unlocks.len != b.develop_unlocks.len) return false;
    for (a.develop_unlocks, b.develop_unlocks) |left, right| {
        if (left.monster_id != right.monster_id or left.condition_id != right.condition_id) return false;
    }
    if (!intsEqual(a.projector_monster_ids, b.projector_monster_ids)) return false;
    if (a.projector_skins.len != b.projector_skins.len) return false;
    for (a.projector_skins, b.projector_skins) |left, right| {
        if (left.monster_id != right.monster_id or left.skin_id != right.skin_id) return false;
    }
    return true;
}
