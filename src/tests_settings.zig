//! `Settings` against a bus made up here: what it asks, and what it makes of
//! any answer.
const std = @import("std");
const linux = std.os.linux;
const testing = std.testing;
const Settings = @import("Settings.zig");

/// A message as a portal writes it, in either byte order.
const Message = struct {
    buf: [8192]u8 = undefined,
    len: usize = 0,
    endian: std.builtin.Endian = .little,
    body: usize = 0,

    fn bytes(m: *Message, b: []const u8) void {
        @memcpy(m.buf[m.len..][0..b.len], b);
        m.len += b.len;
    }
    fn pad(m: *Message, to: usize) void {
        while ((m.len - m.body) % to != 0) m.bytes(&.{0});
    }
    fn uint(m: *Message, v: u32) void {
        m.pad(4);
        std.mem.writeInt(u32, m.buf[m.len..][0..4], v, m.endian);
        m.len += 4;
    }
    fn double(m: *Message, v: f64) void {
        m.pad(8);
        std.mem.writeInt(u64, m.buf[m.len..][0..8], @bitCast(v), m.endian);
        m.len += 8;
    }
    fn string(m: *Message, s: []const u8) void {
        m.uint(@intCast(s.len));
        m.bytes(s);
        m.bytes(&.{0});
    }
    fn signature(m: *Message, s: []const u8) void {
        m.bytes(&.{@intCast(s.len)});
        m.bytes(s);
        m.bytes(&.{0});
    }

    /// `to`: the call it answers, 0 for a signal.
    fn start(endian: std.builtin.Endian, kind: u8, to: u32) Message {
        var m: Message = .{ .endian = endian };
        m.bytes(&.{ if (endian == .little) 'l' else 'B', kind, 0, 1 });
        m.uint(0);
        m.uint(77);
        m.uint(0);
        // A field that is passed over, then the one that counts.
        m.bytes(&.{7});
        m.signature("s");
        m.string(":1.42");
        if (to != 0) {
            m.pad(8);
            m.bytes(&.{5});
            m.signature("u");
            m.uint(to);
        }
        std.mem.writeInt(u32, m.buf[12..16], @intCast(m.len - 16), endian);
        m.pad(8);
        m.body = m.len;
        return m;
    }

    fn end(m: *Message) []const u8 {
        std.mem.writeInt(u32, m.buf[4..8], @intCast(m.len - m.body), m.endian);
        return m.buf[0..m.len];
    }

    const Value = union(enum) { u: u32, b: bool, s: []const u8, ddd: [3]f64 };

    fn value(m: *Message, v: Value) void {
        switch (v) {
            .u => |x| {
                m.signature("u");
                m.uint(x);
            },
            .b => |x| {
                m.signature("b");
                m.uint(@intFromBool(x));
            },
            .s => |x| {
                m.signature("s");
                m.string(x);
            },
            .ddd => |x| {
                m.signature("(ddd)");
                for (x) |d| m.double(d);
            },
        }
    }

    fn change(endian: std.builtin.Endian, space: []const u8, name: []const u8, v: Value) Message {
        var m = start(endian, 4, 0);
        m.string(space);
        m.string(name);
        m.value(v);
        return m;
    }
};

const look = "org.freedesktop.appearance";
const wm = "org.gnome.desktop.wm.preferences";

const Pair = struct {
    s: Settings,
    bus: linux.fd_t,

    fn init() !Pair {
        var fds: [2]i32 = undefined;
        if (linux.errno(linux.socketpair(linux.AF.UNIX, linux.SOCK.STREAM, 0, &fds)) != .SUCCESS) return error.SocketPair;
        return .{ .s = .{ .fd = fds[0], .first_call = 11, .waiting = 0x1ff }, .bus = fds[1] };
    }
    fn deinit(p: *Pair) void {
        p.s.close();
        if (p.bus >= 0) _ = linux.close(p.bus);
    }
    fn say(p: *Pair, b: []const u8) !void {
        if (linux.write(p.bus, b.ptr, b.len) != b.len) return error.ShortWrite;
    }
    fn says(p: *Pair, m: *Message) !bool {
        try p.say(m.end());
        return p.s.receive();
    }
};

