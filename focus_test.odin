#+build !js
package bifrost

import "core:testing"
import edit "edit"

@(private)
focus_ui :: proc(t: ^testing.T) -> UI {
	ui: UI
	if !testing.expect(t, init(&ui), "UI init") { testing.fail_now(t) }
	return ui
}

@(test)
focus_validation_and_clear :: proc(t: ^testing.T) {
	ui := focus_ui(t)
	defer destroy(&ui)
	root := begin(&ui, 100, 40)
	button(root, 10, "focus", {width = 40, height = 20})
	label(root, "plain", {id = 11, width = 40, height = 20})
	button(root, 12, "disabled", {width = 40, height = 20, disabled = true})
	testing.expect(t, !focus(&ui, 10), "focus while building")
	finish(&ui)
	testing.expect(t, !focus(nil, 10), "nil UI focus")
	testing.expect(t, !focus(&ui, 99), "missing id focused")
	testing.expect(t, !focus(&ui, 11), "nonfocusable id focused")
	testing.expect(t, !focus(&ui, 12), "disabled id focused")
	ui.dirty = false
	testing.expect(t, focus(&ui, 10), "valid focus rejected")
	testing.expect_value(t, ui.state.focused, u64(10))
	testing.expect(t, ui.dirty, "focus change not notified")
	ui.dirty = false
	testing.expect(t, focus(&ui, 10), "repeat focus rejected")
	testing.expect(t, !ui.dirty, "unchanged focus notified")
	testing.expect(t, focus(&ui, 0), "focus clear rejected")
	testing.expect_value(t, ui.state.focused, u64(0))
	testing.expect(t, ui.dirty, "clear not notified")
}

@(test)
tab_reveals_list_before_rebuild :: proc(t: ^testing.T) {
	ui := focus_ui(t)
	defer destroy(&ui)
	list: Scroll
	root := begin(&ui, 100, 30)
	parent := div(root, {width = 90, height = 30, id = 1, clip = true, scroll = &list})
	for id in 10 ..= 15 { button(parent, u64(id), "item", {width = 80, height = 10, padding = {top = 1, bottom = 1}}) }
	finish(&ui)
	for _ in 0 ..< 6 { dispatch(&ui, Event{kind = .Key_Down, key = .Tab}) }
	testing.expect_value(t, ui.state.focused, u64(15))
	testing.expect_value(t, list.y, f32(30))
	testing.expect_value(t, len(ui.order), len(ui.nodes))
	testing.expect_value(t, len(ui.targets), len(ui.indices))
	index := ui.indices[u64(15)]
	target := ui.nodes[index].bounds
	testing.expect(t, target.y >= 0 && target.y + target.h <= 30, "tab target outside list")
	// Shift+Tab uses updated list geometry without waiting for another frame.
	dispatch(&ui, Event{kind = .Key_Down, key = .Tab, shift = true})
	testing.expect_value(t, ui.state.focused, u64(14))
	index = ui.indices[u64(14)]
	testing.expect(t, ui.nodes[index].bounds.y >= 0 && ui.nodes[index].bounds.y + ui.nodes[index].bounds.h <= 30, "reverse tab target outside list")
	dispatch(&ui, Event{kind = .Down, x = 10, y = 25})
	dispatch(&ui, Event{kind = .Up, x = 10, y = 25})
	testing.expect_value(t, ui.state.focused, u64(15))
}

@(test)
programmatic_focus_reveals_nested_scrolls :: proc(t: ^testing.T) {
	ui := focus_ui(t)
	defer destroy(&ui)
	outer, inner: Scroll
	root := begin(&ui, 100, 40)
	p := div(root, {width = 90, height = 40, id = 1, clip = true, scroll = &outer})
	div(p, {width = 80, height = 50})
	q := div(p, {width = 80, height = 30, id = 2, clip = true, scroll = &inner})
	for id in 100 ..= 104 { button(q, u64(id), "item", {width = 70, height = 10, padding = {top = 1, bottom = 1}}) }
	finish(&ui)
	testing.expect(t, outer.limit > 0 && inner.limit > 0, "scroll limits")
	ui.dirty = false
	testing.expect(t, focus(&ui, 104), "programmatic focus rejected")
	testing.expect(t, ui.dirty, "scroll reveal not notified")
	testing.expect_value(t, inner.y, inner.limit)
	testing.expect_value(t, outer.y, outer.limit)
	index := ui.indices[u64(104)]
	target := ui.nodes[index].bounds
	clip := ui.items[index].clip
	testing.expect(t, target.y >= clip.y && target.y + target.h <= clip.y + clip.h, "nested target clipped")
	// Switching focus reuses the updated scroll positions.
	testing.expect(t, focus(&ui, 103), "visible programmatic focus rejected")
	testing.expect_value(t, ui.state.focused, u64(103))
}

