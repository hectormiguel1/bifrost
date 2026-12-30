#+build !js
package bifrost

import "base:runtime"
import "core:testing"
import edit "edit"
import "input"

// Shared by root tests that need a fresh UI with its font loaded.
init_ui :: proc(t: ^testing.T) -> UI {
	ui: UI
	if !testing.expect(t, init(&ui), "UI init") { testing.fail_now(t) }
	return ui
}

@(private)
Aux_Log :: struct {
	ui:              ^UI,
	events, clicks:  int,
	blurs, keys:     int,
	last:            Event,
	invalidate_event: bool,
}

// Column: button 11 (y 0), field 12 (y 30), aux 21 (y 60), list 13 (y 90), plain 14 (y 130).
@(private)
Aux_View :: struct {
	ui:                        UI,
	e:                         edit.Edit,
	list:                      Scroll,
	btn, fld, opt, lst, other: Aux_Log,
}

@(private)
aux_on_event :: proc(user: rawptr, id: u64, ev: Event) -> bool {
	c := cast(^Aux_Log)user
	c.events += 1
	c.blurs += int(ev.kind == .Blur)
	c.keys += int(ev.kind == .Key_Down)
	c.last = ev
	if c.invalidate_event do invalidate(c.ui)
	return false
}

@(private)
aux_on_click :: proc(user: rawptr, id: u64) {
	(cast(^Aux_Log)user).clicks += 1
}

@(private)
aux_setup :: proc(t: ^testing.T, v: ^Aux_View) {
	if !testing.expect(t, init(&v.ui), "UI init") { testing.fail_now(t) }
	err: runtime.Allocator_Error
	v.e, err = edit.init("abc")
	testing.expect_value(t, err, runtime.Allocator_Error.None)
	for log in ([?]^Aux_Log{&v.btn, &v.fld, &v.opt, &v.lst, &v.other}) {
		log.ui = &v.ui
	}
}

@(private)
aux_teardown :: proc(v: ^Aux_View) {
	destroy(&v.ui)
	edit.destroy(&v.e)
}

@(private)
aux_build :: proc(v: ^Aux_View, aux_present := true, aux_disabled := false, button_disabled := false) {
	root := begin(&v.ui, 200, 200)
	button(root, 11, "go", Style{width = 50, height = 30, disabled = button_disabled, user = &v.btn, on_click = aux_on_click, on_event = aux_on_event})
	field(root, 12, &v.e, Style{width = 100, height = 30, user = &v.fld, on_event = aux_on_event})
	if aux_present {
		div(root, Style{width = 80, height = 30, id = 21, focusable = true, aux_buttons = true, disabled = aux_disabled, user = &v.opt, on_click = aux_on_click, on_event = aux_on_event})
	}
	p := div(root, Style{width = 80, height = 40, id = 13, user = &v.lst, on_event = aux_on_event, scroll = &v.list})
	div(p, Style{width = 60, height = 100})
	div(root, Style{width = 80, height = 30, id = 14, user = &v.other, on_event = aux_on_event})
	finish(&v.ui)
}

@(private)
aux_at :: proc(ui: ^UI, id: u64, kind: input.Kind, button: Button) -> Result {
	x, y := stale_center(ui, id)
	return dispatch(ui, Event{kind = kind, x = x, y = y, button = button})
}

@(test)
aux_drag_out_of_bounds_then_release :: proc(t: ^testing.T) {
	v: Aux_View
	aux_setup(t, &v)
	defer aux_teardown(&v)
	aux_build(&v)
	aux_at(&v.ui, 21, .Down, .Secondary)
	testing.expect_value(t, v.ui.state.aux, u64(21))
	testing.expect_value(t, v.ui.state.focused, u64(21))
	testing.expect_value(t, v.opt.events, 1)
	testing.expect_value(t, v.opt.last.button, Button.Secondary)

	dispatch(&v.ui, Event{kind = .Move, x = -500, y = 900})
	testing.expect_value(t, v.opt.events, 2)
	testing.expect_value(t, v.opt.last.kind, input.Kind.Move)
	testing.expect_value(t, v.opt.last.button, Button.Secondary)
	testing.expect_value(t, v.opt.last.x, f32(-500))

	dispatch(&v.ui, Event{kind = .Up, x = -500, y = 900, button = .Secondary})
	testing.expect_value(t, v.opt.events, 3)
	testing.expect_value(t, v.opt.last.kind, input.Kind.Up)
	testing.expect_value(t, v.opt.clicks, 0)
	testing.expect_value(t, v.ui.state.aux, u64(0))
}