test "each setting is taken from a change, in either byte order" {
    for ([_]std.builtin.Endian{ .little, .big }) |e| {
        var p: Pair = try .init();
        defer p.deinit();
        const s = &p.s;

        var m: Message = .change(e, look, "color-scheme", .{ .u = 1 });
        try testing.expect(try p.says(&m));
        try testing.expectEqual(.dark, s.color_scheme);
        try testing.expect(!try p.says(&m)); // the same again is no change
        m = .change(e, look, "color-scheme", .{ .u = 2 });
        try testing.expect(try p.says(&m));
        try testing.expectEqual(.light, s.color_scheme);
        m = .change(e, look, "color-scheme", .{ .u = 9 });
        try testing.expect(try p.says(&m));
        try testing.expectEqual(.none, s.color_scheme);

        m = .change(e, look, "contrast", .{ .u = 1 });
        try testing.expect(try p.says(&m) and s.high_contrast);

        m = .change(e, look, "accent-color", .{ .ddd = .{ 0.25, 0.5, 1 } });
        try testing.expect(try p.says(&m));
        try testing.expectEqual([3]f32{ 0.25, 0.5, 1 }, s.accent.?);
        for ([_]f64{ -1, 1.5, std.math.nan(f64), std.math.inf(f64) }) |none| {
            m = .change(e, look, "accent-color", .{ .ddd = .{ 0.25, none, 1 } });
            _ = try p.says(&m);
            try testing.expectEqual(null, s.accent);
        }

        m = .change(e, wm, "button-layout", .{ .s = "close:minimize" });
        try testing.expect(try p.says(&m));
        try testing.expect(!try p.says(&m));
        try testing.expectEqual(.close, s.buttons.?.left.slice()[0]);
        m = .change(e, wm, "action-double-click-titlebar", .{ .s = "minimize" });
        try testing.expect(try p.says(&m) and s.double_click == .minimize);
        m = .change(e, wm, "action-middle-click-titlebar", .{ .s = "lower" });
        try testing.expect(try p.says(&m) and s.middle_click == .lower);
        m = .change(e, wm, "action-right-click-titlebar", .{ .s = "toggle-shade" });
        try testing.expect(try p.says(&m) and s.right_click == .none);
    }
}

test "motion is reduced by either setting" {
    var p: Pair = try .init();
    defer p.deinit();
    var off: Message = .change(.little, "org.gnome.desktop.interface", "enable-animations", .{ .b = false });
    var on: Message = .change(.little, "org.gnome.desktop.interface", "enable-animations", .{ .b = true });
    var still: Message = .change(.little, look, "reduced-motion", .{ .u = 1 });
    var free: Message = .change(.little, look, "reduced-motion", .{ .u = 0 });
    try testing.expect(try p.says(&off) and p.s.reduced_motion);
    try testing.expect(!try p.says(&still) and p.s.reduced_motion);
    try testing.expect(!try p.says(&on) and p.s.reduced_motion);
    try testing.expect(try p.says(&free) and !p.s.reduced_motion);
}

