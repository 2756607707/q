const IllustratedInfo = @This();
const std = @import("std");
const pb = @import("proto").pb;

const Allocator = std.mem.Allocator;

pub const default: IllustratedInfo = .{};
pub const data_path = "illustrated_info";

pub const Record = struct {
    illustrated_type: i32 = 0,
    id: i32 = 0,
    create_time: u32 = 0,
    num: i32 = 1,
    is_read: bool = false,
};

records: []Record = &.{},

pub fn findIndex(info: IllustratedInfo, illustrated_type: i32, id: i32) ?usize {
    if (id <= 0) return null;
    for (info.records, 0..) |record, index| {
        if (record.illustrated_type == illustrated_type and record.id == id) return index;
    }
    return null;
}

pub fn validType(value: i32) ?pb.IllustratedType {
    return std.enums.fromInt(pb.IllustratedType, value);
}

pub fn toPbEntry(record: Record) pb.IllustratedEntry {
    return .{
        .Id = record.id,
        .CreateTime = record.create_time,
        .Num = record.num,
        .IsRead = record.is_read,
    };
}

pub fn deinit(info: IllustratedInfo, gpa: Allocator) void {
    std.zon.parse.free(gpa, info);
}
