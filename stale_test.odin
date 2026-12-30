#+build !js
package bifrost

import "base:runtime"
import "core:testing"
import edit "edit"
import "input"

@(private)
Stale_Log :: struct {
	ui:               ^UI,
	clicks, events:   int,
	invalidate_click: bool,
	invalidate_event: bool,
	stop:             bool,
}

@(private)
stale_paint_invalidate :: proc(canvas: Canvas, user: rawptr) {
	log := cast(^Stale_Log)user
	log.clicks += 1
	invalidate(log.ui)
}

@(private)
stale_paint_count :: proc(canvas: Canvas, user: rawptr) {
	log := cast(^Stale_Log)user
	log.events += 1
}

@(private)
stale_ui :: proc(t: ^testing.T) -> UI {
	ui: UI
	if !testing.expect(t, init(&ui), "UI init") { testing.fail_now(t) }
	return ui
}

@(private)
stale_on_click :: proc(user: rawptr, id: u64) {
	c := cast(^Stale_Log)user
	c.clicks += 1
	if c.invalidate_click do invalidate(c.ui)
}

@(private)
stale_on_event :: proc(user: rawptr, id: u64, ev: Event) -> bool {
	c := cast(^Stale_Log)user
	c.events += 1
	if c.invalidate_event do invalidate(c.ui)
	return c.stop
}

// Button 11, field 12, scroll 13. Column layout; centers come from the finished tree.
@(private)
stale_build :: proc(ui: ^UI, e: ^edit.Edit, log: ^Stale_Log, list: ^Scroll) {
	root := begin(ui, 200, 200)
	button(root, 11, "go", Style{width = 50, height = 30, user = log, on_click = stale_on_click, on_event = stale_on_event})
	field(root, 12, e, Style{width = 100, height = 30, user = log, on_event = stale_on_event})
	p := div(root, Style{width = 80, height = 40, id = 13, user = log, on_event = stale_on_event, scroll = list})
	div(p, Style{width = 60, height = 100})
	finish(ui)
}

// Button 11 and field 12 inside group 30, which has its own callback log.
@(private)
stale_group_build :: proc(ui: ^UI, e: ^edit.Edit, child, parent: ^Stale_Log) {
	root := begin(ui, 200, 200)
	group := div(root, Style{width = 200, height = 120, id = 30, user = parent, on_event = stale_on_event})
	button(group, 11, "go", Style{width = 50, height = 30, user = child, on_click = stale_on_click, on_event = stale_on_event})
	field(group, 12, e, Style{width = 100, height = 30, user = child, on_event = stale_on_event})
	finish(ui)
}

// Heap state is freed by the test, so any later read is caught by ASan.
@(private)
stale_heap_new :: proc($T: typeid, t: ^testing.T, heap: runtime.Allocator) -> ^T {
	p, err := new(T, heap)
	if !testing.expect_value(t, err, runtime.Allocator_Error.None) { testing.fail_now(t) }
	return p
}

@(private)
stale_center :: proc(ui: ^UI, id: u64) -> (x, y: f32) {
	r := ui.nodes[ui.indices[id]].bounds
	return r.x + r.w / 2, r.y + r.h / 2
}

@(test)
stale_events_inert_after_invalidate :: proc(t: ^testing.T) {
	ui := stale_ui(t)
	defer destroy(&ui)
	e, err := edit.init("ab")
	testing.expect_value(t, err, runtime.Allocator_Error.None)
	defer edit.destroy(&e)
	log := Stale_Log{ui = &ui}
	list: Scroll
	stale_build(&ui, &e, &log, &list)
	testing.expect(t, focus(&ui, 12), "focus field")
	invalidate(&ui)
	testing.expect(t, ui.stale && ui.dirty, "invalidate flags")
	bx, by := stale_center(&ui, 11)
	sx, sy := stale_center(&ui, 13)
	dispatch(&ui, Event{kind = .Down, x = bx, y = by})
	r := dispatch(&ui, Event{kind = .Up, x = bx, y = by})
	testing.expect_value(t, r, Result{})
	testing.expect_value(t, dispatch(&ui, Event{kind = .Text, codepoint = 'x'}), Result{})
	dispatch(&ui, Event{kind = .Key_Down, key = .Space})
	dispatch(&ui, Event{kind = .Key_Down, key = .Enter})
	testing.expect(t, list.limit > 0, "scroll limit")
	dispatch(&ui, Event{kind = .Scroll, x = sx, y = sy, dy = -1000})
	testing.expect_value(t, log.clicks, 0)
	testing.expect_value(t, log.events, 0)
	testing.expect_value(t, edit.value(&e), "ab")
	testing.expect_value(t, list.y, f32(0))
	testing.expect_value(t, ui.state.focused, u64(12))

	// Positive control: the same scroll event moves a fresh tree.
	stale_build(&ui, &e, &log, &list)
	sx, sy = stale_center(&ui, 13)
	dispatch(&ui, Event{kind = .Scroll, x = sx, y = sy, dy = -1000})
	testing.expect_value(t, list.y, list.limit)
	testing.expect(t, list.y > 0, "fresh scroll did not move")
}

