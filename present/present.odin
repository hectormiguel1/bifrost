package present

import "core:log"
import "core:mem"
import "../gpu"
import vk "vendor:vulkan"

// The host keeps all handles and the device table alive through destroy.
// Supply both queue callbacks when other threads access the same queue.
// The application serializes presenter calls and keeps the queue valid.
Handles :: struct {
	instance: vk.Instance,
	physical: vk.PhysicalDevice,
	device: vk.Device,
	queue: vk.Queue,
	family: u32,
	surface: vk.SurfaceKHR,
	api: ^vk.Device_VTable,
	resolve: vk.ProcGetInstanceProcAddr,
	lock: proc(user: rawptr),
	unlock: proc(user: rawptr),
	queue_user: rawptr,
	// Set only if the device enabled both KHR present_id and present_wait features.
	present_wait: bool,
}

// Build renderer handles using the caller's instance dispatch. A zero result
// means the supplied handles cannot be used for rendering.
gpu_handles :: proc(h: Handles) -> gpu.Handles {
	if h.resolve == nil || h.instance == nil || h.physical == nil || h.device == nil || h.api == nil {
		log.debug("present.gpu_handles: incomplete handles")
		return {}
	}
	get := cast(vk.ProcGetPhysicalDeviceMemoryProperties)h.resolve(h.instance, "vkGetPhysicalDeviceMemoryProperties")
	if get == nil {
		log.debug("present.gpu_handles: vkGetPhysicalDeviceMemoryProperties unavailable")
		return {}
	}
	result := gpu.Handles{
		instance = h.instance, physical = h.physical, device = h.device,
		queue = h.queue, family = h.family, surface = h.surface, api = h.api,
	}
	get(h.physical, &result.memory)
	return result
}

Presenter :: struct {
	pass: vk.RenderPass,
	extent: vk.Extent2D,
	format: vk.Format,

	h: Handles,
	allocator: mem.Allocator,
	swapchain: vk.SwapchainKHR,
	images: []Swapchain_Image,
	pool: vk.CommandPool,
	cmd: vk.CommandBuffer,
	available: vk.Semaphore,
	acquired: vk.Fence,
	submitted: vk.Fence,
	image_index: u32,
	active, unusable, queue_used, suboptimal, acquisition_pending: bool,
	present_id: u64,
}

@(private)
Swapchain_Image :: struct {
	view: vk.ImageView,
	framebuffer: vk.Framebuffer,
	finished: vk.Semaphore,
}

// The swapchain extent a surface gives for a requested size. An undefined surface size takes the request clamped to its limits.
surface_extent :: proc(caps: vk.SurfaceCapabilitiesKHR, width, height: u32) -> vk.Extent2D {
	if caps.currentExtent.width != max(u32) do return caps.currentExtent
	return {
		clamp(width, caps.minImageExtent.width, caps.maxImageExtent.width),
		clamp(height, caps.minImageExtent.height, caps.maxImageExtent.height),
	}
}

