const std = @import("std");
const config = @import("config.zig");
const utils = @import("utils.zig");
const jira = @import("jira.zig");
const github = @import("github.zig");
const nc = @cImport({
    @cInclude("notcurses/notcurses.h");
});

const tabs = [_][]const u8{ "JIRA", "GITHUB" };
const TAB_W = 10;

const ViewState = enum {
    List,
    JiraDetail,
    Help,
};

const Color = struct {
    r: u8,
    g: u8,
    b: u8,
};
const SELECTED_BG_COLOR = Color{ .r = 111, .g = 78, .b = 255 };
const SELECTED_FG_COLOR = Color{ .r = 255, .g = 255, .b = 255 };
const UNSELECTED_BG_COLOR = Color{ .r = 225, .g = 225, .b = 225 };
const UNSELECTED_FG_COLOR = Color{ .r = 255, .g = 255, .b = 255 };

/// Render a loading message
pub fn renderLoading(allocator: std.mem.Allocator, tui: *Tui) !void {
    for (tui.panes.items) |p| {
        _ = nc.ncplane_destroy(p);
    }
    tui.panes.clearAndFree(allocator);
    var dimx: c_uint = 0;
    var dimy: c_uint = 0;
    _ = nc.ncplane_dim_yx(tui.stdplane, &dimy, &dimx);

    if (dimy == 0 or dimx == 0) return;

    _ = nc.ncplane_erase(tui.stdplane);

    const message = try std.fmt.allocPrintSentinel(
        allocator,
        "Loading... Please wait...",
        .{},
        0,
    );
    defer allocator.free(message);

    const y = @divFloor((dimy - 1), 2);
    const x = @divFloor((dimx - @as(c_uint, @intCast(message.len))), 2);

    _ = nc.ncplane_set_fg_rgb8(tui.stdplane, 255, 255, 255);
    _ = nc.ncplane_set_bg_default(tui.stdplane);
    _ = nc.ncplane_putnstr_yx(
        tui.stdplane,
        @as(c_int, @intCast(y)),
        @as(c_int, @intCast(x)),
        message.len,
        message.ptr,
    );

    _ = nc.notcurses_render(nc.ncplane_notcurses(tui.stdplane).?);
}

/// Wrap text to fit within a given width
fn wrapText(
    allocator: std.mem.Allocator,
    text: []const u8,
    max_width: usize,
) !std.ArrayList([]u8) {
    if (max_width == 0) return error.InvalidArgument;
    var lines = std.ArrayList([]u8).empty;
    errdefer lines.deinit(allocator);
    var it = std.mem.splitScalar(u8, text, ' ');
    var current = std.ArrayList(u8).empty;
    errdefer current.deinit(allocator);
    while (it.next()) |word| {
        if (current.items.len > 0) {
            const test_len = current.items.len + word.len + 1;
            if (test_len > max_width and current.items.len > 0) {
                try lines.append(allocator, try current.toOwnedSlice(allocator));
                current.clearAndFree(allocator);
            }
            try current.append(allocator, ' ');
            try current.appendSlice(allocator, word);
        } else {
            try current.appendSlice(allocator, word);
        }
    }
    if (current.items.len > 0) {
        try lines.append(allocator, try current.toOwnedSlice(allocator));
    }
    current.deinit(allocator);
    return lines;
}

