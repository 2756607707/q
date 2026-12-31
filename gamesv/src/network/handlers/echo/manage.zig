const std = @import("std");
const pb = @import("proto").pb;
const Transaction = @import("../../handlers.zig").Transaction;
const mem = @import("../../../mem.zig");
const FileSystem = @import("common").FileSystem;
const Assets = @import("../../../data/Assets.zig");
const EchoInfo = @import("../../../fs/EchoInfo.zig");
const EchoManageConfig = @import("../../../fs/EchoManageConfig.zig");
const EchoManagePlanInfo = @import("../../../fs/EchoManagePlanInfo.zig");
const file_util = @import("../../../fs/file_util.zig");
const comp_util = @import("../../../logic/component/comp_util.zig");
const echo_plan = @import("../../../logic/helpers/echo_plan.zig");
const PlayerEchoComponent = @import("../../../logic/component/player/PlayerEchoComponent.zig");
const log_capture = @import("../../../log_capture.zig");

const log = std.log.scoped(.echo_manage);

const ManageLoad = struct {
    info: EchoManageConfig,
    existed: bool,
};

fn loadManageConfig(
    scratch: std.mem.Allocator,
    fs: *FileSystem,
    player_id: i32,
) !ManageLoad {
    const loaded = try file_util.loadZon(
        EchoManageConfig,
        scratch,
        scratch,
        fs,
        "player/{d}/{s}",
        .{ player_id, EchoManageConfig.data_path },
    );
    return .{ .info = loaded orelse .{}, .existed = loaded != null };
}

fn seedManageConfig(scratch: std.mem.Allocator, assets: *const Assets) !EchoManageConfig {
    var lock_list: std.ArrayList(EchoManageConfig.Config) = .empty;
    var disuse_list: std.ArrayList(EchoManageConfig.Config) = .empty;
    for (assets.tables.phantom_manage_plan_config.items) |row| {
        var rules: std.ArrayList(EchoManageConfig.Rule) = .empty;
        var iterator = row.RuleMap.map.iterator();
        while (iterator.next()) |entry| {
            try rules.append(scratch, .{
                .RuleId = entry.key_ptr.*,
                .ValueList = try scratch.dupe(i32, entry.value_ptr.*.ArrayInt),
            });
        }
        const cfg: EchoManageConfig.Config = .{
            .Index = row.SlotIndex,
            .IsOn = row.IsEnable,
            .Name = try scratch.dupe(u8, row.Name),
            .PhantomRule = rules.items,
        };
        switch (row.Type) {
            0 => try lock_list.append(scratch, cfg),
            1 => try disuse_list.append(scratch, cfg),
            else => {},
        }
    }
    return .{ .auto_lock = lock_list.items, .auto_disuse = disuse_list.items };
}

fn saveManageConfig(
    fs: *FileSystem,
    info: EchoManageConfig,
    arena: std.mem.Allocator,
    player_id: i32,
) !void {
    const path = try std.fmt.allocPrint(arena, "player/{d}/{s}", .{
        player_id,
        EchoManageConfig.data_path,
    });
    try comp_util.saveStruct(fs, info, path, arena);
}

fn maxSettingRuleCount(assets: *const Assets) usize {
    const configured = assets.tables.common_params.PhantomSettingFilterMaxCount;
    return if (configured > 0) @intCast(configured) else 25;
}

fn maxSettingNameLen(assets: *const Assets) usize {
    const configured = assets.tables.common_params.PhantomSettingNameLength;
    return if (configured > 0) @intCast(configured) else 20;
}

fn planLimits(assets: *const Assets) echo_plan.Limits {
    const max_suits = assets.tables.common_params.PhantomEquipGroupCount;
    const max_cost_types = assets.tables.common_params.PhBaPlanCostTypeMaxCount;
    return .{
        .max_suits = if (max_suits > 0) max_suits else 20,
        .max_cost_types = if (max_cost_types > 0) max_cost_types else 3,
    };
}

