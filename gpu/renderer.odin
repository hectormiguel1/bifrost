// Vulkan 1.0 renderer for caller-owned devices and render passes.
// No global dispatch, queue submissions, synchronization or WSI calls.
package gpu

import "../scene"
import "core:mem"
import vk "vendor:vulkan"

// The owner retains every handle, the dispatch table and the surface (if any).
// memory must describe physical. The renderer only calls device functions via api.
Handles :: struct {
	instance: vk.Instance,
	physical: vk.PhysicalDevice,
	device:   vk.Device,
	queue:    vk.Queue,
	family:   u32,
	surface:  vk.SurfaceKHR,
	api:      ^vk.Device_VTable,
	memory:   vk.PhysicalDeviceMemoryProperties,
}

Renderer :: struct {
	handles:          Handles,
	allocator:        mem.Allocator,
	streams:          []Buffer,
	atlas:            Buffer,
	frame:            Frame,
	set_layout:       vk.DescriptorSetLayout,
	pool:             vk.DescriptorPool,
	set:              vk.DescriptorSet,
	layout:           vk.PipelineLayout,
	pipeline:         vk.Pipeline,
	image_set_layout: vk.DescriptorSetLayout,
	image_layout:     vk.PipelineLayout,
	image_pipeline:   vk.Pipeline,
	images:           []vk.DescriptorSet,
}

@(private)
Buffer :: struct {
	buffer:   vk.Buffer,
	memory:   vk.DeviceMemory,
	mapped:   rawptr,
	capacity: int,
}

@(private)
Frame :: struct {
	viewport: [2]f32,
	atlas:    [2]i32,
	srgb:     u32,
}

// One stream per in-flight recording. Supply a compatible single-sample render
// pass with one color attachment in subpass 0. Pixels are copied before return.
// Retain all image views and samplers through the last draw that uses them.
init :: proc(
	r: ^Renderer,
	h: Handles,
	pass: vk.RenderPass,
	pixels: []u8,
	width, height: int,
	slots := 1,
	srgb := false,
	allocator := context.allocator,
	images: []vk.DescriptorImageInfo = nil,
) -> (
	result: vk.Result,
) {
	if r == nil ||
	   r.handles.api != nil ||
	   h.device == nil ||
	   h.api == nil ||
	   h.api.CreateBuffer == nil ||
	   pass == 0 ||
	   slots < 1 ||
	   slots > 1024 ||
	   width < 1 ||
	   height < 1 ||
	   width > 16384 ||
	   height > 16384 ||
	   width * height != len(pixels) ||
	   len(pixels) > 128 * 1024 * 1024 ||
	   h.memory.memoryTypeCount > vk.MAX_MEMORY_TYPES ||
	   u64(len(images)) >= u64(max(u32)) {
		return .ERROR_INITIALIZATION_FAILED
	}
	for image in images {
		if !valid_image(image) do return .ERROR_INITIALIZATION_FAILED
	}
	r.handles = h
	r.allocator = allocator
	defer if result != .SUCCESS {
		destroy(r)
	}
	streams, err := mem.make([]Buffer, slots, allocator)
	if err != nil {
		return .ERROR_OUT_OF_HOST_MEMORY
	}
	r.streams = streams
	r.frame.atlas = {i32(width), i32(height)}
	r.frame.srgb = u32(srgb)
	// Written once, sampled every frame.
	create_buffer(h, &r.atlas, (len(pixels) + 3) &~ 3, {.STORAGE_BUFFER}, {.DEVICE_LOCAL}) or_return
	mem.copy(r.atlas.mapped, raw_data(pixels), len(pixels))
	create_descriptors(r, images) or_return
	create_pipeline(r, pass) or_return
	if len(images) > 0 do return create_pipeline(r, pass, true)
	return .SUCCESS
}