/// Render TUI help message
fn renderHelp(allocator: std.mem.Allocator, parent: *nc.ncplane) !void {
    var dimx: c_uint = 0;
    var dimy: c_uint = 0;
    _ = nc.ncplane_dim_yx(parent, &dimy, &dimx);

    const box_width: c_uint = @max(40, @divFloor(dimx, 2));
    const box_height: c_uint = @max(10, @divFloor(dimy, 2));
    const box_x: c_int = @as(c_int, @intCast(@divFloor((dimx - box_width), 2)));
    const box_y: c_int = @as(c_int, @intCast(@divFloor((dimy - box_height), 2)));

    var opts = nc.ncplane_options{
        .y = box_y,
        .x = box_x,
        .rows = box_height,
        .cols = box_width,
        .userptr = null,
        .name = "Help",
        .resizecb = null,
        .flags = 0,
    };

    const plane = nc.ncplane_create(parent, &opts) orelse return error.PlaneFail;
    var base: nc.nccell = undefined;
    _ = nc.nccell_init(&base);
    _ = nc.nccell_load(plane, &base, " ");
    _ = nc.nccell_set_bg_rgb8(&base, 30, 30, 30);
    _ = nc.nccell_set_fg_rgb8(&base, 255, 255, 255);
    _ = nc.ncplane_set_base_cell(plane, &base);
    _ = nc.nccell_release(plane, &base);

    const border_channels: u64 = nc.ncchannels_combine(
        @as(u32, @intCast(nc.NCCHANNEL_INITIALIZER(255, 255, 255))),
        @as(u32, @intCast(nc.NCCHANNEL_INITIALIZER(30, 30, 30))),
    );
    _ = nc.ncplane_perimeter_double(plane, 0, border_channels, 0);

    const help_text =
        \\• Up/Down or j/k: move selection
        \\• g/G: jump to top/bottom of list
        \\• v: view Jira ticket details
        \\• Enter: open in browser
        \\• b: back to list
        \\• q: quit
        \\• ?: toggle help
    ;

    var y: c_int = 1;
    var line_it = std.mem.tokenizeScalar(u8, help_text, '\n');
    while (line_it.next()) |line| {
        const cstr = try std.fmt.allocPrintSentinel(allocator, "{s}", .{line}, 0);
        defer allocator.free(cstr);
        _ = nc.ncplane_putstr_yx(plane, y, 2, cstr.ptr);
        y += 1;
    }

    const footer = "Press <ESC> or 'q' to close help";
    const footer_cstr = try std.fmt.allocPrintSentinel(allocator, "{s}", .{footer}, 0);
    defer allocator.free(footer_cstr);
    _ = nc.ncplane_putnstr_yx(
        plane,
        @as(c_int, @intCast(box_height)) - 1,
        2,
        @as(usize, @intCast(box_width)) - 4,
        footer_cstr.ptr,
    );

    _ = nc.notcurses_render(nc.ncplane_notcurses(parent).?);

    var ni: nc.ncinput = undefined;
    while (true) {
        const ch = nc.notcurses_get(nc.ncplane_notcurses(parent).?, null, &ni);
        switch (ch) {
            27, 'q', 'b' => break,
            else => {},
        }
    }

    _ = nc.ncplane_destroy(plane);
    return;
}

