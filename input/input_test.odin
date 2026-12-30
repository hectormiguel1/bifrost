#+build !js
package input

import "core:mem"
import "core:testing"
import "../layout"

// Fixture: 1 focusable, 2 focusable, 3 focusable+disabled, 4 not focusable.
// Centers: 1=(5,5) 2=(25,5) 3=(5,25) 4=(45,5). Empty space: (100,100).
mk :: proc(id: u64, x, y: f32, focusable := false, disabled := false) -> Target {
	return {id = id, bounds = {x, y, 10, 10}, clip = {0, 0, 1000, 1000}, focusable = focusable, disabled = disabled}
}

fixture :: proc() -> [4]Target {
	return {
		mk(1, 0, 0, true),
		mk(2, 20, 0, true),
		mk(3, 0, 20, true, true),
		mk(4, 40, 0),
	}
}

ev :: proc(kind: Kind, x, y: f32) -> Event {
	return {kind = kind, x = x, y = y}
}

key :: proc(k: Key, shift := false) -> Event {
	return {kind = .Key_Down, key = k, shift = shift}
}

@(test)
hit_bounds_are_half_open :: proc(t: ^testing.T) {
	ts := [?]Target{mk(1, 0, 0, true)}
	testing.expect_value(t, hit(ts[:], 0, 0), u64(1))
	testing.expect_value(t, hit(ts[:], 9.99, 9.99), u64(1))
	testing.expect_value(t, hit(ts[:], 10, 5), u64(0))
	testing.expect_value(t, hit(ts[:], 5, 10), u64(0))
	testing.expect_value(t, hit(ts[:], -0.01, 5), u64(0))
	testing.expect_value(t, hit(ts[:], 5, -0.01), u64(0))
	testing.expect_value(t, hit([]Target{}, 5, 5), u64(0))
}

@(test)
hit_reverse_paint_order :: proc(t: ^testing.T) {
	ts := [?]Target{mk(1, 0, 0, true), mk(5, 0, 0, true)}
	testing.expect_value(t, hit(ts[:], 5, 5), u64(5))
}

@(test)
hit_disabled_blocks_lower_siblings :: proc(t: ^testing.T) {
	// Disabled on top swallows the click.
	ts := [?]Target{mk(1, 0, 0, true), mk(6, 0, 0, true, true)}
	testing.expect_value(t, hit(ts[:], 5, 5), u64(0))
	// Disabled underneath does not block the enabled one above.
	ts2 := [?]Target{mk(6, 0, 0, true, true), mk(1, 0, 0, true)}
	testing.expect_value(t, hit(ts2[:], 5, 5), u64(1))
}

@(test)
hit_skips_zero_id :: proc(t: ^testing.T) {
	ts := [?]Target{mk(1, 0, 0, true), mk(0, 0, 0)}
	testing.expect_value(t, hit(ts[:], 5, 5), u64(1))
	ts2 := [?]Target{mk(0, 0, 0)}
	testing.expect_value(t, hit(ts2[:], 5, 5), u64(0))
}

@(test)
hit_respects_clip_and_bounds :: proc(t: ^testing.T) {
	top := mk(7, 0, 0)
	top.clip = {0, 0, 4, 4} // Point (5,5) is outside clip: falls through.
	ts := [?]Target{mk(1, 0, 0, true), top}
	testing.expect_value(t, hit(ts[:], 5, 5), u64(1))
	testing.expect_value(t, hit(ts[:], 2, 2), u64(7))

	far := mk(8, 100, 100)
	far.clip = {0, 0, 1000, 1000} // Clip allows point, bounds do not.
	testing.expect_value(t, hit([]Target{far}, 5, 5), u64(0))
}