@(test)
aux_mismatched_release_keeps_capture :: proc(t: ^testing.T) {
	v: Aux_View
	aux_setup(t, &v)
	defer aux_teardown(&v)
	aux_build(&v)
	aux_at(&v.ui, 21, .Down, .Secondary)
	aux_at(&v.ui, 21, .Up, .Middle)
	testing.expect_value(t, v.opt.events, 1)
	testing.expect_value(t, v.ui.state.aux, u64(21))
	aux_at(&v.ui, 21, .Up, .Secondary)
	testing.expect_value(t, v.opt.events, 2)
	testing.expect_value(t, v.opt.clicks, 0)
}

@(test)
aux_window_blur_mid_drag_sends_one_blur :: proc(t: ^testing.T) {
	v: Aux_View
	aux_setup(t, &v)
	defer aux_teardown(&v)
	aux_build(&v)
	aux_at(&v.ui, 21, .Down, .Secondary) // Captured and focused: both lost by one Blur.
	dispatch(&v.ui, Event{kind = .Blur})
	testing.expect_value(t, v.opt.blurs, 1)
	testing.expect_value(t, v.opt.events, 2)
	testing.expect_value(t, v.ui.state, input.State{})
	dispatch(&v.ui, Event{kind = .Up, button = .Secondary})
	testing.expect_value(t, v.opt.events, 2)
	testing.expect_value(t, v.btn.events, 0)
	testing.expect_value(t, v.opt.clicks, 0)
}

@(test)
aux_tab_blurs_once_and_capture_continues :: proc(t: ^testing.T) {
	v: Aux_View
	aux_setup(t, &v)
	defer aux_teardown(&v)
	aux_build(&v)
	aux_at(&v.ui, 21, .Down, .Secondary)
	dispatch(&v.ui, Event{kind = .Key_Down, key = .Tab})
	testing.expect_value(t, v.ui.state.focused, u64(11))
	testing.expect_value(t, v.opt.blurs, 1)
	testing.expect_value(t, v.ui.state.aux, u64(21))
	aux_at(&v.ui, 21, .Up, .Secondary)
	testing.expect_value(t, v.opt.blurs, 1)
	testing.expect_value(t, v.opt.last.kind, input.Kind.Up)
}

@(test)
aux_shift_changes_between_moves :: proc(t: ^testing.T) {
	v: Aux_View
	aux_setup(t, &v)
	defer aux_teardown(&v)
	aux_build(&v)
	aux_at(&v.ui, 21, .Down, .Secondary)
	dispatch(&v.ui, Event{kind = .Move, x = 1, y = 1, shift = true})
	testing.expect_value(t, v.opt.last.shift, true)
	testing.expect_value(t, v.opt.last.button, Button.Secondary)
	dispatch(&v.ui, Event{kind = .Move, x = 2, y = 2})
	testing.expect_value(t, v.opt.last.shift, false)
	testing.expect_value(t, v.opt.last.button, Button.Secondary)
	testing.expect_value(t, v.opt.events, 3)
}

@(test)
aux_repeated_w_keys_do_not_activate :: proc(t: ^testing.T) {
	v: Aux_View
	aux_setup(t, &v)
	defer aux_teardown(&v)
	aux_build(&v)
	testing.expect(t, focus(&v.ui, 21), "focus aux")
	for _ in 0 ..< 2 {
		dispatch(&v.ui, Event{kind = .Key_Down, key = .W})
	}
	dispatch(&v.ui, Event{kind = .Key_Up, key = .W})
	testing.expect_value(t, v.opt.clicks, 0)
	testing.expect_value(t, v.opt.keys, 2)
	testing.expect_value(t, v.opt.last.key, input.Key.W)
	testing.expect_value(t, v.ui.state.focused, u64(21))
}