test "an answer counts for the call it answers, once, and an error for nothing" {
    var p: Pair = try .init();
    defer p.deinit();
    const s = &p.s;

    var other: Message = .start(.little, 2, 10); // the last AddMatch
    try testing.expect(!try p.says(&other));
    try testing.expectEqual(0x1ff, s.waiting);

    var dark: Message = .start(.little, 2, 11);
    dark.signature("v"); // Read's: a variant in the variant
    dark.value(.{ .u = 1 });
    try testing.expect(try p.says(&dark) and s.color_scheme == .dark);
    try testing.expectEqual(0x1fe, s.waiting);

    var failed: Message = .start(.little, 3, 12);
    failed.string("Requested setting not found");
    try testing.expect(!try p.says(&failed));
    try testing.expectEqual(0x1fc, s.waiting);

    // Another answer to the same call, and ones to calls never made.
    var light: Message = .start(.little, 2, 11);
    light.value(.{ .u = 2 });
    try testing.expect(!try p.says(&light));
    for ([_]u32{ 0, 1, 20, 0xffffffff }) |to| {
        var m: Message = .start(.little, 2, to);
        m.value(.{ .u = 2 });
        try testing.expect(!try p.says(&m));
    }
    try testing.expectEqual(.dark, s.color_scheme);
}

test "what is not for us, or not what it should be, changes nothing" {
    var p: Pair = try .init();
    defer p.deinit();
    const before = p.s;
    var all = [_]Message{
        .change(.little, look, "color-scheme", .{ .s = "dark" }),
        .change(.little, look, "accent-color", .{ .u = 1 }),
        .change(.little, wm, "button-layout", .{ .u = 1 }),
        .change(.little, wm, "color-scheme", .{ .u = 1 }), // another namespace's
        .change(.little, look, "something-new", .{ .u = 1 }),
        .start(.little, 4, 0), // a signal with nothing in it
        .start(.little, 1, 0), // a call
    };
    var name: Message = .start(.little, 4, 0); // the bus's NameAcquired
    name.string(":1.7");
    for (&all) |*m| try testing.expect(!try p.says(m));
    try testing.expect(!try p.says(&name));
    try testing.expectEqual(before.color_scheme, p.s.color_scheme);
    try testing.expectEqual(null, p.s.buttons);
    try testing.expect(p.s.fd >= 0);
}

test "messages come whole, a byte at a time, or many at once" {
    var p: Pair = try .init();
    defer p.deinit();
    var a: Message = .change(.little, look, "color-scheme", .{ .u = 1 });
    var b: Message = .change(.big, wm, "button-layout", .{ .s = "close:" });
    var changes: usize = 0;
    for ([_][]const u8{ a.end(), b.end() }) |m| for (m) |byte| {
        try p.say(&.{byte});
        if (p.s.receive()) changes += 1;
    };
    try testing.expectEqual(2, changes);

    for (0..60) |i| {
        a = .change(.little, look, "color-scheme", .{ .u = @intCast(i % 2 + 1) });
        try p.say(a.end());
    }
    try testing.expect(p.s.receive());
    try testing.expectEqual(.light, p.s.color_scheme);
}

test "a message too long to keep is passed over, and the next is read" {
    var p: Pair = try .init();
    defer p.deinit();
    for ([_]usize{ 3900, 4096, 5000, 7900 }, 0..) |n, i| {
        const long: [7900]u8 = @splat('x');
        var m: Message = .change(.little, wm, "button-layout", .{ .s = long[0..n] });
        const at = m.end();
        // In two parts, so the end comes when the start is forgotten.
        try p.say(at[0 .. at.len / 2]);
        _ = p.s.receive();
        try p.say(at[at.len / 2 ..]);
        _ = p.s.receive();
        m = .change(.little, look, "color-scheme", .{ .u = @intCast(i % 2 + 1) });
        try testing.expect(try p.says(&m));
    }
}

test "a bus that goes, or speaks something else, is left" {
    var p: Pair = try .init();
    defer p.deinit();
    var m: Message = .change(.little, look, "color-scheme", .{ .u = 1 });
    try p.say(m.end());
    _ = linux.close(p.bus);
    p.bus = -1;
    try testing.expect(p.s.receive()); // its last word still counts
    try testing.expectEqual(-1, p.s.fd);
    try testing.expect(!p.s.receive());

    var q: Pair = try .init();
    defer q.deinit();
    try q.say("HTTP/1.1 400 Bad Request\r\n\r\n");
    try testing.expect(!q.s.receive());
    try testing.expectEqual(-1, q.s.fd);
}

