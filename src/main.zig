const std = @import("std");
const sort = @import("sort");
const config = @import("config.zig");
const utils = @import("utils.zig");
const jira = @import("jira.zig");
const tui = @import("tui.zig");
const github = @import("github.zig");

fn compare(a: github.PR, b: github.PR) i8 {
    if (a.timestamp < b.timestamp) return 1;
    if (a.timestamp > b.timestamp) return -1;
    return 0;
}

const RenderItems = struct {
    tickets: jira.TicketReturn,
    prs: []github.PR,
};

fn fetchRenderItems(allocator: std.mem.Allocator, cfg: config.Config) !RenderItems {
    const tickets = try jira.fetchTickets(allocator, cfg);
    var prs = try github.getPRs(allocator, cfg);
    var pr_list = std.ArrayList(github.PR).empty;
    var iter = prs.map.iterator();
    while (iter.next()) |entry| {
        try pr_list.append(allocator, entry.value_ptr.*);
    }
    const pr_items = try pr_list.toOwnedSlice(allocator);
    try sort.powersort(github.PR, pr_items, compare);
    return .{
        .tickets = tickets,
        .prs = pr_items,
    };
}

pub fn main() !void {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const allocator = arena.allocator();

    var args = std.process.args();
    defer args.deinit();

    var init = false;
    var open = false;
    var txt = false;
    const more = args.skip();
    if (more) {
        const subcommand = args.next() orelse "";
        if (std.mem.eql(u8, subcommand, "init")) {
            init = true;
        } else if (std.mem.eql(u8, subcommand, "open")) {
            open = true;
        } else if (std.mem.eql(u8, subcommand, "txt")) {
            txt = true;
        }
    }

    var cfg = try config.parseConfig(allocator);
    defer cfg.deinit(allocator);

    var tui_inst = try tui.initTui();
    defer tui.endTui(&tui_inst, allocator);
    if (!txt and !init and !open) {
        try tui.renderLoading(allocator, &tui_inst);
    }

    var items = try fetchRenderItems(allocator, cfg);
    var tickets = items.tickets;
    var pr_items = items.prs;

    if (init) {
        return;
    }
    if (open) {
        const config_dir = try utils.getConfigDir(allocator);
        defer allocator.free(config_dir);
        try utils.openFolder(allocator, config_dir);
        return;
    }
    if (txt) {
        if (tickets.tickets.len > 0) {
            std.debug.print("-----------------------------------\n", .{});
            std.debug.print("JIRA\n", .{});
            std.debug.print("-----------------------------------\n", .{});

            for (tickets.tickets) |ticket| {
                std.debug.print("===================================\n", .{});
                const summary = ticket.fields.get("summary") orelse "";
                std.debug.print("{s}\n", .{summary});
                for (cfg.display_order) |field| {
                    if (std.mem.eql(u8, field, "summary")) continue;
                    const key_value = field;
                    const upper_key = &[_]u8{std.ascii.toUpper(key_value[0])};
                    const value = ticket.fields.get(field) orelse "";
                    std.debug.print("{s}{s}: {s}\n", .{ upper_key, key_value[1..], value });
                }
                std.debug.print("===================================\n", .{});
            }
        }
        const gh_count = pr_items.len;
        if (gh_count > 0) {
            std.debug.print("-----------------------------------\n", .{});
            std.debug.print("GITHUB\n", .{});
            std.debug.print("-----------------------------------\n", .{});
            for (pr_items) |entry| {
                std.debug.print("===================================\n", .{});
                std.debug.print("{s} - PR#{d}\n", .{ entry.repo, entry.number });
                std.debug.print("{s}\n", .{entry.title});
                switch (entry.status) {
                    .PENDING => {
                        std.debug.print("⏳Pending\n", .{});
                    },
                    .REVIEWED => {
                        std.debug.print("👁 Reviewed\n", .{});
                    },
                    .APPROVED => {
                        std.debug.print("✔ Approved\n", .{});
                    },
                }
                const timestamp_string = try entry.timestamp_obj.toString(allocator, cfg.utc_offset);
                defer allocator.free(timestamp_string);
                std.debug.print("Updated at: {s}\n", .{timestamp_string});
                std.debug.print("===================================\n", .{});
            }
        }
        return;
    }

    var render = true;
    var tab_state = tui.TabState{};
    while (render) {
        const result =
            try tui_inst.render(
                allocator,
                tickets.tickets,
                &cfg,
                pr_items,
                tab_state,
            );
        switch (result.status) {
            .QUIT => render = false,
            .REFRESH => {
                try tui.renderLoading(allocator, &tui_inst);
                items = try fetchRenderItems(allocator, cfg);
                tickets = items.tickets;
                pr_items = items.prs;
                tab_state = result.tab_state;
                // Reset current cursor position
                tab_state.github_scroll_offset = 0;
                tab_state.jira_scroll_offset = 0;
                tab_state.selected_github_idx = 0;
                tab_state.selected_jira_idx = 0;
            },
        }
    }
}
