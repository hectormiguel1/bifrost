package main

import "core:testing"
import vk "vendor:vulkan"
import "model"

submits: int
fail_next: bool

fake_submit :: proc(_: ^model.Model, _, _: f32) -> vk.Result {
	submits += 1
	if fail_next {
		fail_next = false
		return .ERROR_DEVICE_LOST
	}
	return .SUCCESS
}

@(test)
cached_draw_reuses_identical_inputs :: proc(t: ^testing.T) {
	submits = 0
	c := Cache{}
	testing.expect_value(t, cached_draw(&c, 0, 1, fake_submit), vk.Result.SUCCESS)
	testing.expect_value(t, submits, 1) // first draw at angle 0 submits
	testing.expect_value(t, cached_draw(&c, 0, 1, fake_submit), vk.Result.SUCCESS)
	testing.expect_value(t, submits, 1) // identical inputs reuse the image
	testing.expect_value(t, cached_draw(&c, 0.5, 1, fake_submit), vk.Result.SUCCESS)
	testing.expect_value(t, submits, 2) // angle change redraws
	testing.expect_value(t, cached_draw(&c, 0.5, 2, fake_submit), vk.Result.SUCCESS)
	testing.expect_value(t, submits, 3) // aspect change redraws

	fail_next = true
	testing.expect_value(t, cached_draw(&c, 0.7, 2, fake_submit), vk.Result.ERROR_DEVICE_LOST)
	testing.expect_value(t, cached_draw(&c, 0.7, 2, fake_submit), vk.Result.SUCCESS)
	testing.expect_value(t, submits, 5) // failure did not poison the cache

	fresh := Cache{}
	testing.expect_value(t, cached_draw(&fresh, 0.5, 2, fake_submit), vk.Result.SUCCESS)
	testing.expect_value(t, submits, 6) // a new model starts with an empty cache
}

@(test)
native_model_and_present :: proc(t: ^testing.T) {
	testing.expect_value(t, run(5), vk.Result.SUCCESS)
}
