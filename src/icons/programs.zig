//! What a terminal is running, shown as a program's brand tile like Rex and the Android app do.
const std = @import("std");
const glib = @import("glib");
const gobject = @import("gobject");
const cairo = @import("cairo");
const rsvg = @import("rsvg");
const table = @import("program_icons.zig");
const draw = @import("../util/draw.zig");
const settings = @import("../settings/settings.zig");

const gpa = std.heap.c_allocator;

const aliases = std.StaticStringMap([]const u8).initComptime(.{
    .{ "claude-code", "claude" }, .{ "cursor-agent", "cursor" }, .{ "gh", "github" },
    .{ "nvim", "neovim" },        .{ "vi", "vim" },              .{ "python3", "python" },
    .{ "ipython", "python" },     .{ "pip", "python" },          .{ "pip3", "python" },
    .{ "npx", "node" },           .{ "nodejs", "node" },         .{ "psql", "postgres" },
    .{ "sqlite3", "sqlite" },     .{ "kubectl", "kube" },        .{ "kubernetes", "kube" },
    .{ "tofu", "terraform" },     .{ "nu", "nushell" },          .{ "swiftc", "swift" },
    .{ "javac", "java" },         .{ "clang++", "clang" },       .{ "gcc", "clang" },
    .{ "g++", "clang" },          .{ "nix-shell", "nix" },       .{ "redis-server", "redis" },
    .{ "redis-cli", "redis" },    .{ "mysqld", "mysql" },        .{ "xcodebuild", "xcode" },
    .{ "hx", "helix" },           .{ "cargo", "rust" },          .{ "rustc", "rust" },
    .{ "rustup", "rust" },        .{ "irb", "ruby" },            .{ "gem", "ruby" },
    .{ "bundle", "ruby" },        .{ "rake", "ruby" },           .{ "erl", "erlang" },
    .{ "dune", "ocaml" },         .{ "opam", "ocaml" },          .{ "composer", "php" },
    .{ "scp", "ssh" },            .{ "sftp", "ssh" },            .{ "mosh", "ssh" },
    .{ "codex-cli", "codex" },    .{ "btop", "htop" },           .{ "top", "htop" },
    .{ "sh", "bash" },            .{ "dash", "bash" },           .{ "ghc", "haskell" },
    .{ "ghci", "haskell" },       .{ "cabal", "haskell" },       .{ "stack", "haskell" },
    .{ "glab", "gitlab" },        .{ "lazydocker", "docker" },   .{ "tig", "git" },
    .{ "delta", "git" },          .{ "yay", "pacman" },          .{ "paru", "pacman" },
    .{ "apt-get", "apt" },        .{ "apt-cache", "apt" },       .{ "dpkg", "apt" },
    .{ "gmake", "make" },         .{ "mvnw", "mvn" },            .{ "rg", "ripgrep" },
    .{ "journalctl", "systemd" }, .{ "systemctl", "systemd" },   .{ "nnn", "ranger" },
    .{ "lf", "ranger" },          .{ "ls", "eza" },              .{ "exa", "eza" },
    .{ "lsd", "eza" },            .{ "more", "less" },           .{ "pico", "nano" },
    .{ "emacsclient", "emacs" },  .{ "rscript", "r" },           .{ "z", "zoxide" },
    .{ "az", "azure" },           .{ "gsutil", "gcloud" },       .{ "bq", "gcloud" },
    .{ "yq", "jq" },              .{ "sk", "fzf" },              .{ "py.test", "pytest" },
    .{ "go-task", "task" },       .{ "batcat", "bat" },          .{ "qwen-code", "qwen" },
    .{ "kiro-cli", "kiro" },      .{ "tailf", "tail" },
});

