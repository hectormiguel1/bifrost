#+test
#+build !js
package view

import "core:testing"
import "../edit"
import "../scene"
import "../text"

@(private)
glyph_quads :: proc(quads: []scene.Quad) -> (n: int, right: f32, first: [4]f32) {
	for q in quads {
		if q.uv == {} do continue
		if n == 0 do first = q.uv
		n += 1
		right = max(right, q.bounds.x + q.bounds.w)
	}
	return
}

@(test)
bold_label_and_field :: proc(t: ^testing.T) {
	ui := init_ui(t)
	defer destroy(&ui)
	value := "Hello WWW"
	rw, _ := text.measure(&ui.font, value, 16)
	bw, _ := text.measure(&ui.font, value, 16, true)
	root := begin(&ui, 400, 100)
	reg, bld := label(root, value, {font_size = 16}), label(root, value, {font_size = 16, bold = true})
	c := label(div(root, {bold = true, font_size = 16}), value, {font_size = 16})
	finish(&ui)
	testing.expect(t, ui.nodes[reg.index].intrinsic.w == rw && ui.nodes[bld.index].intrinsic.w == bw, "bold width")
	testing.expect(t, bw > rw && !ui.items[c.index].style.bold && ui.nodes[c.index].intrinsic.w == rw, "no inherit")
	label(begin(&ui, 400, 100), value, {font_size = 16, bold = true, fg = rgb(0xffffff)})
	n, right, bold_uv := glyph_quads(finish(&ui))
	testing.expect(t, n == len(value) - 1 && right <= bw + 1 && right >= bw - 1 && right > rw, "bold extent")
	label(begin(&ui, 400, 100), "H", {font_size = 16, fg = rgb(0xffffff)})
	_, _, reg_uv := glyph_quads(finish(&ui))
	testing.expect(t, reg_uv != bold_uv, "bold UV distinct")
	iiw, _ := text.measure(&ui.font, "ii", 16, true)
	s := Style{width = 120, height = 32, bold = true}
	for tc in ([?]struct{value: string, x: f32, want: int}{
		{"iiii", 10 + iiw + 0.1, 2}, {"iiiiiiiiiiiiiiiiiiiiiiiiiiiiii", 30, 10},
	}) {
		e, _ := edit.init(tc.value)
		defer edit.destroy(&e)
		field_frame(&ui, 4, &e, s)
		dispatch(&ui, {kind = .Down, x = tc.x, y = 16})
		testing.expect_value(t, e.cursor, tc.want)
	}
	for tc in ([?]struct{value: string, anchor, cursor: int, caret: bool}{
		{"iiii", 0, 2, true}, {"iiiiiiii", 5, 2, false},
	}) {
		e, _ := edit.init(tc.value)
		defer edit.destroy(&e)
		field_frame(&ui, 4, &e, s)
		focus(&ui, 4)
		e.anchor, e.cursor = tc.anchor, tc.cursor
		lo, hi := min(tc.anchor, tc.cursor), max(tc.anchor, tc.cursor)
		xw, _ := text.measure(&ui.font, tc.value[:lo], 16, true)
		ww, _ := text.measure(&ui.font, tc.value[lo:hi], 16, true)
		sel, caret: scene.Quad
		found_sel, found_caret := false, false
		for q in field_frame(&ui, 4, &e, s) {
			if q.color == rgba(0x6ca4ff77) do sel, found_sel = q, true
			if q.uv == {} && q.bounds.w == 1.5 do caret, found_caret = q, true
		}
		if !testing.expect(t, found_sel, "selection quad") do continue
		testing.expect(t, abs(sel.bounds.x - (10 + xw)) < 1e-3 && abs(sel.bounds.w - ww) < 1e-3, "selection")
		if !tc.caret do continue
		iw, _ := text.measure(&ui.font, "ii", 16)
		testing.expect(t, abs(ww - iw) > 1 && found_caret && abs(caret.bounds.x - (10 + xw + ww)) < 1e-3, "caret")
	}
}
