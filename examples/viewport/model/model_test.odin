package model

@(require) import gpu "../../../gpu"
@(require) import scene "../../../scene"
@(require) import target "../../../tests/offscreen"
@(require) import "core:testing"
@(require) import vk "vendor:vulkan"

WIDTH :: 64
HEIGHT :: 64

when #config(BIFROST_GPU, false) {
	@(test)
	model_live :: proc(t: ^testing.T) {
		device: target.Headless
		require(target.open(&device) == .SUCCESS, "Headless Vulkan device unavailable")
		defer target.close(&device)
		extent := vk.Extent2D{WIDTH, HEIGHT}
		output: target.Target
		require(target.init(&output, device.handles, extent, readback = true) == .SUCCESS)
		defer target.destroy(&output)

		model: Model
		require(init(&model, device.handles, WIDTH, HEIGHT) == .SUCCESS)
		defer destroy(&model)
		require(draw(&model, 0.3, 1) == .SUCCESS)
		renderer: gpu.Renderer
		atlas := [4]u8{255, 255, 255, 255}
		images := [1]vk.DescriptorImageInfo{model.image}
		require(gpu.init(&renderer, device.handles, output.pass, atlas[:], 4, 1, images = images[:]) == .SUCCESS)
		defer gpu.destroy(&renderer)

		clear := [4]f32{0, 0, 0, 1}
		cmd, result := target.begin(&output, clear)
		require(result == .SUCCESS)
		quads := []scene.Quad{{bounds = {0, 0, WIDTH, HEIGHT}, clip = {0, 0, WIDTH, HEIGHT}, color = {1, 1, 1, 1}, uv = {0, 0, 1, 1}, image = 1}}
		require(gpu.record(&renderer, cmd, extent, WIDTH, HEIGHT, quads) == .SUCCESS)

		// Queue the next producer write immediately after sampling is submitted, before the fence wait.
		require(target.end(&output, proc(_: rawptr) {}, proc(user: rawptr) {
			require(draw(cast(^Model)user, 1.3, 1) == .SUCCESS)
		}, &model) == .SUCCESS)

		pixels := target.pixels(&output)
		bg := [4]u8{pixels[0], pixels[1], pixels[2], pixels[3]}
		testing.expect(t, abs(int(bg[0]) - 16) <= 1 && abs(int(bg[1]) - 25) <= 1 && abs(int(bg[2]) - 39) <= 1 && bg[3] == 255)
		changed := 0
		for i in 0 ..< WIDTH * HEIGHT {
			if pixels[i*4] != bg[0] || pixels[i*4+1] != bg[1] || pixels[i*4+2] != bg[2] do changed += 1
		}
		testing.expect(t, changed > 300 && changed < WIDTH * HEIGHT, "model occupies part of sampled image")
		first: [WIDTH * HEIGHT * 4]u8
		copy(first[:], pixels)

		cmd, result = target.begin(&output, clear)
		require(result == .SUCCESS)
		require(gpu.record(&renderer, cmd, extent, WIDTH, HEIGHT, quads) == .SUCCESS)
		require(target.end(&output) == .SUCCESS)
		pixels = target.pixels(&output)
		changed = 0
		for byte, i in first {
			if byte != pixels[i] do changed += 1
		}
		testing.expect(t, changed > 300, "rotation changes sampled pixels")

		// Retire the first view, then bind a different image at the original angle.
		replacement: Model
		require(init(&replacement, device.handles, WIDTH, HEIGHT) == .SUCCESS)
		defer destroy(&replacement)
		require(draw(&replacement, 0.3, 1) == .SUCCESS)
		require(gpu.set_image(&renderer, 1, replacement.image) == .SUCCESS)
		destroy(&model)
		cmd, result = target.begin(&output, clear)
		require(result == .SUCCESS)
		require(gpu.record(&renderer, cmd, extent, WIDTH, HEIGHT, quads) == .SUCCESS)
		require(target.end(&output) == .SUCCESS)
		testing.expect(t, string(target.pixels(&output)) == string(first[:]), "new texture matches original angle")
	}
}

require :: proc(ok: bool, message := "Vulkan integration setup failed", loc := #caller_location) {
	if !ok do panic(message, loc)
}
