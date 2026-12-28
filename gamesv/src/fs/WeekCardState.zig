const WeekCardState = @This();
const std = @import("std");

pub const default: WeekCardState = .{};
pub const data_path = "week_card_info";

pub const Card = struct {
    week_card_id: i32 = 0,
    buy_ts: i64 = 0,
    end_ts: i64 = 0,
    claimed_content_ids: []const i32 = &.{},

    pub fn isClaimed(card: Card, content_id: i32) bool {
        for (card.claimed_content_ids) |claimed| {
            if (claimed == content_id) return true;
        }
        return false;
    }
};

cards: []const Card = &.{},

pub fn findCard(info: WeekCardState, week_card_id: i32) ?Card {
    for (info.cards) |card| {
        if (card.week_card_id == week_card_id) return card;
    }
    return null;
}
