//! The round corners of a window that floats. One that is maximized,
//! fullscreen or tiled is square.
const std = @import("std");

/// In points.
pub const radius: f32 = 15;
/// The line libadwaita draws just inside a floating window, one point wide:
/// this much white. It parts a dark window from what is dark behind it.
pub const outline: f32 = 0.07;

/// Cuts a window's corners, `r` pixels round, from its 32-bit premultiplied
/// pixels, `width` to a row. Only within `region` (left, top, right, bottom),
/// which was just drawn: a corner cut twice would thin.
pub fn cut(pixels: [][4]u8, width: usize, r: f32, region: [4]usize) void {
    if (width == 0) return;
    const height = pixels.len / width;
    const n: usize = @min(@as(usize, @intFromFloat(@ceil(@max(r, 0)))), width / 2, height / 2);
    for (0..n) |dy| for ([_]usize{ dy, height - 1 - dy }) |y| {
        if (y < region[1] or y >= region[3]) continue;
        for (0..n) |dx| {
            const cx = r - @as(f32, @floatFromInt(dx)) - 0.5;
            const cy = r - @as(f32, @floatFromInt(dy)) - 0.5;
            if (cx <= 0 or cy <= 0) continue;
            const shown = std.math.clamp(r - @sqrt(cx * cx + cy * cy) + 0.5, 0, 1);
            if (shown >= 1) continue;
            for ([_]usize{ dx, width - 1 - dx }) |x| {
                if (x < region[0] or x >= region[2]) continue;
                // Premultiplied: the colors go with the alpha.
                for (&pixels[y * width + x]) |*b| b.* = @intFromFloat(@round(@as(f32, @floatFromInt(b.*)) * shown));
            }
        }
    };
}

const testing = std.testing;

test "corners are cut evenly, and only where they were just drawn" {
    var px: [40 * 30][4]u8 = @splat(@splat(255));
    cut(&px, 40, 10, .{ 0, 0, 40, 30 });
    for (0..15) |y| for (0..20) |x| {
        const a = px[y * 40 + x];
        try testing.expectEqual(a, px[y * 40 + 39 - x]);
        try testing.expectEqual(a, px[(29 - y) * 40 + x]);
        try testing.expectEqual(a, px[(29 - y) * 40 + 39 - x]);
    };
    try testing.expectEqual(0, px[0][3]);
    try testing.expectEqual(255, px[10][3]);
    try testing.expectEqual(255, px[10 * 40][3]);

    px = @splat(@splat(255));
    cut(&px, 40, 10, .{ 0, 0, 20, 30 });
    try testing.expectEqual(0, px[0][3]);
    try testing.expectEqual(255, px[39][3]);
}

test "a window smaller than its corners is no trouble" {
    var px: [6][4]u8 = @splat(@splat(255));
    for ([_]usize{ 0, 1, 2, 3, 6 }) |w| cut(&px, w, 15, .{ 0, 0, 6, 6 });
    cut(&px, 3, 0, .{ 0, 0, 3, 2 });
    cut(px[0..0], 3, 15, .{ 0, 0, 3, 2 });
}