@(test)
move_sets_hover_without_press :: proc(t: ^testing.T) {
	ts := fixture()
	s: State
	r := dispatch(&s, ts[:], ev(.Move, 5, 5))
	testing.expect_value(t, s.hovered, u64(1))
	testing.expect_value(t, s.inside, true)
	testing.expect_value(t, r.target, u64(1))
	testing.expect_value(t, r.clicked, u64(0))
	testing.expect_value(t, s.focused, u64(0))
}

@(test)
down_focuses_only_focusable :: proc(t: ^testing.T) {
	ts := fixture()
	s: State
	r := dispatch(&s, ts[:], ev(.Down, 5, 5))
	testing.expect_value(t, s.pressed, u64(1))
	testing.expect_value(t, s.focused, u64(1))
	testing.expect_value(t, r.target, u64(1))
	testing.expect_value(t, r.clicked, u64(0))

	// Non-focusable target presses but does not take focus, clearing prior focus.
	r = dispatch(&s, ts[:], ev(.Down, 45, 5))
	testing.expect_value(t, s.pressed, u64(4))
	testing.expect_value(t, s.focused, u64(0))
	testing.expect_value(t, r.target, u64(4))
}

@(test)
down_on_disabled_or_empty_clears :: proc(t: ^testing.T) {
	ts := fixture()
	s: State
	dispatch(&s, ts[:], ev(.Down, 5, 5))
	dispatch(&s, ts[:], ev(.Up, 5, 5))
	dispatch(&s, ts[:], ev(.Down, 5, 25)) // Disabled 3: blocked.
	testing.expect_value(t, s.pressed, u64(0))
	testing.expect_value(t, s.focused, u64(0))
	testing.expect_value(t, s.hovered, u64(0))

	dispatch(&s, ts[:], ev(.Down, 1, 1))
	dispatch(&s, ts[:], ev(.Down, 100, 100)) // Empty space clears focus too.
	testing.expect_value(t, s.pressed, u64(0))
	testing.expect_value(t, s.focused, u64(0))
}

@(test)
click_requires_release_on_same_target :: proc(t: ^testing.T) {
	ts := fixture()
	s: State
	dispatch(&s, ts[:], ev(.Down, 5, 5))
	r := dispatch(&s, ts[:], ev(.Up, 5, 5))
	testing.expect_value(t, r.clicked, u64(1))
	testing.expect_value(t, r.target, u64(1))
	testing.expect_value(t, s.pressed, u64(0))
	testing.expect_value(t, s.focused, u64(1)) // Focus survives the click.
}

@(test)
drag_off_target_cancels_click :: proc(t: ^testing.T) {
	ts := fixture()
	s: State
	dispatch(&s, ts[:], ev(.Down, 5, 5))
	// Drag: hover moves, press target keeps routing.
	r := dispatch(&s, ts[:], ev(.Move, 25, 5))
	testing.expect_value(t, r.target, u64(1))
	testing.expect_value(t, s.hovered, u64(2))
	r = dispatch(&s, ts[:], ev(.Up, 25, 5))
	testing.expect_value(t, r.clicked, u64(0))
	testing.expect_value(t, r.target, u64(1))
	testing.expect_value(t, s.pressed, u64(0))
}

@(test)
up_without_press_is_inert :: proc(t: ^testing.T) {
	ts := fixture()
	s: State
	r := dispatch(&s, ts[:], ev(.Up, 5, 5))
	testing.expect_value(t, r.clicked, u64(0))
	testing.expect_value(t, r.target, u64(1))
	testing.expect_value(t, s.pressed, u64(0))
}

@(test)
scroll_routes_hover_and_keeps_press :: proc(t: ^testing.T) {
	ts := fixture()
	s: State
	dispatch(&s, ts[:], ev(.Down, 5, 5))
	r := dispatch(&s, ts[:], ev(.Scroll, 25, 5))
	testing.expect_value(t, r.target, u64(2))
	testing.expect_value(t, r.clicked, u64(0))
	testing.expect_value(t, s.pressed, u64(1))
	testing.expect_value(t, s.hovered, u64(2))
}

