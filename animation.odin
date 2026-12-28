package bifrost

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

@(private)
ease :: proc(t: f64, curve: Curve) -> f64 {
	switch curve {
	case .Linear: return t
	case .Ease_In_Cubic: return t*t*t
	case .Ease_Out_Cubic:
		u := 1 - t
		return 1 - u*u*u
	case .Ease_In_Out_Cubic:
		if t < 0.5 do return 4*t*t*t
		u := 1 - t
		return 1 - 4*u*u*u
	}
	return t
}

// Call while building the view. Use one Tween or one nonzero ID per property.
animate :: proc {animate_state, animate_id}

@(private)
animate_state :: proc(ui: ^UI, state: ^Tween, target: f32, duration := 200 * time.Millisecond, curve := Curve.Ease_Out_Cubic) -> f32 {
	assert(ui != nil && ui.building)
	value, active := tween_at(state, target, ui.frame_time, duration, curve)
	if active do notify(ui)
	return value
}

@(private)
animate_id :: proc(ui: ^UI, id: u64, target: f32, duration := 200 * time.Millisecond, curve := Curve.Ease_Out_Cubic) -> f32 {
	assert(ui != nil && ui.building && id != 0)
	state, _ := keep(ui, sub(id, "bifrost.tween"), Tween)
	return animate_state(ui, state, target, duration, curve)
}