/// Render a full page Jira ticket.
fn renderJiraDetails(
    allocator: std.mem.Allocator,
    parent: *nc.ncplane,
    ticket: jira.Ticket,
    cfg: *config.Config,
) !void {
    var dimx: c_uint = 0;
    var dimy: c_uint = 0;
    _ = nc.ncplane_dim_yx(parent, &dimy, &dimx);

    var opts = nc.ncplane_options{
        .y = 0,
        .x = 0,
        .rows = dimy,
        .cols = dimx,
        .userptr = null,
        .name = "jira_details",
        .resizecb = null,
        .flags = 0,
    };
    const plane = nc.ncplane_create(parent, &opts) orelse return error.PlaneFail;

    var base: nc.nccell = undefined;
    _ = nc.nccell_init(&base);
    _ = nc.nccell_load(plane, &base, " ");
    _ = nc.nccell_set_fg_rgb8(&base, 255, 255, 255);
    _ = nc.ncplane_set_base_cell(plane, &base);
    _ = nc.nccell_release(plane, &base);

    var border_channels: u64 = 0;
    _ = nc.ncchannels_set_fg_rgb8(&border_channels, 200, 200, 200);
    _ = nc.ncchannels_set_bg_default(&border_channels);
    _ = nc.ncplane_perimeter_rounded(plane, 0, border_channels, 0);

    var y: c_int = 1;

    if (ticket.key.len > 0) {
        const key_cstr = try std.fmt.allocPrintSentinel(allocator, "[{s}]", .{ticket.key}, 0);
        defer allocator.free(key_cstr);
        _ = nc.ncplane_putstr_yx(plane, y, 4, key_cstr.ptr);
        y += 1;
    }

    const maxw: usize = @as(usize, @intCast(dimx)) - 8;
    for (cfg.display_order) |field| {
        const value = ticket.fields.get(field) orelse "";
        if (value.len == 0) continue;

        var value_it = std.mem.splitScalar(u8, value, '\n');
        var is_first_line_of_field = true;
        while (value_it.next()) |vline| {
            var prefixed: []u8 = undefined;
            if (is_first_line_of_field) {
                is_first_line_of_field = false;
                prefixed = try std.fmt.allocPrint(allocator, "{s}: {s}", .{ field, vline });
            } else {
                prefixed = try std.fmt.allocPrint(allocator, "  {s}", .{vline});
            }
            defer allocator.free(prefixed);

            var wrapped = try wrapText(allocator, prefixed, maxw);
            defer {
                for (wrapped.items) |line| {
                    allocator.free(line);
                }
                wrapped.deinit(allocator);
            }

            for (wrapped.items, 0..) |wline, wi| {
                if (y + @as(c_int, @intCast(wi)) < @as(c_int, @intCast(dimy)) - 3) {
                    const cstr = try std.fmt.allocPrintSentinel(allocator, "{s}", .{wline}, 0);
                    defer allocator.free(cstr);
                    _ = nc.ncplane_putstr_yx(plane, y + @as(c_int, @intCast(wi)), 4, cstr.ptr);
                }
            }
            y += @as(c_int, @intCast(wrapped.items.len));
        }
        if (std.mem.eql(u8, field, "description")) {
            y += 1;
        }
    }

    const footer = "Press 'b' to go back, 'q' to quit";
    const footer_cstr = try std.fmt.allocPrintSentinel(allocator, "{s}", .{footer}, 0);
    defer allocator.free(footer_cstr);
    _ = nc.ncplane_putnstr_yx(
        plane,
        @as(c_int, @intCast(dimy)) - 2,
        4,
        @as(usize, @intCast(dimx)) - 8,
        footer_cstr.ptr,
    );

    _ = nc.notcurses_render(nc.ncplane_notcurses(parent).?);

    var ni: nc.ncinput = undefined;
    while (true) {
        const ch = nc.notcurses_get(nc.ncplane_notcurses(parent).?, null, &ni);
        switch (ch) {
            'b' => break,
            'q' => break,
            else => {},
        }
    }

    _ = nc.ncplane_destroy(plane);
    return;
}

fn drawTabBar(n: *nc.ncplane, current_tab: usize) void {
    var dimx: c_uint = 0;
    var dimy: c_uint = 0;
    _ = nc.ncplane_dim_yx(n, &dimy, &dimx);

    var bgcell: nc.nccell = undefined;
    _ = nc.nccell_init(&bgcell);
    _ = nc.nccell_load(n, &bgcell, " ");
    _ = nc.nccell_set_fg_rgb8(&bgcell, 0, 0, 0);
    _ = nc.nccell_set_bg_rgb8(&bgcell, 200, 200, 200);

    _ = nc.ncplane_cursor_move_yx(n, 0, 0);
    _ = nc.ncplane_hline(n, &bgcell, dimx);

    var x_pos: c_int = 2;
    for (tabs, 0..) |tab, i| {
        if (i == current_tab) {
            _ = nc.ncplane_set_fg_rgb8(n, 110, 90, 140);
            _ = nc.ncplane_set_bg_rgb8(n, 200, 200, 200);
            _ = nc.ncplane_set_styles(n, nc.NCSTYLE_BOLD);
        } else {
            _ = nc.ncplane_set_fg_rgb8(n, 0, 0, 0);
            _ = nc.ncplane_set_bg_rgb8(n, 200, 200, 200);
            _ = nc.ncplane_set_styles(n, nc.NCSTYLE_NONE);
        }

        _ = nc.ncplane_putstr_yx(n, 0, x_pos, tab.ptr);
        _ = nc.ncplane_set_styles(n, nc.NCSTYLE_NONE);

        _ = nc.ncplane_set_fg_rgb8(n, 0, 0, 0);
        _ = nc.ncplane_set_bg_rgb8(n, 200, 200, 200);

        if (i < tabs.len - 1) {
            _ = nc.ncplane_putstr_yx(
                n,
                0,
                x_pos + @as(c_int, @intCast(tab.len)) + 1,
                "|",
            );
            x_pos += 1;
        }
        x_pos += @as(c_int, @intCast(tab.len)) + 2;
    }

    _ = nc.nccell_release(n, &bgcell);
    _ = nc.ncplane_set_styles(n, nc.NCSTYLE_NONE);
    _ = nc.ncplane_set_fg_default(n);
    _ = nc.ncplane_set_bg_default(n);
}

