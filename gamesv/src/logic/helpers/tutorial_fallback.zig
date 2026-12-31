const std = @import("std");

/// HD-03: GuideTutorial rows point at DropPackage 100001, verified as one
/// Astrite (item 3 x1) per tutorial. The table patch now carries that preview;
/// the fallback stays enabled by default as the official confirmed value.
pub var enable_100001_fallback: bool = true;
pub var fallback_item_id: i32 = 3;
pub var fallback_count: i32 = 1;
