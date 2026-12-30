package drawing

import "core:math"
import "core:slice"
import "../scene"
import "../view"

Drawing_Point :: struct {
	x, y: f32,
}

DRAWING_STEPS_MAX :: 4096

@(private = "file")
Stroke_Segment :: struct {
	a, b:  Drawing_Point, // Sorted so a.y <= b.y.
	min_y: f32,
	max_y: f32,
}

@(private = "file")
Stroke_Span :: struct {
	x0, x1: f32,
}

@(private = "file")
canvas_local_clip :: proc(c: view.Canvas) -> view.Rect {
	return {c.clip.x - c.bounds.x, c.clip.y - c.bounds.y, c.clip.w, c.clip.h}
}

@(private = "file")
emit_clipped_rect :: proc(c: view.Canvas, clip: view.Rect, x0, y0, x1, y1: f32, color: view.Color) {
	cx0, cy0 := max(x0, clip.x), max(y0, clip.y)
	cx1, cy1 := min(x1, clip.x + clip.w), min(y1, clip.y + clip.h)
	if cx1 > cx0 && cy1 > cy0 {
		view.quad(c, {cx0, cy0, cx1 - cx0, cy1 - cy0}, color)
	}
}

// Liang-Barsky clip in f64 so huge coordinates stay accurate inside the viewport.
@(private = "file")
clip_line :: proc(a, b: Drawing_Point, r: view.Rect, pad: f32) -> (ca, cb: Drawing_Point, ok: bool) {
	if r.w <= 0 || r.h <= 0 do return
	x0, y0 := f64(a.x), f64(a.y)
	dx, dy := f64(b.x) - x0, f64(b.y) - y0
	if !(abs(a.x) <= max(f32) && abs(a.y) <= max(f32) && abs(b.x) <= max(f32) && abs(b.y) <= max(f32)) do return
	min_x, max_x := f64(r.x) - f64(pad), f64(r.x) + f64(r.w) + f64(pad)
	min_y, max_y := f64(r.y) - f64(pad), f64(r.y) + f64(r.h) + f64(pad)
	t0, t1: f64 = 0, 1
	checks := [4][2]f64{{-dx, x0 - min_x}, {dx, max_x - x0}, {-dy, y0 - min_y}, {dy, max_y - y0}}
	for ch in checks {
		p, q := ch[0], ch[1]
		if p == 0 {
			if q < 0 do return
		} else {
			t := q / p
			if p < 0 {
				if t > t1 do return
				if t > t0 do t0 = t
			} else {
				if t < t0 do return
				if t < t1 do t1 = t
			}
		}
	}
	if !(t0 <= t1) do return
	return {f32(x0 + dx * t0), f32(y0 + dy * t0)}, {f32(x0 + dx * t1), f32(y0 + dy * t1)}, true
}

@(private = "file")
make_stroke_segment :: proc(a, b: Drawing_Point, half: f32) -> Stroke_Segment {
	lo, hi := a, b
	if lo.y > hi.y do lo, hi = hi, lo
	return {a = lo, b = hi, min_y = lo.y - half, max_y = hi.y + half}
}

// Horizontal x-span of the swept width x width square over [y_lo, y_hi].
@(private = "file")
stroke_segment_span :: proc(seg: Stroke_Segment, half, y_lo, y_hi: f32, use_midpoint: bool) -> (span: Stroke_Span, ok: bool) {
	if use_midpoint {
		if y_lo < seg.min_y || y_lo >= seg.max_y do return
	} else {
		if seg.max_y <= y_lo || seg.min_y >= y_hi do return
	}
	dy := seg.b.y - seg.a.y
	if dy == 0 {
		return {min(seg.a.x, seg.b.x) - half, max(seg.a.x, seg.b.x) + half}, true
	}
	t0 := clamp((y_lo - half - seg.a.y) / dy, 0, 1)
	t1 := clamp((y_hi + half - seg.a.y) / dy, 0, 1)
	dx := seg.b.x - seg.a.x
	x0 := seg.a.x + dx * t0
	x1 := seg.a.x + dx * t1
	return {min(x0, x1) - half, max(x0, x1) + half}, true
}

