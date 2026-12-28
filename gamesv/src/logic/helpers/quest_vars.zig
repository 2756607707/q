const std = @import("std");
const Assets = @import("../../data/Assets.zig");
const QuestInfo = @import("../../fs/QuestInfo.zig");
const PlayerQuestComponent = @import("../component/player/PlayerQuestComponent.zig");

pub const Store = struct {
    qc: *PlayerQuestComponent,
    sibling: ?*PlayerQuestComponent = null,
    side: bool = false,

    pub fn shared(self: Store) *PlayerQuestComponent {
        if (self.side) return self.sibling orelse self.qc;
        return self.qc;
    }
};

pub const VarValue = union(enum) {
    int: i64,
    boolean: bool,
    string: []const u8,
};

pub fn field(value: std.json.Value, key: []const u8) std.json.Value {
    if (value != .object) return .null;
    return value.object.get(key) orelse .null;
}

pub fn asString(value: std.json.Value) ?[]const u8 {
    return switch (value) {
        .string => |text| text,
        else => null,
    };
}

pub fn asInt(value: std.json.Value) ?i64 {
    return switch (value) {
        .integer => |number| number,
        .float => |number| @intFromFloat(number),
        .number_string => |text| std.fmt.parseInt(i64, text, 10) catch null,
        .string => |text| std.fmt.parseInt(i64, text, 10) catch null,
        else => null,
    };
}

pub fn asFloat(value: std.json.Value) ?f32 {
    return switch (value) {
        .integer => |number| @floatFromInt(number),
        .float => |number| @floatCast(number),
        .number_string => |text| std.fmt.parseFloat(f32, text) catch null,
        .string => |text| std.fmt.parseFloat(f32, text) catch null,
        else => null,
    };
}

pub fn asBool(value: std.json.Value) ?bool {
    return switch (value) {
        .bool => |flag| flag,
        .integer => |number| number != 0,
        .string => |text| std.mem.eql(u8, text, "true"),
        else => null,
    };
}

pub fn asArray(value: std.json.Value) ?[]const std.json.Value {
    return switch (value) {
        .array => |list| list.items,
        else => null,
    };
}

pub fn intField(value: std.json.Value, key: []const u8, default: i64) i64 {
    return asInt(field(value, key)) orelse default;
}

pub fn stringField(value: std.json.Value, key: []const u8) ?[]const u8 {
    return asString(field(value, key));
}

pub fn boolField(value: std.json.Value, key: []const u8, default: bool) bool {
    return asBool(field(value, key)) orelse default;
}

pub fn varKindName(var_json: std.json.Value) ?[]const u8 {
    return stringField(var_json, "Type");
}

pub fn varKindCode(var_json: std.json.Value) u8 {
    const name = varKindName(var_json) orelse return 0;
    if (std.mem.eql(u8, name, "Boolean")) return 1;
    if (std.mem.eql(u8, name, "String")) return 2;
    return 0;
}

fn valueFromEntry(entry: QuestInfo.VarEntry) VarValue {
    return switch (entry.kind) {
        1 => .{ .boolean = entry.bool_value },
        2 => .{ .string = entry.str_value },
        else => .{ .int = entry.int_value },
    };
}

fn valueFromJson(raw: std.json.Value, wanted: ?[]const u8) VarValue {
    if (raw == .bool) return .{ .boolean = raw.bool };
    if (raw == .integer) {
        if (wanted) |name| {
            if (std.mem.eql(u8, name, "Boolean")) return .{ .boolean = raw.integer != 0 };
        }
        return .{ .int = raw.integer };
    }
    if (raw == .float) return .{ .int = @intFromFloat(raw.float) };
    if (raw == .string) return .{ .string = raw.string };
    if (raw == .number_string) return .{ .int = std.fmt.parseInt(i64, raw.number_string, 10) catch 0 };
    return .{ .int = 0 };
}

