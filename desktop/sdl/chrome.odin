#+private
package sdl

import "core:c"
import "core:log"
import "core:math"
import s "vendor:sdl3"
import bf "../.."

BAR :: 36
EDGE :: 5
BUTTON :: 44
Control :: enum {None, Minimize, Maximize, Close}

// SDL requests move and resize directly from the window manager. The
// controls remain ordinary client pixels so we see both press and release.
region :: proc "contextless" (width, height, x, y: c.int, resize: bool) -> (hit: s.HitTestResult, button: Control) {
	if x < 0 || y < 0 || x >= width || y >= height do return
	if resize {
		left, right := x < EDGE, x >= width - EDGE
		if y < EDGE {
			if left do return .RESIZE_TOPLEFT, .None
			if right do return .RESIZE_TOPRIGHT, .None
			return .RESIZE_TOP, .None
		}
		if y >= height - EDGE {
			if left do return .RESIZE_BOTTOMLEFT, .None
			if right do return .RESIZE_BOTTOMRIGHT, .None
			return .RESIZE_BOTTOM, .None
		}
		if left do return .RESIZE_LEFT, .None
		if right do return .RESIZE_RIGHT, .None
	}
	if y >= BAR do return
	when ODIN_OS == .Darwin {
		if x >= 8 && x < 80 do return .NORMAL, Control(3 - (x - 8) / 24)
	} else {
		if x >= width - 3 * BUTTON do return .NORMAL, Control(3 - (width - 1 - x) / BUTTON)
	}
	return .DRAGGABLE, .None
}

window_scale :: proc "contextless" (w: ^Window) -> f32 {
	if w != nil && w.scale > 0 do return w.scale
	return 1
}

logical_size :: proc "contextless" (width, height: c.int, scale: f32) -> (c.int, c.int) {
	return max(1, c.int(math.round(f32(width) / scale))), max(1, c.int(math.round(f32(height) / scale)))
}

// Points are window coordinates. Reject points outside the window first, then clamp
// the logical result: rounding can make the logical size smaller than the last point.
point_region :: proc "contextless" (width, height: c.int, scale: f32, resize: bool, x, y: f32) -> (hit: s.HitTestResult, button: Control) {
	if x < 0 || y < 0 || x >= f32(width) || y >= f32(height) do return
	lw, lh := logical_size(width, height, scale)
	lx := clamp(c.int(math.floor(x / scale)), 0, lw - 1)
	ly := clamp(c.int(math.floor(y / scale)), 0, lh - 1)
	return region(lw, lh, lx, ly, resize)
}

window_region :: proc "contextless" (win: ^s.Window, w: ^Window, x, y: f32) -> (hit: s.HitTestResult, button: Control) {
	width, height: c.int
	flags := s.GetWindowFlags(win)
	if .FULLSCREEN in flags || !s.GetWindowSize(win, &width, &height) do return
	resize := .MAXIMIZED not_in flags && .RESIZABLE in flags
	return point_region(width, height, window_scale(w), resize, x, y)
}

// SDL's minimum size is in window points. Scale it so the client minimum stays 176 × 72 logical units.
minimum_size :: proc "contextless" (scale: f32) -> (c.int, c.int) {
	return c.int(math.ceil(176 * scale)), c.int(math.ceil(72 * scale))
}

hit_test :: proc "c" (win: ^s.Window, point: ^s.Point, data: rawptr) -> s.HitTestResult {
	hit, _ := window_region(win, cast(^Window)data, f32(point.x), f32(point.y))
	return hit
}

build :: proc(root: bf.Element, user: rawptr) {
	w := cast(^Window)user
	ui := root.ui
	size := ui.viewport
	body := w.style
	size.h = max(0, size.h - title_bar(root, w))
	body.width, body.height, body.clip = size.w, size.h, true
	w.view(bf.div(root, body), w.model)
}

