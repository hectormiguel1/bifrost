#+build !js
package view

import "core:testing"
import "../edit"
import "../scene"
import "../text"

@(private)
bold_ui :: proc(t: ^testing.T) -> UI {
	ui: UI
	if !testing.expect(t, init(&ui), "UI init") { testing.fail_now(t) }
	return ui
}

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
bold_label_intrinsic_matches_measure :: proc(t: ^testing.T) {
	ui := bold_ui(t)
	defer destroy(&ui)
	value := "Hello WWW"
	root := begin(&ui, 400, 100)
	reg := label(root, value, Style{font_size = 16})
	bld := label(root, value, Style{font_size = 16, bold = true})
	finish(&ui)
	rw, _ := text.measure(&ui.font, value, 16)
	bw, _ := text.measure(&ui.font, value, 16, true)
	testing.expect_value(t, ui.nodes[reg.index].intrinsic.w, rw)
	testing.expect_value(t, ui.nodes[bld.index].intrinsic.w, bw)
	testing.expect(t, bw > rw, "bold label must be wider than regular")
}

@(test)
bold_glyph_quads_fit_measured_width_with_own_uvs :: proc(t: ^testing.T) {
	ui := bold_ui(t)
	defer destroy(&ui)
	value := "Hello WWW"
	bw, _ := text.measure(&ui.font, value, 16, true)
	rw, _ := text.measure(&ui.font, value, 16)
	root := begin(&ui, 400, 100)
	label(root, value, Style{font_size = 16, bold = true, fg = rgb(0xffffff)})
	bold_quads := finish(&ui)
	n, right, bold_uv := glyph_quads(bold_quads)
	testing.expect_value(t, n, len(value) - 1) // one space has no ink
	// Ink boxes may overhang their advance by a fraction of a pixel (last 'W' here: ~0.5 px).
	testing.expect(t, right <= bw + 1, "bold glyphs overflow measured width")
	testing.expect(t, right >= bw - 1, "bold glyphs stop short of measured width")
	testing.expect(t, right > rw, "bold glyphs use regular extent")
	root = begin(&ui, 400, 100)
	label(root, "H", Style{font_size = 16, fg = rgb(0xffffff)})
	_, _, reg_uv := glyph_quads(finish(&ui))
	testing.expect(t, reg_uv != bold_uv, "bold glyph reuses regular UVs")
}

@(test)
bold_does_not_inherit_to_child :: proc(t: ^testing.T) {
	ui := bold_ui(t)
	defer destroy(&ui)
	value := "Hello WWW"
	rw, _ := text.measure(&ui.font, value, 16)
	root := begin(&ui, 400, 100)
	p := div(root, Style{bold = true, font_size = 16})
	c := label(p, value, Style{font_size = 16})
	finish(&ui)
	testing.expect(t, !ui.items[c.index].style.bold, "child inherited bold")
	testing.expect_value(t, ui.nodes[c.index].intrinsic.w, rw)
}

@(test)
bold_field_click_uses_bold_advances :: proc(t: ^testing.T) {
	ui := bold_ui(t)
	defer destroy(&ui)
	// Bold 'i' advances more than regular 'i', so the same pointer x lands on a different index.
	e, _ := edit.init("iiii")
	defer edit.destroy(&e)
	root := begin(&ui, 150, 40)
	field(root, 4, &e, Style{width = 120, height = 32, bold = true})
	finish(&ui)
	// Field content starts at x = 10 (default padding); aim just past two bold 'i' advances.
	bw, _ := text.measure(&ui.font, "ii", 16, true)
	dispatch(&ui, Event{kind = .Down, x = 10 + bw + 0.1, y = 16})
	testing.expect_value(t, e.cursor, 2)
}

@(test)
bold_field_caret_and_selection_use_bold_metrics :: proc(t: ^testing.T) {
	ui := bold_ui(t)
	defer destroy(&ui)
	e, _ := edit.init("iiii")
	defer edit.destroy(&e)
	root := begin(&ui, 150, 40)
	field(root, 4, &e, Style{width = 120, height = 32, bold = true})
	finish(&ui)
	focus(&ui, 4)
	e.anchor, e.cursor = 0, 2
	root = begin(&ui, 150, 40)
	field(root, 4, &e, Style{width = 120, height = 32, bold = true})
	quads := finish(&ui)
	bw, _ := text.measure(&ui.font, "ii", 16, true)
	rw, _ := text.measure(&ui.font, "ii", 16)
	testing.expect(t, abs(bw - rw) > 1, "test needs bold and regular to differ")
	sel, caret: scene.Quad
	found_sel, found_caret := false, false
	for q in quads {
		if q.color == rgba(0x6ca4ff77) {
			sel, found_sel = q, true
		}
		if q.uv == {} && q.bounds.w == 1.5 {
			caret, found_caret = q, true
		}
	}
	if !testing.expect(t, found_sel && found_caret, "selection and caret quads") do return
	testing.expect(t, abs(sel.bounds.x - 10) < 1e-3 && abs(sel.bounds.w - bw) < 1e-3, "selection not bold width")
	testing.expect(t, abs(caret.bounds.x - (10 + bw)) < 1e-3, "caret not at bold offset")
}

@(test)
bold_field_scrolled_click_uses_bold_caret_offset :: proc(t: ^testing.T) {
	ui := bold_ui(t)
	defer destroy(&ui)
	// Thirty bold 'i' (3.98 px each, 119.4 px) overflow the 100 px content box, so the
	// caret's bold width sets the scroll offset (20.9 px). Regular 'i' (3.18 px) would not scroll at all.
	e, _ := edit.init("iiiiiiiiiiiiiiiiiiiiiiiiiiiiii")
	defer edit.destroy(&e)
	root := begin(&ui, 150, 40)
	field(root, 4, &e, Style{width = 120, height = 32, bold = true})
	finish(&ui)
	dispatch(&ui, Event{kind = .Down, x = 30, y = 16})
	testing.expect_value(t, e.cursor, 10)
}

@(test)
bold_field_selection_with_anchor_uses_bold_metrics :: proc(t: ^testing.T) {
	ui := bold_ui(t)
	defer destroy(&ui)
	e, _ := edit.init("iiiiiiii")
	defer edit.destroy(&e)
	root := begin(&ui, 150, 40)
	field(root, 4, &e, Style{width = 120, height = 32, bold = true})
	finish(&ui)
	focus(&ui, 4)
	// Nonzero anchor: both ends are measured, so a regular-width anchor shifts the selection.
	e.anchor, e.cursor = 5, 2
	root = begin(&ui, 150, 40)
	field(root, 4, &e, Style{width = 120, height = 32, bold = true})
	quads := finish(&ui)
	start, _ := text.measure(&ui.font, "ii", 16, true)
	width, _ := text.measure(&ui.font, "iii", 16, true)
	sel: scene.Quad
	found := false
	for q in quads {
		if q.color == rgba(0x6ca4ff77) {
			sel, found = q, true
		}
	}
	if !testing.expect(t, found, "selection quad") do return
	testing.expect(t, abs(sel.bounds.x - (10 + start)) < 1e-3, "selection start not bold offset")
	testing.expect(t, abs(sel.bounds.w - width) < 1e-3, "selection width not bold width")
}