// Wait for recordings using this renderer before destroying it. Safe on zero values.
destroy :: proc(r: ^Renderer) {
	if r == nil || r.handles.api == nil {
		return
	}
	d, a := r.handles.device, r.handles.api
	if r.image_pipeline != 0 do a.DestroyPipeline(d, r.image_pipeline, nil)
	if r.image_layout != 0 do a.DestroyPipelineLayout(d, r.image_layout, nil)
	if r.image_set_layout != 0 do a.DestroyDescriptorSetLayout(d, r.image_set_layout, nil)
	delete(r.images, r.allocator)
	if r.pipeline != 0 do a.DestroyPipeline(d, r.pipeline, nil)
	if r.layout != 0 do a.DestroyPipelineLayout(d, r.layout, nil)
	if r.pool != 0 do a.DestroyDescriptorPool(d, r.pool, nil)
	if r.set_layout != 0 do a.DestroyDescriptorSetLayout(d, r.set_layout, nil)
	destroy_buffer(r.handles, &r.atlas)
	for &stream in r.streams {
		destroy_buffer(r.handles, &stream)
	}
	delete(r.streams, r.allocator)
	r^ = {}
}

@(private)
destroy_buffer :: proc(h: Handles, b: ^Buffer) {
	if b.mapped != nil do h.api.UnmapMemory(h.device, b.memory)
	if b.buffer != 0 do h.api.DestroyBuffer(h.device, b.buffer, nil)
	if b.memory != 0 do h.api.FreeMemory(h.device, b.memory, nil)
	b^ = {}
}

@(private)
memory_type :: proc(h: Handles, bits: u32, flags: vk.MemoryPropertyFlags) -> (index: u32, found: bool) {
	for i in 0 ..< h.memory.memoryTypeCount {
		if bits & (u32(1) << i) != 0 && flags <= h.memory.memoryTypes[i].propertyFlags do return i, true
	}
	return 0, false
}

// Memory is always host-visible and coherent. preferred only picks among such types; it falls back when no type has it or its heap is full.
@(private)
create_buffer :: proc(
	h: Handles,
	b: ^Buffer,
	size: int,
	usage: vk.BufferUsageFlags,
	preferred: vk.MemoryPropertyFlags = {},
) -> (
	result: vk.Result,
) {
	d, a := h.device, h.api
	info := vk.BufferCreateInfo {
		sType = .BUFFER_CREATE_INFO,
		size  = vk.DeviceSize(size),
		usage = usage,
	}
	temp: Buffer
	a.CreateBuffer(d, &info, nil, &temp.buffer) or_return
	defer if result != .SUCCESS {
		destroy_buffer(h, &temp)
	}
	req: vk.MemoryRequirements
	a.GetBufferMemoryRequirements(d, temp.buffer, &req)
	HOST :: vk.MemoryPropertyFlags{.HOST_VISIBLE, .HOST_COHERENT}
	fallback, found := memory_type(h, req.memoryTypeBits, HOST)
	if !found do return .ERROR_FEATURE_NOT_PRESENT
	index := memory_type(h, req.memoryTypeBits, HOST + preferred) or_else fallback
	alloc := vk.MemoryAllocateInfo {
		sType           = .MEMORY_ALLOCATE_INFO,
		allocationSize  = req.size,
		memoryTypeIndex = index,
	}
	result = a.AllocateMemory(d, &alloc, nil, &temp.memory)
	if result != .SUCCESS && index != fallback {
		alloc.memoryTypeIndex = fallback
		result = a.AllocateMemory(d, &alloc, nil, &temp.memory)
	}
	if result != .SUCCESS do return
	a.BindBufferMemory(d, temp.buffer, temp.memory, 0) or_return
	a.MapMemory(d, temp.memory, 0, req.size, {}, &temp.mapped) or_return
	temp.capacity = size
	destroy_buffer(h, b)
	b^ = temp
	return .SUCCESS
}

