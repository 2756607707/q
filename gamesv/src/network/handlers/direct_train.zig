const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const Transaction = @import("../handlers.zig").Transaction;
const mem = @import("../../mem.zig");
const Assets = @import("../../data/Assets.zig");
const activity = @import("activity.zig");
const PlayerBasicComponent = @import("../../logic/component/player/PlayerBasicComponent.zig");
const PlayerInventoryComponent = @import("../../logic/component/player/PlayerInventoryComponent.zig");
const PlayerQuestComponent = @import("../../logic/component/player/PlayerQuestComponent.zig");
const PlayerSideQuestComponent = @import("../../logic/component/player/PlayerSideQuestComponent.zig");
const PlayerEchoComponent = @import("../../logic/component/player/PlayerEchoComponent.zig");
const PlayerShopComponent = @import("../../logic/component/player/PlayerShopComponent.zig");
const PlayerDungeonComponent = @import("../../logic/component/player/PlayerDungeonComponent.zig");
const PlayerSignComponent = @import("../../logic/component/player/PlayerSignComponent.zig");
const PlayerFightPhotoComponent = @import("../../logic/component/player/PlayerFightPhotoComponent.zig");
const PlayerBabelTowerComponent = @import("../../logic/component/player/PlayerBabelTowerComponent.zig");
const PlayerActivityExtraComponent = @import("../../logic/component/player/PlayerActivityExtraComponent.zig");
const PlayerResetComponent = @import("../../logic/component/player/PlayerResetComponent.zig");
const PlayerLivenessComponent = @import("../../logic/component/player/PlayerLivenessComponent.zig");

const FileSystem = common.FileSystem;

pub fn onDirectTrainGetPlayerIdRequest(
    txn: *Transaction(pb.DirectTrainInfoRequest),
    assets: *const Assets,
    alloc: mem.Alloc,
    fs: *FileSystem,
    basic_comp: *const PlayerBasicComponent,
    inventory_comp: *const PlayerInventoryComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
    echo_comp: *const PlayerEchoComponent,
    shop_comp: *const PlayerShopComponent,
    dungeon_comp: *const PlayerDungeonComponent,
    io: std.Io,
    sign_comp: *PlayerSignComponent,
    fight_photo_comp: *const PlayerFightPhotoComponent,
    babel_comp: *const PlayerBabelTowerComponent,
    activity_extra: *const PlayerActivityExtraComponent,
    reset_comp: *const PlayerResetComponent,
    liveness_comp: *const PlayerLivenessComponent,
) !void {
    const now = std.Io.Clock.real.now(io).toSeconds();
    const env: activity.ActivityEnv = .{
        .assets = assets,
        .fs = fs,
        .alloc = alloc,
        .basic_comp = basic_comp,
        .inventory_comp = inventory_comp,
        .quest_comp = quest_comp,
        .side_quest_comp = side_quest_comp,
        .echo_comp = echo_comp,
        .shop_comp = shop_comp,
        .dungeon_comp = dungeon_comp,
        .sign_comp = sign_comp,
        .fight_photo_comp = fight_photo_comp,
        .babel_comp = babel_comp,
        .activity_extra = activity_extra,
        .reset_comp = reset_comp,
        .liveness_comp = liveness_comp,
        .now = now,
    };

    var main_activity: ?pb.ActivityData = null;
    var sub_activities: std.ArrayList(pb.ActivityData) = .empty;
    if (assets.tables.direct_train_main.items.len > 0) {
        const main = assets.tables.direct_train_main.items[0];
        if (assets.tables.activity.getDataById(main.ActivityId)) |cfg| {
            main_activity = activity.buildActivityDataForConfig(env, &cfg);
        }
        for (main.SubActivityIds) |sub_id| {
            const cfg = assets.tables.activity.getDataById(sub_id) orelse continue;
            try sub_activities.append(alloc.arena, activity.buildActivityDataForConfig(env, &cfg));
        }
    }

    txn.respond(.{
        .MainActivity = main_activity,
        .Activitys = sub_activities,
    });
}
