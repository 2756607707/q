const std = @import("std");
const pb = @import("proto").pb;
const Assets = @import("data/Assets.zig");
const mem = @import("mem.zig");
const Transaction = @import("network/handlers.zig").Transaction;
const activity = @import("network/handlers/activity.zig");
const tower = @import("network/handlers/tower.zig");
const sheriff = @import("network/handlers/sheriff.zig");
const pay_shop = @import("network/handlers/pay_shop.zig");
const forge = @import("network/handlers/forge.zig");
const item_exchange = @import("network/handlers/item_exchange.zig");
const achievement = @import("network/handlers/achievement.zig");
const weather = @import("network/handlers/weather.zig");
const pay_info = @import("network/handlers/pay_info.zig");
const battle_pass = @import("network/handlers/battle_pass.zig");
const reward = @import("logic/helpers/reward.zig");

fn txnOf(comptime T: type) Transaction(T) {
    return .{ .conn = undefined, .message = .{}, .response = null };
}

pub fn main(minimal: std.process.Init.Minimal) u8 {
    var gpa_state: std.heap.DebugAllocator(.{}) = .init;
    defer _ = gpa_state.deinit();
    const gpa = gpa_state.allocator();
    var threaded: std.Io.Threaded = .init(gpa, .{ .environ = minimal.environ });
    defer threaded.deinit();
    return run(gpa, threaded.io()) catch |err| {
        std.debug.print("PROBE FAILED: {t}\n", .{err});
        return 1;
    };
}

