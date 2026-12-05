//! A block's program tile, with a dot for its status: working, needs you, finished or failed.
//! A window's tile has its other panes' tiles stacked behind it, an edge of each showing.
const std = @import("std");
const gtk = @import("gtk");
const gdk = @import("gdk");
const cairo = @import("cairo");
const programs = @import("programs.zig");
const draw_util = @import("../util/draw.zig");
const Server = @import("../rex/server.zig").Server;

const gpa = std.heap.c_allocator;

const Ctx = struct {
    area: *gtk.DrawingArea,
    server: *Server,
    block_id: []u8,
    size: c_int,
    /// For a window's row: the dot shows the most urgent of these blocks, and the ones that
    /// aren't `block_id` are the tiles stacked behind.
    others: [][]u8 = &.{},
    /// The program's logo alone, in the text's color: no tile, no dot.
    bare: bool = false,
    /// A window's tile, which keeps room for the tiles behind.
    stacked: bool = false,
};

/// Every tile there is now, so that all follow when Settings changes how tiles look.
var live: std.ArrayList(*Ctx) = .empty;

/// A tile's widget is as wide as its tile, with room for the status dot to sit just past the
/// corner, and in a window's tile for the tiles behind, taken whether or not there are any so
/// that rows' names line up.
fn widthOf(size: c_int, bare: bool, stacked: bool) c_int {
    if (bare) return size + 2;
    // A logo with no tile behind it has none stacked behind it either.
    if (!programs.Style.chosen().tiles) return size + 4;
    const s: f64 = @floatFromInt(size);
    const stack: f64 = if (stacked) @as(f64, @floatFromInt(programs.Style.chosen().behind)) * programs.stackStep(s) else 0;
    return @intFromFloat(tileWidth(s) + stack + 4);
}

fn tileWidth(size: f64) f64 {
    return @round(size * programs.tileAspect());
}

/// The tiles' shape or finish changed in Settings: every tile takes its new width and is
/// drawn again.
pub fn restyle() void {
    for (live.items) |ctx| {
        ctx.area.setContentWidth(widthOf(ctx.size, ctx.bare, ctx.stacked));
        ctx.area.as(gtk.Widget).queueDraw();
    }
}

/// A tile for `block_id`. Call `gtk.Widget.queueDraw` on it when the block's details change.
pub fn create(server: *Server, block_id: []const u8, size: c_int) *gtk.Widget {
    return createFor(server, block_id, &.{}, size);
}

/// `block_id`'s program as its logo alone, `size` across, for a pane's own title: what the pane
/// is doing shows in the pane, so it has no dot.
pub fn createBare(server: *Server, block_id: []const u8, size: c_int) *gtk.Widget {
    return make(server, block_id, &.{}, size, true);
}

/// A tile showing `block_id`'s program, with a dot for the most urgent of `blocks`.
pub fn createFor(server: *Server, block_id: []const u8, blocks: []const []const u8, size: c_int) *gtk.Widget {
    return make(server, block_id, blocks, size, false);
}

fn make(server: *Server, block_id: []const u8, blocks: []const []const u8, size: c_int, bare: bool) *gtk.Widget {
    const area = gtk.DrawingArea.new();
    area.setContentWidth(widthOf(size, bare, blocks.len > 0));
    // A bare logo is smaller than a tile and keeps a tile's height, so a title row is as tall.
    area.setContentHeight(if (bare) size + 9 else size + 7);
    const w = area.as(gtk.Widget);
    w.setValign(.center);
    w.setCanTarget(0);
    // Out of memory leaves an empty tile of the right size rather than taking the app down.
    const ctx = gpa.create(Ctx) catch return w;
    ctx.* = .{ .area = area, .server = server, .block_id = gpa.dupe(u8, block_id) catch {
        gpa.destroy(ctx);
        return w;
    }, .size = size, .bare = bare, .stacked = blocks.len > 0 };
    if (blocks.len > 0) {
        var others: std.ArrayList([]u8) = .empty;
        for (blocks) |b| others.append(gpa, gpa.dupe(u8, b) catch continue) catch {};
        ctx.others = others.toOwnedSlice(gpa) catch &.{};
    }
    live.append(gpa, ctx) catch {};
    area.setDrawFunc(&draw, ctx, &free);
    return w;
}

fn free(data: ?*anyopaque) callconv(.c) void {
    const ctx: *Ctx = @ptrCast(@alignCast(data.?));
    if (std.mem.indexOfScalar(*Ctx, live.items, ctx)) |i| _ = live.swapRemove(i);
    gpa.free(ctx.block_id);
    for (ctx.others) |o| gpa.free(o);
    gpa.free(ctx.others);
    gpa.destroy(ctx);
}

