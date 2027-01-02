#+test
#+build !js
package view

import "base:runtime"
import "core:log"
import "core:mem"
import "core:testing"
import edit "../edit"
import "../input"
import "../scene"

@(private) init_ui :: proc(t: ^testing.T) -> UI {
	ui: UI
	if !testing.expect(t, init(&ui), "UI init") do testing.fail_now(t)
	return ui
}
@(private) init_tracked :: proc(t: ^testing.T, tr: ^mem.Tracking_Allocator) -> UI {
	mem.tracking_allocator_init(tr, context.allocator)
	ui: UI
	if !testing.expect(t, init(&ui, mem.tracking_allocator(tr)), "tracked UI init") {
		mem.tracking_allocator_destroy(tr)
		testing.fail_now(t)
	}
	return ui
}
@(private) expect_no_leaks :: proc(t: ^testing.T, tr: ^mem.Tracking_Allocator, loc := #caller_location) {
	testing.expect(t, len(tr.allocation_map) == 0 && len(tr.bad_free_array) == 0, "leaks/bad frees", loc = loc)
}
@(private) click_at :: proc(ui: ^UI, x, y: f32) -> Result {
	dispatch(ui, {kind = .Down, x = x, y = y})
	return dispatch(ui, {kind = .Up, x = x, y = y})
}
@(private) send :: proc(ui: ^UI, events: ..Event) { for ev in events do dispatch(ui, ev) }
@(private) field_frame :: proc(ui: ^UI, id: u64, ed: ^edit.Edit, s := Style{width = 120, height = 32}) -> []scene.Quad {
	field(begin(ui, 150, 40), id, ed, s)
	return finish(ui)
}
@(private) Clicks :: struct { count: int, last: u64, events: int, stop: bool }
@(private) on_click :: proc(u: rawptr, id: u64) {
	c := cast(^Clicks)u
	c.count, c.last = c.count + 1, id
}
@(private) on_event :: proc(u: rawptr, id: u64, _: Event) -> bool {
	c := cast(^Clicks)u
	c.events, c.last = c.events + 1, id
	return c.stop
}
@(private) Clip_State :: struct { buf: [128]u8, n: int, ok: bool }
@(private) clip_get :: proc(u: rawptr) -> string { return string((cast(^Clip_State)u).buf[:(cast(^Clip_State)u).n]) }
@(private) clip_set :: proc(u: rawptr, v: string) -> bool {
	c := cast(^Clip_State)u
	if c.ok {
		c.n = min(len(v), len(c.buf))
		copy(c.buf[:c.n], transmute([]u8)v[:c.n])
	}
	return c.ok
}
@(private) build_boxes :: proc(u: ^UI, c: ^Clicks) {
	r := begin(u, 80, 40)
	div(r, {width = 40, height = 20, id = 1, bg = rgb(0x112233), user = c, on_click = on_click})
	div(r, {width = 40, height = 20, id = 2, bg = rgb(0x445566)})
}