/// Simple Icons names for programs whose icon is named differently.
const slugs = std.StaticStringMap([]const u8).initComptime(.{
    .{ "node", "nodedotjs" },      .{ "bash", "gnubash" },        .{ "copilot", "githubcopilot" },
    .{ "gemini", "googlegemini" }, .{ "kube", "kubernetes" },     .{ "mistral", "mistralai" },
    .{ "nix", "nixos" },           .{ "postgres", "postgresql" }, .{ "brew", "homebrew" },
    .{ "clang", "cplusplus" },     .{ "java", "openjdk" },        .{ "fish", "fishshell" },
    .{ "emacs", "gnuemacs" },      .{ "pacman", "archlinux" },    .{ "apt", "debian" },
    .{ "gcloud", "googlecloud" },  .{ "mvn", "apachemaven" },     .{ "make", "gnu" },
    .{ "lldb", "llvm" },
});

/// Coding agents by the names their programs go by, for telling an agent's pane from a shell's.
const agents = std.StaticStringMap(void).initComptime(.{
    .{"claude"}, .{"claude-code"},  .{"codex"}, .{"codex-cli"}, .{"opencode"}, .{"pi"},
    .{"gemini"}, .{"cursor-agent"}, .{"amp"},   .{"aider"},     .{"copilot"},  .{"goose"},
    .{"crush"},  .{"droid"},        .{"qwen"},  .{"cline"},     .{"kiro"},
});

/// Whether what a block runs (given as `name/script`) is a coding agent.
pub fn isAgent(process: ?[]const u8) bool {
    const p = process orelse return false;
    var buf: [64]u8 = undefined;
    var parts = std.mem.splitScalar(u8, p, '/');
    const name = std.mem.trimStart(u8, parts.first(), "-");
    if (agents.has(lower(&buf, name))) return true;
    const script = parts.next() orelse return false;
    const base = if (std.mem.lastIndexOfScalar(u8, script, '.')) |dot| script[0..dot] else script;
    return agents.has(lower(&buf, base));
}

/// The icon for what a block runs: its own status report wins, then its script, then its process
/// (given as `name/script`).
pub fn iconFor(status_app: ?[]const u8, process: ?[]const u8) ?*const table.Icon {
    var buf: [3][64]u8 = undefined;
    var names: [3][]const u8 = undefined;
    var n: usize = 0;
    if (status_app) |app| {
        names[n] = lower(&buf[n], app);
        n += 1;
    }
    if (process) |p| {
        var parts = std.mem.splitScalar(u8, p, '/');
        const name = std.mem.trimStart(u8, parts.first(), "-");
        if (parts.next()) |script| {
            const base = if (std.mem.lastIndexOfScalar(u8, script, '.')) |dot| script[0..dot] else script;
            names[n] = lower(&buf[n], base);
            n += 1;
        }
        names[n] = lower(&buf[n], name);
        n += 1;
    }
    for (names[0..n]) |raw| {
        const name = aliases.get(raw) orelse raw;
        const slug = slugs.get(name) orelse name;
        for (&table.icons) |*icon| if (std.mem.eql(u8, icon.slug, slug)) return icon;
    }
    return null;
}

fn lower(buf: *[64]u8, s: []const u8) []const u8 {
    const t = std.mem.trim(u8, s, " ");
    const n = @min(t.len, buf.len);
    for (t[0..n], 0..) |c, i| buf[i] = std.ascii.toLower(c);
    return buf[0..n];
}

var handles: std.StringHashMapUnmanaged(*rsvg.Handle) = .empty;

fn handleFor(icon: *const table.Icon, dark_glyph: bool) ?*rsvg.Handle {
    var key_buf: [80]u8 = undefined;
    const key = std.fmt.bufPrint(&key_buf, "{s}:{}", .{ icon.slug, dark_glyph }) catch return null;
    if (handles.get(key)) |h| return h;
    const h = draw.svgHandle(icon.path, "", if (dark_glyph) "#111111" else "#ffffff") orelse return null;
    handles.put(gpa, gpa.dupe(u8, key) catch return h, h) catch {};
    return h;
}

const luma = draw.luma;
const setColor = draw.setColor;
const roundRect = draw.roundRect;