fn codeMinLen(assets: *const Assets) usize {
    const configured = assets.tables.common_params.PhBaPlanCodeMinCount;
    return if (configured > 0) @intCast(configured) else 20;
}

fn codeMaxLen(assets: *const Assets) usize {
    const configured = assets.tables.common_params.PhBaPlanCodeMaxCount;
    return if (configured > 0) @intCast(configured) else 30;
}

fn configFromPb(arena: std.mem.Allocator, src: pb.PhantomManageConfig) !EchoManageConfig.Config {
    var rules = try arena.alloc(EchoManageConfig.Rule, src.PhantomRule.items.len);
    for (src.PhantomRule.items, 0..) |rule, i| {
        rules[i] = .{
            .RuleId = rule.RuleId,
            .ValueList = try arena.dupe(i32, rule.ValueList.items),
        };
    }
    return .{
        .Index = src.Index,
        .IsOn = src.IsOn,
        .Name = try arena.dupe(u8, src.Name),
        .PhantomRule = rules,
    };
}

fn copyConfig(arena: std.mem.Allocator, src: EchoManageConfig.Config) !EchoManageConfig.Config {
    var rules = try arena.alloc(EchoManageConfig.Rule, src.PhantomRule.len);
    for (src.PhantomRule, 0..) |rule, i| {
        rules[i] = .{
            .RuleId = rule.RuleId,
            .ValueList = try arena.dupe(i32, rule.ValueList),
        };
    }
    return .{
        .Index = src.Index,
        .IsOn = src.IsOn,
        .Name = try arena.dupe(u8, src.Name),
        .PhantomRule = rules,
    };
}

fn configToPb(cfg: EchoManageConfig.Config, arena: std.mem.Allocator) !pb.PhantomManageConfig {
    var rules: std.ArrayList(pb.PhantomRuleMap) = .empty;
    for (cfg.PhantomRule) |rule| {
        var values: std.ArrayList(i32) = .empty;
        try values.appendSlice(arena, rule.ValueList);
        try rules.append(arena, .{
            .RuleId = rule.RuleId,
            .ValueList = values,
        });
    }
    return .{
        .Index = cfg.Index,
        .IsOn = cfg.IsOn,
        .Name = try arena.dupe(u8, cfg.Name),
        .PhantomRule = rules,
    };
}

fn rulesValid(arena: std.mem.Allocator, cfg: pb.PhantomManageConfig, max_rules: usize) bool {
    _ = arena;
    if (cfg.PhantomRule.items.len > max_rules) return false;
    return true;
}

pub fn onPhantomManageConfigRequest(
    txn: *Transaction(pb.PhantomManageConfigRequest),
    alloc: mem.Alloc,
    fs: *FileSystem,
    assets: *const Assets,
    echo_comp: *PlayerEchoComponent,
) !void {
    var scratch_state = std.heap.ArenaAllocator.init(alloc.gpa);
    defer scratch_state.deinit();
    const scratch = scratch_state.allocator();

    const loaded = loadManageConfig(scratch, fs, echo_comp.player_id) catch |err| blk: {
        log.err("failed to load echo manage config for player {d}: {t}", .{ echo_comp.player_id, err });
        break :blk ManageLoad{ .info = .{}, .existed = false };
    };
    var info = loaded.info;
    if (!loaded.existed) {
        info = seedManageConfig(scratch, assets) catch |err| blk: {
            log.err("failed to seed echo manage config: {t}", .{err});
            break :blk .{};
        };
        saveManageConfig(fs, info, alloc.arena, echo_comp.player_id) catch |err| {
            log.err("failed to save seeded echo manage config: {t}", .{err});
        };
    }

    var auto_lock: std.ArrayList(pb.PhantomManageConfig) = .empty;
    var auto_disuse: std.ArrayList(pb.PhantomManageConfig) = .empty;
    for (info.auto_lock) |cfg| {
        try auto_lock.append(alloc.arena, try configToPb(cfg, alloc.arena));
    }
    for (info.auto_disuse) |cfg| {
        try auto_disuse.append(alloc.arena, try configToPb(cfg, alloc.arena));
    }
    txn.respond(.{
        .AutoLock = auto_lock,
        .AutoDisuse = auto_disuse,
    });
}

