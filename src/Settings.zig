//! What the desktop is set to, from its settings portal over D-Bus, and each
//! change as it happens. No GLib and no allocation: one connection to the
//! session bus, one call for each setting, then the portal's signals.
//!
//!     var s: gnome.Settings = .connect(getenv("DBUS_SESSION_BUS_ADDRESS"));
//!     defer s.close();
//!     s.wait(250);
//!     // Later, whenever `s.fd` can be read:
//!     if (s.receive()) redraw();
//!
//! A setting nobody answered for keeps its default. Desktops other than GNOME
//! answer for the first four; the rest are GNOME's own.
const std = @import("std");
const linux = std.os.linux;
const titlebar = @import("titlebar.zig");

const Settings = @This();

pub const ColorScheme = enum(u8) { none, dark, light };

color_scheme: ColorScheme = .none,
/// The person's accent color, red, green and blue from 0 to 1.
accent: ?[3]f32 = null,
high_contrast: bool = false,
/// GNOME's "Reduced motion", or its older switch for animations turned off.
reduced_motion: bool = false,
/// The title bar's buttons; null until the desktop says.
buttons: ?titlebar.Layout = null,
/// What a click on the title bar does. GNOME's defaults.
double_click: titlebar.Action = .@"toggle-maximize",
middle_click: titlebar.Action = .none,
right_click: titlebar.Action = .menu,

/// For the app's event loop to watch; -1 without a connection. Closed, and
/// -1 again, once the bus is gone: look after every `receive`.
fd: linux.fd_t = -1,

still: bool = false,
no_animations: bool = false,
/// The settings asked for and not answered yet, a bit for each `Key`.
waiting: u32 = 0,
first_call: u32 = 0,
serial: u32 = 0,
/// Bytes still to come of a message too long to keep.
skip: usize = 0,
len: usize = 0,
inbox: [4096]u8 = undefined,

const Key = enum(u5) {
    color_scheme,
    accent,
    contrast,
    reduced_motion,
    animations,
    buttons,
    double_click,
    middle_click,
    right_click,

    const names = std.EnumArray(Key, [2][]const u8).init(.{
        .color_scheme = .{ "org.freedesktop.appearance", "color-scheme" },
        .accent = .{ "org.freedesktop.appearance", "accent-color" },
        .contrast = .{ "org.freedesktop.appearance", "contrast" },
        .reduced_motion = .{ "org.freedesktop.appearance", "reduced-motion" },
        .animations = .{ "org.gnome.desktop.interface", "enable-animations" },
        .buttons = .{ "org.gnome.desktop.wm.preferences", "button-layout" },
        .double_click = .{ "org.gnome.desktop.wm.preferences", "action-double-click-titlebar" },
        .middle_click = .{ "org.gnome.desktop.wm.preferences", "action-middle-click-titlebar" },
        .right_click = .{ "org.gnome.desktop.wm.preferences", "action-right-click-titlebar" },
    });

    fn named(space: []const u8, name: []const u8) ?Key {
        for (std.enums.values(Key)) |k| {
            const n = names.get(k);
            if (std.mem.eql(u8, n[0], space) and std.mem.eql(u8, n[1], name)) return k;
        }
        return null;
    }
};

