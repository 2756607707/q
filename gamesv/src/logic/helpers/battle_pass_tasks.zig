// Battle-pass task progress. Target values are taken from the official
// Chinese task names in BattlePassTask.json (e.g. "累计获得30个声骸" -> 30).
// Only tasks whose phrase maps 1:1 onto a server-side daily counter are
// listed; the rest keep the legacy "finished" placeholder because their
// progress happens inside client-local mini-games or quest scripts.
const std = @import("std");
const daily_progress = @import("daily_progress.zig");

pub const Source = enum(u8) {
    counter,
    liveness_total,
    waveplate_spent,
};

pub const Spec = struct {
    task_id: i32,
    source: Source,
    counter: daily_progress.Kind = .kill,
    target: i32,
};

pub const specs = [_]Spec{
    .{ .task_id = 102, .source = .waveplate_spent, .target = 180 }, // 累计消耗180点结晶波片
    .{ .task_id = 103, .source = .liveness_total, .target = 100 }, // 索拉指南活跃度达到100
    .{ .task_id = 104, .source = .counter, .counter = .echo_gain, .target = 1 }, // 获得1个声骸
    .{ .task_id = 201, .source = .counter, .counter = .echo_gain, .target = 30 }, // 累计获得30个声骸
    .{ .task_id = 202, .source = .counter, .counter = .echo_tune, .target = 50 }, // 完成50次声骸调谐
    .{ .task_id = 207, .source = .counter, .counter = .daily_task_claim, .target = 3 }, // 完成3次日常任务
    .{ .task_id = 208, .source = .counter, .counter = .collect, .target = 30 }, // 任意采集30个采集物
    .{ .task_id = 203, .source = .counter, .counter = .tacet_field, .target = 5 }, // 完成5次无音区挑战
    .{ .task_id = 209, .source = .counter, .counter = .craft_item, .target = 10 }, // 通过合成/烹饪累计获得10个道具
    .{ .task_id = 301, .source = .counter, .counter = .gacha_pull, .target = 40 }, // 累计进行40次唤取
};

pub fn specFor(task_id: i32) ?*const Spec {
    for (&specs) |*spec| {
        if (spec.task_id == task_id) return spec;
    }
    return null;
}