fn setColorsAndBorders(base: *nc.nccell, plane: *nc.ncplane, selected: bool) void {
    if (selected) {
        _ = nc.nccell_set_bg_rgb8(
            base,
            SELECTED_BG_COLOR.r,
            SELECTED_BG_COLOR.g,
            SELECTED_BG_COLOR.b,
        );
        _ = nc.ncplane_set_fg_rgb8(
            plane,
            SELECTED_FG_COLOR.r,
            SELECTED_FG_COLOR.g,
            SELECTED_FG_COLOR.b,
        );
        _ = nc.nccell_set_fg_rgb8(
            base,
            SELECTED_FG_COLOR.r,
            SELECTED_FG_COLOR.g,
            SELECTED_FG_COLOR.b,
        );
    } else {
        _ = nc.ncplane_set_fg_rgb8(
            plane,
            UNSELECTED_FG_COLOR.r,
            UNSELECTED_FG_COLOR.g,
            UNSELECTED_FG_COLOR.b,
        );
        _ = nc.nccell_set_fg_rgb8(
            base,
            UNSELECTED_FG_COLOR.r,
            UNSELECTED_FG_COLOR.g,
            UNSELECTED_FG_COLOR.b,
        );
    }

    _ = nc.ncplane_set_base_cell(plane, base);
    nc.ncplane_erase(plane);
    _ = nc.nccell_release(plane, base);

    var border_channels: u64 = 0;
    if (selected) {
        border_channels = nc.ncchannels_combine(
            @as(u32, @intCast(nc.NCCHANNEL_INITIALIZER(
                SELECTED_FG_COLOR.r,
                SELECTED_FG_COLOR.g,
                SELECTED_FG_COLOR.b,
            ))),
            @as(u32, @intCast(nc.NCCHANNEL_INITIALIZER(
                SELECTED_BG_COLOR.r,
                SELECTED_BG_COLOR.g,
                SELECTED_BG_COLOR.b,
            ))),
        );
    } else {
        _ = nc.ncchannels_set_fg_rgb8(
            &border_channels,
            UNSELECTED_FG_COLOR.r,
            UNSELECTED_FG_COLOR.g,
            UNSELECTED_FG_COLOR.b,
        );
        _ = nc.ncchannels_set_bg_default(&border_channels);
    }
    _ = nc.ncplane_perimeter_rounded(plane, 0, border_channels, 0);
}

/// Draw a Jira ticket box.
fn drawTicketBox(
    allocator: std.mem.Allocator,
    parent: *nc.ncplane,
    ticket: jira.Ticket,
    x: c_int,
    y: c_int,
    width: c_uint,
    height: c_uint,
    selected: bool,
) !*nc.ncplane {
    var opts = nc.ncplane_options{
        .y = y,
        .x = x,
        .rows = height,
        .cols = width,
        .userptr = null,
        .name = null,
        .resizecb = null,
        .flags = 0,
    };
    const plane = nc.ncplane_create(parent, &opts) orelse return error.PlaneFail;

    var base: nc.nccell = undefined;
    _ = nc.nccell_init(&base);
    _ = nc.nccell_load(plane, &base, " ");

    setColorsAndBorders(&base, plane, selected);

    var row: c_int = 1;
    const text_maxw: usize = @as(usize, @intCast(width)) - 4;
    if (ticket.key.len > 0) {
        const key_cstr = try std.fmt.allocPrintSentinel(allocator, "{s}", .{ticket.key}, 0);
        defer allocator.free(key_cstr);
        _ = nc.ncplane_putstr_yx(plane, row, 2, key_cstr.ptr);
        row += 1;
    }
    if (ticket.fields.get("summary")) |summary| {
        var wrapped = try wrapText(allocator, summary, text_maxw);
        defer {
            for (wrapped.items) |line| allocator.free(line);
            wrapped.deinit(allocator);
        }
        const sum_row = row;
        for (wrapped.items, 0..) |sum_line, i| {
            if (sum_row + @as(c_int, @intCast(i)) < @as(c_int, @intCast(height)) - 1) {
                const sum_cstr = try std.fmt.allocPrintSentinel(allocator, "{s}", .{sum_line}, 0);
                defer allocator.free(sum_cstr);
                _ = nc.ncplane_putstr_yx(plane, sum_row + @as(c_int, @intCast(i)), 2, sum_cstr.ptr);
            }
        }
        row = sum_row + @as(c_int, @intCast(wrapped.items.len));
    }
    if (ticket.fields.get("status")) |status| {
        if (row < @as(c_int, @intCast(height)) - 1) {
            const stat_cstr = try std.fmt.allocPrintSentinel(allocator, "{s}", .{status}, 0);
            defer allocator.free(stat_cstr);
            _ = nc.ncplane_putstr_yx(plane, row, 2, stat_cstr.ptr);
            row += 1;
        }
    }
    if (ticket.fields.get("priority")) |priority| {
        if (row < @as(c_int, @intCast(height)) - 1) {
            const pri_cstr = try std.fmt.allocPrintSentinel(allocator, "{s}", .{priority}, 0);
            defer allocator.free(pri_cstr);
            _ = nc.ncplane_putstr_yx(plane, row, 2, pri_cstr.ptr);
            row += 1;
        }
    }
    return plane;
}

