#+build darwin
package main

import "core:fmt"
import NS "core:sys/darwin/Foundation"
import MTL "vendor:darwin/Metal"
import "../../metal"
import "../../scene"

STAGING_ALIGN :: 256

main :: proc() {
	NS.scoped_autoreleasepool()
	device := MTL.CreateSystemDefaultDevice()
	if device == nil do panic("Metal device required")
	defer device->release()
	stream := metal.init(device)
	defer metal.release(&stream)
	err: ^NS.Error
	renderer, ready := metal.init_renderer(device, error_out = &err)
	if !ready {
		print_error(err)
		panic("Metal pipeline creation failed")
	}
	defer metal.release_renderer(&renderer)
	rgba_renderer, rgba_ready := metal.init_renderer(device, .RGBA8Unorm, &err)
	if !rgba_ready {
		print_error(err)
		panic("RGBA8Unorm pipeline creation failed")
	}
	metal.release_renderer(&rgba_renderer)

	// Atlas same-generation reuse, invalid dimensions, and refresh.
	atlas: metal.Atlas
	defer metal.release_atlas(&atlas)
	ink_a := [1]u8{64}
	if !metal.update_atlas(&atlas, device, ink_a[:], {1, 1}, 1) || atlas.buffer == nil do panic("atlas init failed")
	first_atlas := atlas.buffer
	if atlas.size != {1, 1} || atlas.generation != 1 do panic("atlas metadata mismatch")
	if !metal.update_atlas(&atlas, device, ink_a[:], {1, 1}, 1) || atlas.buffer != first_atlas do panic("atlas same-generation not reused")
	if metal.update_atlas(&atlas, device, ink_a[:], {0, 1}, 2) do panic("zero-width atlas accepted")
	if metal.update_atlas(&atlas, device, ink_a[:], {1, -1}, 2) do panic("negative-height atlas accepted")
	if metal.update_atlas(&atlas, device, ink_a[:], {max(i32), 2}, 2) do panic("overflowing atlas accepted")
	if metal.update_atlas(&atlas, device, ink_a[:], {65536, 32768}, 2) do panic("i32-overflowing atlas accepted")
	if metal.update_atlas(&atlas, device, ink_a[:], {2, 1}, 2) do panic("short atlas buffer accepted")
	if atlas.buffer != first_atlas || atlas.size != {1, 1} || atlas.generation != 1 do panic("invalid atlas update mutated state")
	ink_b := [2]u8{128, 255}
	if !metal.update_atlas(&atlas, device, ink_b[:], {2, 1}, 2) || atlas.buffer == nil do panic("atlas refresh failed")
	if atlas.size != {2, 1} || atlas.generation != 2 do panic("atlas refresh metadata mismatch")
	atlas_bytes := MTL.Buffer_contentsAsSlice(atlas.buffer, []u8)
	if atlas_bytes[0] != 128 || atlas_bytes[1] != 255 do panic("atlas refresh pixels mismatch")

	WIDTH :: 64
	HEIGHT :: 32
	STRIDE :: WIDTH * 4
	CLIP :: scene.Rect{0, 0, WIDTH, HEIGHT}
	WHITE :: scene.Color{1, 1, 1, 1}
	FULL_UV :: [4]f32{0, 0, 1, 1}

	td := MTL.TextureDescriptor_texture2DDescriptorWithPixelFormat(.BGRA8Unorm, WIDTH, HEIGHT, false)
	if td == nil do panic("texture descriptor failed")
	td->setStorageMode(.Private)
	td->setUsage({.RenderTarget})
	target := device->newTextureWithDescriptor(td)
	if target == nil do panic("offscreen texture failed")
	defer target->release()
	rp := MTL.RenderPassDescriptor_renderPassDescriptor()
	if rp == nil do panic("render pass descriptor failed")
	ca := rp->colorAttachments()->objectAtIndexedSubscript(0)
	ca->setTexture(target)
	ca->setLoadAction(.Clear)
	ca->setStoreAction(.Store)
	ca->setClearColor({0, 0, 0, 0})
	queue := device->newCommandQueue()
	if queue == nil do panic("command queue failed")
	defer queue->release()
	cb := queue->commandBuffer()
	if cb == nil do panic("command buffer failed")

	// Upload RGBA8 test textures via a shared buffer with 256-byte-aligned rows and offsets for discrete Macs.
	staging := device->newBufferWithLength(STAGING_ALIGN * (2 + 2 + 1 + 2), {})
	if staging == nil || staging->contents() == nil do panic("staging allocation failed")
	defer staging->release()
	staging_bytes := MTL.Buffer_contentsAsSlice(staging, []u8)
	staging_offset := 0
	upload := cb->blitCommandEncoder()
	if upload == nil do panic("upload blit encoder failed")
	red_data := [16]u8{255, 0, 0, 255, 255, 0, 0, 255, 255, 0, 0, 255, 255, 0, 0, 255}
	blue_data := [16]u8{0, 0, 255, 255, 0, 0, 255, 255, 0, 0, 255, 255, 0, 0, 255, 255}
	alpha_data := [16]u8{0, 255, 0, 128, 0, 255, 0, 128, 0, 255, 0, 128, 0, 255, 0, 128}
	split_data: [16 * 4]u8
	for x in 0 ..< 16 {
		i := x * 4
		split_data[i] = 255 if x < 8 else 0
		split_data[i + 2] = 0 if x < 8 else 255
		split_data[i + 3] = 255
	}
	red_tex := make_texture(device, upload, staging_bytes, &staging_offset, staging, 2, 2, red_data[:])
	defer red_tex->release()
	blue_tex := make_texture(device, upload, staging_bytes, &staging_offset, staging, 2, 2, blue_data[:])
	defer blue_tex->release()
	split_tex := make_texture(device, upload, staging_bytes, &staging_offset, staging, 16, 1, split_data[:])
	defer split_tex->release()
	alpha_tex := make_texture(device, upload, staging_bytes, &staging_offset, staging, 2, 2, alpha_data[:])
	defer alpha_tex->release()
	upload->endEncoding()
	images := [4]^MTL.Texture{red_tex, blue_tex, split_tex, alpha_tex}

	encoder := cb->renderCommandEncoderWithDescriptor(rp)
	if encoder == nil do panic("render encoder failed")
	draw_stream := metal.init(device)
	defer metal.release(&draw_stream)

	// Rejected preflights must not emit into the untouched region {0, 24, 16, 8}.
	bad: [1]scene.Quad
	bad[0] = {bounds = {0, 24, 16, 8}, clip = CLIP, color = {1, 0, 1, 1}, uv = FULL_UV}
	if metal.draw(&renderer, encoder, &draw_stream, bad[:], {WIDTH, HEIGHT}, nil, {}, images[:]) do panic("missing atlas accepted")
	bad[0].uv = {}
	bad[0].image = 1
	if metal.draw(&renderer, encoder, &draw_stream, bad[:], {WIDTH, HEIGHT}, atlas.buffer, atlas.size) do panic("unbound image accepted")
	bad[0].image = u32(len(images) + 1)
	if metal.draw(&renderer, encoder, &draw_stream, bad[:], {WIDTH, HEIGHT}, atlas.buffer, atlas.size, images[:]) do panic("out-of-range image accepted")
	bad[0].image = 1
	no_read := [1]^MTL.Texture{target}
	if metal.draw(&renderer, encoder, &draw_stream, bad[:], {WIDTH, HEIGHT}, atlas.buffer, atlas.size, no_read[:]) do panic("non-readable texture accepted")
	bad[0].image = 0
	bad[0].border_width = -4
	if metal.draw(&renderer, encoder, &draw_stream, bad[:], {WIDTH, HEIGHT}, atlas.buffer, atlas.size, images[:]) do panic("blur without image accepted")

	draw_quads := [12]scene.Quad{
		{bounds = {0, 0, 12, 16}, clip = CLIP, color = {0, 1, 0, 1}},
		{bounds = {4, 0, 16, 16}, clip = CLIP, color = WHITE, uv = FULL_UV, image = 1},
		{bounds = {12, 0, 12, 16}, clip = CLIP, color = {1, 1, 0, 1}},
		{bounds = {20, 0, 16, 16}, clip = CLIP, color = WHITE, uv = FULL_UV, image = 2},
		{bounds = {32, 0, 12, 16}, clip = CLIP, color = {0, 1, 1, 1}},
		{bounds = {38, 0, 6, 16}, clip = CLIP, color = WHITE, uv = FULL_UV, image = 1},
		{bounds = {40, 8, 4, 8}, clip = CLIP, color = WHITE, uv = FULL_UV, image = 2},
		{bounds = {48, 0, 16, 16}, clip = CLIP, color = WHITE, uv = FULL_UV, image = 3},
		// Clipped glyph sampling only texel 0 (128) of the refreshed 2x1 atlas.
		{bounds = {0, 16, 16, 6}, clip = {0, 16, 8, 6}, color = {0, 1, 0, 1}, uv = {0, 0, 0.25, 1}},
		{bounds = {16, 16, 8, 16}, clip = CLIP, color = {1, 0, 0, 1}},
		{bounds = {16, 16, 16, 16}, clip = CLIP, color = WHITE, uv = FULL_UV, image = 4},
		{bounds = {48, 16, 16, 16}, clip = CLIP, color = WHITE, border_width = -4, uv = FULL_UV, image = 3},
	}
	if !metal.draw(&renderer, encoder, &draw_stream, draw_quads[:], {WIDTH, HEIGHT}, atlas.buffer, atlas.size, images[:]) do panic("offscreen draw rejected")
	encoder->endEncoding()
	// Copy into a shared buffer so discrete Macs can read back a private texture.
	readback := device->newBufferWithLength(STRIDE * HEIGHT, {})
	if readback == nil do panic("readback allocation failed")
	defer readback->release()
	blit := cb->blitCommandEncoder()
	if blit == nil do panic("blit encoder failed")
	blit->copyFromTexture(target, 0, 0, {0, 0, 0}, {WIDTH, HEIGHT, 1}, readback, 0, STRIDE, STRIDE * HEIGHT)
	blit->endEncoding()
	cb->commit()
	cb->waitUntilCompleted()
	if cb->status() != .Completed do panic("command buffer failed")
	pixels := MTL.Buffer_contentsAsSlice(readback, []u8)

	// Interleaved solid and texture draw order.
	if !near(px(pixels, STRIDE, 2, 8), {0, 255, 0, 255}, 0) do panic("solid green missing")
	if !near(px(pixels, STRIDE, 8, 8), {255, 0, 0, 255}, 0) do panic("red texture order mismatch")
	if !near(px(pixels, STRIDE, 16, 8), {255, 255, 0, 255}, 0) do panic("solid yellow order mismatch")
	if !near(px(pixels, STRIDE, 22, 8), {0, 0, 255, 255}, 0) do panic("blue texture order mismatch")
	if !near(px(pixels, STRIDE, 34, 8), {0, 255, 255, 255}, 0) do panic("solid cyan order mismatch")
	if !near(px(pixels, STRIDE, 40, 4), {255, 0, 0, 255}, 0) do panic("overlapped red texture mismatch")
	if !near(px(pixels, STRIDE, 42, 12), {0, 0, 255, 255}, 0) do panic("overlapped blue texture mismatch")
	// Unblurred split image, blurred split image across red/blue, glyph, alpha, and untouched preflight region.
	if !near(px(pixels, STRIDE, 54, 8), {255, 0, 0, 255}, 0) do panic("split red mismatch")
	if !near(px(pixels, STRIDE, 57, 8), {0, 0, 255, 255}, 0) do panic("split blue mismatch")
	if !near(px(pixels, STRIDE, 54, 24), {170, 0, 85, 255}, 6) do panic("left blur mismatch")
	if !near(px(pixels, STRIDE, 57, 24), {85, 0, 170, 255}, 6) do panic("right blur mismatch")
	if !near(px(pixels, STRIDE, 3, 18), {0, 128, 0, 128}, 1) do panic("glyph coverage mismatch")
	if !near(px(pixels, STRIDE, 12, 18), {0, 0, 0, 0}, 0) do panic("glyph escaped clip")
	if !near(px(pixels, STRIDE, 20, 24), {127, 128, 0, 255}, 2) do panic("alpha texture blend over red mismatch")
	if !near(px(pixels, STRIDE, 28, 24), {0, 128, 0, 128}, 2) do panic("alpha texture over clear mismatch")
	if !near(px(pixels, STRIDE, 8, 28), {0, 0, 0, 0}, 0) do panic("rejected preflight draw emitted")

	quads: [4]scene.Quad
	quads[0].bounds = {10, 20, 320, 180}
	quads[3].image = 7
	first, n, started := metal.upload(&stream, quads[:1])
	if !started || n != 1 || first == nil do panic("initial upload failed")

	buffer, count, ok := metal.upload(&stream, quads[:])
	if !ok || count != 4 || buffer == nil do panic("buffer growth failed")
	mapped := MTL.Buffer_contentsAsSlice(buffer, []scene.Quad)
	if mapped[0].bounds != quads[0].bounds || mapped[3].image != 7 do panic("quad data changed")

	reused, _, valid := metal.upload(&stream, quads[:2])
	if !valid || reused != buffer do panic("buffer was not reused")
	quads[3].image = 0
	if !metal.supports(quads[:]) do panic("solid quad rejected")
	quads[3].image = 1
	if metal.supports(quads[:]) do panic("image quad must be rejected")
	if !metal.supports(quads[:], 1) do panic("bound image quad rejected")
	quads[3].border_width = -4
	if !metal.supports(quads[:], 1) do panic("image blur rejected")
	quads[3].image = 0
	if metal.supports(quads[:], 1) do panic("blur without image accepted")
}

