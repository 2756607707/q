const ResetInfo = @This();
const std = @import("std");

const Allocator = std.mem.Allocator;

pub const default: ResetInfo = .{};
pub const data_path = "reset_info_v2";

last_energy_renew: i64 = 0,
last_overflow_renew: i64 = 0,
last_daily_reset: i64 = 0,
last_weekly_reset: i64 = 0,
waveplate: i32 = 240,
waveplate_overflow: i32 = 0,
waveplate_spent_day: i64 = -1,
waveplate_spent_today: i32 = 0,

pub fn applyEnergyRegen(
    info: *ResetInfo,
    now: i64,
    renew_seconds: i64,
    renew_limit: i32,
    store_seconds: i64,
    store_limit: i32,
) bool {
    if (now <= 0) return false;

    const limit = if (renew_limit > 0) renew_limit else 240;
    const seconds = if (renew_seconds > 0) renew_seconds else 360;
    const overflow_limit = if (store_limit > 0) store_limit else 480;
    const overflow_seconds = if (store_seconds > 0) store_seconds else 720;
    var changed = false;

    const old_waveplate = info.waveplate;
    const was_full = old_waveplate >= limit;

    if (info.last_energy_renew <= 0 or info.last_energy_renew > now) {
        info.last_energy_renew = now;
        info.last_overflow_renew = now;
        return true;
    }

    var natural_fill_at: i64 = 0;
    if (was_full) {
        // Keep the anchor fresh while full; a stale anchor would instantly
        // refill the bar after the first spend. Refresh at most once per
        // regen interval so idle syncs do not rewrite the save every time.
        if (now - info.last_energy_renew >= seconds) {
            info.last_energy_renew = now;
            changed = true;
        }
    } else {
        const elapsed = now - info.last_energy_renew;
        const gained = @divTrunc(elapsed, seconds);
        if (gained > 0) {
            const room = limit - old_waveplate;
            const applied: i32 = @intCast(@min(gained, @as(i64, room)));
            info.waveplate = old_waveplate + applied;
            if (info.waveplate >= limit) {
                // The room-th point was granted at anchor + room * seconds.
                natural_fill_at = info.last_energy_renew + @as(i64, room) * seconds;
                if (natural_fill_at > now) natural_fill_at = now;
                info.last_energy_renew = now;
            } else {
                info.last_energy_renew += gained * seconds;
            }
            changed = true;
        }
    }

    if (info.waveplate < limit) {
        // Overflow only accrues while the natural bar is full. Leave the
        // anchor alone here; spend() resets it when the bar drops.
        return changed;
    }

    if (!was_full) {
        info.last_overflow_renew = @max(info.last_overflow_renew, natural_fill_at);
    } else if (info.last_overflow_renew <= 0) {
        info.last_overflow_renew = now;
    }

    if (info.waveplate_overflow >= overflow_limit) {
        if (now - info.last_overflow_renew >= overflow_seconds) {
            info.last_overflow_renew = now;
            changed = true;
        }
        return changed;
    }

    if (info.last_overflow_renew <= 0 or info.last_overflow_renew > now) {
        info.last_overflow_renew = now;
        return true;
    }

    const elapsed = now - info.last_overflow_renew;
    const gained = @divTrunc(elapsed, overflow_seconds);
    if (gained <= 0) return changed;

    const room = overflow_limit - info.waveplate_overflow;
    const applied: i32 = @intCast(@min(gained, @as(i64, room)));
    info.waveplate_overflow += applied;
    if (info.waveplate_overflow >= overflow_limit) {
        info.last_overflow_renew = now;
    } else {
        info.last_overflow_renew += gained * overflow_seconds;
    }
    return true;
}

/// Spends natural energy first, then overflow, and resets both regen anchors
/// to the spend time. Every waveplate debit must go through this.
pub fn spend(info: *ResetInfo, amount: i32, now: i64) i32 {
    if (amount <= 0) return 0;

    var remaining = amount;
    const from_natural = @min(info.waveplate, remaining);
    info.waveplate -= from_natural;
    remaining -= from_natural;

    if (remaining > 0) {
        const from_overflow = @min(info.waveplate_overflow, remaining);
        info.waveplate_overflow -= from_overflow;
        remaining -= from_overflow;
    }

    info.last_energy_renew = now;
    info.last_overflow_renew = now;
    const day = @divFloor(now + 4 * 60 * 60, 24 * 60 * 60);
    if (info.waveplate_spent_day != day) {
        info.waveplate_spent_day = day;
        info.waveplate_spent_today = 0;
    }
    info.waveplate_spent_today +|= amount - remaining;
    return amount - remaining;
}

pub fn deinit(info: ResetInfo, gpa: Allocator) void {
    std.zon.parse.free(gpa, info);
}
