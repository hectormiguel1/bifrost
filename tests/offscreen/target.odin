package offscreen

import "../../gpu"
import "core:dynlib"
import "core:mem"
import "core:sync"
import vk "vendor:vulkan"

// The caller owns h. A successful end retires the only command buffer.
Target :: struct {
	pass: vk.RenderPass,
	extent: vk.Extent2D,

	h: gpu.Handles,
	image: vk.Image,
	image_memory: vk.DeviceMemory,
	view: vk.ImageView,
	framebuffer: vk.Framebuffer,
	pool: vk.CommandPool,
	cmd: vk.CommandBuffer,
	fence: vk.Fence,
	buffer: vk.Buffer,
	buffer_memory: vk.DeviceMemory,
	mapped: []u8,
	active, pending, ready: bool,
}

init :: proc(t: ^Target, h: gpu.Handles, extent: vk.Extent2D, readback := false, srgb := false) -> (result: vk.Result) {
	if t == nil || t.h.api != nil || h.api == nil || h.device == nil || h.queue == nil ||
	   extent.width == 0 || extent.height == 0 {
		return .ERROR_INITIALIZATION_FAILED
	}
	area := u64(extent.width) * u64(extent.height)
	if readback && area > u64(max(int)) / 4 do return .ERROR_OUT_OF_HOST_MEMORY
	t^ = {h = h, extent = extent}
	defer if result != .SUCCESS do destroy(t)

	api, device := h.api, h.device
	image_info := vk.ImageCreateInfo{
		sType = .IMAGE_CREATE_INFO, imageType = .D2,
		format = .R8G8B8A8_SRGB if srgb else .R8G8B8A8_UNORM,
		extent = {extent.width, extent.height, 1}, mipLevels = 1, arrayLayers = 1,
		samples = {._1}, tiling = .OPTIMAL, usage = {.COLOR_ATTACHMENT}, sharingMode = .EXCLUSIVE,
	}
	if readback do image_info.usage += {.TRANSFER_SRC}
	api.CreateImage(device, &image_info, nil, &t.image) or_return
	requirements: vk.MemoryRequirements
	api.GetImageMemoryRequirements(device, t.image, &requirements)
	result = allocate(h, requirements, {.DEVICE_LOCAL}, &t.image_memory)
	if result == .ERROR_FEATURE_NOT_PRESENT do result = allocate(h, requirements, {}, &t.image_memory)
	if result != .SUCCESS do return
	api.BindImageMemory(device, t.image, t.image_memory, 0) or_return

	view_info := vk.ImageViewCreateInfo{
		sType = .IMAGE_VIEW_CREATE_INFO, image = t.image, viewType = .D2,
		format = image_info.format, subresourceRange = {aspectMask = {.COLOR}, levelCount = 1, layerCount = 1},
	}
	api.CreateImageView(device, &view_info, nil, &t.view) or_return
	attachment := vk.AttachmentDescription{
		format = image_info.format, samples = {._1}, loadOp = .CLEAR, storeOp = .STORE,
		stencilLoadOp = .DONT_CARE, stencilStoreOp = .DONT_CARE,
		initialLayout = .UNDEFINED, finalLayout = .COLOR_ATTACHMENT_OPTIMAL,
	}
	ref := vk.AttachmentReference{layout = .COLOR_ATTACHMENT_OPTIMAL}
	subpass := vk.SubpassDescription{pipelineBindPoint = .GRAPHICS, colorAttachmentCount = 1, pColorAttachments = &ref}
	dependency := vk.SubpassDependency{
		srcSubpass = 0, dstSubpass = vk.SUBPASS_EXTERNAL,
		srcStageMask = {.COLOR_ATTACHMENT_OUTPUT}, dstStageMask = {.TRANSFER},
		srcAccessMask = {.COLOR_ATTACHMENT_WRITE}, dstAccessMask = {.TRANSFER_READ},
	}
	pass_info := vk.RenderPassCreateInfo{
		sType = .RENDER_PASS_CREATE_INFO, attachmentCount = 1, pAttachments = &attachment,
		subpassCount = 1, pSubpasses = &subpass,
	}
	if readback {
		attachment.finalLayout = .TRANSFER_SRC_OPTIMAL
		pass_info.dependencyCount = 1
		pass_info.pDependencies = &dependency
	}
	api.CreateRenderPass(device, &pass_info, nil, &t.pass) or_return
	framebuffer_info := vk.FramebufferCreateInfo{
		sType = .FRAMEBUFFER_CREATE_INFO, renderPass = t.pass, attachmentCount = 1,
		pAttachments = &t.view, width = extent.width, height = extent.height, layers = 1,
	}
	api.CreateFramebuffer(device, &framebuffer_info, nil, &t.framebuffer) or_return

	if readback {
		size := int(area * 4)
		buffer_info := vk.BufferCreateInfo{
			sType = .BUFFER_CREATE_INFO, size = vk.DeviceSize(size), usage = {.TRANSFER_DST}, sharingMode = .EXCLUSIVE,
		}
		api.CreateBuffer(device, &buffer_info, nil, &t.buffer) or_return
		api.GetBufferMemoryRequirements(device, t.buffer, &requirements)
		allocate(h, requirements, {.HOST_VISIBLE, .HOST_COHERENT}, &t.buffer_memory) or_return
		api.BindBufferMemory(device, t.buffer, t.buffer_memory, 0) or_return
		mapped: rawptr
		api.MapMemory(device, t.buffer_memory, 0, vk.DeviceSize(size), {}, &mapped) or_return
		t.mapped = (cast([^]u8)mapped)[:size]
	}

	pool_info := vk.CommandPoolCreateInfo{
		sType = .COMMAND_POOL_CREATE_INFO, queueFamilyIndex = h.family, flags = {.TRANSIENT},
	}
	api.CreateCommandPool(device, &pool_info, nil, &t.pool) or_return
	cmd_info := vk.CommandBufferAllocateInfo{
		sType = .COMMAND_BUFFER_ALLOCATE_INFO, commandPool = t.pool, level = .PRIMARY, commandBufferCount = 1,
	}
	api.AllocateCommandBuffers(device, &cmd_info, &t.cmd) or_return
	fence_info := vk.FenceCreateInfo{sType = .FENCE_CREATE_INFO}
	return api.CreateFence(device, &fence_info, nil, &t.fence)
}