@(test)
lifecycle_and_allocator :: proc(t: ^testing.T) {
	prev_log := context.logger; context.logger = log.nil_logger(); defer context.logger = prev_log
	ui: UI
	destroy(nil)
	destroy(&ui)
	testing.expect(t, !init(nil) && !init(&ui, context.allocator, transmute([]u8)string("bad")), "bad init")
	testing.expect(t, init(&ui) && !init(&ui), "init once")
	notify(&ui)
	testing.expect(t, ui.dirty, "notify dirty")
	destroy(&ui)
	tr: mem.Tracking_Allocator
	tui := init_tracked(t, &tr)
	defer mem.tracking_allocator_destroy(&tr)
	for _ in 0 ..< 5 {
		p := div(begin(&tui, 300, 150), {direction = .Row, width = 250, height = 80, clip = true})
		button(p, 10, "button", {width = 80, height = 32})
		label(p, "label", {width = 80, height = 32})
		finish(&tui)
	}
	destroy(&tui)
	testing.expect(t, !ui.font.ready && len(ui.items) == 0, "destroy state")
	expect_no_leaks(t, &tr)
	ui = init_ui(t)
	defer destroy(&ui)
	calls: Clicks
	button(div(begin(&ui, 80, 40), {width = 80, height = 40, id = 30, focusable = true, user = &calls,
		on_event = on_event}), 31, "child", {width = 40, height = 20, user = &calls, on_event = on_event})
	finish(&ui)
	for s in ([?]struct{ev: Event, hov, foc: u64}{{{kind = .Move, x = 5, y = 5}, 31, 0},
		{{kind = .Down, x = 5, y = 5}, 31, 31}, {{kind = .Key_Down, key = .Tab}, 31, 30},
		{{kind = .Key_Down, key = .Tab, shift = true}, 31, 31}}) {
		dispatch(&ui, s.ev)
		testing.expect(t, ui.state.hovered == s.hov && ui.state.focused == s.foc, "dispatch step")
	}
	dispatch(&ui, {kind = .Blur})
	testing.expect(t, calls.last == 30 && calls.events == 7 && ui.state == input.State{}, "bubble/blur")
	testing.expect_value(t, dispatch(&ui, {kind = .Leave}).target, u64(0))
	testing.expect(t, label(begin(&ui, 80, 40), "none").ui != nil && len(finish(&ui)) > 0, "none")
	testing.expect_value(t, dispatch(&ui, {kind = .Key_Down, key = .Enter}).clicked, u64(0))
	testing.expect(t, begin(&ui, -10, -20).ui != nil && ui.viewport.w == 0 && len(finish(&ui)) == 0, "neg vp")
	for pass in 0 ..< 2 {
		r := begin(&ui, 100 if pass == 0 else 200, 60 if pass == 0 else 90)
		button(r, 1, "one", {width = 40 if pass == 0 else 70, height = 20 if pass == 0 else 30})
		button(r, 2, "two", {width = 40, height = 20, disabled = pass == 1})
		finish(&ui)
		if pass == 0 do click_at(&ui, 5, 5)
		testing.expect(t, ui.state.focused == 1 && ui.state.pressed == 0, "reflow focus")
		if pass == 1 do testing.expect_value(t, bounds({&ui, 1}).w, f32(70))
	}
	testing.expect(t, div(begin(&ui, 200, 90), {width = 100, height = 20}).ui != nil && len(finish(&ui)) == 0, "rem")
	testing.expect_value(t, ui.state.focused, u64(0))
	calls = {}
	button(begin(&ui, 100, 50), 11, "go", {width = 50, height = 30, user = &calls, on_click = on_click,
		on_event = on_event})
	finish(&ui)
	testing.expect(t, dispatch(&ui, {kind = .Down, x = 10, y = 10}).target == 11 && ui.state.focused == 11, "focus")
	testing.expect_value(t, dispatch(&ui, {kind = .Move, x = 80, y = 40}).target, u64(11))
	testing.expect(t, dispatch(&ui, {kind = .Up, x = 80, y = 40}).clicked == 0 && calls.count == 0, "off target")
	testing.expect(t, click_at(&ui, 10, 10).clicked == 11 && calls.count == 1 && calls.last == 11, "click")
	dispatch(&ui, {kind = .Key_Down, key = .Enter})
	testing.expect(t, calls.count == 2 && calls.events >= 3, "key click")
	calls.stop = true
	send(&ui, {kind = .Key_Down, key = .Space}, {kind = .Leave}, {kind = .Key_Down, key = .Escape})
	testing.expect(t, calls.count == 2 && ui.state.hovered == 0 && ui.state.focused == 0, "stop/leave/escape")
	for row in ([?]struct{pressed: u64, want: Color}{{0, rgb(0x010203)}, {11, rgb(0x040506)}}) {
		ui.state.x, ui.state.y, ui.state.inside, ui.state.pressed = 10, 10, true, row.pressed
		button(begin(&ui, 100, 50), 11, "go", {width = 50, height = 30, hover = rgb(0x010203), pressed = rgb(0x040506)})
		testing.expect_value(t, finish(&ui)[0].color, row.want)
	}
}