@(private)
create_descriptors :: proc(r: ^Renderer, images: []vk.DescriptorImageInfo) -> vk.Result {
	d, a := r.handles.device, r.handles.api
	binding := vk.DescriptorSetLayoutBinding {
		descriptorType  = .STORAGE_BUFFER,
		descriptorCount = 1,
		stageFlags      = {.FRAGMENT},
	}
	layout := vk.DescriptorSetLayoutCreateInfo {
		sType        = .DESCRIPTOR_SET_LAYOUT_CREATE_INFO,
		bindingCount = 1,
		pBindings    = &binding,
	}
	a.CreateDescriptorSetLayout(d, &layout, nil, &r.set_layout) or_return
	sizes := [?]vk.DescriptorPoolSize {
		{type = .STORAGE_BUFFER, descriptorCount = 1},
		{type = .COMBINED_IMAGE_SAMPLER, descriptorCount = u32(len(images))},
	}
	pool := vk.DescriptorPoolCreateInfo {
		sType         = .DESCRIPTOR_POOL_CREATE_INFO,
		maxSets       = 1 + u32(len(images)),
		poolSizeCount = 2 if len(images) > 0 else 1,
		pPoolSizes    = &sizes[0],
	}
	a.CreateDescriptorPool(d, &pool, nil, &r.pool) or_return
	alloc := vk.DescriptorSetAllocateInfo {
		sType              = .DESCRIPTOR_SET_ALLOCATE_INFO,
		descriptorPool     = r.pool,
		descriptorSetCount = 1,
		pSetLayouts        = &r.set_layout,
	}
	a.AllocateDescriptorSets(d, &alloc, &r.set) or_return
	info := vk.DescriptorBufferInfo {
		buffer = r.atlas.buffer,
		range  = vk.DeviceSize(r.atlas.capacity),
	}
	write := vk.WriteDescriptorSet {
		sType           = .WRITE_DESCRIPTOR_SET,
		dstSet          = r.set,
		descriptorType  = .STORAGE_BUFFER,
		descriptorCount = 1,
		pBufferInfo     = &info,
	}
	a.UpdateDescriptorSets(d, 1, &write, 0, nil)
	if len(images) == 0 do return .SUCCESS
	binding.descriptorType = .COMBINED_IMAGE_SAMPLER
	a.CreateDescriptorSetLayout(d, &layout, nil, &r.image_set_layout) or_return
	sets, err := mem.make([]vk.DescriptorSet, len(images), r.allocator)
	if err != nil do return .ERROR_OUT_OF_HOST_MEMORY
	r.images = sets
	alloc.pSetLayouts = &r.image_set_layout
	for image, i in images {
		a.AllocateDescriptorSets(d, &alloc, &sets[i]) or_return
		set_image(r, u32(i + 1), image) or_return
	}
	return .SUCCESS
}

// Copy a changed atlas (text.Font.atlas_gen) over the one passed to init. The
// size must match. This writes the memory shaders read, with no synchronization:
// first ensure every submission that reads the atlas has completed, for example
// after the present.begin fence wait or vkDeviceWaitIdle. Do not call it while
// another thread writes pixels.
update_atlas :: proc(r: ^Renderer, pixels: []u8) -> vk.Result {
	if r == nil || r.atlas.mapped == nil || len(pixels) != int(r.frame.atlas.x) * int(r.frame.atlas.y) {
		return .ERROR_INITIALIZATION_FAILED
	}
	mem.copy(r.atlas.mapped, raw_data(pixels), len(pixels))
	return .SUCCESS
}

valid_image :: proc(image: vk.DescriptorImageInfo) -> bool {
	return(
		image.sampler != 0 &&
		image.imageView != 0 &&
		(image.imageLayout == .GENERAL || image.imageLayout == .SHADER_READ_ONLY_OPTIMAL) \
	)
}

// Replace a one-based image binding in place. Retire all submissions using
// this descriptor before updating it. The caller owns both images.
set_image :: proc(r: ^Renderer, index: u32, image: vk.DescriptorImageInfo) -> vk.Result {
	if r == nil || index == 0 || index > u32(len(r.images)) || !valid_image(image) {
		return .ERROR_INITIALIZATION_FAILED
	}
	info := image
	write := vk.WriteDescriptorSet {
		sType           = .WRITE_DESCRIPTOR_SET,
		dstSet          = r.images[index - 1],
		descriptorType  = .COMBINED_IMAGE_SAMPLER,
		descriptorCount = 1,
		pImageInfo      = &info,
	}
	r.handles.api.UpdateDescriptorSets(r.handles.device, 1, &write, 0, nil)
	return .SUCCESS
}