pub fn readVar(store: Store, var_json: std.json.Value) VarValue {
    const vtype = varKindName(var_json);
    if (var_json != .object) return .{ .int = 0 };
    const source = stringField(var_json, "Source") orelse "Constant";
    if (std.mem.eql(u8, source, "Constant")) {
        return valueFromJson(field(var_json, "Value"), vtype);
    }

    if (std.mem.eql(u8, source, "Self")) {
        const name = stringField(var_json, "Name") orelse stringField(var_json, "Keyword") orelse return .{ .int = 0 };
        if (store.qc.info.findVar(0, name, 0)) |entry| return valueFromEntry(entry);
        return defaultForType(vtype);
    }
    if (std.mem.eql(u8, source, "Global")) {
        const key = stringField(var_json, "Keyword") orelse stringField(var_json, "Name") orelse return .{ .int = 0 };
        if (store.shared().info.findVar(1, key, 0)) |entry| return valueFromEntry(entry);
        return defaultForType(vtype);
    }
    if (std.mem.eql(u8, source, "Other") or std.mem.eql(u8, source, "Entity")) {
        const name = stringField(var_json, "Name") orelse stringField(var_json, "Keyword") orelse return .{ .int = 0 };
        const ref_id = intField(var_json, "RefId", 0);
        if (store.shared().info.findVar(2, name, ref_id)) |entry| return valueFromEntry(entry);
        return defaultForType(vtype);
    }

    return defaultForType(vtype);
}

fn defaultForType(vtype: ?[]const u8) VarValue {
    const name = vtype orelse return .{ .int = 0 };
    if (std.mem.eql(u8, name, "Boolean")) return .{ .boolean = false };
    if (std.mem.eql(u8, name, "String")) return .{ .string = "" };
    return .{ .int = 0 };
}

pub fn writeVar(
    store: Store,
    gpa: std.mem.Allocator,
    var_json: std.json.Value,
    value: VarValue,
) !void {
    if (var_json != .object) return;
    const source = stringField(var_json, "Source") orelse "Self";
    const kind = varKindCode(var_json);
    const target: *PlayerQuestComponent = if (std.mem.eql(u8, source, "Global") or
        std.mem.eql(u8, source, "Other") or std.mem.eql(u8, source, "Entity"))
        store.shared()
    else
        store.qc;

    const name = stringField(var_json, "Name") orelse
        stringField(var_json, "Keyword") orelse return;
    const ref_id: i64 = if (std.mem.eql(u8, source, "Other") or std.mem.eql(u8, source, "Entity"))
        intField(var_json, "RefId", 0)
    else
        0;
    const scope: u8 = if (std.mem.eql(u8, source, "Global"))
        1
    else if (std.mem.eql(u8, source, "Other") or std.mem.eql(u8, source, "Entity"))
        2
    else
        0;

    var int_value: i64 = 0;
    var bool_value = false;
    var str_value: []const u8 = "";
    switch (value) {
        .int => |number| {
            int_value = number;
            bool_value = number != 0;
        },
        .boolean => |flag| {
            bool_value = flag;
            int_value = if (flag) 1 else 0;
        },
        .string => |text| {
            str_value = text;
            int_value = std.fmt.parseInt(i64, text, 10) catch 0;
        },
    }
    if (kind == 0 and value == .string) {
        int_value = std.fmt.parseInt(i64, value.string, 10) catch 0;
    }
    if (kind == 1 and value == .int) bool_value = value.int != 0;
    if (kind == 2 and value != .string) {
        str_value = try std.fmt.allocPrint(gpa, "{d}", .{int_value});
    }
    defer if (kind == 2 and value != .string and str_value.len != 0) gpa.free(@constCast(str_value));

    try target.info.setVar(gpa, scope, name, ref_id, kind, int_value, bool_value, str_value);
}

pub fn compareValues(compare: []const u8, lhs: VarValue, rhs: VarValue) bool {
    if (std.mem.eql(u8, compare, "Eq") or std.mem.eql(u8, compare, "Equal")) {
        return valuesEqual(lhs, rhs);
    }
    if (std.mem.eql(u8, compare, "Ne") or std.mem.eql(u8, compare, "NotEqual")) {
        return !valuesEqual(lhs, rhs);
    }

    const a: i64 = numericOf(lhs);
    const b: i64 = numericOf(rhs);
    if (std.mem.eql(u8, compare, "Lt") or std.mem.eql(u8, compare, "Less")) return a < b;
    if (std.mem.eql(u8, compare, "Le") or std.mem.eql(u8, compare, "LessEqual") or std.mem.eql(u8, compare, "LessOrEqual")) return a <= b;
    if (std.mem.eql(u8, compare, "Gt") or std.mem.eql(u8, compare, "Greater")) return a > b;
    if (std.mem.eql(u8, compare, "Ge") or std.mem.eql(u8, compare, "GreaterEqual") or std.mem.eql(u8, compare, "GreaterOrEqual")) return a >= b;
    return false;
}