@(test)
paint_density_and_mono :: proc(t: ^testing.T) {
	ui := init_ui(t)
	defer destroy(&ui)
	r := begin(&ui, 120, 60, {bg = rgb(0x101010), fg = rgb(0xffffff), font_size = 18})
	p := div(r, {direction = .Row, width = 100, height = 40, bg = rgb(0x202020), padding = all(4), clip = true})
	label(p, "first", {width = 120, height = 30})
	label(r, "last", {width = 30, height = 20, bg = rgb(0x303030)})
	testing.expect(t, len(finish(&ui)) > 0 && len(ui.order) == 4, "paint order/quads")
	for i in 0 ..< 4 do testing.expect_value(t, ui.order[i], i)
	testing.expect(t, ui.items[2].style.fg == rgb(0xffffff) && ui.items[2].style.font_size == 18, "inherited")
	testing.expect(t, ui.items[2].clip == ui.items[1].inner && ui.items[2].clip.w < bounds({&ui, 2}).w, "clip")
	div(begin(&ui, 120, 60), {width = 0, height = 0, bg = rgb(0xffffff)})
	testing.expect_value(t, len(finish(&ui)), 0)
	r = begin(&ui, 60, 60, {padding = all(8), align = .Stretch})
	div(r, {height = 30, paint = proc(c: Canvas, _: rawptr) {
		quad(c, {-4, 2, 16, 10}, rgb(0x123456), 2)
		quad(c, {90, 90, 1, 1}, rgb(0xffffff))
	}})
	label(r, "x", {text_align = .End})
	q := finish(&ui)
	testing.expect(t, len(q) == 2 && q[0].bounds == (Rect{4, 10, 16, 10}), "canvas bounds")
	testing.expect(t, q[0].clip == (Rect{8, 8, 44, 30}) && q[1].bounds.x > 40, "canvas clip/align")
	base_l, base_b, base_uv := Rect{}, Rect{}, [4]f32{}
	for ratio, n in ([?]f32{1, 1.25, 1.5, 2, 0, 1}) {
		r = begin(&ui, 200, 100, {}, ratio)
		lbl, btn := label(r, "Hi", {font_size = 16}), button(r, 9, "go", {font_size = 16})
		_, _, uv := glyph_quads(finish(&ui))
		lb, bb := bounds(lbl), bounds(btn)
		if !testing.expect(t, uv != {}, "glyph uv") do return
		if n == 0 do base_l, base_b, base_uv = lb, bb, uv
		else do testing.expect(t, lb == base_l && bb == base_b && (uv == base_uv) == (ratio <= 1), "ratio/uv")
		testing.expect_value(t, dispatch(&ui, {kind = .Move, x = bb.x + bb.w / 2, y = bb.y + bb.h / 2}).target, u64(9))
		testing.expect_value(t, dispatch(&ui, {kind = .Move, x = 199, y = 99}).target, u64(0))
	}
	ed, _ := edit.init("WWWW")
	defer edit.destroy(&ed)
	r = begin(&ui, 400, 200, {align = .Start, mono = true})
	i, w, pr := label(r, "iiii", {mono = true}), label(r, "WWWW", {mono = true}), label(r, "iiii")
	f := field(r, 1, &ed, {mono = true, padding = all(0.001)})
	q = finish(&ui)
	testing.expect(t, abs(bounds(i).w - bounds(w).w) < 0.01 && bounds(pr).w < bounds(i).w, "mono")
	testing.expect(t, abs(bounds(f).w - bounds(w).w) < 0.01 && len(q) >= 16, "field mono")
	dispatch(&ui, {kind = .Down, x = bounds(f).x + bounds(f).w / 2, y = bounds(f).y + bounds(f).h / 2})
	testing.expect_value(t, ed.cursor, 2)
}

