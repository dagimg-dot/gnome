//! The title bar GNOME's own apps have (libadwaita 1.10): its sizes, which
//! buttons it has and where, and what a press on it means. In points, with
//! the window's top left at 0, 0.
const std = @import("std");

pub const height: f32 = 46;
/// The bar's inset at each end, before the first button.
pub const pad: f32 = 6;
/// What a press on a button lands on, wider than the circle drawn in it.
pub const button_size: f32 = 34;
pub const button_gap: f32 = 3;
pub const circle: f32 = 24;
pub const icon: f32 = 16;
/// The bar and all on it, in a window without the focus.
pub const backdrop_opacity: f32 = 0.5;

/// The circle's fill: this much of the text's color.
pub fn buttonFill(hovered: bool, pressed: bool) f32 {
    if (!hovered) return 0.10;
    return if (pressed) 0.30 else 0.15;
}

pub const Button = enum(u8) { minimize, maximize, close };

/// Which buttons there are, on which side, in which order.
pub const Layout = struct {
    left: Side = .{},
    right: Side = .{},

    pub const Side = struct {
        all: [3]Button = undefined,
        len: u8 = 0,

        pub fn slice(s: *const Side) []const Button {
            return s.all[0..s.len];
        }

        pub fn width(s: *const Side) f32 {
            if (s.len == 0) return 0;
            const n: f32 = @floatFromInt(s.len);
            return n * button_size + (n - 1) * button_gap;
        }

        fn add(s: *Side, b: Button) void {
            if (std.mem.indexOfScalar(Button, s.slice(), b) != null) return;
            s.all[s.len] = b;
            s.len += 1;
        }
    };

    /// Where no desktop says.
    pub const usual = parse(":minimize,maximize,close");

    /// GNOME's `button-layout`, as "appmenu:minimize,close": what comes
    /// before the first colon is on the left. As GTK reads it, one without a
    /// colon is for both sides, and a name it doesn't know is passed over.
    pub fn parse(setting: []const u8) Layout {
        const left, const right = std.mem.cutScalar(u8, setting, ':') orelse .{ setting, setting };
        return .{ .left = side(left), .right = side(right) };
    }

    fn side(names: []const u8) Side {
        var out: Side = .{};
        var each = std.mem.splitScalar(u8, names, ',');
        while (each.next()) |name| out.add(std.meta.stringToEnum(Button, name) orelse continue);
        return out;
    }

    /// The same with `b` left out: GTK shows no maximize button on a window
    /// that keeps its size, and neither it nor minimize on a dialog.
    pub fn without(l: Layout, b: Button) Layout {
        var out: Layout = .{};
        for (l.left.slice()) |x| if (x != b) out.left.add(x);
        for (l.right.slice()) |x| if (x != b) out.right.add(x);
        return out;
    }
};

/// What a click on the bar does, as GNOME Tweaks sets it. A compositor with
/// `gtk_shell` does it itself; `simplest` is what an app can ask any other.
pub const Action = enum(u8) {
    none,
    @"toggle-maximize",
    @"toggle-maximize-horizontally",
    @"toggle-maximize-vertically",
    minimize,
    lower,
    menu,

    /// "toggle-shade" is still offered, and has done nothing for years.
    pub fn parse(setting: []const u8) Action {
        return std.meta.stringToEnum(Action, setting) orelse .none;
    }

    pub fn simplest(a: Action) enum { none, maximize, minimize, menu } {
        return switch (a) {
            .none, .lower => .none,
            .@"toggle-maximize", .@"toggle-maximize-horizontally", .@"toggle-maximize-vertically" => .maximize,
            .minimize => .minimize,
            .menu => .menu,
        };
    }
};