// Initialize a zeroed presenter with the framebuffer size in pixels.
// Rebuild with destroy followed by init.
init :: proc(p: ^Presenter, h: Handles, width, height: u32) -> (result: vk.Result) {
	if p == nil || p.h.api != nil || h.instance == nil || h.resolve == nil || h.physical == nil || h.device == nil ||
	   h.queue == nil || h.surface == {} || h.api == nil || (h.lock == nil) != (h.unlock == nil) {
		log.warn("present.init rejected: invalid handles or presenter already initialized")
		return .ERROR_INITIALIZATION_FAILED
	}
	if width == 0 || height == 0 {
		log.debugf("present.init deferred: zero extent %dx%d", width, height)
		return .ERROR_OUT_OF_DATE_KHR
	}
	api := h.api
	support := cast(vk.ProcGetPhysicalDeviceSurfaceSupportKHR)h.resolve(h.instance, "vkGetPhysicalDeviceSurfaceSupportKHR")
	capabilities := cast(vk.ProcGetPhysicalDeviceSurfaceCapabilitiesKHR)h.resolve(h.instance, "vkGetPhysicalDeviceSurfaceCapabilitiesKHR")
	get_formats := cast(vk.ProcGetPhysicalDeviceSurfaceFormatsKHR)h.resolve(h.instance, "vkGetPhysicalDeviceSurfaceFormatsKHR")
	if support == nil || capabilities == nil || get_formats == nil || api.CreateSwapchainKHR == nil ||
	   api.DestroySwapchainKHR == nil || api.GetSwapchainImagesKHR == nil ||
	   api.AcquireNextImageKHR == nil || api.QueuePresentKHR == nil {
		log.error("present.init failed: required swapchain procedures missing")
		return .ERROR_EXTENSION_NOT_PRESENT
	}

	supported: b32
	if r := support(h.physical, h.family, h.surface, &supported); r != .SUCCESS {
		log.errorf("vkGetPhysicalDeviceSurfaceSupportKHR failed: %v", r)
		return r
	}
	if !supported {
		log.errorf("surface unsupported for queue family %d", h.family)
		return .ERROR_INITIALIZATION_FAILED
	}

	caps: vk.SurfaceCapabilitiesKHR
	if r := capabilities(h.physical, h.surface, &caps); r != .SUCCESS {
		log.errorf("vkGetPhysicalDeviceSurfaceCapabilitiesKHR failed: %v", r)
		return r
	}
	if .COLOR_ATTACHMENT not_in caps.supportedUsageFlags {
		log.error("surface does not support COLOR_ATTACHMENT usage")
		return .ERROR_FORMAT_NOT_SUPPORTED
	}
	extent := surface_extent(caps, width, height)
	if extent.width == 0 || extent.height == 0 {
		log.debugf("present.init deferred: clamped extent is zero (%dx%d)", extent.width, extent.height)
		return .ERROR_OUT_OF_DATE_KHR
	}

	surface_format: vk.SurfaceFormatKHR
	{
		formats, count := query_array(vk.SurfaceFormatKHR, h.physical, h.surface, get_formats, .ERROR_FORMAT_NOT_SUPPORTED) or_return
		defer delete(formats)
		surface_format = select_format(formats[:count])
	}

	alpha: vk.CompositeAlphaFlagsKHR
	for flag in vk.CompositeAlphaFlagKHR {
		if flag in caps.supportedCompositeAlpha {
			alpha = {flag}
			break
		}
	}
	if alpha == {} {
		log.error("surface exposes no supported composite alpha mode")
		return .ERROR_INITIALIZATION_FAILED
	}

	image_count := caps.minImageCount
	if image_count < max(u32) && (caps.maxImageCount == 0 || image_count < caps.maxImageCount) {
		image_count += 1
	}

	p^ = {h = h, extent = extent, format = surface_format.format, allocator = context.allocator}
	p.h.present_wait &&= api.WaitForPresentKHR != nil
	defer if result != .SUCCESS do destroy(p)

	swap_info := vk.SwapchainCreateInfoKHR{
		sType = .SWAPCHAIN_CREATE_INFO_KHR,
		surface = h.surface,
		minImageCount = image_count,
		imageFormat = p.format,
		imageColorSpace = surface_format.colorSpace,
		imageExtent = extent,
		imageArrayLayers = 1,
		imageUsage = {.COLOR_ATTACHMENT},
		imageSharingMode = .EXCLUSIVE,
		preTransform = caps.currentTransform,
		compositeAlpha = alpha,
		presentMode = .FIFO,
		clipped = true,
	}
	if r := api.CreateSwapchainKHR(h.device, &swap_info, nil, &p.swapchain); r != .SUCCESS {
		log.errorf("vkCreateSwapchainKHR failed: %v", r)
		return r
	}
	create_pass(p) or_return
	create_images(p) or_return

	pool_info := vk.CommandPoolCreateInfo{
		sType = .COMMAND_POOL_CREATE_INFO,
		flags = {.TRANSIENT},
		queueFamilyIndex = h.family,
	}
	if r := api.CreateCommandPool(h.device, &pool_info, nil, &p.pool); r != .SUCCESS {
		log.errorf("vkCreateCommandPool failed: %v", r)
		return r
	}
	cmd_info := vk.CommandBufferAllocateInfo{
		sType = .COMMAND_BUFFER_ALLOCATE_INFO,
		commandPool = p.pool,
		level = .PRIMARY,
		commandBufferCount = 1,
	}
	if r := api.AllocateCommandBuffers(h.device, &cmd_info, &p.cmd); r != .SUCCESS {
		log.errorf("vkAllocateCommandBuffers failed: %v", r)
		return r
	}

	sem_info := vk.SemaphoreCreateInfo{sType = .SEMAPHORE_CREATE_INFO}
	if r := api.CreateSemaphore(h.device, &sem_info, nil, &p.available); r != .SUCCESS {
		log.errorf("vkCreateSemaphore failed: %v", r)
		return r
	}
	fence_info := vk.FenceCreateInfo{sType = .FENCE_CREATE_INFO}
	if r := api.CreateFence(h.device, &fence_info, nil, &p.acquired); r != .SUCCESS {
		log.errorf("vkCreateFence(acquired) failed: %v", r)
		return r
	}
	fence_info.flags = {.SIGNALED}
	if r := api.CreateFence(h.device, &fence_info, nil, &p.submitted); r != .SUCCESS {
		log.errorf("vkCreateFence(submitted) failed: %v", r)
		return r
	}
	log.infof("swapchain initialized: %dx%d format=%v colorspace=%v images=%d present_wait=%v", extent.width, extent.height, p.format, surface_format.colorSpace, len(p.images), p.h.present_wait)
	return .SUCCESS
}