pub fn onPhantomSettingBatchUpdateRequest(
    txn: *Transaction(pb.PhantomSettingBatchUpdateRequest),
    alloc: mem.Alloc,
    fs: *FileSystem,
    assets: *const Assets,
    echo_comp: *PlayerEchoComponent,
) !void {
    var scratch_state = std.heap.ArenaAllocator.init(alloc.gpa);
    defer scratch_state.deinit();
    const scratch = scratch_state.allocator();

    const max_rules = maxSettingRuleCount(assets);
    const max_name_len = maxSettingNameLen(assets);
    var new_lock: std.ArrayList(EchoManageConfig.Config) = .empty;
    var new_disuse: std.ArrayList(EchoManageConfig.Config) = .empty;
    var echoed: std.ArrayList(pb.PhantomSettingInfo) = .empty;

    for (txn.message.Settings.items) |entry| {
        const setting_type = entry.SettingType orelse .AutoLock;
        const setting = entry.Setting orelse continue;
        if (!rulesValid(scratch, setting, max_rules) or setting.Name.len > max_name_len) {
            txn.respond(.{ .ErrorCode = .ErrPhantomRuleCount, .Settings = std.ArrayList(pb.PhantomSettingInfo).empty });
            return;
        }
        const cfg = try configFromPb(scratch, setting);
        switch (setting_type) {
            .AutoLock => try new_lock.append(scratch, cfg),
            .AutoDisuse => try new_disuse.append(scratch, cfg),
        }
        try echoed.append(alloc.arena, .{
            .Setting = try configToPb(cfg, alloc.arena),
            .SettingType = setting_type,
        });
    }

    // Client CoverAll replaces both type lists with exactly what was sent.
    const next = EchoManageConfig{
        .auto_lock = new_lock.items,
        .auto_disuse = new_disuse.items,
    };
    saveManageConfig(fs, next, alloc.arena, echo_comp.player_id) catch |err| {
        log_capture.err(.echo_manage, "failed to save echo manage config: {t}", .{err});
        txn.respond(.{ .ErrorCode = .InternalError, .Settings = .empty });
        return;
    };

    txn.respond(.{
        .ErrorCode = .Success,
        .Settings = echoed,
    });
}

