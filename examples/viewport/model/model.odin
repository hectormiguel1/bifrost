package model

import "../../../gpu"
import "../../mesh"
import vk "vendor:vulkan"

Model :: struct {
	image:                      vk.DescriptorImageInfo,
	h:                          gpu.Handles,
	extent:                     vk.Extent2D,
	depth_format:               vk.Format,
	color, depth:               vk.Image,
	color_memory, depth_memory: vk.DeviceMemory,
	depth_view:                 vk.ImageView,
	vertices:                   vk.Buffer,
	vertex_memory:              vk.DeviceMemory,
	pass:                       vk.RenderPass,
	framebuffer:                vk.Framebuffer,
	layout:                     vk.PipelineLayout,
	pipeline:                   vk.Pipeline,
	pool:                       vk.CommandPool,
	cmd:                        vk.CommandBuffer,
	fence:                      vk.Fence,
	pending:                    bool,
}

@(private)
memory_type :: proc(h: gpu.Handles, bits: u32, flags: vk.MemoryPropertyFlags) -> (u32, bool) {
	for i in 0 ..< h.memory.memoryTypeCount {
		if bits & (u32(1) << i) != 0 && flags <= h.memory.memoryTypes[i].propertyFlags do return i, true
	}
	return 0, false
}

@(private)
make_image :: proc(
	m: ^Model,
	format: vk.Format,
	usage: vk.ImageUsageFlags,
	aspect: vk.ImageAspectFlags,
	image: ^vk.Image,
	memory: ^vk.DeviceMemory,
	view: ^vk.ImageView,
) -> vk.Result {
	a, d := m.h.api, m.h.device
	info := vk.ImageCreateInfo {
		sType         = .IMAGE_CREATE_INFO,
		imageType     = .D2,
		format        = format,
		extent        = {m.extent.width, m.extent.height, 1},
		mipLevels     = 1,
		arrayLayers   = 1,
		samples       = {._1},
		tiling        = .OPTIMAL,
		usage         = usage,
		sharingMode   = .EXCLUSIVE,
		initialLayout = .UNDEFINED,
	}
	a.CreateImage(d, &info, nil, image) or_return
	req: vk.MemoryRequirements
	a.GetImageMemoryRequirements(d, image^, &req)
	index, found := memory_type(m.h, req.memoryTypeBits, {.DEVICE_LOCAL})
	if !found do index, found = memory_type(m.h, req.memoryTypeBits, {})
	if !found do return .ERROR_FEATURE_NOT_PRESENT
	alloc := vk.MemoryAllocateInfo {
		sType           = .MEMORY_ALLOCATE_INFO,
		allocationSize  = req.size,
		memoryTypeIndex = index,
	}
	a.AllocateMemory(d, &alloc, nil, memory) or_return
	a.BindImageMemory(d, image^, memory^, 0) or_return
	vi := vk.ImageViewCreateInfo {
		sType = .IMAGE_VIEW_CREATE_INFO,
		image = image^,
		viewType = .D2,
		format = format,
		subresourceRange = {aspectMask = aspect, levelCount = 1, layerCount = 1},
	}
	return a.CreateImageView(d, &vi, nil, view)
}

