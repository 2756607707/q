const std = @import("std");
const quest_runner = @import("logic/quest_runner.zig");
export fn force_refs() void {
    std.mem.doNotOptimizeAway(&quest_runner.tick);
    std.mem.doNotOptimizeAway(&quest_runner.onSceneJoin);
    std.mem.doNotOptimizeAway(&quest_runner.promptStoryDungeon);
    std.mem.doNotOptimizeAway(&quest_runner.promptSideDungeon);
    std.mem.doNotOptimizeAway(&quest_runner.saveQuestInfo);
}
