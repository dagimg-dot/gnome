//! The shadow of a floating window. Drawn at a quarter of its size, for the
//! compositor to scale up: a blur doesn't show it, and it costs a 16th of
//! the memory. It belongs on a surface of its own under the window's.
const std = @import("std");
const radius = @import("corners.zig").radius;

/// How far it reaches past the window, in points.
pub const margin = 24;
/// A drawn pixel covers this many points each way.
pub const coarse = 4;

/// Each is the window's shape grown by `spread` and blurred: CSS's blur
/// radius is twice `sigma`.
const Layer = struct { sigma: f32, spread: f32, alpha: f32 };
const focused = [_]Layer{ .{ .sigma = 7, .spread = 5, .alpha = 0.15 }, .{ .sigma = 2.5, .spread = 2, .alpha = 0.10 } };
const backdrop = [_]Layer{.{ .sigma = 5, .spread = 5, .alpha = 0.08 }};

/// The pixels a side takes, for a window `points` long there.
pub fn across(points: u31) u31 {
    return (points + 2 * margin + coarse - 1) / coarse;
}

/// The shadow of a window `w` × `h` points, into `across(w)` × `across(h)`
/// 32-bit premultiplied pixels that start as 0. All black, so only the top
/// byte (the alpha, in ARGB) is ever written.
pub fn draw(pixels: []u32, w: u31, h: u31, active: bool) void {
    const layers: []const Layer = if (active) &focused else &backdrop;
    const hw = @as(f32, @floatFromInt(w)) / 2;
    const hh = @as(f32, @floatFromInt(h)) / 2;
    // The window covers what is further in than its corners.
    const inner = radius + coarse;
    const stride: usize = across(w);
    for (0..pixels.len / stride) |row| {
        const y = (@as(f32, @floatFromInt(row)) + 0.5) * coarse - margin - hh;
        for (pixels[row * stride ..][0..stride], 0..) |*out, col| {
            const x = (@as(f32, @floatFromInt(col)) + 0.5) * coarse - margin - hw;
            if (@abs(x) < hw - inner and @abs(y) < hh - inner) continue;
            var clear: f32 = 1;
            for (layers) |l| clear *= 1 - l.alpha * blurred(x, y, hw + l.spread, hh + l.spread, radius + l.spread, l.sigma);
            out.* = @as(u32, @intFromFloat(@round(std.math.clamp(1 - clear, 0, 1) * 255))) << 24;
        }
    }
}

/// How much of a rounded box, `hw` × `hh` from its middle, a blur leaves at
/// `x`, `y`: exact along a row, and summed over `steps` of the rows near it.
fn blurred(x: f32, y: f32, hw: f32, hh: f32, corner: f32, sigma: f32) f32 {
    const steps = 8;
    const from = std.math.clamp(-3 * sigma, y - hh, y + hh);
    const to = std.math.clamp(3 * sigma, y - hh, y + hh);
    const step = (to - from) / steps;
    var sum: f32 = 0;
    for (0..steps) |i| {
        const at = from + step * (@as(f32, @floatFromInt(i)) + 0.5);
        const past = @min(hh - corner - @abs(y - at), 0);
        const half = hw - corner + @sqrt(@max(0, corner * corner - past * past));
        const k = @sqrt(0.5) / sigma;
        const row = 0.5 * (erf((x + half) * k) - erf((x - half) * k));
        sum += row * @exp(-(at * at) / (2 * sigma * sigma)) / (@sqrt(2 * std.math.pi) * sigma) * step;
    }
    return sum;
}

fn erf(x: f32) f32 {
    const a = @abs(x);
    var y = 1 + (0.278393 + (0.230389 + 0.078108 * (a * a)) * a) * a;
    y *= y;
    return std.math.copysign(1 - 1 / (y * y), x);
}

const testing = std.testing;

test "darkest at the window's edge, gone at its own, and lighter without the focus" {
    const gpa = testing.allocator;
    const w, const h = .{ 401, 300 };
    const stride: usize = across(w);
    const px = try gpa.alloc(u32, stride * across(h));
    defer gpa.free(px);
    @memset(px, 0);
    draw(px, w, h, true);

    const mid = px[across(h) / 2 * stride ..][0..stride];
    const edge = mid[margin / coarse - 1] >> 24;
    try testing.expect(edge > 30 and edge < 70);
    try testing.expect(mid[0] >> 24 < 4 and mid[stride - 1] >> 24 < 4);
    for (mid[1 .. margin / coarse], mid[0 .. margin / coarse - 1]) |in, out| try testing.expect(in >= out);
    for (px) |p| try testing.expectEqual(0, p & 0xffffff);

    @memset(px, 0);
    draw(px, w, h, false);
    try testing.expect(mid[margin / coarse - 1] >> 24 < edge);
}

test "a window of any size has one, the same on both sides" {
    var px: [80 * 80]u32 = undefined;
    for ([_]u31{ 1, 2, 7, 16, 40, 200 }) |w| for ([_]u31{ 1, 5, 48, 200 }) |h| {
        const stride: usize = across(w);
        const all = px[0 .. stride * across(h)];
        @memset(all, 0);
        draw(all, w, h, true);
        // Even only where the window is a whole number of pixels wide.
        if (w % coarse == 0) for (0..across(h)) |y| for (0..stride / 2) |x| {
            const a: i64 = all[y * stride + x] >> 24;
            const b: i64 = all[y * stride + stride - 1 - x] >> 24;
            try testing.expect(@abs(a - b) <= 1);
        };
    };
}