// The device and queue are borrowed. Host serializes access to the queue.
init :: proc(m: ^Model, h: gpu.Handles, width, height: u32) -> (result: vk.Result) {
	if m == nil || m.h.api != nil || h.instance == nil || h.physical == nil || h.device == nil || h.queue == nil || h.api == nil || vk.GetInstanceProcAddr == nil || width == 0 || height == 0 || h.memory.memoryTypeCount > vk.MAX_MEMORY_TYPES do return .ERROR_INITIALIZATION_FAILED
	m.h, m.extent = h, {width, height}
	defer if result != .SUCCESS do destroy(m)
	a, d := h.api, h.device
	format_properties := cast(vk.ProcGetPhysicalDeviceFormatProperties)vk.GetInstanceProcAddr(
		h.instance,
		"vkGetPhysicalDeviceFormatProperties",
	)
	if format_properties == nil do return .ERROR_INITIALIZATION_FAILED
	formats := [2]vk.Format{.D16_UNORM, .D32_SFLOAT}
	for format in formats {
		props: vk.FormatProperties
		format_properties(h.physical, format, &props)
		if .DEPTH_STENCIL_ATTACHMENT in props.optimalTilingFeatures {
			m.depth_format = format
			break
		}
	}
	if m.depth_format == .UNDEFINED do return .ERROR_FORMAT_NOT_SUPPORTED
	make_image(
		m,
		.R8G8B8A8_UNORM,
		{.COLOR_ATTACHMENT, .SAMPLED},
		{.COLOR},
		&m.color,
		&m.color_memory,
		&m.image.imageView,
	) or_return
	make_image(
		m,
		m.depth_format,
		{.DEPTH_STENCIL_ATTACHMENT},
		{.DEPTH},
		&m.depth,
		&m.depth_memory,
		&m.depth_view,
	) or_return
	m.image.imageLayout = .SHADER_READ_ONLY_OPTIMAL
	sampler := vk.SamplerCreateInfo {
		sType        = .SAMPLER_CREATE_INFO,
		magFilter    = .LINEAR,
		minFilter    = .LINEAR,
		mipmapMode   = .NEAREST,
		addressModeU = .CLAMP_TO_EDGE,
		addressModeV = .CLAMP_TO_EDGE,
		addressModeW = .CLAMP_TO_EDGE,
	}
	a.CreateSampler(d, &sampler, nil, &m.image.sampler) or_return
	buffer := vk.BufferCreateInfo {
		sType       = .BUFFER_CREATE_INFO,
		size        = size_of(mesh.Geometry),
		usage       = {.VERTEX_BUFFER},
		sharingMode = .EXCLUSIVE,
	}
	a.CreateBuffer(d, &buffer, nil, &m.vertices) or_return
	req: vk.MemoryRequirements
	a.GetBufferMemoryRequirements(d, m.vertices, &req)
	index, found := memory_type(h, req.memoryTypeBits, {.HOST_VISIBLE, .HOST_COHERENT})
	if !found do return .ERROR_FEATURE_NOT_PRESENT
	alloc := vk.MemoryAllocateInfo {
		sType           = .MEMORY_ALLOCATE_INFO,
		allocationSize  = req.size,
		memoryTypeIndex = index,
	}
	a.AllocateMemory(d, &alloc, nil, &m.vertex_memory) or_return
	a.BindBufferMemory(d, m.vertices, m.vertex_memory, 0) or_return
	mapped: rawptr
	a.MapMemory(d, m.vertex_memory, 0, req.size, {}, &mapped) or_return
	mesh.make_geometry(cast(^mesh.Geometry)mapped)
	a.UnmapMemory(d, m.vertex_memory)
	create_pass(m) or_return
	create_pipeline(m) or_return
	pool := vk.CommandPoolCreateInfo {
		sType            = .COMMAND_POOL_CREATE_INFO,
		queueFamilyIndex = h.family,
	}
	a.CreateCommandPool(d, &pool, nil, &m.pool) or_return
	cmd := vk.CommandBufferAllocateInfo {
		sType              = .COMMAND_BUFFER_ALLOCATE_INFO,
		commandPool        = m.pool,
		level              = .PRIMARY,
		commandBufferCount = 1,
	}
	a.AllocateCommandBuffers(d, &cmd, &m.cmd) or_return
	fence := vk.FenceCreateInfo {
		sType = .FENCE_CREATE_INFO,
	}
	return a.CreateFence(d, &fence, nil, &m.fence)
}

