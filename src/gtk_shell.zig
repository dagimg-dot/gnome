//! Mutter's own protocol for GTK, as far as a title bar needs it: a click on
//! the bar is handed to Mutter, which does what the person chose for it in
//! GNOME Tweaks, including what no app can ask for itself (lower the window,
//! maximize it one way only). From GTK's `gtk-shell.xml`.

/// The global in the registry. `get_gtk_surface(id: new_id, surface: object)`.
pub const interface = "gtk_shell1";
pub const get_gtk_surface = 0;

/// `gtk_surface1.release()`, since 4. Before its wl_surface goes.
pub const release = 5;

/// `gtk_surface1.titlebar_gesture(serial: uint, seat: object, gesture: uint)`.
/// The serial is the button press's; Mutter passes over one that isn't.
pub const titlebar_gesture = 6;
pub const titlebar_gesture_since = 5;

pub const Gesture = enum(u32) { double_click = 1, right_click = 2, middle_click = 3 };
