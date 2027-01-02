#+test
package viewer

import "core:testing"
import ui "../.."

@(test)
pointer_and_keyboard_orbit :: proc(t: ^testing.T) {
	state: State
	Step :: struct {ev: ui.Event, ok: bool, angle: f32}
	steps := [?]Step{
		{{kind = .Move, x = 25}, false, -1}, {{kind = .Down, x = 10}, true, -1},
		{{kind = .Up, x = 25}, true, 0.18}, {{kind = .Key_Down, key = .Left}, true, 0.08},
		{{kind = .Key_Down, key = .Right}, true, 0.18}, {{kind = .Key_Down, key = .Space}, true, -1},
	}
	for s in steps {
		testing.expect(t, orbit(&state, 3, s.ev) == s.ok, "orbit step result")
		if s.angle >= 0 do testing.expect(t, abs(state.angle - s.angle) < 0.00001, "orbit angle")
	}
	activate(&state, 2)
	testing.expect(t, state.paused && state.angle == 0, "activate 2 pauses and resets")
	activate(&state, 1)
	testing.expect(t, !state.paused, "activate 1 unpauses")
}