// Reserve a host-coherent vertex stream after retiring this slot's fence.
// The slice lasts until growth or destroy. Pass a populated prefix to record
// to draw in place. Global device dispatch and staging commands are unnecessary.
map_stream :: proc(
	r: ^Renderer,
	minimum: int,
	slot := 0,
) -> (
	quads: []scene.Quad,
	result: vk.Result,
) {
	if r == nil ||
	   slot < 0 ||
	   slot >= len(r.streams) ||
	   minimum < 1 ||
	   minimum > max(int) / size_of(scene.Quad) ||
	   u64(minimum) > u64(max(u32)) {
		return nil, .ERROR_INITIALIZATION_FAILED
	}
	b := &r.streams[slot]
	size := minimum * size_of(scene.Quad)
	if size > b.capacity {
		growth := 2 * min(b.capacity, max(int) / 2)
		// record reads mapped quads back, so prefer cached memory.
		create_buffer(r.handles, b, max(size, 4096, growth), {.VERTEX_BUFFER}, {.HOST_CACHED}) or_return
	}
	return ([^]scene.Quad)(b.mapped)[:b.capacity / size_of(scene.Quad)], .SUCCESS
}

// Call inside a compatible pass. Each outstanding draw requires its own slot.
// The host retires a slot with a fence before reusing it. Rebind host state after use.
record :: proc(
	r: ^Renderer,
	cmd: vk.CommandBuffer,
	extent: vk.Extent2D,
	width, height: f32,
	quads: []scene.Quad,
	slot := 0,
) -> vk.Result {
	if r == nil ||
	   cmd == nil ||
	   slot < 0 ||
	   slot >= len(r.streams) ||
	   extent.width == 0 ||
	   extent.height == 0 ||
	   !(0 < width && width <= max(f32) && 0 < height && height <= max(f32)) ||
	   len(quads) > max(int) / size_of(scene.Quad) ||
	   u64(len(quads)) > u64(max(u32)) {
		return .ERROR_INITIALIZATION_FAILED
	}
	if len(quads) == 0 do return .SUCCESS
	// Reuse validation to detect frames with no external images.
	image_bits: u32
	for &q in quads {
		if q.image > u32(len(r.images)) do return .ERROR_INITIALIZATION_FAILED
		image_bits |= q.image
	}
	mapped := map_stream(r, len(quads), slot) or_return
	if raw_data(mapped) != raw_data(quads) do copy(mapped, quads)
	b := &r.streams[slot]
	a := r.handles.api
	vp := vk.Viewport {
		width    = f32(extent.width),
		height   = f32(extent.height),
		maxDepth = 1,
	}
	scissor := vk.Rect2D {
		extent = extent,
	}
	params := r.frame
	params.viewport = {width, height}
	offset: vk.DeviceSize
	a.CmdSetViewport(cmd, 0, 1, &vp)
	a.CmdSetScissor(cmd, 0, 1, &scissor)
	a.CmdBindVertexBuffers(cmd, 0, 1, &b.buffer, &offset)
	a.CmdPushConstants(cmd, r.layout, {.VERTEX, .FRAGMENT}, 0, size_of(Frame), &params)
	// Preserve paint order. Consecutive quads with one descriptor form a batch.
	bound_pipeline: vk.Pipeline
	for first := 0; first < len(quads); {
		image := quads[first].image
		end := len(quads)
		if image_bits != 0 {
			end = first + 1
			for end < len(quads) && quads[end].image == image do end += 1
		}
		pipeline, layout, set := r.pipeline, r.layout, &r.set
		if image != 0 {
			pipeline, layout, set = r.image_pipeline, r.image_layout, &r.images[image - 1]
		}
		if bound_pipeline != pipeline {
			a.CmdBindPipeline(cmd, .GRAPHICS, pipeline)
			bound_pipeline = pipeline
		}
		a.CmdBindDescriptorSets(cmd, .GRAPHICS, layout, 0, 1, set, 0, nil)
		a.CmdDraw(cmd, 4, u32(end - first), 0, u32(first))
		first = end
	}
	return .SUCCESS
}
