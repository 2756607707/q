const std = @import("std");

// Rows are the possible dice faces; the table has no Id column, so the row
// index is the id (1..N matching DiceNum).
DiceNum: i32 = 0,
