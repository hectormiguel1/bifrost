#+test
#+build !js
package input

import "core:mem"
import "core:testing"
import "../layout"

mk :: proc(id: u64, x, y: f32, focusable := false, disabled := false) -> Target {
	return {id = id, bounds = {x, y, 10, 10}, clip = {0, 0, 1000, 1000}, focusable = focusable, disabled = disabled}
}
fixture :: proc() -> [4]Target {
	return {mk(1, 0, 0, true), mk(2, 20, 0, true), mk(3, 0, 20, true, true), mk(4, 40, 0)}
}
ev :: proc(kind: Kind, x, y: f32) -> Event { return {kind = kind, x = x, y = y} }
bev :: proc(kind: Kind, x, y: f32, button: Button) -> Event { return {kind = kind, x = x, y = y, button = button} }
key :: proc(k: Key, shift := false) -> Event { return {kind = .Key_Down, key = k, shift = shift} }

Step :: struct {
	event: Event,
	want: Result,
	hovered, pressed, focused, aux: u64,
	button: Button,
	inside: bool,
	fallback: u64,
	fresh: bool,
	start: State,
}

run_steps :: proc(t: ^testing.T, ts: []Target, steps: []Step) {
	st: State
	for step in steps {
		if step.fresh do st = step.start
		testing.expect_value(t, dispatch(&st, ts, step.event), step.want)
		testing.expect_value(t, st.hovered, step.hovered)
		testing.expect_value(t, st.pressed, step.pressed)
		testing.expect_value(t, st.focused, step.focused)
		testing.expect_value(t, st.aux, step.aux)
		testing.expect_value(t, st.button, step.button)
		testing.expect_value(t, st.inside, step.inside)
		testing.expect_value(t, st.key_fallback, step.fallback)
	}
}

@(test)
hit_cases :: proc(t: ^testing.T) {
	one := mk(1, 0, 0, true)
	top := mk(7, 0, 0)
	top.clip = {0, 0, 4, 4}
	far := mk(8, 100, 100)
	far.clip = {0, 0, 1000, 1000}
	cases := [?]struct { ts: [2]Target, n: int, x, y: f32, want: u64 }{
		{{one, {}}, 1, 0, 0, 1}, {{one, {}}, 1, 10, 5, 0}, {{one, {}}, 1, -0.01, 5, 0},
		{{{}, {}}, 0, 5, 5, 0}, {{one, mk(5, 0, 0, true)}, 2, 5, 5, 5},
		{{one, mk(6, 0, 0, true, true)}, 2, 5, 5, 0}, {{mk(6, 0, 0, true, true), one}, 2, 5, 5, 1},
		{{one, mk(0, 0, 0)}, 2, 5, 5, 1}, {{one, top}, 2, 5, 5, 1}, {{one, top}, 2, 2, 2, 7},
	}
	for c in cases {
		ts := c.ts
		testing.expect_value(t, hit(ts[:c.n], c.x, c.y), c.want)
	}
	r := layout.Rect{x = 1, y = 2, w = 3, h = 4}
	rt := [?]Target{{id = 1, bounds = r, clip = r}}
	testing.expect_value(t, hit(rt[:], 2, 3), u64(1))
	testing.expect_value(t, hit(rt[:], 0, 0), u64(0))
}