/// How much wider than tall a program's tile is: Rex's shape, or a square, as Settings has it.
pub fn tileAspect() f64 {
    return Style.chosen().aspect;
}

/// How program icons look, all of it that Settings decides: whether a logo has a tile behind
/// it at all, the tile's shape, and its finish.
pub const Style = struct {
    tiles: bool,
    aspect: f64,
    finish: Finish,
    /// How many tiles show behind a window's.
    behind: usize,

    pub fn chosen() Style {
        const c = &settings.current;
        return .{
            .tiles = c.icon_backgrounds,
            .aspect = switch (c.icon_shape) {
                .wide => 1.3,
                .square => 1,
            },
            .finish = .chosen(),
            .behind = @intFromFloat(std.math.clamp(@round(c.icon_stack), 0, max_behind)),
        };
    }
};

/// How large a logo without a tile is, as a share of the tile it stands in for.
pub const bare_share = 0.9;

/// A tile's finish, like Rex's: lighter at the top and darker at the bottom by `fade`, a sheen
/// of opacity `sheen` over its top half, and a bright line of opacity `rim` along its top edge
/// with a dark one, fainter, along its bottom. All zero is one flat color.
pub const Finish = struct {
    fade: f64 = 0,
    sheen: f64 = 0,
    rim: f64 = 0,

    pub const plain: Finish = .{};

    /// The finish picked in Settings.
    pub fn chosen() Finish {
        const c = &settings.current;
        return .{ .fade = c.icon_gradient, .sheen = c.icon_gloss, .rim = c.icon_rim };
    }
};

/// The color of a program's tile: its brand's, or `neutral` with no brand or with one that
/// would vanish against the canvas, as a near-black or near-white one does.
pub fn tileColor(icon: ?*const table.Icon, canvas_dark: bool, neutral: u32) u32 {
    return brandColor(icon, canvas_dark) orelse neutral;
}

fn brandColor(icon: ?*const table.Icon, canvas_dark: bool) ?u32 {
    const i = icon orelse return null;
    const l = luma(i.color);
    return if ((canvas_dark and l > 0.04) or (!canvas_dark and l < 0.85)) i.color else null;
}

/// Fills a tile's shape in `color` with a finish: for a program's own tile, and for the tiles
/// stacked behind a window's.
pub fn drawCard(cr: *cairo.Context, x: f64, y: f64, w: f64, h: f64, r: f64, color: u32, finish: Finish) void {
    const c = draw.channels(color);
    if (finish.fade > 0) {
        const f = finish.fade;
        const body = cairo.Pattern.linearCreate(0, y, 0, y + h);
        defer body.destroy();
        body.gradientAddColorStopRgb(0, c[0] + (1 - c[0]) * f, c[1] + (1 - c[1]) * f, c[2] + (1 - c[2]) * f);
        body.gradientAddColorStopRgb(1, c[0] * (1 - f), c[1] * (1 - f), c[2] * (1 - f));
        cr.setSource(body);
    } else setColor(cr, color);
    roundRect(cr, x, y, w, h, r);
    cr.fill();

    // The sheen: the lower half of a wide ellipse centred on the top edge, fading downward.
    if (finish.sheen > 0) {
        const reach = h * 0.52;
        const gloss = cairo.Pattern.linearCreate(0, y - reach, 0, y + reach);
        defer gloss.destroy();
        gloss.gradientAddColorStopRgba(0, 1, 1, 1, finish.sheen);
        gloss.gradientAddColorStopRgba(1, 1, 1, 1, finish.sheen / 4);
        cr.save();
        roundRect(cr, x, y, w, h, r);
        cr.clip();
        // The ellipse is a circle drawn stretched; the stretch is undone before filling, so
        // the fade keeps to the tile's own measure.
        cr.save();
        cr.translate(x + w / 2, y);
        cr.scale(w * 0.8, reach);
        cr.arc(0, 0, 1, 0, 2 * std.math.pi);
        cr.restore();
        cr.setSource(gloss);
        cr.fill();
        cr.restore();
    }

    // The rim, a line one pixel wide just inside the edge.
    if (finish.rim > 0) {
        const edge = cairo.Pattern.linearCreate(0, y + 0.5, 0, y + h - 0.5);
        defer edge.destroy();
        edge.gradientAddColorStopRgba(0, 1, 1, 1, finish.rim);
        edge.gradientAddColorStopRgba(0.45, 1, 1, 1, 0);
        edge.gradientAddColorStopRgba(0.6, 0, 0, 0, 0);
        edge.gradientAddColorStopRgba(1, 0, 0, 0, finish.rim / 1.6);
        cr.setSource(edge);
        cr.setLineWidth(1);
        roundRect(cr, x + 0.5, y + 0.5, w - 1, h - 1, r - 0.5);
        cr.stroke();
    }
}

