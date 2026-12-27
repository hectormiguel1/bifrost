package integration

@(require) import ui ".."
@(require) import "../gpu"
@(require) import "../tests/offscreen"
@(require) import "core:math"
@(require) import "core:testing"
@(require) import vk "vendor:vulkan"

when #config(BIFROST_GPU, false) {
	@(test)
	text_label :: proc(t: ^testing.T) {
		ctx: ui.UI
		require(ui.init(&ctx))
		defer ui.destroy(&ctx)
		device: offscreen.Headless
		require(offscreen.open(&device) == .SUCCESS)
		defer offscreen.close(&device)
		extent := vk.Extent2D{WIDTH, HEIGHT}
		output: offscreen.Target
		require(offscreen.init(&output, device.handles, extent, readback = true) == .SUCCESS)
		defer offscreen.destroy(&output)
		renderer: gpu.Renderer
		font := &ctx.font
		require(gpu.init(&renderer, device.handles, output.pass, font.pixels, font.width, font.height) == .SUCCESS)
		defer gpu.destroy(&renderer)

		for ratio in ([?]f32{1, 1.25, 1.5, 2}) {
			w, h := f32(WIDTH) / ratio, f32(HEIGHT) / ratio
			for size in ([?]f32{16, 30}) {
				root := ui.begin(&ctx, w, h, pixel_ratio = ratio)
				ui.label(root, "L", {font_size = size})
				quads := ui.finish(&ctx)
				require(len(quads) == 1, "label must emit one glyph quad")
				box := quads[0].bounds
				want_min := [2]int{int(math.round(box.x * ratio)), int(math.round(box.y * ratio))}
				want_max := [2]int{int(math.round((box.x + box.w) * ratio)) - 1, int(math.round((box.y + box.h) * ratio)) - 1}
				cmd, result := offscreen.begin(&output, {0, 0, 0, 1})
				require(result == .SUCCESS)
				require(gpu.record(&renderer, cmd, extent, w, h, quads) == .SUCCESS)
				require(offscreen.end(&output) == .SUCCESS)
				pixels := offscreen.pixels(&output)
				expect_pixel(t, pixels, WIDTH - 2, HEIGHT - 2, {0, 0, 0, 255})

				// Solid stems and antialiased edges must both reach the target.
				peak, lo, hi := u8(0), u8(255), u8(0)
				ink_min, ink_max := [2]int{WIDTH, HEIGHT}, [2]int{-1, -1}
				top_right := 0
				for i in 0 ..< WIDTH * HEIGHT {
					v := pixels[4 * i]
					peak = max(peak, v)
					if v < 10 do continue
					if v <= 245 do lo, hi = min(lo, v), max(hi, v)
					at := [2]int{i % WIDTH, i / WIDTH}
					for k in 0 ..< 2 {
						ink_min[k] = min(ink_min[k], at[k])
						ink_max[k] = max(ink_max[k], at[k])
					}
					if 2 * at.x > want_min.x + want_max.x && 2 * at.y < want_min.y + want_max.y do top_right += 1
				}
				testing.expectf(t, peak >= 250 && hi > lo, "size %v, scale %v, peak %v, edges %v..%v", size, ratio, peak, lo, hi)
				for k in 0 ..< 2 {
					testing.expectf(t, abs(ink_min[k] - want_min[k]) <= 1 && abs(ink_max[k] - want_max[k]) <= 1, "size %v, scale %v, axis %d: ink %v..%v, quad %v..%v", size, ratio, k, ink_min[k], ink_max[k], want_min[k], want_max[k])
				}
				// An upright L leaves its upper right quarter empty.
				testing.expectf(t, top_right == 0, "size %v, scale %v: %d ink pixels in the upper right", size, ratio, top_right)
			}
		}
	}
}
