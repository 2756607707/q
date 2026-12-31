const pb = @import("proto").pb;
const std = @import("std");

source: ?pb.VehicleSource = null,
occupied: bool = false,
seat: ?i32 = null,
// Seats currently occupied, keyed by seat index. The enter-vehicle requests
// carry the occupant's entity id, so the server can answer UsingVehicle /
// PlayerInVehicle against what it actually observed instead of guessing.
seats: []SeatOccupant = &.{},
// Vehicle kind as authored (Motorcycle / FishingBoat / ...). The entity's
// config Name/BlueprintType is the only source the server has for the
// `VehicleType` field CheckVehicleCondition compares.
kind: []const u8 = "",

pub const SeatOccupant = struct {
    seat: i32,
    // 0 while the seat was claimed by a request that carried no entity id
    // (VehicleManipulateRequest has none); the seat still counts as in use.
    occupant: i64,
};

// kind is borrowed from the entity's config table; only the seat list is owned.
pub fn deinit(comp: *@This(), gpa: std.mem.Allocator) void {
    if (comp.seats.len != 0) gpa.free(comp.seats);
    comp.seats = &.{};
    comp.kind = "";
}

fn refreshHeight(comp: *@This()) void {
    comp.occupied = comp.seats.len != 0;
    comp.seat = if (comp.seats.len != 0) comp.seats[comp.seats.len - 1].seat else null;
}

// Records or clears one seat. Entering overwrites the seat whether or not an
// occupant id came with the request; leaving clears that seat.
pub fn setSeat(comp: *@This(), gpa: std.mem.Allocator, seat: i32, occupant: i64, entering: bool) !void {
    if (seat < 0) return;
    for (comp.seats, 0..) |entry, index| {
        if (entry.seat != seat) continue;
        if (entering) {
            comp.seats[index].occupant = occupant;
            refreshHeight(comp);
            return;
        }
        if (index + 1 < comp.seats.len)
            std.mem.copyForwards(SeatOccupant, comp.seats[index .. comp.seats.len - 1], comp.seats[index + 1 ..]);
        if (comp.seats.len > 1) comp.seats = try gpa.realloc(comp.seats, comp.seats.len - 1) else {
            gpa.free(comp.seats);
            comp.seats = &.{};
        }
        refreshHeight(comp);
        return;
    }
    if (!entering) return;
    comp.seats = try gpa.realloc(comp.seats, comp.seats.len + 1);
    comp.seats[comp.seats.len - 1] = .{ .seat = seat, .occupant = occupant };
    refreshHeight(comp);
}

pub fn seatInUse(comp: *const @This(), seat: i32) bool {
    for (comp.seats) |entry| {
        if (entry.seat == seat) return true;
    }
    return false;
}

// True when the given player is seated anywhere, or specifically in `seat`
// when one is named (seat < 0 means any seat).
pub fn hasOccupant(comp: *const @This(), occupant: i64, seat: i32) bool {
    if (occupant == 0) return false;
    for (comp.seats) |entry| {
        if (seat >= 0 and entry.seat != seat) continue;
        if (entry.occupant == occupant) return true;
    }
    return false;
}

pub fn toProto(comp: @This()) pb.VehiclePb {
    return .{
        .Source = comp.source,
    };
}