@(test)
stale_on_event_invalidate_stops_propagation :: proc(t: ^testing.T) {
	ui := stale_ui(t)
	defer destroy(&ui)
	e, err := edit.init("ab")
	testing.expect_value(t, err, runtime.Allocator_Error.None)
	defer edit.destroy(&e)
	child := Stale_Log{ui = &ui, invalidate_event = true}
	parent := Stale_Log{ui = &ui}
	stale_group_build(&ui, &e, &child, &parent)
	testing.expect(t, focus(&ui, 12), "focus field")
	dispatch(&ui, Event{kind = .Text, codepoint = 'x'})
	testing.expect_value(t, child.events, 1)
	testing.expect_value(t, parent.events, 0)
	testing.expect_value(t, edit.value(&e), "ab")

	// Same for a key that would activate the button.
	child = Stale_Log{ui = &ui, invalidate_event = true}
	parent = Stale_Log{ui = &ui}
	stale_group_build(&ui, &e, &child, &parent)
	testing.expect(t, focus(&ui, 11), "focus button")
	dispatch(&ui, Event{kind = .Key_Down, key = .Enter})
	testing.expect_value(t, child.events, 1)
	testing.expect_value(t, child.clicks, 0)
	testing.expect_value(t, parent.events, 0)
}

@(test)
stale_click_invalidate_keeps_batch_inert :: proc(t: ^testing.T) {
	ui := stale_ui(t)
	defer destroy(&ui)
	e, err := edit.init("ab")
	testing.expect_value(t, err, runtime.Allocator_Error.None)
	defer edit.destroy(&e)
	log := Stale_Log{ui = &ui, invalidate_click = true}
	list: Scroll
	stale_build(&ui, &e, &log, &list)
	bx, by := stale_center(&ui, 11)
	dispatch(&ui, Event{kind = .Down, x = bx, y = by})
	dispatch(&ui, Event{kind = .Up, x = bx, y = by})
	testing.expect_value(t, log.clicks, 1)
	testing.expect(t, ui.stale, "click did not invalidate")
	events := log.events
	for _ in 0 ..< 3 { dispatch(&ui, Event{kind = .Key_Down, key = .Enter}) }
	dispatch(&ui, Event{kind = .Key_Down, key = .Space})
	dispatch(&ui, Event{kind = .Down, x = bx, y = by})
	dispatch(&ui, Event{kind = .Up, x = bx, y = by})
	testing.expect_value(t, log.clicks, 1)
	testing.expect_value(t, log.events, events)
}

@(test)
stale_invalidate_clears_press_and_hover :: proc(t: ^testing.T) {
	ui := stale_ui(t)
	defer destroy(&ui)
	e, err := edit.init("ab")
	testing.expect_value(t, err, runtime.Allocator_Error.None)
	defer edit.destroy(&e)
	log := Stale_Log{ui = &ui}
	list: Scroll
	stale_build(&ui, &e, &log, &list)
	bx, by := stale_center(&ui, 11)
	dispatch(&ui, Event{kind = .Move, x = bx, y = by})
	testing.expect_value(t, ui.state.hovered, u64(11))
	dispatch(&ui, Event{kind = .Down, x = bx, y = by})
	testing.expect_value(t, ui.state.pressed, u64(11))
	invalidate(&ui)
	testing.expect_value(t, ui.state.pressed, u64(0))
	testing.expect_value(t, ui.state.hovered, u64(0))
	r := dispatch(&ui, Event{kind = .Up, x = bx, y = by})
	testing.expect_value(t, r.clicked, u64(0))
	testing.expect_value(t, log.clicks, 0)
}

