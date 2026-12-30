#+build !js
package drawing

import "core:testing"
import "../scene"

import view "../view"

all :: view.all
bounds :: view.bounds
Canvas :: view.Canvas
Color :: view.Color
begin :: view.begin
destroy :: view.destroy
div :: view.div
finish :: view.finish
init :: view.init
rgb :: view.rgb
rgba :: view.rgba
UI :: view.UI

@(private = "file")
expect_no_overlap :: proc(t: ^testing.T, quads: []scene.Quad, msg: string) {
	for i in 0 ..< len(quads) {
		for j in i + 1 ..< len(quads) {
			ov := scene.intersect(quads[i].bounds, quads[j].bounds)
			testing.expect(t, ov.w == 0 || ov.h == 0, msg)
		}
	}
}

@(test)
drawing_clipped_primitives :: proc(t: ^testing.T) {
	ui: UI
	testing.expect(t, init(&ui))
	defer destroy(&ui)
	root := begin(&ui, 40, 40, {padding = all(5), align = .Stretch})
	div(root, {
		height = 24,
		paint = proc(c: Canvas, _: rawptr) {
			poly := [?]Drawing_Point{{0, 0}, {18, 0}, {18, 18}, {0, 18}}
			drawing_fill_polygon(c, poly[:], rgb(0xff0000))
			drawing_cubic(c, {0, 20}, {8, 12}, {16, 28}, {24, 20}, rgb(0x00ff00), 1, 8)
			drawing_linear_gradient(c, {0, 0, 20, 8}, rgb(0x000000), rgb(0xffffff))
			drawing_soft_shadow(c, {4, 4, 8, 8}, rgba(0x00000080), 5)
			drawing_line(c, {1000000, 1000000}, {2000000, 2000000}, rgb(0xffffff))
			drawing_fill_polygon(c, poly[:2], rgb(0xffffff))
			drawing_soft_shadow(c, {1, 1, 1, 1}, rgb(0), 0)
		},
	})
	quads := finish(&ui)
	testing.expect(t, len(quads) > 10)
	for q in quads {
		testing.expect(t, q.bounds.w > 0 && q.bounds.h > 0)
		testing.expect(t, scene.intersect(q.bounds, q.clip).w > 0)
		testing.expect(t, scene.intersect(q.bounds, q.clip).h > 0)
	}
}

@(test)
drawing_horizontal_gradient_and_shadow_are_clipped :: proc(t: ^testing.T) {
	ui: UI
	if !testing.expect(t, init(&ui), "UI init") { testing.fail_now(t) }
	defer destroy(&ui)
	root := begin(&ui, 20, 14)
	div(root, {
		width = 8,
		height = 8,
		clip = true,
		paint = proc(c: Canvas, _: rawptr) {
			drawing_linear_gradient(c, {0, 0, 14, 4}, rgb(0x000000), rgb(0xffffff), vertical = false)
			drawing_soft_shadow(c, {5, 2, 3, 3}, rgba(0x00000080), 4)
		},
	})
	quads := finish(&ui)
	gradient_bands, shadow_layers := 0, 0
	first_gradient, last_gradient: Color
	for q in quads {
		testing.expect(t, q.bounds.w > 0 && q.bounds.h > 0, "positive drawing bounds")
		visible := scene.intersect(q.bounds, q.clip)
		testing.expect(t, visible.w > 0 && visible.h > 0, "primitive intersects element clip")
		testing.expect(t, q.clip.w <= 8 && q.clip.h <= 8, "primitive carries element clip")
		if q.bounds.h == 4 && q.bounds.w <= 1.1 && q.color.a == 1 {
			if gradient_bands == 0 do first_gradient = q.color
			last_gradient = q.color
			gradient_bands += 1
		}
		if q.color.a > 0 && q.color.a < 1 && q.bounds.w >= 3 && q.bounds.h >= 3 do shadow_layers += 1
	}
	testing.expect(t, gradient_bands > 1, "horizontal gradient emits bands")
	testing.expect(t, first_gradient != last_gradient, "horizontal gradient changes color across x")
	testing.expect(t, shadow_layers > 1, "nonempty layered shadow emitted")
}