@(test)
aux_second_button_while_captured_is_ignored :: proc(t: ^testing.T) {
	v: Aux_View
	aux_setup(t, &v)
	defer aux_teardown(&v)
	aux_build(&v)
	aux_at(&v.ui, 21, .Down, .Secondary)
	aux_at(&v.ui, 12, .Down, .Middle)
	aux_at(&v.ui, 12, .Up, .Middle)
	testing.expect_value(t, v.fld.events, 0)
	testing.expect_value(t, v.ui.state.focused, u64(21))
	testing.expect_value(t, v.ui.state.aux, u64(21))
	testing.expect_value(t, v.ui.state.button, Button.Secondary)
	testing.expect_value(t, v.opt.events, 1)
}

@(test)
aux_primary_click_while_captured_activates_nothing :: proc(t: ^testing.T) {
	v: Aux_View
	aux_setup(t, &v)
	defer aux_teardown(&v)
	aux_build(&v)
	aux_at(&v.ui, 21, .Down, .Secondary)
	aux_at(&v.ui, 11, .Down, .Primary)
	aux_at(&v.ui, 11, .Up, .Primary)
	testing.expect_value(t, v.btn.clicks, 0)
	testing.expect_value(t, v.btn.events, 0)
	testing.expect_value(t, v.ui.state.focused, u64(21))
	testing.expect_value(t, v.ui.state.aux, u64(21))
	aux_at(&v.ui, 21, .Up, .Secondary)
	testing.expect_value(t, v.opt.events, 2)
	testing.expect_value(t, v.opt.clicks, 0)
}

@(test)
aux_non_opted_targets_ignore_secondary_and_middle :: proc(t: ^testing.T) {
	v: Aux_View
	aux_setup(t, &v)
	defer aux_teardown(&v)
	aux_build(&v)
	v.e.cursor, v.e.anchor = 1, 1
	for id in ([?]u64{11, 12, 13, 14}) {
		for b in ([?]Button{.Secondary, .Middle}) {
			aux_at(&v.ui, id, .Down, b)
			aux_at(&v.ui, id, .Up, b)
		}
	}
	dispatch(&v.ui, Event{kind = .Key_Down, key = .Enter})
	dispatch(&v.ui, Event{kind = .Key_Down, key = .Space})
	for log in ([?]^Aux_Log{&v.btn, &v.fld, &v.lst, &v.other}) {
		testing.expect_value(t, log.events, 0)
		testing.expect_value(t, log.clicks, 0)
	}
	testing.expect_value(t, v.ui.state.focused, u64(0))
	testing.expect_value(t, v.ui.state.pressed, u64(0))
	testing.expect_value(t, v.ui.state.aux, u64(0))
	testing.expect_value(t, v.list.y, f32(0))
	testing.expect_value(t, v.e.cursor, 1)
	testing.expect_value(t, v.e.anchor, 1)
	testing.expect_value(t, edit.value(&v.e), "abc")
}

@(test)
aux_disabled_opted_element_takes_no_input :: proc(t: ^testing.T) {
	v: Aux_View
	aux_setup(t, &v)
	defer aux_teardown(&v)
	aux_build(&v, aux_disabled = true)
	aux_at(&v.ui, 14, .Down, .Secondary) // Disabled 21 is not on screen for hits; nothing captures.
	aux_at(&v.ui, 21, .Down, .Secondary)
	aux_at(&v.ui, 21, .Up, .Secondary)
	testing.expect_value(t, v.opt.events, 0)
	testing.expect_value(t, v.ui.state.aux, u64(0))
	testing.expect_value(t, v.ui.state.focused, u64(0))
}

@(test)
aux_rebuild_mid_drag_sends_no_blur :: proc(t: ^testing.T) {
	for variant in 0 ..< 2 {
		v: Aux_View
		aux_setup(t, &v)
		defer aux_teardown(&v)
		aux_build(&v)
		aux_at(&v.ui, 21, .Down, .Secondary)
		x, y := stale_center(&v.ui, 21)
		if variant == 0 {
			aux_build(&v, aux_present = false)
		} else {
			aux_build(&v, aux_disabled = true)
		}
		testing.expect_value(t, v.ui.state.aux, u64(0))
		testing.expect_value(t, v.ui.state.focused, u64(0))
		dispatch(&v.ui, Event{kind = .Up, x = x, y = y, button = .Secondary})
		testing.expect_value(t, v.opt.events, 1)
		testing.expect_value(t, v.opt.blurs, 0)
		testing.expect_value(t, v.opt.clicks, 0)
	}
}