@(test)
pointer_keyboard_and_tab :: proc(t: ^testing.T) {
	ts := fixture()
	steps := [?]Step{
		{ev(.Move, 5, 5), {target = 1}, 1, 0, 0, 0, .Primary, true, 0, true, {}},
		{ev(.Down, 5, 5), {target = 1}, 1, 1, 1, 0, .Primary, true, 0, true, {}},
		{ev(.Down, 45, 5), {target = 4}, 4, 4, 0, 0, .Primary, true, 0, true, {focused = 1}},
		{ev(.Down, 5, 25), {}, 0, 0, 0, 0, .Primary, true, 0, true, {}},
		{ev(.Down, 100, 100), {}, 0, 0, 0, 0, .Primary, true, 0, true, {pressed = 1, focused = 1}},
		{ev(.Down, 5, 5), {target = 1}, 1, 1, 1, 0, .Primary, true, 0, true, {}},
		{ev(.Move, 25, 5), {target = 1}, 2, 1, 1, 0, .Primary, true, 0, false, {}},
		{ev(.Up, 25, 5), {target = 1}, 2, 0, 1, 0, .Primary, true, 0, false, {}},
		{ev(.Up, 5, 5), {target = 1}, 1, 0, 0, 0, .Primary, true, 0, true, {}},
		{ev(.Down, 5, 5), {target = 1}, 1, 1, 1, 0, .Primary, true, 0, true, {}},
		{ev(.Scroll, 25, 5), {target = 2}, 2, 1, 1, 0, .Primary, true, 0, false, {}},
		{key(.Escape), {}, 2, 0, 0, 0, .Primary, true, 0, false, {}},
		{ev(.Down, 25, 5), {target = 2}, 2, 2, 2, 0, .Primary, true, 0, true, {}},
		{ev(.Up, 25, 5), {target = 2, clicked = 2}, 2, 0, 2, 0, .Primary, true, 0, false, {}},
		{key(.Enter), {target = 2, clicked = 2}, 2, 0, 2, 0, .Primary, true, 0, false, {}},
		{ev(.Down, 5, 5), {target = 1}, 1, 1, 1, 0, .Primary, true, 0, true, {}},
		{ev(.Down, 5, 5), {target = 1}, 1, 1, 1, 0, .Primary, true, 0, true, {}},
		{{kind = .Leave}, {}, 0, 1, 1, 0, .Primary, false, 0, false, {}},
		{ev(.Move, 25, 5), {target = 1}, 2, 1, 1, 0, .Primary, true, 0, false, {}},
		{ev(.Up, 5, 5), {target = 1, clicked = 1}, 1, 0, 1, 0, .Primary, true, 0, false, {}},
		{key(.Tab), {target = 1}, 0, 0, 1, 0, .Primary, false, 0, true, {}},
		{key(.Tab), {target = 2}, 0, 0, 2, 0, .Primary, false, 0, false, {}},
		{key(.Tab), {target = 1}, 0, 0, 1, 0, .Primary, false, 0, false, {}},
		{key(.Tab, true), {target = 2}, 0, 0, 2, 0, .Primary, false, 0, true, {}},
		{key(.Tab), {target = 1}, 0, 0, 1, 0, .Primary, false, 0, true, {focused = 99}},
		{{kind = .Key_Up, key = .Enter}, {target = 2}, 0, 0, 2, 0, .Primary, false, 0, true, {focused = 2}},
		{{kind = .Text, codepoint = 'a'}, {target = 2}, 0, 0, 2, 0, .Primary, false, 0, true, {focused = 2}},
		{key(.Left), {target = 4}, 0, 0, 0, 0, .Primary, false, 4, true, {key_fallback = 4}},
		{{kind = .Blur}, {}, 0, 0, 0, 0, .Primary, false, 4, true, {focused = 1, key_fallback = 4}},
	}
	run_steps(t, ts[:], steps[:])
	s := State{focused = 2}
	for k in ([?]Key{.Left, .Right, .Up, .Down, .Home, .End, .Backspace, .Delete, .A, .Unknown}) {
		testing.expect_value(t, dispatch(&s, ts[:], key(k)), Result{target = 2})
	}
	for k in ([?]Key{.Enter, .Space}) {
		for e in ([?]Event{
			{kind = .Key_Down, key = k, ctrl = true},
			{kind = .Key_Down, key = k, alt = true},
			{kind = .Key_Down, key = k, super = true},
		}) {
			testing.expect_value(t, dispatch(&s, ts[:], e), Result{target = 2})
		}
		testing.expect_value(t, dispatch(&s, ts[:], key(k, true)), Result{target = 2, clicked = 2})
	}
}

