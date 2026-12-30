#+build !js
package view

import "core:mem"
import "core:testing"
import "base:runtime"
import edit "../edit"
import "../input"
import "../scene"

@(private)
init_ui :: proc(t: ^testing.T) -> UI {
	ui: UI
	if !testing.expect(t, init(&ui), "UI init") { testing.fail_now(t) }
	return ui
}

@(test)
lifecycle_and_frames :: proc(t: ^testing.T) {
	ui: UI
	destroy(nil)
	destroy(&ui)
	testing.expect(t, !init(nil), "nil UI init")
	bad := transmute([]u8)string("invalid font")
	testing.expect(t, !init(&ui, context.allocator, bad), "invalid font accepted")
	testing.expect(t, init(&ui), "init failed")
	defer destroy(&ui)
	testing.expect(t, !init(&ui), "live init accepted")
	notify(&ui)
	testing.expect(t, ui.dirty, "notify dirtiness")
	for _ in 0 ..< 3 {
		root := begin(&ui, 200, 80)
		finish(&ui)
		_ = root
	}
	root := begin(&ui, 200, 80)
	label(root, "frame")
	finish(&ui)
	destroy(&ui)
	testing.expect(t, !ui.font.ready && len(ui.items) == 0, "destroy state")
	testing.expect(t, init(&ui), "reinit failed")
}

@(test)
empty_and_bubbling_dispatch :: proc(t: ^testing.T) {
	ui := init_ui(t)
	defer destroy(&ui)
	calls: Clicks
	root := begin(&ui, 80, 40)
	parent := div(root, Style{width = 80, height = 40, id = 30, focusable = true, user = &calls, on_event = on_event})
	button(parent, 31, "child", Style{width = 40, height = 20, user = &calls, on_event = on_event})
	finish(&ui)
	dispatch(&ui, Event{kind = .Move, x = 5, y = 5})
	testing.expect_value(t, ui.state.hovered, u64(31))
	// Child callback declines; event bubbles to parent.
	dispatch(&ui, Event{kind = .Down, x = 5, y = 5})
	testing.expect_value(t, calls.last, u64(30))
	testing.expect_value(t, calls.events, 4)
	dispatch(&ui, Event{kind = .Key_Down, key = .Tab})
	testing.expect_value(t, ui.state.focused, u64(30))
	dispatch(&ui, Event{kind = .Key_Down, key = .Tab, shift = true})
	testing.expect_value(t, ui.state.focused, u64(31))
	dispatch(&ui, Event{kind = .Blur})
	testing.expect_value(t, ui.state, input.State{})
	r := dispatch(&ui, Event{kind = .Leave})
	testing.expect_value(t, r.target, u64(0))

	root = begin(&ui, 80, 40)
	label(root, "no targets")
	finish(&ui)
	r = dispatch(&ui, Event{kind = .Key_Down, key = .Enter})
	testing.expect_value(t, r.clicked, u64(0))
	begin(&ui, -10, -20)
	testing.expect_value(t, ui.viewport.w, f32(0))
	finish(&ui)
}

@(test)
style_inheritance_and_paint :: proc(t: ^testing.T) {
	ui := init_ui(t)
	defer destroy(&ui)
	root := begin(&ui, 120, 60, Style{bg = rgb(0x101010), fg = rgb(0xffffff), font_size = 18})
	parent := div(root, Style{direction = .Row, width = 100, height = 40, bg = rgb(0x202020), padding = all(4), clip = true})
	label(parent, "first", Style{width = 120, height = 30})
	label(root, "last", Style{width = 30, height = 20, bg = rgb(0x303030)})
	quads := finish(&ui)
	testing.expect(t, len(ui.order) == 4, "paint order size")
	for i in 0 ..< 4 { testing.expect_value(t, ui.order[i], i) }
	testing.expect(t, ui.items[2].style.fg == rgb(0xffffff) && ui.items[2].style.font_size == 18, "inherited text style")
	testing.expect(t, len(quads) > 0, "expected painted quads")
	testing.expect(t, ui.items[2].clip == ui.items[1].inner && ui.items[2].clip.w < ui.nodes[2].bounds.w, "child clip")
	testing.expect(t, bounds(Element{&ui, 2}) == ui.nodes[2].bounds, "bounds accessor")
	// Zero-height child stays in the tree but produces no visible quads.
	root = begin(&ui, 120, 60)
	div(root, Style{width = 0, height = 0, bg = rgb(0xffffff)})
	quads = finish(&ui)
	testing.expect_value(t, len(quads), 0)
}

