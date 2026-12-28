const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const Assets = @import("../../data/Assets.zig");
const file_util = @import("../../fs/file_util.zig");
const comp_util = @import("../component/comp_util.zig");
const WeekCardState = @import("../../fs/WeekCardState.zig");
const PlayerMailComponent = @import("../component/player/PlayerMailComponent.zig");
const MailInfo = @import("../../fs/MailInfo.zig");

const FileSystem = common.FileSystem;
const log = std.log.scoped(.week_card);

const day_seconds: i64 = 24 * 60 * 60;

pub const RewardEntry = struct {
    item_id: i32,
    count: i32,
};

pub const ContentSpec = struct {
    content_id: i32,
    unlock_day: i32,
    rewards: []const RewardEntry,
};

// Item 36000014 is the 特级调谐器 (premium tuner) the doc pairs with the first
// day of each 15-day card; item 3 is 星声 and item 4 is 月相.
const tuner_item_id: i32 = 36000014;

const card_one_day_one = [_]RewardEntry{
    .{ .item_id = 4, .count = 680 },
    .{ .item_id = tuner_item_id, .count = 50 },
};
const card_one_day_three = [_]RewardEntry{
    .{ .item_id = 3, .count = 800 },
};
const card_one_day_seven = [_]RewardEntry{
    .{ .item_id = 3, .count = 800 },
};

const card_one_contents = [_]ContentSpec{
    .{ .content_id = 101, .unlock_day = 1, .rewards = &card_one_day_one },
    .{ .content_id = 102, .unlock_day = 3, .rewards = &card_one_day_three },
    .{ .content_id = 103, .unlock_day = 7, .rewards = &card_one_day_seven },
};

// Card 2 (PayGiftId 48 / item 50025 新旅周卡) follows the same 1/3/7 day
// ladder with the same payout; WeekCardContent.json carries no unlock_day or
// reward columns, so the schedule mirrors card 1.
const card_two_day_one = [_]RewardEntry{
    .{ .item_id = 4, .count = 680 },
    .{ .item_id = tuner_item_id, .count = 50 },
};
const card_two_day_three = [_]RewardEntry{
    .{ .item_id = 3, .count = 800 },
};
const card_two_day_seven = [_]RewardEntry{
    .{ .item_id = 3, .count = 800 },
};

const card_two_contents = [_]ContentSpec{
    .{ .content_id = 201, .unlock_day = 1, .rewards = &card_two_day_one },
    .{ .content_id = 202, .unlock_day = 3, .rewards = &card_two_day_three },
    .{ .content_id = 203, .unlock_day = 7, .rewards = &card_two_day_seven },
};

pub fn contentSpecs(week_card_id: i32) []const ContentSpec {
    return switch (week_card_id) {
        1 => &card_one_contents,
        2 => &card_two_contents,
        else => &[_]ContentSpec{},
    };
}

pub fn findContentSpec(week_card_id: i32, content_id: i32) ?ContentSpec {
    for (contentSpecs(week_card_id)) |spec| {
        if (spec.content_id == content_id) return spec;
    }
    return null;
}

pub fn findWeekCardByPayGift(assets: *const Assets, pay_gift_id: i32) ?Assets.DataTables.WeekCard {
    for (assets.tables.week_card.items) |row| {
        if (row.PayGiftId == pay_gift_id) return row;
    }
    return null;
}

pub fn unlockTimestamp(card: WeekCardState.Card, spec: ContentSpec) i64 {
    return card.buy_ts + @as(i64, @intCast(@max(spec.unlock_day - 1, 0))) * day_seconds;
}

pub fn contentState(card: WeekCardState.Card, spec: ContentSpec, now: i64) i32 {
    if (card.isClaimed(spec.content_id)) return 2;
    if (now >= unlockTimestamp(card, spec)) return 1;
    return 0;
}

pub fn loadState(fs: *FileSystem, allocator: std.mem.Allocator, player_id: i32) !WeekCardState {
    return try file_util.loadZon(
        WeekCardState,
        allocator,
        allocator,
        fs,
        "player/{d}/{s}",
        .{ player_id, WeekCardState.data_path },
    ) orelse .{};
}

pub fn saveState(fs: *FileSystem, allocator: std.mem.Allocator, player_id: i32, state: WeekCardState) !void {
    const path = try std.fmt.allocPrint(allocator, "player/{d}/{s}", .{ player_id, WeekCardState.data_path });
    try comp_util.saveStruct(fs, state, path, allocator);
}