/// The most tiles that can show behind a window's, of which Settings picks how many do, and
/// how far each stands out to its right.
pub const max_behind = 3;

pub fn stackStep(size: f64) f64 {
    return @max(3, @round(size * 0.25));
}

/// A window's tile at (x, y): the tile of `icons[0]`, `width` by `size`, with the tiles of up to
/// `icons.len - 1` more stacked behind it like Rex's, an edge of each showing at the right in its
/// program's color. A gap cut around each tile in front keeps two of one color apart: it shows
/// whatever was drawn under the stack's own layer. Returns how many are behind.
pub fn drawStack(cr: *cairo.Context, icons: []const ?*const table.Icon, x: f64, y: f64, width: f64, size: f64, canvas_dark: bool, neutral: u32, ink: u32, finish: Finish) usize {
    if (icons.len == 0) return 0;
    const n = @min(icons.len - 1, max_behind);
    const step = stackStep(size);
    const r = size * 0.28;
    // The furthest first.
    var k = n;
    while (k > 0) : (k -= 1) {
        const depth: f64 = @floatFromInt(k);
        cutAround(cr, x + depth * step, y + depth, width, size - 2 * depth, r);
        drawCard(cr, x + depth * step, y + depth, width, size - 2 * depth, r, tileColor(icons[k], canvas_dark, neutral), finish);
    }
    if (n > 0) cutAround(cr, x, y, width, size, r);
    drawTileFinished(cr, icons[0], x, y, width, size, canvas_dark, neutral, ink, finish);
    return n;
}

/// Clears a rounded rectangle one pixel larger all round than the tile about to be drawn there.
fn cutAround(cr: *cairo.Context, x: f64, y: f64, w: f64, h: f64, r: f64) void {
    cr.setOperator(.clear);
    roundRect(cr, x - 1, y - 1, w + 2, h + 2, r + 1);
    cr.fill();
    cr.setOperator(.over);
}

/// Draws a rounded square tile of `size` at (x, y): the brand color with the logo, or a neutral
/// tile with a prompt when nothing matches. `neutral` and `ink` are the theme's tile and text
/// colors.
pub fn drawTile(cr: *cairo.Context, icon: ?*const table.Icon, x: f64, y: f64, size: f64, canvas_dark: bool, neutral: u32, ink: u32) void {
    drawTileWide(cr, icon, x, y, size, size, canvas_dark, neutral, ink);
}

/// The same tile `width` wide and `size` tall, its logo in the middle, with the finish picked
/// in Settings.
pub fn drawTileWide(cr: *cairo.Context, icon: ?*const table.Icon, x0: f64, y: f64, width: f64, size: f64, canvas_dark: bool, neutral: u32, ink: u32) void {
    drawTileFinished(cr, icon, x0, y, width, size, canvas_dark, neutral, ink, .chosen());
}