test "no broken message does harm" {
    var random: std.Random.DefaultPrng = .init(7);
    const r = random.random();
    var good: [6]Message = undefined;
    for (&good, 0..) |*m, i| m.* = .change(if (i % 2 == 0) .little else .big, if (i < 4) look else wm, ([_][]const u8{ "color-scheme", "contrast", "accent-color", "reduced-motion", "button-layout", "action-right-click-titlebar" })[i], switch (i) {
        0, 1, 3 => .{ .u = 1 },
        2 => .{ .ddd = .{ 0.1, 0.2, 0.3 } },
        else => .{ .s = "close:minimize" },
    });

    var p: Pair = try .init();
    defer p.deinit();
    for (0..200_000) |_| {
        var m = good[r.uintLessThan(usize, good.len)];
        const b = m.end().len;
        for (0..r.uintLessThan(usize, 5)) |_| m.buf[r.uintLessThan(usize, b)] = r.int(u8);
        const n = if (r.uintLessThan(u8, 4) == 0) r.uintLessThan(usize, b) + 1 else b;
        // Straight into the inbox: the socket has been tried above.
        const s = &p.s;
        if (s.len + n > s.inbox.len or s.skip > 1 << 20) {
            s.len = 0;
            s.skip = 0;
        }
        const fd = s.fd;
        try p.say(m.buf[0..n]);
        _ = s.receive();
        if (s.fd < 0) {
            _ = fd;
            _ = linux.close(p.bus);
            p = try .init();
        }
    }
}

/// A bus and portal in one, for one app: greets it, then answers its calls
/// for settings after `late` ms.
const Bus = struct {
    listener: linux.fd_t,
    address: [64]u8 = undefined,
    address_len: usize = 0,
    late: i32 = 0,
    greeting: []const u8 = "OK 0123456789abcdef\r\n",
    heard: [16384]u8 = undefined,
    heard_len: usize = 0,

    fn listen(b: *Bus, n: u32) !void {
        var sa: linux.sockaddr.un = .{ .path = @splat(0) };
        const name = try std.fmt.bufPrint(sa.path[1..], "gnome-test {d}-{d}", .{ linux.getpid(), n });
        b.listener = @intCast(linux.socket(linux.AF.UNIX, linux.SOCK.STREAM, 0));
        const len: linux.socklen_t = @intCast(@offsetOf(linux.sockaddr.un, "path") + 1 + name.len);
        if (linux.errno(linux.bind(b.listener, @ptrCast(&sa), len)) != .SUCCESS) return error.Bind;
        if (linux.errno(linux.listen(b.listener, 1)) != .SUCCESS) return error.Listen;
        // The space comes as an address has to write it, after one nobody is at.
        b.address_len = (try std.fmt.bufPrint(&b.address, "unix:path=/nowhere;unix:abstract=gnome-test%20{d}-{d},guid=1", .{ linux.getpid(), n })).len;
    }

    fn hear(b: *Bus, fd: linux.fd_t, enough: []const u8, times: usize) !void {
        while (std.mem.count(u8, b.heard[0..b.heard_len], enough) < times) {
            const n = linux.read(fd, b.heard[b.heard_len..].ptr, b.heard.len - b.heard_len);
            if (linux.errno(n) != .SUCCESS or n == 0) return error.Gone;
            b.heard_len += n;
        }
    }

    fn serve(b: *Bus) !void {
        const fd: linux.fd_t = @intCast(linux.accept4(b.listener, null, null, 0));
        defer _ = linux.close(fd);
        try b.hear(fd, "\r\n", 1);
        _ = linux.write(fd, b.greeting.ptr, b.greeting.len);
        try b.hear(fd, "action-right-click-titlebar\x00", 1);
        if (b.late > 0) {
            var none: [1]linux.pollfd = undefined;
            _ = linux.poll(&none, 0, b.late);
        }
        // Hello and nine rules come first: the settings are calls 11 to 19.
        for (11..20) |to| {
            var m: Message = .start(.little, if (to == 14) 3 else 2, @intCast(to));
            switch (to) {
                11 => m.value(.{ .u = 1 }),
                12 => m.value(.{ .ddd = .{ 0.5, 0.5, 0.5 } }),
                13 => m.value(.{ .u = 1 }),
                14 => m.string("not found"),
                15 => m.value(.{ .b = false }),
                16 => m.value(.{ .s = "appmenu:close" }),
                17 => m.value(.{ .s = "lower" }),
                18 => m.value(.{ .s = "menu" }),
                else => m.value(.{ .s = "none" }),
            }
            const out = m.end();
            _ = linux.sendto(fd, out.ptr, out.len, linux.MSG.NOSIGNAL, null, 0);
        }
        // Until the app is done.
        var last: [1]u8 = undefined;
        while (true) {
            const n = linux.read(fd, &last, 1);
            if (linux.errno(n) != .SUCCESS or n == 0) return;
        }
    }
};

