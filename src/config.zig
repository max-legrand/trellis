const std = @import("std");
const utils = @import("utils.zig");

const fieldsMap = std.StringHashMap([]const u8);

pub const Config = struct {
    base_url: []const u8,
    user: []const u8,
    exclude_statuses: [][]const u8,
    fields: [][]const u8,
    fields_custom_names: fieldsMap,
    display_order: [][]const u8,
    jira_token: []const u8,
    github_token: []const u8,
    utc_offset: i32,

    pub fn deinit(self: *Config, allocator: std.mem.Allocator) void {
        allocator.free(self.base_url);
        allocator.free(self.user);
        for (self.exclude_statuses) |status| {
            allocator.free(status);
        }
        allocator.free(self.exclude_statuses);
        for (self.fields) |field| {
            allocator.free(field);
        }
        allocator.free(self.fields);
        var it = self.fields_custom_names.iterator();
        while (it.next()) |entry| {
            allocator.free(entry.key_ptr.*);
            allocator.free(entry.value_ptr.*);
        }
        self.fields_custom_names.deinit();
        for (self.display_order) |field| {
            allocator.free(field);
        }
        allocator.free(self.display_order);
        allocator.free(self.jira_token);
        allocator.free(self.github_token);
    }

    pub fn jsonStringify(self: @This(), jws: anytype) !void {
        try jws.beginObject();
        try jws.objectField("base_url");
        try jws.write(self.base_url);

        try jws.objectField("user");
        try jws.write(self.user);

        try jws.objectField("exclude_statuses");
        try jws.beginArray();
        for (self.exclude_statuses) |status| {
            try jws.write(status);
        }
        try jws.endArray();

        try jws.objectField("fields");
        try jws.beginArray();
        for (self.fields) |field| {
            try jws.write(field);
        }
        try jws.endArray();

        try jws.objectField("fields_custom_names");
        var it = self.fields_custom_names.iterator();
        try jws.beginObject();
        while (it.next()) |entry| {
            try jws.objectField(entry.key_ptr.*);
            try jws.write(entry.value_ptr.*);
        }
        try jws.endObject();

        try jws.objectField("display_order");
        try jws.beginArray();
        for (self.display_order) |field| {
            try jws.write(field);
        }
        try jws.endArray();

        try jws.objectField("jira_token");
        try jws.write(self.github_token);

        try jws.objectField("github_token");
        try jws.write(self.github_token);

        try jws.objectField("utc_offset");
        try jws.write(self.utc_offset);

        try jws.endObject();
    }
};

const RawConfig = struct {
    base_url: []const u8,
    user: []const u8,
    exclude_statuses: [][]const u8,
    fields: [][]const u8,
    fields_custom_names: std.json.Value,
    display_order: [][]const u8,
    jira_token: []const u8,
    github_token: []const u8,
    utc_offset: i32,
};

/// Returns the absolute path to the configuration file
/// `~/.config/trellis/jira_config.json` on Unix,
/// `%LOCALAPPDATA%\trellis\jira_config.json` on Windows.
pub fn parseConfig(allocator: std.mem.Allocator) !Config {
    const config_dir = try utils.getConfigDir(allocator);
    defer allocator.free(config_dir);

    if (!utils.pathExists(config_dir)) {
        try std.fs.makeDirAbsolute(config_dir);
    }

    const config_file = try std.fs.path.join(allocator, &.{ config_dir, "config.json" });
    defer allocator.free(config_file);
    var config: Config = undefined;
    if (!utils.pathExists(config_file)) {
        const f = try std.fs.createFileAbsolute(config_file, .{});
        var default_config = Config{
            .base_url = try allocator.dupe(u8, ""),
            .user = try allocator.dupe(u8, ""),
            .exclude_statuses = try allocator.alloc([]const u8, 0),
            .fields = try allocator.alloc([]const u8, 0),
            .fields_custom_names = fieldsMap.init(allocator),
            .display_order = try allocator.alloc([]const u8, 0),
            .jira_token = try allocator.dupe(u8, ""),
            .github_token = try allocator.dupe(u8, ""),
            .utc_offset = 0,
        };
        errdefer (&default_config).deinit(allocator);
        const json = try std.json.Stringify.valueAlloc(allocator, default_config, .{});
        defer allocator.free(json);
        try f.writeAll(json);
        f.close();
        config = default_config;
    } else {
        const f = try std.fs.openFileAbsolute(config_file, .{});
        const data = try f.readToEndAlloc(allocator, std.math.maxInt(usize));
        defer allocator.free(data);
        f.close();
        const config_json: std.json.Parsed(RawConfig) = try std.json.parseFromSlice(RawConfig, allocator, data, .{});
        defer config_json.deinit();
        config = Config{
            .base_url = try allocator.dupe(u8, config_json.value.base_url),
            .exclude_statuses = try allocator.alloc([]const u8, config_json.value.exclude_statuses.len),
            .fields = try allocator.alloc([]const u8, config_json.value.fields.len),
            .user = try allocator.dupe(u8, config_json.value.user),
            .fields_custom_names = std.StringHashMap([]const u8).init(allocator),
            .display_order = try allocator.alloc([]const u8, config_json.value.display_order.len),
            .jira_token = try allocator.dupe(u8, config_json.value.jira_token),
            .github_token = try allocator.dupe(u8, config_json.value.github_token),
            .utc_offset = config_json.value.utc_offset,
        };
        errdefer (&config).deinit(allocator);
        for (config_json.value.exclude_statuses, 0..) |status, i| {
            config.exclude_statuses[i] = try allocator.dupe(u8, status);
        }
        for (config_json.value.fields, 0..) |field, i| {
            config.fields[i] = try allocator.dupe(u8, field);
        }
        for (config_json.value.display_order, 0..) |field, i| {
            config.display_order[i] = try allocator.dupe(u8, field);
        }
        var fieldsCustomNames = config_json.value.fields_custom_names.object;
        var it = fieldsCustomNames.iterator();
        while (it.next()) |entry| {
            const key = try allocator.dupe(u8, entry.key_ptr.*);
            const value = try allocator.dupe(u8, entry.value_ptr.*.string);
            try config.fields_custom_names.putNoClobber(key, value);
        }
    }
    return config;
}