@(test)
aux_invalidate_mid_drag_stops_callbacks :: proc(t: ^testing.T) {
	v: Aux_View
	aux_setup(t, &v)
	defer aux_teardown(&v)
	aux_build(&v)
	aux_at(&v.ui, 21, .Down, .Secondary)
	invalidate(&v.ui)
	testing.expect_value(t, v.ui.state.aux, u64(0))
	dispatch(&v.ui, Event{kind = .Move, x = 1, y = 1, button = .Secondary})
	aux_at(&v.ui, 21, .Up, .Secondary)
	testing.expect_value(t, v.opt.events, 1)
	testing.expect_value(t, v.opt.clicks, 0)
}

@(test)
aux_invalidate_in_callback_stops_batch :: proc(t: ^testing.T) {
	v: Aux_View
	aux_setup(t, &v)
	defer aux_teardown(&v)
	aux_build(&v)
	v.opt.invalidate_event = true
	aux_at(&v.ui, 21, .Down, .Secondary)
	testing.expect(t, v.ui.stale, "callback did not invalidate")
	aux_at(&v.ui, 21, .Move, .Secondary)
	aux_at(&v.ui, 21, .Up, .Secondary)
	testing.expect_value(t, v.opt.events, 1)
	testing.expect_value(t, v.opt.clicks, 0)
}

@(test)
aux_escape_focused_reaches_handler_once_then_blurs :: proc(t: ^testing.T) {
	v: Aux_View
	aux_setup(t, &v)
	defer aux_teardown(&v)
	aux_build(&v)
	aux_at(&v.ui, 21, .Down, .Secondary)
	dispatch(&v.ui, Event{kind = .Key_Down, key = .Escape})
	testing.expect_value(t, v.opt.keys, 1)
	testing.expect_value(t, v.opt.blurs, 1)
	testing.expect_value(t, v.opt.last.kind, input.Kind.Blur)
	testing.expect_value(t, v.ui.state.aux, u64(0))
	testing.expect_value(t, v.ui.state.focused, u64(0))
	testing.expect(t, !v.ui.stale, "focused Escape must not invalidate")
}

@(test)
aux_escape_without_focus_defers_clicks_to_rebuild :: proc(t: ^testing.T) {
	v: Aux_View
	aux_setup(t, &v)
	defer aux_teardown(&v)
	aux_build(&v)
	testing.expect(t, focus(&v.ui, 11), "focus button")
	dispatch(&v.ui, Event{kind = .Blur})
	testing.expect_value(t, v.ui.state.focused, u64(0))
	dispatch(&v.ui, Event{kind = .Key_Down, key = .Escape})
	testing.expect(t, v.ui.stale, "Escape with no focus did not invalidate")
	aux_at(&v.ui, 11, .Down, .Primary)
	aux_at(&v.ui, 11, .Up, .Primary)
	testing.expect_value(t, v.btn.clicks, 0)
	aux_build(&v)
	aux_at(&v.ui, 11, .Down, .Primary)
	aux_at(&v.ui, 11, .Up, .Primary)
	testing.expect_value(t, v.btn.clicks, 1)
}

// Focus is lost by reconcile when the button is disabled; the enabled view then clicks.
@(test)
aux_disabled_button_lost_focus_escape_then_rebuild :: proc(t: ^testing.T) {
	v: Aux_View
	aux_setup(t, &v)
	defer aux_teardown(&v)
	aux_build(&v)
	testing.expect(t, focus(&v.ui, 11), "focus button")
	aux_build(&v, button_disabled = true)
	testing.expect_value(t, v.ui.state.focused, u64(0))
	dispatch(&v.ui, Event{kind = .Key_Down, key = .Escape})
	testing.expect(t, v.ui.stale, "Escape with no focus did not invalidate")
	aux_at(&v.ui, 11, .Down, .Primary)
	aux_at(&v.ui, 11, .Up, .Primary)
	testing.expect_value(t, v.btn.clicks, 0)
	aux_build(&v)
	aux_at(&v.ui, 11, .Down, .Primary)
	aux_at(&v.ui, 11, .Up, .Primary)
	testing.expect_value(t, v.btn.clicks, 1)
}

