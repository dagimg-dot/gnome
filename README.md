# gnome

What an app that draws itself needs to look and behave at home on GNOME, without GTK. Zig 0.17, only the standard library, no allocation. Linux only.

GNOME draws no title bar for any app. GTK apps get one from GTK; every other app has to draw its own, and follow what the person chose in Settings and GNOME Tweaks. This package has the sizes, the rules and the settings for that. It draws no widgets and opens no windows: that stays with the app or its toolkit.

| Part | What it does |
|---|---|
| `Settings` | Reads the desktop's settings over D-Bus, and each change as it happens |
| `titlebar` | The bar's sizes, which buttons go where, and what a press on it means |
| `shadow` | Draws the shadow of a floating window |
| `corners` | Cuts a window's round corners |
| `gtk_shell` | The numbers for handing a click on the bar to GNOME |

## Use it

```sh
zig fetch --save git+https://github.com/dagimg-dot/gnome
```

```zig
// build.zig
exe.root_module.addImport("gnome", b.dependency("gnome", .{ .target = target, .optimize = optimize }).module("gnome"));
```

```zig
const gnome = @import("gnome");

var s: gnome.Settings = .connect(init.environ_map.get("DBUS_SESSION_BUS_ADDRESS"));
defer s.close();
s.wait(250); // up to a quarter second for the first answers

const dark = s.color_scheme == .dark;

const bar: gnome.titlebar.Bar = .{
    .window = .{ .w = 800, .h = 600 },
    .layout = s.buttons orelse .usual,
};
if (bar.buttonAt(x, y)) |button| ...

// In the event loop, when s.fd can be read:
if (s.receive()) redraw();
```

`zig build show` prints what this desktop is set to, and each change. `zig build test` runs the tests.

An app made with nanoui needs none of this: nanoui's Wayland client uses the package for its windows.

## Not only GNOME

`Settings` asks the XDG desktop portal, which KDE, niri and others have too. They answer for the color scheme, accent color, contrast and reduced motion. The rest are GNOME's own settings, given by portals that read GNOME's settings. Whatever isn't answered keeps its default, and with no bus at all everything does.

KDE and niri draw title bars themselves when asked through `xdg-decoration`. Ask for that first, and draw this one only where it is missing or refused.

## The facts

### Settings

| Field | Portal namespace and key | Type |
|---|---|---|
| `color_scheme` | `org.freedesktop.appearance` `color-scheme` | `u`: 0 none, 1 dark, 2 light |
| `accent` | `org.freedesktop.appearance` `accent-color` | `(ddd)`; out of 0 to 1 means none |
| `high_contrast` | `org.freedesktop.appearance` `contrast` | `u`: 1 is high |
| `reduced_motion` | `org.freedesktop.appearance` `reduced-motion`, and `org.gnome.desktop.interface` `enable-animations` | `u`: 1 is reduced; `b` |
| `buttons` | `org.gnome.desktop.wm.preferences` `button-layout` | `s` |
| `double_click`, `middle_click`, `right_click` | the same, `action-double-click-titlebar` and so on | `s` |

- `Read` answers with a variant inside a variant. `ReadOne` does not, but older portals lack it.
- A portal that is only starting answers late. Never wait for it for long, and take the answer when it comes.

### Title bar

From libadwaita 1.10, in points:

- 46 high, with corners 15 round. The title is in the window's middle, bold.
- Buttons are 24 wide circles, each in a 34 wide target, 3 apart, 6 from the edge. The circle is 10% of the text's color, 15% under the pointer, 30% pressed.
- Without the focus, everything in the bar is at 50%.
- A line one point wide, 7% white, just inside the window's edge.
- The shadow is two black layers: blur 14, spread 5, 15%; and blur 5, spread 2, 10%. Without the focus it is one: blur 10, spread 5, 8%.
- Maximized, fullscreen and tiled windows are square and have no shadow.

### Buttons

`button-layout` is what GNOME Tweaks changes. The default is `appmenu:close`: only a close button, on the right.

- Names before the first `:` go left, the rest right. Without a `:`, GTK puts them all on both sides.
- Names an app doesn't know (`appmenu`, `icon`, `spacer`) are passed over.
- A window that keeps its size has no maximize button. A dialog has neither that nor minimize.
- This package leaves out a name written twice on one side. GTK shows it twice.

### Clicks

- Each of the three clicks can be `toggle-maximize`, `toggle-maximize-horizontally`, `toggle-maximize-vertically`, `minimize`, `lower`, `menu` or `none`. Defaults: double maximizes, right opens the menu, middle does nothing.
- An app can't lower itself or maximize one way only. Mutter can: `gtk_surface1.titlebar_gesture`, since version 5 of `gtk_shell1`, with the serial of the button press. Where it is missing, `Action.simplest` is what any compositor can be asked for.

### The window

- `xdg_surface.set_window_geometry` leaves the shadow out, or the window snaps to the wrong place.
- A `configure` of 0 by 0 means the app chooses. Mutter sends it to a window that stops being tiled: keep the last floating size.
- Tiled edges can still be moved. From version 7, `xdg_wm_base` says which can't, as `constrained_left` and so on. Those also mark a window maximized one way.
- The person resizes from up to 10 points outside the window, so the shadow has to take the pointer there.

## Where the facts are from

- [GTK's title bar clicks](https://gitlab.gnome.org/GNOME/gtk/-/blob/main/gtk/gtkwindowhandle.c) and [buttons](https://gitlab.gnome.org/GNOME/gtk/-/blob/main/gtk/gtkwindowcontrols.c)
- [The gtk_shell protocol](https://gitlab.gnome.org/GNOME/gtk/-/blob/main/gdk/wayland/protocol/gtk-shell.xml) and [Mutter's side of it](https://gitlab.gnome.org/GNOME/mutter/-/blob/main/src/wayland/meta-wayland-gtk-shell.c)
- libadwaita 1.10's own style sheet, as shipped in Fedora 45
- xdg-shell, from wayland-protocols
- GNOME 51 itself, driven with a real pointer and keyboard through nanoui's title bar

## License

MIT. It isn't part of GNOME or made by it.
