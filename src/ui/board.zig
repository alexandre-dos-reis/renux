//! The agent board: every pane on every host as a card in one of four columns, by what the
//! program in it reports: Idle, Running, Attention (it needs you, or it failed) and Done (it
//! finished and its pane hasn't been looked at since; after that it is Idle).
//! Cards move between columns as programs change state, and a click on one goes to its pane.
const std = @import("std");
const gtk = @import("gtk");
const gobject = @import("gobject");
const glib = @import("glib");
const gdk = @import("gdk");
const graphene = @import("graphene");
const wayland = @import("../platform/wayland.zig");
const app_mod = @import("../app/app.zig");
const settings = @import("../settings/settings.zig");
const blockicon = @import("../icons/blockicon.zig");
const icons = @import("../icons/icons.zig");
const programs = @import("../icons/programs.zig");
const art = @import("../settings/settings_art.zig");
const TermView = @import("../terminal/termview.zig").TermView;
const keys = @import("../terminal/keys.zig");

const gpa = std.heap.c_allocator;

const Column = enum(usize) { idle, running, attention, done };
const column_names = [_][:0]const u8{ "Idle", "Running", "Attention", "Done" };
const column_empty = [_][:0]const u8{ "No idle agents", "Nothing is running", "Nothing needs you", "Nothing has finished" };

const Card = struct {
    board: *Board,
    host: *app_mod.Host,
    session_id: [:0]u8,
    window_id: [:0]u8,
    block_id: [:0]u8,
    button: *gtk.Button,
    icon_slot: *gtk.Box,
    title: *gtk.Label,
    chip: *gtk.Label,
    message: *gtk.Label,
    where: *gtk.Label,
    since: *gtk.Label,
    progress: *gtk.ProgressBar,
    column: ?Column = null,
    /// Set when the card changed column in the last pass, for it to arrive with a small move.
    moved: bool = false,
    /// When its status last changed, to put the latest first.
    since_us: i64 = 0,
    /// Where its host and its session come in the sidebar's order, and the session's name.
    host_rank: usize = 0,
    session_rank: usize = 0,
    session_label: [96]u8 = undefined,
    session_label_len: usize = 0,
    /// What the icon was drawn for, so it is only made again when that changes.
    icon_key: u64 = 0,
    seen: bool = true,

    fn free(c: *Card) void {
        c.button.as(gobject.Object).unref();
        gpa.free(c.session_id);
        gpa.free(c.window_id);
        gpa.free(c.block_id);
        gpa.destroy(c);
    }
};