test "a whole conversation: greeted, asked, answered" {
    var bus: Bus = .{ .listener = -1 };
    try bus.listen(1);
    defer _ = linux.close(bus.listener);
    const t = try std.Thread.spawn(.{}, Bus.serve, .{&bus});
    defer t.join();
    var s: Settings = .connect(bus.address[0..bus.address_len]);
    defer s.close();
    s.wait(5000);

    try testing.expectEqual(0, s.waiting);
    try testing.expectEqual(.dark, s.color_scheme);
    try testing.expectEqual(0.5, s.accent.?[0]);
    try testing.expect(s.high_contrast and s.reduced_motion);
    try testing.expectEqual(.close, s.buttons.?.right.slice()[0]);
    try testing.expectEqual(.lower, s.double_click);
    try testing.expectEqual(.menu, s.middle_click);
    try testing.expectEqual(.none, s.right_click);
}

test "a portal that is late is not waited for, and still heard" {
    var bus: Bus = .{ .listener = -1, .late = 300 };
    try bus.listen(2);
    defer _ = linux.close(bus.listener);
    const t = try std.Thread.spawn(.{}, Bus.serve, .{&bus});
    defer t.join();
    var s: Settings = .connect(bus.address[0..bus.address_len]);
    defer s.close();
    s.wait(30);
    try testing.expectEqual(0x1ff, s.waiting);
    try testing.expectEqual(null, s.buttons);

    s.wait(5000);
    try testing.expectEqual(0, s.waiting);
    try testing.expectEqual(.dark, s.color_scheme);
}

test "no bus, no such bus, or one that turns us away: the defaults" {
    var long: [200]u8 = @splat('a');
    @memcpy(long[0..10], "unix:path=");
    for ([_]?[]const u8{ null, "", ";", "unix:", "unix:path", "unix:path=/tmp/nothing-here", "tcp:host=localhost,port=1", "unix:abstract=%2", "unix:abstract=%zz", &long }) |address| {
        var s: Settings = .connect(address);
        defer s.close();
        s.wait(1000);
        try testing.expectEqual(-1, s.fd);
        try testing.expect(!s.receive());
        try testing.expectEqual(null, s.buttons);
        try testing.expectEqual(.@"toggle-maximize", s.double_click);
    }

    var bus: Bus = .{ .listener = -1, .greeting = "REJECTED EXTERNAL\r\n" };
    try bus.listen(3);
    defer _ = linux.close(bus.listener);
    const t = try std.Thread.spawn(.{}, struct {
        fn run(b: *Bus) void {
            b.serve() catch {};
        }
    }.run, .{&bus});
    defer t.join();
    var s: Settings = .connect(bus.address[0..bus.address_len]);
    defer s.close();
    try testing.expectEqual(-1, s.fd);
}