@(private)
Clicks :: struct { count: int, last: u64, events: int, stop: bool }

@(private)
on_click :: proc(user: rawptr, id: u64) {
	c := cast(^Clicks)user
	c.count += 1
	c.last = id
}

@(private)
on_event :: proc(user: rawptr, id: u64, ev: Event) -> bool {
	c := cast(^Clicks)user
	c.events += 1
	c.last = id
	return c.stop
}

@(test)
click_capture_focus_keyboard_callbacks :: proc(t: ^testing.T) {
	ui := init_ui(t)
	defer destroy(&ui)
	calls: Clicks
	root := begin(&ui, 100, 50)
	button(root, 11, "go", Style{width = 50, height = 30, user = &calls, on_click = on_click, on_event = on_event})
	finish(&ui)
	r := dispatch(&ui, Event{kind = .Down, x = 10, y = 10})
	testing.expect_value(t, r.target, u64(11))
	testing.expect_value(t, ui.state.focused, u64(11))
	r = dispatch(&ui, Event{kind = .Move, x = 80, y = 40})
	testing.expect_value(t, r.target, u64(11)) // captured while pressed
	r = dispatch(&ui, Event{kind = .Up, x = 80, y = 40})
	testing.expect_value(t, r.clicked, u64(0))
	testing.expect_value(t, calls.count, 0)
	dispatch(&ui, Event{kind = .Down, x = 10, y = 10})
	r = dispatch(&ui, Event{kind = .Up, x = 10, y = 10})
	testing.expect_value(t, r.clicked, u64(11))
	testing.expect_value(t, calls.count, 1)
	testing.expect_value(t, calls.last, u64(11))
	dispatch(&ui, Event{kind = .Key_Down, key = .Enter})
	testing.expect_value(t, calls.count, 2)
	testing.expect(t, calls.events >= 3, "event callback")
	calls.stop = true
	dispatch(&ui, Event{kind = .Key_Down, key = .Space})
	testing.expect_value(t, calls.count, 2) // event handler stopped click
	dispatch(&ui, Event{kind = .Leave})
	testing.expect_value(t, ui.state.hovered, u64(0))
	dispatch(&ui, Event{kind = .Key_Down, key = .Escape})
	testing.expect_value(t, ui.state.focused, u64(0))
	ui.state.x, ui.state.y, ui.state.inside = 10, 10, true
	root = begin(&ui, 100, 50)
	button(root, 11, "go", Style{width = 50, height = 30, hover = rgb(0x010203), pressed = rgb(0x040506)})
	quads := finish(&ui)
	testing.expect(t, quads[0].color == rgb(0x010203), "hover paint")
	ui.state.pressed = 11
	root = begin(&ui, 100, 50)
	button(root, 11, "go", Style{width = 50, height = 30, hover = rgb(0x010203), pressed = rgb(0x040506)})
	quads = finish(&ui)
	testing.expect(t, quads[0].color == rgb(0x040506), "pressed paint")
}

