#+build !js
package interaction

import "core:testing"

@(private = "file")
Interaction_Model :: struct {
	drag: Drag(int),
	starts: int,
	finishes: int,
}

// The public helpers receive UI explicitly; callbacks retain it through this wrapper.
@(private = "file")
Interaction_Callback :: struct {
	ui: ^UI,
	model: ^Interaction_Model,
}

@(private = "file")
interaction_event_with_ui :: proc(user: rawptr, id: u64, event: Event) -> bool {
	c := cast(^Interaction_Callback)user
	m := c.model
	if event.kind == .Down && drag_start(&m.drag, c.ui, id, 7) { m.starts += 1 }
	if event.kind == .Up && drag_finish(&m.drag, c.ui) { m.finishes += 1 }
	return false
}

@(test)
drag_uses_capture_clip_and_typed_acceptance :: proc(t: ^testing.T) {
	ui := init_ui(t)
	defer destroy(&ui)
	m: Interaction_Model
	callback := Interaction_Callback{&ui, &m}
	root := begin(&ui, 100, 40, {direction = .Row})
	button(root, 1, "source", {width = 30, height = 30, user = &callback, on_event = interaction_event_with_ui})
	clip := div(root, {width = 20, height = 30, clip = true})
	div(clip, {id = 2, width = 40, height = 30})
	finish(&ui)
	testing.expect_value(t, hit_test(&ui, 45, 10), u64(2))
	testing.expect_value(t, hit_test(&ui, 55, 10), u64(0))
	testing.expect(t, drag_start(&m.drag, &ui, 1, 7) == false, "drag started without capture")
	dispatch(&ui, {kind = .Down, x = 10, y = 10})
	testing.expect(t, m.drag.active && m.starts == 1, "source did not start drag on press")
	dispatch(&ui, {kind = .Move, x = 55, y = 10})
	dispatch(&ui, {kind = .Up, x = 55, y = 10})
	testing.expect_value(t, released_from(&ui), u64(0))
	testing.expect(t, !m.drag.dropped && m.finishes == 0, "clipped target accepted drop")

	// A fresh tree places an enabled receiver at the release point.
	root = begin(&ui, 100, 40, {direction = .Row})
	button(root, 1, "source", {width = 30, height = 30, user = &callback, on_event = interaction_event_with_ui})
	div(root, {id = 2, width = 40, height = 30})
	finish(&ui)
	dispatch(&ui, {kind = .Down, x = 10, y = 10})
	dispatch(&ui, {kind = .Move, x = 45, y = 10})
	dispatch(&ui, {kind = .Up, x = 45, y = 10})
	testing.expect(t, m.drag.dropped && m.finishes == 1, "captured release did not complete drop")
	value, accepted := drag_take(&m.drag, 3)
	testing.expect(t, !accepted, "unrelated ID accepted payload")
	value, accepted = drag_take(&m.drag, 2)
	testing.expect(t, accepted && value == 7, "typed receiver did not accept payload")
	_, accepted = drag_take(&m.drag, 2)
	testing.expect(t, !accepted, "payload accepted twice")
}

@(test)
focus_navigation_stays_in_scope_and_moves_by_geometry :: proc(t: ^testing.T) {
	ui := init_ui(t)
	defer destroy(&ui)
	root := begin(&ui, 120, 80, {direction = .Row})
	scope := div(root, {id = 10, width = 80, height = 60, direction = .Row})
	button(scope, 11, "a", {width = 20, height = 20})
	button(scope, 12, "b", {width = 20, height = 20})
	button(root, 20, "outside", {width = 20, height = 20})
	finish(&ui)
	testing.expect_value(t, focus_next(&ui, 10), u64(11))
	testing.expect_value(t, focus_next(&ui, 10), u64(12))
	testing.expect_value(t, focus_next(&ui, 10), u64(11))
	testing.expect_value(t, focus_direction(&ui, 10, .Right), u64(12))
	testing.expect_value(t, focus_direction(&ui, 10, .Left), u64(11))
	testing.expect_value(t, focus_next(&ui, 99), u64(0))
}