controls :: proc(parent: bf.Element, w: ^Window) {
	when ODIN_OS == .Darwin {
		bf.div(parent, {width = 8})
		for color, i in ([?]u32{0xff605c, 0xffbd44, 0x00ca4e}) {
			slot := bf.div(parent, {width = 24, height = BAR, justify = .Center, align = .Center})
			size := f32(14 if w.hover == Control(3 - i) else 12)
			bf.div(slot, {width = size, height = size, radius = size / 2, bg = bf.rgb(color)})
		}
	} else {
		bf.label(parent, "×", {
			width = 3 * BUTTON, height = BAR, padding = {left = 2 * BUTTON},
			font_size = 20, text_align = .Center, fg = bf.rgb(0xe5eaf2),
			paint = paint_buttons, user = w,
		})
	}
}

paint_buttons :: proc(canvas: bf.Canvas, user: rawptr) {
	w := cast(^Window)user
	if w.hover != .None {
		bg := bf.rgb(0xc43843 if w.hover == .Close else 0x394254)
		if w.pressed == w.hover do bg.a = 0.7
		bf.quad(canvas, {f32(int(w.hover) - 1) * BUTTON, 0, BUTTON, BAR}, bg)
	}
	ink := bf.rgb(0xe5eaf2)
	bf.quad(canvas, {16, 18, 12, 1}, ink)
	if .MAXIMIZED in s.GetWindowFlags(w.handle) {
		bf.quad(canvas, {63, 12, 9, 9}, {}, 0, ink, 1)
		bf.quad(canvas, {60, 15, 9, 9}, bf.rgb(0x1c2331), 0, ink, 1)
	} else {
		bf.quad(canvas, {61, 13, 10, 10}, {}, 0, ink, 1)
	}
}

activate :: proc(w: ^Window, button: Control) {
	if button != .None do log.debugf("SDL title control activated: %v", button)
	switch button {
	case .None:
	case .Close: w.app.ui.close_requested = true
	case .Minimize: _ = s.MinimizeWindow(w.handle)
	case .Maximize:
		if .MAXIMIZED in s.GetWindowFlags(w.handle) {
			_ = s.RestoreWindow(w.handle)
		} else {
			_ = s.MaximizeWindow(w.handle)
		}
	}
}

reset_cursor :: proc(w: ^Window) {
	if w.shape == .DEFAULT do return
	_ = s.SetCursor(s.GetDefaultCursor())
	w.shape = .DEFAULT
}

set_cursor :: proc(w: ^Window, hit: s.HitTestResult) {
	shape: s.SystemCursor
	switch hit {
	case .NORMAL, .DRAGGABLE:
	case .RESIZE_LEFT, .RESIZE_RIGHT: shape = .EW_RESIZE
	case .RESIZE_TOP, .RESIZE_BOTTOM: shape = .NS_RESIZE
	case .RESIZE_TOPLEFT, .RESIZE_BOTTOMRIGHT: shape = .NWSE_RESIZE
	case .RESIZE_TOPRIGHT, .RESIZE_BOTTOMLEFT: shape = .NESW_RESIZE
	}
	if w.shape == shape do return
	reset_cursor(w)
	if shape == .DEFAULT do return
	if w.cursors[shape] == nil {
		w.cursors[shape] = s.CreateSystemCursor(shape)
		if w.cursors[shape] == nil do log.warnf("SDL system cursor unavailable: %v", shape)
	}
	w.shape = shape
	if w.cursors[shape] != nil do _ = s.SetCursor(w.cursors[shape])
}

// Native drag notifications have no SDL click count. Pair consecutive title
// presses in logical coordinates. Consume the pair so a third click starts over.
TITLE_INTERVAL_NS :: 500_000_000

Title_Press :: struct {
	ns:   u64,
	x, y: f32,
	armed: bool,
}

title_pair :: proc(last: ^Title_Press, hit: s.HitTestResult, ns: u64, x, y: f32) -> bool {
	if hit != .DRAGGABLE {
		last^ = {}
		return false
	}
	// X11 can report both core and XInput hit tests for the same press.
	if last.ns != 0 && ns >= last.ns && ns - last.ns < 10_000_000 do return false
	pair := last.armed && ns > last.ns && ns - last.ns <= TITLE_INTERVAL_NS &&
	        abs(x - last.x) <= 5 && abs(y - last.y) <= 5
	last^ = {ns, x, y, !pair}
	return pair
}
