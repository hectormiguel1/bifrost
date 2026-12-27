package viewer

import "core:testing"

@(test)
pointer_and_keyboard_orbit :: proc(t: ^testing.T) {
	state: State
	testing.expect(t, !orbit(&state, 3, {kind = .Move, x = 25}))
	testing.expect(t, orbit(&state, 3, {kind = .Down, x = 10}))
	testing.expect(t, state.paused && state.dragging)
	testing.expect(t, orbit(&state, 3, {kind = .Move, x = 15}))
	testing.expect(t, orbit(&state, 3, {kind = .Up, x = 25}))
	testing.expect(t, !state.dragging && abs(state.angle - 0.18) < 0.00001)
	testing.expect(t, !orbit(&state, 3, {kind = .Up, x = 30}))
	testing.expect(t, orbit(&state, 3, {kind = .Key_Down, key = .Left}))
	testing.expect(t, abs(state.angle - 0.08) < 0.00001)
	testing.expect(t, orbit(&state, 3, {kind = .Key_Down, key = .Right}))
	testing.expect(t, abs(state.angle - 0.18) < 0.00001)
	testing.expect(t, orbit(&state, 3, {kind = .Key_Down, key = .Space}))
	testing.expect(t, !state.paused)
	activate(&state, 2)
	testing.expect(t, state.paused && state.angle == 0)
	activate(&state, 1)
	testing.expect(t, !state.paused)
}
