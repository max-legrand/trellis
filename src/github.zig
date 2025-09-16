const std = @import("std");
const config = @import("config.zig");
const utils = @import("utils.zig");

const GHAPIResult = struct {
    data: struct {
        viewer: struct {
            pullRequests: struct {
                nodes: []GHPR,
            },
        },
    },
};

const GHReview = struct {
    state: []const u8,
    updatedAt: []const u8,
};

const GHPR = struct {
    id: []const u8,
    number: u64,
    title: []const u8,
    updatedAt: []const u8,
    url: []const u8,
    reviews: struct {
        nodes: []GHReview,
    },
    repository: struct {
        nameWithOwner: []const u8,
    },
};

const Status = enum {
    PENDING,
    REVIEWED,
    APPROVED,
};
pub const PR = struct {
    number: u64,
    url: []const u8,
    title: []const u8,
    timestamp: u64,
    timestamp_obj: utils.TimeStamp,
    updatedAt: []const u8,
    status: Status,
    repo: []const u8,

    pub fn deinit(self: *PR, allocator: std.mem.Allocator) void {
        allocator.free(self.url);
        allocator.free(self.title);
        allocator.free(self.updatedAt);
        allocator.free(self.repo);
    }
};

pub fn stripAnsi(allocator: std.mem.Allocator, text: []const u8) ![]u8 {
    var out = std.ArrayList(u8).empty;
    defer out.deinit(allocator);

    var i: usize = 0;
    while (i < text.len) {
        if (text[i] == 0x1b and i + 1 < text.len and text[i + 1] == '[') {
            // Skip until 'm'
            i += 2;
            while (i < text.len and text[i] != 'm') : (i += 1) {}
            if (i < text.len) i += 1; // skip 'm'
        } else {
            try out.append(allocator, text[i]);
            i += 1;
        }
    }

    return out.toOwnedSlice(allocator);
}

pub const PRResult = struct {
    map: std.StringHashMap(PR),

    pub fn init(allocator: std.mem.Allocator) PRResult {
        return .{
            .map = std.StringHashMap(PR).init(allocator),
        };
    }

    pub fn deinit(self: *PRResult, allocator: std.mem.Allocator) void {
        var iter = self.map.iterator();
        while (iter.next()) |kv| {
            kv.value_ptr.deinit(allocator);
            allocator.free(kv.key_ptr.*);
        }
        self.map.deinit();
    }
};

pub fn getPRs(allocator: std.mem.Allocator, cfg: config.Config) !PRResult {
    var pr_map = PRResult.init(allocator);

    const query =
        \\{ "query": "query { viewer { pullRequests(first: 100, states: OPEN, orderBy: {field: UPDATED_AT, direction: DESC}) { nodes { id number title url updatedAt reviews(last: 1) { nodes { state updatedAt } } repository { nameWithOwner } } } } }" }
    ;
    const pr_output = try utils.makeRequest(allocator, .{
        .method = .POST,
        .url = "https://api.github.com/graphql",
        .token = cfg.github_token,
        .token_type = .Bearer,
        .body = query,
        .user = null,
        .extra_headers = &[_]std.http.Header{
            .{ .name = "User-Agent", .value = "trellis" },
            .{ .name = "Content-Type", .value = "application/json" },
        },
    });
    defer allocator.free(pr_output);

    const prs: std.json.Parsed(GHAPIResult) = try std.json.parseFromSlice(GHAPIResult, allocator, pr_output, .{
        .ignore_unknown_fields = true,
        .parse_numbers = true,
    });
    defer prs.deinit();

    for (prs.value.data.viewer.pullRequests.nodes) |pr| {
        const key = try allocator.dupe(u8, pr.id);
        const reviews = pr.reviews.nodes;
        var state: Status = .PENDING;
        const pr_timestamp = try utils.timeStrToUnix(pr.updatedAt);
        if (reviews.len > 0) {
            const last_review = reviews[reviews.len - 1];
            if (std.mem.eql(u8, last_review.state, "APPROVED")) {
                state = .APPROVED;
            } else {
                const updated_at = try utils.timeStrToUnix(last_review.updatedAt);
                if (updated_at.timestamp >= pr_timestamp.timestamp) {
                    state = .REVIEWED;
                }
            }
        }
        const value = PR{
            .number = pr.number,
            .timestamp = pr_timestamp.timestamp,
            .updatedAt = try allocator.dupe(u8, pr.updatedAt),
            .url = try allocator.dupe(u8, pr.url),
            .title = try allocator.dupe(u8, pr.title),
            .status = state,
            .repo = try allocator.dupe(u8, pr.repository.nameWithOwner),
            .timestamp_obj = pr_timestamp.obj,
        };
        try pr_map.map.put(key, value);
    }

    return pr_map;
}
