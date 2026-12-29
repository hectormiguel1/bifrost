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
	root := begin(&ui, 20, 20)
	div(root, {
		height = 10,
		paint = proc(c: Canvas, _: rawptr) {
			drawing_line(c, {2, 2}, {2, 2}, rgb(0xffffff), 0)
			drawing_polyline(c, nil, rgb(0xffffff))
			drawing_linear_gradient(c, {0, 0, 0, 10}, rgb(0), rgb(0xffffff))
			drawing_fill_polygon(c, nil, rgb(0xffffff))
		},
	})
	testing.expect_value(t, len(finish(&ui)), 0)
}
