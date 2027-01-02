// MoonChasing edit-team level / attribute store.
//
// The client only renders what the 20217 reply carries: `$Gs{F6n=id, BGs=KGs{...}}`
// decodes to `SetEditTeamData(t)` -> `t.SetCharacterDataList(e.BGs)`, which does
//   CharacterDataList[i].SetCurrentValue(GGs/OGs/kGs)  and  jGi = e.F6n
// with no derivation of either. So team level and the three attribute values
// exist ONLY here; before this store existed every team answered level 1 / 0/0/0
// and the training RPC (15533) had nowhere to write.
//
// Storage is `player/<id>/moon_team_info` (MoonTeamInfo), one row per trained
// team. An absent row means "level 1, no attributes", which is the client ctor's
// own default.
const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const Assets = @import("../../data/Assets.zig");
const MoonTeamInfo = @import("../../fs/MoonTeamInfo.zig");
const file_util = @import("../../fs/file_util.zig");
const comp_util = @import("../component/comp_util.zig");

const FileSystem = common.FileSystem;
const log = std.log.scoped(.moon_team);

pub fn loadInfo(gpa: std.mem.Allocator, arena: std.mem.Allocator, fs: *FileSystem, player_id: i32) !MoonTeamInfo {
    return try file_util.loadOrCreateZon(
        MoonTeamInfo,
        gpa,
        arena,
        fs,
        "player/{}/moon_team_info",
        .{player_id},
    );
}

/// Reads the store without creating anything: a player who never trained a
/// team yields null, exactly as the client's ctor default (level 1, no
/// attributes) would.
pub fn readInfo(arena: std.mem.Allocator, fs: *FileSystem, player_id: i32) ?MoonTeamInfo {
    return file_util.loadOrCreateZon(
        MoonTeamInfo,
        arena,
        arena,
        fs,
        "player/{}/moon_team_info",
        .{player_id},
    ) catch null;
}


/// Releases the store's backing slice. `loadInfo` always parses through
/// `file_util.parseZon` with the gpa argument (never the arena), and
/// MoonTeamInfo.getOrCreate re-allocates the entry slice with that same gpa,
/// so the whole value is gpa-owned and `zon.parse.free` is exact. (`readInfo`
/// parses with the arena and must NOT be paired with this call.)
pub fn deinitInfo(info: MoonTeamInfo, gpa: std.mem.Allocator) void {
    std.zon.parse.free(gpa, info);
}

pub fn saveInfo(fs: *FileSystem, info: MoonTeamInfo, arena: std.mem.Allocator, player_id: i32) !void {
    const path = try std.fmt.allocPrint(arena, "player/{}/moon_team_info", .{player_id});
    try comp_util.saveStruct(fs, info, path, arena);
}

/// One `EntrustRoleInfo{Level, RoleAttr{RoleId, PropertyA/B/C, Level}}` entry,
/// carrying the saved level/attributes. The client copies these verbatim into
/// `EditTeamData` and never derives them, so an untrained team answers 1 / 0,0,0
/// - the ctor's exact default.
pub fn teamEntry(info: ?*const MoonTeamInfo, role: Assets.DataTables.EntrustRole) pb.EntrustRoleInfo {
    const level = levelOf(info, role.Id);
    const attr = roleAttr(info, role.Id);
    return .{
        .Level = level,
        .RoleAttr = .{
            .RoleId = role.Id,
            .PropertyA = attr[0],
            .PropertyB = attr[1],
            .PropertyC = attr[2],
            .Level = level,
        },
    };
}

/// The exact partial credit the client's own training view renders
/// (`CharacterItemWithAdd.RefreshAddText` shows `CurrentValue -> Level`), i.e.
/// what a delegation contributes per role: the team's three stored attributes,
/// verbatim. Returns `ActPb_KGs`-shaped values so the same numbers can go into
/// both the 29331 role-result list and the 15206 memory record.
pub fn roleAttr(info: ?*const MoonTeamInfo, role_id: i32) [3]i32 {
    return if (info) |saved| MoonTeamInfo.attrOf(saved, role_id) else [3]i32{ 0, 0, 0 };
}

/// Team level as the client sees it (`EditTeamData.jGi`): 1 for a team that was
/// never trained, otherwise the stored value.
pub fn levelOf(info: ?*const MoonTeamInfo, role_id: i32) i32 {
    return if (info) |saved| MoonTeamInfo.levelOf(saved, role_id) else 1;
}

/// Sum of the three attributes - the client's `EditTeamData.GetAllCharacterValue`,
/// which it uses to rank owned teams. Exposed so the server can compute the same
/// pending "team power" without the client.
pub fn teamPower(info: ?*const MoonTeamInfo, role_id: i32) i32 {
    const a = roleAttr(info, role_id);
    return a[0] + a[1] + a[2];
}

/// Cumulative training "like" (EntrustRoleLevel.NeedLike unit); separate from
/// teamPower because the three attrs are capped at 250 and can never reach the
/// thousands-sized NeedLike ladder.
pub fn likeOf(info: *const MoonTeamInfo, role_id: i32) i32 {
    return MoonTeamInfo.likeOf(info, role_id);
}

pub fn logMissing(err: anyerror) void {
    log.warn("moon team store unavailable: {t}", .{err});
}