@(private)
select_format :: proc(formats: []vk.SurfaceFormatKHR) -> vk.SurfaceFormatKHR {
	if formats[0].format == .UNDEFINED do return {.B8G8R8A8_SRGB, formats[0].colorSpace}
	preferred := [?]vk.Format{.B8G8R8A8_SRGB, .R8G8B8A8_SRGB, .B8G8R8A8_UNORM, .R8G8B8A8_UNORM}
	for format in preferred {
		for candidate in formats {
			if candidate.format == format && candidate.colorSpace == .SRGB_NONLINEAR do return candidate
		}
	}
	return formats[0]
}

@(private)
create_pass :: proc(p: ^Presenter) -> vk.Result {
	attachment := vk.AttachmentDescription{
		format = p.format,
		samples = {._1},
		loadOp = .CLEAR,
		storeOp = .STORE,
		stencilLoadOp = .DONT_CARE,
		stencilStoreOp = .DONT_CARE,
		initialLayout = .UNDEFINED,
		finalLayout = .PRESENT_SRC_KHR,
	}
	color := vk.AttachmentReference{attachment = 0, layout = .COLOR_ATTACHMENT_OPTIMAL}
	subpass := vk.SubpassDescription{
		pipelineBindPoint = .GRAPHICS,
		colorAttachmentCount = 1,
		pColorAttachments = &color,
	}
	// The acquired semaphore also protects the implicit layout transition.
	dependency := vk.SubpassDependency{
		srcSubpass = vk.SUBPASS_EXTERNAL,
		dstSubpass = 0,
		srcStageMask = {.COLOR_ATTACHMENT_OUTPUT},
		dstStageMask = {.COLOR_ATTACHMENT_OUTPUT},
		dstAccessMask = {.COLOR_ATTACHMENT_WRITE},
	}
	info := vk.RenderPassCreateInfo{
		sType = .RENDER_PASS_CREATE_INFO,
		attachmentCount = 1,
		pAttachments = &attachment,
		subpassCount = 1,
		pSubpasses = &subpass,
		dependencyCount = 1,
		pDependencies = &dependency,
	}
	res := p.h.api.CreateRenderPass(p.h.device, &info, nil, &p.pass)
	if res != .SUCCESS do log.errorf("vkCreateRenderPass failed: %v", res)
	return res
}