@(test)
drawing_degenerate_inputs_emit_nothing :: proc(t: ^testing.T) {
	ui: UI
	testing.expect(t, init(&ui))
	defer destroy(&ui)
	ran := false
	root := begin(&ui, 20, 20)
	div(root, {
		width = 10,
		height = 10,
		user = &ran,
		paint = proc(c: Canvas, user: rawptr) {
			(^bool)(user)^ = true
			drawing_line(c, {2, 2}, {2, 2}, rgb(0xffffff), 0)
			drawing_polyline(c, nil, rgb(0xffffff))
			drawing_cubic(c, {0, 0}, {2, 2}, {4, 4}, {6, 6}, rgb(0xffffff), 0)
			drawing_linear_gradient(c, {0, 0, 0, 10}, rgb(0), rgb(0xffffff))
			drawing_fill_polygon(c, nil, rgb(0xffffff))
		},
	})
	testing.expect_value(t, len(finish(&ui)), 0)
	testing.expect(t, ran, "paint callback ran")
}

@(test)
drawing_translucent_strokes_do_not_overlap :: proc(t: ^testing.T) {
	Paint :: proc(c: Canvas, user: rawptr)
	cases := [?]Paint{
		proc(c: Canvas, _: rawptr) {
			drawing_line(c, {2, 2}, {18, 14}, rgba(0xff000080), 3)
		},
		proc(c: Canvas, _: rawptr) {
			poly := [?]Drawing_Point{{2, 2}, {18, 18}, {18, 2}, {2, 18}}
			drawing_polyline(c, poly[:], rgba(0x00ff0080), 3, closed = true)
		},
		proc(c: Canvas, _: rawptr) {
			drawing_cubic(c, {2, 2}, {18, 2}, {2, 18}, {18, 18}, rgba(0x0000ff80), 3, 12)
		},
		proc(c: Canvas, _: rawptr) {
			poly := [?]Drawing_Point{{2, 5}, {18, 5}, {18, 15}}
			drawing_polyline(c, poly[:], rgba(0xffff0080), 0.5)
		},
	}
	for paint, idx in cases {
		ui: UI
		if !testing.expect(t, init(&ui), "UI init") { testing.fail_now(t) }
		root := begin(&ui, 24, 24)
		div(root, {width = 24, height = 24, paint = paint})
		quads := finish(&ui)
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
		destroy(&ui)
	}
}

@(test)
drawing_long_line_clipped_without_holes :: proc(t: ^testing.T) {
	colors := [?]Color{rgb(0xffffff), rgba(0xff000080)}
	for col in colors {
		ui: UI
		if !testing.expect(t, init(&ui), "UI init") { testing.fail_now(t) }
		root := begin(&ui, 40, 40)
		div(root, {
			width = 40,
			height = 40,
			user = rawptr(uintptr(0 if col.a == 1 else 1)),
			paint = proc(c: Canvas, user: rawptr) {
				color := rgb(0xffffff) if uintptr(user) == 0 else rgba(0xff000080)
				drawing_line(c, {-1_000_000, -1_000_000}, {1_000_000, 1_000_000}, color, 2)
			},
		})
		quads := finish(&ui)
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
		destroy(&ui)
	}
}

@(test)
drawing_tall_polygon_spans_full_height_without_overlap :: proc(t: ^testing.T) {
	ui: UI
	if !testing.expect(t, init(&ui), "UI init") { testing.fail_now(t) }
	defer destroy(&ui)
	root := begin(&ui, 10, 5000)
	div(root, {
		width = 10,
		height = 5000,
		paint = proc(c: Canvas, _: rawptr) {
			poly := [?]Drawing_Point{{0, 0}, {10, 0}, {10, 5000}, {0, 5000}}
			drawing_fill_polygon(c, poly[:], rgba(0xff000080))
		},
	})
	quads := finish(&ui)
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
		ui: UI
		if !testing.expect(t, init(&ui), "UI init") { testing.fail_now(t) }
		root := begin(&ui, 16, 16)
		v := vertical
		div(root, {
			width = 16,
			height = 16,
			user = &v,
			paint = proc(c: Canvas, user: rawptr) {
				is_vert := (^bool)(user)^
				rect := view.Rect{0, 0, 8, 12} if is_vert else view.Rect{0, 0, 12, 8}
				drawing_linear_gradient(c, rect, rgba(0x00000080), rgba(0xffffff80), vertical = is_vert)
			},
		})
		quads := finish(&ui)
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
		destroy(&ui)
	}
}
