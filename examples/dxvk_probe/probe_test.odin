#+build windows
package dxvk_probe

import "../../dxvk"
import "../../gpu"
import "../../scene"
import "core:dynlib"
import "core:fmt"
import "core:testing"
import d3d11 "vendor:directx/d3d11"
import dxgi "vendor:directx/dxgi"
import vk "vendor:vulkan"

SIZE :: 32

Create_Device :: #type proc "system" (
	adapter: ^dxgi.IAdapter, driver: d3d11.DRIVER_TYPE, software: d3d11.HMODULE,
	flags: d3d11.CREATE_DEVICE_FLAGS, levels: [^]d3d11.FEATURE_LEVEL, level_count, sdk: u32,
	device: ^^d3d11.IDevice, feature_level: ^d3d11.FEATURE_LEVEL, immediate: ^^d3d11.IDeviceContext,
) -> d3d11.HRESULT

@(test)
live_dxvk :: proc(t: ^testing.T) {
	d3d, loaded := dynlib.load_library("d3d11.dll")
	if !testing.expect(t, loaded, "DXVK d3d11.dll unavailable") do return
	defer dynlib.unload_library(d3d)
	entry, found := dynlib.symbol_address(d3d, "D3D11CreateDevice")
	if !testing.expect(t, found, "D3D11CreateDevice unavailable") do return

	create_device := cast(Create_Device)entry
	d3d_device: ^d3d11.IDevice
	immediate: ^d3d11.IDeviceContext
	feature := d3d11.FEATURE_LEVEL._11_0
	hr := create_device(nil, .HARDWARE, nil, {}, &feature, 1, d3d11.SDK_VERSION, &d3d_device, nil, &immediate)
	if !check_hr(t, hr, "D3D11CreateDevice") do return
	defer d3d_device.Release(d3d_device)
	defer immediate.Release(immediate)

	device: dxvk.Device
	if !check_hr(t, dxvk.open(&device, d3d_device), "IDXGIVkInteropDevice") do return
	defer dxvk.close(&device)
	loader, loader_found := dynlib.load_library("vulkan-1.dll")
	if !testing.expect(t, loader_found, "Vulkan loader unavailable") do return
	defer dynlib.unload_library(loader)
	entry, found = dynlib.symbol_address(loader, "vkGetInstanceProcAddr")
	if !testing.expect(t, found, "vkGetInstanceProcAddr unavailable") do return
	vk.GetInstanceProcAddr = cast(vk.ProcGetInstanceProcAddr)entry
	vk.load_proc_addresses_instance(device.instance)
	api: vk.Device_VTable
	vk.load_proc_addresses_device_vtable(device.device, &api)
	memory: vk.PhysicalDeviceMemoryProperties
	vk.GetPhysicalDeviceMemoryProperties(device.physical, &memory)
	physical: vk.PhysicalDeviceProperties
	vk.GetPhysicalDeviceProperties(device.physical, &physical)
	fmt.printf("DXVK Vulkan device: %s\n", cstring(&physical.deviceName[0]))

	desc := d3d11.TEXTURE2D_DESC{
		Width = SIZE, Height = SIZE, MipLevels = 1, ArraySize = 1,
		Format = .R8G8B8A8_UNORM, SampleDesc = {Count = 1}, Usage = .DEFAULT,
		BindFlags = {.RENDER_TARGET},
	}
	target: ^d3d11.ITexture2D
	if !check_hr(t, d3d_device.CreateTexture2D(d3d_device, &desc, nil, &target), "CreateTexture2D render target") do return
	defer target.Release(target)

	texture: dxvk.Texture
	if !check_hr(t, dxvk.open_texture(&texture, &device, target), "IDXGIVkInteropSurface") do return
	defer dxvk.close_texture(&texture)
	info, result := dxvk.image_info(&texture)
	if !check_hr(t, result, "GetVulkanImageInfo") do return
	if !testing.expect(t, info.image != {} && info.create.extent == {SIZE, SIZE, 1} &&
	   info.create.format == .R8G8B8A8_UNORM && .COLOR_ATTACHMENT in info.create.usage &&
	   info.layout != .UNDEFINED, "Unexpected Vulkan image metadata") {
		return
	}

	desc.Usage, desc.BindFlags, desc.CPUAccessFlags = .STAGING, {}, {.READ}
	staging: ^d3d11.ITexture2D
	if !check_hr(t, d3d_device.CreateTexture2D(d3d_device, &desc, nil, &staging), "CreateTexture2D staging") do return
	defer staging.Release(staging)

	rtv: ^d3d11.IRenderTargetView
	if !check_hr(t, d3d_device.CreateRenderTargetView(d3d_device, target, nil, &rtv), "CreateRenderTargetView") do return
	defer rtv.Release(rtv)
	green := [4]f32{0, 1, 0, 1}
	immediate.ClearRenderTargetView(immediate, rtv, &green)

	// A DXVK-side transition materializes a deferred clear before the Vulkan pass.
	work_layout := vk.ImageLayout.COLOR_ATTACHMENT_OPTIMAL
	if work_layout == info.layout do work_layout = .GENERAL
	subresources := vk.ImageSubresourceRange{aspectMask = {.COLOR}, levelCount = 1, layerCount = 1}
	result = dxvk.transition_image(&device, &texture, subresources, info.layout, work_layout)
	if !check_hr(t, result, "TransitionSurfaceLayout") do return
	if !draw_quad(t, &device, &api, memory, info, work_layout) do return
	// DXVK 3 tracks the external layout. Hand it back through the same API.
	result = dxvk.transition_image(&device, &texture, subresources, work_layout, info.layout)
	if !check_hr(t, result, "Restore DXVK layout") do return
	dxvk.flush(&device)
	_ = check_pixels(t, immediate, target, staging, {255, 0, 0, 255})
}

