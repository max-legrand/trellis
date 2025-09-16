const std = @import("std");
const builtin = @import("builtin");

const TokenType = enum {
    Bearer,
    Basic,
};
pub const RequestArgs = struct {
    method: std.http.Method,
    url: []const u8,
    token: []const u8,
    user: ?[]const u8,
    token_type: TokenType,
    body: ?[]const u8,
    extra_headers: ?[]const std.http.Header,
};

pub fn makeRequest(allocator: std.mem.Allocator, args: RequestArgs) ![]const u8 {
    var client = std.http.Client{ .allocator = allocator };
    defer client.deinit();

    const uri = try std.Uri.parse(args.url);

    var token_value: ?[]const u8 = null;
    switch (args.token_type) {
        .Basic => {
            const auth_value = try std.fmt.allocPrint(allocator, "{s}:{s}", .{ args.user.?, args.token });
            defer allocator.free(auth_value);
            const encoder = std.base64.Base64Encoder.init(std.base64.standard_alphabet_chars, '=');

            const dest = try allocator.alloc(u8, encoder.calcSize(auth_value.len));
            defer allocator.free(dest);
            const value = encoder.encode(dest, auth_value);
            token_value = try std.fmt.allocPrint(allocator, "Basic {s}", .{value});
        },
        .Bearer => {
            token_value = try std.fmt.allocPrint(allocator, "Bearer {s}", .{args.token});
        },
    }

    var request = try client.request(args.method, uri, .{});
    defer request.deinit();

    var token_allocated = false;
    if (token_value) |t| {
        request.headers.authorization = .{ .override = t };
        token_allocated = true;
    }

    if (args.extra_headers) |headers| {
        request.extra_headers = headers;
    }

    if (args.body) |b| {
        try request.sendBodyComplete(@constCast(b));
    } else {
        try request.sendBodiless();
    }

    var response = try request.receiveHead(&.{});

    var transfer_buf: [1024]u8 = undefined;
    var decompress: std.http.Decompress = undefined;
    var decompress_buf: [std.compress.flate.max_window_len]u8 = undefined;

    const reader = response.readerDecompressing(
        &transfer_buf,
        &decompress,
        &decompress_buf,
    );

    if (token_allocated) {
        allocator.free(token_value.?);
    }

    const body = try reader.allocRemaining(allocator, .unlimited);
    return body;
}

pub fn pathExists(path: []const u8) bool {
    std.fs.accessAbsolute(path, .{}) catch return false;
    return true;
}

/// Returns the platform-specific configuration directory.
/// Caller owns the returned memory.
pub fn getConfigDir(allocator: std.mem.Allocator) ![]const u8 {
    switch (builtin.os.tag) {
        .windows => {
            // %LOCALAPPDATA%  ->  C:\Users\<user>\AppData\Local
            return try std.fs.getAppDataDir(allocator, "trellis");
        },
        .linux, .macos => {
            var env = std.process.getEnvMap(allocator) catch return error.OutOfMemory;
            defer env.deinit();

            if (env.get("XDG_CONFIG_HOME")) |xdg| {
                return try allocator.dupe(u8, xdg);
            }

            const home = env.get("HOME") orelse return error.NoHomeDir;
            return try std.fs.path.join(allocator, &.{ home, ".config", "trellis" });
        },
        else => @panic("Unsupported OS"),
    }
}

pub fn openFolder(allocator: std.mem.Allocator, folder: []const u8) !void {
    var args = std.ArrayList([]const u8).empty;
    defer args.deinit(allocator);
    if (builtin.os.tag == .windows) {
        try args.appendSlice(allocator, &[_][]const u8{ "explorer.exe", folder });
    } else if (builtin.os.tag == .linux) {
        try args.appendSlice(allocator, &[_][]const u8{ "xdg-open", folder });
    } else if (builtin.os.tag == .macos) {
        try args.appendSlice(allocator, &[_][]const u8{ "open", folder });
    } else {
        @panic("Unsupported OS");
    }
    var child = std.process.Child.init(try args.toOwnedSlice(allocator), allocator);
    _ = try child.spawnAndWait();
}

// Number of leap years UP TO but NOT INCLUDING `year`.
fn numLeapYears(year: u16) u16 {
    return @divFloor((year - 1), 4) - @divFloor((year - 1), 100) + @divFloor((year - 1), 400);
}

fn isLeapYear(year: u16) bool {
    if (@mod(year, 4) != 0) return false;
    if (@mod(year, 100) != 0) {
        if (@mod(year, 400) == 0) return true;
    }
    return false;
}

const normal_year_prefix: []const u16 = &[_]u16{ 0, 31, 59, 90, 120, 151, 181, 212, 243, 273, 304, 334 };
const leap_year_prefix: []const u16 = &[_]u16{ 0, 31, 60, 91, 121, 152, 182, 213, 244, 274, 305, 335 };