@(test)
leave_clears_hover_but_keeps_captures :: proc(t: ^testing.T) {
	ts := fixture()
	ts[1].aux = true // Focusable 2 with aux.

	// A primary press survives leaving the window and still clicks on return.
	s: State
	dispatch(&s, ts[:], ev(.Down, 5, 5))
	testing.expect_value(t, s.hovered, u64(1))
	r := dispatch(&s, ts[:], {kind = .Leave})
	testing.expect_value(t, r, Result{})
	testing.expect_value(t, s.hovered, u64(0))
	testing.expect_value(t, s.inside, false)
	testing.expect_value(t, s.pressed, u64(1))
	r = dispatch(&s, ts[:], ev(.Move, 25, 5))
	testing.expect_value(t, r, Result{target = 1})
	r = dispatch(&s, ts[:], ev(.Up, 5, 5))
	testing.expect_value(t, r, Result{target = 1, clicked = 1})

	// So does a non-primary capture.
	drag: State
	dispatch(&drag, ts[:], Event{kind = .Down, x = 25, y = 5, button = .Secondary})
	r = dispatch(&drag, ts[:], {kind = .Leave})
	testing.expect_value(t, r, Result{})
	testing.expect_value(t, drag.hovered, u64(0))
	testing.expect_value(t, drag.inside, false)
	testing.expect_value(t, drag.aux, u64(2))
	r = dispatch(&drag, ts[:], Event{kind = .Move, x = 500, y = 500})
	testing.expect_value(t, r, Result{target = 2, button = .Secondary})
	r = dispatch(&drag, ts[:], Event{kind = .Up, x = 500, y = 500, button = .Secondary})
	testing.expect_value(t, r, Result{target = 2, button = .Secondary})
	testing.expect_value(t, drag.aux, u64(0))
}

@(test)
escape_cancels_press_and_focus :: proc(t: ^testing.T) {
	ts := fixture()
	s: State
	dispatch(&s, ts[:], ev(.Down, 5, 5))
	r := dispatch(&s, ts[:], key(.Escape))
	testing.expect_value(t, s.pressed, u64(0))
	testing.expect_value(t, s.focused, u64(0))
	testing.expect_value(t, r.target, u64(0))
	// Up after cancel must not click.
	r = dispatch(&s, ts[:], ev(.Up, 5, 5))
	testing.expect_value(t, r.clicked, u64(0))
}

@(test)
enter_and_space_click_focused :: proc(t: ^testing.T) {
	ts := fixture()
	s: State
	dispatch(&s, ts[:], ev(.Down, 25, 5))
	dispatch(&s, ts[:], ev(.Up, 25, 5))
	r := dispatch(&s, ts[:], key(.Enter))
	testing.expect_value(t, r.clicked, u64(2))
	testing.expect_value(t, r.target, u64(2))
	r = dispatch(&s, ts[:], key(.Space))
	testing.expect_value(t, r.clicked, u64(2))

	none: State
	r = dispatch(&none, ts[:], key(.Enter))
	testing.expect_value(t, r.clicked, u64(0))
	testing.expect_value(t, r.target, u64(0))
}

@(test)
enter_and_space_chords_do_not_click :: proc(t: ^testing.T) {
	ts := fixture()
	s := State{focused = 2}
	before := s
	for k in ([?]Key{.Enter, .Space}) {
		chords := [?]Event{
			{kind = .Key_Down, key = k, ctrl = true},
			{kind = .Key_Down, key = k, alt = true},
			{kind = .Key_Down, key = k, super = true},
		}
		for e in chords {
			testing.expect_value(t, dispatch(&s, ts[:], e), Result{target = 2})
		}
		// Shift is not a shortcut chord.
		testing.expect_value(t, dispatch(&s, ts[:], key(k, true)), Result{target = 2, clicked = 2})
	}
	testing.expect_value(t, s, before)
}