pub fn onPhantomManageConfigUpdateRequest(
    txn: *Transaction(pb.PhantomManageConfigUpdateRequest),
    alloc: mem.Alloc,
    fs: *FileSystem,
    assets: *const Assets,
    echo_comp: *PlayerEchoComponent,
) !void {
    const setting_type = txn.message.SettingType orelse .AutoLock;
    const setting = txn.message.Setting orelse {
        txn.respond(.{ .ErrorCode = .ErrItemInvalidParams });
        return;
    };
    const max_rules = maxSettingRuleCount(assets);
    const max_name_len = maxSettingNameLen(assets);
    if (setting.PhantomRule.items.len > max_rules or setting.Name.len > max_name_len) {
        txn.respond(.{ .ErrorCode = .ErrPhantomRuleCount });
        return;
    }

    var scratch_state = std.heap.ArenaAllocator.init(alloc.gpa);
    defer scratch_state.deinit();
    const scratch = scratch_state.allocator();

    var stored = loadManageConfig(scratch, fs, echo_comp.player_id) catch blk: {
        break :blk ManageLoad{ .info = .{}, .existed = false };
    };
    if (!stored.existed) {
        stored.info = seedManageConfig(scratch, assets) catch .{};
    }

    var lock_list: std.ArrayList(EchoManageConfig.Config) = .empty;
    var disuse_list: std.ArrayList(EchoManageConfig.Config) = .empty;
    for (stored.info.auto_lock) |cfg| try lock_list.append(scratch, try copyConfig(scratch, cfg));
    for (stored.info.auto_disuse) |cfg| try disuse_list.append(scratch, try copyConfig(scratch, cfg));

    const new_cfg = try configFromPb(scratch, setting);
    const target = switch (setting_type) {
        .AutoLock => &lock_list,
        .AutoDisuse => &disuse_list,
    };
    var replaced = false;
    for (target.items) |*cfg| {
        if (cfg.Index == new_cfg.Index) {
            cfg.* = new_cfg;
            replaced = true;
            break;
        }
    }
    if (!replaced) try target.append(scratch, new_cfg);

    const next = EchoManageConfig{
        .auto_lock = lock_list.items,
        .auto_disuse = disuse_list.items,
    };
    saveManageConfig(fs, next, alloc.arena, echo_comp.player_id) catch |err| {
        log_capture.err(.echo_manage, "failed to save echo manage config: {t}", .{err});
        txn.respond(.{ .ErrorCode = .InternalError, .Setting = null });
        return;
    };

    txn.respond(.{
        .ErrorCode = .Success,
        .Setting = try configToPb(new_cfg, alloc.arena),
    });
}

fn commitFuncValues(
    txn: anytype,
    alloc: mem.Alloc,
    fs: *FileSystem,
    io: std.Io,
    echo_comp: *PlayerEchoComponent,
    desired: *const std.AutoHashMapUnmanaged(i32, i32),
) !void {
    const Change = struct { incr_id: i32, item: *EchoInfo, value: i32 };
    var changes: std.ArrayList(Change) = .empty;
    defer changes.deinit(alloc.arena);

    var it = desired.iterator();
    while (it.next()) |entry| {
        const item = echo_comp.echo_map.getPtr(entry.key_ptr.*) orelse continue;
        if (item.func_value == entry.value_ptr.*) continue;
        try changes.append(alloc.arena, .{
            .incr_id = entry.key_ptr.*,
            .item = item,
            .value = entry.value_ptr.*,
        });
    }
    if (changes.items.len == 0) return;

    var saves: std.ArrayList(FileSystem.Save) = .empty;
    try saves.ensureTotalCapacity(alloc.arena, changes.items.len);
    for (changes.items) |change| {
        var staged = change.item.*;
        staged.func_value = change.value;
        saves.appendAssumeCapacity(.{
            .path = try std.fmt.allocPrint(alloc.arena, "player/{d}/{s}/{d}", .{
                echo_comp.player_id,
                EchoInfo.data_dir,
                change.incr_id,
            }),
            .content = try file_util.serializeZon(alloc.arena, staged),
        });
    }
    try fs.writeRewards(saves.items);
    for (changes.items) |change| {
        change.item.func_value = change.value;
        try txn.conn.push(alloc.gpa, io, pb.ItemFuncValueUpdateNotify{
            .IncrId = change.incr_id,
            .FuncValue = change.value,
        });
    }
}

