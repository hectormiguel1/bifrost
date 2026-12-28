package bifrost

import "core:testing"
import "core:time"

@(test)
motion_forward_reverse_seek_completion :: proc(t: ^testing.T) {
	start := time.Tick{}
	m: Motion
	motion_start(&m, 10, 30, start, time.Second, .Linear)
	a, active := motion_at(&m, time.tick_add(start, 250*time.Millisecond))
	testing.expect(t, active)
	testing.expect_value(t, a, f32(15))
	motion_reverse(&m, time.tick_add(start, 250*time.Millisecond))
	a, active = motion_at(&m, time.tick_add(start, 500*time.Millisecond))
	testing.expect(t, !active)
	testing.expect_value(t, a, f32(10))
	motion_seek(&m, 0.5, time.tick_add(start, time.Second))
	a, active = motion_at(&m, time.tick_add(start, time.Second+250*time.Millisecond))
	testing.expect(t, active)
	testing.expect_value(t, a, f32(15))
	a, active = motion_at(&m, time.tick_add(start, time.Second+1500*time.Millisecond))
	testing.expect(t, !active)
	testing.expect_value(t, a, f32(10))
}

@(test)
motion_repeat_pause_resume_shared_time :: proc(t: ^testing.T) {
	start := time.Tick{}
	a, b: Motion
	motion_start(&a, 0, 1, start, time.Second, .Linear)
	motion_start(&b, 2, 4, start, time.Second, .Linear)
	motion_repeat(&a, true)
	tick := time.tick_add(start, 1250*time.Millisecond)
	av, active := motion_at(&a, tick)
	bv, _ := motion_at(&b, tick)
	testing.expect(t, active)
	testing.expect_value(t, av, f32(0.25))
	testing.expect_value(t, bv, f32(4))
	motion_pause(&a, tick)
	av, active = motion_at(&a, time.tick_add(tick, time.Second))
	testing.expect(t, !active)
	testing.expect_value(t, av, f32(0.25))
	motion_resume(&a, time.tick_add(tick, 2*time.Second))
	av, active = motion_at(&a, time.tick_add(tick, 2250*time.Millisecond))
	testing.expect(t, active)
	testing.expect_value(t, av, f32(0.5))
}

@(test)
motion_spring_and_ui_notify :: proc(t: ^testing.T) {
	start := time.Tick{}
	m: Motion
	motion_start(&m, 0, 1, start, time.Second, .Spring)
	a, active := motion_at(&m, time.tick_add(start, 500*time.Millisecond))
	testing.expect(t, active && a > 1 && a < 1.1)
	a, active = motion_at(&m, time.tick_add(start, time.Second))
	testing.expect(t, !active)
	testing.expect_value(t, a, f32(1))

	ui := init_ui(t)
	defer destroy(&ui)
	root := begin(&ui, 32, 32)
	ui.frame_time = time.tick_add(start, 100*time.Millisecond)
	motion_start(&m, 0, 1, start, time.Second, .Linear)
	_ = animate_motion(root.ui, &m)
	testing.expect(t, ui.dirty)
	finish(&ui)
}
