package integration

import ui ".."
@(require) import "../gpu"
@(require) import "../scene"
@(require) import target "../tests/offscreen"
@(require) import "core:testing"
@(require) import "core:slice"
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
			if x >= 28 && x < 42 && y >= 32 && y < 44 {
				c = {255, 0, 255}
				if x >= 31 && x < 33 && y >= 35 && y < 37 do c = {0, 255, 0}
			}
			o := (y * BB_TW + x) * 4
			buf[o], buf[o + 1], buf[o + 2], buf[o + 3] = c[0], c[1], c[2], 255
		}
	}
	return buf
}

// Exact CPU model of the 5x5 tent over a NEAREST-sampled texture. (ox, oy, sw, sh) maps UV [0,1]^2.
// Each tap is composited over `under` (backdrop colour, 0..255), then averaged. This equals the shader's
// premultiplied result by a different route, so the expectation stays independent.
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
		diff := int(got[c]) - int(want[c] + 0.5)
		if abs(diff) > tol do return false
	}
	return got[3] == 255
}

// Main UI tree: image index 1 at BB_FRAME, blur panel BB_PANEL, an opaque quad
// straddling the panel's right edge, labels on and off the panel, and quads below the image.
bb_build_main :: proc(ctx: ^ui.UI, blur: f32, pixel_ratio: f32) -> (quads: []scene.Quad, panel_b, over_b, label_b, out_label_b: scene.Rect) {
	root := ui.begin(ctx, BB_LW, BB_LH, {width = BB_LW, height = BB_LH, padding = {left = 16, top = 12}}, pixel_ratio = pixel_ratio)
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
	BB_Source :: struct {
		image:        vk.Image,
		memory:       vk.DeviceMemory,
		view:         vk.ImageView,
		sampler:      vk.Sampler,
		info:         vk.DescriptorImageInfo,
	}

	bb_mem_alloc :: proc(h: gpu.Handles, req: vk.MemoryRequirements, flags: vk.MemoryPropertyFlags) -> (vk.DeviceMemory, bool) {
		for i in 0 ..< h.memory.memoryTypeCount {
			if req.memoryTypeBits & (u32(1) << i) != 0 && flags <= h.memory.memoryTypes[i].propertyFlags {
				info := vk.MemoryAllocateInfo{sType = .MEMORY_ALLOCATE_INFO, allocationSize = req.size, memoryTypeIndex = i}
				mem: vk.DeviceMemory
				if h.api.AllocateMemory(h.device, &info, nil, &mem) == .SUCCESS do return mem, true
			}
		}
		return {}, false
	}

	bb_source_open :: proc(h: gpu.Handles, s: ^BB_Source, pixels: []u8) -> (result: vk.Result) {
		a, d := h.api, h.device
		size := len(pixels)
		image_info := vk.ImageCreateInfo{
			sType = .IMAGE_CREATE_INFO, imageType = .D2, format = .R8G8B8A8_UNORM,
			extent = {BB_TW, BB_TH, 1}, mipLevels = 1, arrayLayers = 1, samples = {._1},
			tiling = .OPTIMAL, usage = {.TRANSFER_DST, .SAMPLED}, sharingMode = .EXCLUSIVE,
		}
		a.CreateImage(d, &image_info, nil, &s.image) or_return
		defer if result != .SUCCESS do bb_source_close(h, s)
		req: vk.MemoryRequirements
		a.GetImageMemoryRequirements(d, s.image, &req)
		ok: bool
		s.memory, ok = bb_mem_alloc(h, req, {.DEVICE_LOCAL})
		if !ok do s.memory, ok = bb_mem_alloc(h, req, {})
		if !ok do return .ERROR_FEATURE_NOT_PRESENT
		a.BindImageMemory(d, s.image, s.memory, 0) or_return
		view_info := vk.ImageViewCreateInfo{
			sType = .IMAGE_VIEW_CREATE_INFO, image = s.image, viewType = .D2,
			format = .R8G8B8A8_UNORM, subresourceRange = {aspectMask = {.COLOR}, levelCount = 1, layerCount = 1},
		}
		a.CreateImageView(d, &view_info, nil, &s.view) or_return
		sampler_info := vk.SamplerCreateInfo{
			sType = .SAMPLER_CREATE_INFO, magFilter = .NEAREST, minFilter = .NEAREST, mipmapMode = .NEAREST,
			addressModeU = .CLAMP_TO_EDGE, addressModeV = .CLAMP_TO_EDGE, addressModeW = .CLAMP_TO_EDGE,
		}
		a.CreateSampler(d, &sampler_info, nil, &s.sampler) or_return

		staging: vk.Buffer
		staging_mem: vk.DeviceMemory
		buf_info := vk.BufferCreateInfo{sType = .BUFFER_CREATE_INFO, size = vk.DeviceSize(size), usage = {.TRANSFER_SRC}, sharingMode = .EXCLUSIVE}
		a.CreateBuffer(d, &buf_info, nil, &staging) or_return
		defer a.DestroyBuffer(d, staging, nil)
		a.GetBufferMemoryRequirements(d, staging, &req)
		smem, sok := bb_mem_alloc(h, req, {.HOST_VISIBLE, .HOST_COHERENT})
		if !sok do return .ERROR_FEATURE_NOT_PRESENT
		staging_mem = smem
		defer a.FreeMemory(d, staging_mem, nil)
		a.BindBufferMemory(d, staging, staging_mem, 0) or_return
		mapped: rawptr
		a.MapMemory(d, staging_mem, 0, vk.DeviceSize(size), {}, &mapped) or_return
		copy((cast([^]u8)mapped)[:size], pixels)
		a.UnmapMemory(d, staging_mem)

		pool_info := vk.CommandPoolCreateInfo{sType = .COMMAND_POOL_CREATE_INFO, queueFamilyIndex = h.family, flags = {.TRANSIENT}}
		pool: vk.CommandPool
		a.CreateCommandPool(d, &pool_info, nil, &pool) or_return
		defer a.DestroyCommandPool(d, pool, nil)
		alloc_info := vk.CommandBufferAllocateInfo{sType = .COMMAND_BUFFER_ALLOCATE_INFO, commandPool = pool, level = .PRIMARY, commandBufferCount = 1}
		cmd: vk.CommandBuffer
		a.AllocateCommandBuffers(d, &alloc_info, &cmd) or_return
		begin_info := vk.CommandBufferBeginInfo{sType = .COMMAND_BUFFER_BEGIN_INFO, flags = {.ONE_TIME_SUBMIT}}
		a.BeginCommandBuffer(cmd, &begin_info) or_return

		subres := vk.ImageSubresourceRange{aspectMask = {.COLOR}, levelCount = 1, layerCount = 1}
		b1 := vk.ImageMemoryBarrier{
			sType = .IMAGE_MEMORY_BARRIER, dstAccessMask = {.TRANSFER_WRITE},
			oldLayout = .UNDEFINED, newLayout = .TRANSFER_DST_OPTIMAL, image = s.image, subresourceRange = subres,
			srcQueueFamilyIndex = vk.QUEUE_FAMILY_IGNORED, dstQueueFamilyIndex = vk.QUEUE_FAMILY_IGNORED,
		}
		a.CmdPipelineBarrier(cmd, {.TOP_OF_PIPE}, {.TRANSFER}, {}, 0, nil, 0, nil, 1, &b1)
		region := vk.BufferImageCopy{imageSubresource = {aspectMask = {.COLOR}, layerCount = 1}, imageExtent = {BB_TW, BB_TH, 1}}
		a.CmdCopyBufferToImage(cmd, staging, s.image, .TRANSFER_DST_OPTIMAL, 1, &region)
		b2 := vk.ImageMemoryBarrier{
			sType = .IMAGE_MEMORY_BARRIER, srcAccessMask = {.TRANSFER_WRITE}, dstAccessMask = {.SHADER_READ},
			oldLayout = .TRANSFER_DST_OPTIMAL, newLayout = .SHADER_READ_ONLY_OPTIMAL, image = s.image, subresourceRange = subres,
			srcQueueFamilyIndex = vk.QUEUE_FAMILY_IGNORED, dstQueueFamilyIndex = vk.QUEUE_FAMILY_IGNORED,
		}
		a.CmdPipelineBarrier(cmd, {.TRANSFER}, {.FRAGMENT_SHADER}, {}, 0, nil, 0, nil, 1, &b2)
		a.EndCommandBuffer(cmd) or_return
		submit := vk.SubmitInfo{sType = .SUBMIT_INFO, commandBufferCount = 1, pCommandBuffers = &cmd}
		a.QueueSubmit(h.queue, 1, &submit, 0) or_return
		a.QueueWaitIdle(h.queue) or_return

		s.info = {sampler = s.sampler, imageView = s.view, imageLayout = .SHADER_READ_ONLY_OPTIMAL}
		return .SUCCESS
	}

	bb_source_close :: proc(h: gpu.Handles, s: ^BB_Source) {
		a, d := h.api, h.device
		if s.sampler != 0 do a.DestroySampler(d, s.sampler, nil)
		if s.view != 0 do a.DestroyImageView(d, s.view, nil)
		if s.image != 0 do a.DestroyImage(d, s.image, nil)
		if s.memory != 0 do a.FreeMemory(d, s.memory, nil)
		s^ = {}
	}

	// Keep this value at a stable address until close. Open one at a time.
	BB_Fixture :: struct {
		device:   target.Headless,
		src:      BB_Source,
		ctx:      ui.UI,
		output:   target.Target,
		renderer: gpu.Renderer,
	}

	bb_fixture_open :: proc(f: ^BB_Fixture, pixels: []u8, scale: u32 = 1, srgb := false) {
		require(target.open(&f.device) == .SUCCESS, "Headless Vulkan device unavailable")
		h := f.device.handles
		require(bb_source_open(h, &f.src, pixels) == .SUCCESS)
		require(ui.init(&f.ctx))
		require(target.init(&f.output, h, {BB_LW * scale, BB_LH * scale}, readback = true, srgb = srgb) == .SUCCESS)
		font := &f.ctx.font
		images := [1]vk.DescriptorImageInfo{f.src.info}
		require(gpu.init(&f.renderer, h, f.output.pass, font.pixels, font.width, font.height, srgb = srgb, images = images[:]) == .SUCCESS)
	}

	bb_fixture_close :: proc(f: ^BB_Fixture) {
		gpu.destroy(&f.renderer)
		target.destroy(&f.output)
		ui.destroy(&f.ctx)
		bb_source_close(f.device.handles, &f.src)
		target.close(&f.device)
	}

	// The caller deletes the returned pixels.
	bb_draw :: proc(f: ^BB_Fixture, quads: []scene.Quad, clear := [4]f32{0, 0, 0, 1}) -> []u8 {
		cmd, res := target.begin(&f.output, clear)
		require(res == .SUCCESS)
		require(gpu.record(&f.renderer, cmd, f.output.extent, BB_LW, BB_LH, quads) == .SUCCESS)
		require(target.end(&f.output) == .SUCCESS)
		return slice.clone(target.pixels(&f.output))
	}

	bb_count_blur :: proc(quads: []scene.Quad) -> (int, scene.Quad) {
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

	@(test)
	backdrop_pixels :: proc(t: ^testing.T) {
		src_bytes := bb_source_pixels()
		defer delete(src_bytes)

		for srgb in ([?]bool{false, true}) {
			tol := 2 if !srgb else 3
			f: BB_Fixture
			bb_fixture_open(&f, src_bytes, srgb = srgb)
			defer bb_fixture_close(&f)

			q_off, panel_b, over_b, label_b, out_label_b := bb_build_main(&f.ctx, 0, 1)
			nb_off, _ := bb_count_blur(q_off)
			testing.expectf(t, nb_off == 0, "srgb=%v blur off emitted %d blur quads", srgb, nb_off)
			testing.expect_value(t, panel_b, BB_PANEL)
			off_px := bb_draw(&f, q_off)
			defer delete(off_px)

			q_on, panel_b2, _, _, _ := bb_build_main(&f.ctx, 4, 1)
			nb_on, bq := bb_count_blur(q_on)
			testing.expectf(t, nb_on == 1, "srgb=%v blur on expected 1 blur quad, got %d", srgb, nb_on)
			testing.expect_value(t, panel_b2, BB_PANEL)
			testing.expect_value(t, bq.bounds, BB_PANEL)
			testing.expect_value(t, bq.clip, BB_FRAME)
			on_px := bb_draw(&f, q_on)
			defer delete(on_px)

			// Sharp image pixels outside panel match source bytes.
			sx, sy := 4, 4
			sharp_px := bb_at(off_px, BB_LW, int(BB_FRAME.x) + sx, int(BB_FRAME.y) + sy)
			so := (sy * BB_TW + sx) * 4
			for c in 0 ..< 3 do testing.expectf(t, abs(int(sharp_px[c]) - int(src_bytes[so + c])) <= 1, "srgb=%v sharp image mismatch", srgb)

			// Every pixel outside the panel clip/visible rect is byte identical.
			vis := scene.intersect(bq.clip, bq.bounds)
			testing.expect_value(t, vis, BB_PANEL)
			outside_checked := 0
			for py in 0 ..< BB_LH {
				for px in 0 ..< BB_LW {
					lx, ly := f32(px) + 0.5, f32(py) + 0.5
					if !scene.contains(vis, lx, ly) {
						a, b := bb_at(off_px, BB_LW, px, py), bb_at(on_px, BB_LW, px, py)
						if a != b {
							testing.expectf(t, false, "srgb=%v pixel outside panel (%d,%d) changed: %v -> %v", srgb, px, py, a, b)
						}
						outside_checked += 1
					}
				}
			}
			testing.expect(t, outside_checked > BB_LW * BB_LH * 3 / 4, "outside coverage too small")

			// Rounded corner pixels outside radius are byte identical.
			corners := [?][2]int{{40, 32}, {41, 32}, {40, 33}, {95, 32}, {94, 32}, {95, 33}, {40, 71}, {41, 71}, {40, 70}, {95, 71}, {94, 71}, {95, 70}}
			for c in corners {
				testing.expectf(t, bb_at(off_px, BB_LW, c[0], c[1]) == bb_at(on_px, BB_LW, c[0], c[1]), "srgb=%v corner pixel (%d,%d) changed", srgb, c[0], c[1])
			}

			// Interior safe strip (away from rounded corners, overlapping quad and text).
			exact, differ, wrong_sep := 0, 0, 0
			for py in 39 ..= 65 {
				for px in 45 ..= 60 {
					lx, ly := f32(px) + 0.5, f32(py) + 0.5
					exp := bb_expected(src_bytes, BB_FRAME.x, BB_FRAME.y, BB_FRAME.w, BB_FRAME.h, lx, ly, 4)
					got := bb_at(on_px, BB_LW, px, py)
					if bb_close(got, exp, tol) {
						exact += 1
					} else {
						testing.expectf(t, false, "srgb=%v blur (%d,%d) got %v, expected %v", srgb, px, py, got, exp)
					}
					sharp := bb_at(off_px, BB_LW, px, py)
					md: int
					for c in 0 ..< 3 do md = max(md, abs(int(got[c]) - int(sharp[c])))
					if md > 20 do differ += 1
					wrong := bb_expected(src_bytes, panel_b.x, panel_b.y, BB_FRAME.w, BB_FRAME.h, lx, ly, 4)
					wd: f32
					for c in 0 ..< 3 do wd += abs(wrong[c] - exp[c])
					if wd > 90 do wrong_sep += 1
				}
			}
			testing.expectf(t, exact == 16 * 27, "srgb=%v exact interior pixels %d/432", srgb, exact)
			testing.expectf(t, differ > 200, "srgb=%v blur barely differs from sharp: %d", srgb, differ)
			testing.expectf(t, wrong_sep > 30, "srgb=%v test offset lacks negative-control separation: %d", srgb, wrong_sep)

			// Opaque solid quad on top of panel is unchanged inside and outside panel.
			testing.expect_value(t, over_b, scene.Rect{64, 44, 72, 10})
			over_px_checked := 0
			for py in 45 ..< 53 {
				for px in 65 ..< 134 {
					got_off := bb_at(off_px, BB_LW, px, py)
					got_on := bb_at(on_px, BB_LW, px, py)
					testing.expect(t, got_off == got_on, "solid quad on panel changed between off and on")
					testing.expect(t, abs(int(got_on[0]) - 0x10) <= 1 && abs(int(got_on[1]) - 0x20) <= 1 && abs(int(got_on[2]) - 0xf0) <= 1 && got_on[3] == 255, "solid quad color wrong")
					over_px_checked += 1
				}
			}
			testing.expect(t, over_px_checked > 400)

			// Text sharp on top of panel: full-coverage glyph cores reach white in both.
			lx0, ly0 := int(label_b.x) + 1, int(label_b.y)
			lx1, ly1 := int(label_b.x + label_b.w) - 1, int(label_b.y + label_b.h)
			white_off, white_on := 0, 0
			for py in ly0 ..< ly1 {
				for px in lx0 ..< lx1 {
					a, b := bb_at(off_px, BB_LW, px, py), bb_at(on_px, BB_LW, px, py)
					if a[0] >= 250 && a[1] >= 250 && a[2] >= 250 do white_off += 1
					if b[0] >= 250 && b[1] >= 250 && b[2] >= 250 do white_on += 1
				}
			}
			testing.expectf(t, white_off >= 3 && white_on == white_off, "srgb=%v text glyph cores not sharp on panel: off=%d on=%d", srgb, white_off, white_on)

			// Outside-image text exists and is byte identical (covered by outside check).
			ob := out_label_b
			out_ink := 0
			for py in int(ob.y) ..< int(ob.y + ob.h) {
				for px in int(ob.x) ..< int(ob.x + ob.w) {
					if py >= BB_LH do continue
					p := bb_at(off_px, BB_LW, px, py)
					if p[0] >= 240 do out_ink += 1
				}
			}
			testing.expect(t, out_ink >= 5, "outside label did not render")
		}
	}

	@(test)
	backdrop_dpi2 :: proc(t: ^testing.T) {
		src_bytes := bb_source_pixels()
		defer delete(src_bytes)
		off, on: [2][]u8
		defer for i in 0 ..< 2 {
			delete(off[i])
			delete(on[i])
		}
		for scale, i in ([?]u32{1, 2}) {
			f: BB_Fixture
			bb_fixture_open(&f, src_bytes, scale)
			defer bb_fixture_close(&f)
			quads, _, _, _, _ := bb_build_main(&f.ctx, 0, f32(scale))
			off[i] = bb_draw(&f, quads)
			quads, _, _, _, _ = bb_build_main(&f.ctx, 4, f32(scale))
			on[i] = bb_draw(&f, quads)
		}

		matches_1x, close_expected := 0, 0
		for py in 39 ..= 65 {
			for px in 45 ..= 60 {
				p1 := bb_at(on[0], BB_LW, px, py)
				exp := bb_expected(src_bytes, BB_FRAME.x, BB_FRAME.y, BB_FRAME.w, BB_FRAME.h, f32(px) + 0.5, f32(py) + 0.5, 4)
				if bb_close(p1, exp, 2) do matches_1x += 1
				for dy in 0 ..< 2 {
					for dx in 0 ..< 2 {
						x2, y2 := 2 * px + dx, 2 * py + dy
						p2 := bb_at(on[1], 2 * BB_LW, x2, y2)
						dmax: int
						for c in 0 ..< 4 do dmax = max(dmax, abs(int(p2[c]) - int(p1[c])))
						if dmax <= 1 do close_expected += 1
					}
				}
				// Outside panel at 2x must be byte identical between off and on.
			}
		}
		testing.expectf(t, matches_1x == 16 * 27, "1x reference did not match expected tent: %d", matches_1x)
		testing.expectf(t, close_expected == 16 * 27 * 4, "2x DPI blur differs from 1x logical blur: %d/%d", close_expected, 16 * 27 * 4)

		changed_outside := 0
		for py in 0 ..< 2 * BB_LH {
			for px in 0 ..< 2 * BB_LW {
				lx, ly := (f32(px) + 0.5) / 2, (f32(py) + 0.5) / 2
				if !scene.contains(BB_PANEL, lx, ly) {
					if bb_at(off[1], 2 * BB_LW, px, py) != bb_at(on[1], 2 * BB_LW, px, py) do changed_outside += 1
				}
			}
		}
		testing.expectf(t, changed_outside == 0, "2x outside panel changed pixels: %d", changed_outside)
	}

	@(test)
	backdrop_clip_scroll :: proc(t: ^testing.T) {
		src_bytes := bb_source_pixels()
		defer delete(src_bytes)
		f: BB_Fixture
		bb_fixture_open(&f, src_bytes)
		defer bb_fixture_close(&f)

		sc := ui.Scroll{y = 14}
		qo, pb_off, clip_b := bb_build_scroll(&f.ctx, 0, &sc)
		nb_off, _ := bb_count_blur(qo)
		testing.expect_value(t, nb_off, 0)
		off_px := bb_draw(&f, qo)
		defer delete(off_px)

		sc2 := ui.Scroll{y = 14}
		qn, pb_on, clip_b2 := bb_build_scroll(&f.ctx, 4, &sc2)
		nb_on, bq := bb_count_blur(qn)
		testing.expect_value(t, nb_on, 1)
		on_px := bb_draw(&f, qn)
		defer delete(on_px)

		want_b := scene.Rect{36, 16, 44, 64}
		testing.expect_value(t, pb_off, want_b)
		testing.expect_value(t, pb_on, want_b)
		testing.expectf(t, sc.y == 14 && sc2.y == 14, "scroll was clamped: %v, %v", sc.y, sc2.y)
		testing.expect_value(t, clip_b, scene.Rect{28, 24, 64, 44})
		testing.expect_value(t, clip_b2, clip_b)
		testing.expect_value(t, bq.clip, scene.Rect{28, 24, 64, 44})
		testing.expect_value(t, bq.bounds, want_b)
		testing.expectf(t, abs(bq.uv[1] - (want_b.y - BB_FRAME.y) / BB_TH) < 1e-6, "scrolled uv y wrong: %v", bq.uv)

		vis := scene.intersect(bq.clip, bq.bounds)
		testing.expect_value(t, vis, scene.Rect{36, 24, 44, 44})
		changed_outside := 0
		for py in 0 ..< BB_LH {
			for px in 0 ..< BB_LW {
				if !scene.contains(vis, f32(px) + 0.5, f32(py) + 0.5) {
					if bb_at(off_px, BB_LW, px, py) != bb_at(on_px, BB_LW, px, py) do changed_outside += 1
				}
			}
		}
		testing.expectf(t, changed_outside == 0, "pixels outside clipped scrolled blur changed: %d", changed_outside)

		matched, differed := 0, 0
		for py in 25 ..= 66 {
			for px in 37 ..= 78 {
				lx, ly := f32(px) + 0.5, f32(py) + 0.5
				exp := bb_expected(src_bytes, BB_FRAME.x, BB_FRAME.y, BB_FRAME.w, BB_FRAME.h, lx, ly, 4)
				if bb_close(bb_at(on_px, BB_LW, px, py), exp, 2) do matched += 1
				if bb_at(off_px, BB_LW, px, py) != bb_at(on_px, BB_LW, px, py) do differed += 1
			}
		}
		testing.expectf(t, matched == 42 * 42, "clipped scroll interior expected blur matched %d/%d", matched, 42 * 42)
		testing.expect(t, differed > 500, "clipped scroll interior did not blur")
	}

	@(test)
	backdrop_alpha :: proc(t: ^testing.T) {
		src_bytes := bb_source_pixels()
		defer delete(src_bytes)
		// Columns 36..51 are transparent with a loud hidden colour, 52..67 are partly transparent.
		for y in 28 ..< 52 {
			for x in 36 ..< 68 {
				o := (y * BB_TW + x) * 4
				if x < 52 {
					src_bytes[o], src_bytes[o + 1], src_bytes[o + 2], src_bytes[o + 3] = 0, 255, 0, 0
				} else {
					src_bytes[o + 3] = 96
				}
			}
		}

		f: BB_Fixture
		bb_fixture_open(&f, src_bytes)
		defer bb_fixture_close(&f)
		quads, _, _, _, _ := bb_build_main(&f.ctx, 4, 1)
		n, blur := bb_count_blur(quads)
		testing.expect_value(t, n, 1)
		// Draw the blur quad alone, with square corners, so every panel pixel shows only blur over the clear colour.
		blur.radius = 0
		px_out := bb_draw(&f, []scene.Quad{blur}, {0.25, 0.5, 0.75, 1})
		defer delete(px_out)

		under := [3]f32{63.75, 127.5, 191.25}
		matched, untouched := 0, 0
		for py in 32 ..< 72 {
			for px in 40 ..< 96 {
				got := bb_at(px_out, BB_LW, px, py)
				exp := bb_expected(src_bytes, BB_FRAME.x, BB_FRAME.y, BB_FRAME.w, BB_FRAME.h, f32(px) + 0.5, f32(py) + 0.5, 4, under)
				if bb_close(got, exp, 2) do matched += 1
				// All 25 taps are transparent here.
				if px >= 56 && px < 64 && py >= 44 && py < 60 && bb_close(got, under, 1) do untouched += 1
			}
		}
		testing.expectf(t, matched == 56 * 40, "alpha-weighted blur matched %d/%d", matched, 56 * 40)
		testing.expectf(t, untouched == 8 * 16, "transparent centre matched the backdrop at %d/%d", untouched, 8 * 16)
	}
}
