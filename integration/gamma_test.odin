package integration

@(require) import "../gpu"
@(require) import "../scene"
@(require) import "../tests/offscreen"
@(require) import "core:testing"
@(require) import vk "vendor:vulkan"

when #config(BIFROST_GPU, false) {
	@(test)
	gamma_coverage :: proc(t: ^testing.T) {
		device: offscreen.Headless
		require(offscreen.open(&device) == .SUCCESS)
		defer offscreen.close(&device)
		extent := vk.Extent2D{WIDTH, HEIGHT}
		output: offscreen.Target
		require(offscreen.init(&output, device.handles, extent, readback = true, srgb = true) == .SUCCESS)
		defer offscreen.destroy(&output)

		atlas := [3]u8{0, 128, 255}
		renderer: gpu.Renderer
		require(gpu.init(&renderer, device.handles, output.pass, atlas[:], 3, 1, srgb = true) == .SUCCESS)
		defer gpu.destroy(&renderer)

		// Half coverage is 128/255. The ink weight is mix(0.62, 1.6, luma) with luma weights 0.2126, 0.7152, 0.0722.
		// Without that weight, white on black would encode to about 188.
		Case :: struct {
			ink, bg, half: [4]u8,
		}
		cases := [?]Case{
			{ink = {0, 0, 0, 255}, bg = {255, 255, 255, 255}, half = {166, 166, 166, 255}},
			{ink = {255, 255, 255, 255}, bg = {0, 0, 0, 255}, half = {167, 167, 167, 255}},
			{ink = {255, 0, 0, 255}, bg = {0, 0, 0, 255}, half = {196, 0, 0, 255}},
			{ink = {0, 0, 255, 255}, bg = {0, 0, 0, 255}, half = {0, 0, 202, 255}},
		}
		for c in cases {
			color: scene.Color
			clear: [4]f32
			for k in 0 ..< 4 {
				color[k] = f32(c.ink[k]) / 255
				clear[k] = f32(c.bg[k]) / 255
			}
			quads: [3]scene.Quad
			for &q, i in quads {
				u := (f32(i) + 0.5) / 3
				q = {
					bounds = {f32(i * 8), 0, 8, 8}, clip = {0, 0, WIDTH, HEIGHT},
					color = color, uv = {u, 0.5, u, 0.5},
				}
			}
			cmd, result := offscreen.begin(&output, clear)
			require(result == .SUCCESS)
			require(gpu.record(&renderer, cmd, extent, WIDTH, HEIGHT, quads[:]) == .SUCCESS)
			require(offscreen.end(&output) == .SUCCESS)
			pixels := offscreen.pixels(&output)
			expect_pixel(t, pixels, 4, 4, c.bg)
			expect_pixel(t, pixels, 12, 4, c.half)
			expect_pixel(t, pixels, 20, 4, c.ink)
		}
	}
}
