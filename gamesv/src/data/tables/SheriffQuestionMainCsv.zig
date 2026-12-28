pub const ResultConfig = struct {
    ClueCombination: []const i32 = &.{},
    EndingId: i32 = 0,
    CaseProgressId: i32 = 0,
    NextQuestionId: i32 = 0,
    ReasoningStateId: []const []const u8 = &.{},
    ResultDesc: []const []const u8 = &.{},
};

pub const QuestionConfig = struct {
    QuestionId: i32 = 0,
    ResultConfigs: []const ResultConfig = &.{},
};

Id: i32,
Remark: []const u8 = "",
ClueIds: []const i32 = &.{},
QuestionConfigs: []const QuestionConfig = &.{},