// Queries a variable-length Vulkan array, retrying on INCOMPLETE. Caller frees items.
@(private)
query_array :: proc(
	$E: typeid,
	a: $A,
	b: $B,
	query: proc "system" (A, B, ^u32, [^]E) -> vk.Result,
	empty_err: vk.Result,
) -> (items: []E, count: u32, result: vk.Result) {
	for {
		n: u32
		query(a, b, &n, nil) or_return
		if n == 0 do return nil, 0, empty_err
		buf, err := make([]E, n)
		if err != nil do return nil, 0, .ERROR_OUT_OF_HOST_MEMORY
		result = query(a, b, &n, raw_data(buf))
		if result == .SUCCESS && n > 0 do return buf, n, .SUCCESS
		delete(buf)
		if result == .INCOMPLETE do continue
		if result != .SUCCESS do return nil, 0, result
		return nil, 0, empty_err
	}
}

@(private)
create_images :: proc(p: ^Presenter) -> vk.Result {
	api, device := p.h.api, p.h.device
	images, count := query_array(vk.Image, device, p.swapchain, api.GetSwapchainImagesKHR, .ERROR_INITIALIZATION_FAILED) or_return
	defer delete(images)

	err: mem.Allocator_Error
	p.images, err = make([]Swapchain_Image, count, p.allocator)
	if err != nil {
		log.errorf("swapchain image slice allocation failed: count=%d", count)
		return .ERROR_OUT_OF_HOST_MEMORY
	}
	sem_info := vk.SemaphoreCreateInfo{sType = .SEMAPHORE_CREATE_INFO}
	for &image, i in p.images {
		view_info := vk.ImageViewCreateInfo{
			sType = .IMAGE_VIEW_CREATE_INFO,
			image = images[i],
			viewType = .D2,
			format = p.format,
			subresourceRange = {aspectMask = {.COLOR}, levelCount = 1, layerCount = 1},
		}
		if r := api.CreateImageView(device, &view_info, nil, &image.view); r != .SUCCESS {
			log.errorf("vkCreateImageView failed: %v (index=%d)", r, i)
			return r
		}
		framebuffer_info := vk.FramebufferCreateInfo{
			sType = .FRAMEBUFFER_CREATE_INFO,
			renderPass = p.pass,
			attachmentCount = 1,
			pAttachments = &image.view,
			width = p.extent.width,
			height = p.extent.height,
			layers = 1,
		}
		if r := api.CreateFramebuffer(device, &framebuffer_info, nil, &image.framebuffer); r != .SUCCESS {
			log.errorf("vkCreateFramebuffer failed: %v (index=%d)", r, i)
			return r
		}
		if r := api.CreateSemaphore(device, &sem_info, nil, &image.finished); r != .SUCCESS {
			log.errorf("vkCreateSemaphore(finished) failed: %v (index=%d)", r, i)
			return r
		}
	}
	log.debugf("swapchain images created: count=%d", count)
	return .SUCCESS
}

// Nanoseconds. Longer than a refresh, since FIFO acquire normally waits for one,
// and short enough that a stalled surface does not freeze the caller.
@(private)
ACQUIRE_TIMEOUT :: 100_000_000

// A slow or obscured surface must not hold up input indefinitely. After
// this budget, let swapchain acquisition provide the usual backpressure.
@(private)
PRESENT_BUDGET_NS :: 16_000_000

// Retire this presenter's graphics submission without draining the shared queue.
wait_frame :: proc(p: ^Presenter) -> vk.Result {
	if p == nil || p.h.api == nil || p.active || p.unusable {
		log.debug("present.wait_frame rejected: presenter not ready")
		return .ERROR_INITIALIZATION_FAILED
	}
	res := p.h.api.WaitForFences(p.h.device, 1, &p.submitted, true, max(u64))
	if res != .SUCCESS do log.errorf("vkWaitForFences(submitted) failed: %v", res)
	return res
}