pub fn onPhBaPlanUsePlanRequest(
    txn: *Transaction(pb.PhBaPlanUsePlanRequest),
    alloc: mem.Alloc,
    fs: *FileSystem,
    assets: *const Assets,
    echo_comp: *PlayerEchoComponent,
) !void {
    _ = assets;
    var scratch_state = std.heap.ArenaAllocator.init(alloc.gpa);
    defer scratch_state.deinit();
    const scratch = scratch_state.allocator();

    var info = echo_plan.loadInfo(scratch, fs, echo_comp.player_id) catch |err| blk: {
        log.err("failed to load echo plan for player {d}: {t}", .{ echo_comp.player_id, err });
        break :blk EchoManagePlanInfo{};
    };
    if (info.self_plan_code.len == 0) {
        const code = echo_plan.computeCode(scratch, info.use_plan) catch |err| {
            log.err("failed to compute echo plan code: {t}", .{err});
            txn.respond(.{
                .ErrorCode = .PhBaPlanCodeCreateErr,
                .SelfPlanCode = "",
                .UsePlan = null,
                .FiveStarSwitch = false,
                .TowPlanSame = false,
            });
            return;
        };
        echo_plan.saveSharedPlan(fs, code, info.use_plan, scratch) catch |err| {
            log.err("failed to save shared echo plan {s}: {t}", .{ code, err });
            txn.respond(.{
                .ErrorCode = .PhBaPlanUploadErr,
                .SelfPlanCode = "",
                .UsePlan = null,
                .FiveStarSwitch = false,
                .TowPlanSame = false,
            });
            return;
        };
        info.self_plan_code = code;
        info.self_plan = info.use_plan;
        echo_plan.saveInfo(fs, echo_comp.player_id, info, scratch) catch |err| {
            log.err("failed to save echo plan info: {t}", .{err});
            txn.respond(.{
                .ErrorCode = .PhBaPlanUploadErr,
                .SelfPlanCode = "",
                .UsePlan = null,
                .FiveStarSwitch = false,
                .TowPlanSame = false,
            });
            return;
        };
    }

    txn.respond(.{
        .ErrorCode = .Success,
        .SelfPlanCode = try alloc.arena.dupe(u8, info.self_plan_code),
        .UsePlan = try echo_plan.planToPb(alloc, info.use_plan),
        .FiveStarSwitch = info.five_star_switch,
        .TowPlanSame = echo_plan.planEql(info.use_plan, info.self_plan),
    });
}

pub fn onPhBaPlanSaveUsePlanRequest(
    txn: *Transaction(pb.PhBaPlanSaveUsePlanRequest),
    alloc: mem.Alloc,
    fs: *FileSystem,
    assets: *const Assets,
    echo_comp: *PlayerEchoComponent,
) !void {
    var scratch_state = std.heap.ArenaAllocator.init(alloc.gpa);
    defer scratch_state.deinit();
    const scratch = scratch_state.allocator();

    const incoming = echo_plan.planFromPb(scratch, txn.message.UsePlan) catch |err| {
        log.err("failed to parse echo plan from request: {t}", .{err});
        txn.respond(.{ .ErrorCode = .PhBaPlanErr, .SelfPlanCode = "", .TowPlanSame = false });
        return;
    };
    if (echo_plan.validatePlan(incoming, planLimits(assets))) |code| {
        txn.respond(.{ .ErrorCode = code, .SelfPlanCode = "", .TowPlanSame = false });
        return;
    }

    const code = echo_plan.computeCode(scratch, incoming) catch |err| {
        log.err("failed to compute echo plan code: {t}", .{err});
        txn.respond(.{ .ErrorCode = .PhBaPlanCodeCreateErr, .SelfPlanCode = "", .TowPlanSame = false });
        return;
    };
    echo_plan.saveSharedPlan(fs, code, incoming, scratch) catch |err| {
        log.err("failed to save shared echo plan {s}: {t}", .{ code, err });
        txn.respond(.{ .ErrorCode = .PhBaPlanUploadErr, .SelfPlanCode = "", .TowPlanSame = false });
        return;
    };

    var info = echo_plan.loadInfo(scratch, fs, echo_comp.player_id) catch EchoManagePlanInfo{};
    info.use_plan = incoming;
    info.self_plan = incoming;
    info.self_plan_code = code;
    echo_plan.saveInfo(fs, echo_comp.player_id, info, scratch) catch |err| {
        log.err("failed to save echo plan info: {t}", .{err});
        txn.respond(.{ .ErrorCode = .PhBaPlanUploadErr, .SelfPlanCode = "", .TowPlanSame = false });
        return;
    };

    txn.respond(.{
        .ErrorCode = .Success,
        .SelfPlanCode = try alloc.arena.dupe(u8, code),
        .TowPlanSame = true,
    });
}