pub const Board = struct {
    app: *app_mod.App,
    revealer: *gtk.Revealer,
    lists: [4]*gtk.Box = undefined,
    counts: [4]*gtk.Label = undefined,
    /// The four columns side by side, with a divider to drag in each gap between them.
    columns: *gtk.Widget = undefined,
    column_cards: [4]*gtk.Widget = undefined,
    /// The line shown on a divider under the pointer or being dragged, and which divider.
    line: *gtk.Widget = undefined,
    line_at: usize = 0,
    /// The divider being dragged, and where its column edge was when the drag began.
    resizing: ?usize = null,
    drag_from: f64 = 0,
    /// Where each column was last put, left edge and width, for the dividers between them.
    placed: [4][2]f64 = @splat(.{ 0, 0 }),
    empties: [4]*gtk.Widget = undefined,
    /// What each column's list holds now, as a hash of its rows in order, so a list is only
    /// laid out again when its rows or their order change.
    laid_out: [4]u64 = .{ 0, 0, 0, 0 },
    cards: std.ArrayList(*Card) = .empty,
    /// The whole board, which holds the keyboard itself when there is no card to hold it.
    page: *gtk.Widget = undefined,
    /// The card the keyboard is on, moved with h, j, k and l.
    cursor: ?*Card = null,
    take_idle: c_uint = 0,
    refresh_source: c_uint = 0,
    clock: c_uint = 0,

    pub fn create(a: *app_mod.App) *Board {
        const b = gpa.create(Board) catch @panic("out of memory");
        b.* = .{ .app = a, .revealer = gtk.Revealer.new() };
        b.revealer.setTransitionType(.crossfade);
        b.revealer.setTransitionDuration(160);

        const page = gtk.Box.new(.vertical, 12);
        page.as(gtk.Widget).addCssClass("board");
        page.as(gtk.Widget).setFocusable(1);
        b.page = page.as(gtk.Widget);

        // The columns are as wide as their dividers say, which a box can't do, so it gets a
        // layout of its own.
        const columns = gtk.Box.new(.horizontal, 0);
        b.columns = columns.as(gtk.Widget);
        b.columns.setLayoutManager(gtk.CustomLayout.new(null, &measureColumns, &allocateColumns).as(gtk.LayoutManager));
        gobject.Object.setData(b.columns.as(gobject.Object), "renux-board", b);
        b.columns.setVexpand(1);
        inline for (comptime std.enums.values(Column), 0..) |col, i| {
            const column = gtk.Box.new(.vertical, 8);
            column.as(gtk.Widget).addCssClass("board-column");
            const top = gtk.Box.new(.horizontal, 8);
            top.as(gtk.Widget).addCssClass("board-column-head");
            top.append(switch (col) {
                .idle => art.status(.idle),
                .running => art.status(.working),
                .attention => art.status(.blocked),
                .done => art.status(.done),
            });
            const name = gtk.Label.new(column_names[i].ptr);
            name.as(gtk.Widget).addCssClass("board-column-title");
            name.setXalign(0);
            name.setEllipsize(.end);
            name.as(gtk.Widget).setHexpand(1);
            top.append(name.as(gtk.Widget));
            b.counts[i] = gtk.Label.new("0");
            b.counts[i].as(gtk.Widget).addCssClass("board-count");
            top.append(b.counts[i].as(gtk.Widget));
            column.append(top.as(gtk.Widget));

            const empty = gtk.Label.new(column_empty[i].ptr);
            empty.as(gtk.Widget).addCssClass("board-empty");
            // On more lines in a narrow column, which is then no wider for it.
            empty.setWrap(1);
            empty.setJustify(.center);
            b.empties[i] = empty.as(gtk.Widget);
            b.lists[i] = gtk.Box.new(.vertical, 8);
            const inner = gtk.Box.new(.vertical, 0);
            inner.append(b.lists[i].as(gtk.Widget));
            inner.append(b.empties[i]);
            const scroller = gtk.ScrolledWindow.new();
            scroller.setPolicy(.never, .external);
            scroller.as(gtk.Widget).setVexpand(1);
            scroller.setChild(inner.as(gtk.Widget));
            column.append(scroller.as(gtk.Widget));
            columns.append(column.as(gtk.Widget));
            b.column_cards[i] = column.as(gtk.Widget);
        }
        // A line between two columns while the pointer is on their divider or dragging it, as
        // between two panes.
        const line = gtk.Box.new(.horizontal, 0);
        line.as(gtk.Widget).addCssClass("divider-line");
        line.as(gtk.Widget).setCanTarget(0);
        columns.append(line.as(gtk.Widget));
        b.line = line.as(gtk.Widget);
        const drag = gtk.GestureDrag.new();
        _ = gtk.GestureDrag.signals.drag_begin.connect(drag, *Board, &dividerBegin, b, .{});
        _ = gtk.GestureDrag.signals.drag_update.connect(drag, *Board, &dividerUpdate, b, .{});
        _ = gtk.GestureDrag.signals.drag_end.connect(drag, *Board, &dividerEnd, b, .{});
        _ = gtk.Gesture.signals.cancel.connect(drag, *Board, &dividerCancel, b, .{});
        b.columns.addController(drag.as(gtk.EventController));
        const motion = gtk.EventControllerMotion.new();
        _ = gtk.EventControllerMotion.signals.motion.connect(motion, *Board, &hover, b, .{});
        _ = gtk.EventControllerMotion.signals.leave.connect(motion, *Board, &hoverLeft, b, .{});
        b.columns.addController(motion.as(gtk.EventController));
        _ = gtk.Widget.signals.map.connect(b.columns, *Board, &columnsMapped, b, .{});
        // The columns take all the height; the buttons that group the cards float over them,
        // shared with the overview (`group_foot.zig`).
        page.append(columns.as(gtk.Widget));
        b.revealer.setChild(page.as(gtk.Widget));
        return b;
    }

    pub fn widget(b: *Board) *gtk.Widget {
        return b.revealer.as(gtk.Widget);
    }

    pub fn shown(b: *Board) bool {
        return b.revealer.getRevealChild() != 0;
    }

    pub fn toggle(b: *Board) void {
        b.show(!b.shown());
    }

    pub fn show(b: *Board, on: bool) void {
        if (on == b.shown()) return;
        if (on) {
            b.refresh();
            // "4 min" under each card is kept up to date while the board is open.
            b.clock = glib.timeoutAddSeconds(20, &ticked, b);
        } else if (b.clock != 0) {
            _ = glib.Source.remove(b.clock);
            b.clock = 0;
        }
        // Hidden, the board lets the pointer through to the panes under it.
        b.widget().setCanTarget(@intFromBool(on));
        b.revealer.setRevealChild(@intFromBool(on));
        b.app.footChanged();
        // The keyboard comes with it, once its cards are on screen to take it.
        if (on and b.take_idle == 0) b.take_idle = glib.idleAdd(&takeKeyboardLater, b);
    }

    fn takeKeyboardLater(data: ?*anyopaque) callconv(.c) c_int {
        const b: *Board = @ptrCast(@alignCast(data.?));
        b.take_idle = 0;
        if (b.shown()) b.takeKeyboard();
        return 0;
    }

    /// Puts the keyboard on a card: the one it was on last, or else the first of whichever
    /// column most wants looking at. With no cards the board itself holds it, so Escape
    /// still closes.
    fn takeKeyboard(b: *Board) void {
        if (b.cursor) |c| if (c.column != null) return b.focusCard(c, false);
        var buf: [256]*Card = undefined;
        for ([_]Column{ .attention, .done, .running, .idle }) |col| {
            const in = b.cardsIn(col, &buf);
            if (in.len > 0) return b.focusCard(in[0], false);
        }
        b.cursor = null;
        _ = b.page.grabFocus();
    }

    /// `ring` shows the outline that marks the card: wanted once keys are moving it.
    fn focusCard(b: *Board, c: *Card, ring: bool) void {
        b.cursor = c;
        if (ring) b.app.window.as(gtk.Window).setFocusVisible(1);
        _ = c.button.as(gtk.Widget).grabFocus();
    }

    /// A column's cards from top to bottom, as they are laid out.
    fn cardsIn(b: *Board, col: Column, buf: []*Card) []*Card {
        var n: usize = 0;
        var child = b.lists[@backingInt(col)].as(gtk.Widget).getFirstChild();
        while (child) |w| : (child = w.getNextSibling()) {
            if (n == buf.len) break;
            for (b.cards.items) |c| if (c.button.as(gtk.Widget) == w) {
                buf[n] = c;
                n += 1;
                break;
            };
        }
        return buf[0..n];
    }

    /// A key while the board is open, which the window hears first: h and l change column, j and k move within one, Ctrl+D
    /// and Ctrl+U jump, g and G go to a column's ends, Enter goes to the card's pane and
    /// Escape goes back to the panes. True when the key was one of these.
    pub fn handleKey(b: *Board, keyval: c_uint, mods: u4) bool {
        if (!b.shown()) return false;
        var buf: [256]*Card = undefined;
        const at = b.cursor;
        const col: ?Column = if (at) |c| c.column else null;
        const in: []*Card = if (col) |k| b.cardsIn(k, &buf) else &.{};
        const index: ?usize = if (at) |c| std.mem.indexOfScalar(*Card, in, c) else null;
        if (mods == keys.ctrl) {
            switch (keyval) {
                'd', 'D' => b.step(in, index, 3),
                'u', 'U' => b.step(in, index, -3),
                else => return false,
            }
            return true;
        }
        if (mods & ~@as(u4, keys.shift) != 0) return false;
        switch (keyval) {
            'j', 0xff54 => b.step(in, index, 1),
            'k', 0xff52 => b.step(in, index, -1),
            'g', 0xff50 => b.step(in, index, -@as(isize, @intCast(in.len))),
            'G', 0xff57 => b.step(in, index, @intCast(in.len)),
            'h', 0xff51 => b.across(col, index, -1),
            'l', 0xff53 => b.across(col, index, 1),
            0xff0d, 0xff8d, ' ' => if (at) |c| open(c),
            0xff1b, 'q' => b.app.showBoard(false),
            else => return false,
        }
        return true;
    }

    /// Moves the keyboard `by` cards down its column, stopping at the ends.
    fn step(b: *Board, in: []*Card, index: ?usize, by: isize) void {
        const i = index orelse return b.takeKeyboard();
        if (in.len == 0) return;
        const to = std.math.clamp(@as(isize, @intCast(i)) + by, 0, @as(isize, @intCast(in.len - 1)));
        b.focusCard(in[@intCast(to)], true);
    }

    /// Moves the keyboard to the next column that has cards, left or right, onto the card as
    /// far down as the one it leaves.
    fn across(b: *Board, col: ?Column, index: ?usize, dir: isize) void {
        const from = col orelse return b.takeKeyboard();
        var buf: [256]*Card = undefined;
        var k: isize = @as(isize, @intCast(@backingInt(from))) + dir;
        while (k >= 0 and k < 4) : (k += dir) {
            const in = b.cardsIn(@fromBackingInt(@intCast(@as(usize, @intCast(k)))), &buf);
            if (in.len == 0) continue;
            return b.focusCard(in[@min(index orelse 0, in.len - 1)], true);
        }
    }

    /// Puts the cards in one run per column, or under the name of the session or host each
    /// is in.
    pub fn setGrouping(b: *Board, want: settings.Grouping) void {
        if (want == settings.current.board_grouping) return;
        settings.current.board_grouping = want;
        settings.save();
        b.refresh();
    }

    // The dividers between the columns, dragged as the ones between panes are.

    const gap: f64 = 10;
    /// No column is dragged narrower than this, or than what it holds needs. A window too
    /// narrow for four of these has them as narrow as what they hold lets them be.
    const narrowest: f64 = 150;

    fn splits() [3]*f64 {
        const s = &settings.current;
        return .{ &s.board_split_1, &s.board_split_2, &s.board_split_3 };
    }

    /// Where the middle of a divider's gap is, across the columns.
    fn dividerX(b: *Board, i: usize) f64 {
        return b.placed[i][0] + b.placed[i][1] + gap / 2;
    }

    fn dividerAt(b: *Board, x: f64) ?usize {
        for (0..3) |i| if (@abs(x - b.dividerX(i)) <= gap / 2 + 3) return i;
        return null;
    }

    fn hover(_: *gtk.EventControllerMotion, x: f64, _: f64, b: *Board) callconv(.c) void {
        if (b.resizing != null) return;
        const at = b.dividerAt(x);
        b.columns.setCursorFromName(if (at != null) "col-resize" else null);
        b.showLine(at);
    }

    fn hoverLeft(_: *gtk.EventControllerMotion, b: *Board) callconv(.c) void {
        if (b.resizing == null) b.showLine(null);
    }

    /// Shows the line on one divider, or fades it out. It keeps its last place while it fades.
    fn showLine(b: *Board, at: ?usize) void {
        if (at) |i| {
            if (b.line_at != i) {
                b.line_at = i;
                b.columns.queueAllocate();
            }
            b.line.addCssClass("shown");
        } else b.line.removeCssClass("shown");
    }

    fn dividerBegin(g: *gtk.GestureDrag, x: f64, _: f64, b: *Board) callconv(.c) void {
        b.resizing = b.dividerAt(x);
        const i = b.resizing orelse {
            _ = g.as(gtk.Gesture).setState(.denied);
            return;
        };
        _ = g.as(gtk.Gesture).setState(.claimed);
        b.drag_from = b.placed[i][0] + b.placed[i][1];
    }

    /// Moves the divider being dragged with the pointer. The two columns beside it share the
    /// change; the others stay as they are.
    fn dividerUpdate(_: *gtk.GestureDrag, dx: f64, _: f64, b: *Board) callconv(.c) void {
        const i = b.resizing orelse return;
        const room = @as(f64, @floatFromInt(b.columns.getWidth())) - 3 * gap;
        if (room <= 0) return;
        // Each of the two columns keeps the least it can be.
        const least = b.leasts(room);
        const lowest = b.placed[i][0] + least[i];
        const highest = b.placed[i + 1][0] + b.placed[i + 1][1] - least[i + 1] - gap;
        if (highest < lowest) return;
        const edge = std.math.clamp(b.drag_from + dx, lowest, highest);
        // The column's right edge without the gaps before it, as a part of the room there is.
        splits()[i].* = (edge - gap * @as(f64, @floatFromInt(i))) / room;
        b.columns.queueAllocate();
    }

    fn dividerEnd(_: *gtk.GestureDrag, _: f64, _: f64, b: *Board) callconv(.c) void {
        b.dividerDone();
    }

    /// The drag was taken away and no end follows: the columns stay where they were let go.
    fn dividerCancel(_: *gtk.GestureDrag, _: ?*gdk.EventSequence, b: *Board) callconv(.c) void {
        b.dividerDone();
    }

    /// Development: drags a divider `dx` to the side and leaves the line on it, as the pointer
    /// does while it is held.
    pub fn simulateDivider(b: *Board, i: usize, dx: f64) void {
        if (i > 2) return;
        b.resizing = i;
        b.drag_from = b.placed[i][0] + b.placed[i][1];
        dividerUpdate(undefined, dx, 0, b);
        b.resizing = null;
        b.showLine(i);
        settings.save();
    }

    fn dividerDone(b: *Board) void {
        if (b.resizing == null) return;
        b.resizing = null;
        b.showLine(null);
        b.columns.setCursorFromName(null);
        settings.save();
    }

    /// The least width each column can be given in `room`: what it holds needs, and no less
    /// than `narrowest` while there is room for four that wide.
    fn leasts(b: *Board, room: f64) [4]f64 {
        var out: [4]f64 = undefined;
        var roomy: f64 = 0;
        for (&out, b.column_cards) |*o, card| {
            var minimum: c_int = 0;
            card.measure(.horizontal, -1, &minimum, null, null, null);
            o.* = @floatFromInt(minimum);
            roomy += @max(o.*, narrowest);
        }
        if (roomy <= room) for (&out) |*o| {
            o.* = @max(o.*, narrowest);
        };
        return out;
    }

    /// Puts the columns where the dividers are, each no narrower than it can be, and the line
    /// on the divider it was last shown for.
    fn place(b: *Board, width: c_int, height: c_int) void {
        const room = @as(f64, @floatFromInt(width)) - 3 * gap;
        var edges: [5]f64 = .{ 0, 0, 0, 0, room };
        for (splits(), 1..) |s, i| edges[i] = @round(s.* * room);
        const least = b.leasts(room);
        var least_after: f64 = least[0] + least[1] + least[2] + least[3];
        for (0..4) |i| {
            const need = least[i];
            least_after -= need;
            // Wide enough itself, and leaving the columns after it the room they need.
            if (i < 3) edges[i + 1] = @max(edges[i] + need, @min(edges[i + 1], room - least_after));
            const x = edges[i] + gap * @as(f64, @floatFromInt(i));
            b.placed[i] = .{ x, @max(1, edges[i + 1] - edges[i]) };
            var at: gtk.Allocation = .{ .f_x = @intFromFloat(x), .f_y = 0, .f_width = @intFromFloat(b.placed[i][1]), .f_height = height };
            b.column_cards[i].sizeAllocate(&at, -1);
        }
        const inset: c_int = 10;
        var at: gtk.Allocation = .{ .f_x = @intFromFloat(@round(b.dividerX(b.line_at) - 1.5)), .f_y = inset, .f_width = 3, .f_height = @max(1, height - 2 * inset) };
        b.line.sizeAllocate(&at, -1);
        // What the desktop blurs behind the columns follows them.
        if (b.shown()) b.app.frost();
    }

    /// The columns are on screen. When the board is asked for they are not there yet to be
    /// named, so the desktop is told what to blur behind them now, without waiting for
    /// something in the window to be laid out or drawn again.
    fn columnsMapped(_: *gtk.Widget, b: *Board) callconv(.c) void {
        b.app.frost();
    }

    /// The columns as parts for the desktop to blur behind, when the window has no background
    /// and each column lies on the desktop like a pane.
    pub fn frostParts(b: *Board, target: *gtk.Widget, dx: f64, dy: f64, out: *std.ArrayList(wayland.Part)) void {
        for (b.column_cards) |card| {
            var at: graphene.Rect = undefined;
            if (card.getMapped() == 0 or card.computeBounds(target, &at) == 0) continue;
            out.append(gpa, .{ .x = at.f_origin.f_x + dx, .y = at.f_origin.f_y + dy, .w = at.f_size.f_width, .h = at.f_size.f_height, .radius = 11 }) catch return;
        }
    }

    fn ticked(data: ?*anyopaque) callconv(.c) c_int {
        const b: *Board = @ptrCast(@alignCast(data.?));
        b.refresh();
        return 1;
    }

    /// Something a program reports changed; the board catches up on the next idle moment.
    pub fn changed(b: *Board) void {
        if (!b.shown() or b.refresh_source != 0) return;
        b.refresh_source = glib.idleAdd(&refreshLater, b);
    }

    fn refreshLater(data: ?*anyopaque) callconv(.c) c_int {
        const b: *Board = @ptrCast(@alignCast(data.?));
        b.refresh_source = 0;
        b.refresh();
        return 0;
    }

    /// A host is gone: its cards go at once, since each holds a pointer to it.
    pub fn hostRemoved(b: *Board) void {
        b.refresh();
    }

    /// Brings the cards in line with what every pane reports now: new panes get a card, a
    /// pane that closed loses its card, and a card whose program changed state moves column.
    pub fn refresh(b: *Board) void {
        for (b.cards.items) |c| c.seen = false;
        var rank: usize = 0;
        for (b.app.hosts.items, 1..) |h, host_rank| {
            const s = h.server;
            for (s.sessions.items) |session| {
                rank += 1;
                const v = s.sessionView(session.id) orelse continue;
                for (v.windows) |w| for (w.layers) |l| for (l.blocks) |blk| {
                    if (!blk.isTerminal()) continue;
                    // Only agents are on the board: a pane that reports a status, or runs a
                    // program known to be one. Plain shells and editors stay off it.
                    const info = s.blockInfo(blk.id) orelse continue;
                    if (!info.has_status and !programs.isAgent(info.program)) continue;
                    const c = b.cardFor(h, session.id, w.id, blk.id) orelse continue;
                    c.seen = true;
                    c.host_rank = host_rank;
                    c.session_rank = rank;
                    b.fill(c, if (session.label.len > 0) session.label else "session");
                };
            }
        }
        var i: usize = 0;
        while (i < b.cards.items.len) {
            const c = b.cards.items[i];
            if (c.seen) {
                i += 1;
                continue;
            }
            if (c.button.as(gtk.Widget).getParent()) |parent| @as(*gtk.Box, @ptrCast(parent)).remove(c.button.as(gtk.Widget));
            if (b.cursor == c) b.cursor = null;
            _ = b.cards.swapRemove(i);
            c.free();
        }
        b.layout();
        // A card laid out again, or gone, lets go of the keyboard: it goes back to a card.
        if (b.shown() and b.app.window.as(gtk.Window).getFocus() == null) b.takeKeyboard();
        var totals = [_]usize{ 0, 0, 0, 0 };
        for (b.cards.items) |c| if (c.column) |col| {
            totals[@backingInt(col)] += 1;
        };
        for (totals, 0..) |n, k| {
            var buf: [16]u8 = undefined;
            const text: [:0]const u8 = std.fmt.bufPrintSentinel(&buf, "{d}", .{n}, 0) catch "";
            b.counts[k].setText(text.ptr);
            b.empties[k].setVisible(@intFromBool(n == 0));
        }
    }

    fn cardFor(b: *Board, h: *app_mod.Host, session_id: []const u8, window_id: []const u8, block_id: []const u8) ?*Card {
        for (b.cards.items) |c| if (c.host == h and std.mem.eql(u8, c.block_id, block_id)) {
            // A pane can move to another window or session and keep its card.
            if (!std.mem.eql(u8, c.window_id, window_id)) replace(&c.window_id, window_id);
            if (!std.mem.eql(u8, c.session_id, session_id)) replace(&c.session_id, session_id);
            return c;
        };
        const c = gpa.create(Card) catch return null;
        const button = gtk.Button.new();
        // The card keeps its button while it moves from one column's list to another's.
        _ = button.as(gobject.Object).refSink();
        button.as(gtk.Widget).addCssClass("board-card");
        button.as(gtk.Widget).addCssClass("flat");
        const body = gtk.Box.new(.vertical, 4);
        const top = gtk.Box.new(.horizontal, 8);
        const icon_slot = gtk.Box.new(.horizontal, 0);
        icon_slot.as(gtk.Widget).setValign(.center);
        top.append(icon_slot.as(gtk.Widget));
        const title = gtk.Label.new("");
        title.setXalign(0);
        title.setEllipsize(.end);
        title.as(gtk.Widget).setHexpand(1);
        title.as(gtk.Widget).addCssClass("board-card-title");
        top.append(title.as(gtk.Widget));
        const chip = gtk.Label.new("");
        chip.as(gtk.Widget).addCssClass("hover-chip");
        chip.as(gtk.Widget).addCssClass("failed");
        chip.as(gtk.Widget).setValign(.center);
        top.append(chip.as(gtk.Widget));
        body.append(top.as(gtk.Widget));
        const message = gtk.Label.new("");
        message.setXalign(0);
        message.setWrap(1);
        message.setWrapMode(.word_char);
        message.setLines(2);
        message.setEllipsize(.end);
        message.as(gtk.Widget).addCssClass("board-card-message");
        body.append(message.as(gtk.Widget));
        const progress = gtk.ProgressBar.new();
        progress.as(gtk.Widget).addCssClass("board-card-progress");
        body.append(progress.as(gtk.Widget));
        const foot = gtk.Box.new(.horizontal, 8);
        const where = gtk.Label.new("");
        where.setXalign(0);
        where.setEllipsize(.middle);
        where.as(gtk.Widget).setHexpand(1);
        where.as(gtk.Widget).addCssClass("board-card-meta");
        foot.append(where.as(gtk.Widget));
        const since = gtk.Label.new("");
        since.as(gtk.Widget).addCssClass("board-card-meta");
        foot.append(since.as(gtk.Widget));
        body.append(foot.as(gtk.Widget));
        button.setChild(body.as(gtk.Widget));
        c.* = .{
            .board = b,
            .host = h,
            .session_id = gpa.dupeSentinel(u8, session_id, 0) catch return null,
            .window_id = gpa.dupeSentinel(u8, window_id, 0) catch return null,
            .block_id = gpa.dupeSentinel(u8, block_id, 0) catch return null,
            .button = button,
            .icon_slot = icon_slot,
            .title = title,
            .chip = chip,
            .message = message,
            .where = where,
            .since = since,
            .progress = progress,
        };
        _ = gtk.Button.signals.clicked.connect(button, *Card, &cardClicked, c, .{});
        b.cards.append(gpa, c) catch return null;
        return c;
    }

    fn replace(slot: *[:0]u8, value: []const u8) void {
        const copy = gpa.dupeSentinel(u8, value, 0) catch return;
        gpa.free(slot.*);
        slot.* = copy;
    }

    /// Writes a card's text from what its pane reports, and puts it in the column for it.
    fn fill(_: *Board, c: *Card, session_label: []const u8) void {
        const s = c.host.server;
        const info = s.blockInfo(c.block_id);
        var buf: [320]u8 = undefined;
        var zbuf: [321]u8 = undefined;

        const prog: ?[]const u8 = if (info) |i| ((if (i.has_status) i.status_app else null) orelse i.program) else null;
        // A shell's own title is only its prompt's idea of one, so a shell goes by its name.
        const is_shell = if (prog) |p| TermView.isShell(programs.programName(p)) else true;
        const own_title: ?[]const u8 = if (is_shell) null else if (info) |i| (if (i.title) |t| (if (t.len > 0) t else null) else null) else null;
        // An agent's name for its task says most; then its own title; then what runs there.
        const task: ?[]const u8 = if (info) |i| (if (i.has_status) (if (i.task) |t| (if (t.len > 0) t else null) else null) else null) else null;
        setLabel(c.title, zt(&zbuf, task orelse own_title orelse programs.displayTitle(&buf, prog, null)));

        const status = if (info) |i| (if (i.has_status) i.status else .other) else .other;
        const unread = if (info) |i| i.attention else false;
        const col: Column = switch (status) {
            .working => .running,
            .blocked, .failed => .attention,
            // Finished, it waits in Done until its pane has been shown and focused, as the
            // sidebar's dot does; then it's simply idle.
            .done => if (unread) .done else .idle,
            .other => .idle,
        };
        c.chip.as(gtk.Widget).setVisible(@intFromBool(status == .failed));
        if (status == .failed) setLabel(c.chip, "Failed");

        // What it says about itself, or failing that what kind of thing it waits on.
        const said: ?[]const u8 = if (info) |i| (if (i.message) |m| (if (m.len > 0) m else null) else null) else null;
        const kind: ?[]const u8 = if (info) |i| (if (!i.has_status) null else if (i.status_kind) |k| (if (std.mem.eql(u8, k, "permission")) "permission prompt" else if (k.len > 0) k else null) else null) else null;
        const line = said orelse kind;
        c.message.as(gtk.Widget).setVisible(@intFromBool(line != null));
        if (line) |text| setLabel(c.message, zt(&zbuf, text));

        const shows_progress = status == .working and if (info) |i| (i.progress != null and i.progress.? >= 0) else false;
        c.progress.as(gtk.Widget).setVisible(@intFromBool(shows_progress));
        if (shows_progress) c.progress.setFraction(@as(f64, @floatFromInt(info.?.progress.?)) / 100.0);

        const folder: ?[]const u8 = if (info) |i| (if (i.folder) |f| programs.shortFolder(&buf, f) else null) else null;
        // Under its session's name a card only says where in it; otherwise the session too.
        const where = if (settings.current.board_grouping == .session)
            zt(&zbuf, folder orelse "")
        else if (folder) |f|
            std.fmt.bufPrintSentinel(&zbuf, "{s} · {s}", .{ session_label, f }, 0) catch ""
        else
            zt(&zbuf, session_label);
        setLabel(c.where, where);
        c.session_label_len = @min(session_label.len, c.session_label.len);
        @memcpy(c.session_label[0..c.session_label_len], session_label[0..c.session_label_len]);

        const since_us: i64 = if (info) |i| i.since else 0;
        c.since_us = since_us;
        setLabel(c.since, if (col == .idle) "" else ago(&zbuf, since_us));

        // The icon carries the program and its status dot; it is made again when either changes.
        var hasher = std.hash.Wyhash.init(0);
        hasher.update(prog orelse "");
        hasher.update(std.mem.asBytes(&status));
        const key = hasher.final() | 1;
        if (key != c.icon_key) {
            c.icon_key = key;
            while (c.icon_slot.as(gtk.Widget).getFirstChild()) |old| c.icon_slot.remove(old);
            c.icon_slot.append(blockicon.create(s, c.block_id, 20));
        }

        if (c.column != col) {
            // Arriving in a new column, the card comes in with a small move; the cards a
            // freshly opened board starts with just appear.
            c.moved = c.column != null;
            c.column = col;
            const w = c.button.as(gtk.Widget);
            inline for (.{ "idle", "running", "attention", "done" }, 0..) |name, k| {
                if (k == @backingInt(col)) w.addCssClass(name) else w.removeCssClass(name);
            }
        }
    }

    /// Puts each column's cards in order: the latest change first, and with grouping on,
    /// under the name of the session or host each is in, in the sidebar's order. A column
    /// whose rows are already right is left alone, so nothing under the pointer flickers.
    fn layout(b: *Board) void {
        const grouping = settings.current.board_grouping;
        const Order = struct {
            fn rank(g: settings.Grouping, c: *const Card) usize {
                return switch (g) {
                    .none => 0,
                    .session => c.session_rank,
                    .host => c.host_rank,
                };
            }
            fn groupName(g: settings.Grouping, c: *const Card) []const u8 {
                return switch (g) {
                    .none => "",
                    .session => c.session_label[0..c.session_label_len],
                    .host => c.host.label,
                };
            }
            fn before(g: settings.Grouping, x: *Card, y: *Card) bool {
                if (rank(g, x) != rank(g, y)) return rank(g, x) < rank(g, y);
                if (x.since_us != y.since_us) return x.since_us > y.since_us;
                return @intFromPtr(x) < @intFromPtr(y);
            }
        };
        var sorted: std.ArrayList(*Card) = .empty;
        defer sorted.deinit(gpa);
        for (0..4) |k| {
            sorted.clearRetainingCapacity();
            for (b.cards.items) |c| if (c.column) |col| {
                if (@backingInt(col) == k) sorted.append(gpa, c) catch {};
            };
            std.mem.sort(*Card, sorted.items, grouping, Order.before);
            var hasher = std.hash.Wyhash.init(@backingInt(grouping));
            for (sorted.items) |c| {
                hasher.update(std.mem.asBytes(&c));
                hasher.update(Order.groupName(grouping, c));
                if (grouping == .host) hasher.update(@tagName(settings.iconFor(c.host.server.url)));
            }
            const sig = hasher.final() | 1;
            const list = b.lists[k];
            if (sig != b.laid_out[k]) {
                b.laid_out[k] = sig;
                while (list.as(gtk.Widget).getFirstChild()) |child| list.remove(child);
                var last_rank: usize = 0;
                for (sorted.items) |c| {
                    if (grouping != .none and Order.rank(grouping, c) != last_rank) {
                        last_rank = Order.rank(grouping, c);
                        var zbuf: [97]u8 = undefined;
                        const heading = gtk.Box.new(.horizontal, 5);
                        heading.as(gtk.Widget).addCssClass("board-session");
                        // A host's name comes after its icon, as in the sidebar.
                        if (grouping == .host) heading.append(icons.image(icons.host(settings.iconFor(c.host.server.url)), 13));
                        const name = gtk.Label.new(zt(&zbuf, Order.groupName(grouping, c)).ptr);
                        name.setXalign(0);
                        name.setEllipsize(.end);
                        heading.append(name.as(gtk.Widget));
                        list.append(heading.as(gtk.Widget));
                    }
                    // A card moving left, as from Done to Idle, is still in the list of the column
                    // it left, which is laid out after this one; GTK won't add it here until it
                    // leaves there, and it would end up in neither.
                    const w = c.button.as(gtk.Widget);
                    if (w.getParent()) |parent| @as(*gtk.Box, @ptrCast(parent)).remove(w);
                    list.append(w);
                }
            }
            for (sorted.items) |c| {
                const w = c.button.as(gtk.Widget);
                if (c.moved) {
                    w.removeCssClass("arrived");
                    w.addCssClass("arrived");
                    c.moved = false;
                }
            }
        }
    }

    fn setLabel(label: *gtk.Label, text: [:0]const u8) void {
        if (!std.mem.eql(u8, std.mem.span(label.getText()), text)) label.setText(text.ptr);
    }

    fn cardClicked(_: *gtk.Button, c: *Card) callconv(.c) void {
        open(c);
    }

    /// Leaves the board for the card's pane.
    fn open(c: *Card) void {
        const b = c.board;
        // Only a host that is still here; a card can outlive its host by a moment.
        if (std.mem.indexOfScalar(*app_mod.Host, b.app.hosts.items, c.host) == null) return;
        b.app.showBoard(false);
        b.app.jumpTo(c.host, c.session_id, c.window_id, c.block_id);
    }
};

