#+test
#+private
package gpu

import "../scene"
import "core:slice"
import "core:sync"
import vk "vendor:vulkan"

Alloc_CB :: ^vk.AllocationCallbacks
Mock_Draw :: struct {
	pipeline: vk.Pipeline, layout: vk.PipelineLayout, set: vk.DescriptorSet, first, count: u32,
}

mock_mu: sync.Mutex
mock: struct {
	step, fail, next, live, maps, unmaps: int,
	shader_calls, shader_destroyed, pipeline_binds, draws: int,
	valid: bool, alive: [64]bool, pool: vk.DescriptorPool, modules: [4]vk.ShaderModule,
	expected_images: [2]vk.DescriptorImageInfo, image_count, set_count, set_updates, pipeline_count: int,
	descriptor_layouts: [2]vk.DescriptorSetLayout, pipeline_layouts: [2]vk.PipelineLayout,
	draw_state: Mock_Draw, draw_order: [16]Mock_Draw, last_buffer: vk.Buffer, last_instances: u32,
	frame: Frame, storage: [32][16384]u8, fail_result: vk.Result, req_bits: u32,
	buffer_info: vk.BufferCreateInfo, alloc_info: vk.MemoryAllocateInfo, atlas_range: vk.DeviceSize,
}
mock_table: vk.Device_VTable
mock_dispatch: u64