// On success, record inline graphics commands and call end to submit.
begin :: proc(p: ^Presenter) -> (cmd: vk.CommandBuffer, result: vk.Result) {
	wait_frame(p) or_return
	api, device := p.h.api, p.h.device
	// Target at most two outstanding presents. The graphics fence above
	// retires command and stream storage independently of display progress.
	if p.present_id >= 2 {
		status := api.WaitForPresentKHR(device, p.swapchain, p.present_id - 1, PRESENT_BUDGET_NS)
		if status == .TIMEOUT {
			log.debugf("vkWaitForPresentKHR timed out: id=%d", p.present_id - 1)
		} else if status == .ERROR_OUT_OF_DATE_KHR {
			log.debugf("vkWaitForPresentKHR out of date: id=%d", p.present_id - 1)
			p.unusable = true
			return nil, status
		} else if status != .SUCCESS {
			log.errorf("vkWaitForPresentKHR failed: %v (id=%d)", status, p.present_id - 1)
			p.unusable = true
			return nil, status
		}
	}
	if r := api.ResetCommandPool(device, p.pool, {}); r != .SUCCESS {
		log.errorf("vkResetCommandPool failed: %v", r)
		return nil, r
	}
	if p.acquisition_pending {
		if r := api.WaitForFences(device, 1, &p.acquired, true, max(u64)); r != .SUCCESS {
			log.errorf("vkWaitForFences(acquired) failed: %v", r)
			return nil, r
		}
		p.acquisition_pending = false
	}
	if r := api.ResetFences(device, 1, &p.acquired); r != .SUCCESS {
		log.errorf("vkResetFences(acquired) failed: %v", r)
		return nil, r
	}
	// A finite timeout also supports surfaces that cannot guarantee forward progress.
	result = api.AcquireNextImageKHR(device, p.swapchain, ACQUIRE_TIMEOUT, p.available, p.acquired, &p.image_index)
	if result != .SUCCESS && result != .SUBOPTIMAL_KHR {
		p.unusable = result != .TIMEOUT && result != .NOT_READY
		if result == .ERROR_OUT_OF_DATE_KHR {
			log.debugf("vkAcquireNextImageKHR out of date")
		} else if p.unusable {
			log.errorf("vkAcquireNextImageKHR failed: %v", result)
		} else {
			log.debugf("vkAcquireNextImageKHR retryable: %v", result)
		}
		return
	}
	if result == .SUBOPTIMAL_KHR {
		log.debugf("vkAcquireNextImageKHR suboptimal: index=%d", p.image_index)
	}
	p.suboptimal = result == .SUBOPTIMAL_KHR
	p.acquisition_pending = true

	p.unusable = true
	begin_info := vk.CommandBufferBeginInfo{sType = .COMMAND_BUFFER_BEGIN_INFO, flags = {.ONE_TIME_SUBMIT}}
	if r := api.BeginCommandBuffer(p.cmd, &begin_info); r != .SUCCESS {
		log.errorf("vkBeginCommandBuffer failed: %v", r)
		return nil, r
	}
	clear := vk.ClearValue{color = {float32 = {0, 0, 0, 1}}}
	pass_info := vk.RenderPassBeginInfo{
		sType = .RENDER_PASS_BEGIN_INFO,
		renderPass = p.pass,
		framebuffer = p.images[p.image_index].framebuffer,
		renderArea = {extent = p.extent},
		clearValueCount = 1,
		pClearValues = &clear,
	}
	api.CmdBeginRenderPass(p.cmd, &pass_info, .INLINE)
	p.active = true
	p.unusable = false
	return p.cmd, .SUCCESS
}

