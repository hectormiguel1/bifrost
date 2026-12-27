package gpu

import "../scene"
import "core:slice"
import "core:sync"
import vk "vendor:vulkan"

@(private)
Mock_Draw :: struct {
	pipeline:     vk.Pipeline,
	layout:       vk.PipelineLayout,
	set:          vk.DescriptorSet,
	first, count: u32,
}

@(private)
mock_mu: sync.Mutex
@(private)
mock: struct {
	step, fail, next, live, maps, unmaps:  int,
	shader_calls, shader_destroyed, pipeline_binds, draws: int,
	valid:                                 bool,
	alive:                                 [64]bool, // by handle id
	pool:                                  vk.DescriptorPool,
	modules:                               [4]vk.ShaderModule, // vertex, fragment per pipeline
	expected_images:                       [2]vk.DescriptorImageInfo,
	image_count:                           int,
	set_count, set_updates:                int,
	descriptor_layouts:                    [2]vk.DescriptorSetLayout,
	pipeline_layouts:                      [2]vk.PipelineLayout,
	pipeline_count:                        int,
	draw_state:                            Mock_Draw,
	draw_order:                            [16]Mock_Draw,
	last_buffer:                           vk.Buffer,
	last_instances:                        u32,
	frame:                                 Frame,
	storage:                               [32][16384]u8,
	fail_result:                           vk.Result,
	req_bits:                              u32,
	log:                                   [64]u8,
	log_len:                               int,
	buffer_info:                           vk.BufferCreateInfo, // last successful CreateBuffer
	alloc_info:                            vk.MemoryAllocateInfo, // last successful AllocateMemory
	atlas_range:                           vk.DeviceSize, // expected descriptor range
}
@(private)
mock_table: vk.Device_VTable
@(private)
mock_dispatch: u64