@(private)
allocate :: proc(h: gpu.Handles, req: vk.MemoryRequirements, flags: vk.MemoryPropertyFlags, out: ^vk.DeviceMemory) -> vk.Result {
	for i in 0 ..< h.memory.memoryTypeCount {
		if req.memoryTypeBits & (u32(1) << i) != 0 && flags <= h.memory.memoryTypes[i].propertyFlags {
			info := vk.MemoryAllocateInfo{sType = .MEMORY_ALLOCATE_INFO, allocationSize = req.size, memoryTypeIndex = i}
			return h.api.AllocateMemory(h.device, &info, nil, out)
		}
	}
	return .ERROR_FEATURE_NOT_PRESENT
}

destroy :: proc(t: ^Target) {
	if t == nil || t.h.api == nil do return
	api, device := t.h.api, t.h.device
	if t.pending do _ = api.WaitForFences(device, 1, &t.fence, true, max(u64))
	if t.fence != {} do api.DestroyFence(device, t.fence, nil)
	if t.pool != {} do api.DestroyCommandPool(device, t.pool, nil)
	if t.mapped != nil do api.UnmapMemory(device, t.buffer_memory)
	if t.buffer != {} do api.DestroyBuffer(device, t.buffer, nil)
	if t.buffer_memory != {} do api.FreeMemory(device, t.buffer_memory, nil)
	if t.framebuffer != {} do api.DestroyFramebuffer(device, t.framebuffer, nil)
	if t.pass != {} do api.DestroyRenderPass(device, t.pass, nil)
	if t.view != {} do api.DestroyImageView(device, t.view, nil)
	if t.image != {} do api.DestroyImage(device, t.image, nil)
	if t.image_memory != {} do api.FreeMemory(device, t.image_memory, nil)
	t^ = {}
}