// SUBOPTIMAL_KHR and ERROR_OUT_OF_DATE_KHR call for a swapchain rebuild.
end :: proc(p: ^Presenter) -> (result: vk.Result) {
	if p == nil || !p.active {
		log.warn("present.end called without active frame")
		return .ERROR_INITIALIZATION_FAILED
	}
	p.active = false
	p.unusable = true
	api, device, queue := p.h.api, p.h.device, p.h.queue
	api.CmdEndRenderPass(p.cmd)
	if r := api.EndCommandBuffer(p.cmd); r != .SUCCESS {
		log.errorf("vkEndCommandBuffer failed: %v", r)
		return r
	}
	if r := api.ResetFences(device, 1, &p.submitted); r != .SUCCESS {
		log.errorf("vkResetFences(submitted) failed: %v", r)
		return r
	}

	// Reacquisition guarantees that presentation has consumed this image's semaphore.
	finished := &p.images[p.image_index].finished
	wait_stage := vk.PipelineStageFlags{.COLOR_ATTACHMENT_OUTPUT}
	submit_info := vk.SubmitInfo{
		sType = .SUBMIT_INFO,
		waitSemaphoreCount = 1,
		pWaitSemaphores = &p.available,
		pWaitDstStageMask = &wait_stage,
		commandBufferCount = 1,
		pCommandBuffers = &p.cmd,
		signalSemaphoreCount = 1,
		pSignalSemaphores = finished,
	}
	present_info := vk.PresentInfoKHR{
		sType = .PRESENT_INFO_KHR,
		waitSemaphoreCount = 1,
		pWaitSemaphores = finished,
		swapchainCount = 1,
		pSwapchains = &p.swapchain,
		pImageIndices = &p.image_index,
	}
	next_id := p.present_id + 1
	id_info := vk.PresentIdKHR{sType = .PRESENT_ID_KHR, swapchainCount = 1, pPresentIds = &next_id}
	if p.h.present_wait do present_info.pNext = &id_info
	if p.h.lock != nil do p.h.lock(p.h.queue_user)
	defer if p.h.unlock != nil do p.h.unlock(p.h.queue_user)
	if r := api.QueueSubmit(queue, 1, &submit_info, p.submitted); r != .SUCCESS {
		log.errorf("vkQueueSubmit failed: %v", r)
		return r
	}
	p.queue_used = true
	result = api.QueuePresentKHR(queue, &present_info)
	p.unusable = result != .SUCCESS && result != .SUBOPTIMAL_KHR
	if result == .SUBOPTIMAL_KHR {
		log.debugf("vkQueuePresentKHR suboptimal: id=%d", next_id)
	} else if result == .ERROR_OUT_OF_DATE_KHR {
		log.debugf("vkQueuePresentKHR out of date: id=%d", next_id)
	} else if p.unusable {
		log.errorf("vkQueuePresentKHR failed: %v", result)
	}
	if p.h.present_wait && !p.unusable do p.present_id = next_id
	if result == .SUCCESS && p.suboptimal do return .SUBOPTIMAL_KHR
	return
}

// Drain the presentation queue before releasing swapchain resources.
destroy :: proc(p: ^Presenter) {
	if p == nil || p.h.api == nil do return
	log.debugf("destroying swapchain: %dx%d images=%d queue_used=%v", p.extent.width, p.extent.height, len(p.images), p.queue_used)
	api, device := p.h.api, p.h.device
	if p.queue_used {
		if p.h.lock != nil do p.h.lock(p.h.queue_user)
		_ = api.QueueWaitIdle(p.h.queue)
		if p.h.unlock != nil do p.h.unlock(p.h.queue_user)
	}
	// A successful acquire can still be pending when a frame is abandoned.
	if p.acquisition_pending do _ = api.WaitForFences(device, 1, &p.acquired, true, max(u64))
	if p.pool != {} do api.DestroyCommandPool(device, p.pool, nil)
	if p.submitted != {} do api.DestroyFence(device, p.submitted, nil)
	if p.acquired != {} do api.DestroyFence(device, p.acquired, nil)
	if p.available != {} do api.DestroySemaphore(device, p.available, nil)
	for image in p.images {
		if image.finished != {} do api.DestroySemaphore(device, image.finished, nil)
		if image.framebuffer != {} do api.DestroyFramebuffer(device, image.framebuffer, nil)
		if image.view != {} do api.DestroyImageView(device, image.view, nil)
	}
	delete(p.images, p.allocator)
	if p.pass != {} do api.DestroyRenderPass(device, p.pass, nil)
	if p.swapchain != {} do api.DestroySwapchainKHR(device, p.swapchain, nil)
	p^ = {}
}