@(test)
reflow_focus_hidden_and_disabled :: proc(t: ^testing.T) {
	ui := init_ui(t)
	defer destroy(&ui)
	root := begin(&ui, 100, 60)
	button(root, 1, "one", Style{width = 40, height = 20})
	button(root, 2, "two", Style{width = 40, height = 20})
	finish(&ui)
	dispatch(&ui, Event{kind = .Down, x = 5, y = 5})
	testing.expect_value(t, ui.state.focused, u64(1))
	dispatch(&ui, Event{kind = .Up, x = 5, y = 5})
	root = begin(&ui, 200, 90)
	button(root, 1, "one", Style{width = 70, height = 30})
	button(root, 2, "two", Style{width = 40, height = 20, disabled = true})
	finish(&ui)
	testing.expect_value(t, ui.state.focused, u64(1))
	testing.expect_value(t, bounds(Element{&ui, 1}).w, f32(70))
	testing.expect_value(t, ui.state.pressed, u64(0)) // up in prior frame released capture
	root = begin(&ui, 200, 90)
	div(root, Style{width = 100, height = 20}) // Focused target removed by rebuild.
	finish(&ui)
	testing.expect_value(t, ui.state.focused, u64(0))
}

@(test)
scroll_clamp_and_bubble :: proc(t: ^testing.T) {
	ui := init_ui(t)
	defer destroy(&ui)
	outer: Scroll
	inner: Scroll
	root := begin(&ui, 100, 100)
	p := div(root, Style{width = 90, height = 80, id = 20, scroll = &outer})
	q := div(p, Style{width = 70, height = 50, id = 21, scroll = &inner})
	div(q, Style{width = 20, height = 200})
	div(p, Style{width = 10, height = 120})
	finish(&ui)
	testing.expect(t, outer.limit > 0 && inner.limit > 0, "scroll limits")
	dispatch(&ui, Event{kind = .Scroll, x = 5, y = 5, dy = -1000})
	testing.expect_value(t, inner.y, inner.limit)
	dispatch(&ui, Event{kind = .Scroll, x = 5, y = 5, dy = -1000})
	testing.expect_value(t, outer.y, outer.limit)
	dispatch(&ui, Event{kind = .Scroll, x = 5, y = 5, dy = 1000})
	dispatch(&ui, Event{kind = .Scroll, x = 5, y = 5, dy = 1000})
	testing.expect_value(t, inner.y, f32(0))
	testing.expect_value(t, outer.y, f32(0))
	outer.y = 500
	root = begin(&ui, 100, 100)
	p = div(root, Style{width = 90, height = 80, id = 20, scroll = &outer})
	div(p, Style{width = 20, height = 20})
	finish(&ui)
	testing.expect_value(t, outer.y, f32(0))
}

@(private)
Clip_State :: struct { bytes: [128]u8, len: int, sets: int, succeeds: bool }

@(private)
clip_get :: proc(user: rawptr) -> string {
	c := cast(^Clip_State)user
	return string(c.bytes[:c.len])
}

@(private)
clip_set :: proc(user: rawptr, value: string) -> bool {
	c := cast(^Clip_State)user
	c.sets += 1
	if !c.succeeds do return false
	c.len = min(len(value), len(c.bytes))
	copy(c.bytes[:c.len], transmute([]u8)value[:c.len])
	return true
}