@(test)
root_scroll_focus_replaces_old_hit_targets :: proc(t: ^testing.T) {
	ui := focus_ui(t)
	defer destroy(&ui)
	scroll: Scroll
	root := begin(&ui, 100, 30, {id = 1, scroll = &scroll})
	for id in 2 ..= 5 {
		div(root, {id = u64(id), width = 50, height = 20, focusable = true})
	}
	finish(&ui)
	for _ in 0 ..< 2 {
		testing.expect(t, focus(&ui, 5))
		testing.expect_value(t, scroll.y, f32(50))
		testing.expect_value(t, ui.nodes[4].bounds.y, f32(10))
		testing.expect_value(t, dispatch(&ui, {kind = .Move, x = 10, y = 15}).target, u64(5))
		testing.expect(t, focus(&ui, 2))
		testing.expect_value(t, scroll.y, f32(0))
		testing.expect_value(t, ui.nodes[1].bounds.y, f32(0))
		testing.expect_value(t, len(ui.targets), 5)
	}
}

@(private)
Escape_Log :: struct {
	ui:         ^UI,
	events:     int,
	stop:       bool,
	invalidate: bool,
}

@(private)
escape_on_event :: proc(user: rawptr, id: u64, ev: Event) -> bool {
	c := cast(^Escape_Log)user
	if ev.kind == .Key_Down && ev.key == .Escape do c.events += 1
	if c.invalidate do invalidate(c.ui)
	return c.stop
}

// Group 30 wraps field 12. Escape must reach the field first, then the group.
@(private)
escape_build :: proc(ui: ^UI, e: ^edit.Edit, parent, child: ^Escape_Log) {
	root := begin(ui, 200, 200)
	group := div(root, Style{width = 200, height = 120, id = 30, user = parent, on_event = escape_on_event})
	field(group, 12, e, Style{width = 100, height = 30, user = child, on_event = escape_on_event})
	finish(ui)
}

@(test)
escape_reaches_focused_handler_once_then_bubbles :: proc(t: ^testing.T) {
	ui := focus_ui(t)
	defer destroy(&ui)
	e, _ := edit.init("ab")
	defer edit.destroy(&e)
	parent := Escape_Log{ui = &ui}
	child := Escape_Log{ui = &ui}
	escape_build(&ui, &e, &parent, &child)
	testing.expect(t, focus(&ui, 12), "focus field")
	r := dispatch(&ui, Event{kind = .Key_Down, key = .Escape})
	testing.expect_value(t, r, Result{})
	testing.expect_value(t, child.events, 1)
	testing.expect_value(t, parent.events, 1)
	testing.expect_value(t, ui.state.focused, u64(0))
	testing.expect_value(t, edit.value(&e), "ab")

	// Returning true stops bubbling.
	parent = Escape_Log{ui = &ui}
	child = Escape_Log{ui = &ui, stop = true}
	escape_build(&ui, &e, &parent, &child)
	testing.expect(t, focus(&ui, 12), "refocus field")
	dispatch(&ui, Event{kind = .Key_Down, key = .Escape})
	testing.expect_value(t, child.events, 1)
	testing.expect_value(t, parent.events, 0)

	// Invalidate inside the handler stops bubbling and later Escapes are inert.
	parent = Escape_Log{ui = &ui}
	child = Escape_Log{ui = &ui, invalidate = true}
	escape_build(&ui, &e, &parent, &child)
	testing.expect(t, focus(&ui, 12), "refocus field")
	dispatch(&ui, Event{kind = .Key_Down, key = .Escape})
	testing.expect_value(t, child.events, 1)
	testing.expect_value(t, parent.events, 0)
	testing.expect(t, ui.stale, "handler did not invalidate")
	dispatch(&ui, Event{kind = .Key_Down, key = .Escape})
	testing.expect_value(t, child.events, 1)
}

@(test)
escape_without_focus_routes_nothing :: proc(t: ^testing.T) {
	ui := focus_ui(t)
	defer destroy(&ui)
	e, _ := edit.init("ab")
	defer edit.destroy(&e)
	parent := Escape_Log{ui = &ui}
	child := Escape_Log{ui = &ui}
	escape_build(&ui, &e, &parent, &child)
	testing.expect(t, focus(&ui, 0), "clear focus")
	r := dispatch(&ui, Event{kind = .Key_Down, key = .Escape})
	testing.expect_value(t, r, Result{})
	testing.expect_value(t, child.events, 0)
	testing.expect_value(t, parent.events, 0)
}