@(private)
mock_log :: proc "contextless" (op: u8) {
	if mock.log_len < len(mock.log) {
		mock.log[mock.log_len] = op
		mock.log_len += 1
	}
}
@(private)
mock_create :: proc "contextless" () -> vk.Result {
	mock.step += 1
	return mock.fail_result if mock.step == mock.fail else .SUCCESS
}
@(private)
mock_id :: proc "contextless" () -> u64 {
	mock.next += 1
	mock.live += 1
	mock.alive[mock.next] = true
	return u64(mock.next)
}
@(private)
mock_is_alive :: proc "contextless" (id: u64) -> bool {
	return id < u64(len(mock.alive)) && mock.alive[id]
}
// A stale or unknown handle leaves live unchanged, so the leak it hides stays visible.
@(private)
mock_release :: proc "contextless" (id: u64) {
	if !mock_is_alive(id) {
		mock.valid = false
		return
	}
	mock.alive[id] = false
	mock.live -= 1
}
@(private)
mock_buffer :: proc "system" (
	_: vk.Device,
	info: ^vk.BufferCreateInfo,
	_: ^vk.AllocationCallbacks,
	out: ^vk.Buffer,
) -> vk.Result {
	mock_log('C')
	mock_create() or_return
	mock.buffer_info = info^
	out^ = vk.Buffer(mock_id())
	return .SUCCESS
}
@(private)
mock_requirements :: proc "system" (_: vk.Device, _: vk.Buffer, out: [^]vk.MemoryRequirements) {
	mock_log('R')
	out[0] = {
		size           = 16384,
		memoryTypeBits = mock.req_bits,
	}
}
@(private)
mock_alloc :: proc "system" (
	_: vk.Device,
	info: ^vk.MemoryAllocateInfo,
	_: ^vk.AllocationCallbacks,
	out: ^vk.DeviceMemory,
) -> vk.Result {
	mock_log('A')
	mock_create() or_return
	mock.alloc_info = info^
	out^ = vk.DeviceMemory(mock_id())
	return .SUCCESS
}
@(private)
mock_bind :: proc "system" (
	_: vk.Device,
	buffer: vk.Buffer,
	memory: vk.DeviceMemory,
	offset: vk.DeviceSize,
) -> vk.Result {
	mock_log('B')
	// create_buffer binds the pair it just created.
	mock.valid =
		mock.valid &&
		u64(buffer) == u64(mock.next - 1) &&
		u64(memory) == u64(mock.next) &&
		offset == 0
	return mock_create()
}
@(private)
mock_map :: proc "system" (
	_: vk.Device,
	memory: vk.DeviceMemory,
	_: vk.DeviceSize,
	_: vk.DeviceSize,
	_: vk.MemoryMapFlags,
	out: ^rawptr,
) -> vk.Result {
	mock_log('M')
	mock_create() or_return
	out^ = &mock.storage[int(memory)]
	mock.maps += 1
	return .SUCCESS
}
@(private)
mock_unmap :: proc "system" (_: vk.Device, memory: vk.DeviceMemory) {
	mock_log('U')
	mock.valid = mock.valid && mock_is_alive(u64(memory))
	mock.unmaps += 1
}
@(private)
mock_destroy_buffer :: proc "system" (
	_: vk.Device,
	handle: vk.Buffer,
	_: ^vk.AllocationCallbacks,
) {
	mock_log('D')
	mock_release(u64(handle))
}
@(private)
mock_free :: proc "system" (
	_: vk.Device,
	handle: vk.DeviceMemory,
	_: ^vk.AllocationCallbacks,
) {
	mock_log('F')
	mock_release(u64(handle))
}
@(private)
mock_set_layout :: proc "system" (
	_: vk.Device,
	info: ^vk.DescriptorSetLayoutCreateInfo,
	_: ^vk.AllocationCallbacks,
	out: ^vk.DescriptorSetLayout,
) -> vk.Result {
	binding := info.pBindings[0]
	slot := 0 if mock.descriptor_layouts[0] == 0 else 1
	expected := vk.DescriptorType.STORAGE_BUFFER if slot == 0 else .COMBINED_IMAGE_SAMPLER
	mock.valid =
		mock.valid &&
		info.bindingCount == 1 &&
		binding.binding == 0 &&
		binding.descriptorCount == 1 &&
		binding.descriptorType == expected &&
		binding.stageFlags == {.FRAGMENT}
	mock_create() or_return
	out^ = vk.DescriptorSetLayout(mock_id())
	mock.descriptor_layouts[slot] = out^
	return .SUCCESS
}
@(private)
mock_pool :: proc "system" (
	_: vk.Device,
	info: ^vk.DescriptorPoolCreateInfo,
	_: ^vk.AllocationCallbacks,
	out: ^vk.DescriptorPool,
) -> vk.Result {
	image_count := u32(mock.image_count)
	mock.valid =
		mock.valid &&
		info.maxSets == 1 + image_count &&
		info.poolSizeCount == (1 if image_count == 0 else 2) &&
		info.pPoolSizes[0] == (vk.DescriptorPoolSize{.STORAGE_BUFFER, 1})
	if image_count > 0 {
		mock.valid =
			mock.valid &&
			info.pPoolSizes[1] == (vk.DescriptorPoolSize{.COMBINED_IMAGE_SAMPLER, image_count})
	}
	mock_create() or_return
	out^ = vk.DescriptorPool(mock_id())
	mock.pool = out^
	return .SUCCESS
}
@(private)
mock_set :: proc "system" (
	_: vk.Device,
	info: ^vk.DescriptorSetAllocateInfo,
	out: [^]vk.DescriptorSet,
) -> vk.Result {
	slot := 0 if mock.set_count == 0 else 1
	mock.valid =
		mock.valid &&
		info.descriptorSetCount == 1 &&
		info.descriptorPool == mock.pool &&
		info.pSetLayouts[0] == mock.descriptor_layouts[slot]
	mock_create() or_return
	out[0] = vk.DescriptorSet(123 + mock.set_count)
	mock.set_count += 1
	return .SUCCESS
}
@(private)
mock_update :: proc "system" (
	_: vk.Device,
	count: u32,
	writes: [^]vk.WriteDescriptorSet,
	_: u32,
	_: [^]vk.CopyDescriptorSet,
) {
	write := writes[0]
	mock.valid =
		mock.valid &&
		count == 1 &&
		write.dstSet >= 123 &&
		write.dstBinding == 0 &&
		write.descriptorCount == 1
	if mock.set_updates == 0 {
		mock.valid =
			mock.valid &&
			write.dstSet == 123 &&
			write.descriptorType == .STORAGE_BUFFER &&
			write.pBufferInfo.buffer == vk.Buffer(1) && // init creates the atlas buffer first
			write.pBufferInfo.offset == 0 &&
			write.pBufferInfo.range == mock.atlas_range
	} else {
		index := int(write.dstSet) - 124
		if mock.set_updates <= mock.image_count do mock.valid = mock.valid && index == mock.set_updates - 1
		mock.valid =
			mock.valid &&
			index >= 0 &&
			index < mock.image_count &&
			write.descriptorType == .COMBINED_IMAGE_SAMPLER &&
			write.pImageInfo^ == mock.expected_images[index]
	}
	mock.set_updates += 1
}
@(private)
mock_destroy_set_layout :: proc "system" (
	_: vk.Device,
	handle: vk.DescriptorSetLayout,
	_: ^vk.AllocationCallbacks,
) {mock_release(u64(handle))}
@(private)
mock_destroy_pool :: proc "system" (
	_: vk.Device,
	handle: vk.DescriptorPool,
	_: ^vk.AllocationCallbacks,
) {mock_release(u64(handle))}
@(private)
mock_layout :: proc "system" (
	_: vk.Device,
	info: ^vk.PipelineLayoutCreateInfo,
	_: ^vk.AllocationCallbacks,
	out: ^vk.PipelineLayout,
) -> vk.Result {
	slot := mock.pipeline_count
	mock.valid =
		mock.valid &&
		info.setLayoutCount == 1 &&
		info.pSetLayouts[0] == mock.descriptor_layouts[slot] &&
		info.pushConstantRangeCount == 1 &&
		info.pPushConstantRanges[0].size == size_of(Frame) &&
		info.pPushConstantRanges[0].stageFlags == {.VERTEX, .FRAGMENT}
	mock_create() or_return
	out^ = vk.PipelineLayout(mock_id())
	mock.pipeline_layouts[slot] = out^
	return .SUCCESS
}
@(private)
mock_destroy_layout :: proc "system" (
	_: vk.Device,
	handle: vk.PipelineLayout,
	_: ^vk.AllocationCallbacks,
) {mock_release(u64(handle))}
@(private)
mock_shader :: proc "system" (
	_: vk.Device,
	info: ^vk.ShaderModuleCreateInfo,
	_: ^vk.AllocationCallbacks,
	out: ^vk.ShaderModule,
) -> vk.Result {
	code := #load("shaders/quad.vert.spv", []u32)
	if mock.shader_calls == 1 {
		code = #load("shaders/quad.frag.spv", []u32)
	} else if mock.shader_calls == 3 {
		code = #load("shaders/image.frag.spv", []u32)
	}
	mock.shader_calls += 1
	mock.valid =
		mock.valid &&
		info.codeSize == len(code) * size_of(u32) &&
		slice.equal(([^]u32)(info.pCode)[:len(code)], code)
	mock_create() or_return
	out^ = vk.ShaderModule(mock_id())
	mock.modules[mock.shader_calls - 1] = out^
	return .SUCCESS
}
@(private)
mock_destroy_shader :: proc "system" (
	_: vk.Device,
	handle: vk.ShaderModule,
	_: ^vk.AllocationCallbacks,
) {mock_release(u64(handle));mock.shader_destroyed += 1}
@(private)
mock_pipeline :: proc "system" (
	_: vk.Device,
	_: vk.PipelineCache,
	count: u32,
	infos: [^]vk.GraphicsPipelineCreateInfo,
	_: ^vk.AllocationCallbacks,
	out: [^]vk.Pipeline,
) -> vk.Result {
	p := infos[0]
	input := p.pVertexInputState^
	b := input.pVertexBindingDescriptions[0]
	mock.valid =
		mock.valid &&
		count == 1 &&
		p.stageCount == 2 &&
		p.pStages[0].stage == {.VERTEX} &&
		p.pStages[1].stage == {.FRAGMENT} &&
		p.pStages[0].module == mock.modules[2 * mock.pipeline_count] &&
		p.pStages[1].module == mock.modules[2 * mock.pipeline_count + 1] &&
		p.pStages[0].pName == "main" &&
		p.pStages[1].pName == "main"
	mock.valid =
		mock.valid &&
		b.inputRate == .INSTANCE &&
		b.stride == size_of(scene.Quad) &&
		input.vertexAttributeDescriptionCount == 6
	offsets := [6]u32 {
		u32(offset_of(scene.Quad, bounds)),
		u32(offset_of(scene.Quad, clip)),
		u32(offset_of(scene.Quad, color)),
		u32(offset_of(scene.Quad, border_color)),
		u32(offset_of(scene.Quad, radius)),
		u32(offset_of(scene.Quad, uv)),
	}
	for offset, i in offsets {
		a := input.pVertexAttributeDescriptions[i]
		mock.valid = mock.valid && a.location == u32(i) && a.binding == 0 && a.offset == offset
		if i ==
		   4 {mock.valid = mock.valid && a.format == .R32G32_SFLOAT} else {mock.valid = mock.valid && a.format == .R32G32B32A32_SFLOAT}
	}
	blend := p.pColorBlendState.pAttachments[0]
	mock.valid =
		mock.valid &&
		p.renderPass == vk.RenderPass(42) &&
		p.pInputAssemblyState.topology == .TRIANGLE_STRIP &&
		p.pColorBlendState.attachmentCount == 1 &&
		blend.blendEnable &&
		blend.colorWriteMask == {.R, .G, .B, .A} &&
		blend.srcColorBlendFactor == .ONE &&
		blend.dstColorBlendFactor == .ONE_MINUS_SRC_ALPHA &&
		blend.srcAlphaBlendFactor == .ONE &&
		blend.dstAlphaBlendFactor == .ONE_MINUS_SRC_ALPHA &&
		p.pMultisampleState.rasterizationSamples == {._1} &&
		p.pViewportState.viewportCount == 1 &&
		p.pViewportState.scissorCount == 1
	mock.valid =
		mock.valid &&
		p.pDynamicState.dynamicStateCount == 2 &&
		p.pDynamicState.pDynamicStates[0] == .VIEWPORT &&
		p.pDynamicState.pDynamicStates[1] == .SCISSOR
	mock.valid = mock.valid && p.layout == mock.pipeline_layouts[mock.pipeline_count]
	mock_create() or_return
	out[0] = vk.Pipeline(mock_id())
	mock.pipeline_count += 1
	return .SUCCESS
}
@(private)
mock_destroy_pipeline :: proc "system" (
	_: vk.Device,
	handle: vk.Pipeline,
	_: ^vk.AllocationCallbacks,
) {mock_release(u64(handle))}
@(private)
mock_cmd_pipeline :: proc "system" (
	_: vk.CommandBuffer,
	bind: vk.PipelineBindPoint,
	pipeline: vk.Pipeline,
) {
	mock.valid = mock.valid && bind == .GRAPHICS && pipeline != 0
	mock.pipeline_binds += 1
	mock.draw_state.pipeline = pipeline
}
@(private)
mock_cmd_viewport :: proc "system" (
	_: vk.CommandBuffer,
	first, count: u32,
	v: [^]vk.Viewport,
) {mock.valid = mock.valid && first == 0 && count == 1 && v[0].width == 200 && v[0].height == 100}
@(private)
mock_cmd_scissor :: proc "system" (
	_: vk.CommandBuffer,
	first, count: u32,
	s: [^]vk.Rect2D,
) {mock.valid = mock.valid && first == 0 && count == 1 && s[0].extent == {200, 100}}
@(private)
mock_cmd_set :: proc "system" (
	_: vk.CommandBuffer,
	bind: vk.PipelineBindPoint,
	layout: vk.PipelineLayout,
	first, count: u32,
	sets: [^]vk.DescriptorSet,
	offsets: u32,
	_: [^]u32,
) {
	mock.valid = mock.valid && bind == .GRAPHICS && first == 0 && count == 1 && offsets == 0
	mock.draw_state.layout = layout
	mock.draw_state.set = sets[0]
}
@(private)
mock_cmd_buffer :: proc "system" (
	_: vk.CommandBuffer,
	first, count: u32,
	buffers: [^]vk.Buffer,
	offsets: [^]vk.DeviceSize,
) {mock.valid = mock.valid && first == 0 && count == 1 && offsets[0] == 0
	mock.last_buffer = buffers[0]}