@(test)
scroll_wheel_and_page_keys :: proc(t: ^testing.T) {
	ui := init_ui(t)
	defer destroy(&ui)
	outer, inner: Scroll
	p := div(begin(&ui, 100, 100), {width = 90, height = 80, id = 20, scroll = &outer})
	div(div(p, {width = 70, height = 50, id = 21, scroll = &inner}), {width = 20, height = 200})
	div(p, {width = 10, height = 120})
	finish(&ui)
	testing.expect(t, outer.limit > 0 && inner.limit > 0, "scroll limits")
	for s in ([?]struct{dy, iy, oy: f32}{{-1000, inner.limit, 0}, {-1000, inner.limit, outer.limit},
		{1000, 0, outer.limit}, {1000, 0, 0}}) {
		dispatch(&ui, {kind = .Scroll, x = 5, y = 5, dy = s.dy})
		testing.expect(t, inner.y == s.iy && outer.y == s.oy, "wheel clamp")
	}
	outer.y = 500
	div(div(begin(&ui, 100, 100), {width = 90, height = 80, id = 20, scroll = &outer}), {width = 20, height = 20})
	testing.expect(t, len(finish(&ui)) == 0 && outer.y == 0, "scroll clamped")
	ed, _ := edit.init("x")
	defer edit.destroy(&ed)
	seen: Clicks
	a := div(begin(&ui, 200, 400), {id = 1, scroll = &outer, height = 100, min_height = 100, shrink = 0})
	b := div(a, {id = 2, scroll = &inner, height = 80, min_height = 80, shrink = 0})
	field(b, 3, &ed, {height = 20, min_height = 20, shrink = 0, user = &seen, on_event = on_event})
	div(b, {height = 100, min_height = 100, shrink = 0})
	div(a, {height = 200, min_height = 200, shrink = 0})
	finish(&ui)
	testing.expect(t, focus(&ui, 3))
	dn := Event{kind = .Key_Down, key = .Page_Down}
	for r in ([?]struct{ev: Event, iy, oy: f32, stop: bool}{{dn, 40, 0, false}, {dn, 40, 100, false},
		{{kind = .Key_Down, key = .Page_Up}, 0, 100, false}, {dn, 0, 100, true}}) {
		seen.stop = r.stop
		dispatch(&ui, r.ev)
		testing.expect(t, inner.y == r.iy && outer.y == r.oy, "page step")
	}
	testing.expect(t, seen.events == 4, "page events")
	e, err := edit.init("aé🙂")
	testing.expect_value(t, err, runtime.Allocator_Error.None)
	defer edit.destroy(&e)
	clip := Clip_State{ok = true}
	ui.clipboard = {&clip, clip_get, clip_set}
	field_frame(&ui, 4, &e)
	dispatch(&ui, {kind = .Down, x = 14, y = 16})
	testing.expect(t, ui.state.focused == 4 && e.cursor in (bit_set[0..=7]{0, 1, 3, 7}), "UTF-8 caret")
	send(&ui, {kind = .Move, x = 110, y = 16}, {kind = .Down, x = 115, y = 16, shift = true})
	testing.expect_value(t, e.cursor, len(edit.value(&e)))
	send(&ui, {kind = .Key_Down, key = .Home}, {kind = .Key_Down, key = .Right, shift = true})
	dispatch(&ui, {kind = .Key_Down, key = .Right, shift = true})
	sel := false
	for q in field_frame(&ui, 4, &e) do if q.color == rgba(0x6ca4ff77) do sel = true
	testing.expect(t, sel, "selection paint")
	send(&ui, {kind = .Key_Down, key = .C, ctrl = true}, {kind = .Key_Down, key = .X, ctrl = true})
	testing.expect(t, clip_get(&clip) == "aé" && edit.value(&e) == "🙂", "copy/cut")
	clip_set(&clip, "界")
	send(&ui, {kind = .Key_Down, key = .V, ctrl = true}, {kind = .Text, codepoint = 'X'})
	testing.expect_value(t, edit.value(&e), "界X🙂")
	send(&ui, {kind = .Key_Down, key = .Left}, {kind = .Key_Down, key = .Right}, {kind = .Key_Down, key = .End},
		{kind = .Key_Down, key = .Backspace}, {kind = .Key_Down, key = .Delete}, {kind = .Text, codepoint = '\n'},
		{kind = .Text, codepoint = 0xd800}, {kind = .Key_Down, key = .C, ctrl = true},
		{kind = .Key_Down, key = .V, ctrl = true})
	testing.expect(t, edit.value(&e) == "界X界" && len(field_frame(&ui, 4, &e)) > 0 && e.cursor > 0, "edit/paint")
	dispatch(&ui, {kind = .Key_Down, key = .A, ctrl = true})
	clip.ok = false
	before := edit.value(&e)
	dispatch(&ui, {kind = .Key_Down, key = .X, ctrl = true})
	testing.expect(t, edit.value(&e) == before && edit.selected_text(&e) == before, "failed cut")
	ui.clipboard = {}
	send(&ui, {kind = .Key_Down, key = .A}, {kind = .Key_Down, key = .A, ctrl = true},
		{kind = .Key_Down, key = .C, ctrl = true}, {kind = .Key_Down, key = .X, ctrl = true},
		{kind = .Key_Down, key = .V, ctrl = true})
	testing.expect(t, edit.value(&e) == before && edit.selected_text(&e) == before, "no clipboard")
	field_frame(&ui, 4, &e, {width = 50, height = 30, disabled = true, fg = rgb(0xffffff)})
	alpha := f32(1)
	for q in ui.quads do if q.uv != {} do alpha = q.color[3]
	testing.expect(t, alpha < 1, "disabled alpha")
}

