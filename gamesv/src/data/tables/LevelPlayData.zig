const std = @import("std");

LevelPlayId: i32,
Data: struct {
    LevelId: i32 = 0,
    Type: []const u8 = "",
    InstanceId: ?i32 = null,
    LevelPlayEntityId: i32 = 0,
    ExploratoryDegree: ?i32 = null,
    // 4.0 also binds the gameplay to a client system by name (KuroSimpleCombat,
    // Kurotato, ...). Absent here, the server could not tell a wave-combat
    // LevelPlay from a plain interaction.
    BindSystems: ?[]const []const u8 = null,
    LevelPlayOpenCondition: ?struct {
        Type: i32 = 0,
        DelayRefresh: bool = false,
        Conditions: ?[]const struct {
            Type: []const u8 = "",
            ExploreLevel: i32 = 0,
            PreLevelPlay: i32 = 0,
            PreQuest: ?i32 = null,
            PreChildQuest: ?struct {
                QuestId: i32 = 0,
                ChildQuestId: i32 = 0,
            } = null,
            RangeEntityId: ?i32 = null,
            Config: ?std.json.Value = null,
            TargetRank: ?i32 = null,
            // The data spells the gender as 男/女, not an enum index.
            Gender: ?[]const u8 = null,
        } = null,
    } = null,
    LevelPlayRewardConfig: ?struct {
        Type: []const u8 = "",
        RewardId: ?i32 = null,
        FirstRewardId: ?i32 = null,
        RewardEntityId: ?i32 = null,
        // The 4.0 client runs these after the reward is claimed
        // (LevelPlay.js: M1i = RewardCompleteActions, xpi = FirstCompleteActions).
        RewardCompleteActions: ?[]const std.json.Value = null,
        FirstCompleteActions: ?[]const std.json.Value = null,
        RewardConfig: ?std.json.Value = null,
        Reset: ?std.json.Value = null,
    } = null,
    RewardConfig: ?std.json.Value = null,
    LevelPlayOpenActions: ?[]const std.json.Value = null,
    LevelPlayCloseActions: ?[]const std.json.Value = null,
    EnterInRangeActions: ?[]const std.json.Value = null,
    Reference: ?[]const []const u8 = null,
    Children: ?[]const []const u8 = null,
    // Radius (cm, divided by the anchor's Transform scale like every other
    // level-entity position) inside which the client treats the play as
    // entered; LeaveRadius is the exit hysteresis. The client itself gets these
    // from the patched config, but the server needs them to drive the range
    // Enter/Leave notifies (6905/7149 rows author a real EnterRadius).
    EnterRadius: ?f32 = null,
    LeaveRadius: ?f32 = null,
},
