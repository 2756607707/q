const std = @import("std");

// One behavior-tree node of a LevelPlay. Rows are flat: Key is "<tree>_<node>"
// and ParentNodeId gives the ancestor chain, so the driver can walk up without
// any tree structure. Condition/actions stay raw JSON: the evaluator and the
// action runner already take std.json.Value, and only a few of the 50-odd
// authored field names are read.
Key: []const u8,
Data: struct {
    Type: []const u8 = "",
    Id: i32 = 0,
    ParentNodeId: i32 = 0,
    Desc: []const u8 = "",
    Condition: ?std.json.Value = null,
    EnterActions: ?[]const std.json.Value = null,
    FinishActions: ?[]const std.json.Value = null,
},