@(test)
field_utf8_selection_clipboard_and_caret :: proc(t: ^testing.T) {
	ui := init_ui(t)
	defer destroy(&ui)
	e, err := edit.init("aé🙂")
	testing.expect_value(t, err, runtime.Allocator_Error.None)
	defer edit.destroy(&e)
	clip := Clip_State{succeeds = true}
	ui.clipboard = {&clip, clip_get, clip_set}
	root := begin(&ui, 150, 40)
	field(root, 4, &e, Style{width = 120, height = 32})
	finish(&ui)
	dispatch(&ui, Event{kind = .Down, x = 14, y = 16})
	testing.expect_value(t, ui.state.focused, u64(4))
	testing.expect(t, e.cursor == 0 || e.cursor == 1 || e.cursor == 3 || e.cursor == 7, "click lands on UTF-8 boundary")
	dispatch(&ui, Event{kind = .Move, x = 110, y = 16}) // Pointer capture extends caret drag.
	// Shift click far right extends selection over complete UTF-8 runes.
	dispatch(&ui, Event{kind = .Down, x = 115, y = 16, shift = true})
	testing.expect(t, e.cursor == len(edit.value(&e)), "caret click end")
	dispatch(&ui, Event{kind = .Key_Down, key = .Home})
	dispatch(&ui, Event{kind = .Key_Down, key = .Right, shift = true})
	dispatch(&ui, Event{kind = .Key_Down, key = .Right, shift = true})
	root = begin(&ui, 150, 40)
	field(root, 4, &e, Style{width = 120, height = 32})
	quads := finish(&ui)
	selection_painted := false
	for q in quads { if q.color == rgba(0x6ca4ff77) { selection_painted = true } }
	testing.expect(t, selection_painted, "selection paint")
	dispatch(&ui, Event{kind = .Key_Down, key = .C, ctrl = true})
	testing.expect_value(t, clip_get(&clip), "aé")
	dispatch(&ui, Event{kind = .Key_Down, key = .X, ctrl = true})
	testing.expect_value(t, edit.value(&e), "🙂")
	clip_set(&clip, "界")
	dispatch(&ui, Event{kind = .Key_Down, key = .V, ctrl = true})
	testing.expect_value(t, edit.value(&e), "界🙂")
	dispatch(&ui, Event{kind = .Text, codepoint = 'X'})
	testing.expect_value(t, edit.value(&e), "界X🙂")
	dispatch(&ui, Event{kind = .Key_Down, key = .Left})
	dispatch(&ui, Event{kind = .Key_Down, key = .Right})
	dispatch(&ui, Event{kind = .Key_Down, key = .End})
	dispatch(&ui, Event{kind = .Key_Down, key = .Backspace})
	testing.expect_value(t, edit.value(&e), "界X")
	dispatch(&ui, Event{kind = .Key_Down, key = .Delete}) // End, no-op.
	dispatch(&ui, Event{kind = .Text, codepoint = '\n'})
	dispatch(&ui, Event{kind = .Text, codepoint = 0xd800})
	dispatch(&ui, Event{kind = .Key_Down, key = .C, ctrl = true}) // no selection
	dispatch(&ui, Event{kind = .Key_Down, key = .V, ctrl = true}) // empty clipboard
	root = begin(&ui, 150, 40)
	field(root, 4, &e, Style{width = 120, height = 32})
	quads = finish(&ui)
	testing.expect(t, len(quads) > 0, "field painting")
	for i := 0; i < len(quads); i += 1 { _ = quads[i] }
	testing.expect(t, e.cursor > 0 && e.cursor <= len(edit.value(&e)), "UTF-8 caret boundary")
	dispatch(&ui, Event{kind = .Key_Down, key = .A, ctrl = true})
	clip.succeeds = false
	before := edit.value(&e)
	dispatch(&ui, Event{kind = .Key_Down, key = .X, ctrl = true})
	testing.expect_value(t, edit.value(&e), before)
	testing.expect_value(t, edit.selected_text(&e), before)
}

@(test)
field_without_clipboard_and_disabled_paint :: proc(t: ^testing.T) {
	ui := init_ui(t)
	defer destroy(&ui)
	e, _ := edit.init("abc")
	defer edit.destroy(&e)
	root := begin(&ui, 100, 40)
	field(root, 7, &e, Style{width = 50, height = 30, fg = rgb(0xffffff)})
	finish(&ui)
	dispatch(&ui, Event{kind = .Down, x = 12, y = 15})
	dispatch(&ui, Event{kind = .Key_Down, key = .A}) // Requires control/super.
	testing.expect_value(t, edit.value(&e), "abc")
	dispatch(&ui, Event{kind = .Key_Down, key = .A, ctrl = true})
	testing.expect_value(t, edit.selected_text(&e), "abc")
	dispatch(&ui, Event{kind = .Key_Down, key = .C, ctrl = true})
	dispatch(&ui, Event{kind = .Key_Down, key = .X, ctrl = true})
	testing.expect_value(t, edit.value(&e), "abc")
	dispatch(&ui, Event{kind = .Key_Down, key = .V, ctrl = true})
	root = begin(&ui, 100, 40)
	field(root, 7, &e, Style{width = 50, height = 30, disabled = true, fg = rgb(0xffffff)})
	finish(&ui)
	quads := ui.quads[:]
	text_alpha := f32(1)
	for q in quads {
		if q.uv != {} { text_alpha = q.color[3] }
	}
	testing.expect(t, text_alpha < 1, "disabled glyph alpha")
}