pub fn onPhBaPlanFindPlanRequest(
    txn: *Transaction(pb.PhBaPlanFindPlanRequest),
    alloc: mem.Alloc,
    fs: *FileSystem,
    assets: *const Assets,
    echo_comp: *PlayerEchoComponent,
) !void {
    var scratch_state = std.heap.ArenaAllocator.init(alloc.gpa);
    defer scratch_state.deinit();
    const scratch = scratch_state.allocator();

    const found = echo_plan.loadSharedPlan(
        scratch,
        fs,
        txn.message.TargetCode,
        codeMinLen(assets),
        codeMaxLen(assets),
    ) catch |err| blk: {
        log.warn("failed to load shared echo plan '{s}': {t}", .{ txn.message.TargetCode, err });
        break :blk null;
    } orelse {
        txn.respond(.{
            .ErrorCode = .PhBaPlanRemotePlanNotExist,
            .Plan = null,
            .TowPlanSame = false,
        });
        return;
    };

    const info = echo_plan.loadInfo(scratch, fs, echo_comp.player_id) catch EchoManagePlanInfo{};
    txn.respond(.{
        .ErrorCode = .Success,
        .Plan = try echo_plan.planToPb(alloc, found),
        .TowPlanSame = echo_plan.planEql(found, info.use_plan),
    });
}

pub fn onPhBaPlanSetPlanStatusRequest(
    txn: *Transaction(pb.PhBaPlanSetPlanStatusRequest),
    alloc: mem.Alloc,
    fs: *FileSystem,
    assets: *const Assets,
    echo_comp: *PlayerEchoComponent,
) !void {
    var scratch_state = std.heap.ArenaAllocator.init(alloc.gpa);
    defer scratch_state.deinit();
    const scratch = scratch_state.allocator();

    var info = echo_plan.loadInfo(scratch, fs, echo_comp.player_id) catch EchoManagePlanInfo{};
    const limits = planLimits(assets);
    for (txn.message.SetInfo.items) |entry| {
        if (entry.Suit <= 0) continue;
        var exists = false;
        for (info.use_plan.suits) |suit| {
            if (suit.suit_id == entry.Suit) {
                exists = true;
                break;
            }
        }
        if (!exists and @as(i64, @intCast(info.use_plan.suits.len)) >= @as(i64, limits.max_suits)) {
            txn.respond(.{ .ErrorCode = .PhBaPlanSuitCountErr, .TowPlanSame = false });
            return;
        }
        _ = try echo_plan.setSuitOpen(scratch, &info.use_plan, entry.Suit, entry.Open);
    }
    echo_plan.saveInfo(fs, echo_comp.player_id, info, scratch) catch |err| {
        log.err("failed to save echo plan info: {t}", .{err});
        txn.respond(.{ .ErrorCode = .PhBaPlanErr, .TowPlanSame = false });
        return;
    };
    txn.respond(.{
        .ErrorCode = .Success,
        .TowPlanSame = echo_plan.planEql(info.use_plan, info.self_plan),
    });
}