fn drawTileFinished(cr: *cairo.Context, icon: ?*const table.Icon, x0: f64, y: f64, width: f64, size: f64, canvas_dark: bool, neutral: u32, ink: u32, finish: Finish) void {
    const brand = brandColor(icon, canvas_dark);
    drawCard(cr, x0, y, width, size, size * 0.28, brand orelse neutral, finish);
    const x = x0 + (width - size) / 2;
    const glyph = size * 0.64;
    const gx = x + (size - glyph) / 2;
    const gy = y + (size - glyph) / 2;
    if (icon) |i| {
        const dark_glyph = if (brand) |b| luma(b) > 0.6 else luma(ink) < 0.5;
        if (handleFor(i, dark_glyph)) |h| {
            const viewport: rsvg.Rectangle = .{ .f_x = gx, .f_y = gy, .f_width = glyph, .f_height = glyph };
            _ = h.renderDocument(cr, &viewport, null);
            return;
        }
    }
    drawPrompt(cr, gx, gy, glyph, ink);
}

/// Draws a program's logo alone, in `ink`, in the square of `size` at (x, y): no tile behind
/// it. A program without a logo shows a prompt.
pub fn drawGlyph(cr: *cairo.Context, icon: ?*const table.Icon, x: f64, y: f64, size: f64, ink: u32) void {
    const h = (if (icon) |i| handleFor(i, false) else null) orelse return drawPrompt(cr, x, y, size, ink);
    // The logo is a stencil for the ink, whatever color it was drawn in.
    cr.pushGroup();
    const viewport: rsvg.Rectangle = .{ .f_x = x, .f_y = y, .f_width = size, .f_height = size };
    _ = h.renderDocument(cr, &viewport, null);
    const stencil = cr.popGroup();
    defer stencil.destroy();
    setColor(cr, ink);
    cr.mask(stencil);
}

/// A prompt, for programs without a logo, in the square of `glyph` at (gx, gy).
fn drawPrompt(cr: *cairo.Context, gx: f64, gy: f64, glyph: f64, ink: u32) void {
    setColor(cr, ink);
    cr.setLineWidth(glyph / 7);
    cr.setLineCap(.round);
    cr.setLineJoin(.round);
    cr.moveTo(gx + glyph * 0.12, gy + glyph * 0.25);
    cr.lineTo(gx + glyph * 0.45, gy + glyph * 0.5);
    cr.lineTo(gx + glyph * 0.12, gy + glyph * 0.75);
    cr.stroke();
    cr.moveTo(gx + glyph * 0.55, gy + glyph * 0.8);
    cr.lineTo(gx + glyph * 0.9, gy + glyph * 0.8);
    cr.stroke();
}

/// A program's own name from what a block reports (`name/script`, a login shell as `-zsh`).
/// A coding agent that an interpreter runs goes by the agent's name: pi, not node.
pub fn programName(process: []const u8) []const u8 {
    const slash = std.mem.indexOfScalar(u8, process, '/') orelse process.len;
    if (slash < process.len) {
        const script = process[slash + 1 ..];
        const base = if (std.mem.lastIndexOfScalar(u8, script, '.')) |dot| script[0..dot] else script;
        var buf: [64]u8 = undefined;
        if (agents.has(lower(&buf, base))) return base;
    }
    return std.mem.trimStart(u8, process[0..slash], "-");
}

/// What runs in a pane and where, such as "zsh ~/renux": the program's name, then its folder
/// when one is known. A pane that reported nothing is a shell.
pub fn displayTitle(buf: []u8, process: ?[]const u8, folder: ?[]const u8) []const u8 {
    const name = programName(process orelse "shell");
    const f = folder orelse return name;
    var folder_buf: [256]u8 = undefined;
    return std.fmt.bufPrint(buf, "{s} {s}", .{ name, shortFolder(&folder_buf, f) }) catch name;
}

/// The folder part of a reported directory, shortened under a home directory: `~/renux`.
pub fn shortFolder(buf: []u8, pwd: []const u8) []const u8 {
    var path = pwd;
    if (std.mem.startsWith(u8, path, "file://")) {
        path = path["file://".len..];
        if (std.mem.indexOfScalar(u8, path, '/')) |slash| path = path[slash..] else path = "/";
    }
    for ([_][]const u8{ "/Users/", "/home/" }) |prefix| {
        if (!std.mem.startsWith(u8, path, prefix)) continue;
        const rest = path[prefix.len..];
        const slash = std.mem.indexOfScalar(u8, rest, '/') orelse return "~";
        return std.fmt.bufPrint(buf, "~{s}", .{rest[slash..]}) catch path;
    }
    if (std.mem.eql(u8, path, "/root")) return "~";
    return path;
}

