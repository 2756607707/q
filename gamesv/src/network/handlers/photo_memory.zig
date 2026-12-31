const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const mem = @import("../../mem.zig");
const Assets = @import("../../data/Assets.zig");
const Transaction = @import("../handlers.zig").Transaction;
const PlayerBasicComponent = @import("../../logic/component/player/PlayerBasicComponent.zig");
const PlayerQuestComponent = @import("../../logic/component/player/PlayerQuestComponent.zig");
const PlayerSideQuestComponent = @import("../../logic/component/player/PlayerSideQuestComponent.zig");
const PlayerPhotoMemoryComponent = @import("../../logic/component/player/PlayerPhotoMemoryComponent.zig");
const PhotoMemoryHelper = @import("../../logic/helpers/photo_memory.zig");

pub fn onPhotoMemoryRequest(
    txn: *Transaction(pb.PhotoMemoryRequest),
    alloc: mem.Alloc,
    assets: *const Assets,
    basic_comp: *const PlayerBasicComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest: *const PlayerSideQuestComponent,
    photo_comp: *const PlayerPhotoMemoryComponent,
) !void {
    txn.respond(.{
        .Item = try PhotoMemoryHelper.buildItems(
            alloc.arena,
            assets,
            basic_comp,
            quest_comp,
            side_quest,
            photo_comp.info,
        ),
    });
}
