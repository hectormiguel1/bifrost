package integration

@(require) import "../gpu"
@(require) import "../scene"
@(require) import target "../tests/offscreen"
import "core:testing"
@(require) import vk "vendor:vulkan"

WIDTH :: 64
HEIGHT :: 64

when #config(BIFROST_GPU, false) {
	@(test)
	offscreen :: proc(t: ^testing.T) {
		device: target.Headless
		require(target.open(&device) == .SUCCESS, "Headless Vulkan device unavailable")
		defer target.close(&device)
		extent := vk.Extent2D{WIDTH, HEIGHT}
		output: target.Target
		require(target.init(&output, device.handles, extent, readback = true) == .SUCCESS)
		defer target.destroy(&output)

		renderer: gpu.Renderer
		atlas := [8]u8{0, 51, 255, 255, 51, 102, 153, 204} // Four columns, two rows.
		require(gpu.init(&renderer, device.handles, output.pass, atlas[:], 4, 2) == .SUCCESS)
		defer gpu.destroy(&renderer)

		cmd, result := target.begin(&output, {0, 0, 0, 1})
		require(result == .SUCCESS)
		clip := scene.Rect{0, 0, WIDTH, HEIGHT}
		quads := []scene.Quad{
			{bounds = {4, 4, 16, 16}, clip = clip, color = {1, 0, 0, 1}},
			{bounds = {12, 4, 8, 8}, clip = clip, color = {0, 1, 0, 0.5}},
			{bounds = {28, 4, 16, 16}, clip = clip, color = {0, 0, 1, 1}, border_color = {1, 1, 1, 1}, radius = 4, border_width = 2},
			{bounds = {4, 28, 16, 16}, clip = {4, 28, 8, 16}, color = {1, 1, 0, 1}},
			{bounds = {28, 28, 12, 6}, clip = clip, color = {1, 1, 1, 1}, uv = {0, 0, 1, 1}},
		}
		require(gpu.record(&renderer, cmd, extent, WIDTH, HEIGHT, quads) == .SUCCESS)
		require(target.end(&output) == .SUCCESS)

		pixels := target.pixels(&output)
		expect_pixel(t, pixels, 8, 8, {255, 0, 0, 255})
		expect_pixel(t, pixels, 16, 8, {127, 128, 0, 255})
		expect_pixel(t, pixels, 36, 12, {0, 0, 255, 255})
		expect_pixel(t, pixels, 36, 4, {255, 255, 255, 255})
		// The border is exactly two pixels thick.
		expect_pixel(t, pixels, 36, 5, {255, 255, 255, 255})
		expect_pixel(t, pixels, 36, 6, {0, 0, 255, 255})
		expect_pixel(t, pixels, 36, 17, {0, 0, 255, 255})
		expect_pixel(t, pixels, 36, 18, {255, 255, 255, 255})
		expect_pixel(t, pixels, 28, 4, {0, 0, 0, 255})
		expect_pixel(t, pixels, 8, 36, {255, 255, 0, 255})
		expect_pixel(t, pixels, 16, 36, {0, 0, 0, 255})
		// Each texel covers 3x3 pixels, so the middle pixel samples the texel centre.
		for ink, i in atlas {
			expect_pixel(t, pixels, 29 + 3 * (i % 4), 29 + 3 * (i / 4), {ink, ink, ink, 255})
		}
		// One pixel past a centre blends one third of the next texel.
		expect_pixel(t, pixels, 29, 30, {17, 17, 17, 255})
		expect_pixel(t, pixels, 35, 30, {221, 221, 221, 255})
		expect_pixel(t, pixels, 30, 32, {68, 68, 68, 255})

		// The host can reuse its handles after the renderer is destroyed.
		gpu.destroy(&renderer)
		_, result = target.begin(&output, {0.25, 0.5, 0.75, 1})
		require(result == .SUCCESS)
		require(target.end(&output) == .SUCCESS)
		expect_pixel(t, target.pixels(&output), 0, 0, {64, 128, 191, 255})

		target.destroy(&output)
		require(target.init(&output, device.handles, extent) == .SUCCESS)
		for _ in 0 ..< 2 {
			_, result = target.begin(&output, {0, 0, 0, 1})
			require(result == .SUCCESS)
			require(target.end(&output) == .SUCCESS)
			testing.expect(t, target.pixels(&output) == nil)
		}
	}
}

expect_pixel :: proc(t: ^testing.T, pixels: []u8, x, y: int, expected: [4]u8, loc := #caller_location) {
	offset := (y * WIDTH + x) * 4
	for i in 0 ..< 4 {
		testing.expectf(t, abs(int(pixels[offset + i]) - int(expected[i])) <= 1, "pixel (%d, %d), channel %d: got %d, expected %d", x, y, i, pixels[offset + i], expected[i], loc = loc)
	}
}

require :: proc(ok: bool, message := "Vulkan integration setup failed", loc := #caller_location) {
	if !ok do panic(message, loc)
}
