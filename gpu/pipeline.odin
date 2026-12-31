package gpu

import "core:log"
import vk "vendor:vulkan"
import "../scene"

@(private)
shader :: proc(h: Handles, code: []u32, module: ^vk.ShaderModule) -> vk.Result {
	info := vk.ShaderModuleCreateInfo{
		sType = .SHADER_MODULE_CREATE_INFO, pCode = raw_data(code), codeSize = len(code) * size_of(u32),
	}
	res := h.api.CreateShaderModule(h.device, &info, nil, module)
	if res != .SUCCESS do log.errorf("vkCreateShaderModule failed: %v (bytes=%d)", res, info.codeSize)
	return res
}

@(private)
create_pipeline :: proc(r: ^Renderer, pass: vk.RenderPass, sampled := false) -> vk.Result {
	a, d := r.handles.api, r.handles.device
	set_layout, pipeline_layout, pipeline_out := &r.set_layout, &r.layout, &r.pipeline
	fragment := #load("shaders/quad.frag.spv", []u32)
	if sampled {
		set_layout, pipeline_layout, pipeline_out = &r.image_set_layout, &r.image_layout, &r.image_pipeline
		fragment = #load("shaders/image.frag.spv", []u32)
	}
	constants := vk.PushConstantRange{stageFlags = {.VERTEX, .FRAGMENT}, size = size_of(Frame)}
	layout := vk.PipelineLayoutCreateInfo{
		sType = .PIPELINE_LAYOUT_CREATE_INFO,
		setLayoutCount = 1, pSetLayouts = set_layout,
		pushConstantRangeCount = 1, pPushConstantRanges = &constants,
	}
	if r := a.CreatePipelineLayout(d, &layout, nil, pipeline_layout); r != .SUCCESS {
		log.errorf("vkCreatePipelineLayout failed: %v (sampled=%v)", r, sampled)
		return r
	}
	vert, frag: vk.ShaderModule
	shader(r.handles, #load("shaders/quad.vert.spv", []u32), &vert) or_return
	defer a.DestroyShaderModule(d, vert, nil)
	shader(r.handles, fragment, &frag) or_return
	defer a.DestroyShaderModule(d, frag, nil)
	stages := [?]vk.PipelineShaderStageCreateInfo{
		{sType = .PIPELINE_SHADER_STAGE_CREATE_INFO, stage = {.VERTEX}, module = vert, pName = "main"},
		{sType = .PIPELINE_SHADER_STAGE_CREATE_INFO, stage = {.FRAGMENT}, module = frag, pName = "main"},
	}
	Q :: scene.Quad
	#assert(offset_of(Q, border_width) == offset_of(Q, radius) + size_of(f32))
	binding := vk.VertexInputBindingDescription{stride = size_of(Q), inputRate = .INSTANCE}
	attrs := [?]vk.VertexInputAttributeDescription{
		{location = 0, format = .R32G32B32A32_SFLOAT, offset = u32(offset_of(Q, bounds))},
		{location = 1, format = .R32G32B32A32_SFLOAT, offset = u32(offset_of(Q, clip))},
		{location = 2, format = .R32G32B32A32_SFLOAT, offset = u32(offset_of(Q, color))},
		{location = 3, format = .R32G32B32A32_SFLOAT, offset = u32(offset_of(Q, border_color))},
		{location = 4, format = .R32G32_SFLOAT, offset = u32(offset_of(Q, radius))},
		{location = 5, format = .R32G32B32A32_SFLOAT, offset = u32(offset_of(Q, uv))},
	}
	input := vk.PipelineVertexInputStateCreateInfo{
		sType = .PIPELINE_VERTEX_INPUT_STATE_CREATE_INFO,
		vertexBindingDescriptionCount = 1, pVertexBindingDescriptions = &binding,
		vertexAttributeDescriptionCount = len(attrs), pVertexAttributeDescriptions = &attrs[0],
	}
	assembly := vk.PipelineInputAssemblyStateCreateInfo{
		sType = .PIPELINE_INPUT_ASSEMBLY_STATE_CREATE_INFO, topology = .TRIANGLE_STRIP,
	}
	viewport := vk.PipelineViewportStateCreateInfo{
		sType = .PIPELINE_VIEWPORT_STATE_CREATE_INFO, viewportCount = 1, scissorCount = 1,
	}
	raster := vk.PipelineRasterizationStateCreateInfo{
		sType = .PIPELINE_RASTERIZATION_STATE_CREATE_INFO, polygonMode = .FILL, lineWidth = 1,
	}
	samples := vk.PipelineMultisampleStateCreateInfo{
		sType = .PIPELINE_MULTISAMPLE_STATE_CREATE_INFO, rasterizationSamples = {._1},
	}
	depth := vk.PipelineDepthStencilStateCreateInfo{sType = .PIPELINE_DEPTH_STENCIL_STATE_CREATE_INFO}
	attachment := vk.PipelineColorBlendAttachmentState{
		blendEnable = true, colorWriteMask = {.R, .G, .B, .A},
		srcColorBlendFactor = .ONE, dstColorBlendFactor = .ONE_MINUS_SRC_ALPHA,
		srcAlphaBlendFactor = .ONE, dstAlphaBlendFactor = .ONE_MINUS_SRC_ALPHA,
	}
	blend := vk.PipelineColorBlendStateCreateInfo{
		sType = .PIPELINE_COLOR_BLEND_STATE_CREATE_INFO, attachmentCount = 1, pAttachments = &attachment,
	}
	states := [?]vk.DynamicState{.VIEWPORT, .SCISSOR}
	dynamic_state := vk.PipelineDynamicStateCreateInfo{
		sType = .PIPELINE_DYNAMIC_STATE_CREATE_INFO,
		dynamicStateCount = len(states), pDynamicStates = &states[0],
	}
	pipeline := vk.GraphicsPipelineCreateInfo{
		sType = .GRAPHICS_PIPELINE_CREATE_INFO,
		stageCount = len(stages), pStages = &stages[0],
		pVertexInputState = &input, pInputAssemblyState = &assembly, pViewportState = &viewport,
		pRasterizationState = &raster, pMultisampleState = &samples, pDepthStencilState = &depth,
		pColorBlendState = &blend, pDynamicState = &dynamic_state,
		layout = pipeline_layout^, renderPass = pass,
	}
	res := a.CreateGraphicsPipelines(d, 0, 1, &pipeline, nil, pipeline_out)
	if res != .SUCCESS {
		log.errorf("vkCreateGraphicsPipelines failed: %v (sampled=%v)", res, sampled)
	} else {
		log.debugf("graphics pipeline created: sampled=%v", sampled)
	}
	return res
}