@(test)
stale_focus_kept_on_down_tab_cleared_by_escape_and_blur :: proc(t: ^testing.T) {
	ui := stale_ui(t)
	defer destroy(&ui)
	e, err := edit.init("ab")
	testing.expect_value(t, err, runtime.Allocator_Error.None)
	defer edit.destroy(&e)
	log := Stale_Log{ui = &ui}
	list: Scroll
	stale_build(&ui, &e, &log, &list)
	testing.expect(t, focus(&ui, 11), "focus button")
	invalidate(&ui)
	fx, fy := stale_center(&ui, 12)
	dispatch(&ui, Event{kind = .Down, x = fx, y = fy})
	testing.expect_value(t, ui.state.focused, u64(11))
	dispatch(&ui, Event{kind = .Key_Down, key = .Tab})
	testing.expect_value(t, ui.state.focused, u64(11))
	testing.expect(t, !focus(&ui, 12), "focus accepted while stale")
	testing.expect_value(t, ui.state.focused, u64(11))
	dispatch(&ui, Event{kind = .Key_Down, key = .Escape})
	testing.expect_value(t, ui.state.focused, u64(0))

	stale_build(&ui, &e, &log, &list)
	testing.expect(t, focus(&ui, 11), "refocus button")
	invalidate(&ui)
	dispatch(&ui, Event{kind = .Blur})
	testing.expect_value(t, ui.state, input.State{})
}

@(test)
stale_focus_rejected_and_zero_size_stays_stale :: proc(t: ^testing.T) {
	ui := stale_ui(t)
	defer destroy(&ui)
	e, err := edit.init("ab")
	testing.expect_value(t, err, runtime.Allocator_Error.None)
	defer edit.destroy(&e)
	log := Stale_Log{ui = &ui}
	list: Scroll
	stale_build(&ui, &e, &log, &list)
	testing.expect(t, focus(&ui, 11), "focus button")
	invalidate(&ui)
	testing.expect(t, !focus(&ui, 12), "focus accepted while stale")
	testing.expect(t, !focus(&ui, 0), "clear accepted while stale")
	testing.expect_value(t, ui.state.focused, u64(11))
	// Zero-size window: no begin, so the stale state must survive.
	ui.dirty = false
	bx, by := stale_center(&ui, 11)
	dispatch(&ui, Event{kind = .Down, x = bx, y = by})
	r := dispatch(&ui, Event{kind = .Up, x = bx, y = by})
	testing.expect_value(t, r, Result{})
	testing.expect(t, ui.stale, "zero-size dispatch cleared stale")
	testing.expect_value(t, log.clicks, 0)
}

// Free the stale tree's callback state, editor and scroll, then drive every input kind.
// No event may read the freed state. The variant invalidates inside on_click, so the
// state is freed only after that callback has returned.
@(private)
stale_heap_free_then_dispatch :: proc(t: ^testing.T, invalidate_in_callback: bool) {
	heap := runtime.heap_allocator()
	ui := stale_ui(t)
	defer destroy(&ui)
	log := stale_heap_new(Stale_Log, t, heap)
	list := stale_heap_new(Scroll, t, heap)
	e := stale_heap_new(edit.Edit, t, heap)
	ev, err := edit.init("ab", heap)
	testing.expect_value(t, err, runtime.Allocator_Error.None)
	e^ = ev
	log.ui = &ui
	stale_build(&ui, e, log, list)
	testing.expect(t, focus(&ui, 11), "focus button")
	bx, by := stale_center(&ui, 11)
	sx, sy := stale_center(&ui, 13)
	if invalidate_in_callback {
		log.invalidate_click = true
		dispatch(&ui, Event{kind = .Down, x = bx, y = by})
		dispatch(&ui, Event{kind = .Up, x = bx, y = by})
		testing.expect(t, ui.stale, "callback did not invalidate")
	} else {
		invalidate(&ui)
	}
	// Callback has returned; now release everything the stale tree borrowed.
	edit.destroy(e)
	free(e, heap)
	free(list, heap)
	free(log, heap)
	e, list, log = nil, nil, nil

	dispatch(&ui, Event{kind = .Text, codepoint = 'x'})
	dispatch(&ui, Event{kind = .Scroll, x = sx, y = sy, dy = -1000})
	dispatch(&ui, Event{kind = .Down, x = bx, y = by})
	dispatch(&ui, Event{kind = .Up, x = bx, y = by})
	dispatch(&ui, Event{kind = .Key_Down, key = .Tab})
	dispatch(&ui, Event{kind = .Key_Down, key = .Enter})
	dispatch(&ui, Event{kind = .Key_Down, key = .Escape})
	testing.expect(t, !focus(&ui, 12), "focus accepted while stale")
	testing.expect_value(t, ui.state.focused, u64(0))

	// Fresh state after a rebuild: all input works again.
	log2 := stale_heap_new(Stale_Log, t, heap)
	list2 := stale_heap_new(Scroll, t, heap)
	e2 := stale_heap_new(edit.Edit, t, heap)
	ev2, err2 := edit.init("ab", heap)
	testing.expect_value(t, err2, runtime.Allocator_Error.None)
	e2^ = ev2
	log2.ui = &ui
	stale_build(&ui, e2, log2, list2)
	testing.expect(t, !ui.stale, "rebuild kept stale")
	testing.expect(t, focus(&ui, 12), "focus rejected after rebuild")
	dispatch(&ui, Event{kind = .Text, codepoint = 'x'})
	testing.expect_value(t, edit.value(e2), "abx")
	bx, by = stale_center(&ui, 11)
	sx, sy = stale_center(&ui, 13)
	dispatch(&ui, Event{kind = .Scroll, x = sx, y = sy, dy = -1000})
	testing.expect(t, list2.limit > 0 && list2.y == list2.limit, "fresh scroll")
	dispatch(&ui, Event{kind = .Down, x = bx, y = by})
	dispatch(&ui, Event{kind = .Up, x = bx, y = by})
	testing.expect_value(t, log2.clicks, 1)
	edit.destroy(e2)
	free(e2, heap)
	free(list2, heap)
	free(log2, heap)
}