pub fn onPhBaPlanUpdatePlanRequest(
    txn: *Transaction(pb.PhBaPlanUpdatePlanRequest),
    alloc: mem.Alloc,
    fs: *FileSystem,
    assets: *const Assets,
    echo_comp: *PlayerEchoComponent,
) !void {
    _ = assets;
    var scratch_state = std.heap.ArenaAllocator.init(alloc.gpa);
    defer scratch_state.deinit();
    const scratch = scratch_state.allocator();

    var info = echo_plan.loadInfo(scratch, fs, echo_comp.player_id) catch EchoManagePlanInfo{};
    const code = echo_plan.computeCode(scratch, info.use_plan) catch |err| {
        log.err("failed to compute echo plan code: {t}", .{err});
        txn.respond(.{ .ErrorCode = .PhBaPlanCodeCreateErr, .SelfPlanCode = "" });
        return;
    };
    echo_plan.saveSharedPlan(fs, code, info.use_plan, scratch) catch |err| {
        log.err("failed to save shared echo plan {s}: {t}", .{ code, err });
        txn.respond(.{ .ErrorCode = .PhBaPlanUploadErr, .SelfPlanCode = "" });
        return;
    };
    info.self_plan = info.use_plan;
    info.self_plan_code = code;
    echo_plan.saveInfo(fs, echo_comp.player_id, info, scratch) catch |err| {
        log.err("failed to save echo plan info: {t}", .{err});
        txn.respond(.{ .ErrorCode = .PhBaPlanUploadErr, .SelfPlanCode = "" });
        return;
    };
    txn.respond(.{
        .ErrorCode = .Success,
        .SelfPlanCode = try alloc.arena.dupe(u8, code),
    });
}

pub fn onPhBaPlanSetFiveStarSwitchRequest(
    txn: *Transaction(pb.PhBaPlanSetFiveStarSwitchRequest),
    alloc: mem.Alloc,
    fs: *FileSystem,
    assets: *const Assets,
    echo_comp: *PlayerEchoComponent,
) !void {
    _ = assets;
    var scratch_state = std.heap.ArenaAllocator.init(alloc.gpa);
    defer scratch_state.deinit();
    const scratch = scratch_state.allocator();

    var info = echo_plan.loadInfo(scratch, fs, echo_comp.player_id) catch EchoManagePlanInfo{};
    info.five_star_switch = txn.message.Open;
    echo_plan.saveInfo(fs, echo_comp.player_id, info, scratch) catch |err| {
        log.err("failed to save echo plan info: {t}", .{err});
        txn.respond(.{ .ErrorCode = .PhBaPlanErr });
        return;
    };
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn onPhBaPlanBatchOperRequest(
    txn: *Transaction(pb.PhBaPlanBatchOperRequest),
    alloc: mem.Alloc,
    fs: *FileSystem,
    io: std.Io,
    echo_comp: *PlayerEchoComponent,
) !void {
    if (txn.message.BatchOper.items.len > 2) {
        txn.respond(.{ .errCode = .ErrPhantomBathchOperCount });
        return;
    }
    if (txn.message.BatchOper.items.len == 0) {
        txn.respond(.{ .errCode = .Success });
        return;
    }

    for (txn.message.BatchOper.items) |oper| {
        const op = oper.Oper orelse {
            txn.respond(.{ .errCode = .PhBaPlanBatchOperEnumErr });
            return;
        };
        if (op != .Locked and op != .Disuse and op != .Reset) {
            txn.respond(.{ .errCode = .PhBaPlanBatchOperEnumErr });
            return;
        }
        for (oper.IncrId.items) |incr_id| {
            if (echo_comp.echo_map.get(incr_id) == null) {
                txn.respond(.{ .errCode = .ErrPhantomItemNotExist });
                return;
            }
        }
    }

    var desired: std.AutoHashMapUnmanaged(i32, i32) = .empty;
    defer desired.deinit(alloc.gpa);
    for (txn.message.BatchOper.items) |oper| {
        const op = oper.Oper orelse continue;
        const new_value: i32 = switch (op) {
            .Locked => 1,
            .Disuse => 2,
            .Reset => 0,
        };
        for (oper.IncrId.items) |incr_id| {
            try desired.put(alloc.gpa, incr_id, new_value);
        }
    }
    commitFuncValues(txn, alloc, fs, io, echo_comp, &desired) catch |err| {
        log_capture.err(.echo_manage, "failed to commit echo func value batch: {t}", .{err});
        txn.respond(.{ .errCode = .InternalError });
        return;
    };
    txn.respond(.{ .errCode = .Success });
}
