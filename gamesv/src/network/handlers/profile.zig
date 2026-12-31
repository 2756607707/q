const std = @import("std");
const common = @import("common");
const Io = std.Io;
const pb = @import("proto").pb;
const Transaction = @import("../handlers.zig").Transaction;
const mem = @import("../../mem.zig");
const file_util = @import("../../fs/file_util.zig");
const Assets = @import("../../data/Assets.zig");
const PlayerBasicComponent = @import("../../logic/component/player/PlayerBasicComponent.zig");
const PlayerRoleComponent = @import("../../logic/component/player/PlayerRoleComponent.zig");
const FileSystem = common.FileSystem;

pub fn onPlayerHeadDataRequest(txn: *Transaction(pb.PlayerHeadDataRequest), assets: *const Assets, alloc: mem.Alloc) !void {
    var ids: std.ArrayList(i32) = .empty;
    try ids.ensureTotalCapacity(alloc.arena, assets.tables.player_head_re.items.len);

    for (assets.tables.player_head_re.items) |head| {
        ids.appendAssumeCapacity(head.Id);
    }

    txn.respond(.{
        .PlayerHeadDataIds = ids,
    });
}

pub fn onPlayerTitleDataRequest(txn: *Transaction(pb.PlayerTitleDataRequest), assets: *const Assets, alloc: mem.Alloc) !void {
    var title_data: std.ArrayList(pb.PlayerTitleData) = .empty;
    try title_data.ensureTotalCapacity(alloc.arena, assets.tables.player_title.items.len);

    for (assets.tables.player_title.items) |title| {
        title_data.appendAssumeCapacity(.{
            .PlayerTitleId = title.Id,
            .IsUnlock = true,
            .StarLevel = 1,
        });
    }

    txn.respond(.{
        .PlayerTitleData = title_data,
        .ErrorCode = .Success,
    });
}

pub fn onRoleShowListUpdateRequest(
    txn: *Transaction(pb.RoleShowListUpdateRequest),
    fs: *FileSystem,
    alloc: mem.Alloc,
    basic_comp: *PlayerBasicComponent,
    role_comp: *const PlayerRoleComponent,
) !void {
    var selected: [3]i32 = undefined;
    if (txn.message.RoleList.items.len > selected.len)
        return txn.respond(.{ .ErrorCode = .RoleShowListMaxCount });

    var count: usize = 0;
    for (txn.message.RoleList.items) |role_id| {
        if (!role_comp.role_map.contains(role_id)) continue;
        if (std.mem.indexOfScalar(i32, selected[0..count], role_id) != null) continue;
        selected[count] = role_id;
        count += 1;
    }

    const owned = try alloc.gpa.dupe(i32, selected[0..count]);
    errdefer alloc.gpa.free(owned);
    var next = basic_comp.*;
    next.info.role_show_list = owned;
    try saveBasicInfo(fs, alloc.arena, &next);
    alloc.gpa.free(basic_comp.info.role_show_list);
    basic_comp.info.role_show_list = owned;

    txn.respond(.{ .ErrorCode = .Success });
}

pub fn onChangeCardRequest(
    txn: *Transaction(pb.ChangeCardRequest),
    fs: *FileSystem,
    alloc: mem.Alloc,
    assets: *const Assets,
    basic_comp: *PlayerBasicComponent,
) !void {
    if (assets.tables.background_card.getDataById(txn.message.CardId) != null) {
        basic_comp.info.cur_card_id = txn.message.CardId;
        try saveBasicInfo(fs, alloc.arena, basic_comp);
    }

    txn.respond(.{ .ErrorCode = .Success });
}