pub const TimeStamp = struct {
    year: u16,
    month: u8,
    day: u8,
    hour: u8,
    minute: u8,
    second: u8,

    pub fn toUnix(self: TimeStamp) u64 {
        const leap_years = numLeapYears(self.year) - numLeapYears(1970);
        const days_years: u64 = @intCast((self.year - 1970) * 365 + leap_years);
        const days_months = if (isLeapYear(self.year)) leap_year_prefix[self.month - 1] else normal_year_prefix[self.month - 1];
        const days_total = days_years + days_months + self.day - 1;

        const day_seconds: u64 = days_total * 86400;
        const hour_seconds: u64 = @as(u64, @intCast(self.hour)) * 3600;
        const minute_seconds: u64 = @as(u64, @intCast(self.minute)) * 60;
        const second_seconds: u64 = self.second;
        const seconds = day_seconds + hour_seconds + minute_seconds + second_seconds;
        return seconds;
    }

    pub fn toString(self: TimeStamp, allocator: std.mem.Allocator, offset: i32) ![]const u8 {
        const unix: u64 = self.toUnix();
        const adj: i64 = @as(i64, @intCast(unix)) + @as(i64, @intCast(offset * 3600));
        if (adj < 0) return error.InvalidTime;
        const total_seconds: u64 = @intCast(adj);

        const total_days: u64 = total_seconds / 86400;
        const seconds_in_day: u64 = total_seconds % 86400;
        const hour: u8 = @intCast(seconds_in_day / 3600);
        const minute: u8 = @intCast((seconds_in_day % 3600) / 60);
        const second: u8 = @intCast(seconds_in_day % 60);

        // Find year
        var year: u16 = 1970 + @as(u16, @truncate(@as(u16, @intCast(total_days / 365))));
        const cumulDays = struct {
            pub fn days(y: u16) u64 {
                return @as(u64, @intCast((y - 1970) * 365)) + (numLeapYears(y) - numLeapYears(1970));
            }
        }.days;
        while (cumulDays(year) > total_days) {
            year -= 1;
        }
        while (cumulDays(year + 1) <= total_days) {
            year += 1;
        }
        const remaining_days: u64 = total_days - cumulDays(year);

        // Find month and day
        const is_leap = isLeapYear(year);
        const prefix = if (is_leap) leap_year_prefix else normal_year_prefix;
        var month: u8 = undefined;
        var day: u8 = undefined;
        var i: usize = 0;
        var found = false;
        while (i < 12) : (i += 1) {
            if (remaining_days < prefix[i]) {
                month = @intCast(i);
                const days_before = if (i == 0) @as(u64, 0) else prefix[i - 1];
                day = @intCast(remaining_days - days_before + 1);
                found = true;
                break;
            }
        }
        if (!found) {
            // Month 12
            month = 12;
            const days_before = prefix[11];
            day = @intCast(remaining_days - days_before + 1);
        }

        // 12-hour format
        const display_hour: u8 = if (hour == 0 or hour == 12) 12 else if (hour < 12) hour else hour - 12;
        const ampm = if (hour < 12) "AM" else "PM";

        return std.fmt.allocPrint(allocator, "{d:0>2}-{d:0>2}-{d:0>4} {d:0>2}:{d:0>2}:{d:0>2}{s}", .{ day, month, year, display_hour, minute, second, ampm });
    }
};

pub const TimeReturn = struct {
    timestamp: u64,
    obj: TimeStamp,
};
pub fn timeStrToUnix(time: []const u8) !TimeReturn {
    var sections = std.mem.splitSequence(u8, time, "T");
    const date_section = sections.next() orelse return error.InvalidTime;
    var time_section = sections.next() orelse return error.InvalidTime;
    if (time_section[time_section.len - 1] == 'Z') {
        time_section = time_section[0 .. time_section.len - 1];
    }
    var date_items = std.mem.splitScalar(u8, date_section, '-');
    const year = std.fmt.parseInt(u16, date_items.next() orelse return error.InvalidTime, 10) catch return error.InvalidTime;
    const month = std.fmt.parseInt(u8, date_items.next() orelse return error.InvalidTime, 10) catch return error.InvalidTime;
    const day = std.fmt.parseInt(u8, date_items.next() orelse return error.InvalidTime, 10) catch return error.InvalidTime;
    var time_items = std.mem.splitScalar(u8, time_section, ':');
    const hour = std.fmt.parseInt(u8, time_items.next() orelse return error.InvalidTime, 10) catch return error.InvalidTime;
    const minute = std.fmt.parseInt(u8, time_items.next() orelse return error.InvalidTime, 10) catch return error.InvalidTime;
    const second = std.fmt.parseInt(u8, time_items.next() orelse return error.InvalidTime, 10) catch return error.InvalidTime;

    const timestamp = TimeStamp{
        .year = year,
        .month = month,
        .day = day,
        .hour = hour,
        .minute = minute,
        .second = second,
    };

    return .{
        .timestamp = timestamp.toUnix(),
        .obj = timestamp,
    };
}