@(test)
allocator_lifecycle :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	allocator := mem.tracking_allocator(&track)
	ui: UI
	testing.expect(t, init(&ui, allocator), "tracked init")
	for _ in 0 ..< 5 {
		root := begin(&ui, 300, 150)
		p := div(root, Style{direction = .Row, width = 250, height = 80, clip = true})
		button(p, 10, "button", Style{width = 80, height = 32})
		label(p, "label", Style{width = 80, height = 32})
		finish(&ui)
	}
	destroy(&ui)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

@(test)
direct_paint_and_spill :: proc(t: ^testing.T) {
	ui := init_ui(t)
	defer destroy(&ui)
	buffer: [16]scene.Quad
	// Same scene with exact space, excess space, a spill and no caller buffer.
	for capacity in ([?]int{3, 16, 1, 0}) {
		root := begin(&ui, 80, 60, {bg = rgb(0x112233), align = .Stretch})
		panel := image(root, 2, {grow = 1, radius = 5, clip = true})
		label(panel, "X")
		out := finish(&ui, buffer[:capacity])
		if !testing.expect_value(t, len(out), 3) do return
		testing.expect_value(t, raw_data(out) == &buffer[0], capacity >= 3)
		testing.expect_value(t, out[0].color, rgb(0x112233))
		testing.expect_value(t, out[1].image, u32(2))
		testing.expect_value(t, out[1].uv, [4]f32{0, 0, 1, 1})
		testing.expect_value(t, out[1].radius, f32(5))
		testing.expect_value(t, out[2].image, u32(0))
		testing.expect(t, out[2].uv != {} && ui.output == nil)
		if capacity >= 3 do testing.expect_value(t, cap(ui.storage), 0)
	}
}

@(private)
Spill_Paint :: struct { calls: int, count: int }

@(private)
paint_many :: proc(c: Canvas, user: rawptr) {
	p := cast(^Spill_Paint)user
	p.calls += 1
	for i in 0 ..< p.count {
		quad(c, {f32(i), 0, 1, 1}, rgb(u32(i + 1)))
	}
}

@(test)
draw_buffer_reuse_spill_and_shrink :: proc(t: ^testing.T) {
	ui := init_ui(t)
	defer destroy(&ui)
	COUNT :: 40
	buffer: [COUNT]scene.Quad
	paint_state := Spill_Paint{}
	cases := [?]struct{count, capacity: int, direct: bool}{
		{COUNT, 2, false}, {COUNT, COUNT, true}, {COUNT, 0, false}, {3, 0, false},
	}
	for test_case in cases {
		paint_state.calls, paint_state.count = 0, test_case.count
		root := begin(&ui, 50, 4)
		div(root, Style{width = f32(test_case.count), height = 2, user = &paint_state, paint = paint_many})
		quads := finish(&ui) if test_case.capacity == 0 else finish(&ui, buffer[:test_case.capacity])
		if !testing.expect_value(t, len(quads), test_case.count) do return
		testing.expect_value(t, paint_state.calls, 1)
		testing.expect_value(t, raw_data(quads) == &buffer[0], test_case.direct)
		testing.expect_value(t, len(ui.storage), test_case.count if !test_case.direct else 0)
		for i in 0 ..< test_case.count {
			testing.expect_value(t, quads[i].color, rgb(u32(i + 1)))
			testing.expect_value(t, quads[i].bounds.x, f32(i))
		}
	}
}