/// Connects to the bus at `address` (what DBUS_SESSION_BUS_ADDRESS holds)
/// and asks for every setting. The answers come later: `wait` for them, or
/// let `receive` take them. Without a bus, the defaults stand.
pub fn connect(address: ?[]const u8) Settings {
    var s: Settings = .{};
    s.fd = dial(address orelse return s) orelse return s;
    const bus = "org.freedesktop.DBus";
    const portal = "org.freedesktop.portal.Desktop";
    s.call(bus, "/org/freedesktop/DBus", bus, "Hello", &.{});
    // Followed before it is asked for, so no change falls in between.
    for (std.enums.values(Key)) |k| {
        const n = Key.names.get(k);
        var rule: [256]u8 = undefined;
        s.call(bus, "/org/freedesktop/DBus", bus, "AddMatch", &.{std.fmt.bufPrint(
            &rule,
            "type='signal',sender='" ++ portal ++ "',interface='org.freedesktop.portal.Settings',member='SettingChanged',arg0='{s}',arg1='{s}'",
            .{ n[0], n[1] },
        ) catch unreachable});
    }
    s.first_call = s.serial + 1;
    // Read, not the newer ReadOne: every portal there has been has it.
    for (std.enums.values(Key)) |k| {
        if (s.fd < 0) break;
        s.call(portal, "/org/freedesktop/portal/desktop", "org.freedesktop.portal.Settings", "Read", &Key.names.get(k));
        s.waiting |= bit(k);
    }
    return s;
}

/// Gives the answers up to `ms` to come. A portal that is only starting may
/// take longer; what it says then comes through `receive`.
pub fn wait(s: *Settings, ms: u32) void {
    const until = now() + ms;
    while (s.waiting != 0 and s.fd >= 0) {
        const left = until - now();
        if (left <= 0) return;
        var p = [_]linux.pollfd{.{ .fd = s.fd, .events = linux.POLL.IN, .revents = 0 }};
        const rc = linux.poll(&p, 1, @intCast(left));
        if (linux.errno(rc) == .INTR) continue;
        if (linux.errno(rc) != .SUCCESS or rc == 0) return;
        _ = s.receive();
    }
}

/// Takes what has come; true if a setting changed. Never waits.
pub fn receive(s: *Settings) bool {
    if (s.fd < 0) return false;
    var changed = false;
    while (true) {
        const rc = linux.recvfrom(s.fd, s.inbox[s.len..].ptr, s.inbox.len - s.len, linux.MSG.DONTWAIT, null, null);
        switch (linux.errno(rc)) {
            .SUCCESS => {},
            .INTR => continue,
            .AGAIN => return changed,
            else => {
                s.close();
                return changed;
            },
        }
        if (rc == 0) {
            s.close();
            return changed;
        }
        s.len += rc;
        if (s.read()) changed = true;
        if (s.fd < 0) return changed;
    }
}

pub fn close(s: *Settings) void {
    if (s.fd >= 0) _ = linux.close(s.fd);
    s.fd = -1;
    s.waiting = 0;
    s.len = 0;
    s.skip = 0;
}

/// Every whole message in the inbox.
fn read(s: *Settings) bool {
    var changed = false;
    var at: usize = 0;
    while (true) {
        const drop = @min(s.skip, s.len - at);
        s.skip -= drop;
        at += drop;
        const rest = s.inbox[at..s.len];
        if (rest.len < 16) break;

        const endian: std.builtin.Endian = switch (rest[0]) {
            'l' => .little,
            'B' => .big,
            // Not D-Bus: there is no telling where the next message starts.
            else => {
                s.close();
                return changed;
            },
        };
        const body_len: usize = std.mem.readInt(u32, rest[4..8], endian);
        const fields_len: usize = std.mem.readInt(u32, rest[12..16], endian);
        const body_at = std.mem.alignForward(usize, 16 + fields_len, 8);
        if (body_at + body_len > s.inbox.len) {
            s.skip = body_at + body_len;
            continue;
        }
        if (rest.len < body_at + body_len) break;
        if (s.take(rest[1], .{ .b = rest[0 .. 16 + fields_len], .pos = 16, .endian = endian }, .{ .b = rest[body_at..][0..body_len], .endian = endian })) changed = true;
        at += body_at + body_len;
    }
    std.mem.copyForwards(u8, s.inbox[0 .. s.len - at], s.inbox[at..s.len]);
    s.len -= at;
    return changed;
}