mock_create :: proc "contextless" () -> vk.Result {
	mock.step += 1
	return mock.fail_result if mock.step == mock.fail else .SUCCESS
}
mock_id :: proc "contextless" () -> u64 {
	mock.next += 1
	mock.live += 1
	mock.alive[mock.next] = true
	return u64(mock.next)
}
mock_release :: proc "contextless" (id: u64) {
	ok := id < u64(len(mock.alive)) && mock.alive[id]
	if !ok {
		mock.valid = false
	} else {
		mock.alive[id] = false
		mock.live -= 1
	}
}
mock_buffer :: proc "system" (_: vk.Device, info: ^vk.BufferCreateInfo, _: Alloc_CB, out: ^vk.Buffer) -> vk.Result {
	mock_create() or_return
	mock.buffer_info = info^
	out^ = vk.Buffer(mock_id())
	return .SUCCESS
}
mock_requirements :: proc "system" (_: vk.Device, _: vk.Buffer, out: [^]vk.MemoryRequirements) {
	out[0] = {size = 16384, memoryTypeBits = mock.req_bits}
}
mock_alloc :: proc "system" (
	_: vk.Device, info: ^vk.MemoryAllocateInfo, _: Alloc_CB, out: ^vk.DeviceMemory,
) -> vk.Result {
	mock_create() or_return
	mock.alloc_info = info^
	out^ = vk.DeviceMemory(mock_id())
	return .SUCCESS
}
mock_bind :: proc "system" (_: vk.Device, buf: vk.Buffer, mem: vk.DeviceMemory, off: vk.DeviceSize) -> vk.Result {
	mock.valid &&= u64(buf) == u64(mock.next - 1) && u64(mem) == u64(mock.next) && off == 0
	return mock_create()
}
mock_map :: proc "system" (
	_: vk.Device, mem: vk.DeviceMemory, _: vk.DeviceSize, _: vk.DeviceSize, _: vk.MemoryMapFlags, out: ^rawptr,
) -> vk.Result {
	mock_create() or_return
	out^ = &mock.storage[int(mem)]
	mock.maps += 1
	return .SUCCESS
}
mock_unmap :: proc "system" (_: vk.Device, mem: vk.DeviceMemory) {
	id := u64(mem)
	mock.valid &&= id < u64(len(mock.alive)) && mock.alive[id]
	mock.unmaps += 1
}
mock_drop_buf :: proc "system" (_: vk.Device, h: vk.Buffer, _: Alloc_CB) { mock_release(u64(h)) }
mock_drop_mem :: proc "system" (_: vk.Device, h: vk.DeviceMemory, _: Alloc_CB) { mock_release(u64(h)) }
mock_drop_dsl :: proc "system" (_: vk.Device, h: vk.DescriptorSetLayout, _: Alloc_CB) { mock_release(u64(h)) }
mock_drop_pool :: proc "system" (_: vk.Device, h: vk.DescriptorPool, _: Alloc_CB) { mock_release(u64(h)) }
mock_drop_pl :: proc "system" (_: vk.Device, h: vk.PipelineLayout, _: Alloc_CB) { mock_release(u64(h)) }
mock_drop_pipe :: proc "system" (_: vk.Device, h: vk.Pipeline, _: Alloc_CB) { mock_release(u64(h)) }
mock_set_layout :: proc "system" (
	_: vk.Device, info: ^vk.DescriptorSetLayoutCreateInfo, _: Alloc_CB, out: ^vk.DescriptorSetLayout,
) -> vk.Result {
	slot := 0 if mock.descriptor_layouts[0] == 0 else 1
	want := vk.DescriptorType.STORAGE_BUFFER if slot == 0 else .COMBINED_IMAGE_SAMPLER
	mock.valid &&= info.bindingCount == 1 && info.pBindings[0].descriptorType == want
	mock_create() or_return
	out^ = vk.DescriptorSetLayout(mock_id())
	mock.descriptor_layouts[slot] = out^
	return .SUCCESS
}
mock_pool :: proc "system" (
	_: vk.Device, info: ^vk.DescriptorPoolCreateInfo, _: Alloc_CB, out: ^vk.DescriptorPool,
) -> vk.Result {
	mock.valid &&= info.maxSets == 1 + u32(mock.image_count)
	mock_create() or_return
	out^ = vk.DescriptorPool(mock_id())
	mock.pool = out^
	return .SUCCESS
}
mock_set :: proc "system" (_: vk.Device, info: ^vk.DescriptorSetAllocateInfo, out: [^]vk.DescriptorSet) -> vk.Result {
	slot := 0 if mock.set_count == 0 else 1
	mock.valid &&= info.descriptorPool == mock.pool && info.pSetLayouts[0] == mock.descriptor_layouts[slot]
	mock_create() or_return
	out[0] = vk.DescriptorSet(123 + mock.set_count)
	mock.set_count += 1
	return .SUCCESS
}
mock_update :: proc "system" (
	_: vk.Device, count: u32, writes: [^]vk.WriteDescriptorSet, _: u32, _: [^]vk.CopyDescriptorSet,
) {
	w := writes[0]
	mock.valid &&= count == 1 && w.dstSet >= 123 && w.descriptorCount == 1
	if mock.set_updates == 0 {
		mock.valid &&= w.dstSet == 123 && w.descriptorType == .STORAGE_BUFFER &&
			w.pBufferInfo.buffer == vk.Buffer(1) && w.pBufferInfo.range == mock.atlas_range
	} else {
		idx := int(w.dstSet) - 124
		mock.valid &&= idx >= 0 && idx < mock.image_count && w.descriptorType == .COMBINED_IMAGE_SAMPLER &&
			w.pImageInfo^ == mock.expected_images[idx]
	}
	mock.set_updates += 1
}
mock_layout :: proc "system" (
	_: vk.Device, info: ^vk.PipelineLayoutCreateInfo, _: Alloc_CB, out: ^vk.PipelineLayout,
) -> vk.Result {
	n := mock.pipeline_count
	mock.valid &&= info.pSetLayouts[0] == mock.descriptor_layouts[n] &&
		info.pPushConstantRanges[0].size == size_of(Frame)
	mock_create() or_return
	out^ = vk.PipelineLayout(mock_id())
	mock.pipeline_layouts[n] = out^
	return .SUCCESS
}
mock_shader :: proc "system" (
	_: vk.Device, info: ^vk.ShaderModuleCreateInfo, _: Alloc_CB, out: ^vk.ShaderModule,
) -> vk.Result {
	code := #load("shaders/quad.vert.spv", []u32)
	if mock.shader_calls == 1 do code = #load("shaders/quad.frag.spv", []u32)
	if mock.shader_calls == 3 do code = #load("shaders/image.frag.spv", []u32)
	mock.shader_calls += 1
	mock.valid &&= info.codeSize == len(code) * size_of(u32) &&
		slice.equal(([^]u32)(info.pCode)[:len(code)], code)
	mock_create() or_return
	out^ = vk.ShaderModule(mock_id())
	mock.modules[mock.shader_calls - 1] = out^
	return .SUCCESS
}
mock_destroy_shader :: proc "system" (_: vk.Device, h: vk.ShaderModule, _: Alloc_CB) {
	mock_release(u64(h))
	mock.shader_destroyed += 1
}
mock_pipeline :: proc "system" (
	_: vk.Device, _: vk.PipelineCache, count: u32, infos: [^]vk.GraphicsPipelineCreateInfo,
	_: Alloc_CB, out: [^]vk.Pipeline,
) -> vk.Result {
	p, n := infos[0], mock.pipeline_count
	vin := p.pVertexInputState^
	mock.valid &&= count == 1 && p.stageCount == 2 && p.renderPass == vk.RenderPass(42) &&
		p.layout == mock.pipeline_layouts[n] && p.pStages[0].module == mock.modules[2 * n] &&
		p.pStages[1].module == mock.modules[2 * n + 1] &&
		vin.pVertexBindingDescriptions[0].stride == size_of(scene.Quad)
	mock_create() or_return
	out[0] = vk.Pipeline(mock_id())
	mock.pipeline_count += 1
	return .SUCCESS
}
mock_cmd_pipeline :: proc "system" (_: vk.CommandBuffer, bind: vk.PipelineBindPoint, pipeline: vk.Pipeline) {
	mock.valid &&= bind == .GRAPHICS && pipeline != 0
	mock.pipeline_binds += 1
	mock.draw_state.pipeline = pipeline
}
mock_cmd_viewport :: proc "system" (_: vk.CommandBuffer, first, count: u32, v: [^]vk.Viewport) {
	mock.valid &&= first == 0 && count == 1 && v[0].width == 200 && v[0].height == 100
}
mock_cmd_scissor :: proc "system" (_: vk.CommandBuffer, first, count: u32, s: [^]vk.Rect2D) {
	mock.valid &&= first == 0 && count == 1 && s[0].extent == {200, 100}
}
mock_cmd_set :: proc "system" (
	_: vk.CommandBuffer, bind: vk.PipelineBindPoint, layout: vk.PipelineLayout,
	first, count: u32, sets: [^]vk.DescriptorSet, offsets: u32, _: [^]u32,
) {
	mock.valid &&= bind == .GRAPHICS && first == 0 && count == 1 && offsets == 0
	mock.draw_state.layout, mock.draw_state.set = layout, sets[0]
}
mock_cmd_buffer :: proc "system" (_: vk.CommandBuffer, first, count: u32, bufs: [^]vk.Buffer, offs: [^]vk.DeviceSize) {
	mock.valid &&= first == 0 && count == 1 && offs[0] == 0
	mock.last_buffer = bufs[0]
}
mock_cmd_push :: proc "system" (
	_: vk.CommandBuffer, layout: vk.PipelineLayout, flags: vk.ShaderStageFlags, off, size: u32, val: rawptr,
) {
	mock.valid &&= layout == mock.pipeline_layouts[0] &&
		flags == {.VERTEX, .FRAGMENT} && off == 0 && size == size_of(Frame)
	mock.frame = (^Frame)(val)^
}
mock_cmd_draw :: proc "system" (_: vk.CommandBuffer, verts, inst, first_v, first_i: u32) {
	mock.valid &&= verts == 4 && first_v == 0 && mock.draws < len(mock.draw_order)
	mock.last_instances = inst
	d := mock.draw_state
	d.first, d.count = first_i, inst
	if mock.draws < len(mock.draw_order) do mock.draw_order[mock.draws] = d
	mock.draws += 1
}
mock_reset :: proc(images: []vk.DescriptorImageInfo = nil) -> Handles {
	mock = {
		valid = true, image_count = len(images), fail_result = .ERROR_OUT_OF_HOST_MEMORY,
		req_bits = max(u32), atlas_range = 4,
	}
	copy(mock.expected_images[:], images)
	mock_table = {
		CreateBuffer = mock_buffer, GetBufferMemoryRequirements = mock_requirements,
		AllocateMemory = mock_alloc, BindBufferMemory = mock_bind, MapMemory = mock_map, UnmapMemory = mock_unmap,
		DestroyBuffer = mock_drop_buf, FreeMemory = mock_drop_mem,
		CreateDescriptorSetLayout = mock_set_layout, DestroyDescriptorSetLayout = mock_drop_dsl,
		CreateDescriptorPool = mock_pool, DestroyDescriptorPool = mock_drop_pool,
		AllocateDescriptorSets = mock_set, UpdateDescriptorSets = mock_update,
		CreatePipelineLayout = mock_layout, DestroyPipelineLayout = mock_drop_pl,
		CreateShaderModule = mock_shader, DestroyShaderModule = mock_destroy_shader,
		CreateGraphicsPipelines = mock_pipeline, DestroyPipeline = mock_drop_pipe,
		CmdBindPipeline = mock_cmd_pipeline, CmdSetViewport = mock_cmd_viewport, CmdSetScissor = mock_cmd_scissor,
		CmdBindDescriptorSets = mock_cmd_set, CmdBindVertexBuffers = mock_cmd_buffer,
		CmdPushConstants = mock_cmd_push, CmdDraw = mock_cmd_draw,
	}
	h := Handles{device = vk.Device(vk.Handle(rawptr(&mock_dispatch))), api = &mock_table}
	h.memory.memoryTypeCount = 1
	h.memory.memoryTypes[0].propertyFlags = {.HOST_VISIBLE, .HOST_COHERENT}
	return h
}