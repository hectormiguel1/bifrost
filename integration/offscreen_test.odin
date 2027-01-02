#+test
package integration
@(require) import "../gpu"
@(require) import "../scene"
@(require) import target "../tests/offscreen"
import "core:testing"
@(require) import vk "vendor:vulkan"
WIDTH :: 64
HEIGHT :: 64
when #config(BIFROST_GPU, false) {
	gpu_alloc_mem :: proc(h: gpu.Handles, req: vk.MemoryRequirements, flags: vk.MemoryPropertyFlags,
		out: ^vk.DeviceMemory) -> bool {
		for i in 0 ..< h.memory.memoryTypeCount {
			if req.memoryTypeBits & (u32(1) << i) == 0 do continue
			if !(flags <= h.memory.memoryTypes[i].propertyFlags) do continue
			info := vk.MemoryAllocateInfo{sType = .MEMORY_ALLOCATE_INFO, allocationSize = req.size, memoryTypeIndex = i}
			if h.api.AllocateMemory(h.device, &info, nil, out) == .SUCCESS do return true
		}
		return false
	}
	Sampled_Rgba8 :: struct {
		image: vk.Image, memory: vk.DeviceMemory, view: vk.ImageView, sampler: vk.Sampler,
		info: vk.DescriptorImageInfo,
	}
	sampled_rgba8_open :: proc(h: gpu.Handles, s: ^Sampled_Rgba8, pixels: []u8, w, h_px: int) -> (result: vk.Result) {
		a, d, size := h.api, h.device, len(pixels)
		image_info := vk.ImageCreateInfo{sType = .IMAGE_CREATE_INFO, imageType = .D2, format = .R8G8B8A8_UNORM,
			extent = {u32(w), u32(h_px), 1}, mipLevels = 1, arrayLayers = 1, samples = {._1},
			tiling = .OPTIMAL, usage = {.TRANSFER_DST, .SAMPLED}, sharingMode = .EXCLUSIVE}
		a.CreateImage(d, &image_info, nil, &s.image) or_return
		defer if result != .SUCCESS {
			if s.sampler != 0 do a.DestroySampler(d, s.sampler, nil)
			if s.view != 0 do a.DestroyImageView(d, s.view, nil)
			if s.image != 0 do a.DestroyImage(d, s.image, nil)
			if s.memory != 0 do a.FreeMemory(d, s.memory, nil)
			s^ = {}
		}
		req: vk.MemoryRequirements
		a.GetImageMemoryRequirements(d, s.image, &req)
		if !gpu_alloc_mem(h, req, {.DEVICE_LOCAL}, &s.memory) && !gpu_alloc_mem(h, req, {}, &s.memory) {
			return .ERROR_FEATURE_NOT_PRESENT
		}
		a.BindImageMemory(d, s.image, s.memory, 0) or_return
		view_info := vk.ImageViewCreateInfo{sType = .IMAGE_VIEW_CREATE_INFO, image = s.image, viewType = .D2,
			format = .R8G8B8A8_UNORM, subresourceRange = {aspectMask = {.COLOR}, levelCount = 1, layerCount = 1}}
		a.CreateImageView(d, &view_info, nil, &s.view) or_return
		sampler_info := vk.SamplerCreateInfo{sType = .SAMPLER_CREATE_INFO, magFilter = .NEAREST, minFilter = .NEAREST,
			mipmapMode = .NEAREST, addressModeU = .CLAMP_TO_EDGE, addressModeV = .CLAMP_TO_EDGE, addressModeW = .CLAMP_TO_EDGE}
		a.CreateSampler(d, &sampler_info, nil, &s.sampler) or_return
		staging: vk.Buffer
		staging_mem: vk.DeviceMemory
		buf_info := vk.BufferCreateInfo{sType = .BUFFER_CREATE_INFO, size = vk.DeviceSize(size),
			usage = {.TRANSFER_SRC}, sharingMode = .EXCLUSIVE}
		a.CreateBuffer(d, &buf_info, nil, &staging) or_return
		a.GetBufferMemoryRequirements(d, staging, &req)
		if !gpu_alloc_mem(h, req, {.HOST_VISIBLE, .HOST_COHERENT}, &staging_mem) {
			a.DestroyBuffer(d, staging, nil)
			return .ERROR_FEATURE_NOT_PRESENT
		}
		defer a.FreeMemory(d, staging_mem, nil)
		defer a.DestroyBuffer(d, staging, nil)
		a.BindBufferMemory(d, staging, staging_mem, 0) or_return
		mapped: rawptr
		a.MapMemory(d, staging_mem, 0, vk.DeviceSize(size), {}, &mapped) or_return
		copy((cast([^]u8)mapped)[:size], pixels)
		a.UnmapMemory(d, staging_mem)
		pool_info := vk.CommandPoolCreateInfo{sType = .COMMAND_POOL_CREATE_INFO, queueFamilyIndex = h.family,
			flags = {.TRANSIENT}}
		pool: vk.CommandPool
		a.CreateCommandPool(d, &pool_info, nil, &pool) or_return
		defer a.DestroyCommandPool(d, pool, nil)
		alloc_info := vk.CommandBufferAllocateInfo{sType = .COMMAND_BUFFER_ALLOCATE_INFO, commandPool = pool,
			level = .PRIMARY, commandBufferCount = 1}
		cmd: vk.CommandBuffer
		a.AllocateCommandBuffers(d, &alloc_info, &cmd) or_return
		begin_info := vk.CommandBufferBeginInfo{sType = .COMMAND_BUFFER_BEGIN_INFO, flags = {.ONE_TIME_SUBMIT}}
		a.BeginCommandBuffer(cmd, &begin_info) or_return
		subres := vk.ImageSubresourceRange{aspectMask = {.COLOR}, levelCount = 1, layerCount = 1}
		b1 := vk.ImageMemoryBarrier{sType = .IMAGE_MEMORY_BARRIER, dstAccessMask = {.TRANSFER_WRITE},
			oldLayout = .UNDEFINED, newLayout = .TRANSFER_DST_OPTIMAL, image = s.image, subresourceRange = subres,
			srcQueueFamilyIndex = vk.QUEUE_FAMILY_IGNORED, dstQueueFamilyIndex = vk.QUEUE_FAMILY_IGNORED}
		a.CmdPipelineBarrier(cmd, {.TOP_OF_PIPE}, {.TRANSFER}, {}, 0, nil, 0, nil, 1, &b1)
		region := vk.BufferImageCopy{imageSubresource = {aspectMask = {.COLOR}, layerCount = 1},
			imageExtent = {u32(w), u32(h_px), 1}}
		a.CmdCopyBufferToImage(cmd, staging, s.image, .TRANSFER_DST_OPTIMAL, 1, &region)
		b2 := vk.ImageMemoryBarrier{sType = .IMAGE_MEMORY_BARRIER, srcAccessMask = {.TRANSFER_WRITE},
			dstAccessMask = {.SHADER_READ}, oldLayout = .TRANSFER_DST_OPTIMAL, newLayout = .SHADER_READ_ONLY_OPTIMAL,
			image = s.image, subresourceRange = subres, srcQueueFamilyIndex = vk.QUEUE_FAMILY_IGNORED,
			dstQueueFamilyIndex = vk.QUEUE_FAMILY_IGNORED}
		a.CmdPipelineBarrier(cmd, {.TRANSFER}, {.FRAGMENT_SHADER}, {}, 0, nil, 0, nil, 1, &b2)
		a.EndCommandBuffer(cmd) or_return
		submit := vk.SubmitInfo{sType = .SUBMIT_INFO, commandBufferCount = 1, pCommandBuffers = &cmd}
		a.QueueSubmit(h.queue, 1, &submit, 0) or_return
		a.QueueWaitIdle(h.queue) or_return
		s.info = {sampler = s.sampler, imageView = s.view, imageLayout = .SHADER_READ_ONLY_OPTIMAL}
		return .SUCCESS
	}
	gpu_draw_readback :: proc(out: ^target.Target, rend: ^gpu.Renderer, extent: vk.Extent2D, lw, lh: f32,
		quads: []scene.Quad, clear := [4]f32{0, 0, 0, 1}) -> []u8 {
		cmd, res := target.begin(out, clear)
		require(res == .SUCCESS)
		require(gpu.record(rend, cmd, extent, lw, lh, quads) == .SUCCESS)
		require(target.end(out) == .SUCCESS)
		px := target.pixels(out)
		out_px := make([]u8, len(px))
		copy(out_px, px)
		return out_px
	}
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
		atlas := [8]u8{0, 51, 255, 255, 51, 102, 153, 204}
		require(gpu.init(&renderer, device.handles, output.pass, atlas[:], 4, 2) == .SUCCESS)
		defer gpu.destroy(&renderer)
		clip := scene.Rect{0, 0, WIDTH, HEIGHT}
		quads := []scene.Quad{
			{bounds = {4, 4, 16, 16}, clip = clip, color = {1, 0, 0, 1}},
			{bounds = {12, 4, 8, 8}, clip = clip, color = {0, 1, 0, 0.5}},
			{bounds = {28, 4, 16, 16}, clip = clip, color = {0, 0, 1, 1}, border_color = {1, 1, 1, 1},
				radius = 4, border_width = 2},
			{bounds = {4, 28, 16, 16}, clip = {4, 28, 8, 16}, color = {1, 1, 0, 1}},
			{bounds = {28, 28, 12, 6}, clip = clip, color = {1, 1, 1, 1}, uv = {0, 0, 1, 1}},
		}
		pixels := gpu_draw_readback(&output, &renderer, extent, WIDTH, HEIGHT, quads)
		defer delete(pixels)
		Px :: struct{x, y: int, want: [4]u8}
		cases := [?]Px{{8, 8, {255, 0, 0, 255}}, {16, 8, {127, 128, 0, 255}}, {36, 12, {0, 0, 255, 255}},
			{36, 4, {255, 255, 255, 255}}, {36, 5, {255, 255, 255, 255}}, {36, 6, {0, 0, 255, 255}},
			{36, 17, {0, 0, 255, 255}}, {36, 18, {255, 255, 255, 255}}, {28, 4, {0, 0, 0, 255}},
			{8, 36, {255, 255, 0, 255}}, {16, 36, {0, 0, 0, 255}}, {29, 30, {17, 17, 17, 255}},
			{35, 30, {221, 221, 221, 255}}, {30, 32, {68, 68, 68, 255}}}
		for c in cases do expect_pixel(t, pixels, c.x, c.y, c.want)
		gpu.destroy(&renderer)
		_, result := target.begin(&output, {0.25, 0.5, 0.75, 1})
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
		ok := abs(int(pixels[offset + i]) - int(expected[i])) <= 1
		testing.expectf(t, ok, "pixel (%d, %d), channel %d: got %d, expected %d",
			x, y, i, pixels[offset + i], expected[i], loc = loc)
	}
}
open_readback :: proc(device: ^target.Headless, output: ^target.Target, extent: vk.Extent2D, srgb := false) {
	require(target.open(device) == .SUCCESS, "Headless Vulkan device unavailable")
	require(target.init(output, device.handles, extent, readback = true, srgb = srgb) == .SUCCESS)
}
require :: proc(ok: bool, message := "Vulkan integration setup failed", loc := #caller_location) {
	if !ok do panic(message, loc)
}