/// One message: an answer to a call of ours, or a change.
fn take(s: *Settings, kind: u8, fields_: Reader, body_: Reader) bool {
    var body = body_;
    switch (kind) {
        2, 3 => { // METHOD_RETURN, ERROR
            const to = replyTo(fields_) orelse return false;
            const i = std.math.sub(u32, to, s.first_call) catch return false;
            if (s.first_call == 0 or i >= std.enums.values(Key).len) return false;
            const k: Key = @fromBackingInt(@intCast(i));
            if (s.waiting & bit(k) == 0) return false;
            s.waiting &= ~bit(k);
            return kind == 2 and s.put(k, &body);
        },
        4 => { // SIGNAL: SettingChanged(namespace s, key s, value v)
            const space = body.string() orelse return false;
            const name = body.string() orelse return false;
            const k = Key.named(space, name) orelse return false;
            // Newer than any answer still on its way.
            s.waiting &= ~bit(k);
            return s.put(k, &body);
        },
        else => return false,
    }
}

fn bit(k: Key) u32 {
    return @as(u32, 1) << @backingInt(k);
}

/// Keeps what `r`, at a variant, says of `k`; true if that is new. A value of
/// another type than the setting's is passed over.
fn put(s: *Settings, k: Key, r: *Reader) bool {
    var sig = r.signature() orelse return false;
    // Read answers with a variant in a variant.
    while (std.mem.eql(u8, sig, "v")) sig = r.signature() orelse return false;

    const is = struct {
        fn of(a: []const u8, b: []const u8) bool {
            return std.mem.eql(u8, a, b);
        }
    }.of;
    switch (k) {
        .color_scheme => {
            if (!is(sig, "u")) return false;
            return set(&s.color_scheme, switch (r.uint() orelse return false) {
                1 => .dark,
                2 => .light,
                else => .none,
            });
        },
        .contrast => {
            if (!is(sig, "u")) return false;
            return set(&s.high_contrast, (r.uint() orelse return false) == 1);
        },
        .reduced_motion => {
            if (!is(sig, "u")) return false;
            s.still = (r.uint() orelse return false) == 1;
            return set(&s.reduced_motion, s.still or s.no_animations);
        },
        .animations => {
            if (!is(sig, "b")) return false;
            s.no_animations = (r.uint() orelse return false) == 0;
            return set(&s.reduced_motion, s.still or s.no_animations);
        },
        .accent => {
            if (!is(sig, "(ddd)")) return false;
            var c: [3]f32 = undefined;
            var chosen = true;
            for (&c) |*part| {
                const v = r.double() orelse return false;
                // Out of range is how a desktop says there is none.
                if (!(v >= 0 and v <= 1)) chosen = false else part.* = @floatCast(v);
            }
            return set(&s.accent, if (chosen) c else null);
        },
        .buttons => {
            if (!is(sig, "s")) return false;
            const l: titlebar.Layout = .parse(r.string() orelse return false);
            if (s.buttons) |old| if (std.mem.eql(titlebar.Button, old.left.slice(), l.left.slice()) and
                std.mem.eql(titlebar.Button, old.right.slice(), l.right.slice())) return false;
            s.buttons = l;
            return true;
        },
        .double_click, .middle_click, .right_click => {
            if (!is(sig, "s")) return false;
            const a: titlebar.Action = .parse(r.string() orelse return false);
            return set(switch (k) {
                .double_click => &s.double_click,
                .middle_click => &s.middle_click,
                else => &s.right_click,
            }, a);
        },
    }
}

fn set(at: anytype, value: @TypeOf(at.*)) bool {
    if (std.meta.eql(at.*, value)) return false;
    at.* = value;
    return true;
}

// --- the bus ---------------------------------------------------------------

fn now() i64 {
    var t: linux.timespec = undefined;
    _ = linux.clock_gettime(.MONOTONIC, &t);
    return @as(i64, t.sec) * 1000 + @divFloor(@as(i64, t.nsec), std.time.ns_per_ms);
}