check_pixels :: proc(t: ^testing.T, immediate: ^d3d11.IDeviceContext, target, staging: ^d3d11.ITexture2D, expected: [4]u8) -> bool {
	immediate.CopyResource(immediate, staging, target)
	mapped: d3d11.MAPPED_SUBRESOURCE
	if !check_hr(t, immediate.Map(immediate, staging, 0, .READ, {}, &mapped), "Map staging") do return false
	defer immediate.Unmap(immediate, staging, 0)
	data := cast([^][4]u8)mapped.pData
	pitch := int(mapped.RowPitch) / 4
	outside := testing.expect_value(t, data[2 * pitch + 2], [4]u8{0, 255, 0, 255})
	inside := testing.expect_value(t, data[12 * pitch + 12], expected)
	return inside && outside
}

draw_quad :: proc(t: ^testing.T, device: ^dxvk.Device, api: ^vk.Device_VTable, memory: vk.PhysicalDeviceMemoryProperties, info: dxvk.Image_Info, work_layout: vk.ImageLayout) -> bool {
	d := device.device
	range := vk.ImageSubresourceRange{aspectMask = {.COLOR}, levelCount = 1, layerCount = 1}
	view_info := vk.ImageViewCreateInfo{
		sType = .IMAGE_VIEW_CREATE_INFO, image = info.image, viewType = .D2,
		format = info.create.format, subresourceRange = range,
	}
	view: vk.ImageView
	if !check_vk(t, api.CreateImageView(d, &view_info, nil, &view)) do return false
	defer api.DestroyImageView(d, view, nil)

	attachment := vk.AttachmentDescription{
		format = info.create.format, samples = {._1}, loadOp = .LOAD, storeOp = .STORE,
		stencilLoadOp = .DONT_CARE, stencilStoreOp = .DONT_CARE,
		initialLayout = work_layout, finalLayout = work_layout,
	}
	ref := vk.AttachmentReference{layout = .COLOR_ATTACHMENT_OPTIMAL}
	subpass := vk.SubpassDescription{pipelineBindPoint = .GRAPHICS, colorAttachmentCount = 1, pColorAttachments = &ref}
	dependencies := [?]vk.SubpassDependency{
		{
			srcSubpass = vk.SUBPASS_EXTERNAL, dstSubpass = 0,
			srcStageMask = {.ALL_COMMANDS}, dstStageMask = {.COLOR_ATTACHMENT_OUTPUT},
			srcAccessMask = {.MEMORY_WRITE}, dstAccessMask = {.COLOR_ATTACHMENT_READ, .COLOR_ATTACHMENT_WRITE},
		},
		{
			srcSubpass = 0, dstSubpass = vk.SUBPASS_EXTERNAL,
			srcStageMask = {.COLOR_ATTACHMENT_OUTPUT}, dstStageMask = {.ALL_COMMANDS},
			srcAccessMask = {.COLOR_ATTACHMENT_WRITE}, dstAccessMask = {.MEMORY_READ, .MEMORY_WRITE},
		},
	}
	pass_info := vk.RenderPassCreateInfo{
		sType = .RENDER_PASS_CREATE_INFO, attachmentCount = 1, pAttachments = &attachment,
		subpassCount = 1, pSubpasses = &subpass, dependencyCount = len(dependencies),
		pDependencies = raw_data(dependencies[:]),
	}
	pass: vk.RenderPass
	if !check_vk(t, api.CreateRenderPass(d, &pass_info, nil, &pass)) do return false
	defer api.DestroyRenderPass(d, pass, nil)
	fb_info := vk.FramebufferCreateInfo{
		sType = .FRAMEBUFFER_CREATE_INFO, renderPass = pass, attachmentCount = 1,
		pAttachments = &view, width = SIZE, height = SIZE, layers = 1,
	}
	fb: vk.Framebuffer
	if !check_vk(t, api.CreateFramebuffer(d, &fb_info, nil, &fb)) do return false
	defer api.DestroyFramebuffer(d, fb, nil)

	renderer: gpu.Renderer
	atlas := [1]u8{255}
	if !check_vk(t, gpu.init(&renderer, dxvk.gpu_handles(device, api, memory), pass, atlas[:], 1, 1)) do return false
	defer gpu.destroy(&renderer)

	pool_info := vk.CommandPoolCreateInfo{sType = .COMMAND_POOL_CREATE_INFO, queueFamilyIndex = device.family}
	pool: vk.CommandPool
	if !check_vk(t, api.CreateCommandPool(d, &pool_info, nil, &pool)) do return false
	defer api.DestroyCommandPool(d, pool, nil)
	cmd_info := vk.CommandBufferAllocateInfo{
		sType = .COMMAND_BUFFER_ALLOCATE_INFO, commandPool = pool, level = .PRIMARY, commandBufferCount = 1,
	}
	cmd: vk.CommandBuffer
	if !check_vk(t, api.AllocateCommandBuffers(d, &cmd_info, &cmd)) do return false
	begin := vk.CommandBufferBeginInfo{sType = .COMMAND_BUFFER_BEGIN_INFO, flags = {.ONE_TIME_SUBMIT}}
	if !check_vk(t, api.BeginCommandBuffer(cmd, &begin)) do return false
	extent := vk.Extent2D{SIZE, SIZE}
	pass_begin := vk.RenderPassBeginInfo{
		sType = .RENDER_PASS_BEGIN_INFO, renderPass = pass, framebuffer = fb, renderArea = {extent = extent},
	}
	api.CmdBeginRenderPass(cmd, &pass_begin, .INLINE)
	quads := [?]scene.Quad{{bounds = {8, 8, 16, 16}, clip = {0, 0, SIZE, SIZE}, color = {1, 0, 0, 1}}}
	if !check_vk(t, gpu.record(&renderer, cmd, extent, SIZE, SIZE, quads[:])) do return false
	api.CmdEndRenderPass(cmd)
	if !check_vk(t, api.EndCommandBuffer(cmd)) do return false

	fence_info := vk.FenceCreateInfo{sType = .FENCE_CREATE_INFO}
	fence: vk.Fence
	if !check_vk(t, api.CreateFence(d, &fence_info, nil, &fence)) do return false
	defer api.DestroyFence(d, fence, nil)
	submit := vk.SubmitInfo{sType = .SUBMIT_INFO, commandBufferCount = 1, pCommandBuffers = &cmd}
	dxvk.flush(device)
	dxvk.lock(device)
	result := api.QueueSubmit(device.queue, 1, &submit, fence)
	dxvk.unlock(device)
	if !check_vk(t, result) do return false
	return check_vk(t, api.WaitForFences(d, 1, &fence, true, max(u64)))
}

check_hr :: proc(t: ^testing.T, result: $H, operation: string, loc := #caller_location) -> bool {
	return testing.expectf(t, result >= 0, "%s failed with HRESULT 0x%08x", operation, u32(result), loc = loc)
}

check_vk :: proc(t: ^testing.T, result: vk.Result, loc := #caller_location) -> bool {
	return testing.expectf(t, result == .SUCCESS, "Vulkan operation failed with %v", result, loc = loc)
}