/// The edges of a window, with xdg_toplevel's numbers for them.
pub const Edges = packed struct(u32) {
    top: bool = false,
    bottom: bool = false,
    left: bool = false,
    right: bool = false,
    _: u28 = 0,

    pub const all: Edges = .{ .top = true, .bottom = true, .left = true, .right = true };

    pub fn any(e: Edges) bool {
        return e.number() != 0;
    }

    pub fn number(e: Edges) u32 {
        return @bitCast(e);
    }
};

/// How far outside a floating window a press still resizes it.
pub const reach: f32 = 10;
/// How far in, for a window with no shadow to take the press.
const inside: f32 = 6;
/// A press this near a corner resizes both ways.
const corner: f32 = 16;

/// A window with its bar: what is where.
pub const Bar = struct {
    window: struct { w: f32, h: f32 },
    layout: Layout = .usual,
    /// The edges that can be moved: none when maximized or fullscreen, and
    /// not those a tiled window has against the screen.
    edges: Edges = .all,
    /// The shadow takes the presses that resize, so none inside do.
    outside: bool = false,

    /// Where a button's 34 points begin.
    pub fn buttonX(b: *const Bar, right: bool, i: usize) f32 {
        const from = if (right) b.window.w - pad - b.layout.right.width() else pad;
        return from + @as(f32, @floatFromInt(i)) * (button_size + button_gap);
    }

    pub fn buttonAt(b: *const Bar, x: f32, y: f32) ?Button {
        if (y < (height - button_size) / 2 or y >= (height + button_size) / 2) return null;
        for ([_]*const Layout.Side{ &b.layout.right, &b.layout.left }, [_]bool{ true, false }) |s, right| {
            for (s.slice(), 0..) |button, i| {
                const from = b.buttonX(right, i);
                if (x >= from and x < from + button_size) return button;
            }
        }
        return null;
    }

    pub fn contains(b: *const Bar, x: f32, y: f32) bool {
        return x >= 0 and x < b.window.w and y >= 0 and y < height;
    }

    /// The edges a press at `x`, `y` moves.
    pub fn edgesAt(b: *const Bar, x: f32, y: f32) Edges {
        const in: f32 = if (b.outside) 0 else inside;
        const w = b.window.w;
        const h = b.window.h;
        if (x >= in and x < w - in and y >= in and y < h - in) return .{};

        return .{
            .top = b.edges.top and y < corner,
            .bottom = b.edges.bottom and y >= @max(h - corner, corner),
            .left = b.edges.left and x < corner,
            .right = b.edges.right and x >= @max(w - corner, corner),
        };
    }
};

const testing = std.testing;

fn expectSides(setting: []const u8, left: []const Button, right: []const Button) !void {
    const l: Layout = .parse(setting);
    try testing.expectEqualSlices(Button, left, l.left.slice());
    try testing.expectEqualSlices(Button, right, l.right.slice());
}

test "every way button-layout is written" {
    try expectSides("appmenu:close", &.{}, &.{.close});
    try expectSides("appmenu:minimize,maximize,close", &.{}, &.{ .minimize, .maximize, .close });
    try expectSides("close,minimize,maximize:appmenu", &.{ .close, .minimize, .maximize }, &.{});
    try expectSides("close:minimize,maximize", &.{.close}, &.{ .minimize, .maximize });
    try expectSides("icon,menu:spacer,minimize", &.{}, &.{.minimize});
    try expectSides("menu:close,close,close,close", &.{}, &.{.close});
    try expectSides("", &.{}, &.{});
    try expectSides(":", &.{}, &.{});
    try expectSides("close", &.{.close}, &.{.close});
    try expectSides("minimize:maximize:close", &.{.minimize}, &.{}); // GTK too: "maximize:close" is no name
    try expectSides(" close:Close,minimize ", &.{}, &.{});
    try expectSides(@as([300]u8, @splat(0x78)) ++ ",close:minimize", &.{.close}, &.{.minimize});
}