@(test)
other_keys_route_to_focus_only :: proc(t: ^testing.T) {
	ts := fixture()
	s := State{focused = 2}
	before := s
	for k in ([?]Key{.Left, .Right, .Up, .Down, .Home, .End, .Backspace, .Delete, .A, .C, .V, .X, .Unknown}) {
		r := dispatch(&s, ts[:], key(k))
		testing.expect_value(t, r.target, u64(2))
		testing.expect_value(t, r.clicked, u64(0))
	}
	testing.expect_value(t, s, before)

	r := dispatch(&s, ts[:], {kind = .Key_Up, key = .Enter})
	testing.expect_value(t, r.target, u64(2))
	testing.expect_value(t, r.clicked, u64(0))
	r = dispatch(&s, ts[:], {kind = .Text, codepoint = 'a'})
	testing.expect_value(t, r.target, u64(2))
	testing.expect_value(t, s, before)
}

@(test)
tab_forward_skips_inert_and_wraps :: proc(t: ^testing.T) {
	ts := fixture()
	s: State
	dispatch(&s, ts[:], key(.Tab))
	testing.expect_value(t, s.focused, u64(1))
	dispatch(&s, ts[:], key(.Tab))
	testing.expect_value(t, s.focused, u64(2)) // Skips 3 (disabled), 4 (not focusable)
	dispatch(&s, ts[:], key(.Tab))
	testing.expect_value(t, s.focused, u64(1)) // Wrap.
}

@(test)
tab_backward_wraps_from_unfocused :: proc(t: ^testing.T) {
	ts := fixture()
	s: State
	dispatch(&s, ts[:], key(.Tab, true))
	testing.expect_value(t, s.focused, u64(2)) // Skips 4 (not focusable) and 3 (disabled).
	dispatch(&s, ts[:], key(.Tab, true))
	testing.expect_value(t, s.focused, u64(1))
	dispatch(&s, ts[:], key(.Tab, true))
	testing.expect_value(t, s.focused, u64(2)) // Wrap past disabled 3.

	// A focusable last target is reached first, from no focus and from a stale id.
	last := [?]Target{mk(1, 0, 0, true), mk(2, 20, 0, true)}
	for focused in ([?]u64{0, 99}) {
		from := State{focused = focused}
		dispatch(&from, last[:], key(.Tab, true))
		testing.expect_value(t, from.focused, u64(2))
	}
}

@(test)
tab_stale_or_disabled_focus_restarts :: proc(t: ^testing.T) {
	ts := fixture()
	// Stale id: forward starts at index 0.
	s := State{focused = 99}
	dispatch(&s, ts[:], key(.Tab))
	testing.expect_value(t, s.focused, u64(1))
	// Focus on a disabled target counts as not found.
	s2 := State{focused = 3}
	dispatch(&s2, ts[:], key(.Tab))
	testing.expect_value(t, s2.focused, u64(1))
}

@(test)
tab_edge_counts :: proc(t: ^testing.T) {
	// Empty list: no modulo by zero, no focus.
	s: State
	dispatch(&s, []Target{}, key(.Tab))
	testing.expect_value(t, s.focused, u64(0))
	dispatch(&s, []Target{}, key(.Tab, true))
	testing.expect_value(t, s.focused, u64(0))

	// No focusable targets.
	none := [?]Target{mk(4, 40, 0), mk(3, 0, 0, true, true)}
	dispatch(&s, none[:], key(.Tab))
	testing.expect_value(t, s.focused, u64(0))

	// Single focusable: Tab keeps it; zero id is skipped.
	one := [?]Target{mk(0, 0, 0, true), mk(9, 0, 0, true)}
	dispatch(&s, one[:], key(.Tab))
	testing.expect_value(t, s.focused, u64(9))
	dispatch(&s, one[:], key(.Tab))
	testing.expect_value(t, s.focused, u64(9))
}