fn run(gpa: std.mem.Allocator, io: std.Io) !u8 {
    var assets = try Assets.init(gpa, io);
    defer assets.deinit();
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const alloc = mem.Alloc{ .gpa = gpa, .arena = arena_state.allocator() };
    const t = &assets.tables;

    std.debug.print("tables: activity={d} activity_sign={d} tower_config={d} sheriff_anomaly={d} pay_shop={d} pay_item={d} forge_formula={d} item_exchange={d} achievement={d} weather={d} liveness={d} liveness_task={d} battle_pass={d}\n", .{
        t.activity.items.len,        t.activity_sign.items.len,      t.tower_config.items.len,
        t.sheriff_anomaly.items.len, t.pay_shop.items.len,           t.pay_item.items.len,
        t.forge_formula.items.len,   t.item_exchange_content.items.len, t.achievement.items.len,
        t.weather_switch.items.len,
        t.liveness.items.len,        t.liveness_task.items.len,      t.battle_pass.items.len,
    });

    var locked_basic: @import("logic/component/player/PlayerBasicComponent.zig") = .{ .player_id = 780, .info = .{ .attributes = .{ .level = 1 } } };
    var ta_locked = txnOf(pb.ActivityRequest);
    try activity.onActivityRequest(&ta_locked, &assets, alloc, io, &locked_basic);
    const ar_locked = ta_locked.response orelse return error.NoActivityResponse;
    std.debug.print("activity locked(level1): pushed={d}\n", .{ar_locked.Activities.items.len});

    var basic: @import("logic/component/player/PlayerBasicComponent.zig") = .{ .player_id = 780, .info = .{ .attributes = .{ .level = 8 } } };
    var ta = txnOf(pb.ActivityRequest);
    try activity.onActivityRequest(&ta, &assets, alloc, io, &basic);
    const ar = ta.response orelse return error.NoActivityResponse;
    var sign_count: usize = 0;
    var with_data: usize = 0;
    for (ar.Activities.items) |a| {
        if (a.Type) |ty| {
            if (ty == .Sign) sign_count += 1;
        }
        if (a.Data != null) with_data += 1;
    }
    std.debug.print("activity: pushed={d} sign={d} with_data={d} first_id={d} last_id={d}\n", .{
        ar.Activities.items.len, sign_count, with_data,
        if (ar.Activities.items.len > 0) ar.Activities.items[0].Id else 0,
        if (ar.Activities.items.len > 0) ar.Activities.items[ar.Activities.items.len - 1].Id else 0,
    });

    var tt = txnOf(pb.TowerRequest);
    try tower.onTowerRequest(&tt, &assets, alloc, io);
    const tr = tt.response orelse return error.NoTowerResponse;
    const ti = tr.TowerInfo orelse return error.NoTowerInfo;
    var floors: usize = 0;
    for (ti.TowerDifficulties.items) |d| {
        for (d.TowerAreas.items) |a| floors += a.TowerFloors.items.len;
    }
    std.debug.print("tower: difficulties={d} floors={d} season={d}\n", .{
        ti.TowerDifficulties.items.len, floors, ti.CurrentSeason,
    });

    var ts = txnOf(pb.SheriffZoneInfoRequest);
    try sheriff.onSheriffZoneInfoRequest(&ts, &assets, alloc);
    const sr = ts.response orelse return error.NoSheriffResponse;
    var anomalies: usize = 0;
    for (sr.ZoneInfos.items) |z| anomalies += z.AnomalyInfos.items.len;
    std.debug.print("sheriff: zones={d} anomalies={d}\n", .{ sr.ZoneInfos.items.len, anomalies });

    var tp = txnOf(pb.PayShopInfoRequest);
    try pay_shop.onPayShopInfoRequest(&tp, &assets, alloc);
    const pr = tp.response orelse return error.NoPayShopResponse;
    std.debug.print("pay_shop: infos={d} tabs={d} recommends={d} gifts={d}\n", .{
        pr.Infos.items.len, pr.PayShopTabData.items.len, pr.PayShopRecommendData.items.len,
        if (pr.PayGiftShopInfo) |g| g.Gifts.items.len else 0,
    });

    var tf = txnOf(pb.ForgeInfoRequest);
    try forge.onForgeInfoRequest(&tf, alloc, &assets);
    const fr = tf.response orelse return error.NoForgeResponse;
    std.debug.print("forge: infos={d} configs={d}\n", .{ fr.ForgeInfoList.items.len, fr.ForgeConfigs.items.len });

    var tie = txnOf(pb.ItemExchangeInfoRequest);
    try item_exchange.onItemExchangeInfoRequest(&tie, &assets, alloc);
    const ir = tie.response orelse return error.NoItemExchangeResponse;
    std.debug.print("item_exchange: infos={d}\n", .{ir.ItemExchangeInfos.items.len});

    var tach = txnOf(pb.AchievementInfoRequest);
    try achievement.onAchievementInfoRequest(&tach, &assets, alloc);
    const achr = tach.response orelse return error.NoAchievementResponse;
    var entries: usize = 0;
    for (achr.AchievementGroupInfoList.items) |g| entries += g.AchievementEntryList.items.len;
    std.debug.print("achievement: groups={d} entries={d}\n", .{
        achr.AchievementGroupInfoList.items.len, entries,
    });

    var tw = txnOf(pb.WeatherControlInfoWithoutCheckAsyncRequest);
    try weather.onWeatherControlInfoWithoutCheckAsyncRequest(&tw, alloc, &assets);
    const wr = tw.response orelse return error.NoWeatherResponse;
    std.debug.print("weather: unlocked={d}\n", .{wr.UnlockedWeatherSwitchConfigIdList.items.len});

    var tpay = txnOf(pb.PayInfoRequest);
    try pay_info.onPayInfoRequest(&tpay, &assets, alloc);
    const payr = tpay.response orelse return error.NoPayInfoResponse;
    std.debug.print("pay_info: infos={d}\n", .{payr.Infos.items.len});

    var tbp = txnOf(pb.BattlePassRequest);
    try battle_pass.onBattlePassRequest(&tbp, &assets, io);
    const bpr = tbp.response orelse return error.NoBattlePassResponse;
    std.debug.print("battle_pass: id={d} level={d}\n", .{
        if (bpr.BattlePass) |b| b.Id else 0,
        if (bpr.BattlePass) |b| b.Level else 0,
    });

    var reward_items: std.ArrayList(reward.Item) = .empty;
    try reward.resolveReward(&assets, 50002, &reward_items, alloc.arena);
    std.debug.print("liveness_reward_50002: items={d}\n", .{reward_items.items.len});

    std.debug.print("PROBE OK\n", .{});
    return 0;
}
