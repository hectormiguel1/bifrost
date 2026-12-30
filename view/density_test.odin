#+build !js
package view

import "core:testing"

// Only the glyph mask follows physical size. Layout and hit testing stay logical.
@(test)
density_layout_hit_and_strikes :: proc(t: ^testing.T) {
	ui := init_ui(t)
	defer destroy(&ui)
	ratios := [?]f32{1, 1.25, 1.5, 2, 0, 1}
	base_lbl, base_btn: Rect
	base_uv: [4]f32
	for ratio, n in ratios {
		root := begin(&ui, 200, 100, {}, ratio)
		lbl := label(root, "Hi", Style{font_size = 16})
		btn := button(root, 9, "go", Style{font_size = 16})
		quads := finish(&ui)
		lb, bb := bounds(lbl), bounds(btn)
		uv: [4]f32
		for q in quads {
			if q.image == 0 && q.uv != {} { uv = q.uv; break }
		}
		if !testing.expect(t, uv != {}, "no glyph quad") do return
		if n == 0 {
			base_lbl, base_btn, base_uv = lb, bb, uv
		} else {
			testing.expect_value(t, lb, base_lbl)
			testing.expect_value(t, bb, base_btn)
			if ratio <= 1 {
				testing.expect_value(t, uv, base_uv)
			} else {
				testing.expect(t, uv != base_uv, "strike UV unchanged")
			}
		}
		r := dispatch(&ui, Event{kind = .Move, x = bb.x + bb.w / 2, y = bb.y + bb.h / 2})
		testing.expect_value(t, r.target, u64(9))
		r = dispatch(&ui, Event{kind = .Move, x = 199, y = 99})
		testing.expect_value(t, r.target, u64(0))
	}
}