@(private)
mock_cmd_push :: proc "system" (
	_: vk.CommandBuffer,
	layout: vk.PipelineLayout,
	flags: vk.ShaderStageFlags,
	offset, size: u32,
	values: rawptr,
) {mock.valid =
		mock.valid &&
		layout == mock.pipeline_layouts[0] &&
		flags == {.VERTEX, .FRAGMENT} &&
		offset == 0 &&
		size == size_of(Frame)
	mock.frame = (^Frame)(values)^}
@(private)
mock_cmd_draw :: proc "system" (
	_: vk.CommandBuffer,
	vertices, instances, first_vertex, first_instance: u32,
) {
	mock.valid =
		mock.valid && vertices == 4 && first_vertex == 0 && mock.draws < len(mock.draw_order)
	mock.last_instances = instances
	draw := mock.draw_state
	draw.first, draw.count = first_instance, instances
	if mock.draws < len(mock.draw_order) do mock.draw_order[mock.draws] = draw
	mock.draws += 1
}

@(private)
mock_reset :: proc(images: []vk.DescriptorImageInfo = nil) -> Handles {
	mock = {
		valid       = true,
		image_count = len(images),
		fail_result = .ERROR_OUT_OF_HOST_MEMORY,
		req_bits    = max(u32),
		atlas_range = 4,
	}
	copy(mock.expected_images[:], images)
	mock_table = {
		CreateBuffer                = mock_buffer,
		GetBufferMemoryRequirements = mock_requirements,
		AllocateMemory              = mock_alloc,
		BindBufferMemory            = mock_bind,
		MapMemory                   = mock_map,
		UnmapMemory                 = mock_unmap,
		DestroyBuffer               = mock_destroy_buffer,
		FreeMemory                  = mock_free,
		CreateDescriptorSetLayout   = mock_set_layout,
		DestroyDescriptorSetLayout  = mock_destroy_set_layout,
		CreateDescriptorPool        = mock_pool,
		DestroyDescriptorPool       = mock_destroy_pool,
		AllocateDescriptorSets      = mock_set,
		UpdateDescriptorSets        = mock_update,
		CreatePipelineLayout        = mock_layout,
		DestroyPipelineLayout       = mock_destroy_layout,
		CreateShaderModule          = mock_shader,
		DestroyShaderModule         = mock_destroy_shader,
		CreateGraphicsPipelines     = mock_pipeline,
		DestroyPipeline             = mock_destroy_pipeline,
		CmdBindPipeline             = mock_cmd_pipeline,
		CmdSetViewport              = mock_cmd_viewport,
		CmdSetScissor               = mock_cmd_scissor,
		CmdBindDescriptorSets       = mock_cmd_set,
		CmdBindVertexBuffers        = mock_cmd_buffer,
		CmdPushConstants            = mock_cmd_push,
		CmdDraw                     = mock_cmd_draw,
	}
	h := Handles {
		device = vk.Device(vk.Handle(rawptr(&mock_dispatch))),
		api    = &mock_table,
	}
	h.memory.memoryTypeCount = 1
	h.memory.memoryTypes[0].propertyFlags = {.HOST_VISIBLE, .HOST_COHERENT}
	return h
}