@(test)
aux_capture_and_tab_edges :: proc(t: ^testing.T) {
	ts := fixture()
	ts[0].aux = true
	ts[1].aux = true
	steps := [?]Step{
		{bev(.Down, 25, 5, .Secondary), {target = 2, button = .Secondary}, 2, 0, 2, 2, .Secondary, true, 0, true, {}},
		{bev(.Move, 500, 500, .Primary), {target = 2, button = .Secondary}, 0, 0, 2, 2, .Secondary, true, 0, false, {}},
		{bev(.Up, 500, 500, .Middle), {}, 0, 0, 2, 2, .Secondary, true, 0, false, {}},
		{bev(.Up, 500, 500, .Secondary), {target = 2, button = .Secondary}, 0, 0, 2, 0, .Secondary, true, 0, false, {}},
		{bev(.Down, 25, 5, .Secondary), {target = 2, button = .Secondary}, 2, 0, 2, 2, .Secondary, true, 0, false, {}},
		{{kind = .Leave}, {}, 0, 0, 2, 2, .Secondary, false, 0, false, {}},
		{bev(.Move, 500, 500, .Primary), {target = 2, button = .Secondary}, 0, 0, 2, 2, .Secondary, true, 0, false, {}},
		{bev(.Up, 500, 500, .Secondary), {target = 2, button = .Secondary}, 0, 0, 2, 0, .Secondary, true, 0, false, {}},
		{bev(.Down, 5, 5, .Secondary), {target = 1, button = .Secondary}, 1, 0, 1, 1, .Secondary, true, 0, true, {}},
		{bev(.Down, 25, 5, .Primary), {}, 2, 0, 1, 1, .Secondary, true, 0, false, {}},
		{bev(.Down, 5, 5, .Middle), {}, 1, 0, 1, 1, .Secondary, true, 0, false, {}},
		{ev(.Up, 25, 5), {}, 2, 0, 1, 1, .Secondary, true, 0, false, {}},
		{bev(.Up, 25, 5, .Secondary), {target = 1, button = .Secondary}, 2, 0, 1, 0, .Secondary, true, 0, false, {}},
		{bev(.Down, 5, 5, .Secondary), {target = 1, button = .Secondary}, 1, 0, 1, 1, .Secondary, true, 0, false, {}},
		{key(.Escape), {}, 1, 0, 0, 0, .Secondary, true, 0, false, {}},
		{bev(.Down, 45, 5, .Middle), {}, 4, 0, 0, 0, .Primary, true, 0, true, {}},
	}
	run_steps(t, ts[:], steps[:])
	ts[3].aux = true
	four := [?]Step{
		{ev(.Down, 5, 5), {target = 1}, 1, 1, 1, 0, .Primary, true, 0, true, {}},
		{ev(.Up, 5, 5), {target = 1, clicked = 1}, 1, 0, 1, 0, .Primary, true, 0, false, {}},
		{bev(.Down, 45, 5, .Secondary), {target = 4, button = .Secondary}, 4, 0, 1, 4, .Secondary, true, 0, false, {}},
	}
	run_steps(t, ts[:], four[:])
	for c in ([?]struct { targets: [2]Target, n: int, start: u64, shift: bool, want: u64 }{
		{{{}, {}}, 0, 0, false, 0}, {{mk(1, 0, 0, true), mk(2, 20, 0, true)}, 2, 99, true, 2},
	}) {
		st := State{focused = c.start}
		targets := c.targets
		dispatch(&st, targets[:c.n], key(.Tab, c.shift))
		testing.expect_value(t, st.focused, c.want)
	}
}

@(test)
reconcile_and_alloc :: proc(t: ^testing.T) {
	ts := fixture()
	cases := [?]struct { pressed, focused, aux: u64, aux_flag: bool, wp, wf, wa: u64 }{
		{1, 1, 0, false, 1, 1, 0}, {3, 1, 0, false, 0, 1, 0}, {99, 1, 0, false, 0, 1, 0},
		{1, 4, 0, false, 1, 0, 0}, {1, 3, 0, false, 1, 0, 0}, {1, 99, 0, false, 1, 0, 0},
		{0, 0, 0, false, 0, 0, 0}, {0, 0, 1, true, 0, 0, 1}, {0, 0, 1, false, 0, 0, 0}, {0, 0, 99, false, 0, 0, 0},
	}
	for c in cases {
		ts[0].aux = c.aux_flag
		s := State{pressed = c.pressed, focused = c.focused, aux = c.aux, button = .Middle, x = 100, y = 100}
		reconcile(&s, ts[:])
		testing.expect_value(t, s.pressed, c.wp)
		testing.expect_value(t, s.focused, c.wf)
		testing.expect_value(t, s.aux, c.wa)
	}
	for h in ([?]struct { x, y: f32, inside: bool, want: u64 }{
		{5, 5, true, 1}, {25, 5, true, 2}, {5, 25, true, 0}, {5, 5, false, 0},
	}) {
		s := State{x = h.x, y = h.y, inside = h.inside, hovered = 99}
		reconcile(&s, ts[:])
		testing.expect_value(t, s.hovered, h.want)
	}
	s := State{pressed = 1, focused = 1, hovered = 1, x = 5, y = 5, inside = true}
	reconcile(&s, []Target{})
	testing.expect_value(t, s, State{x = 5, y = 5, inside = true})

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ts2 := fixture()
	ts2[1].aux = true
	st: State
	{
		context.allocator = mem.tracking_allocator(&track)
		for e in ([?]Event{ev(.Move, 5, 5), ev(.Down, 5, 5), ev(.Move, 25, 5), ev(.Up, 25, 5),
			{kind = .Down, x = 25, y = 5, button = .Secondary}, ev(.Move, 5, 5), {kind = .Up, x = 5, y = 5, button = .Secondary},
			ev(.Scroll, 5, 5), {kind = .Leave}, key(.Tab), key(.Tab, true),
			key(.Enter), key(.Escape), {kind = .Text}, {kind = .Blur},
		}) {
			dispatch(&st, ts2[:], e)
		}
		reconcile(&st, ts2[:])
	}
	testing.expect_value(t, track.total_allocation_count, 0)
}