fn drawPRBox(
    allocator: std.mem.Allocator,
    parent: *nc.ncplane,
    pr: github.PR,
    x: c_int,
    y: c_int,
    width: c_uint,
    height: c_uint,
    selected: bool,
    cfg: *config.Config,
) !*nc.ncplane {
    var opts = nc.ncplane_options{
        .y = y,
        .x = x,
        .rows = height,
        .cols = width,
        .userptr = null,
        .name = "pr_box",
        .resizecb = null,
        .flags = nc.NCPLANE_OPTION_FIXED,
    };
    const plane = nc.ncplane_create(parent, &opts) orelse return error.PlaneFail;

    var base: nc.nccell = undefined;
    _ = nc.nccell_init(&base);
    _ = nc.nccell_load(plane, &base, " ");
    setColorsAndBorders(&base, plane, selected);

    var row: c_int = 1;
    const text_maxw: usize = @as(usize, @intCast(width)) - 4;

    const num_str = try std.fmt.allocPrintSentinel(allocator, "{s} - PR #{d}", .{ pr.repo, pr.number }, 0);
    defer allocator.free(num_str);
    _ = nc.ncplane_putstr_yx(plane, row, 2, num_str.ptr);
    row += 1;

    var wrapped_title = try wrapText(allocator, pr.title, text_maxw);
    defer {
        for (wrapped_title.items) |line| allocator.free(line);
        wrapped_title.deinit(allocator);
    }
    const title_row = row;
    for (wrapped_title.items, 0..) |tline, i| {
        if (title_row + @as(c_int, @intCast(i)) < @as(c_int, @intCast(height)) - 1) {
            const title_cstr = try std.fmt.allocPrintSentinel(allocator, "{s}", .{tline}, 0);
            defer allocator.free(title_cstr);
            _ = nc.ncplane_putstr_yx(plane, title_row + @as(c_int, @intCast(i)), 2, title_cstr.ptr);
        }
    }
    row = title_row + @as(c_int, @intCast(wrapped_title.items.len));

    const status = switch (pr.status) {
        .PENDING => "⏲  Pending",
        .REVIEWED => "✎  Reviewed",
        .APPROVED => "✓ Approved",
    };

    switch (pr.status) {
        .PENDING => {
            _ = nc.ncplane_set_fg_rgb8(plane, 245, 66, 99);
        },
        .REVIEWED => {
            _ = nc.ncplane_set_fg_rgb8(plane, 223, 160, 110);
        },
        .APPROVED => {
            _ = nc.ncplane_set_fg_rgb8(plane, 66, 245, 176);
        },
    }
    if (row < @as(c_int, @intCast(height)) - 1) {
        _ = nc.ncplane_putstr_yx(plane, row, 2, status.ptr);
        row += 1;
    }
    if (selected) {
        _ = nc.ncplane_set_fg_rgb8(plane, SELECTED_FG_COLOR.r, SELECTED_FG_COLOR.g, SELECTED_FG_COLOR.b);
    } else {
        _ = nc.ncplane_set_fg_rgb8(plane, UNSELECTED_FG_COLOR.r, UNSELECTED_FG_COLOR.g, UNSELECTED_FG_COLOR.b);
    }

    if (row < @as(c_int, @intCast(height)) - 1) {
        const timestamp_string = try pr.timestamp_obj.toString(allocator, cfg.utc_offset);
        defer allocator.free(timestamp_string);
        const timestamp_cstring = try std.fmt.allocPrintSentinel(allocator, "{s}", .{timestamp_string}, 0);
        defer allocator.free(timestamp_cstring);
        _ = nc.ncplane_putstr_yx(plane, row, 2, timestamp_cstring.ptr);
    }

    _ = nc.ncplane_set_fg_default(plane);

    return plane;
}

