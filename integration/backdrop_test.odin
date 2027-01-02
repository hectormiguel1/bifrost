#+test
package integration
import ui ".."
@(require) import "../gpu"
@(require) import "../scene"
@(require) import target "../tests/offscreen"
@(require) import "core:testing"
@(require) import vk "vendor:vulkan"
BB_LW :: 200
BB_LH :: 160
BB_TW :: 128
BB_TH :: 96
BB_FRAME :: scene.Rect{16, 12, BB_TW, BB_TH}
BB_PANEL :: scene.Rect{40, 32, 56, 40}
bb_source_pixels :: proc() -> []u8 {
	buf := make([]u8, BB_TW * BB_TH * 4)
	for y in 0 ..< BB_TH {
		for x in 0 ..< BB_TW {
			c := [3]u8{30, 60, 90}
			if (x / 4 + y / 4) % 2 == 0 do c = {210, 190, 80}
			c[0] = u8((int(c[0]) + x) % 256)
			c[1] = u8((int(c[1]) + y * 2) % 256)
			if x >= 28 && x < 42 && y >= 32 && y < 44 do c = {255, 0, 255}
			if x >= 31 && x < 33 && y >= 35 && y < 37 do c = {0, 255, 0}
			o := (y * BB_TW + x) * 4
			buf[o], buf[o + 1], buf[o + 2], buf[o + 3] = c[0], c[1], c[2], 255
		}
	}
	return buf
}
// Exact CPU model of the 5x5 tent over a NEAREST-sampled texture, composited over `under` then averaged.
bb_expected :: proc(src: []u8, ox, oy, sw, sh, lx, ly, r: f32, under := [3]f32{}) -> [3]f32 {
	u0 := (lx - ox) / sw
	v0 := (ly - oy) / sh
	step_x := r * (1 / sw) * 0.5
	step_y := r * (1 / sh) * 0.5
	wts := [5]f32{1, 2, 3, 2, 1}
	sum: [3]f32
	wsum: f32
	for ky in -2 ..= 2 {
		for kx in -2 ..= 2 {
			u := clamp(u0 + f32(kx) * step_x, 0.5 / f32(BB_TW), 1 - 0.5 / f32(BB_TW))
			v := clamp(v0 + f32(ky) * step_y, 0.5 / f32(BB_TH), 1 - 0.5 / f32(BB_TH))
			tx := clamp(int(u * f32(BB_TW)), 0, BB_TW - 1)
			ty := clamp(int(v * f32(BB_TH)), 0, BB_TH - 1)
			w := wts[kx + 2] * wts[ky + 2]
			idx := (ty * BB_TW + tx) * 4
			a := f32(src[idx + 3]) / 255
			for c in 0 ..< 3 do sum[c] += (f32(src[idx + c]) * a + under[c] * (1 - a)) * w
			wsum += w
		}
	}
	return {sum[0] / wsum, sum[1] / wsum, sum[2] / wsum}
}
bb_at :: proc(pixels: []u8, width, px, py: int) -> [4]u8 {
	o := (py * width + px) * 4
	return {pixels[o], pixels[o + 1], pixels[o + 2], pixels[o + 3]}
}
bb_close :: proc(got: [4]u8, want: [3]f32, tol: int) -> bool {
	for c in 0 ..< 3 {
		if abs(int(got[c]) - int(want[c] + 0.5)) > tol do return false
	}
	return got[3] == 255
}
bb_build_main :: proc(ctx: ^ui.UI, blur: f32, pixel_ratio: f32) -> (
	quads: []scene.Quad, panel_b, over_b, label_b, out_label_b: scene.Rect,
) {
	root := ui.begin(ctx, BB_LW, BB_LH, {width = BB_LW, height = BB_LH, padding = {left = 16, top = 12}},
		pixel_ratio = pixel_ratio)
	img := ui.image(root, 1, {width = BB_TW, height = BB_TH})
	slot_a := ui.div(img, {width = 128, height = 24, padding = {left = 24, top = 20}})
	panel := ui.div(slot_a, {width = 56, height = 40, radius = 6, backdrop_blur = blur})
	slot_b := ui.div(img, {width = 128, height = 56, padding = {left = 48, top = 8}})
	over := ui.div(slot_b, {width = 72, height = 10, bg = ui.rgb(0x1020f0)})
	label := ui.label(slot_b, "HI", {font_size = 18, fg = ui.rgb(0xffffff)})
	outside := ui.div(root, {width = 180, height = 40, padding = {left = 2, top = 4}})
	ui.div(outside, {width = 40, height = 12, bg = ui.rgb(0x20c040)})
	out_label := ui.label(outside, "OUT", {font_size = 14, fg = ui.rgb(0xffc040)})
	quads = ui.finish(ctx)
	return quads, ui.bounds(panel), ui.bounds(over), ui.bounds(label), ui.bounds(out_label)
}
bb_build_scroll :: proc(ctx: ^ui.UI, blur: f32, sc: ^ui.Scroll) -> (quads: []scene.Quad, panel_b, clip: scene.Rect) {
	root := ui.begin(ctx, BB_LW, BB_LH, {width = BB_LW, height = BB_LH, padding = {left = 16, top = 12}})
	img := ui.image(root, 1, {width = BB_TW, height = BB_TH, clip = true, padding = {left = 12, top = 12}})
	clipper := ui.div(img, {id = 4242, width = 64, height = 44, clip = true, scroll = sc, padding = {left = 8, top = 6}})
	panel := ui.div(clipper, {width = 44, height = 64, radius = 0, backdrop_blur = blur})
	quads = ui.finish(ctx)
	return quads, ui.bounds(panel), ui.bounds(clipper)
}
when #config(BIFROST_GPU, false) {
	BB_Fixture :: struct {
		device: target.Headless, src: Sampled_Rgba8, ctx: ui.UI, output: target.Target, renderer: gpu.Renderer,
	}
	bb_fixture_open :: proc(f: ^BB_Fixture, pixels: []u8, scale: u32 = 1, srgb := false) {
		require(target.open(&f.device) == .SUCCESS, "Headless Vulkan device unavailable")
		h := f.device.handles
		require(sampled_rgba8_open(h, &f.src, pixels, BB_TW, BB_TH) == .SUCCESS)
		require(ui.init(&f.ctx))
		require(target.init(&f.output, h, {BB_LW * scale, BB_LH * scale}, readback = true, srgb = srgb) == .SUCCESS)
		images := [1]vk.DescriptorImageInfo{f.src.info}
		font := &f.ctx.font
		require(gpu.init(&f.renderer, h, f.output.pass, font.pixels, font.width, font.height,
			srgb = srgb, images = images[:]) == .SUCCESS)
	}
	bb_fixture_close :: proc(f: ^BB_Fixture) {
		gpu.destroy(&f.renderer)
		target.destroy(&f.output)
		ui.destroy(&f.ctx)
		h := f.device.handles
		a, d := h.api, h.device
		if f.src.sampler != 0 do a.DestroySampler(d, f.src.sampler, nil)
		if f.src.view != 0 do a.DestroyImageView(d, f.src.view, nil)
		if f.src.image != 0 do a.DestroyImage(d, f.src.image, nil)
		if f.src.memory != 0 do a.FreeMemory(d, f.src.memory, nil)
		f.src = {}
		target.close(&f.device)
	}
	bb_blur_quad :: proc(quads: []scene.Quad) -> (int, scene.Quad) {
		n: int
		bq: scene.Quad
		for q in quads {
			if q.border_width < 0 {
				n += 1
				bq = q
			}
		}
		return n, bq
	}
	bb_outside :: proc(off, on: []u8, w, h: int, vis: scene.Rect, scale: f32 = 1) -> int {
		changed := 0
		for py in 0 ..< h {
			for px in 0 ..< w {
				if scene.contains(vis, (f32(px) + 0.5) / scale, (f32(py) + 0.5) / scale) do continue
				if bb_at(off, w, px, py) != bb_at(on, w, px, py) do changed += 1
			}
		}
		return changed
	}
	bb_match :: proc(src, pxs: []u8, w, x0, x1, y0, y1, tol: int, under := [3]f32{}) -> int {
		n := 0
		for py in y0 ..< y1 {
			for px in x0 ..< x1 {
				lx, ly := f32(px) + 0.5, f32(py) + 0.5
				exp := bb_expected(src, BB_FRAME.x, BB_FRAME.y, BB_FRAME.w, BB_FRAME.h, lx, ly, 4, under)
				if bb_close(bb_at(pxs, w, px, py), exp, tol) do n += 1
			}
		}
		return n
	}
	@(test)
	backdrop_blur :: proc(t: ^testing.T) {
		src := bb_source_pixels()
		defer delete(src)
		for srgb in ([?]bool{false, true}) {
			tol := 2 if !srgb else 3
			f: BB_Fixture
			bb_fixture_open(&f, src, srgb = srgb)
			q_off, _, _, _, _ := bb_build_main(&f.ctx, 0, 1)
			nb_off, _ := bb_blur_quad(q_off)
			testing.expect_value(t, nb_off, 0)
			off_px := gpu_draw_readback(&f.output, &f.renderer, f.output.extent, BB_LW, BB_LH, q_off)
			q_on, _, _, _, _ := bb_build_main(&f.ctx, 4, 1)
			nb_on, bq := bb_blur_quad(q_on)
			testing.expect_value(t, nb_on, 1)
			on_px := gpu_draw_readback(&f.output, &f.renderer, f.output.extent, BB_LW, BB_LH, q_on)
			vis := scene.intersect(bq.clip, bq.bounds)
			testing.expect_value(t, bb_outside(off_px, on_px, BB_LW, BB_LH, vis), 0)
			testing.expectf(t, bb_match(src, on_px, BB_LW, 45, 61, 39, 66, tol) == 16 * 27, "srgb=%v tent", srgb)
			delete(on_px)
			delete(off_px)
			bb_fixture_close(&f)
		}
		off, on: [2][]u8
		defer for i in 0 ..< 2 {
			delete(off[i])
			delete(on[i])
		}
		for scale, i in ([?]u32{1, 2}) {
			f: BB_Fixture
			bb_fixture_open(&f, src, scale)
			pr := f32(scale)
			q0, _, _, _, _ := bb_build_main(&f.ctx, 0, pr)
			off[i] = gpu_draw_readback(&f.output, &f.renderer, f.output.extent, BB_LW, BB_LH, q0)
			q1, _, _, _, _ := bb_build_main(&f.ctx, 4, pr)
			on[i] = gpu_draw_readback(&f.output, &f.renderer, f.output.extent, BB_LW, BB_LH, q1)
			bb_fixture_close(&f)
		}
		testing.expectf(t, bb_match(src, on[0], BB_LW, 45, 61, 39, 66, 2) == 16 * 27, "1x tent")
		close := 0
		for py in 39 ..= 65 {
			for px in 45 ..= 60 {
				p1 := bb_at(on[0], BB_LW, px, py)
				for dy in 0 ..< 2 {
					for dx in 0 ..< 2 {
						p2 := bb_at(on[1], 2 * BB_LW, 2 * px + dx, 2 * py + dy)
						dmax: int
						for c in 0 ..< 4 do dmax = max(dmax, abs(int(p2[c]) - int(p1[c])))
						if dmax <= 1 do close += 1
					}
				}
			}
		}
		testing.expect_value(t, close, 16 * 27 * 4)
		testing.expect_value(t, bb_outside(off[1], on[1], 2 * BB_LW, 2 * BB_LH, BB_PANEL, 2), 0)
		f: BB_Fixture
		bb_fixture_open(&f, src)
		defer bb_fixture_close(&f)
		sc := ui.Scroll{y = 14}
		qo, _, clip_b := bb_build_scroll(&f.ctx, 0, &sc)
		nb_qo, _ := bb_blur_quad(qo)
		testing.expect_value(t, nb_qo, 0)
		off_px := gpu_draw_readback(&f.output, &f.renderer, f.output.extent, BB_LW, BB_LH, qo)
		sc2 := ui.Scroll{y = 14}
		qn, pb, _ := bb_build_scroll(&f.ctx, 4, &sc2)
		nb_scroll_on, bq := bb_blur_quad(qn)
		testing.expect_value(t, nb_scroll_on, 1)
		on_px := gpu_draw_readback(&f.output, &f.renderer, f.output.extent, BB_LW, BB_LH, qn)
		want_b := scene.Rect{36, 16, 44, 64}
		testing.expect_value(t, pb, want_b)
		testing.expect_value(t, clip_b, scene.Rect{28, 24, 64, 44})
		vis := scene.intersect(bq.clip, bq.bounds)
		testing.expect_value(t, bb_outside(off_px, on_px, BB_LW, BB_LH, vis), 0)
		testing.expectf(t, bb_match(src, on_px, BB_LW, 37, 79, 25, 67, 2) == 42 * 42, "scroll tent")
		for y in 28 ..< 52 {
			for x in 36 ..< 68 {
				o := (y * BB_TW + x) * 4
				if x < 52 do src[o], src[o + 1], src[o + 2], src[o + 3] = 0, 255, 0, 0
				if x >= 52 do src[o + 3] = 96
			}
		}
		bb_fixture_close(&f)
		bb_fixture_open(&f, src)
		quads, _, _, _, _ := bb_build_main(&f.ctx, 4, 1)
		n, blur := bb_blur_quad(quads)
		testing.expect_value(t, n, 1)
		blur.radius = 0
		under := [3]f32{63.75, 127.5, 191.25}
		px_out := gpu_draw_readback(&f.output, &f.renderer, f.output.extent, BB_LW, BB_LH, []scene.Quad{blur},
			{0.25, 0.5, 0.75, 1})
		testing.expectf(t, bb_match(src, px_out, BB_LW, 40, 96, 32, 72, 2, under) == 56 * 40, "alpha blur")
		alpha_hole := [?][2]int{{58, 50}, {61, 50}, {58, 57}, {61, 57}}
		for p in alpha_hole do testing.expect(t, bb_close(bb_at(px_out, BB_LW, p[0], p[1]), under, 1))
		delete(px_out)
		delete(on_px)
		delete(off_px)
	}
}