fn draw(area: *gtk.DrawingArea, cr: *cairo.Context, _: c_int, _: c_int, data: ?*anyopaque) callconv(.c) void {
    const ctx: *Ctx = @ptrCast(@alignCast(data.?));
    var ink: gdk.RGBA = undefined;
    area.as(gtk.Widget).getColor(&ink);
    const ink_rgb = draw_util.rgb(ink);
    const dark = ink.f_red + ink.f_green + ink.f_blue > 1.5; // light text means a dark canvas
    const neutral: u32 = if (dark) 0x3a3a3c else 0xdedee2;
    const info = ctx.server.blockInfo(ctx.block_id);
    const brand = @import("../settings/settings.zig").current.brand_icons;
    const icon = if (!brand) null else if (info) |b| programs.iconFor(if (b.has_status) b.status_app else null, b.program) else null;
    const size: f64 = @floatFromInt(ctx.size);
    if (ctx.bare) {
        const tall: f64 = @floatFromInt(area.getContentHeight());
        return programs.drawGlyph(cr, icon, 1, (tall - size) / 2, size, ink_rgb);
    }
    const width = tileWidth(size);
    const top: f64 = 5;
    // The window's own tile first, then its other panes', which stack behind it.
    var icons: [1 + programs.max_behind]?*const @import("program_icons.zig").Icon = undefined;
    icons[0] = icon;
    var shown: usize = 1;
    for (ctx.others) |o| {
        if (shown == 1 + programs.Style.chosen().behind) break;
        if (std.mem.eql(u8, o, ctx.block_id)) continue;
        const b = ctx.server.blockInfo(o);
        icons[shown] = if (!brand) null else if (b) |i| programs.iconFor(if (i.has_status) i.status_app else null, i.program) else null;
        shown += 1;
    }
    const tiles = programs.Style.chosen().tiles;
    const n = if (tiles) programs.drawStack(cr, icons[0..shown], 2, top, width, size, dark, neutral, ink_rgb, .chosen()) else 0;
    if (!tiles) {
        const glyph = size * programs.bare_share;
        programs.drawGlyph(cr, icon, 2 + (size - glyph) / 2, top + (size - glyph) / 2, glyph, ink_rgb);
    }

    var dot = Dot.of(info);
    for (ctx.others) |o| {
        const d = Dot.of(ctx.server.blockInfo(o));
        if (@backingInt(d) > @backingInt(dot)) dot = d;
    }
    const c = dot.color() orelse return;
    const cx = (if (tiles) width else size) + @as(f64, @floatFromInt(n)) * programs.stackStep(size) + 1;
    const cy = top + size - 1;
    // A ring cut out of the tile keeps the dot readable, and shows whatever is behind the
    // tile: the sidebar, a title row, or a frame in its program's color.
    cr.setOperator(.clear);
    cr.arc(cx, cy, 4.2, 0, 2 * std.math.pi);
    cr.fill();
    cr.setOperator(.over);
    draw_util.setColor(cr, c);
    cr.arc(cx, cy, 3, 0, 2 * std.math.pi);
    cr.fill();
}

/// What a block's dot says, from least to most urgent.
const Dot = enum(u8) {
    none,
    unread,
    working,
    done,
    failed,
    blocked,

    fn of(info: ?*@import("../rex/server.zig").BlockInfo) Dot {
        const b = info orelse return .none;
        if (b.has_status) return switch (b.status) {
            .working => .working,
            .blocked => .blocked,
            .done => if (b.attention) .done else .none,
            .failed => .failed,
            .other => .none,
        };
        return if (b.attention) .unread else .none;
    }

    fn color(d: Dot) ?u32 {
        return switch (d) {
            .none => null,
            .unread => 0x9a9aa0,
            .working => 0x5aa9ff,
            .done => 0x4cc76a,
            .failed => 0xff5a52,
            .blocked => 0xffa424,
        };
    }
};

test "the most urgent dot wins" {
    try std.testing.expect(@backingInt(Dot.blocked) > @backingInt(Dot.failed));
    try std.testing.expect(@backingInt(Dot.failed) > @backingInt(Dot.done));
    try std.testing.expect(@backingInt(Dot.done) > @backingInt(Dot.working));
    try std.testing.expect(@backingInt(Dot.working) > @backingInt(Dot.unread));
    try std.testing.expect(Dot.none.color() == null);
    try std.testing.expect(Dot.of(null) == .none);
}
