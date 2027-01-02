#+test
package integration
@(require) import ui ".."
@(require) import "../gpu"
@(require) import "../tests/offscreen"
@(require) import "core:math"
@(require) import "core:testing"
@(require) import vk "vendor:vulkan"
when #config(BIFROST_GPU, false) {
	Text_Case :: struct{ratio, size: f32}
	@(test)
	text_label :: proc(t: ^testing.T) {
		ctx: ui.UI
		require(ui.init(&ctx))
		defer ui.destroy(&ctx)
		extent := vk.Extent2D{WIDTH, HEIGHT}
		device: offscreen.Headless
		output: offscreen.Target
		open_readback(&device, &output, extent)
		defer offscreen.close(&device)
		defer offscreen.destroy(&output)
		renderer: gpu.Renderer
		font := &ctx.font
		require(gpu.init(&renderer, device.handles, output.pass, font.pixels, font.width, font.height) == .SUCCESS)
		defer gpu.destroy(&renderer)
		cases := [?]Text_Case{{1, 16}, {2, 30}}
		for c in cases {
			w, h := f32(WIDTH) / c.ratio, f32(HEIGHT) / c.ratio
			root := ui.begin(&ctx, w, h, pixel_ratio = c.ratio)
			ui.label(root, "L", {font_size = c.size})
			quads := ui.finish(&ctx)
			require(len(quads) == 1, "label must emit one glyph quad")
			box := quads[0].bounds
			want_min := [2]int{int(math.round(box.x * c.ratio)), int(math.round(box.y * c.ratio))}
			want_max := [2]int{int(math.round((box.x + box.w) * c.ratio)) - 1,
				int(math.round((box.y + box.h) * c.ratio)) - 1}
			pixels := gpu_draw_readback(&output, &renderer, extent, w, h, quads)
			expect_pixel(t, pixels, WIDTH - 2, HEIGHT - 2, {0, 0, 0, 255})
			peak, lo, hi, top_right := u8(0), u8(255), u8(0), 0
			ink_min, ink_max := [2]int{WIDTH, HEIGHT}, [2]int{-1, -1}
			for i in 0 ..< WIDTH * HEIGHT {
				v := pixels[4 * i]
				peak = max(peak, v)
				if v < 10 do continue
				if v <= 245 do lo, hi = min(lo, v), max(hi, v)
				at := [2]int{i % WIDTH, i / WIDTH}
				ink_min[0], ink_min[1] = min(ink_min[0], at[0]), min(ink_min[1], at[1])
				ink_max[0], ink_max[1] = max(ink_max[0], at[0]), max(ink_max[1], at[1])
				if 2 * at.x > want_min.x + want_max.x && 2 * at.y < want_min.y + want_max.y do top_right += 1
			}
			testing.expectf(t, peak >= 250 && hi > lo, "size %v scale %v", c.size, c.ratio)
			for k in 0 ..< 2 {
				ok := abs(ink_min[k] - want_min[k]) <= 1 && abs(ink_max[k] - want_max[k]) <= 1
				testing.expectf(t, ok, "size %v scale %v axis %d", c.size, c.ratio, k)
			}
			testing.expect_value(t, top_right, 0)
			delete(pixels)
		}
	}
}