begin :: proc(t: ^Target, clear: [4]f32) -> (vk.CommandBuffer, vk.Result) {
	if t == nil || t.h.api == nil || t.active || t.pending do return nil, .ERROR_INITIALIZATION_FAILED
	api := t.h.api
	result := api.ResetCommandPool(t.h.device, t.pool, {})
	if result != .SUCCESS do return nil, result
	cmd_info := vk.CommandBufferBeginInfo{sType = .COMMAND_BUFFER_BEGIN_INFO, flags = {.ONE_TIME_SUBMIT}}
	result = api.BeginCommandBuffer(t.cmd, &cmd_info)
	if result != .SUCCESS do return nil, result
	value := vk.ClearValue{color = {float32 = clear}}
	pass_info := vk.RenderPassBeginInfo{
		sType = .RENDER_PASS_BEGIN_INFO, renderPass = t.pass, framebuffer = t.framebuffer,
		renderArea = {extent = t.extent}, clearValueCount = 1, pClearValues = &value,
	}
	api.CmdBeginRenderPass(t.cmd, &pass_info, .INLINE)
	t.active, t.ready = true, false
	return t.cmd, .SUCCESS
}

end :: proc(t: ^Target, lock: proc(rawptr) = nil, unlock: proc(rawptr) = nil, user: rawptr = nil) -> (result: vk.Result) {
	if t == nil || !t.active || (lock == nil) != (unlock == nil) do return .ERROR_INITIALIZATION_FAILED
	api, device := t.h.api, t.h.device
	t.active = false
	api.CmdEndRenderPass(t.cmd)
	if t.buffer != {} {
		copy := vk.BufferImageCopy{
			imageSubresource = {aspectMask = {.COLOR}, layerCount = 1},
			imageExtent = {t.extent.width, t.extent.height, 1},
		}
		api.CmdCopyImageToBuffer(t.cmd, t.image, .TRANSFER_SRC_OPTIMAL, t.buffer, 1, &copy)
		barrier := vk.BufferMemoryBarrier{
			sType = .BUFFER_MEMORY_BARRIER, srcAccessMask = {.TRANSFER_WRITE}, dstAccessMask = {.HOST_READ},
			srcQueueFamilyIndex = vk.QUEUE_FAMILY_IGNORED, dstQueueFamilyIndex = vk.QUEUE_FAMILY_IGNORED,
			buffer = t.buffer, size = vk.DeviceSize(vk.WHOLE_SIZE),
		}
		api.CmdPipelineBarrier(t.cmd, {.TRANSFER}, {.HOST}, {}, 0, nil, 1, &barrier, 0, nil)
	}
	api.EndCommandBuffer(t.cmd) or_return
	api.ResetFences(device, 1, &t.fence) or_return
	submit := vk.SubmitInfo{sType = .SUBMIT_INFO, commandBufferCount = 1, pCommandBuffers = &t.cmd}
	if lock != nil do lock(user)
	result = api.QueueSubmit(t.h.queue, 1, &submit, t.fence)
	t.pending = result == .SUCCESS
	if unlock != nil do unlock(user)
	if result != .SUCCESS do return
	api.WaitForFences(device, 1, &t.fence, true, max(u64)) or_return
	t.pending, t.ready = false, true
	return .SUCCESS
}

// The tightly packed RGBA bytes remain valid until the next recording or destroy.
pixels :: proc(t: ^Target) -> []u8 {
	if t == nil || !t.ready do return nil
	return t.mapped
}