pub fn onReadCardRequest(txn: *Transaction(pb.ReadCardRequest)) !void {
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn onChangePlayerTitleRequest(
    txn: *Transaction(pb.ChangePlayerTitleRequest),
    fs: *FileSystem,
    alloc: mem.Alloc,
    assets: *const Assets,
    basic_comp: *PlayerBasicComponent,
    io: std.Io,
) !void {
    if (txn.message.PlayerTitleId == 0 or assets.tables.player_title.getDataById(txn.message.PlayerTitleId) != null) {
        basic_comp.info.cur_player_title_id = txn.message.PlayerTitleId;
        try saveBasicInfo(fs, alloc.arena, basic_comp);
        try txn.conn.push(alloc.gpa, io, pb.DressPlayerTitleUpdateNotify{
            .PlayerTitleId = txn.message.PlayerTitleId,
            .PlayerTitleExtraParam = if (txn.message.PlayerTitleId == 0) 0 else 1,
        });
    }

    txn.respond(.{ .ErrorCode = .Success });
}

pub fn onModifyNameRequest(
    txn: *Transaction(pb.ModifyNameRequest),
    io: Io,
    fs: *FileSystem,
    alloc: mem.Alloc,
    basic_comp: *PlayerBasicComponent,
) !void {
    if (txn.message.Name.len == 0 or txn.message.Name.len > 64) {
        txn.respond(.{
            .Name = basic_comp.info.attributes.name,
            .ErrorCode = .ErrRoleInvalidNameLength,
            .LastModifyNameTime = basic_comp.info.last_modify_name_time,
            .ModifyNameTime = "",
        });
        return;
    }
    const last_modify_name_time = adjustedModifyNameTime(io);
    const name = try alloc.gpa.dupe(u8, txn.message.Name);
    var next_info = basic_comp.info;
    next_info.attributes.name = name;
    next_info.last_modify_name_time = last_modify_name_time;
    const path = try std.fmt.allocPrint(alloc.arena, "player/{}/basic_info", .{basic_comp.player_id});
    const serialized = file_util.serializeZon(alloc.arena, next_info) catch |err| {
        alloc.gpa.free(name);
        return err;
    };
    fs.writeFile(path, serialized) catch |err| {
        alloc.gpa.free(name);
        return err;
    };

    if (basic_comp.info.attributes.name.len != 0) alloc.gpa.free(basic_comp.info.attributes.name);
    basic_comp.info.attributes.name = name;
    basic_comp.info.last_modify_name_time = last_modify_name_time;

    try txn.conn.push(alloc.gpa, io, pb.PlayerNameUpdateNotify{
        .Name = basic_comp.info.attributes.name,
        .LastModifyNameTime = last_modify_name_time,
    });

    txn.respond(.{
        .Name = basic_comp.info.attributes.name,
        .ErrorCode = .Success,
        .LastModifyNameTime = last_modify_name_time,
        .ModifyNameTime = "",
    });
}

pub fn onChangeHeadPhotoRequest(
    txn: *Transaction(pb.ChangeHeadPhotoRequest),
    fs: *FileSystem,
    alloc: mem.Alloc,
    assets: *const Assets,
    basic_comp: *PlayerBasicComponent,
) !void {
    if (assets.tables.player_head_re.getDataById(txn.message.HeadPhotoId) != null) {
        basic_comp.info.attributes.head_photo = txn.message.HeadPhotoId;
        try saveBasicInfo(fs, alloc.arena, basic_comp);
    }

    txn.respond(.{
        .HeadPhotoId = basic_comp.info.attributes.head_photo,
        .ErrorCode = .Success,
    });
}

pub fn onModifySignatureRequest(
    txn: *Transaction(pb.ModifySignatureRequest),
    fs: *FileSystem,
    alloc: mem.Alloc,
    basic_comp: *PlayerBasicComponent,
) !void {
    if (txn.message.Signature.len > 256) {
        txn.respond(.{
            .Signature = basic_comp.info.attributes.sign,
            .ErrorCode = .RequestParamError,
        });
        return;
    }
    if (!std.mem.eql(u8, basic_comp.info.attributes.sign, txn.message.Signature)) {
        const signature = try alloc.gpa.dupe(u8, txn.message.Signature);
        var next_info = basic_comp.info;
        next_info.attributes.sign = signature;
        const path = try std.fmt.allocPrint(alloc.arena, "player/{}/basic_info", .{basic_comp.player_id});
        const serialized = file_util.serializeZon(alloc.arena, next_info) catch |err| {
            alloc.gpa.free(signature);
            return err;
        };
        fs.writeFile(path, serialized) catch |err| {
            alloc.gpa.free(signature);
            return err;
        };
        if (basic_comp.info.attributes.sign.len != 0) alloc.gpa.free(basic_comp.info.attributes.sign);
        basic_comp.info.attributes.sign = signature;
    }
    txn.respond(.{
        .Signature = basic_comp.info.attributes.sign,
        .ErrorCode = .Success,
    });
}

pub fn onBirthdayInitRequest(
    txn: *Transaction(pb.BirthdayInitRequest),
    fs: *FileSystem,
    alloc: mem.Alloc,
    basic_comp: *PlayerBasicComponent,
    io: std.Io,
) !void {
    if (txn.message.Birthday > 0) {
        basic_comp.info.birthday = txn.message.Birthday;
        basic_comp.info.display_birthday = true;
        try saveBasicInfo(fs, alloc.arena, basic_comp);
        try txn.conn.push(alloc.gpa, io, pb.BirthdayInfoUpdateNotify{
            .BirthDayReset = true,
            .RecentRewardTime = @divTrunc(basic_comp.info.birthday, 10000),
        });
    }

    txn.respond(.{ .ErrorCode = .Success });
}

pub fn onBirthdayShowSetRequest(
    txn: *Transaction(pb.BirthdayShowSetRequest),
    fs: *FileSystem,
    alloc: mem.Alloc,
    basic_comp: *PlayerBasicComponent,
) !void {
    basic_comp.info.display_birthday = txn.message.DisPlay;
    try saveBasicInfo(fs, alloc.arena, basic_comp);

    txn.respond(.{ .ErrorCode = .Success });
}

fn saveBasicInfo(fs: *FileSystem, arena: std.mem.Allocator, basic_comp: *const PlayerBasicComponent) !void {
    const path = try std.fmt.allocPrint(arena, "player/{}/basic_info", .{basic_comp.player_id});
    const serialized = try file_util.serializeZon(arena, basic_comp.info);
    try fs.writeFile(path, serialized);
}

fn adjustedModifyNameTime(io: Io) i64 {
    const client_name_modify_cd = 72 * 60 * 60;
    const testing_name_modify_cd = 5;
    const realtime_clock: Io.Clock = .real;
    const now = realtime_clock.now(io).toSeconds();
    return @max(0, now - client_name_modify_cd + testing_name_modify_cd);
}

test "profile rejects oversized lists and preserves previous display on failed save" {
    const gpa = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const alloc: mem.Alloc = .{ .gpa = gpa, .arena = arena.allocator() };
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var fs = try FileSystem.init(gpa, std.testing.io, ".zig-cache/tmp/" ++ tmp.sub_path);
    defer fs.deinit();
    var roles: PlayerRoleComponent = .{ .player_id = 7, .role_map = .empty, .equipment_map = .empty, .develop_info = .{} };
    defer roles.role_map.deinit(gpa);
    try roles.role_map.put(gpa, 1502, .{});
    var basic: PlayerBasicComponent = .{ .player_id = 7, .info = .default };
    defer gpa.free(basic.info.role_show_list);
    basic.info.role_show_list = try gpa.dupe(i32, &.{1502});
    var txn: Transaction(pb.RoleShowListUpdateRequest) = .{ .conn = undefined, .message = .{}, .response = null };
    try txn.message.RoleList.appendSlice(alloc.arena, &.{ 1502, 1502, 9999, 1502 });
    try onRoleShowListUpdateRequest(&txn, &fs, alloc, &basic, &roles);
    try std.testing.expect(txn.response.?.ErrorCode == .RoleShowListMaxCount);
    txn.response = null;
    txn.message.RoleList.items.len = 3;
    try onRoleShowListUpdateRequest(&txn, &fs, alloc, &basic, &roles);
    try std.testing.expectEqualSlices(i32, &.{1502}, basic.info.role_show_list);
    try fs.root_dir.rename("player/7/basic_info", fs.root_dir, "old", std.testing.io);
    try fs.root_dir.createDirPath(std.testing.io, "player/7/basic_info");
    txn.response = null;
    txn.message.RoleList.clearRetainingCapacity();
    if (onRoleShowListUpdateRequest(&txn, &fs, alloc, &basic, &roles)) |_| return error.ExpectedFailure else |_| {}
    try std.testing.expectEqualSlices(i32, &.{1502}, basic.info.role_show_list);
}
