#+build !js
package bifrost

import "core:math"
import "core:testing"
import "core:time"

@(test)
animation_curve_fractions :: proc(t: ^testing.T) {
	want := [Curve]f32{.Linear = 0.25, .Ease_In_Cubic = 0.015625, .Ease_Out_Cubic = 0.578125, .Ease_In_Out_Cubic = 0.0625}
	for curve in Curve {
		state: Tween
		start := time.Tick{}
		tween_at(&state, 0, start)
		tween_at(&state, 1, start, time.Second, curve)
		got, _ := tween_at(&state, 1, time.tick_add(start, 250*time.Millisecond))
		testing.expect_value(t, got, want[curve])
	}
}

@(test)
animation_retarget_and_edges :: proc(t: ^testing.T) {
	start := time.Tick{}
	state: Tween
	tween_at(&state, 0, start)
	tween_at(&state, 1, start, time.Second, .Ease_Out_Cubic)
	mid := time.tick_add(start, 500*time.Millisecond)
	value, active := tween_at(&state, 2, mid, time.Second, .Linear)
	testing.expect(t, active)
	testing.expect_value(t, value, f32(0.875))
	value, _ = tween_at(&state, 2, time.tick_add(mid, 500*time.Millisecond), time.Second, .Linear)
	testing.expect_value(t, value, f32(1.4375))
	value, active = tween_at(&state, 7, mid, 0)
	testing.expect(t, !active)
	testing.expect_value(t, value, f32(7))
	value, active = tween_at(&state, math.nan_f32(), mid)
	testing.expect(t, !active && math.is_nan(value))
	value, active = tween_at(&state, 3, mid)
	testing.expect(t, !active)
	testing.expect_value(t, value, f32(3))
	tween_at(&state, -max(f32), mid, 0)
	tween_at(&state, max(f32), mid, time.Second, .Linear)
	value, _ = tween_at(&state, max(f32), time.tick_add(mid, time.Second/2))
	testing.expect_value(t, value, f32(0))
}

@(test)
animation_drops_unmounted_id :: proc(t: ^testing.T) {
	ui := init_ui(t)
	defer destroy(&ui)
	id := u64(7)
	root := begin(&ui, 120, 80)
	animate(root.ui, id, 0)
	finish(&ui)
	root = begin(&ui, 120, 80)
	ui.frame_time = time.Tick{}
	animate(root.ui, id, 10)
	finish(&ui)
	root = begin(&ui, 120, 80)
	ui.frame_time = time.tick_add(time.Tick{}, 100*time.Millisecond)
	v := animate(root.ui, id, 10)
	finish(&ui)
	testing.expect(t, v > 0 && v < 10)
	root = begin(&ui, 120, 80)
	finish(&ui)
	root = begin(&ui, 120, 80)
	ui.frame_time = time.tick_add(time.Tick{}, 150*time.Millisecond)
	v = animate(root.ui, id, 20)
	finish(&ui)
	testing.expect_value(t, v, f32(20))
}

@(test)
animation_motion_notifies_ui :: proc(t: ^testing.T) {
	start := time.Tick{}
	m: Motion
	ui := init_ui(t)
	defer destroy(&ui)
	root := begin(&ui, 32, 32)
	ui.frame_time = time.tick_add(start, 100*time.Millisecond)
	motion_start(&m, 0, 1, start, time.Second, .Linear)
	_ = animate_motion(root.ui, &m)
	testing.expect(t, ui.dirty)
	finish(&ui)
}

@(private)
Motion_Child :: struct {
	#subtype widget: Widget(Motion_Child),
	value, builds: int,
	tween: Tween,
}

@(private)
Motion_Parent :: struct {
	#subtype widget: Widget(Motion_Parent),
	child: Motion_Child,
	value, builds: int,
}

@(private)
motion_child_hash :: proc(self: ^Motion_Child) -> u64 { return u64(self.value) }

@(private)
motion_parent_hash :: proc(self: ^Motion_Parent) -> u64 { return u64(self.value) }

@(private)
motion_child_build :: proc(parent: Element, self: ^Motion_Child) {
	self.builds += 1
	width := animate(parent.ui, &self.tween, f32(self.value))
	div(parent, {width = width, height = 4})
}

@(private)
motion_parent_build :: proc(parent: Element, self: ^Motion_Parent) {
	self.builds += 1
	mount(parent, &self.child, motion_child_build)
}

@(test)
animation_reuses_parent_and_settled_child :: proc(t: ^testing.T) {
	ui := init_ui(t)
	defer destroy(&ui)
	model := Motion_Parent{child = {}, value = 1}
	model.widget.hash = motion_parent_hash
	model.child.widget.hash = motion_child_hash
	for i in 0 ..< 6 {
		if i == 1 do model.child.value = 16
		root := begin(&ui, 120, 80)
		ui.frame_time = time.tick_add(time.Tick{}, time.Duration(i) * 100 * time.Millisecond)
		mount(root, &model, motion_parent_build)
		finish(&ui)
		testing.expect_value(t, model.builds, 1)
		testing.expect_value(t, model.child.builds, min(i+1, 4))
		testing.expect_value(t, ui.dirty, i == 1 || i == 2)
		if i == 2 do testing.expect_value(t, ui.nodes[1].bounds.w, f32(14))
		if i >= 3 do testing.expect_value(t, ui.nodes[1].bounds.w, f32(16))
	}
}
