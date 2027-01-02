#+test
package main

import "core:testing"
import vk "vendor:vulkan"
import "model"

submits: int
fail_next: bool
fake_submit :: proc(_: ^model.Model, _, _: f32) -> vk.Result {
	submits += 1
	if !fail_next do return .SUCCESS
	fail_next = false
	return .ERROR_DEVICE_LOST
}
@(test)
cached_draw_reuses_identical_inputs :: proc(t: ^testing.T) {
	Step :: struct {angle, aspect: f32, fail: bool, want: vk.Result, submits: int}
	steps := [?]Step{
		{0, 1, false, .SUCCESS, 1}, {0, 1, false, .SUCCESS, 1},
		{0.5, 1, false, .SUCCESS, 2}, {0.7, 2, true, .ERROR_DEVICE_LOST, 3}, {0.7, 2, false, .SUCCESS, 4},
	}
	c := Cache{}
	for s in steps {
		fail_next = s.fail
		testing.expect(t, cached_draw(&c, s.angle, s.aspect, fake_submit) == s.want && submits == s.submits, "step")
	}
}
@(test)
native_model_and_present :: proc(t: ^testing.T) {testing.expect_value(t, run(5), vk.Result.SUCCESS)}
