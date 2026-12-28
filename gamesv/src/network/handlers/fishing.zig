const std = @import("std");
const pb = @import("proto").pb;
const Transaction = @import("../handlers.zig").Transaction;

// 18438. The client's callback begins with SetFishingShipData(e.TT_.RT_) and
// SetHandBookData(e.TT_.AT_), then reads sub-fields of both immediately:
//
//   FishingController.js  Net.Call(18438, ...) callback
//     DockyardModel.SetFishingShipData(e.TT_.RT_)  -> SetDockyardData(e.OT_)
//     Ski(n)skin ... e.TT_.RT_.Z7n
//     SetHandBookData(e.TT_.AT_)                   -> iterates e.FT_
//
// RT_, AT_ and RT_.OT_ are all declared void 0 on the client (absent means
// undefined, and reading a sub-field of undefined throws). Our proto mirrors
// them as ?FishingShipInfo / ?FishingIllustratedInfo / ?CabinInfo, each
// defaulting to null, and proto/src/root.zig:94 skips a null optional entirely.
// So an empty/default payload leaves the client with undefined and it throws on
// the first EnterGameSuccess-driven fishing refresh.
//
// Send the three nested messages explicitly. Their scalar fields stay at their
// defaults, which is what an account that has never fished should report.
pub fn onFishingDataRequest(txn: *Transaction(pb.FishingDataRequest)) !void {
    txn.respond(.{ .FishingData = .{
        .ShipInfo = .{ .CabinInfo = .{} },
        .IllustratedInfo = .{},
    } });
}
