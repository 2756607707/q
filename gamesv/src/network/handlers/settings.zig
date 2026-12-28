const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const mem = @import("../../mem.zig");
const PlayerSettingsComponent = @import("../../logic/component/player/PlayerSettingsComponent.zig");
const PlayerSettingsInfo = @import("../../fs/PlayerSettingsInfo.zig");
const Transaction = @import("../handlers.zig").Transaction;
const Connection = @import("../Connection.zig");

const FileSystem = common.FileSystem;
const log = std.log.scoped(.settings);

pub fn onLanguageSettingUpdateRequest(
    txn: *Transaction(pb.LanguageSettingUpdateRequest),
    settings_comp: *PlayerSettingsComponent,
    fs: *FileSystem,
    alloc: mem.Alloc,
) !void {
    var next = settings_comp.info;
    next.language = txn.message.Language;
    settings_comp.applyInfo(fs, alloc.gpa, alloc.arena, next) catch |err| {
        log.err("failed to save language setting for {d}: {t}", .{ settings_comp.player_id, err });
    };
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn onInputSettingRequest(
    txn: *Transaction(pb.InputSettingRequest),
    settings_comp: *PlayerSettingsComponent,
    alloc: mem.Alloc,
    conn: *Connection,
    io: std.Io,
) !void {
    // Always answer with the InputSettingData field present (even with an
    // empty device list): the client only uploads its local key bindings when
    // the field exists and the device list is empty (new/first-time player).
    txn.respond(.{
        .InputSettingData = try inputToPb(alloc.arena, settings_comp.info.input),
    });
    if (settings_comp.info.mobile_buttons.len != 0) {
        conn.push(alloc.gpa, io, pb.SettingNotify{
            .MobileButtonSettings = try mobileButtonsToPb(alloc.arena, settings_comp.info.mobile_buttons),
        }) catch |err| {
            log.err("failed to push mobile button settings for {d}: {t}", .{ settings_comp.player_id, err });
        };
    }
}

pub fn onMobileButtonSettingUpdateRequest(
    txn: *Transaction(pb.MobileButtonSettingUpdateRequest),
    settings_comp: *PlayerSettingsComponent,
    fs: *FileSystem,
    alloc: mem.Alloc,
    conn: *Connection,
    io: std.Io,
) !void {
    var scratch_state = std.heap.ArenaAllocator.init(alloc.gpa);
    defer scratch_state.deinit();
    const scratch = scratch_state.allocator();

    const buttons = try scratch.alloc(PlayerSettingsInfo.MobileButtonSetting, txn.message.Settings.items.len);
    for (txn.message.Settings.items, 0..) |src, i| {
        buttons[i] = .{
            .Id = src.Id,
            .Size = src.Size,
            .Transparency = src.Transparency,
            .ScreenX = src.ScreenX,
            .ScreenY = src.ScreenY,
            .ButtonLevel = src.ButtonLevel,
            .PanelLevel = src.PanelLevel,
        };
    }

    var next = settings_comp.info;
    next.mobile_buttons = buttons;
    settings_comp.applyInfo(fs, alloc.gpa, alloc.arena, next) catch |err| {
        log.err("failed to save mobile button settings for {d}: {t}", .{ settings_comp.player_id, err });
    };

    txn.respond(.{ .ErrorCode = .Success });
    conn.push(alloc.gpa, io, pb.SettingNotify{
        .MobileButtonSettings = try mobileButtonsToPb(alloc.arena, settings_comp.info.mobile_buttons),
    }) catch |err| {
        log.err("failed to push mobile button settings for {d}: {t}", .{ settings_comp.player_id, err });
    };
}

fn mobileButtonsToPb(
    arena: std.mem.Allocator,
    src: []const PlayerSettingsInfo.MobileButtonSetting,
) !std.ArrayList(pb.MobileButtonSetting) {
    var out: std.ArrayList(pb.MobileButtonSetting) = .empty;
    try out.ensureTotalCapacity(arena, src.len);
    for (src) |item| {
        out.appendAssumeCapacity(.{
            .Id = item.Id,
            .Size = item.Size,
            .Transparency = item.Transparency,
            .ScreenX = item.ScreenX,
            .ScreenY = item.ScreenY,
            .ButtonLevel = item.ButtonLevel,
            .PanelLevel = item.PanelLevel,
        });
    }
    return out;
}

pub fn onInputSettingUpdateRequest(
    txn: *Transaction(pb.InputSettingUpdateRequest),
    settings_comp: *PlayerSettingsComponent,
    fs: *FileSystem,
    alloc: mem.Alloc,
) !void {
    const data = txn.message.InputSettingData orelse {
        txn.respond(.{ .ErrorCode = .ErrInputSettingNull });
        return;
    };

    for (data.InputSettings.items) |device| {
        const device_type = @intFromEnum(device.Device orelse .Mouse);
        if (device_type != @intFromEnum(pb.InputSettingDevice.Mouse) and
            device_type != @intFromEnum(pb.InputSettingDevice.Handle))
        {
            txn.respond(.{ .ErrorCode = .ErrInputSettingDeviceType });
            return;
        }
    }

    var scratch_state = std.heap.ArenaAllocator.init(alloc.gpa);
    defer scratch_state.deinit();
    const scratch = scratch_state.allocator();

    var next = settings_comp.info;
    next.input = try inputFromPb(scratch, data);
    settings_comp.applyInfo(fs, alloc.gpa, alloc.arena, next) catch |err| {
        log.err("failed to save input setting for {d}: {t}", .{ settings_comp.player_id, err });
    };

    txn.respond(.{ .ErrorCode = .Success });
}

fn stringListToPb(arena: std.mem.Allocator, src: []const []const u8) !std.ArrayList([]const u8) {
    var out: std.ArrayList([]const u8) = .empty;
    try out.ensureTotalCapacity(arena, src.len);
    for (src) |item| out.appendAssumeCapacity(try arena.dupe(u8, item));
    return out;
}

fn inputTypeToPb(value: i32) ?pb.SettingInputType {
    return switch (value) {
        1 => .Motorcycle,
        else => null,
    };
}

fn actionToPb(arena: std.mem.Allocator, src: PlayerSettingsInfo.InputAction) !pb.InputAction {
    return .{
        .ActionName = try arena.dupe(u8, src.ActionName),
        .KeyNameList = try stringListToPb(arena, src.KeyNameList),
        .Version = src.Version,
        .InputType = inputTypeToPb(src.InputType),
    };
}

fn axisToPb(arena: std.mem.Allocator, src: PlayerSettingsInfo.InputAxis) !pb.InputAxis {
    var map: std.ArrayList(pb.MapEntry([]const u8, i32)) = .empty;
    try map.ensureTotalCapacity(arena, src.KeyScaleMap.len);
    for (src.KeyScaleMap) |entry| {
        map.appendAssumeCapacity(.{
            .key = try arena.dupe(u8, entry.key),
            .value = entry.value,
        });
    }
    return .{
        .AxisName = try arena.dupe(u8, src.AxisName),
        .KeyScaleMap = map,
        .Version = src.Version,
        .InputType = inputTypeToPb(src.InputType),
    };
}

fn combinationKeysToPb(
    arena: std.mem.Allocator,
    src: []const PlayerSettingsInfo.CombinationKey,
) !std.ArrayList(pb.CombinationKey) {
    var out: std.ArrayList(pb.CombinationKey) = .empty;
    try out.ensureTotalCapacity(arena, src.len);
    for (src) |key| {
        out.appendAssumeCapacity(.{
            .KeyNameList = try stringListToPb(arena, key.KeyNameList),
        });
    }
    return out;
}

fn combinationActionToPb(
    arena: std.mem.Allocator,
    src: PlayerSettingsInfo.CombinationAction,
) !pb.CombinationAction {
    return .{
        .ActionName = try arena.dupe(u8, src.ActionName),
        .CombinationKeyList = try combinationKeysToPb(arena, src.CombinationKeyList),
        .Version = src.Version,
        .InputType = inputTypeToPb(src.InputType),
    };
}

fn combinationAxisToPb(
    arena: std.mem.Allocator,
    src: PlayerSettingsInfo.CombinationAxis,
) !pb.CombinationAxis {
    return .{
        .AxisName = try arena.dupe(u8, src.AxisName),
        .CombinationKeyList = try combinationKeysToPb(arena, src.CombinationKeyList),
        .Version = src.Version,
        .InputType = inputTypeToPb(src.InputType),
    };
}

fn deviceToPb(arena: std.mem.Allocator, src: PlayerSettingsInfo.DeviceInputSetting) !pb.DeviceInputSetting {
    var actions: std.ArrayList(pb.InputAction) = .empty;
    try actions.ensureTotalCapacity(arena, src.InputAction.len);
    for (src.InputAction) |item| actions.appendAssumeCapacity(try actionToPb(arena, item));

    var axes: std.ArrayList(pb.InputAxis) = .empty;
    try axes.ensureTotalCapacity(arena, src.InputAxis.len);
    for (src.InputAxis) |item| axes.appendAssumeCapacity(try axisToPb(arena, item));

    var combination_actions: std.ArrayList(pb.CombinationAction) = .empty;
    try combination_actions.ensureTotalCapacity(arena, src.InputCombinationAction.len);
    for (src.InputCombinationAction) |item| {
        combination_actions.appendAssumeCapacity(try combinationActionToPb(arena, item));
    }

    var combination_axes: std.ArrayList(pb.CombinationAxis) = .empty;
    try combination_axes.ensureTotalCapacity(arena, src.InputCombinationAxis.len);
    for (src.InputCombinationAxis) |item| {
        combination_axes.appendAssumeCapacity(try combinationAxisToPb(arena, item));
    }

    return .{
        .Device = switch (src.Device) {
            @intFromEnum(pb.InputSettingDevice.Mouse) => .Mouse,
            @intFromEnum(pb.InputSettingDevice.Handle) => .Handle,
            else => null,
        },
        .DeviceSubType = try arena.dupe(u8, src.DeviceSubType),
        .InputAction = actions,
        .InputAxis = axes,
        .InputCombinationAction = combination_actions,
        .InputCombinationAxis = combination_axes,
    };
}

fn inputToPb(
    arena: std.mem.Allocator,
    src: PlayerSettingsInfo.InputSettingData,
) !pb.InputSettingData {
    var devices: std.ArrayList(pb.DeviceInputSetting) = .empty;
    try devices.ensureTotalCapacity(arena, src.InputSettings.len);
    for (src.InputSettings) |device| devices.appendAssumeCapacity(try deviceToPb(arena, device));
    return .{ .InputSettings = devices };
}

fn actionFromPb(arena: std.mem.Allocator, src: pb.InputAction) !PlayerSettingsInfo.InputAction {
    const keys = try arena.alloc([]const u8, src.KeyNameList.items.len);
    for (src.KeyNameList.items, 0..) |key, i| keys[i] = try arena.dupe(u8, key);
    return .{
        .ActionName = try arena.dupe(u8, src.ActionName),
        .KeyNameList = keys,
        .Version = src.Version,
        .InputType = if (src.InputType) |value| @intFromEnum(value) else 0,
    };
}

fn axisFromPb(arena: std.mem.Allocator, src: pb.InputAxis) !PlayerSettingsInfo.InputAxis {
    const map = try arena.alloc(PlayerSettingsInfo.KeyScaleEntry, src.KeyScaleMap.items.len);
    for (src.KeyScaleMap.items, 0..) |entry, i| {
        map[i] = .{
            .key = try arena.dupe(u8, entry.key),
            .value = entry.value,
        };
    }
    return .{
        .AxisName = try arena.dupe(u8, src.AxisName),
        .KeyScaleMap = map,
        .Version = src.Version,
        .InputType = if (src.InputType) |value| @intFromEnum(value) else 0,
    };
}

fn combinationKeysFromPb(
    arena: std.mem.Allocator,
    src: []const pb.CombinationKey,
) ![]PlayerSettingsInfo.CombinationKey {
    const out = try arena.alloc(PlayerSettingsInfo.CombinationKey, src.len);
    for (src, 0..) |key, i| {
        const names = try arena.alloc([]const u8, key.KeyNameList.items.len);
        for (key.KeyNameList.items, 0..) |name, j| names[j] = try arena.dupe(u8, name);
        out[i] = .{ .KeyNameList = names };
    }
    return out;
}

fn combinationActionFromPb(
    arena: std.mem.Allocator,
    src: pb.CombinationAction,
) !PlayerSettingsInfo.CombinationAction {
    return .{
        .ActionName = try arena.dupe(u8, src.ActionName),
        .CombinationKeyList = try combinationKeysFromPb(arena, src.CombinationKeyList.items),
        .Version = src.Version,
        .InputType = if (src.InputType) |value| @intFromEnum(value) else 0,
    };
}

fn combinationAxisFromPb(
    arena: std.mem.Allocator,
    src: pb.CombinationAxis,
) !PlayerSettingsInfo.CombinationAxis {
    return .{
        .AxisName = try arena.dupe(u8, src.AxisName),
        .CombinationKeyList = try combinationKeysFromPb(arena, src.CombinationKeyList.items),
        .Version = src.Version,
        .InputType = if (src.InputType) |value| @intFromEnum(value) else 0,
    };
}

fn deviceFromPb(
    arena: std.mem.Allocator,
    src: pb.DeviceInputSetting,
) !PlayerSettingsInfo.DeviceInputSetting {
    const actions = try arena.alloc(PlayerSettingsInfo.InputAction, src.InputAction.items.len);
    for (src.InputAction.items, 0..) |item, i| actions[i] = try actionFromPb(arena, item);

    const axes = try arena.alloc(PlayerSettingsInfo.InputAxis, src.InputAxis.items.len);
    for (src.InputAxis.items, 0..) |item, i| axes[i] = try axisFromPb(arena, item);

    const combination_actions = try arena.alloc(
        PlayerSettingsInfo.CombinationAction,
        src.InputCombinationAction.items.len,
    );
    for (src.InputCombinationAction.items, 0..) |item, i| {
        combination_actions[i] = try combinationActionFromPb(arena, item);
    }

    const combination_axes = try arena.alloc(
        PlayerSettingsInfo.CombinationAxis,
        src.InputCombinationAxis.items.len,
    );
    for (src.InputCombinationAxis.items, 0..) |item, i| {
        combination_axes[i] = try combinationAxisFromPb(arena, item);
    }

    return .{
        .Device = @intFromEnum(src.Device orelse .Mouse),
        .DeviceSubType = try arena.dupe(u8, src.DeviceSubType),
        .InputAction = actions,
        .InputAxis = axes,
        .InputCombinationAction = combination_actions,
        .InputCombinationAxis = combination_axes,
    };
}

fn inputFromPb(
    arena: std.mem.Allocator,
    src: pb.InputSettingData,
) !PlayerSettingsInfo.InputSettingData {
    const devices = try arena.alloc(
        PlayerSettingsInfo.DeviceInputSetting,
        src.InputSettings.items.len,
    );
    for (src.InputSettings.items, 0..) |device, i| devices[i] = try deviceFromPb(arena, device);
    return .{ .InputSettings = devices };
}
