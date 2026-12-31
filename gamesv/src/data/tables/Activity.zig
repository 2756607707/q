Id: i32,
Type: i32,
OpenType: i32,
HideActivity: bool = false,
PreConditionGroupId: i32 = 0,
PreOpenCondition: i32 = 0,
// Quest ids that must be finished before the activity tab shows as open
// (drives CheckActivityState's status ladder; see ActivityBaseData.js
// GetActivityOpenStatus in the client).
PreShowGuideQuest: []const i32 = &.{},