@(private)
create_pass :: proc(m: ^Model) -> vk.Result {
	a, d := m.h.api, m.h.device
	attachments := [2]vk.AttachmentDescription {
		{
			format = .R8G8B8A8_UNORM,
			samples = {._1},
			loadOp = .CLEAR,
			storeOp = .STORE,
			stencilLoadOp = .DONT_CARE,
			stencilStoreOp = .DONT_CARE,
			initialLayout = .UNDEFINED,
			finalLayout = .SHADER_READ_ONLY_OPTIMAL,
		},
		{
			format = m.depth_format,
			samples = {._1},
			loadOp = .CLEAR,
			storeOp = .DONT_CARE,
			stencilLoadOp = .DONT_CARE,
			stencilStoreOp = .DONT_CARE,
			initialLayout = .UNDEFINED,
			finalLayout = .DEPTH_STENCIL_ATTACHMENT_OPTIMAL,
		},
	}
	color := vk.AttachmentReference {
		attachment = 0,
		layout     = .COLOR_ATTACHMENT_OPTIMAL,
	}
	depth := vk.AttachmentReference {
		attachment = 1,
		layout     = .DEPTH_STENCIL_ATTACHMENT_OPTIMAL,
	}
	subpass := vk.SubpassDescription {
		pipelineBindPoint       = .GRAPHICS,
		colorAttachmentCount    = 1,
		pColorAttachments       = &color,
		pDepthStencilAttachment = &depth,
	}
	deps := [2]vk.SubpassDependency {
		{
			srcSubpass = vk.SUBPASS_EXTERNAL,
			dstSubpass = 0,
			srcStageMask = {.FRAGMENT_SHADER},
			dstStageMask = {.COLOR_ATTACHMENT_OUTPUT, .EARLY_FRAGMENT_TESTS},
			srcAccessMask = {.SHADER_READ},
			dstAccessMask = {.COLOR_ATTACHMENT_WRITE, .DEPTH_STENCIL_ATTACHMENT_WRITE},
		},
		{
			srcSubpass = 0,
			dstSubpass = vk.SUBPASS_EXTERNAL,
			srcStageMask = {.COLOR_ATTACHMENT_OUTPUT},
			dstStageMask = {.FRAGMENT_SHADER},
			srcAccessMask = {.COLOR_ATTACHMENT_WRITE},
			dstAccessMask = {.SHADER_READ},
		},
	}
	pass := vk.RenderPassCreateInfo {
		sType           = .RENDER_PASS_CREATE_INFO,
		attachmentCount = 2,
		pAttachments    = &attachments[0],
		subpassCount    = 1,
		pSubpasses      = &subpass,
		dependencyCount = 2,
		pDependencies   = &deps[0],
	}
	a.CreateRenderPass(d, &pass, nil, &m.pass) or_return
	views := [2]vk.ImageView{m.image.imageView, m.depth_view}
	fb := vk.FramebufferCreateInfo {
		sType           = .FRAMEBUFFER_CREATE_INFO,
		renderPass      = m.pass,
		attachmentCount = 2,
		pAttachments    = &views[0],
		width           = m.extent.width,
		height          = m.extent.height,
		layers          = 1,
	}
	return a.CreateFramebuffer(d, &fb, nil, &m.framebuffer)
}