@(test)
mono_style_measures_and_paints :: proc(t: ^testing.T) {
	ui := init_ui(t)
	defer destroy(&ui)
	editor, _ := edit.init("WWWW")
	defer edit.destroy(&editor)

	root := begin(&ui, 400, 200, Style{align = .Start, mono = true})
	i := label(root, "iiii", Style{mono = true})
	w := label(root, "WWWW", Style{mono = true})
	p := label(root, "iiii")
	f := field(root, 1, &editor, Style{mono = true, padding = all(0.001)})
	quads := finish(&ui)
	testing.expect(t, abs(bounds(i).w - bounds(w).w) < 0.01, "mono widths differ")
	testing.expect(t, bounds(p).w < bounds(i).w, "mono is not inherited")
	testing.expect(t, abs(bounds(f).w - bounds(w).w) < 0.01, "field ignores mono")
	testing.expect(t, len(quads) >= 16)

	// Clicking between characters uses mono advances.
	b := bounds(f)
	dispatch(&ui, Event{kind = .Down, x = b.x + b.w / 2, y = b.y + b.h / 2})
	testing.expect_value(t, editor.cursor, 2)
}

@(test)
page_keys_scroll_the_focused_container_and_chain :: proc(t: ^testing.T) {
	ui := init_ui(t)
	defer destroy(&ui)
	editor, _ := edit.init("x")
	defer edit.destroy(&editor)
	outer, inner: Scroll
	Seen :: struct {keys: int, consume: bool}
	seen: Seen

	build :: proc(ui: ^UI, outer, inner: ^Scroll, editor: ^edit.Edit, seen: ^Seen) {
		root := begin(ui, 200, 400)
		a := div(root, Style{id = 1, scroll = outer, height = 100, min_height = 100, shrink = 0, direction = .Column})
		b := div(a, Style{id = 2, scroll = inner, height = 80, min_height = 80, shrink = 0, direction = .Column})
		field(b, 3, editor, Style{height = 20, min_height = 20, shrink = 0, user = seen, on_event = proc(user: rawptr, id: u64, event: Event) -> bool {
			s := cast(^Seen)user
			if event.kind == .Key_Down do s.keys += 1
			return s.consume
		}})
		div(b, Style{height = 100, min_height = 100, shrink = 0})
		div(a, Style{height = 200, min_height = 200, shrink = 0})
		finish(ui)
	}
	build(&ui, &outer, &inner, &editor, &seen)
	testing.expect(t, focus(&ui, 3))
	down := Event{kind = .Key_Down, key = .Page_Down}

	dispatch(&ui, down)
	testing.expect(t, inner.y == 40 && outer.y == 0, "inner scrolls first, clamped")
	dispatch(&ui, down)
	testing.expect(t, outer.y == 100, "outer takes over at the inner limit")
	dispatch(&ui, Event{kind = .Key_Down, key = .Page_Up})
	testing.expect(t, inner.y == 0 && outer.y == 100)

	seen.consume = true
	dispatch(&ui, down)
	testing.expect(t, inner.y == 0 && outer.y == 100 && seen.keys == 4, "handler consumes first")
}

@(test)
pointer_keeps_editor_focus :: proc(t: ^testing.T) {
	ui := init_ui(t)
	defer destroy(&ui)
	root := begin(&ui, 120, 90)
	button(root, 11, "editor", {width = 90, height = 30})
	keep_focus_on_press(div(root, {id = 12, width = 90, height = 30}))
	finish(&ui)
	testing.expect(t, focus(&ui, 11))
	dispatch(&ui, {kind = .Down, x = 10, y = 45})
	testing.expect_value(t, ui.state.focused, u64(11))
	r := dispatch(&ui, {kind = .Up, x = 10, y = 45})
	testing.expect_value(t, r.clicked, u64(12))
	testing.expect_value(t, ui.state.focused, u64(11))
}

