package animation

import "core:log"
import "core:math"
import "core:time"

Curve :: enum {Linear, Ease_In_Cubic, Ease_Out_Cubic, Ease_In_Out_Cubic}

// One scalar transition. A zero value starts at the first target.
Tween :: struct {
	initialized: bool,
	start, target: f32,
	started: time.Tick,
	duration: time.Duration,
	curve: Curve,
}

// Sample on a monotonic clock. A new target starts at the current value.
// Duration and curve are captured on retarget. A nonpositive duration snaps.
tween_at :: proc(
	state: ^Tween, target: f32, now: time.Tick,
	duration := 200 * time.Millisecond, curve := Curve.Ease_Out_Cubic,
) -> (value: f32, active: bool) {
	if math.is_nan(target) || math.is_inf(target) {
		log.warnf("tween target non-finite (%v); resetting state", target)
		state^ = {}
		return target, false
	}
	if !state.initialized || duration <= 0 {
		state^ = {initialized = true, start = target, target = target}
		return target, false
	}

	value = state.target
	elapsed := time.tick_diff(state.started, now)
	active = state.duration > 0 && elapsed < state.duration
	if active {
		t := clamp(f64(elapsed) / f64(state.duration), 0, 1)
		// Widen before subtracting so opposite finite extremes cannot overflow.
		value = f32(f64(state.start) + (f64(state.target) - f64(state.start)) * ease(t, state.curve))
	}
	if target != state.target {
		state.start, state.target = value, target
		state.started, state.curve = now, curve
		active = value != target
		state.duration = duration if active else 0
	}
	return
}
