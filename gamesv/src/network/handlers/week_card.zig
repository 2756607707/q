const std = @import("std");
const pb = @import("proto").pb;
const Transaction = @import("../handlers.zig").Transaction;
const common = @import("common");
const mem = @import("../../mem.zig");
const Assets = @import("../../data/Assets.zig");
const FileSystem = common.FileSystem;
const PlayerBasicComponent = @import("../../logic/component/player/PlayerBasicComponent.zig");
const PlayerInventoryComponent = @import("../../logic/component/player/PlayerInventoryComponent.zig");
const PlayerMailComponent = @import("../../logic/component/player/PlayerMailComponent.zig");
const WeekCardState = @import("../../fs/WeekCardState.zig");
const week_card = @import("../../logic/helpers/week_card.zig");
const Reward = @import("../../logic/helpers/reward.zig");

const log = std.log.scoped(.week_card);

fn nowSeconds(io: std.Io) i64 {
    const clock: std.Io.Clock = .real;
    return clock.now(io).toSeconds();
}

pub fn onWeekCardInfoRequest(
    txn: *Transaction(pb.WeekCardInfoRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    basic_comp: *const PlayerBasicComponent,
    mail_comp: *PlayerMailComponent,
) !void {
    const now = nowSeconds(io);
    var state = week_card.loadState(fs, alloc.arena, basic_comp.player_id) catch |err| {
        log.err("failed to load week card state for player {d}: {t}", .{ basic_comp.player_id, err });
        txn.respond(.{ .ErrorCode = .WeekCardNoActive });
        return;
    };
    if (week_card.grantExpiredCardMails(
        alloc.arena,
        fs,
        mail_comp,
        basic_comp.player_id,
        state,
        now,
    ) catch false) {
        state = week_card.loadState(fs, alloc.arena, basic_comp.player_id) catch state;
    }

    const requested_ids = txn.message.WeekCardIds.items;
    const single_id = txn.message.WeekCardId;
    var infos: std.ArrayList(pb.WeekCardInfo) = .empty;
    for (state.cards) |card| {
        if (requested_ids.len != 0) {
            if (std.mem.indexOfScalar(i32, requested_ids, card.week_card_id) == null) continue;
        } else if (single_id != 0 and card.week_card_id != single_id) {
            continue;
        }
        try infos.append(alloc.arena, try week_card.buildCardInfo(alloc.arena, assets, card, now));
    }

    txn.respond(.{
        .WeekCardInfos = infos,
        .ErrorCode = .Success,
    });
}

pub fn onWeekCardRewardRequest(
    txn: *Transaction(pb.WeekCardRewardRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
) !void {
    const content_id = txn.message.ContentId;
    if (assets.tables.week_card_content.getDataById(content_id) == null) {
        txn.respond(.{ .ErrorCode = .WeekCardNoConfig });
        return;
    }

    const now = nowSeconds(io);
    const state = week_card.loadState(fs, alloc.arena, basic_comp.player_id) catch |err| {
        log.err("failed to load week card state for player {d}: {t}", .{ basic_comp.player_id, err });
        txn.respond(.{ .ErrorCode = .WeekCardNoActive });
        return;
    };

    var found_card_index: ?usize = null;
    var found_spec: ?week_card.ContentSpec = null;
    for (state.cards, 0..) |card, index| {
        if (week_card.findContentSpec(card.week_card_id, content_id)) |spec| {
            found_card_index = index;
            found_spec = spec;
            break;
        }
    }
    const card_index = found_card_index orelse {
        txn.respond(.{ .ErrorCode = .WeekCardNoActive });
        return;
    };
    const spec = found_spec.?;
    const card = state.cards[card_index];

    if (card.isClaimed(content_id)) {
        txn.respond(.{ .ErrorCode = .WeekCardRewarded });
        return;
    }
    if (now < week_card.unlockTimestamp(card, spec)) {
        txn.respond(.{ .ErrorCode = .WeekCardCanNoReward });
        return;
    }

    const new_claimed = try alloc.arena.alloc(i32, card.claimed_content_ids.len + 1);
    if (card.claimed_content_ids.len != 0) {
        @memcpy(new_claimed[0..card.claimed_content_ids.len], card.claimed_content_ids);
    }
    new_claimed[card.claimed_content_ids.len] = content_id;

    const cards = try alloc.arena.dupe(WeekCardState.Card, state.cards);
    cards[card_index].claimed_content_ids = new_claimed;
    const next_state: WeekCardState = .{ .cards = cards };

    week_card.saveState(fs, alloc.arena, basic_comp.player_id, next_state) catch |err| {
        log.err("failed to save week card state for player {d}: {t}", .{ basic_comp.player_id, err });
        txn.respond(.{ .ErrorCode = .WeekCardCanNoReward });
        return;
    };

    for (spec.rewards) |entry| {
        Reward.grantItem(
            fs,
            txn.conn,
            io,
            alloc,
            assets,
            inventory_comp,
            basic_comp,
            entry.item_id,
            entry.count,
        ) catch |err| {
            log.err("failed to grant week card reward item {d} x{d} for player {d}: {t}", .{
                entry.item_id,
                entry.count,
                basic_comp.player_id,
                err,
            });
        };
    }

    if (week_card.buildNotify(alloc.arena, assets, next_state, now)) |payload| {
        txn.conn.push(alloc.gpa, io, payload) catch |err| {
            log.warn("failed to push week card state after claim: {t}", .{err});
        };
    } else |err| {
        log.warn("failed to build week card state notify after claim: {t}", .{err});
    }

    txn.respond(.{ .ErrorCode = .Success });
}