// Union swept-square coverage across horizontal bands so translucent strokes never double-blend.
@(private = "file")
emit_stroke_spans :: proc(c: view.Canvas, local_clip: view.Rect, segs: []Stroke_Segment, color: view.Color, half: f32) {
	if len(segs) == 0 do return
	clip_x0, clip_x1 := local_clip.x, local_clip.x + local_clip.w
	path_min_y, path_max_y := segs[0].min_y, segs[0].max_y
	for seg in segs[1:] {
		path_min_y = min(path_min_y, seg.min_y)
		path_max_y = max(path_max_y, seg.max_y)
	}
	y0 := max(local_clip.y, path_min_y)
	y1 := min(local_clip.y + local_clip.h, path_max_y)
	span_h := y1 - y0
	if span_h <= 0 do return

	bands := min(DRAWING_STEPS_MAX, max(1, int(math.ceil(span_h))))
	band_h := span_h / f32(bands)
	// Use band-overlap when bands are taller than the stroke so thin or tall-clipped lines leave no holes.
	use_midpoint := band_h <= half * 2

	// Compact active segments into the consumed prefix. A single line
	// needs no heap scratch, and a path only needs one span per segment.
	slice.sort_by(segs, proc(a, b: Stroke_Segment) -> bool {return a.min_y < b.min_y})
	local: [1]Stroke_Span
	spans := local[:]
	if len(segs) > 1 do spans = make([]Stroke_Span, len(segs))
	defer if len(segs) > 1 do delete(spans)
	next_seg, active := 0, 0
	for i in 0 ..< bands {
		by0 := y0 + span_h * f32(i) / f32(bands)
		by1 := y1 if i + 1 == bands else y0 + span_h * f32(i + 1) / f32(bands)
		if by1 <= by0 do continue
		sample_lo, sample_hi := by0, by1
		if use_midpoint {
			mid := (by0 + by1) * 0.5
			sample_lo, sample_hi = mid, mid
		}
		for next_seg < len(segs) && segs[next_seg].min_y <= sample_hi {
			segs[active] = segs[next_seg]
			active += 1
			next_seg += 1
		}
		kept, count := 0, 0
		for seg in segs[:active] {
			if seg.max_y <= sample_lo do continue
			segs[kept] = seg
			kept += 1
			span, ok := stroke_segment_span(seg, half, sample_lo, sample_hi, use_midpoint)
			if !ok do continue
			span.x0, span.x1 = max(span.x0, clip_x0), min(span.x1, clip_x1)
			if span.x1 > span.x0 {
				spans[count] = span
				count += 1
			}
		}
		active = kept
		if count == 0 do continue
		slice.sort_by(spans[:count], proc(a, b: Stroke_Span) -> bool {return a.x0 < b.x0})
		cur := spans[0]
		for span in spans[1:count] {
			if span.x0 <= cur.x1 {
				cur.x1 = max(cur.x1, span.x1)
			} else {
				view.quad(c, {cur.x0, by0, cur.x1 - cur.x0, by1 - by0}, color)
				cur = span
			}
		}
		view.quad(c, {cur.x0, by0, cur.x1 - cur.x0, by1 - by0}, color)
	}
}

// Draw line clipped to canvas before sampling. Translucent lines emit non-overlapping spans.
drawing_line :: proc(c: view.Canvas, a, b: Drawing_Point, color: view.Color, width: f32 = 1) {
	if !(width > 0 && width <= max(f32)) do return
	half := width * 0.5
	local_clip := canvas_local_clip(c)
	ca, cb, ok := clip_line(a, b, local_clip, half)
	if !ok do return
	if color.a < 1 {
		if ca.x == cb.x || ca.y == cb.y {
			emit_clipped_rect(
				c,
				local_clip,
				min(ca.x, cb.x) - half,
				min(ca.y, cb.y) - half,
				max(ca.x, cb.x) + half,
				max(ca.y, cb.y) + half,
				color,
			)
			return
		}
		seg := [1]Stroke_Segment{make_stroke_segment(ca, cb, half)}
		emit_stroke_spans(c, local_clip, seg[:], color, half)
		return
	}
	dx, dy := cb.x - ca.x, cb.y - ca.y
	distance := math.sqrt(dx * dx + dy * dy)
	steps := min(DRAWING_STEPS_MAX, max(1, int(math.ceil(distance / max(half, 0.25)))))
	for i in 0 ..= steps {
		t := f32(i) / f32(steps)
		view.quad(c, {ca.x + dx * t - half, ca.y + dy * t - half, width, width}, color)
	}
}

drawing_polyline :: proc(c: view.Canvas, points: []Drawing_Point, color: view.Color, width: f32 = 1, closed := false) {
	if !(width > 0 && width <= max(f32)) || len(points) < 2 do return
	if color.a >= 1 {
		for i in 1 ..< len(points) do drawing_line(c, points[i - 1], points[i], color, width)
		if closed && len(points) > 2 do drawing_line(c, points[len(points) - 1], points[0], color, width)
		return
	}
	half := width * 0.5
	local_clip := canvas_local_clip(c)
	segs: [dynamic]Stroke_Segment
	defer delete(segs)
	for i in 1 ..< len(points) {
		if ca, cb, ok := clip_line(points[i - 1], points[i], local_clip, half); ok {
			append(&segs, make_stroke_segment(ca, cb, half))
		}
	}
	if closed && len(points) > 2 {
		if ca, cb, ok := clip_line(points[len(points) - 1], points[0], local_clip, half); ok {
			append(&segs, make_stroke_segment(ca, cb, half))
		}
	}
	emit_stroke_spans(c, local_clip, segs[:], color, half)
}

