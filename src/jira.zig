const std = @import("std");
const utils = @import("utils.zig");
const config = @import("config.zig");

const TicketResponse = struct {
    issues: []TicketRaw,
};

const Doc = struct {
    const Self = @This();
    type: []const u8,
    text: ?[]const u8 = null,
    content: ?[]Self = null,

    pub fn getText(self: *const Self, allocator: std.mem.Allocator) ![]const u8 {
        var result = std.ArrayList(u8).empty;
        if (self.content) |content| {
            for (content) |*content_block| {
                if (std.mem.eql(u8, content_block.*.type, "text")) {
                    if (content_block.text) |t| {
                        try result.appendSlice(allocator, t);
                        try result.append(allocator, '\n');
                    }
                }
                if (content_block.content != null) {
                    const recursive = try content_block.getText(allocator);
                    if (recursive.len > 0) {
                        try result.appendSlice(allocator, recursive);
                    }
                }
            }
        }
        return result.toOwnedSlice(allocator);
    }
};

pub const Ticket = struct {
    id: u64,
    key: []const u8,
    fields: std.StringHashMap([]const u8),
};
const TicketRaw = struct {
    id: u64,
    key: []const u8,
    fields: std.json.Value,
};

pub fn rawToTicket(ticket: *TicketRaw, allocator: std.mem.Allocator, nameOverrides: std.StringHashMap([]const u8)) !Ticket {
    var fields = std.StringHashMap([]const u8).init(allocator);
    var iter = ticket.fields.object.iterator();
    while (iter.next()) |entry| {
        var key: []const u8 = undefined;
        if (nameOverrides.get(entry.key_ptr.*)) |override| {
            key = try allocator.dupe(u8, override);
        } else {
            key = try allocator.dupe(u8, entry.key_ptr.*);
        }

        if (std.mem.eql(u8, key, "description")) {
            switch (entry.value_ptr.*) {
                .null => {
                    try fields.putNoClobber(key, try allocator.dupe(u8, ""));
                },
                .string => |s| {
                    if (s[s.len - 1] == '\n') {
                        try fields.putNoClobber(key, try allocator.dupe(u8, s[0 .. s.len - 1]));
                    } else {
                        try fields.putNoClobber(key, try allocator.dupe(u8, s));
                    }
                },
                .object => {
                    const parsed: std.json.Parsed(Doc) = try std.json.parseFromValue(Doc, allocator, entry.value_ptr.*, .{ .ignore_unknown_fields = true });
                    const text = try parsed.value.getText(allocator);
                    if (text[text.len - 1] == '\n') {
                        try fields.putNoClobber(key, text[0 .. text.len - 1]);
                    } else {
                        try fields.putNoClobber(key, text);
                    }
                },
                else => {
                    // unsupported description shape; store empty
                    try fields.putNoClobber(key, try allocator.dupe(u8, ""));
                },
            }
        } else {
            switch (entry.value_ptr.*) {
                .object => |o| {
                    if (o.get("name")) |name_val| {
                        try fields.putNoClobber(key, try allocator.dupe(u8, name_val.string));
                    } else if (o.get("id")) |id_val| {
                        try fields.putNoClobber(key, try allocator.dupe(u8, id_val.string));
                    } else {
                        // fallback: skip if we can't represent
                    }
                },
                .array => |a| {
                    if (a.items.len == 0) {
                        try fields.putNoClobber(key, try allocator.dupe(u8, ""));
                    } else if (a.items[0] == .object) {
                        const obj = a.items[0].object;
                        if (obj.get("name")) |name_val| {
                            try fields.putNoClobber(key, try allocator.dupe(u8, name_val.string));
                        } else if (obj.get("id")) |id_val| {
                            try fields.putNoClobber(key, try allocator.dupe(u8, id_val.string));
                        }
                    } else if (a.items[0] == .string) {
                        try fields.putNoClobber(key, try allocator.dupe(u8, a.items[0].string));
                    } else {
                        try fields.putNoClobber(key, try allocator.dupe(u8, ""));
                    }
                },
                .string => |s| {
                    try fields.putNoClobber(key, try allocator.dupe(u8, s));
                },
                else => {},
            }
        }
    }
    return Ticket{
        .id = ticket.id,
        .key = ticket.key,
        .fields = fields,
    };
}

fn constructLink(
    allocator: std.mem.Allocator,
    base_url: []const u8,
    exclude_statuses: []const []const u8,
    fields: []const []const u8,
) ![]const u8 {
    var url_bytes = std.ArrayList(u8).empty;
    defer url_bytes.deinit(allocator);
    if (base_url[base_url.len - 1] == '/') {
        try url_bytes.appendSlice(allocator, base_url[0 .. base_url.len - 1]);
    } else {
        try url_bytes.appendSlice(allocator, base_url);
    }
    try url_bytes.appendSlice(allocator, "/rest/api/3/search/jql?maxResults=5000&jql=assignee=currentUser()");
    for (exclude_statuses) |status| {
        try url_bytes.appendSlice(allocator, "%20AND%20statusCategory!=");
        if (std.mem.indexOfScalar(u8, status, ' ') != null) {
            try url_bytes.append(allocator, '"');
            const space_count = std.mem.count(u8, status, " ");

            const output_buffer = try allocator.alloc(u8, status.len + (space_count * 2));
            defer allocator.free(output_buffer);
            _ = std.mem.replace(u8, status, " ", "%20", output_buffer);

            try url_bytes.appendSlice(allocator, output_buffer);
            try url_bytes.append(allocator, '"');
        } else {
            try url_bytes.appendSlice(allocator, status);
        }
    }

    if (fields.len > 0) {
        try url_bytes.appendSlice(allocator, "&fields=");
        for (fields, 0..) |field, i| {
            if (i > 0) {
                try url_bytes.append(allocator, ',');
            }
            try url_bytes.appendSlice(allocator, field);
        }
    }

    return url_bytes.toOwnedSlice(allocator);
}

pub const TicketReturn = struct {
    tickets: []Ticket,
    memory: std.json.Parsed(TicketResponse),

    pub fn deinit(self: *const TicketReturn) void {
        for (self.tickets) |*ticket| {
            ticket.fields.deinit();
        }
        self.memory.deinit();
    }
};

pub fn fetchTickets(allocator: std.mem.Allocator, cfg: config.Config) !TicketReturn {
    var envmap = try std.process.getEnvMap(allocator);
    defer envmap.deinit();

    const jira_token = cfg.jira_token;

    const my_issues_link = try constructLink(
        allocator,
        cfg.base_url,
        cfg.exclude_statuses,
        cfg.fields,
    );
    const raw_tickets = try utils.makeRequest(allocator, .{
        .method = .GET,
        .url = my_issues_link,
        .token = jira_token,
        .user = cfg.user,
        .token_type = .Basic,
        .body = null,
        .extra_headers = null,
    });

    const tickets: std.json.Parsed(TicketResponse) = try std.json.parseFromSlice(
        TicketResponse,
        allocator,
        raw_tickets,
        .{
            .ignore_unknown_fields = true,
        },
    );

    var tickets_list = std.ArrayList(Ticket).empty;
    defer tickets_list.deinit(allocator);
    for (tickets.value.issues) |*raw_ticket| {
        try tickets_list.append(allocator, try rawToTicket(raw_ticket, allocator, cfg.fields_custom_names));
    }

    const return_value = TicketReturn{
        .tickets = try tickets_list.toOwnedSlice(allocator),
        .memory = tickets,
    };
    return return_value;
}
