//! `zig build show`: this desktop's settings, and each change until Ctrl+C.
const std = @import("std");
const gnome = @import("gnome");

pub fn main(init: std.process.Init) !void {
    var s: gnome.Settings = .connect(init.environ_map.get("DBUS_SESSION_BUS_ADDRESS"));
    defer s.close();
    s.wait(1000);
    print(&s);
    while (s.fd >= 0) {
        var p = [_]std.os.linux.pollfd{.{ .fd = s.fd, .events = std.os.linux.POLL.IN, .revents = 0 }};
        _ = std.os.linux.poll(&p, 1, -1);
        if (s.receive()) print(&s);
    }
}

fn print(s: *const gnome.Settings) void {
    std.debug.print("\ncolor scheme    {t}\naccent          {any}\nhigh contrast   {}\nreduced motion  {}\n", .{ s.color_scheme, s.accent, s.high_contrast, s.reduced_motion });
    if (s.buttons) |b| std.debug.print("buttons         left {any}, right {any}\n", .{ b.left.slice(), b.right.slice() }) else std.debug.print("buttons         not set\n", .{});
    std.debug.print("double click    {t}\nmiddle click    {t}\nright click     {t}\n", .{ s.double_click, s.middle_click, s.right_click });
}
