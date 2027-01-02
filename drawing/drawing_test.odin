#+test
#+build !js
package drawing

import "core:testing"
import "../scene"
import view "../view"

Case :: struct {
	w, h: f32,
	root, div: view.Style,
	min_quads: int,
	want_empty, want_gradient, want_shadow: bool,
	clip_max: f32,
}

@(private = "file")
expect_no_overlap :: proc(t: ^testing.T, quads: []scene.Quad, msg: string) {
	for i in 0 ..< len(quads) {
		for j in i + 1 ..< len(quads) {
			ov := scene.intersect(quads[i].bounds, quads[j].bounds)
			testing.expect(t, ov.w == 0 || ov.h == 0, msg)
		}
	}
}

paint_mixed :: proc(c: view.Canvas, _: rawptr) {
	poly := [?]Drawing_Point{{0, 0}, {18, 0}, {18, 18}, {0, 18}}
	drawing_fill_polygon(c, poly[:], view.rgb(0xff0000))
	drawing_cubic(c, {0, 20}, {8, 12}, {16, 28}, {24, 20}, view.rgb(0x00ff00), 1, 8)
	drawing_linear_gradient(c, {0, 0, 20, 8}, view.rgb(0x000000), view.rgb(0xffffff))
	drawing_soft_shadow(c, {4, 4, 8, 8}, view.rgba(0x00000080), 5)
	drawing_line(c, {1000000, 1000000}, {2000000, 2000000}, view.rgb(0xffffff))
	drawing_fill_polygon(c, poly[:2], view.rgb(0xffffff))
	drawing_soft_shadow(c, {1, 1, 1, 1}, view.rgb(0), 0)
}

paint_hgradient_shadow :: proc(c: view.Canvas, _: rawptr) {
	drawing_linear_gradient(c, {0, 0, 14, 4}, view.rgb(0x000000), view.rgb(0xffffff), vertical = false)
	drawing_soft_shadow(c, {5, 2, 3, 3}, view.rgba(0x00000080), 4)
}

paint_degenerate :: proc(c: view.Canvas, user: rawptr) {
	if user != nil {
		(^bool)(user)^ = true
	}
	drawing_line(c, {2, 2}, {2, 2}, view.rgb(0xffffff), 0)
	drawing_polyline(c, nil, view.rgb(0xffffff))
	drawing_cubic(c, {0, 0}, {2, 2}, {4, 4}, {6, 6}, view.rgb(0xffffff), 0)
	drawing_linear_gradient(c, {0, 0, 0, 10}, view.rgb(0), view.rgb(0xffffff))
	drawing_fill_polygon(c, nil, view.rgb(0xffffff))
}

@(test)
drawing_primitives :: proc(t: ^testing.T) {
	ui: view.UI
	testing.expect(t, view.init(&ui))
	defer view.destroy(&ui)
	cases := [?]Case{
		{40, 40, {padding = view.all(5), align = .Stretch}, {height = 24, paint = paint_mixed}, 10, false, false, false, 0},
		{20, 14, {}, {width = 8, height = 8, clip = true, paint = paint_hgradient_shadow}, 0, false, true, true, 8},
	}
	for c in cases {
		view.div(view.begin(&ui, c.w, c.h, c.root), c.div)
		quads := view.finish(&ui)
		testing.expect(t, len(quads) >= c.min_quads)
		if c.want_empty do testing.expect_value(t, len(quads), 0)
		bands, layers := 0, 0
		first, last: view.Color
		for q in quads {
			testing.expect(t, q.bounds.w > 0 && q.bounds.h > 0)
			visible := scene.intersect(q.bounds, q.clip)
			testing.expect(t, visible.w > 0 && visible.h > 0)
			if c.clip_max > 0 do testing.expect(t, q.clip.w <= c.clip_max && q.clip.h <= c.clip_max)
			if c.want_gradient && q.bounds.h == 4 && q.bounds.w <= 1.1 && q.color.a == 1 {
				if bands == 0 do first = q.color
				last, bands = q.color, bands + 1
			}
			if c.want_shadow && q.color.a > 0 && q.color.a < 1 && q.bounds.w >= 3 && q.bounds.h >= 3 {
				layers += 1
			}
		}
		if c.want_gradient do testing.expect(t, bands > 1 && first != last)
		if c.want_shadow do testing.expect(t, layers > 1)
	}
}

@(test)
drawing_degenerate_inputs_emit_nothing :: proc(t: ^testing.T) {
	ui: view.UI
	testing.expect(t, view.init(&ui))
	defer view.destroy(&ui)
	ran := false
	root := view.begin(&ui, 20, 20)
	view.div(root, {width = 10, height = 10, user = &ran, paint = paint_degenerate})
	testing.expect_value(t, len(view.finish(&ui)), 0)
	testing.expect(t, ran, "paint callback ran")
}