/// How long ago a moment on the monotonic clock was, in a word: "now", "4 min", "2 h", "3 d".
/// Empty for a moment that was never set.
pub fn ago(buf: []u8, since_us: i64) [:0]const u8 {
    if (since_us == 0) return "";
    const mins = @divTrunc(glib.getMonotonicTime() - since_us, 60 * std.time.us_per_s);
    if (mins < 1) return "now";
    if (mins < 60) return std.fmt.bufPrintSentinel(buf, "{d} min", .{mins}, 0) catch "";
    if (mins < 24 * 60) return std.fmt.bufPrintSentinel(buf, "{d} h", .{@divTrunc(mins, 60)}, 0) catch "";
    return std.fmt.bufPrintSentinel(buf, "{d} d", .{@divTrunc(mins, 24 * 60)}, 0) catch "";
}

/// `text` with the zero at its end that GTK reads to, cut short if it's longer than `buf`.
fn zt(buf: []u8, text: []const u8) [:0]const u8 {
    const n = @min(text.len, buf.len - 1);
    @memcpy(buf[0..n], text[0..n]);
    buf[n] = 0;
    return buf[0..n :0];
}

fn boardOf(widget: *gtk.Widget) ?*Board {
    return @ptrCast(@alignCast(gobject.Object.getData(widget.as(gobject.Object), "renux-board") orelse return null));
}

fn measureColumns(widget: *gtk.Widget, orientation: gtk.Orientation, _: c_int, minimum: *c_int, natural: *c_int, min_baseline: *c_int, nat_baseline: *c_int) callconv(.c) void {
    min_baseline.* = -1;
    nat_baseline.* = -1;
    minimum.* = 120;
    natural.* = 480;
    const b = boardOf(widget) orelse return;
    if (orientation != .horizontal) {
        // As tall as the column that needs most.
        for (b.column_cards) |card| {
            var needs: c_int = 0;
            card.measure(.vertical, -1, &needs, null, null, null);
            minimum.* = @max(minimum.*, needs);
        }
        natural.* = @max(minimum.*, natural.*);
        return;
    }
    // What the columns hold needs, and no more: in a narrow window they are narrow.
    var least: f64 = 3 * Board.gap;
    for (b.leasts(0)) |l| least += l;
    minimum.* = @intFromFloat(least);
    natural.* = @max(minimum.*, 640);
}

fn allocateColumns(widget: *gtk.Widget, width: c_int, height: c_int, _: c_int) callconv(.c) void {
    if (boardOf(widget)) |b| b.place(width, height);
}