@(test)
blur_resets_state :: proc(t: ^testing.T) {
	ts := fixture()
	s: State
	dispatch(&s, ts[:], ev(.Down, 5, 5))
	r := dispatch(&s, ts[:], {kind = .Blur})
	testing.expect_value(t, s, State{})
	testing.expect_value(t, r, Result{})
}

@(test)
reconcile_clears_stale_pressed_and_focus :: proc(t: ^testing.T) {
	ts := fixture()
	cases := [?]struct {
		pressed, focused: u64,
		want_pressed, want_focused: u64,
	}{
		{1, 1, 1, 1},   // Both valid: kept.
		{3, 1, 0, 1},   // Pressed disabled: cleared.
		{99, 1, 0, 1},  // Pressed missing: cleared.
		{1, 4, 1, 0},   // Focused not focusable: cleared.
		{1, 3, 1, 0},   // Focused disabled: cleared.
		{1, 99, 1, 0},  // Focused missing: cleared.
		{0, 0, 0, 0},
	}
	for c in cases {
		s := State{pressed = c.pressed, focused = c.focused, x = 100, y = 100}
		reconcile(&s, ts[:])
		testing.expect_value(t, s.pressed, c.want_pressed)
		testing.expect_value(t, s.focused, c.want_focused)
	}
}

@(test)
reconcile_recomputes_hover :: proc(t: ^testing.T) {
	ts := fixture()
	s := State{x = 5, y = 5, inside = true, hovered = 99}
	reconcile(&s, ts[:])
	testing.expect_value(t, s.hovered, u64(1))

	// Layout moved target 1 away: hover follows the pointer.
	s.x, s.y = 25, 5
	reconcile(&s, ts[:])
	testing.expect_value(t, s.hovered, u64(2))

	// Pointer over disabled target: no hover.
	s.x, s.y = 5, 25
	reconcile(&s, ts[:])
	testing.expect_value(t, s.hovered, u64(0))

	// Outside the window: no hover regardless of position.
	s.inside = false
	s.x, s.y = 5, 5
	reconcile(&s, ts[:])
	testing.expect_value(t, s.hovered, u64(0))

	// Empty target list clears everything.
	s2 := State{pressed = 1, focused = 1, hovered = 1, x = 5, y = 5, inside = true}
	reconcile(&s2, []Target{})
	testing.expect_value(t, s2, State{x = 5, y = 5, inside = true})
}

@(test)
hit_rect_type_check :: proc(t: ^testing.T) {
	// Guards the layout.Rect import used by the fixture bounds.
	r := layout.Rect{x = 1, y = 2, w = 3, h = 4}
	ts := [?]Target{{id = 1, bounds = r, clip = r}}
	testing.expect_value(t, hit(ts[:], 2, 3), u64(1))
	testing.expect_value(t, hit(ts[:], 0, 0), u64(0))
}