@(test)
stale_heap_state_freed_after_invalidate :: proc(t: ^testing.T) {
	stale_heap_free_then_dispatch(t, false)
}

@(test)
stale_heap_state_freed_after_callback_invalidate :: proc(t: ^testing.T) {
	stale_heap_free_then_dispatch(t, true)
}

@(test)
stale_next_begin_restores_dispatch_and_text_batches :: proc(t: ^testing.T) {
	ui := stale_ui(t)
	defer destroy(&ui)
	e, err := edit.init("ab")
	testing.expect_value(t, err, runtime.Allocator_Error.None)
	defer edit.destroy(&e)
	log := Stale_Log{ui = &ui}
	list: Scroll
	stale_build(&ui, &e, &log, &list)
	testing.expect(t, focus(&ui, 12), "focus field")
	invalidate(&ui)
	stale_build(&ui, &e, &log, &list)
	testing.expect(t, !ui.stale, "begin kept stale")
	testing.expect(t, focus(&ui, 12), "focus rejected after rebuild")
	// Typing never invalidates: every Text in one batch is delivered.
	for ch in "xyz" { dispatch(&ui, Event{kind = .Text, codepoint = ch}) }
	testing.expect(t, !ui.stale, "text invalidated")
	testing.expect_value(t, edit.value(&e), "abxyz")
	bx, by := stale_center(&ui, 11)
	dispatch(&ui, Event{kind = .Down, x = bx, y = by})
	dispatch(&ui, Event{kind = .Up, x = bx, y = by})
	testing.expect_value(t, log.clicks, 1)
}

@(test)
stale_paint_invalidate_stops_finish_and_next_frame_works :: proc(t: ^testing.T) {
	ui := stale_ui(t)
	defer destroy(&ui)
	log := Stale_Log{ui = &ui}
	root := begin(&ui, 200, 120)
	label(root, "borrowed", Style{width = 80, height = 20, paint = stale_paint_invalidate, user = &log})
	div(root, Style{width = 40, height = 30, paint = stale_paint_count, user = &log})
	out := finish(&ui)
	testing.expect_value(t, log.clicks, 1)
	testing.expect_value(t, log.events, 0)
	testing.expect_value(t, len(out), 0)
	testing.expect(t, ui.stale, "paint did not invalidate")

	// Rebuild with fresh borrowed data; normal paint and text resume.
	log = Stale_Log{ui = &ui}
	root = begin(&ui, 200, 120)
	label(root, "fresh", Style{width = 80, height = 20})
	div(root, Style{width = 40, height = 30, paint = stale_paint_count, user = &log})
	out = finish(&ui)
	testing.expect(t, !ui.stale, "next frame stayed stale")
	testing.expect_value(t, log.events, 1)
	testing.expect(t, len(out) > 0, "next frame emitted no text")
}