@(test)
draw_output_and_finish_failures :: proc(t: ^testing.T) {
	prev_log := context.logger; context.logger = log.nil_logger(); defer context.logger = prev_log
	ui := init_ui(t)
	defer destroy(&ui)
	buf: [40]scene.Quad
	Spill :: struct { calls, count: int }
	pm :: proc(c: Canvas, u: rawptr) {
		p := cast(^Spill)u
		p.calls += 1
		for i in 0 ..< p.count do quad(c, {f32(i), 0, 1, 1}, rgb(u32(i + 1)))
	}
	for tc in ([?]struct{count, cap: int, direct: bool}{{40, 2, false}, {40, 40, true}, {40, 0, false}, {3, 0, false}}) {
		ps := Spill{count = tc.count}
		div(begin(&ui, 50, 4), {width = f32(tc.count), height = 2, user = &ps, paint = pm})
		q := finish(&ui, buf[:tc.cap]) if tc.cap > 0 else finish(&ui)
		if !testing.expect_value(t, len(q), tc.count) do return
		testing.expect(t, ps.calls == 1 && (raw_data(q) == &buf[0]) == tc.direct, "reuse")
		testing.expect_value(t, len(ui.storage), tc.count if !tc.direct else 0)
		for i in 0 ..< tc.count do testing.expect(t, q[i].color == rgb(u32(i + 1)) && q[i].bounds.x == f32(i), "order")
	}
	small: [1]scene.Quad
	for fc in ([?]struct{slot: int, out: []scene.Quad}{{0, small[:]}, {1, nil}, {2, nil}, {0, nil}}) {
		fui := init_ui(t)
		defer destroy(&fui)
		clicks: Clicks
		build_boxes(&fui, &clicks)
		slot := &fui.storage.allocator if fc.slot == 0 else &fui.order.allocator if fc.slot == 1 else &fui.targets.allocator
		prev := slot^
		slot^ = runtime.nil_allocator()
		q, ok := finish_checked(&fui, fc.out)
		slot^ = prev
		testing.expect(t, !ok && len(q) == 0 && fui.stale && phase(&fui) == .Idle && !in_frame(&fui), "fail clean")
		testing.expect(t, len(fui.order) == 0 && len(fui.targets) == 0 && click_at(&fui, 5, 5).clicked == 0, "inert")
		build_boxes(&fui, &clicks)
		q, ok = finish_checked(&fui, small[:])
		clicked := click_at(&fui, 5, 5).clicked
		testing.expect(t, ok && len(q) == 2 && !fui.stale && clicked == 1 && clicks.count == 1, "recover")
		testing.expect(t, phase(&fui) == .Idle && frame_generation(&fui) == 2 && len(fui.targets) == 2, "gen/targets")
	}
}

@(test)
paint_end_hook_after_paint :: proc(t: ^testing.T) {
	ui := init_ui(t)
	defer destroy(&ui)
	calls := 0
	ui.on_paint_end_user = &calls
	ui.on_paint_end = proc(c: Canvas, user: rawptr) {
		(cast(^int)user)^ += 1
		quad(c, {1, 2, 10, 5}, rgb(0xff0000))
	}
	r := begin(&ui, 60, 60)
	div(r, {width = 30, height = 30, bg = rgb(0x123456)})
	q := finish(&ui)
	testing.expect_value(t, calls, 1)
	testing.expect_value(t, len(q), 2)
	testing.expect_value(t, q[1].bounds, Rect{1, 2, 10, 5})
}