/// The first address of `list` that answers.
fn dial(list: []const u8) ?linux.fd_t {
    var each = std.mem.splitScalar(u8, list, ';');
    while (each.next()) |address| {
        var sa: linux.sockaddr.un = .{ .path = @splat(0) };
        const len = place(address, &sa) orelse continue;
        const rc = linux.socket(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.CLOEXEC, 0);
        if (linux.errno(rc) != .SUCCESS) return null;
        const fd: linux.fd_t = @intCast(rc);
        if (linux.errno(linux.connect(fd, @ptrCast(&sa), len)) == .SUCCESS and greet(fd)) return fd;
        _ = linux.close(fd);
    }
    return null;
}

/// Where "unix:path=/run/user/1000/bus,guid=…" is, and how long that is.
fn place(address: []const u8, sa: *linux.sockaddr.un) ?linux.socklen_t {
    var parts = std.mem.splitScalar(u8, if (std.mem.startsWith(u8, address, "unix:")) address["unix:".len..] else return null, ',');
    while (parts.next()) |part| {
        const name, const value = std.mem.cutScalar(u8, part, '=') orelse continue;
        const hidden = std.mem.eql(u8, name, "abstract");
        if (!hidden and !std.mem.eql(u8, name, "path")) continue;

        var n: usize = @intFromBool(hidden); // an abstract name follows a 0
        var i: usize = 0;
        while (i < value.len) : (n += 1) {
            if (n + 1 >= sa.path.len) return null;
            // What a path may not hold as it is comes as %20.
            if (value[i] == '%') {
                if (i + 3 > value.len) return null;
                sa.path[n] = std.fmt.parseInt(u8, value[i + 1 ..][0..2], 16) catch return null;
                i += 3;
            } else {
                sa.path[n] = value[i];
                i += 1;
            }
        }
        return @intCast(@offsetOf(linux.sockaddr.un, "path") + n + @intFromBool(!hidden));
    }
    return null;
}

/// SASL EXTERNAL: the bus knows us by the socket's credentials.
fn greet(fd: linux.fd_t) bool {
    var uid: [10]u8 = undefined;
    var line: [64]u8 = undefined;
    const digits = std.fmt.bufPrint(&uid, "{d}", .{linux.getuid()}) catch unreachable;
    if (!send(fd, std.fmt.bufPrint(&line, "\x00AUTH EXTERNAL {x}\r\n", .{digits}) catch unreachable)) return false;

    var reply: [128]u8 = undefined;
    var n: usize = 0;
    const until = now() + 250;
    while (std.mem.indexOfScalar(u8, reply[0..n], '\n') == null) {
        const left = until - now();
        if (left <= 0 or n == reply.len) return false;
        var p = [_]linux.pollfd{.{ .fd = fd, .events = linux.POLL.IN, .revents = 0 }};
        const ready = linux.poll(&p, 1, @intCast(left));
        if (linux.errno(ready) == .INTR) continue;
        if (linux.errno(ready) != .SUCCESS or ready == 0) return false;
        const rc = linux.read(fd, reply[n..].ptr, reply.len - n);
        if (linux.errno(rc) != .SUCCESS or rc == 0) return false;
        n += rc;
    }
    return std.mem.startsWith(u8, reply[0..n], "OK") and send(fd, "BEGIN\r\n");
}

fn send(fd: linux.fd_t, bytes: []const u8) bool {
    var off: usize = 0;
    while (off < bytes.len) {
        // A bus that is gone is an error here, not a SIGPIPE.
        const rc = linux.sendto(fd, bytes[off..].ptr, bytes.len - off, linux.MSG.NOSIGNAL, null, 0);
        switch (linux.errno(rc)) {
            .SUCCESS => off += rc,
            .INTR => {},
            else => return false,
        }
    }
    return true;
}

