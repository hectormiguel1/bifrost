package view

import animation "../animation"

// Sample during a view build and keep the UI scheduled until this motion settles.
animate_motion :: proc(ui: ^UI, m: ^animation.Motion) -> f32 {
	assert(ui != nil && ui.building && m != nil)
	value, active := animation.motion_at(m, ui.frame_time)
	if active do notify(ui)
	return value
}
