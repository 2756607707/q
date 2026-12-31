const MechaComponent = @This();
const std = @import("std");
const pb = @import("proto").pb;

const Allocator = std.mem.Allocator;

driver: i32 = 0,
suit: MechaSuit,

pub const MechaPartPaint = struct {
    pub const default: @This() = .{};
    MechaPaint: ?union(enum) {
        Dye: ?MechaDyePaint,
        Chroma: ?MechaChromaPaint,
    } = null,
    PartId: i32 = 0,
};

pub const MechaDyePaint = struct {
    pub const default: @This() = .{};
    ZoneColors: []const i32 = &.{},
};

pub const MechaChromaPaint = struct {
    pub const default: @This() = .{};
    ChromaId: i32 = 0,
};

pub const MechaSuit = struct {
    pub const default: @This() = .{};
    ModelId: i32 = 0,
    Parts: []i32 = &.{},
    PartPaints: []MechaPartPaint = &.{},
};

pub fn toProto(inst: MechaComponent, arena: Allocator) !pb.MechaComponentPb {
    var suit_pb: pb.MechaSuitPb = .{};
    suit_pb.ModelId = inst.suit.ModelId;
    try suit_pb.Parts.appendSlice(arena, inst.suit.Parts);

    for (inst.suit.PartPaints) |paint_part| {
        var pb_paint: pb.MechaPartPaintPb = .{
            .kzM = null,
            .PartId = paint_part.PartId,
        };

        if (paint_part.MechaPaint) |*paint| {
            if (paint.* == .Dye) {
                if (paint.Dye) |dye| {
                    var pb_dye: pb.MechaDyePaintPb = .{ .ZoneColors = .empty };
                    try pb_dye.ZoneColors.appendSlice(arena, dye.ZoneColors);
                    pb_paint.kzM = .{ .Dye = pb_dye };
                }
            } else if (paint.* == .Chroma) {
                if (paint.Chroma) |chroma| {
                    pb_paint.kzM = .{ .Chroma = pb.MechaChromaPaintPb{ .ChromaId = chroma.ChromaId } };
                }
            }
        }

        try suit_pb.PartPaints.append(arena, pb_paint);
    }

    return .{
        .Driver = inst.driver,
        .Suit = suit_pb,
    };
}