test "any setting at all is read without harm" {
    var random: std.Random.DefaultPrng = .init(1);
    const words = [_][]const u8{ "close", "minimize", "maximize", ",", ":", ",", "menu", "\x00", "\xff", " " };
    var buf: [256]u8 = undefined;
    for (0..20_000) |_| {
        var n: usize = 0;
        while (random.random().uintLessThan(u8, 14) != 0) {
            const w = words[random.random().uintLessThan(usize, words.len)];
            if (n + w.len > buf.len) break;
            @memcpy(buf[n..][0..w.len], w);
            n += w.len;
        }
        const l: Layout = .parse(buf[0..n]);
        try testing.expect(l.left.len <= 3 and l.right.len <= 3);
    }
}

test "a window that keeps its size has no maximize button" {
    const l = Layout.usual.without(.maximize);
    try testing.expectEqualSlices(Button, &.{ .minimize, .close }, l.right.slice());
}

test "what a click does, in GNOME's words" {
    try testing.expectEqual(.maximize, Action.parse("toggle-maximize").simplest());
    try testing.expectEqual(.maximize, Action.parse("toggle-maximize-vertically").simplest());
    try testing.expectEqual(.minimize, Action.parse("minimize").simplest());
    try testing.expectEqual(.menu, Action.parse("menu").simplest());
    for ([_][]const u8{ "none", "lower", "toggle-shade", "", "something new" }) |s| try testing.expectEqual(.none, Action.parse(s).simplest());
}

test "a press finds the button drawn there, and only there" {
    const b: Bar = .{ .window = .{ .w = 800, .h = 600 }, .layout = .parse("close:minimize,maximize") };
    try testing.expectEqual(.close, b.buttonAt(pad, height / 2).?);
    try testing.expectEqual(null, b.buttonAt(pad - 0.5, height / 2));
    try testing.expectEqual(null, b.buttonAt(pad + button_size, height / 2)); // the gap, or the title
    try testing.expectEqual(.maximize, b.buttonAt(800 - pad - 0.5, height / 2).?);
    try testing.expectEqual(null, b.buttonAt(800 - pad, height / 2));
    try testing.expectEqual(.minimize, b.buttonAt(800 - pad - button_size - button_gap - 1, height / 2).?);
    try testing.expectEqual(null, b.buttonAt(800 - pad - button_size - 1, height / 2)); // between them
    try testing.expectEqual(null, b.buttonAt(pad + 5, 5.5));
    try testing.expectEqual(null, b.buttonAt(pad + 5, 40));
    try testing.expectEqual(null, b.buttonAt(400, height / 2));
}

test "a window resizes from just outside, or just inside where it has no shadow" {
    var b: Bar = .{ .window = .{ .w = 800, .h = 600 } };
    try testing.expectEqual(5, b.edgesAt(2, 2).number());
    try testing.expectEqual(8, b.edgesAt(795, 300).number());
    try testing.expect(!b.edgesAt(400, 300).any());

    b.outside = true;
    try testing.expect(!b.edgesAt(0, 300).any());
    try testing.expect(!b.edgesAt(799.9, 599.9).any());
    try testing.expectEqual(4, b.edgesAt(-3, 300).number());
    try testing.expectEqual(1, b.edgesAt(400, -3).number());
    try testing.expectEqual(10, b.edgesAt(795, 604).number());

    // Tiled to the left: only its right side is free.
    b.outside = false;
    b.edges = .{ .right = true };
    try testing.expect(!b.edgesAt(2, 300).any());
    try testing.expectEqual(8, b.edgesAt(798, 2).number());

    b.edges = .{};
    try testing.expect(!b.edgesAt(798, 598).any());

    // However small, never two sides that face each other.
    const tiny: Bar = .{ .window = .{ .w = 10, .h = 10 } };
    for (0..10) |x| for (0..10) |y| {
        const e = tiny.edgesAt(@floatFromInt(x), @floatFromInt(y));
        try testing.expect(!(e.top and e.bottom) and !(e.left and e.right));
    };
}