const CUSTOM_COLOR = 8;
const ExitStatus = enum {
    QUIT,
    REFRESH,
};

pub const TabState = struct {
    selected_jira_idx: usize = 0,
    jira_scroll_offset: usize = 0,
    selected_github_idx: usize = 0,
    github_scroll_offset: usize = 0,
    curren_tab: usize = 0,
};
const ReturnStatus = struct {
    status: ExitStatus,
    tab_state: TabState,
};
pub const Tui = struct {
    ncctx: *nc.notcurses,
    stdplane: *nc.ncplane,
    last_pressed: u32 = 0,
    last_pressed_time: i64 = 0,
    last_x: usize = 0,
    last_y: usize = 0,
    panes: std.ArrayList(*nc.ncplane),

    pub fn render(
        self: *Tui,
        allocator: std.mem.Allocator,
        tickets: []jira.Ticket,
        cfg: *config.Config,
        github_prs: []github.PR,
        tab_state: TabState,
    ) !ReturnStatus {
        if (tickets.len == 0 and github_prs.len == 0) return .{ .status = .QUIT, .tab_state = tab_state };

        var selected_jira_idx: usize = tab_state.selected_jira_idx;
        var jira_scroll_offset: usize = tab_state.jira_scroll_offset;
        var selected_github_idx: usize = tab_state.selected_github_idx;
        var github_scroll_offset: usize = tab_state.github_scroll_offset;
        var state: ViewState = .List;
        var current_tab: usize = tab_state.curren_tab;
        var previous_state: ViewState = .List;

        const content_start_y: c_int = 2;
        const box_height: c_uint = 8;
        const margin: c_int = 2;

        while (true) {
            switch (state) {
                .List => {
                    _ = nc.ncplane_erase(self.stdplane);

                    var max_x: c_uint = 0;
                    var max_y: c_uint = 0;
                    _ = nc.ncplane_dim_yx(self.stdplane, &max_y, &max_x);
                    var visible_tickets = @as(
                        usize,
                        @intCast(@divFloor((max_y - content_start_y - 1), (box_height))),
                    );
                    if (visible_tickets == 0) visible_tickets = 1;

                    if (max_y > 0 and max_x > 0) {
                        const box_width: c_uint = @divFloor((max_x * 2), 3);

                        drawTabBar(self.stdplane, current_tab);

                        if (current_tab == 0) {
                            const end_index = @min(jira_scroll_offset + visible_tickets, tickets.len);
                            for (tickets[jira_scroll_offset..end_index], 0..) |ticket, i| {
                                const absolute_index = jira_scroll_offset + i;
                                const y_pos = content_start_y + @as(c_int, @intCast(i)) * @as(c_int, @intCast(box_height));
                                try self.panes.append(allocator, try drawTicketBox(
                                    allocator,
                                    self.stdplane,
                                    ticket,
                                    margin,
                                    y_pos,
                                    box_width,
                                    box_height,
                                    (absolute_index == selected_jira_idx),
                                ));
                            }
                        } else {
                            const end_index = @min(github_scroll_offset + visible_tickets, github_prs.len);

                            for (github_prs[github_scroll_offset..end_index], 0..) |pr, i| {
                                const absolute_index = github_scroll_offset + i;
                                const y_pos = content_start_y + @as(c_int, @intCast(i)) * @as(c_int, @intCast(box_height));
                                try self.panes.append(allocator, try drawPRBox(
                                    allocator,
                                    self.stdplane,
                                    pr,
                                    margin,
                                    y_pos,
                                    box_width,
                                    box_height,
                                    (absolute_index == selected_github_idx),
                                    cfg,
                                ));
                            }
                        }

                        if (current_tab == 0) {
                            if (tickets.len > visible_tickets) {
                                if (jira_scroll_offset > 0) {
                                    _ = nc.ncplane_putstr_yx(
                                        self.stdplane,
                                        content_start_y - 1,
                                        margin + @as(c_int, @intCast(box_width)) + 1,
                                        "↑",
                                    );
                                }
                                if (jira_scroll_offset + visible_tickets < tickets.len) {
                                    const bottom_y =
                                        content_start_y + @as(c_int, @intCast(visible_tickets)) * @as(c_int, @intCast(box_height));
                                    _ = nc.ncplane_putstr_yx(
                                        self.stdplane,
                                        bottom_y,
                                        margin + @as(c_int, @intCast(box_width)) + 1,
                                        "↓",
                                    );
                                }
                            }
                        } else {
                            if (github_prs.len > visible_tickets) {
                                if (github_scroll_offset > 0) {
                                    _ = nc.ncplane_putstr_yx(
                                        self.stdplane,
                                        content_start_y - 1,
                                        margin + @as(c_int, @intCast(box_width)) + 1,
                                        "↑",
                                    );
                                }
                                if (github_scroll_offset + visible_tickets < github_prs.len) {
                                    const bottom_y =
                                        content_start_y + @as(c_int, @intCast(visible_tickets)) * @as(c_int, @intCast(box_height));
                                    _ = nc.ncplane_putstr_yx(
                                        self.stdplane,
                                        bottom_y,
                                        margin + @as(c_int, @intCast(box_width)),
                                        "↓",
                                    );
                                }
                            }
                        }

                        _ = nc.ncplane_putstr_yx(
                            self.stdplane,
                            @as(c_int, @intCast(max_y)) - 2,
                            2,
                            "Press '?' to view help, 'q' to quit",
                        );
                    }

                    _ = nc.notcurses_render(self.ncctx);

                    var ni: nc.ncinput = undefined;
                    const ch = nc.notcurses_get_nblock(self.ncctx, &ni);
                    if (ch == 0) {
                        // No input available, but we should check if terminal was resized
                        // by checking if dimensions changed
                        var current_x: c_uint = 0;
                        var current_y: c_uint = 0;
                        _ = nc.ncplane_dim_yx(self.stdplane, &current_y, &current_x);

                        // Store previous dimensions (you'll need to add these to your Tui struct)
                        if (self.last_x != current_x or self.last_y != current_y) {
                            self.last_x = current_x;
                            self.last_y = current_y;

                            // Clean up and redraw
                            for (self.panes.items) |p| {
                                _ = nc.ncplane_destroy(p);
                            }
                            self.panes.clearAndFree(allocator);
                            _ = nc.ncplane_erase(self.stdplane);
                            continue;
                        }

                        // Small delay to prevent busy waiting
                        std.Thread.sleep(50 * std.time.ns_per_ms); // 50ms delay
                        continue;
                    }

                    if (self.last_pressed == ch) {
                        const now = std.time.milliTimestamp();
                        if (now - self.last_pressed_time < 85) {
                            continue;
                        }
                    }
                    self.last_pressed = ch;
                    self.last_pressed_time = std.time.milliTimestamp();
                    switch (ch) {
                        'g' => {
                            if (current_tab == 0) {
                                selected_jira_idx = 0;
                                jira_scroll_offset = 0;
                            } else {
                                selected_github_idx = 0;
                                github_scroll_offset = 0;
                            }
                        },
                        'G' => {
                            if (current_tab == 0) {
                                selected_jira_idx = tickets.len - 1;
                                jira_scroll_offset = tickets.len - visible_tickets;
                            } else {
                                selected_github_idx = github_prs.len - 1;
                                github_scroll_offset = github_prs.len - visible_tickets;
                            }
                        },
                        'q' => {
                            return .{
                                .status = .QUIT,
                                .tab_state = tab_state,
                            };
                        },
                        'r' => {
                            for (self.panes.items) |p| {
                                _ = nc.ncplane_destroy(p);
                            }
                            self.panes.clearAndFree(allocator);
                            return .{
                                .status = .REFRESH,
                                .tab_state = .{
                                    .curren_tab = current_tab,
                                    .selected_jira_idx = selected_jira_idx,
                                    .jira_scroll_offset = jira_scroll_offset,
                                    .selected_github_idx = selected_github_idx,
                                    .github_scroll_offset = github_scroll_offset,
                                },
                            };
                        },
                        nc.NCKEY_UP, 'k' => {
                            if (current_tab == 0) {
                                if (tickets.len > 0 and selected_jira_idx > 0) {
                                    selected_jira_idx -= 1;
                                    if (selected_jira_idx < jira_scroll_offset) {
                                        jira_scroll_offset = selected_jira_idx;
                                    }
                                }
                            } else {
                                if (github_prs.len > 0 and selected_github_idx > 0) {
                                    selected_github_idx -= 1;
                                    if (selected_github_idx < github_scroll_offset) {
                                        github_scroll_offset = selected_github_idx;
                                    }
                                }
                            }
                        },
                        nc.NCKEY_DOWN, 'j' => {
                            if (current_tab == 0) {
                                if (tickets.len > 0 and selected_jira_idx < tickets.len - 1) {
                                    selected_jira_idx += 1;
                                    if (selected_jira_idx >= jira_scroll_offset + visible_tickets) {
                                        jira_scroll_offset = selected_jira_idx - visible_tickets + 1;
                                    }
                                }
                            } else {
                                if (github_prs.len > 0 and selected_github_idx < github_prs.len - 1) {
                                    selected_github_idx += 1;
                                    if (selected_github_idx >= github_scroll_offset + visible_tickets) {
                                        github_scroll_offset = selected_github_idx - visible_tickets + 1;
                                    }
                                }
                            }
                        },
                        'v' => {
                            if (current_tab == 0 and tickets.len > 0) {
                                previous_state = .List;
                                state = .JiraDetail;
                            }
                        },
                        '?' => {
                            previous_state = .List;
                            state = .Help;
                        },
                        nc.NCKEY_ENTER, '\n' => {
                            if (current_tab == 0) {
                                var base_url = cfg.base_url;
                                if (base_url.len > 0 and base_url[base_url.len - 1] == '/') {
                                    base_url = base_url[0 .. base_url.len - 1];
                                }
                                const url = try std.fmt.allocPrint(
                                    allocator,
                                    "{s}/browse/{s}",
                                    .{ base_url, tickets[selected_jira_idx].key },
                                );
                                defer allocator.free(url);
                                try utils.openFolder(allocator, url);
                            } else {
                                const pr = github_prs[selected_github_idx];
                                try utils.openFolder(allocator, pr.url);
                            }
                        },
                        'h', nc.NCKEY_LEFT => {
                            if (current_tab > 0) {
                                current_tab -= 1;
                            }
                        },
                        'l', nc.NCKEY_RIGHT => {
                            if (current_tab < tabs.len - 1) {
                                current_tab += 1;
                            }
                        },
                        else => {},
                    }

                    for (self.panes.items) |p| {
                        _ = nc.ncplane_destroy(p);
                    }
                    self.panes.clearAndFree(allocator);
                },
                .Help => {
                    try renderHelp(allocator, self.stdplane);
                    state = previous_state;
                    previous_state = .Help;
                },
                .JiraDetail => {
                    try renderJiraDetails(allocator, self.stdplane, tickets[selected_jira_idx], cfg);
                    state = .List;
                    previous_state = .JiraDetail;
                },
            }
        }
    }
};

pub fn initTui() !Tui {
    var opts: nc.notcurses_options = std.mem.zeroes(nc.notcurses_options);
    opts.flags = nc.NCOPTION_SUPPRESS_BANNERS;

    const ncctx = nc.notcurses_core_init(&opts, null);
    if (ncctx == null) return error.InitFailed;

    _ = nc.notcurses_cursor_disable(ncctx);
    _ = nc.notcurses_linesigs_enable(ncctx);

    const stdplane = nc.notcurses_stdplane(ncctx);
    if (stdplane == null) {
        _ = nc.notcurses_stop(ncctx);
        return error.StdplaneFailed;
    }

    _ = nc.ncplane_erase(stdplane);

    return Tui{
        .ncctx = ncctx.?,
        .stdplane = stdplane.?,
        .panes = std.ArrayList(*nc.ncplane).empty,
    };
}

pub fn endTui(tui: *Tui, allocator: std.mem.Allocator) void {
    tui.panes.deinit(allocator);
    _ = nc.notcurses_stop(tui.ncctx);
}