@(private)
create_pipeline :: proc(m: ^Model) -> vk.Result {
	a, d := m.h.api, m.h.device
	range := vk.PushConstantRange {
		stageFlags = {.VERTEX},
		size       = 64,
	}
	layout := vk.PipelineLayoutCreateInfo {
		sType                  = .PIPELINE_LAYOUT_CREATE_INFO,
		pushConstantRangeCount = 1,
		pPushConstantRanges    = &range,
	}
	a.CreatePipelineLayout(d, &layout, nil, &m.layout) or_return
	vert_code := #load("model.vert.spv", []u32)
	frag_code := #load("model.frag.spv", []u32)
	shader := vk.ShaderModuleCreateInfo {
		sType    = .SHADER_MODULE_CREATE_INFO,
		codeSize = len(vert_code) * 4,
		pCode    = raw_data(vert_code),
	}
	vert, frag: vk.ShaderModule
	a.CreateShaderModule(d, &shader, nil, &vert) or_return
	defer a.DestroyShaderModule(d, vert, nil)
	shader.codeSize, shader.pCode = len(frag_code) * 4, raw_data(frag_code)
	a.CreateShaderModule(d, &shader, nil, &frag) or_return
	defer a.DestroyShaderModule(d, frag, nil)
	stages := [2]vk.PipelineShaderStageCreateInfo {
		{
			sType = .PIPELINE_SHADER_STAGE_CREATE_INFO,
			stage = {.VERTEX},
			module = vert,
			pName = "main",
		},
		{
			sType = .PIPELINE_SHADER_STAGE_CREATE_INFO,
			stage = {.FRAGMENT},
			module = frag,
			pName = "main",
		},
	}
	binding := vk.VertexInputBindingDescription {
		stride    = size_of(mesh.Vertex),
		inputRate = .VERTEX,
	}
	attrs := [2]vk.VertexInputAttributeDescription {
		{location = 0, format = .R32G32B32_SFLOAT, offset = u32(offset_of(mesh.Vertex, position))},
		{location = 1, format = .R32G32B32_SFLOAT, offset = u32(offset_of(mesh.Vertex, normal))},
	}
	input := vk.PipelineVertexInputStateCreateInfo {
		sType                           = .PIPELINE_VERTEX_INPUT_STATE_CREATE_INFO,
		vertexBindingDescriptionCount   = 1,
		pVertexBindingDescriptions      = &binding,
		vertexAttributeDescriptionCount = 2,
		pVertexAttributeDescriptions    = &attrs[0],
	}
	assembly := vk.PipelineInputAssemblyStateCreateInfo {
		sType    = .PIPELINE_INPUT_ASSEMBLY_STATE_CREATE_INFO,
		topology = .TRIANGLE_LIST,
	}
	viewport := vk.PipelineViewportStateCreateInfo {
		sType         = .PIPELINE_VIEWPORT_STATE_CREATE_INFO,
		viewportCount = 1,
		scissorCount  = 1,
	}
	raster := vk.PipelineRasterizationStateCreateInfo {
		sType       = .PIPELINE_RASTERIZATION_STATE_CREATE_INFO,
		polygonMode = .FILL,
		lineWidth   = 1,
	}
	samples := vk.PipelineMultisampleStateCreateInfo {
		sType                = .PIPELINE_MULTISAMPLE_STATE_CREATE_INFO,
		rasterizationSamples = {._1},
	}
	depth := vk.PipelineDepthStencilStateCreateInfo {
		sType            = .PIPELINE_DEPTH_STENCIL_STATE_CREATE_INFO,
		depthTestEnable  = true,
		depthWriteEnable = true,
		depthCompareOp   = .LESS_OR_EQUAL,
	}
	attachment := vk.PipelineColorBlendAttachmentState {
		colorWriteMask = {.R, .G, .B, .A},
	}
	blend := vk.PipelineColorBlendStateCreateInfo {
		sType           = .PIPELINE_COLOR_BLEND_STATE_CREATE_INFO,
		attachmentCount = 1,
		pAttachments    = &attachment,
	}
	states := [2]vk.DynamicState{.VIEWPORT, .SCISSOR}
	dynamic_state := vk.PipelineDynamicStateCreateInfo {
		sType             = .PIPELINE_DYNAMIC_STATE_CREATE_INFO,
		dynamicStateCount = 2,
		pDynamicStates    = &states[0],
	}
	info := vk.GraphicsPipelineCreateInfo {
		sType               = .GRAPHICS_PIPELINE_CREATE_INFO,
		stageCount          = 2,
		pStages             = &stages[0],
		pVertexInputState   = &input,
		pInputAssemblyState = &assembly,
		pViewportState      = &viewport,
		pRasterizationState = &raster,
		pMultisampleState   = &samples,
		pDepthStencilState  = &depth,
		pColorBlendState    = &blend,
		pDynamicState       = &dynamic_state,
		layout              = m.layout,
		renderPass          = m.pass,
	}
	return a.CreateGraphicsPipelines(d, 0, 1, &info, nil, &m.pipeline)
}