// Keep this value at a stable address until close. Its handles borrow its table.
// Open one headless fixture at a time while it supplies the shared instance resolver.
Headless :: struct {
	handles: gpu.Handles,
	api: vk.Device_VTable,
	library: dynlib.Library,
	destroy_instance: vk.ProcDestroyInstance,
	previous_resolver: vk.ProcGetInstanceProcAddr,
	resolver_installed: bool,
}

@(private)
dispatch_mutex: sync.Mutex

open :: proc(h: ^Headless) -> (result: vk.Result) {
	if h == nil || h.library != nil do return .ERROR_INITIALIZATION_FAILED
	when ODIN_OS == .Windows {
		library := "vulkan-1.dll"
	} else when ODIN_OS == .Darwin {
		library := "libvulkan.1.dylib"
	} else {
		library := "libvulkan.so.1"
	}
	loaded: bool
	h.library, loaded = dynlib.load_library(library)
	when ODIN_OS == .Darwin {
		if !loaded do h.library, loaded = dynlib.load_library("libMoltenVK.dylib")
	}
	if !loaded do return .ERROR_INCOMPATIBLE_DRIVER
	defer if result != .SUCCESS do close(h)

	address, found := dynlib.symbol_address(h.library, "vkGetInstanceProcAddr")
	if !found do return .ERROR_INCOMPATIBLE_DRIVER
	gipa := cast(vk.ProcGetInstanceProcAddr)address
	create_instance := cast(vk.ProcCreateInstance)gipa(nil, "vkCreateInstance")
	instance_extensions := cast(vk.ProcEnumerateInstanceExtensionProperties)gipa(nil, "vkEnumerateInstanceExtensionProperties")
	if create_instance == nil || instance_extensions == nil do return .ERROR_INCOMPATIBLE_DRIVER
	count: u32
	instance_extensions(nil, &count, nil) or_return
	available, err := mem.make([]vk.ExtensionProperties, count)
	if err != nil do return .ERROR_OUT_OF_HOST_MEMORY
	defer delete(available)
	if count > 0 do instance_extensions(nil, &count, raw_data(available)) or_return
	enabled: [2]cstring
	enabled_count := 0
	flags: vk.InstanceCreateFlags
	if supports(available[:count], vk.KHR_PORTABILITY_ENUMERATION_EXTENSION_NAME) {
		enabled[enabled_count] = vk.KHR_PORTABILITY_ENUMERATION_EXTENSION_NAME
		enabled_count += 1
		flags += {.ENUMERATE_PORTABILITY_KHR}
	}
	if supports(available[:count], vk.KHR_GET_PHYSICAL_DEVICE_PROPERTIES_2_EXTENSION_NAME) {
		enabled[enabled_count] = vk.KHR_GET_PHYSICAL_DEVICE_PROPERTIES_2_EXTENSION_NAME
		enabled_count += 1
	}
	app := vk.ApplicationInfo{sType = .APPLICATION_INFO, apiVersion = vk.API_VERSION_1_0}
	instance_info := vk.InstanceCreateInfo{
		sType = .INSTANCE_CREATE_INFO, pApplicationInfo = &app, flags = flags,
		enabledExtensionCount = u32(enabled_count), ppEnabledExtensionNames = &enabled[0],
	}
	create_instance(&instance_info, nil, &h.handles.instance) or_return

	instance := h.handles.instance
	h.destroy_instance = cast(vk.ProcDestroyInstance)gipa(instance, "vkDestroyInstance")
	enumerate_physical := cast(vk.ProcEnumeratePhysicalDevices)gipa(instance, "vkEnumeratePhysicalDevices")
	queue_properties := cast(vk.ProcGetPhysicalDeviceQueueFamilyProperties)gipa(instance, "vkGetPhysicalDeviceQueueFamilyProperties")
	device_extensions := cast(vk.ProcEnumerateDeviceExtensionProperties)gipa(instance, "vkEnumerateDeviceExtensionProperties")
	create_device := cast(vk.ProcCreateDevice)gipa(instance, "vkCreateDevice")
	memory_properties := cast(vk.ProcGetPhysicalDeviceMemoryProperties)gipa(instance, "vkGetPhysicalDeviceMemoryProperties")

	enumerate_physical(instance, &count, nil) or_return
	if count == 0 do return .ERROR_INITIALIZATION_FAILED
	physical_devices, physical_err := mem.make([]vk.PhysicalDevice, count)
	if physical_err != nil do return .ERROR_OUT_OF_HOST_MEMORY
	defer delete(physical_devices)
	enumerate_physical(instance, &count, raw_data(physical_devices)) or_return
	for physical in physical_devices[:count] {
		family_count: u32
		queue_properties(physical, &family_count, nil)
		if family_count == 0 do continue
		families, family_err := mem.make([]vk.QueueFamilyProperties, family_count)
		if family_err != nil do return .ERROR_OUT_OF_HOST_MEMORY
		defer delete(families)
		queue_properties(physical, &family_count, raw_data(families))
		for family, i in families[:family_count] {
			if .GRAPHICS in family.queueFlags && family.queueCount > 0 {
				h.handles.physical = physical
				h.handles.family = u32(i)
				break
			}
		}
		if h.handles.physical != nil do break
	}
	physical := h.handles.physical
	if physical == nil do return .ERROR_INITIALIZATION_FAILED

	device_extensions(physical, nil, &count, nil) or_return
	available_device, extension_err := mem.make([]vk.ExtensionProperties, count)
	if extension_err != nil do return .ERROR_OUT_OF_HOST_MEMORY
	defer delete(available_device)
	if count > 0 do device_extensions(physical, nil, &count, raw_data(available_device)) or_return
	portability: cstring = vk.KHR_PORTABILITY_SUBSET_EXTENSION_NAME
	priority: f32 = 1
	queue_info := vk.DeviceQueueCreateInfo{
		sType = .DEVICE_QUEUE_CREATE_INFO, queueFamilyIndex = h.handles.family, queueCount = 1, pQueuePriorities = &priority,
	}
	device_info := vk.DeviceCreateInfo{
		sType = .DEVICE_CREATE_INFO, queueCreateInfoCount = 1, pQueueCreateInfos = &queue_info,
	}
	if supports(available_device[:count], portability) {
		device_info.enabledExtensionCount = 1
		device_info.ppEnabledExtensionNames = &portability
	}
	create_device(physical, &device_info, nil, &h.handles.device) or_return
	{
		sync.mutex_guard(&dispatch_mutex)
		old := vk.GetDeviceProcAddr
		vk.GetDeviceProcAddr = cast(vk.ProcGetDeviceProcAddr)gipa(instance, "vkGetDeviceProcAddr")
		vk.load_proc_addresses_device_vtable(h.handles.device, &h.api)
		vk.GetDeviceProcAddr = old
	}
	h.previous_resolver = vk.GetInstanceProcAddr
	vk.GetInstanceProcAddr = gipa
	h.resolver_installed = true
	h.handles.api = &h.api
	h.api.GetDeviceQueue(h.handles.device, h.handles.family, 0, &h.handles.queue)
	memory_properties(physical, &h.handles.memory)
	return .SUCCESS
}

close :: proc(h: ^Headless) {
	if h == nil || h.library == nil do return
	if h.handles.device != nil do h.api.DestroyDevice(h.handles.device, nil)
	if h.handles.instance != nil do h.destroy_instance(h.handles.instance, nil)
	if h.resolver_installed do vk.GetInstanceProcAddr = h.previous_resolver
	dynlib.unload_library(h.library)
	h^ = {}
}

@(private)
supports :: proc(extensions: []vk.ExtensionProperties, name: cstring) -> bool {
	for &extension in extensions {
		if string(cstring(&extension.extensionName[0])) == string(name) do return true
	}
	return false
}