print_error :: proc(err: ^NS.Error) {
	if err == nil do return
	if desc := err->localizedDescription(); desc != nil {
		if text := desc->UTF8String(); text != nil do fmt.eprintln(text)
	}
}

make_texture :: proc(
	device: ^MTL.Device, blit: ^MTL.BlitCommandEncoder, staging: []u8, offset: ^int,
	src: ^MTL.Buffer, w, h: int, data: []u8,
) -> ^MTL.Texture {
	if w <= 0 || h <= 0 || len(data) != w * h * 4 do panic("invalid texture data")
	if offset^ % STAGING_ALIGN != 0 do panic("staging offset must be 256-byte aligned")
	row_bytes := w * 4
	padded_row := (row_bytes + STAGING_ALIGN - 1) / STAGING_ALIGN * STAGING_ALIGN
	image_bytes := padded_row * h
	if offset^ + image_bytes > len(staging) do panic("staging buffer overflow")
	for y in 0 ..< h {
		dst := offset^ + y * padded_row
		src_row := y * row_bytes
		copy(staging[dst:dst + row_bytes], data[src_row:src_row + row_bytes])
	}
	td := MTL.TextureDescriptor_texture2DDescriptorWithPixelFormat(.RGBA8Unorm, NS.UInteger(w), NS.UInteger(h), false)
	if td == nil do panic("image descriptor failed")
	td->setStorageMode(.Private)
	td->setUsage({.ShaderRead})
	tex := device->newTextureWithDescriptor(td)
	if tex == nil do panic("image texture failed")
	blit->copyFromBuffer(src, NS.UInteger(offset^), NS.UInteger(padded_row), NS.UInteger(image_bytes), {NS.UInteger(w), NS.UInteger(h), 1}, tex, 0, 0, {0, 0, 0})
	offset^ += image_bytes
	return tex
}

px :: proc(pixels: []u8, stride, x, y: int) -> [4]u8 {
	i := y * stride + x * 4
	// Readback target is BGRA8Unorm; compare in RGBA order.
	return {pixels[i + 2], pixels[i + 1], pixels[i], pixels[i + 3]}
}

near :: proc(got, want: [4]u8, tol: int) -> bool {
	for i in 0 ..< 4 {
		if abs(int(got[i]) - int(want[i])) > tol do return false
	}
	return true
}