@(test)
finish_checked_spill_failure_is_all_or_nothing :: proc(t: ^testing.T) {
	ui := init_ui(t)
	defer destroy(&ui)
	clicks: Clicks
	// Two boxes need owned storage. This borrowed output holds one quad.
	buffer: [1]scene.Quad
	build_boxes :: proc(u: ^UI, c: ^Clicks) {
		root := begin(u, 80, 40)
		div(root, Style{width = 40, height = 20, id = 1, bg = rgb(0x112233), user = c, on_click = on_click})
		div(root, Style{width = 40, height = 20, id = 2, bg = rgb(0x445566)})
	}
	build_boxes(&ui, &clicks)
	// Fail only the spill. Restore before destroy frees the storage.
	saved := ui.storage.allocator
	ui.storage.allocator = runtime.nil_allocator()
	quads, ok := finish_checked(&ui, buffer[:])
	ui.storage.allocator = saved
	testing.expect(t, !ok, "spill failure reported")
	testing.expect_value(t, len(quads), 0)
	// The failed tree is inert: no target and no callback.
	r := dispatch(&ui, Event{kind = .Down, x = 5, y = 5})
	testing.expect_value(t, r.target, u64(0))
	r = dispatch(&ui, Event{kind = .Up, x = 5, y = 5})
	testing.expect_value(t, r.clicked, u64(0))
	testing.expect_value(t, clicks.count, 0)
	// A later frame spills with the restored allocator.
	build_boxes(&ui, &clicks)
	quads, ok = finish_checked(&ui, buffer[:])
	testing.expect(t, ok && len(quads) == 2, "later frame succeeds")
	dispatch(&ui, Event{kind = .Down, x = 5, y = 5})
	r = dispatch(&ui, Event{kind = .Up, x = 5, y = 5})
	testing.expect_value(t, r.clicked, u64(1))
	testing.expect_value(t, clicks.count, 1)
}

@(test)
finish_rejects_incomplete_order_and_targets :: proc(t: ^testing.T) {
	ui := init_ui(t)
	defer destroy(&ui)
	build :: proc(u: ^UI) {
		root := begin(u, 80, 40)
		div(root, {id = 1, width = 40, height = 20, bg = rgb(0x112233)})
	}
	build(&ui)
	saved := ui.order.allocator
	ui.order.allocator = runtime.nil_allocator()
	quads, ok := finish_checked(&ui)
	ui.order.allocator = saved
	testing.expect(t, !ok && quads == nil && ui.stale && len(ui.order) == 0)

	build(&ui)
	saved = ui.targets.allocator
	ui.targets.allocator = runtime.nil_allocator()
	quads = finish(&ui)
	ui.targets.allocator = saved
	testing.expect(t, quads == nil && ui.stale && len(ui.order) == 0 && len(ui.targets) == 0)

	build(&ui)
	quads, ok = finish_checked(&ui)
	testing.expect(t, ok && len(quads) == 1 && !ui.stale && len(ui.targets) == 1)
}

@(private)
Reentry :: struct { ui: ^UI, calls: int, target: u64 }

@(private)
reenter_paint :: proc(canvas: Canvas, user: rawptr) {
	p := cast(^Reentry)user
	p.calls += 1
	p.target = dispatch(p.ui, Event{kind = .Down, x = 5, y = 5}).target
}

@(test)
finish_checked_empty_and_reentrant_dispatch :: proc(t: ^testing.T) {
	ui := init_ui(t)
	defer destroy(&ui)
	begin(&ui, 80, 40)
	quads, ok := finish_checked(&ui)
	testing.expect(t, ok && len(quads) == 0, "empty frame succeeds")
	reentry := Reentry{ui = &ui}
	root := begin(&ui, 80, 40)
	div(root, Style{width = 40, height = 20, id = 1, bg = rgb(0x112233), user = &reentry, paint = reenter_paint})
	quads, ok = finish_checked(&ui)
	testing.expect(t, ok && len(quads) == 1, "solid box painted")
	// Dispatch from a paint callback during finish is ignored.
	testing.expect_value(t, reentry.calls, 1)
	testing.expect_value(t, reentry.target, u64(0))
	testing.expect_value(t, ui.state.pressed, u64(0))
}