/// A method call with string arguments, sent at once.
fn call(s: *Settings, dest: []const u8, path: []const u8, interface: []const u8, member: []const u8, args: []const []const u8) void {
    if (s.fd < 0) return;
    s.serial += 1;
    var w: Writer = .{};
    w.bytes(&.{ 'l', 1, 0, 1 }); // little-endian, METHOD_CALL, no flags, version 1
    w.uint(0); // the body's length, filled in below, as the fields' is
    w.uint(s.serial);
    w.uint(0);
    w.field(1, 'o', path);
    w.field(2, 's', interface);
    w.field(3, 's', member);
    w.field(6, 's', dest);
    if (args.len > 0) w.field(8, 'g', "ssss"[0..args.len]);
    std.mem.writeInt(u32, w.buf[12..16], @intCast(w.len - 16), .little);
    w.pad(8);
    const body = w.len;
    for (args) |a| w.string(a);
    std.mem.writeInt(u32, w.buf[4..8], @intCast(w.len - body), .little);
    if (!send(s.fd, w.buf[0..w.len])) s.close();
}

/// Holds any call made above: names of ours, and a rule of at most 256.
const Writer = struct {
    buf: [768]u8 = undefined,
    len: usize = 0,

    fn bytes(w: *Writer, b: []const u8) void {
        @memcpy(w.buf[w.len..][0..b.len], b);
        w.len += b.len;
    }

    fn pad(w: *Writer, to: usize) void {
        while (w.len % to != 0) w.bytes(&.{0});
    }

    fn uint(w: *Writer, v: u32) void {
        w.pad(4);
        w.bytes(&std.mem.toBytes(std.mem.nativeToLittle(u32, v)));
    }

    fn string(w: *Writer, s: []const u8) void {
        w.uint(@intCast(s.len));
        w.bytes(s);
        w.bytes(&.{0});
    }

    /// A header field: its code, and a variant of `kind` holding `value`.
    fn field(w: *Writer, code: u8, kind: u8, value: []const u8) void {
        w.pad(8);
        w.bytes(&.{ code, 1, kind, 0 });
        if (kind != 'g') return w.string(value);
        w.bytes(&.{@intCast(value.len)});
        w.bytes(value);
        w.bytes(&.{0});
    }
};

fn replyTo(fields_: Reader) ?u32 {
    var r = fields_;
    while (r.pos < r.b.len) {
        r.pad(8);
        const code = r.byte() orelse return null;
        const sig = r.signature() orelse return null;
        if (sig.len != 1) return null;
        switch (sig[0]) {
            'u' => {
                const v = r.uint() orelse return null;
                if (code == 5) return v;
            },
            's', 'o' => _ = r.string() orelse return null,
            'g' => _ = r.signature() orelse return null,
            else => return null,
        }
    }
    return null;
}

/// D-Bus values in order; null past the end. `b` starts where they align.
const Reader = struct {
    b: []const u8,
    pos: usize = 0,
    endian: std.builtin.Endian = .little,

    fn pad(r: *Reader, to: usize) void {
        r.pos = std.mem.alignForward(usize, r.pos, to);
    }

    fn next(r: *Reader, n: usize) ?[]const u8 {
        if (r.pos > r.b.len or n > r.b.len - r.pos) return null;
        defer r.pos += n;
        return r.b[r.pos..][0..n];
    }

    fn byte(r: *Reader) ?u8 {
        return (r.next(1) orelse return null)[0];
    }

    fn uint(r: *Reader) ?u32 {
        r.pad(4);
        return std.mem.readInt(u32, (r.next(4) orelse return null)[0..4], r.endian);
    }

    fn double(r: *Reader) ?f64 {
        r.pad(8);
        return @bitCast(std.mem.readInt(u64, (r.next(8) orelse return null)[0..8], r.endian));
    }

    fn string(r: *Reader) ?[]const u8 {
        return r.ended(r.uint() orelse return null);
    }

    fn signature(r: *Reader) ?[]const u8 {
        return r.ended(r.byte() orelse return null);
    }

    /// `n` bytes and the 0 after them.
    fn ended(r: *Reader, n: usize) ?[]const u8 {
        const s = r.next(n) orelse return null;
        _ = r.byte() orelse return null;
        return s;
    }
};

test {
    _ = @import("tests_settings.zig");
}
