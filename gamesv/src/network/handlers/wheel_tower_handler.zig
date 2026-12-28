const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const mem = @import("../../mem.zig");
const Transaction = @import("../handlers.zig").Transaction;
const Assets = @import("../../data/Assets.zig");
const EventQueue = @import("../../logic/EventQueue.zig");
const PlayerBasicComponent = @import("../../logic/component/player/PlayerBasicComponent.zig");
const PlayerInventoryComponent = @import("../../logic/component/player/PlayerInventoryComponent.zig");
const PlayerQuestComponent = @import("../../logic/component/player/PlayerQuestComponent.zig");
const PlayerSideQuestComponent = @import("../../logic/component/player/PlayerSideQuestComponent.zig");
const PlayerEchoComponent = @import("../../logic/component/player/PlayerEchoComponent.zig");
const PlayerRoleComponent = @import("../../logic/component/player/PlayerRoleComponent.zig");
const PlayerWeaponComponent = @import("../../logic/component/player/PlayerWeaponComponent.zig");
const wheel = @import("../../logic/helpers/wheel_tower.zig");

const FileSystem = common.FileSystem;
const log = std.log.scoped(.wheel_tower);

// 26935 pav {} -> 27000 vav {13 yav[]{1 Sav=GroupId, 2 UHn=SeasonId, 3 bN_=CycleId,
//                                 4 nvs=Progress, 5 i4m=CompleteTime}}
// The client calls this from WheelTowerController.RequestMedalInfo right after a
// round settles and parses the list into its medal map (ParseMedalInfos).
pub fn onAct26935Request(
    txn: *Transaction(pb.Act26935Request),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    events: *EventQueue,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    role_comp: *PlayerRoleComponent,
    weapon_comp: *PlayerWeaponComponent,
    echo_comp: *PlayerEchoComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
) !void {
    _ = events;
    _ = inventory_comp;
    _ = role_comp;
    _ = weapon_comp;
    _ = echo_comp;
    _ = quest_comp;
    _ = side_quest_comp;

    // Mav.i4m is rendered by the client as seconds: DateFormat4String does
    // `new Date(t * TimeUtil.InverseMillisecond)` with InverseMillisecond = 1e3.
    const now_sec = (std.Io.Clock.real).now(io).toSeconds();
    const entries = wheel.buildMedalEntries(alloc.arena, assets, fs, basic_comp.player_id, now_sec) catch |err| blk: {
        log.err("failed to build wheel tower medals for player {d}: {t}", .{ basic_comp.player_id, err });
        break :blk std.ArrayList(wheel.MedalEntry).empty;
    };
    var list: std.ArrayList(pb.ActPb_Mav) = .empty;
    for (entries.items) |e| {
        list.append(alloc.arena, .{
            .Sav = e.group_id,
            .UHn = e.season_id,
            .bNc = e.cycle_id,
            .nvs = e.progress,
            .i4m = e.complete_time,
        }) catch |err| {
            log.err("failed to append wheel tower medal: {t}", .{err});
            break;
        };
    }
    txn.respond(.{ .yav = list });
}