// Submit before the host's sampled draw, on the same externally serialized queue.
draw :: proc(m: ^Model, angle, aspect: f32) -> vk.Result {
	if m == nil || m.h.api == nil || m.pipeline == 0 || !(aspect > 0) do return .ERROR_INITIALIZATION_FAILED
	a, d := m.h.api, m.h.device
	if m.pending {
		a.WaitForFences(d, 1, &m.fence, true, ~u64(0)) or_return
		m.pending = false
	}
	a.ResetCommandPool(d, m.pool, {}) or_return
	begin := vk.CommandBufferBeginInfo {
		sType = .COMMAND_BUFFER_BEGIN_INFO,
	}
	a.BeginCommandBuffer(m.cmd, &begin) or_return
	clear := [2]vk.ClearValue {
		{color = {float32 = {16.0 / 255, 25.0 / 255, 39.0 / 255, 1}}},
		{depthStencil = {depth = 1}},
	}
	pass := vk.RenderPassBeginInfo {
		sType = .RENDER_PASS_BEGIN_INFO,
		renderPass = m.pass,
		framebuffer = m.framebuffer,
		renderArea = {extent = m.extent},
		clearValueCount = 2,
		pClearValues = &clear[0],
	}
	a.CmdBeginRenderPass(m.cmd, &pass, .INLINE)
	viewport := vk.Viewport {
		width    = f32(m.extent.width),
		height   = f32(m.extent.height),
		maxDepth = 1,
	}
	scissor := vk.Rect2D {
		extent = m.extent,
	}
	a.CmdSetViewport(m.cmd, 0, 1, &viewport)
	a.CmdSetScissor(m.cmd, 0, 1, &scissor)
	a.CmdBindPipeline(m.cmd, .GRAPHICS, m.pipeline)
	offset: vk.DeviceSize
	a.CmdBindVertexBuffers(m.cmd, 0, 1, &m.vertices, &offset)
	transform := mesh.transform(angle, aspect)
	a.CmdPushConstants(m.cmd, m.layout, {.VERTEX}, 0, 64, &transform)
	a.CmdDraw(m.cmd, mesh.VERTEX_COUNT, 1, 0, 0)
	a.CmdEndRenderPass(m.cmd)
	a.EndCommandBuffer(m.cmd) or_return
	a.ResetFences(d, 1, &m.fence) or_return
	submit := vk.SubmitInfo {
		sType              = .SUBMIT_INFO,
		commandBufferCount = 1,
		pCommandBuffers    = &m.cmd,
	}
	a.QueueSubmit(m.h.queue, 1, &submit, m.fence) or_return
	m.pending = true
	return .SUCCESS
}

// Host must retire later sampling submissions before calling destroy.
destroy :: proc(m: ^Model) {
	if m == nil || m.h.api == nil do return
	a, d := m.h.api, m.h.device
	if m.pending do _ = a.WaitForFences(d, 1, &m.fence, true, ~u64(0))
	if m.fence != 0 do a.DestroyFence(d, m.fence, nil)
	if m.pool != 0 do a.DestroyCommandPool(d, m.pool, nil)
	if m.pipeline != 0 do a.DestroyPipeline(d, m.pipeline, nil)
	if m.layout != 0 do a.DestroyPipelineLayout(d, m.layout, nil)
	if m.framebuffer != 0 do a.DestroyFramebuffer(d, m.framebuffer, nil)
	if m.pass != 0 do a.DestroyRenderPass(d, m.pass, nil)
	if m.vertices != 0 do a.DestroyBuffer(d, m.vertices, nil)
	if m.vertex_memory != 0 do a.FreeMemory(d, m.vertex_memory, nil)
	if m.image.sampler != 0 do a.DestroySampler(d, m.image.sampler, nil)
	if m.image.imageView != 0 do a.DestroyImageView(d, m.image.imageView, nil)
	if m.depth_view != 0 do a.DestroyImageView(d, m.depth_view, nil)
	if m.color != 0 do a.DestroyImage(d, m.color, nil)
	if m.depth != 0 do a.DestroyImage(d, m.depth, nil)
	if m.color_memory != 0 do a.FreeMemory(d, m.color_memory, nil)
	if m.depth_memory != 0 do a.FreeMemory(d, m.depth_memory, nil)
	m^ = {}
}