// After invalidate the owner has dropped its held key and drag. The stale tree swallows
// the late Key_Up and pointer Up, and focus stays where it was.
@(test)
invalidate_swallows_held_key_and_release_focus_stays :: proc(t: ^testing.T) {
	v: Aux_View
	aux_setup(t, &v)
	defer aux_teardown(&v)
	aux_build(&v)
	testing.expect(t, focus(&v.ui, 21), "focus opt")
	dispatch(&v.ui, Event{kind = .Key_Down, key = .Left})
	testing.expect_value(t, v.opt.keys, 1)
	aux_at(&v.ui, 21, .Down, .Primary)
	testing.expect_value(t, v.ui.state.pressed, u64(21))
	events := v.opt.events
	invalidate(&v.ui)
	testing.expect_value(t, v.ui.state.focused, u64(21))
	dispatch(&v.ui, Event{kind = .Key_Up, key = .Left})
	r := aux_at(&v.ui, 21, .Up, .Primary)
	testing.expect_value(t, r, Result{})
	testing.expect_value(t, v.opt.events, events)
	testing.expect_value(t, v.opt.clicks, 0)
	testing.expect_value(t, v.ui.state.focused, u64(21))
	testing.expect_value(t, v.ui.state.pressed, u64(0))
}

// Uncaptured Move with a non-primary button continues the primary drag and reaches its target.
@(test)
primary_drag_survives_non_primary_move_buttons :: proc(t: ^testing.T) {
	for b in ([?]Button{.Secondary, .Middle}) {
		v: Aux_View
		aux_setup(t, &v)
		defer aux_teardown(&v)
		aux_build(&v)
		aux_at(&v.ui, 11, .Down, .Primary)
		testing.expect_value(t, v.ui.state.pressed, u64(11))
		aux_at(&v.ui, 14, .Move, b)
		testing.expect_value(t, v.btn.events, 2)
		testing.expect_value(t, v.btn.last.kind, input.Kind.Move)
		testing.expect_value(t, v.btn.last.button, b)
		testing.expect_value(t, v.other.events, 0)
		testing.expect_value(t, v.ui.state.pressed, u64(11))
		testing.expect_value(t, v.ui.state.aux, u64(0))
		aux_at(&v.ui, 11, .Up, .Primary)
		testing.expect_value(t, v.btn.clicks, 1)
		testing.expect_value(t, v.ui.state.pressed, u64(0))
	}
}

// Non-primary presses and releases during a primary press are ignored; the primary release still clicks.
@(test)
non_primary_press_during_primary_press_is_ignored :: proc(t: ^testing.T) {
	v: Aux_View
	aux_setup(t, &v)
	defer aux_teardown(&v)
	aux_build(&v)
	aux_at(&v.ui, 11, .Down, .Primary)
	aux_at(&v.ui, 11, .Down, .Secondary)
	aux_at(&v.ui, 11, .Up, .Secondary)
	aux_at(&v.ui, 21, .Down, .Middle)
	aux_at(&v.ui, 21, .Up, .Middle)
	testing.expect_value(t, v.ui.state.aux, u64(0))
	testing.expect_value(t, v.ui.state.focused, u64(11))
	testing.expect_value(t, v.ui.state.pressed, u64(11))
	testing.expect_value(t, v.opt.events, 0)
	testing.expect_value(t, v.btn.events, 1)
	testing.expect_value(t, v.btn.clicks, 0)
	aux_at(&v.ui, 11, .Up, .Primary)
	testing.expect_value(t, v.btn.events, 2)
	testing.expect_value(t, v.btn.clicks, 1)
}

