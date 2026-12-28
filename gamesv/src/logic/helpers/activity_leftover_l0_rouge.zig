const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const Assets = @import("../../data/Assets.zig");
const FileSystem = common.FileSystem;
const simple_activity2 = @import("simple_activity2.zig");

const DataField = @FieldType(pb.ActivityData, "Data");

// State groups 4300-4399 (Ciaccona / DreamLink RogueWhiteCat).

// =====================================================================
// RogueActivity (Type 6) - season banner from RogueSeason; the client only
// reads SeasonData, no dedicated request protocol.
// =====================================================================

pub fn buildRougeActivity(ctx: simple_activity2.BuildContext) !pb.ActivityRogueData {
    const now = ctx.now;
    var data: pb.ActivityRogueData = .{
        .BeginOpenTime = now - 86400,
        .EndOpenTime = std.math.maxInt(i64),
    };
    for (ctx.assets.tables.rogue_season.items) |season| {
        if (season.ActivityId != ctx.activity_id) continue;
        data.RoguelikeSeason = .{
            .SeasonId = season.Id,
            .StartTime = now - 86400,
            .EndTime = std.math.maxInt(i64),
            .TokenItemCount = 0,
            .BlackFlowerUseCount = 0,
            .BlackFlowerMaxCount = 0,
            .TowerTrialBestClearCount = 0,
        };
        break;
    }
    return data;
}

pub fn build(
    ctx: simple_activity2.BuildContext,
    activity_type: pb.ActivityType,
) !?DataField {
    switch (activity_type) {
        .RougeActivity => {
            const out: DataField = .{ .ActivityRogueData = try buildRougeActivity(ctx) };
            return out;
        },
        else => return null,
    }
}