@(test)
drawing_translucent_strokes_do_not_overlap :: proc(t: ^testing.T) {
	Paint :: proc(c: view.Canvas, user: rawptr)
	cases := [?]Paint{
		proc(c: view.Canvas, _: rawptr) {
			drawing_line(c, {2, 2}, {18, 14}, view.rgba(0xff000080), 3)
		},
		proc(c: view.Canvas, _: rawptr) {
			poly := [?]Drawing_Point{{2, 2}, {18, 18}, {18, 2}, {2, 18}}
			drawing_polyline(c, poly[:], view.rgba(0x00ff0080), 3, closed = true)
		},
		proc(c: view.Canvas, _: rawptr) {
			drawing_cubic(c, {2, 2}, {18, 2}, {2, 18}, {18, 18}, view.rgba(0x0000ff80), 3, 12)
		},
		proc(c: view.Canvas, _: rawptr) {
			poly := [?]Drawing_Point{{2, 5}, {18, 5}, {18, 15}}
			drawing_polyline(c, poly[:], view.rgba(0xffff0080), 0.5)
		},
	}
	for paint, idx in cases {
		ui: view.UI
		if !testing.expect(t, view.init(&ui), "UI init") { testing.fail_now(t) }
		root := view.begin(&ui, 24, 24)
		view.div(root, {width = 24, height = 24, paint = paint})
		quads := view.finish(&ui)
		testing.expect(t, len(quads) > 0, "translucent stroke emits quads")
		expect_no_overlap(t, quads, "translucent stroke quads must not overlap")
		if idx == 3 {
			found_horiz := false
			for q in quads {
				if q.bounds.y <= 5 && q.bounds.y + q.bounds.h >= 5 && q.bounds.x <= 2.5 && q.bounds.x + q.bounds.w >= 17.5 {
					found_horiz = true
				}
			}
			testing.expect(t, found_horiz, "thin horizontal polyline segment preserved")
		}
		view.destroy(&ui)
	}
}

@(test)
drawing_long_line_clipped_without_holes :: proc(t: ^testing.T) {
	colors := [?]view.Color{view.rgb(0xffffff), view.rgba(0xff000080)}
	for col in colors {
		ui: view.UI
		if !testing.expect(t, view.init(&ui), "UI init") { testing.fail_now(t) }
		root := view.begin(&ui, 40, 40)
		view.div(root, {
			width = 40,
			height = 40,
			user = rawptr(uintptr(0 if col.a == 1 else 1)),
			paint = proc(c: view.Canvas, user: rawptr) {
				color := view.rgb(0xffffff) if uintptr(user) == 0 else view.rgba(0xff000080)
				drawing_line(c, {-1_000_000, -1_000_000}, {1_000_000, 1_000_000}, color, 2)
			},
		})
		quads := view.finish(&ui)
		testing.expect(t, len(quads) > 0, "long line crossing viewport emits quads")
		if col.a < 1 {
			expect_no_overlap(t, quads, "translucent long line quads must not overlap")
		}
		for p in 0 ..< 40 {
			px, py := f32(p) + 0.5, f32(p) + 0.5
			covered := false
			for q in quads {
				if scene.contains(scene.intersect(q.bounds, q.clip), px, py) {
					covered = true
					break
				}
			}
			testing.expect(t, covered, "long line covers viewport diagonal without holes")
		}
		view.destroy(&ui)
	}
}

@(test)
drawing_tall_polygon_spans_full_height_without_overlap :: proc(t: ^testing.T) {
	ui: view.UI
	if !testing.expect(t, view.init(&ui), "UI init") { testing.fail_now(t) }
	defer view.destroy(&ui)
	root := view.begin(&ui, 10, 5000)
	view.div(root, {
		width = 10,
		height = 5000,
		paint = proc(c: view.Canvas, _: rawptr) {
			poly := [?]Drawing_Point{{0, 0}, {10, 0}, {10, 5000}, {0, 5000}}
			drawing_fill_polygon(c, poly[:], view.rgba(0xff000080))
		},
	})
	quads := view.finish(&ui)
	testing.expect(t, len(quads) > 0 && len(quads) <= DRAWING_STEPS_MAX, "polygon bands bounded by DRAWING_STEPS_MAX")
	testing.expect_value(t, quads[0].bounds.y, f32(0))
	last := quads[len(quads) - 1].bounds
	testing.expect_value(t, last.y + last.h, f32(5000))
	for i in 0 ..< len(quads) - 1 {
		a, b := quads[i].bounds, quads[i + 1].bounds
		ov := scene.intersect(a, b)
		testing.expect(t, ov.w == 0 || ov.h == 0, "polygon bands must not overlap")
		testing.expect_value(t, a.y + a.h, b.y)
	}
}

@(test)
drawing_gradients_do_not_overlap :: proc(t: ^testing.T) {
	for vertical in ([2]bool{true, false}) {
		ui: view.UI
		if !testing.expect(t, view.init(&ui), "UI init") { testing.fail_now(t) }
		root := view.begin(&ui, 16, 16)
		v := vertical
		view.div(root, {
			width = 16,
			height = 16,
			user = &v,
			paint = proc(c: view.Canvas, user: rawptr) {
				is_vert := (^bool)(user)^
				rect := view.Rect{0, 0, 8, 12} if is_vert else view.Rect{0, 0, 12, 8}
				drawing_linear_gradient(c, rect, view.rgba(0x00000080), view.rgba(0xffffff80), vertical = is_vert)
			},
		})
		quads := view.finish(&ui)
		testing.expect_value(t, len(quads), 12)
		for i in 0 ..< len(quads) - 1 {
			a, b := quads[i].bounds, quads[i + 1].bounds
			ov := scene.intersect(a, b)
			testing.expect(t, ov.w == 0 || ov.h == 0, "gradient bands must not overlap")
			if vertical {
				testing.expect_value(t, a.y + a.h, b.y)
			} else {
				testing.expect_value(t, a.x + a.w, b.x)
			}
		}
		if vertical {
			testing.expect_value(t, quads[0].bounds.y, f32(0))
			last := quads[len(quads) - 1].bounds
			testing.expect_value(t, last.y + last.h, f32(12))
		} else {
			testing.expect_value(t, quads[0].bounds.x, f32(0))
			last := quads[len(quads) - 1].bounds
			testing.expect_value(t, last.x + last.w, f32(12))
		}
		view.destroy(&ui)
	}
}