test "program names map to icons" {
    try std.testing.expectEqualStrings("zsh", iconFor(null, "-zsh").?.slug);
    try std.testing.expectEqualStrings("claude", iconFor(null, "node/claude.js").?.slug);
    try std.testing.expectEqualStrings("nodedotjs", iconFor(null, "node").?.slug);
    try std.testing.expectEqualStrings("claude", iconFor("Claude", "node").?.slug);
    try std.testing.expectEqualStrings("neovim", iconFor(null, "nvim").?.slug);
    try std.testing.expectEqualStrings("codex", iconFor("codex", "node").?.slug);
    try std.testing.expectEqualStrings("pi", iconFor(null, "node/pi").?.slug);
    // Programs that share an icon, brands under their own names, and glyphs drawn for Renux.
    try std.testing.expectEqualStrings("gnubash", iconFor(null, "sh").?.slug);
    try std.testing.expectEqualStrings("archlinux", iconFor(null, "yay").?.slug);
    try std.testing.expectEqualStrings("gnuemacs", iconFor(null, "emacs").?.slug);
    try std.testing.expectEqualStrings("systemd", iconFor(null, "journalctl").?.slug);
    try std.testing.expectEqualStrings("goose", iconFor(null, "goose").?.slug);
    try std.testing.expectEqualStrings("r", iconFor(null, "R").?.slug);
    // Every agent Renux knows has an icon.
    for (agents.keys()) |agent| try std.testing.expect(iconFor(null, agent) != null);
    try std.testing.expect(isAgent("node/pi"));
    try std.testing.expectEqualStrings("rust", iconFor(null, "cargo").?.slug);
    try std.testing.expectEqualStrings("fishshell", iconFor(null, "-fish").?.slug);
    try std.testing.expectEqualStrings("lazygit", iconFor(null, "lazygit").?.slug);
    try std.testing.expectEqualStrings("ssh", iconFor(null, "mosh").?.slug);
    try std.testing.expect(iconFor(null, "weird-thing") == null);
    try std.testing.expect(isAgent("node/claude.js"));
    try std.testing.expect(isAgent("codex"));
    try std.testing.expect(!isAgent("-zsh"));
    try std.testing.expect(!isAgent("nvim"));
    try std.testing.expect(!isAgent(null));
    var buf: [256]u8 = undefined;
    try std.testing.expectEqualStrings("~/renux", shortFolder(&buf, "file://mac.local/Users/someone/renux"));
    try std.testing.expectEqualStrings("~", shortFolder(&buf, "/home/someone"));
    try std.testing.expectEqualStrings("/etc", shortFolder(&buf, "/etc"));
}

test "titles name the program and its folder" {
    var buf: [256]u8 = undefined;
    try std.testing.expectEqualStrings("zsh", programName("-zsh"));
    try std.testing.expectEqualStrings("node", programName("node/server.js"));
    try std.testing.expectEqualStrings("claude", programName("node/claude.js"));
    try std.testing.expectEqualStrings("pi ~/renux", displayTitle(&buf, "node/pi", "/home/someone/renux"));
    try std.testing.expectEqualStrings("zsh ~/renux", displayTitle(&buf, "-zsh", "/home/someone/renux"));
    try std.testing.expectEqualStrings("claude", displayTitle(&buf, "claude", null));
    try std.testing.expectEqualStrings("shell /etc", displayTitle(&buf, null, "/etc"));
    // A title too long for the buffer falls back to the name alone.
    var small: [4]u8 = undefined;
    try std.testing.expectEqualStrings("vim", displayTitle(&small, "vim", "/var/log"));
}

test {
    _ = @import("../util/draw.zig");
}
