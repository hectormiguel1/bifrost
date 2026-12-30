#+build !js
package view

import "core:testing"

@(test)
canvas_local_coordinates :: proc(t: ^testing.T) {
	ui: UI
	testing.expect(t, init(&ui))
	defer destroy(&ui)
	root := begin(&ui, 60, 60, {padding = all(8), align = .Stretch})
	div(root, {
		height = 30,
		paint = proc(c: Canvas, _: rawptr) {
			quad(c, {-4, 2, 16, 10}, rgb(0x123456), 2)
			quad(c, {90, 90, 1, 1}, rgb(0xffffff))
		},
	})
	label(root, "x", {text_align = .End})
	q := finish(&ui)
	testing.expect_value(t, len(q), 2)
	testing.expect_value(t, q[0].bounds, Rect{4, 10, 16, 10})
	testing.expect_value(t, q[0].clip, Rect{8, 8, 44, 30})
	testing.expect(t, q[1].bounds.x > 40)
}