drawing_cubic :: proc(c: view.Canvas, p0, p1, p2, p3: Drawing_Point, color: view.Color, width: f32 = 1, segments: int = 32) {
	if !(width > 0 && width <= max(f32)) do return
	segment_count := clamp(segments, 1, DRAWING_STEPS_MAX)
	half := width * 0.5
	local_clip := canvas_local_clip(c)
	segs: [dynamic]Stroke_Segment
	defer delete(segs)
	previous := p0
	for i in 1 ..= segment_count {
		t := f32(i) / f32(segment_count)
		u := 1 - t
		point := Drawing_Point{
			u * u * u * p0.x + 3 * u * u * t * p1.x + 3 * u * t * t * p2.x + t * t * t * p3.x,
			u * u * u * p0.y + 3 * u * u * t * p1.y + 3 * u * t * t * p2.y + t * t * t * p3.y,
		}
		if color.a < 1 {
			if ca, cb, ok := clip_line(previous, point, local_clip, half); ok {
				append(&segs, make_stroke_segment(ca, cb, half))
			}
		} else {
			drawing_line(c, previous, point, color, width)
		}
		previous = point
	}
	if color.a < 1 {
		emit_stroke_spans(c, local_clip, segs[:], color, half)
	}
}

// Even-odd scan conversion across <= 4096 non-overlapping bands spanning the visible height.
drawing_fill_polygon :: proc(c: view.Canvas, points: []Drawing_Point, color: view.Color) {
	if len(points) < 3 do return
	lo_y, hi_y := points[0].y, points[0].y
	lo_x, hi_x := points[0].x, points[0].x
	for p in points {
		lo_x, hi_x = min(lo_x, p.x), max(hi_x, p.x)
		lo_y, hi_y = min(lo_y, p.y), max(hi_y, p.y)
	}
	box := view.Rect{c.bounds.x + lo_x, c.bounds.y + lo_y, hi_x - lo_x, hi_y - lo_y}
	visible := scene.intersect(c.clip, box)
	if visible.w <= 0 || visible.h <= 0 do return
	y0 := visible.y - c.bounds.y
	y1 := visible.y + visible.h - c.bounds.y
	span_h := y1 - y0
	if span_h <= 0 do return
	bands := min(DRAWING_STEPS_MAX, max(1, int(math.ceil(span_h))))
	crossings := make([dynamic]f32, 0, len(points))
	defer delete(crossings)
	for i in 0 ..< bands {
		by0 := y0 + span_h * f32(i) / f32(bands)
		by1 := y1 if i + 1 == bands else y0 + span_h * f32(i + 1) / f32(bands)
		if by1 <= by0 do continue
		scan_y := (by0 + by1) * 0.5
		clear(&crossings)
		for j in 0 ..< len(points) {
			a, b := points[j], points[(j + 1) % len(points)]
			if (a.y <= scan_y && b.y > scan_y) || (b.y <= scan_y && a.y > scan_y) {
				append(&crossings, a.x + (scan_y - a.y) * (b.x - a.x) / (b.y - a.y))
			}
		}
		slice.sort(crossings[:])
		for j := 0; j + 1 < len(crossings); j += 2 {
			view.quad(c, {crossings[j], by0, crossings[j + 1] - crossings[j], by1 - by0}, color)
		}
	}
}

drawing_color_lerp :: proc(a, b: view.Color, t: f32) -> view.Color {
	x, y := ([4]f32)(a), ([4]f32)(b)
	return view.Color{x[0] + (y[0] - x[0]) * t, x[1] + (y[1] - x[1]) * t, x[2] + (y[2] - x[2]) * t, x[3] + (y[3] - x[3]) * t}
}

// Gradient uses non-overlapping bands along the chosen axis, capped at 4096 bands.
drawing_linear_gradient :: proc(c: view.Canvas, rect: view.Rect, start, end: view.Color, vertical := true) {
	bounds := view.Rect{c.bounds.x + rect.x, c.bounds.y + rect.y, rect.w, rect.h}
	visible := scene.intersect(c.clip, bounds)
	span := rect.h
	if !vertical do span = rect.w
	if span <= 0 || visible.w <= 0 || visible.h <= 0 do return
	count := min(DRAWING_STEPS_MAX, max(1, int(math.ceil(span))))
	for i in 0 ..< count {
		t := (f32(i) + 0.5) / f32(count)
		start_pos := span * f32(i) / f32(count)
		end_pos := span if i + 1 == count else span * f32(i + 1) / f32(count)
		band := rect
		if vertical {
			y0 := rect.y + start_pos
			band.y = y0
			band.h = (rect.y + end_pos) - y0
		} else {
			x0 := rect.x + start_pos
			band.x = x0
			band.w = (rect.x + end_pos) - x0
		}
		view.quad(c, band, drawing_color_lerp(start, end, t))
	}
}

// Soft shadow approximated by at most 16 expanding translucent layers.
drawing_soft_shadow :: proc(c: view.Canvas, rect: view.Rect, color: view.Color, blur: f32, offset: Drawing_Point = {}) {
	if blur <= 0 do return
	layers := min(16, max(1, int(math.ceil(blur))))
	for i in 1 ..= layers {
		t := f32(i) / f32(layers)
		grow := blur * t
		layer_color := color
		layer_color.a *= (2 - t) / (1.5 * f32(layers))
		view.quad(c, {rect.x + offset.x - grow, rect.y + offset.y - grow, rect.w + 2 * grow, rect.h + 2 * grow}, layer_color)
	}
}
