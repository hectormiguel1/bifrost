package main

import "core:testing"
import vk "vendor:vulkan"

@(test)
native_model_and_present :: proc(t: ^testing.T) {
	testing.expect_value(t, run(5), vk.Result.SUCCESS)
}