// Wheel scrolls the list with any button, and also while another element holds an aux capture.
@(test)
wheel_scrolls_list_with_any_button_and_during_capture :: proc(t: ^testing.T) {
	v: Aux_View
	aux_setup(t, &v)
	defer aux_teardown(&v)
	aux_build(&v)
	x, y := stale_center(&v.ui, 13)
	for b in ([?]Button{.Primary, .Secondary, .Middle}) {
		v.list.y = 0
		lst := v.lst.events
		dispatch(&v.ui, Event{kind = .Scroll, x = x, y = y, dy = -1, button = b})
		testing.expect_value(t, v.list.y, f32(36))
		testing.expect_value(t, v.lst.events, lst + 1)
		testing.expect_value(t, v.lst.last.kind, input.Kind.Scroll)
	}
	aux_at(&v.ui, 21, .Down, .Secondary)
	testing.expect_value(t, v.ui.state.aux, u64(21))
	for b in ([?]Button{.Primary, .Middle}) {
		v.list.y = 0
		lst := v.lst.events
		dispatch(&v.ui, Event{kind = .Scroll, x = x, y = y, dy = -1, button = b})
		testing.expect_value(t, v.list.y, f32(36))
		testing.expect_value(t, v.lst.events, lst + 1)
	}
	testing.expect_value(t, v.ui.state.aux, u64(21))
	testing.expect_value(t, v.opt.events, 1)
	aux_at(&v.ui, 21, .Up, .Secondary)
	testing.expect_value(t, v.opt.events, 2)
	testing.expect_value(t, v.opt.clicks, 0)
	testing.expect_value(t, v.ui.state.aux, u64(0))
}

// Negative control: focused Escape and window Blur leave later clicks live.
@(test)
aux_focused_escape_and_blur_keep_later_clicks :: proc(t: ^testing.T) {
	v: Aux_View
	aux_setup(t, &v)
	defer aux_teardown(&v)
	aux_build(&v)
	testing.expect(t, focus(&v.ui, 11), "focus button")
	dispatch(&v.ui, Event{kind = .Key_Down, key = .Escape})
	testing.expect(t, !v.ui.stale, "focused Escape invalidated")
	aux_at(&v.ui, 11, .Down, .Primary)
	aux_at(&v.ui, 11, .Up, .Primary)
	testing.expect_value(t, v.btn.clicks, 1)

	testing.expect(t, focus(&v.ui, 11), "focus button again")
	dispatch(&v.ui, Event{kind = .Blur})
	testing.expect(t, !v.ui.stale, "Blur invalidated")
	aux_at(&v.ui, 11, .Down, .Primary)
	aux_at(&v.ui, 11, .Up, .Primary)
	testing.expect_value(t, v.btn.clicks, 2)
}

@(test)
aux_capture_uses_nearest_eligible_ancestor :: proc(t: ^testing.T) {
	ui := init_ui(t)
	defer destroy(&ui)
	outer, inner, child := Aux_Log{}, Aux_Log{}, Aux_Log{}
	root := begin(&ui, 200, 160, {align = .Stretch})
	area := div(root, {id = 1, aux_buttons = true, on_event = aux_on_event, user = &outer, align = .Stretch})
	region := div(area, {id = 2, aux_buttons = true, on_event = aux_on_event, user = &inner, align = .Stretch})
	button(region, 3, "plain", {height = 30, on_click = aux_on_click, user = &child})
	div(region, {id = 4, height = 30, aux_buttons = true, on_event = aux_on_event, user = &child})
	button(region, 5, "off", {height = 30, disabled = true})
	finish(&ui)

	press := Event{kind = .Down, x = 10, y = 10, button = .Secondary}
	testing.expect_value(t, dispatch(&ui, press).target, u64(2))
	testing.expect_value(t, ui.state.hovered, u64(3))
	dispatch(&ui, {kind = .Up, x = 210, y = 180, button = .Secondary})
	testing.expect_value(t, inner.events, 2)
	testing.expect_value(t, inner.last.kind, input.Kind.Up)
	testing.expect_value(t, outer.events, 0)
	testing.expect_value(t, child.clicks, 0)

	dispatch(&ui, {kind = .Down, x = 10, y = 10})
	testing.expect_value(t, dispatch(&ui, press).target, u64(0))
	testing.expect_value(t, ui.state.aux, u64(0))
	dispatch(&ui, {kind = .Up, x = 10, y = 10})
	testing.expect_value(t, child.clicks, 1)
	press.y = 40
	testing.expect_value(t, dispatch(&ui, press).target, u64(4))
	dispatch(&ui, {kind = .Up, x = 10, y = 40, button = .Secondary})
	press.y = 70
	testing.expect_value(t, dispatch(&ui, press).target, u64(0))
}