pub fn buildCardInfo(
    allocator: std.mem.Allocator,
    assets: *const Assets,
    card: WeekCardState.Card,
    now: i64,
) !pb.WeekCardInfo {
    var days: i32 = 15;
    if (assets.tables.week_card.getDataById(card.week_card_id)) |cfg| {
        if (cfg.Days > 0) days = cfg.Days;
    }

    var contents: std.ArrayList(pb.WeekCardContentInfo) = .empty;
    for (contentSpecs(card.week_card_id)) |spec| {
        var rewards: std.ArrayList(pb.MapEntry(i32, i32)) = .empty;
        for (spec.rewards) |entry| {
            try rewards.append(allocator, .{
                .key = entry.item_id,
                .value = entry.count,
            });
        }
        try contents.append(allocator, .{
            .ContentId = spec.content_id,
            .UnlockDay = spec.unlock_day,
            .Rewards = rewards,
            .UnlockTimeStamp = unlockTimestamp(card, spec),
            .State = contentState(card, spec, now),
        });
    }

    return .{
        .WeekCardId = card.week_card_id,
        .Days = days,
        .BuyTimeStamp = card.buy_ts,
        .EndTimeStamp = card.end_ts,
        .ContentInfos = contents,
    };
}

pub fn buildNotify(
    allocator: std.mem.Allocator,
    assets: *const Assets,
    state: WeekCardState,
    now: i64,
) !pb.EffectiveWeekCardInfoNotify {
    var infos: std.ArrayList(pb.WeekCardInfo) = .empty;
    for (state.cards) |card| {
        try infos.append(allocator, try buildCardInfo(allocator, assets, card, now));
    }
    return .{ .WeekCardInfos = infos };
}

pub fn activateCard(
    allocator: std.mem.Allocator,
    assets: *const Assets,
    fs: *FileSystem,
    player_id: i32,
    state: WeekCardState,
    week_card_id: i32,
    now: i64,
) !WeekCardState {
    var days: i32 = 15;
    if (assets.tables.week_card.getDataById(week_card_id)) |cfg| {
        if (cfg.Days > 0) days = cfg.Days;
    }

    const new_card: WeekCardState.Card = .{
        .week_card_id = week_card_id,
        .buy_ts = now,
        .end_ts = now + @as(i64, @intCast(days)) * day_seconds,
        .claimed_content_ids = &.{},
    };

    const extra: usize = if (state.findCard(week_card_id) == null) 1 else 0;
    const cards = try allocator.alloc(WeekCardState.Card, state.cards.len + extra);
    var replaced = false;
    for (state.cards, 0..) |card, index| {
        if (card.week_card_id == week_card_id) {
            cards[index] = new_card;
            replaced = true;
        } else {
            cards[index] = card;
        }
    }
    if (!replaced) cards[state.cards.len] = new_card;

    const next: WeekCardState = .{ .cards = cards };
    try saveState(fs, allocator, player_id, next);
    return next;
}

/// Mail template 400045「新旅周卡」未领取奖励补发. Delivers every content of
/// a week card whose window has ended and that was never claimed, then marks
/// the contents as claimed so a later login does not resend it.
pub fn grantExpiredCardMails(
    allocator: std.mem.Allocator,
    fs: *FileSystem,
    mail_comp: *PlayerMailComponent,
    player_id: i32,
    state: WeekCardState,
    now: i64,
) !bool {
    if (state.cards.len == 0) return false;

    const title = "「新旅周卡」未领取奖励补发";
    const content = "亲爱的漂泊者，您在「新旅周卡」中尚未领取的奖励已发放，请注意查收。";
    const sender = "库洛游戏";
    const expiry: i64 = now + 30 * day_seconds;

    var changed = false;
    var cards: []WeekCardState.Card = &.{};
    for (state.cards, 0..) |card, index| {
        if (card.end_ts == 0 or now < card.end_ts) continue;
        const specs = contentSpecs(card.week_card_id);

        var attachments: std.ArrayList(MailInfo.Attachment) = .empty;
        var unclaimed: std.ArrayList(i32) = .empty;
        for (specs) |spec| {
            if (card.isClaimed(spec.content_id)) continue;
            for (spec.rewards) |entry| {
                try attachments.append(allocator, .{ .id = entry.item_id, .count = entry.count });
            }
            try unclaimed.append(allocator, spec.content_id);
        }
        if (attachments.items.len == 0) continue;

        _ = mail_comp.info.add(
            allocator,
            title,
            content,
            sender,
            attachments.items,
            now,
            expiry,
        ) catch {
            log.warn("failed to add week card make-up mail for player {d}", .{player_id});
            continue;
        };

        if (cards.len == 0) {
            const copy = try allocator.dupe(WeekCardState.Card, state.cards);
            cards = copy;
        }
        const claimed = try allocator.alloc(i32, card.claimed_content_ids.len + unclaimed.items.len);
        if (card.claimed_content_ids.len != 0) {
            @memcpy(claimed[0..card.claimed_content_ids.len], card.claimed_content_ids);
        }
        @memcpy(claimed[card.claimed_content_ids.len..], unclaimed.items);
        cards[index].claimed_content_ids = claimed;
        changed = true;
    }
    if (changed) {
        const next: WeekCardState = .{ .cards = cards };
        try saveState(fs, allocator, player_id, next);
        try mail_comp.save(fs, allocator);
    }
    return changed;
}
