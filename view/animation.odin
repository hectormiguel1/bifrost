package view

import "core:time"

import animation "../animation"

// Call while building the view. Use one Tween or one nonzero ID per property.
animate :: proc {animate_state, animate_id}

@(private)
animate_state :: proc(ui: ^UI, state: ^animation.Tween, target: f32, duration := 200 * time.Millisecond, curve := animation.Curve.Ease_Out_Cubic) -> f32 {
	assert(ui != nil && ui.building)
	value, active := animation.tween_at(state, target, ui.frame_time, duration, curve)
	if active do notify(ui)
	return value
}

@(private)
animate_id :: proc(ui: ^UI, id: u64, target: f32, duration := 200 * time.Millisecond, curve := animation.Curve.Ease_Out_Cubic) -> f32 {
	assert(ui != nil && ui.building && id != 0)
	state, _ := keep(ui, sub(id, "bifrost.tween"), animation.Tween)
	return animate_state(ui, state, target, duration, curve)
}

// Sample during a view build and keep the UI scheduled until this motion settles.
animate_motion :: proc(ui: ^UI, m: ^animation.Motion) -> f32 {
	assert(ui != nil && ui.building && m != nil)
	value, active := animation.motion_at(m, ui.frame_time)
	if active do notify(ui)
	return value
}
