//! What an app that draws itself needs to look and behave at home on GNOME,
//! without GTK: the desktop's settings, the title bar's shape and rules, and
//! the shadow and corners around it. Only std, and nothing about how the
//! app draws or talks to the compositor. README.md has the facts behind it.
pub const Settings = @import("Settings.zig");
pub const titlebar = @import("titlebar.zig");
pub const shadow = @import("shadow.zig");
pub const corners = @import("corners.zig");
pub const gtk_shell = @import("gtk_shell.zig");

pub const Layout = titlebar.Layout;
pub const Button = titlebar.Button;
pub const Action = titlebar.Action;

test {
    @import("std").testing.refAllDecls(@This());
}
