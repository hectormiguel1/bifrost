package drawing

import "core:math"
import "core:sort"
import "../scene"
import "../view"

Drawing_Point :: struct { x, y: f32 }

DRAWING_STEPS_MAX :: 4096

// Draw line as overlapping square samples. Work is capped for huge coordinates.
drawing_line :: proc(c: view.Canvas, a, b: Drawing_Point, color: view.Color, width: f32 = 1) {
	if width <= 0 do return
	min_x, max_x := min(a.x, b.x) - width, max(a.x, b.x) + width
	min_y, max_y := min(a.y, b.y) - width, max(a.y, b.y) + width
	line_bounds := view.Rect{c.bounds.x + min_x, c.bounds.y + min_y, max_x - min_x, max_y - min_y}
	visible := scene.intersect(c.clip, line_bounds)
	if visible.w <= 0 || visible.h <= 0 do return
	dx, dy := b.x - a.x, b.y - a.y
	distance := math.sqrt(dx*dx + dy*dy)
	steps := min(DRAWING_STEPS_MAX, max(1, int(math.ceil(distance / max(width * 0.5, 0.25)))))
	for i in 0 ..= steps {
		t := f32(i) / f32(steps)
		view.quad(c, {a.x + dx*t - width*0.5, a.y + dy*t - width*0.5, width, width}, color)
	}
}

drawing_polyline :: proc(c: view.Canvas, points: []Drawing_Point, color: view.Color, width: f32 = 1, closed := false) {
	for i in 1 ..< len(points) do drawing_line(c, points[i-1], points[i], color, width)
	if closed && len(points) > 2 do drawing_line(c, points[len(points)-1], points[0], color, width)
}

drawing_cubic :: proc(c: view.Canvas, p0, p1, p2, p3: Drawing_Point, color: view.Color, width: f32 = 1, segments: int = 32) {
	segment_count := clamp(segments, 1, DRAWING_STEPS_MAX)
	previous := p0
	for i in 1 ..= segment_count {
		t := f32(i) / f32(segment_count)
		u := 1 - t
		point := Drawing_Point{
			u*u*u*p0.x + 3*u*u*t*p1.x + 3*u*t*t*p2.x + t*t*t*p3.x,
			u*u*u*p0.y + 3*u*u*t*p1.y + 3*u*t*t*p2.y + t*t*t*p3.y,
		}
		drawing_line(c, previous, point, color, width)
		previous = point
	}
}

// Even-odd scan conversion. Rows are clipped before iteration and capped for pathological clips.
drawing_fill_polygon :: proc(c: view.Canvas, points: []Drawing_Point, color: view.Color) {
	if len(points) < 3 do return
	lo_y, hi_y := points[0].y, points[0].y
	lo_x, hi_x := points[0].x, points[0].x
	for p in points {
		lo_x, hi_x = min(lo_x, p.x), max(hi_x, p.x)
		lo_y, hi_y = min(lo_y, p.y), max(hi_y, p.y)
	}
	box := view.Rect{c.bounds.x + lo_x, c.bounds.y + lo_y, hi_x-lo_x, hi_y-lo_y}
	visible := scene.intersect(c.clip, box)
	if visible.w <= 0 || visible.h <= 0 do return
	first_y := max(0, int(math.floor(visible.y - c.bounds.y)))
	last_y := max(first_y, int(math.ceil(visible.y + visible.h - c.bounds.y)))
	if last_y-first_y > DRAWING_STEPS_MAX do last_y = first_y + DRAWING_STEPS_MAX
	crossings := make([dynamic]f32, 0, len(points))
	defer delete(crossings)
	for y in first_y ..< last_y {
		scan_y := f32(y) + 0.5
		clear(&crossings)
		for i in 0 ..< len(points) {
			a, b := points[i], points[(i+1)%len(points)]
			if (a.y <= scan_y && b.y > scan_y) || (b.y <= scan_y && a.y > scan_y) {
				append(&crossings, a.x + (scan_y-a.y)*(b.x-a.x)/(b.y-a.y))
			}
		}
		sort.quick_sort(crossings[:])
		for i := 0; i+1 < len(crossings); i += 2 {
			view.quad(c, {crossings[i], f32(y), crossings[i+1]-crossings[i], 1}, color)
		}
	}
}

drawing_color_lerp :: proc(a, b: view.Color, t: f32) -> view.Color {
	x, y := ([4]f32)(a), ([4]f32)(b)
	return view.Color{x[0]+(y[0]-x[0])*t, x[1]+(y[1]-x[1])*t, x[2]+(y[2]-x[2])*t, x[3]+(y[3]-x[3])*t}
}

// Gradient uses clipped horizontal bands, capped at 4096 bands.
drawing_linear_gradient :: proc(c: view.Canvas, rect: view.Rect, start, end: view.Color, vertical := true) {
	bounds := view.Rect{c.bounds.x+rect.x, c.bounds.y+rect.y, rect.w, rect.h}
	visible := scene.intersect(c.clip, bounds)
	span := rect.h
	if !vertical do span = rect.w
	if span <= 0 || visible.w <= 0 || visible.h <= 0 do return
	count := min(DRAWING_STEPS_MAX, max(1, int(math.ceil(span))))
	for i in 0 ..< count {
		t := (f32(i)+0.5)/f32(count)
		band := rect
		if vertical {
			band.y += span*f32(i)/f32(count)
			band.h = span/f32(count) + 0.01
		} else {
			band.x += span*f32(i)/f32(count)
			band.w = span/f32(count) + 0.01
		}
		view.quad(c, band, drawing_color_lerp(start, end, t))
	}
}

// Soft shadow approximated by at most 16 expanding translucent layers.
drawing_soft_shadow :: proc(c: view.Canvas, rect: view.Rect, color: view.Color, blur: f32, offset: Drawing_Point = {}) {
	if blur <= 0 do return
	layers := min(16, max(1, int(math.ceil(blur))))
	for i in 1 ..= layers {
		t := f32(i)/f32(layers)
		grow := blur*t
		layer_color := color
		layer_color.a *= (2 - t) / (1.5 * f32(layers))
		view.quad(c, {rect.x+offset.x-grow, rect.y+offset.y-grow, rect.w+2*grow, rect.h+2*grow}, layer_color)
	}
}