@(test)
paths_do_not_allocate :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)

	ts := fixture()
	ts[1].aux = true // Focusable 2 with aux.
	s: State
	{
		context.allocator = mem.tracking_allocator(&track)
		context.temp_allocator = context.allocator

		events := [?]Event{
			ev(.Move, 5, 5), ev(.Down, 5, 5), ev(.Move, 25, 5), ev(.Up, 25, 5),
			{kind = .Down, x = 25, y = 5, button = .Secondary}, ev(.Move, 5, 5),
			{kind = .Up, x = 5, y = 5, button = .Secondary},
			ev(.Scroll, 5, 5), {kind = .Leave}, key(.Tab), key(.Tab, true),
			key(.Enter), key(.Escape), {kind = .Text}, {kind = .Blur},
		}
		for e in events {
			dispatch(&s, ts[:], e)
		}
		reconcile(&s, ts[:])
	}
	testing.expect_value(t, track.total_allocation_count, 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

@(test)
aux_capture_routes_until_matching_release :: proc(t: ^testing.T) {
	ts := fixture()
	ts[1].aux = true // Focusable 2 with aux.
	s: State
	r := dispatch(&s, ts[:], Event{kind = .Down, x = 25, y = 5, button = .Secondary})
	testing.expect_value(t, r, Result{target = 2, button = .Secondary})
	testing.expect_value(t, s.aux, u64(2))
	testing.expect_value(t, s.focused, u64(2))
	testing.expect_value(t, s.pressed, u64(0))

	r = dispatch(&s, ts[:], Event{kind = .Move, x = 500, y = 500})
	testing.expect_value(t, r, Result{target = 2, button = .Secondary})
	r = dispatch(&s, ts[:], Event{kind = .Up, x = 500, y = 500, button = .Middle})
	testing.expect_value(t, r, Result{})
	testing.expect_value(t, s.aux, u64(2))
	r = dispatch(&s, ts[:], Event{kind = .Up, x = 500, y = 500, button = .Secondary})
	testing.expect_value(t, r, Result{target = 2, button = .Secondary})
	testing.expect_value(t, s.aux, u64(0))
}

@(test)
aux_capture_rules_and_escape :: proc(t: ^testing.T) {
	ts := fixture()
	ts[0].aux = true // Focusable 1 with aux.
	ts[1].aux = true // Focusable 2 with aux.
	s: State
	dispatch(&s, ts[:], Event{kind = .Down, x = 5, y = 5, button = .Secondary})
	testing.expect_value(t, s.aux, u64(1))
	// Presses of other buttons are ignored while captured, on the captured target and on another aux target.
	for b in ([?]Button{.Primary, .Middle}) {
		for x in ([?]f32{5, 25}) {
			r := dispatch(&s, ts[:], Event{kind = .Down, x = x, y = 5, button = b})
			testing.expect_value(t, r, Result{})
			testing.expect_value(t, s.aux, u64(1))
			testing.expect_value(t, s.button, Button.Secondary)
			testing.expect_value(t, s.focused, u64(1))
			testing.expect_value(t, s.pressed, u64(0))
		}
	}
	// So is a primary release. The matching release still ends the capture.
	r := dispatch(&s, ts[:], ev(.Up, 25, 5))
	testing.expect_value(t, r, Result{})
	testing.expect_value(t, s.aux, u64(1))
	r = dispatch(&s, ts[:], Event{kind = .Up, x = 25, y = 5, button = .Secondary})
	testing.expect_value(t, r, Result{target = 1, button = .Secondary})
	testing.expect_value(t, s.aux, u64(0))

	// Escape cancels a capture.
	dispatch(&s, ts[:], Event{kind = .Down, x = 5, y = 5, button = .Secondary})
	testing.expect_value(t, s.aux, u64(1))
	dispatch(&s, ts[:], key(.Escape))
	testing.expect_value(t, s.aux, u64(0))

	// A target without aux neither captures nor takes focus.
	none: State
	r = dispatch(&none, ts[:], Event{kind = .Down, x = 45, y = 5, button = .Middle})
	testing.expect_value(t, r, Result{})
	testing.expect_value(t, none.aux, u64(0))
	testing.expect_value(t, none.focused, u64(0))

	// A non-focusable aux target captures but leaves focus where it was.
	ts[3].aux = true // Not focusable 4 with aux.
	drag := State{focused = 1}
	r = dispatch(&drag, ts[:], Event{kind = .Down, x = 45, y = 5, button = .Secondary})
	testing.expect_value(t, r, Result{target = 4, button = .Secondary})
	testing.expect_value(t, drag.aux, u64(4))
	testing.expect_value(t, drag.focused, u64(1))
}

// Uncaptured Move and Scroll carry any button and behave as ordinary pointer events.
@(test)
uncaptured_non_primary_move_and_scroll_are_ordinary :: proc(t: ^testing.T) {
	ts := fixture()
	// A primary drag continues through a Move that names a non-primary button.
	s: State
	dispatch(&s, ts[:], ev(.Down, 5, 5))
	for b in ([?]Button{.Secondary, .Middle}) {
		r := dispatch(&s, ts[:], Event{kind = .Move, x = 25, y = 5, button = b})
		testing.expect_value(t, r, Result{target = 1})
		testing.expect_value(t, s.pressed, u64(1))
		testing.expect_value(t, s.hovered, u64(2))
		testing.expect_value(t, s.aux, u64(0))
	}
	r := dispatch(&s, ts[:], ev(.Up, 25, 5))
	testing.expect_value(t, r.clicked, u64(0))
	testing.expect_value(t, s.pressed, u64(0))

	// Hover-only non-primary Move reports the hovered target and captures nothing.
	none: State
	r = dispatch(&none, ts[:], Event{kind = .Move, x = 25, y = 5, button = .Middle})
	testing.expect_value(t, r, Result{target = 2})
	testing.expect_value(t, none.aux, u64(0))

	// Wheel with any button: hover and pressed state as without a button.
	for b in ([?]Button{.Primary, .Secondary, .Middle}) {
		w: State
		r = dispatch(&w, ts[:], Event{kind = .Scroll, x = 25, y = 5, button = b})
		testing.expect_value(t, r, Result{target = 2})
		testing.expect_value(t, w.aux, u64(0))
		testing.expect_value(t, w.focused, u64(0))
	}
	press: State
	dispatch(&press, ts[:], ev(.Down, 5, 5))
	r = dispatch(&press, ts[:], Event{kind = .Scroll, x = 25, y = 5, button = .Secondary})
	testing.expect_value(t, r, Result{target = 2})
	testing.expect_value(t, press.pressed, u64(1))
}

@(test)
reconcile_clears_aux_when_target_gone_or_plain :: proc(t: ^testing.T) {
	ts := fixture()
	ts[0].aux = true
	s := State{aux = 1, button = .Middle}
	reconcile(&s, ts[:])
	testing.expect_value(t, s.aux, u64(1))
	ts[0].aux = false
	reconcile(&s, ts[:])
	testing.expect_value(t, s.aux, u64(0))
	s.aux = 99
	reconcile(&s, ts[:])
	testing.expect_value(t, s.aux, u64(0))
}

@(test)
keys_fall_back_without_focus :: proc(t: ^testing.T) {
	ts := fixture()
	cases := [?]struct {
		state: State,
		event: Event,
		want:  Result,
	}{
		{{key_fallback = 4}, key(.Left), {target = 4}},
		{{key_fallback = 4}, {kind = .Key_Up, key = .Left}, {target = 4}},
		{{key_fallback = 1}, key(.Enter), {target = 1}},
		{{focused = 2, key_fallback = 4}, key(.Left), {target = 2}},
		{{key_fallback = 4}, {kind = .Text, codepoint = 'a'}, {}},
		{{key_fallback = 4}, key(.Escape), {}},
		{{key_fallback = 99}, key(.Left), {}},
		{{key_fallback = 3}, key(.Left), {}}, // Disabled.
		{{focused = 1, key_fallback = 4}, {kind = .Blur}, {}},
	}
	for c in cases {
		s := c.state
		testing.expect_value(t, dispatch(&s, ts[:], c.event), c.want)
		testing.expect_value(t, s.key_fallback, c.state.key_fallback)
	}
}

@(test)
page_keys_route_to_focus_and_keep_it :: proc(t: ^testing.T) {
	s := State{focused = 7}
	for key in ([?]Key{.Page_Up, .Page_Down}) {
		result := dispatch(&s, nil, Event{kind = .Key_Down, key = key})
		testing.expect(t, result.target == 7 && result.clicked == 0 && s.focused == 7)
		testing.expect_value(t, dispatch(&s, nil, Event{kind = .Key_Up, key = key}).target, u64(7))
	}
}