fn numericOf(value: VarValue) i64 {
    return switch (value) {
        .int => |v| v,
        .boolean => |v| if (v) 1 else 0,
        .string => |v| std.fmt.parseInt(i64, v, 10) catch 0,
    };
}

fn valuesEqual(a: VarValue, b: VarValue) bool {
    switch (a) {
        .string => |text| return switch (b) {
            .string => |other| std.mem.eql(u8, text, other),
            else => false,
        },
        .boolean => |flag| return switch (b) {
            .boolean => |other| flag == other,
            .int => |other| @as(i64, if (flag) 1 else 0) == other,
            else => false,
        },
        .int => |number| return switch (b) {
            .int => |other| number == other,
            .boolean => |other| number == (if (other) @as(i64, 1) else 0),
            .string => |text| number == (std.fmt.parseInt(i64, text, 10) catch std.math.minInt(i64)),
        },
    }
}

pub fn calculate(store: Store, gpa: std.mem.Allocator, params: std.json.Value) !void {
    const v1 = readVar(store, field(params, "Var1"));
    const v2 = readVar(store, field(params, "Var2"));
    const op = stringField(params, "Op") orelse "Add";
    const result = field(params, "Result");
    const result_kind = varKindCode(result);

    if (std.mem.eql(u8, op, "Add") or std.mem.eql(u8, op, "Sub") or std.mem.eql(u8, op, "Mul") or std.mem.eql(u8, op, "Div")) {
        const a = numericOf(v1);
        const b = numericOf(v2);
        var value: i64 = a;
        if (std.mem.eql(u8, op, "Add")) value = a + b else if (std.mem.eql(u8, op, "Sub")) value = a - b else if (std.mem.eql(u8, op, "Mul")) value = a * b else value = if (b == 0) 0 else @divTrunc(a, b);
        if (result_kind == 1) {
            try writeVar(store, gpa, result, .{ .boolean = value != 0 });
        } else if (result_kind == 2) {
            try writeVar(store, gpa, result, .{ .string = "" });
            // String concatenation is not used by the 3.8 quest data; keep numeric formatting.
            const tmp = try std.fmt.allocPrint(gpa, "{d}", .{value});
            defer gpa.free(tmp);
            try writeVar(store, gpa, result, .{ .string = tmp });
        } else {
            try writeVar(store, gpa, result, .{ .int = value });
        }
        return;
    }
    // Unknown operators fall back to copying Var2.
    try writeVar(store, gpa, result, v2);
}

pub fn nodeFinished(
    assets: *const Assets,
    qc: *const PlayerQuestComponent,
    sibling: ?*const PlayerQuestComponent,
    quest_id: i32,
    node_id: i32,
) bool {
    if (qc.info.hasNodeHistory(quest_id, node_id)) return true;
    if (sibling) |sib| {
        if (sib.info.hasNodeHistory(quest_id, node_id)) return true;
    }
    if (qc.info.hasFinished(quest_id) or (sibling != null and sibling.?.info.hasFinished(quest_id))) return true;

    const quest = assets.story.get(quest_id) orelse return false;
    for (quest.steps, 0..) |step, index| {
        if (step.node != node_id) continue;
        // Routed steps retain legacy save indices, not chronological order.
        if (step.scene_id != 0) return false;
        if (qc.info.current == quest_id and qc.info.step > @as(i32, @intCast(index))) return true;
        if (sibling) |sib| {
            if (sib.info.current == quest_id and sib.info.step > @as(i32, @intCast(index))) return true;
        }
        return false;
    }
    return false;
}

pub fn questState(
    assets: *const Assets,
    qc: *const PlayerQuestComponent,
    sibling: ?*const PlayerQuestComponent,
    quest_id: i32,
) i32 {
    if (qc.info.hasFinished(quest_id) or (sibling != null and sibling.?.info.hasFinished(quest_id))) return 3;
    if (qc.info.current == quest_id or (sibling != null and sibling.?.info.current == quest_id)) return 2;
    _ = assets;
    return 0;
}
