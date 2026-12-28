LevelPlayId: i32,
Data: struct {
    LevelId: i32 = 0,
    Type: []const u8 = "",
    InstanceId: ?i32 = null,
    LevelPlayEntityId: i32 = 0,
    ExploratoryDegree: ?i32 = null,
    LevelPlayOpenCondition: ?struct {
        Conditions: ?[]const struct {
            Type: []const u8 = "",
            ExploreLevel: i32 = 0,
            PreLevelPlay: i32 = 0,
        } = null,
    } = null,
    LevelPlayRewardConfig: ?struct {
        Type: []const u8 = "",
        RewardId: ?i32 = null,
        FirstRewardId: ?i32 = null,
        RewardEntityId: ?i32 = null,
    } = null,
    Reference: ?[]const []const u8 = null,
    Children: ?[]const []const u8 = null,
},
