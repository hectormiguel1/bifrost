// Device-independent draw list. Coordinates are logical pixels, origin at top left.
package scene

import "../layout"

Rect :: layout.Rect
Color :: distinct [4]f32 // Straight alpha, sRGB.

// Consecutive quads paint back to front. The GPU reads this structure directly.
Quad :: struct {
	bounds, clip:         Rect,
	color, border_color:  Color,
	// A negative border_width marks a backdrop-blur quad (paint emits it behind a non-image element with an image
	// ancestor). Its magnitude is the blur radius in logical px; gpu/shaders/quad.frag blurs when style.y < 0.
	radius, border_width: f32,
	uv:                   [4]f32, // Normalized atlas corners. All zero for solid geometry.
	image:                u32, // One-based sampled image index. Zero selects the glyph atlas or solid color.
}

// Wire ABI for renderers that read Quad bytes directly. Bump with any layout or semantic change.
QUAD_ABI_VERSION :: 1

#assert(size_of(Quad) == 92)
#assert(align_of(Quad) == 4)
#assert(offset_of(Quad, bounds) == 0)
#assert(offset_of(Quad, clip) == 16)
#assert(offset_of(Quad, color) == 32)
#assert(offset_of(Quad, border_color) == 48)
#assert(offset_of(Quad, radius) == 64)
#assert(offset_of(Quad, border_width) == 68)
#assert(offset_of(Quad, uv) == 72)
#assert(offset_of(Quad, image) == 88)

rgb :: proc(hex: u32) -> Color {
	return rgba(hex << 8 | 255)
}

rgba :: proc(hex: u32) -> Color {
	return {f32(hex >> 24) / 255, f32(hex >> 16 & 255) / 255, f32(hex >> 8 & 255) / 255, f32(hex & 255) / 255}
}

intersect :: proc(a, b: Rect) -> Rect {
	x, y := max(a.x, b.x), max(a.y, b.y)
	return {x, y, max(0, min(a.x + a.w, b.x + b.w) - x), max(0, min(a.y + a.h, b.y + b.h) - y)}
}

contains :: proc(r: Rect, x, y: f32) -> bool {
	return x >= r.x && x < r.x + r.w && y >= r.y && y < r.y + r.h
}

inset :: proc(r: Rect, amount: f32) -> Rect {
	return {r.x + amount, r.y + amount, max(0, r.w - 2 * amount), max(0, r.h - 2 * amount)}
}
