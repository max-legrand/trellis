const std = @import("std");
const zlog = @import("zlog");
const config = @import("config.zig");
const github = @import("github.zig");
const utils = @import("utils.zig");
const expect = std.testing.expect;

test "Time string to unix" {
    zlog.info("[TEST] Time string to unix", .{});
    const example_time = "2025-09-02T21:28:04Z";
    const uinx = try utils.timeStrToUnix(example_time);
    // Assert the unix timestamp is correct.
    const expected_unix = 1756848484;
    try expect(uinx.timestamp == expected_unix);
    zlog.info("Got={d}, expected={d}", .{ uinx.timestamp, expected_unix });
    zlog.info("[DONE] Time string to unix", .{});
}

test "Timestamp to string" {
    const timestamp = utils.TimeStamp{
        .year = 2025,
        .month = 9,
        .day = 10,
        .hour = 21,
        .minute = 28,
        .second = 4,
    };
    var string = try timestamp.toString(std.testing.allocator, -5);
    var expected = "10-09-2025 04:28:04PM";
    std.debug.print("expected: {s}, got: {s}\n", .{ expected, string });
    try expect(std.mem.eql(u8, string, expected));
    std.testing.allocator.free(string);

    string = try timestamp.toString(std.testing.allocator, 5);
    defer std.testing.allocator.free(string);
    expected = "11-09-2025 02:28:04AM";
    std.debug.print("expected: {s}, got: {s}\n", .{ expected, string });
    try expect(std.mem.eql(u8, string, expected));
}
