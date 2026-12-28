package present

import "core:mem"
import "core:testing"
import vk "vendor:vulkan"

// Handles are the step that made them, so they index small tables.
FAKE_HANDLES :: 64

Fake_Fence :: enum {
	Unsignaled,
	Pending,
	Signaled,
}

Fake :: struct {
	step, fail_at, live, queue_waits, lock_depth, want_depth: int,
	present_waits, acquire_calls: int,
	queue_error, destroyed_pending, sync_error, acquire_called: bool,
	present_id_enabled: bool,
	acquire, present, pacing: vk.Result,
	acquire_index: u32,
	acquire_timeout: u64,
	wait_sem: vk.Semaphore,
	submit_sem: vk.Semaphore,
	pending_sem: vk.Semaphore,
	pending_fence: vk.Fence,
	fences: [FAKE_HANDLES]Fake_Fence,
	submission: vk.Fence, // fence of the last submit
	waited: vk.Fence, // fence of the last wait
	image_of: [FAKE_HANDLES]vk.Image, // by view or framebuffer handle
	drawn: vk.Image,
	presented: u32,
	present_id, waited_present_id, present_timeout: u64,
	supported: b32,
	caps: vk.SurfaceCapabilitiesKHR,
	// Counts given by the size query and by the data query.
	format_counts, image_counts: [2]u32,
	// The next data query returns INCOMPLETE once.
	formats_incomplete, images_incomplete: bool,
	swap: vk.SwapchainCreateInfoKHR,
}

// Tests run in parallel, so each thread has its own device state.
@(thread_local)
fake: Fake

fake_new :: proc() -> Fake {
	return {
		want_depth = 1,
		supported = true,
		caps = {
			minImageCount = 2,
			maxImageCount = 2,
			currentExtent = {64, 64},
			minImageExtent = {32, 32},
			maxImageExtent = {256, 256},
			supportedCompositeAlpha = {.PRE_MULTIPLIED},
			supportedUsageFlags = {.COLOR_ATTACHMENT},
		},
		format_counts = {1, 1},
		image_counts = {2, 2},
	}
}

fake_step :: proc "contextless" () -> vk.Result {
	fake.step += 1
	if fake.step == fake.fail_at do return .ERROR_DEVICE_LOST
	return .SUCCESS
}

fake_create :: proc "contextless" (out: ^$T) -> vk.Result {
	result := fake_step()
	if result == .SUCCESS {
		fake.live += 1
		out^ = transmute(T) u64(fake.step)
	}
	return result
}

fake_surface_support :: proc "system" (_: vk.PhysicalDevice, _: u32, _: vk.SurfaceKHR, supported: ^b32) -> vk.Result {
	supported^ = fake.supported
	return fake_step()
}

fake_surface_caps :: proc "system" (_: vk.PhysicalDevice, _: vk.SurfaceKHR, caps: [^]vk.SurfaceCapabilitiesKHR) -> vk.Result {
	caps[0] = fake.caps
	return fake_step()
}

fake_surface_formats :: proc "system" (_: vk.PhysicalDevice, _: vk.SurfaceKHR, count: ^u32, formats: [^]vk.SurfaceFormatKHR) -> vk.Result {
	count^ = fake.format_counts[0 if formats == nil else 1]
	if formats != nil && count^ != 0 do formats[0] = {.UNDEFINED, .SRGB_NONLINEAR}
	if result := fake_step(); result != .SUCCESS do return result
	if formats != nil && fake.formats_incomplete {
		fake.formats_incomplete = false
		return .INCOMPLETE
	}
	return .SUCCESS
}

fake_device :: proc() -> vk.Device_VTable {
	return {
		CreateSwapchainKHR = proc "system" (_: vk.Device, info: ^vk.SwapchainCreateInfoKHR, _: ^vk.AllocationCallbacks, out: ^vk.SwapchainKHR) -> vk.Result {
			fake.swap = info^
			return fake_create(out)
		},
		CreateRenderPass = proc "system" (_: vk.Device, _: ^vk.RenderPassCreateInfo, _: ^vk.AllocationCallbacks, out: [^]vk.RenderPass) -> vk.Result {
			return fake_create(&out[0])
		},
		GetSwapchainImagesKHR = proc "system" (_: vk.Device, _: vk.SwapchainKHR, count: ^u32, out: [^]vk.Image) -> vk.Result {
			count^ = fake.image_counts[0 if out == nil else 1]
			if out != nil {
				for i in 0 ..< count^ {
					out[i] = vk.Image(u64(i) + 1)
				}
			}
			if result := fake_step(); result != .SUCCESS do return result
			if out != nil && fake.images_incomplete {
				fake.images_incomplete = false
				return .INCOMPLETE
			}
			return .SUCCESS
		},
		CreateImageView = proc "system" (_: vk.Device, info: ^vk.ImageViewCreateInfo, _: ^vk.AllocationCallbacks, out: ^vk.ImageView) -> vk.Result {
			result := fake_create(out)
			if result == .SUCCESS do fake.image_of[u64(out^)] = info.image
			return result
		},
		CreateFramebuffer = proc "system" (_: vk.Device, info: ^vk.FramebufferCreateInfo, _: ^vk.AllocationCallbacks, out: ^vk.Framebuffer) -> vk.Result {
			result := fake_create(out)
			if result == .SUCCESS do fake.image_of[u64(out^)] = fake.image_of[u64(info.pAttachments[0])]
			return result
		},
		CreateSemaphore = proc "system" (_: vk.Device, _: ^vk.SemaphoreCreateInfo, _: ^vk.AllocationCallbacks, out: ^vk.Semaphore) -> vk.Result {
			return fake_create(out)
		},
		CreateCommandPool = proc "system" (_: vk.Device, _: ^vk.CommandPoolCreateInfo, _: ^vk.AllocationCallbacks, out: ^vk.CommandPool) -> vk.Result {
			return fake_create(out)
		},
		CreateFence = proc "system" (_: vk.Device, info: ^vk.FenceCreateInfo, _: ^vk.AllocationCallbacks, out: ^vk.Fence) -> vk.Result {
			result := fake_create(out)
			if result == .SUCCESS && .SIGNALED in info.flags do fake.fences[u64(out^)] = .Signaled
			return result
		},
		DestroySwapchainKHR = proc "system" (_: vk.Device, _: vk.SwapchainKHR, _: ^vk.AllocationCallbacks) {
			fake.live -= 1
		},
		DestroyRenderPass = proc "system" (_: vk.Device, _: vk.RenderPass, _: ^vk.AllocationCallbacks) {
			fake.live -= 1
		},
		DestroyImageView = proc "system" (_: vk.Device, _: vk.ImageView, _: ^vk.AllocationCallbacks) {
			fake.live -= 1
		},
		DestroyFramebuffer = proc "system" (_: vk.Device, _: vk.Framebuffer, _: ^vk.AllocationCallbacks) {
			fake.live -= 1
		},
		DestroySemaphore = proc "system" (_: vk.Device, sem: vk.Semaphore, _: ^vk.AllocationCallbacks) {
			if sem == fake.pending_sem do fake.destroyed_pending = true
			fake.live -= 1
		},
		DestroyCommandPool = proc "system" (_: vk.Device, _: vk.CommandPool, _: ^vk.AllocationCallbacks) {
			fake.live -= 1
		},
		DestroyFence = proc "system" (_: vk.Device, fence: vk.Fence, _: ^vk.AllocationCallbacks) {
			if fence == fake.pending_fence do fake.destroyed_pending = true
			fake.live -= 1
		},
		AllocateCommandBuffers = proc "system" (_: vk.Device, _: ^vk.CommandBufferAllocateInfo, out: [^]vk.CommandBuffer) -> vk.Result {
			out[0] = vk.CommandBuffer(rawptr(uintptr(1)))
			return fake_step()
		},
		WaitForFences = proc "system" (_: vk.Device, _: u32, fences: [^]vk.Fence, _: b32, _: u64) -> vk.Result {
			if result := fake_step(); result != .SUCCESS do return result
			fake.waited = fences[0]
			state := &fake.fences[u64(fences[0])]
			// Nothing will signal this fence: a real wait would hang.
			if state^ == .Unsignaled do fake.sync_error = true
			state^ = .Signaled
			if fences[0] == fake.pending_fence {
				fake.pending_sem, fake.pending_fence = {}, {}
			}
			return .SUCCESS
		},
		ResetFences = proc "system" (_: vk.Device, _: u32, fences: [^]vk.Fence) -> vk.Result {
			if result := fake_step(); result != .SUCCESS do return result
			state := &fake.fences[u64(fences[0])]
			if state^ == .Pending do fake.sync_error = true
			state^ = .Unsignaled
			return .SUCCESS
		},
		ResetCommandPool = proc "system" (_: vk.Device, _: vk.CommandPool, _: vk.CommandPoolResetFlags) -> vk.Result {
			// The GPU may still read the command buffer.
			if fake.fences[u64(fake.submission)] == .Pending do fake.sync_error = true
			return fake_step()
		},
		AcquireNextImageKHR = proc "system" (_: vk.Device, _: vk.SwapchainKHR, timeout: u64, sem: vk.Semaphore, fence: vk.Fence, out: ^u32) -> vk.Result {
			fake.acquire_calls += 1
			fake.acquire_timeout = timeout
			out^ = fake.acquire_index
			fake.acquire_called = true
			if fake.fences[u64(fence)] != .Unsignaled do fake.sync_error = true
			if result := fake_step(); result != .SUCCESS do return result
			if fake.acquire == .SUCCESS || fake.acquire == .SUBOPTIMAL_KHR {
				fake.pending_sem, fake.pending_fence = sem, fence
				fake.fences[u64(fence)] = .Pending
			}
			return fake.acquire
		},
		BeginCommandBuffer = proc "system" (_: vk.CommandBuffer, _: ^vk.CommandBufferBeginInfo) -> vk.Result {
			return fake_step()
		},
		CmdBeginRenderPass = proc "system" (_: vk.CommandBuffer, info: ^vk.RenderPassBeginInfo, _: vk.SubpassContents) {
			fake.drawn = fake.image_of[u64(info.framebuffer)]
		},
		CmdEndRenderPass = proc "system" (_: vk.CommandBuffer) {},
		EndCommandBuffer = proc "system" (_: vk.CommandBuffer) -> vk.Result {
			return fake_step()
		},
		QueueSubmit = proc "system" (_: vk.Queue, _: u32, info: [^]vk.SubmitInfo, fence: vk.Fence) -> vk.Result {
			fake.queue_error = fake.queue_error || fake.lock_depth != fake.want_depth
			fake.submit_sem = info[0].pSignalSemaphores[0]
			if info[0].waitSemaphoreCount != 1 || info[0].pWaitSemaphores[0] != fake.pending_sem do fake.sync_error = true
			if fake.fences[u64(fence)] != .Unsignaled do fake.sync_error = true
			if result := fake_step(); result != .SUCCESS do return result
			fake.submission = fence
			fake.fences[u64(fence)] = .Pending
			return .SUCCESS
		},
		QueuePresentKHR = proc "system" (_: vk.Queue, info: ^vk.PresentInfoKHR) -> vk.Result {
			fake.queue_error = fake.queue_error || fake.lock_depth != fake.want_depth
			fake.wait_sem = info.pWaitSemaphores[0]
			fake.presented = info.pImageIndices[0] if info.pImageIndices != nil else max(u32)
			fake.present_id_enabled = info.pNext != nil
			if info.pNext != nil do fake.present_id = (cast(^vk.PresentIdKHR)info.pNext).pPresentIds[0]
			if result := fake_step(); result != .SUCCESS do return result
			return fake.present
		},
		QueueWaitIdle = proc "system" (_: vk.Queue) -> vk.Result {
			fake.queue_error = fake.queue_error || fake.lock_depth != fake.want_depth
			fake.queue_waits += 1
			return .SUCCESS
		},
		WaitForPresentKHR = proc "system" (_: vk.Device, _: vk.SwapchainKHR, id: u64, timeout: u64) -> vk.Result {
			fake.present_waits += 1
			fake.waited_present_id = id
			fake.present_timeout = timeout
			fake.queue_error = fake.queue_error || fake.lock_depth != 0
			return fake.pacing
		},
	}
}

@(test)
present_wait_ids :: proc(t: ^testing.T) {
	api := fake_device()
	h := fake_handles(&api)
	h.present_wait = true
	tracker: mem.Tracking_Allocator
	mem.tracking_allocator_init(&tracker, context.allocator)
	defer mem.tracking_allocator_destroy(&tracker)

	fake = fake_new()
	p: Presenter
	result := init_tracked(&p, h, &tracker)
	defer destroy(&p)
	testing.expect_value(t, result, vk.Result.SUCCESS)
	if result != .SUCCESS do return

	for id in 1 ..= 4 {
		fake.present = .SUBOPTIMAL_KHR if id == 2 else .SUCCESS
		_, result = begin(&p)
		testing.expect_value(t, result, vk.Result.SUCCESS)
		if result != .SUCCESS do return
		testing.expect_value(t, fake.present_waits, max(0, id - 2))
		if id >= 3 {
			testing.expect_value(t, fake.waited_present_id, u64(id - 2))
			testing.expect(t, fake.present_timeout > 0 && fake.present_timeout < max(u64))
			testing.expect_value(t, fake.lock_depth, 0)
		}
		result = end(&p)
		want := vk.Result.SUBOPTIMAL_KHR if id == 2 else vk.Result.SUCCESS
		testing.expect_value(t, result, want)
		testing.expect_value(t, p.present_id, u64(id))
		testing.expect(t, fake.present_id_enabled)
		testing.expect_value(t, fake.present_id, u64(id))
	}
	// A pacing timeout still permits acquisition and submission.
	fake.pacing = .TIMEOUT
	_, result = begin(&p)
	testing.expect_value(t, result, vk.Result.SUCCESS)
	testing.expect_value(t, end(&p), vk.Result.SUCCESS)
	testing.expect_value(t, fake.acquire_calls, 5)
	testing.expect_value(t, p.present_id, u64(5))
	// An error from the pacing wait propagates before swapchain acquisition.
	fake.pacing = .ERROR_OUT_OF_DATE_KHR
	_, result = begin(&p)
	testing.expect_value(t, result, vk.Result.ERROR_OUT_OF_DATE_KHR)
	testing.expect_value(t, fake.acquire_calls, 5)
	testing.expect(t, !fake.queue_error)
}

@(test)
present_wait_opt_in_and_reset :: proc(t: ^testing.T) {
	api := fake_device()
	h := fake_handles(&api)
	tracker: mem.Tracking_Allocator
	mem.tracking_allocator_init(&tracker, context.allocator)
	defer mem.tracking_allocator_destroy(&tracker)

	fake = fake_new()
	p: Presenter
	result := init_tracked(&p, h, &tracker)
	testing.expect_value(t, result, vk.Result.SUCCESS)
	if result != .SUCCESS do return
	_, result = begin(&p)
	testing.expect_value(t, result, vk.Result.SUCCESS)
	result = end(&p)
	testing.expect_value(t, result, vk.Result.SUCCESS)
	testing.expect(t, !fake.present_id_enabled)
	testing.expect_value(t, p.present_id, u64(0))
	destroy(&p)

	// Missing wait dispatch disables both IDs and waits even when requested.
	h.present_wait = true
	api.WaitForPresentKHR = nil
	fake = fake_new()
	result = init_tracked(&p, h, &tracker)
	testing.expect_value(t, result, vk.Result.SUCCESS)
	if result != .SUCCESS do return
	testing.expect(t, !p.h.present_wait)
	_, result = begin(&p)
	testing.expect_value(t, result, vk.Result.SUCCESS)
	result = end(&p)
	testing.expect_value(t, result, vk.Result.SUCCESS)
	testing.expect(t, !fake.present_id_enabled)
	testing.expect_value(t, fake.present_waits, 0)
	destroy(&p)

	// Failed queue present does not commit its ID; fresh presenter starts at zero.
	api = fake_device()
	h.api = &api
	fake = fake_new()
	fake.present = .ERROR_DEVICE_LOST
	result = init_tracked(&p, h, &tracker)
	testing.expect_value(t, result, vk.Result.SUCCESS)
	if result != .SUCCESS do return
	_, result = begin(&p)
	testing.expect_value(t, result, vk.Result.SUCCESS)
	result = end(&p)
	testing.expect_value(t, result, vk.Result.ERROR_DEVICE_LOST)
	testing.expect_value(t, p.present_id, u64(0))
	destroy(&p)

	fake = fake_new()
	result = init_tracked(&p, h, &tracker)
	testing.expect_value(t, result, vk.Result.SUCCESS)
	if result != .SUCCESS do return
	testing.expect_value(t, p.present_id, u64(0))
	destroy(&p)
	testing.expect_value(t, len(tracker.allocation_map), 0)
}

@(private)
fake_memory :: proc "system" (_: vk.PhysicalDevice, props: ^vk.PhysicalDeviceMemoryProperties) {
	props.memoryTypeCount = 3
}

fake_handles :: proc(api: ^vk.Device_VTable) -> Handles {
	return Handles{
		instance = vk.Instance(rawptr(uintptr(1))),
		physical = vk.PhysicalDevice(rawptr(uintptr(1))),
		device = vk.Device(rawptr(uintptr(1))),
		queue = vk.Queue(rawptr(uintptr(1))),
		surface = vk.SurfaceKHR(1),
		api = api,
		resolve = proc "system" (instance: vk.Instance, name: cstring) -> vk.ProcVoidFunction {
			if instance != vk.Instance(rawptr(uintptr(1))) do return nil
			if name == "vkGetPhysicalDeviceSurfaceSupportKHR" do return auto_cast fake_surface_support
			if name == "vkGetPhysicalDeviceSurfaceCapabilitiesKHR" do return auto_cast fake_surface_caps
			if name == "vkGetPhysicalDeviceSurfaceFormatsKHR" do return auto_cast fake_surface_formats
			if name == "vkGetPhysicalDeviceMemoryProperties" do return auto_cast fake_memory
			return nil
		},
		lock = proc(user: rawptr) {
			fake.queue_error = fake.queue_error || user != rawptr(&fake)
			fake.lock_depth += 1
		},
		unlock = proc(user: rawptr) {
			fake.queue_error = fake.queue_error || user != rawptr(&fake)
			fake.lock_depth -= 1
		},
		queue_user = &fake,
	}
}

init_tracked :: proc(p: ^Presenter, h: Handles, tracker: ^mem.Tracking_Allocator) -> vk.Result {
	context.allocator = mem.tracking_allocator(tracker)
	return init(p, h, 64, 64)
}

@(test)
lifecycle_and_failure :: proc(t: ^testing.T) {
	api := fake_device()
	h := fake_handles(&api)
	tracker: mem.Tracking_Allocator
	mem.tracking_allocator_init(&tracker, context.allocator)
	defer mem.tracking_allocator_destroy(&tracker)

	p: Presenter
	testing.expect_value(t, init(&p, {}, 1, 1), vk.Result.ERROR_INITIALIZATION_FAILED)
	testing.expect_value(t, gpu_handles({}).device, vk.Device(nil))
	testing.expect_value(t, gpu_handles(h).memory.memoryTypeCount, u32(3))
	wrong_instance := h
	wrong_instance.instance = vk.Instance(rawptr(uintptr(2)))
	testing.expect_value(t, init(&p, wrong_instance, 1, 1), vk.Result.ERROR_EXTENSION_NOT_PRESENT)
	testing.expect_value(t, gpu_handles(wrong_instance).device, vk.Device(nil))
	testing.expect_value(t, init(&p, h, 0, 1), vk.Result.ERROR_OUT_OF_DATE_KHR)
	_, result := begin(&p)
	testing.expect_value(t, result, vk.Result.ERROR_INITIALIZATION_FAILED)
	testing.expect_value(t, end(&p), vk.Result.ERROR_INITIALIZATION_FAILED)

	{
		context.allocator = mem.tracking_allocator(&tracker)
		fake = fake_new()
		fake.caps.currentExtent = {max(u32), max(u32)}
		result = init(&p, h, 10, 512)
	}
	defer destroy(&p)
	testing.expect_value(t, result, vk.Result.SUCCESS)
	if result != .SUCCESS do return
	testing.expect_value(t, p.extent, vk.Extent2D{32, 256})
	testing.expect_value(t, p.format, vk.Format.B8G8R8A8_SRGB)
	testing.expect_value(t, fake.swap.imageExtent, vk.Extent2D{32, 256})
	testing.expect_value(t, fake.swap.compositeAlpha, vk.CompositeAlphaFlagsKHR{.PRE_MULTIPLIED})
	testing.expect_value(t, init(&p, h, 1, 1), vk.Result.ERROR_INITIALIZATION_FAILED)

	fake.acquire = .TIMEOUT
	_, result = begin(&p)
	testing.expect_value(t, result, vk.Result.TIMEOUT)
	// Above one 30 Hz refresh, below a visible freeze.
	testing.expect(t, fake.acquire_timeout > 33_333_334 && fake.acquire_timeout <= 100_000_000)

	fake.acquire = .SUBOPTIMAL_KHR
	cmd: vk.CommandBuffer
	cmd, result = begin(&p)
	testing.expect(t, cmd != nil)
	testing.expect_value(t, result, vk.Result.SUCCESS)
	_, result = begin(&p)
	testing.expect_value(t, result, vk.Result.ERROR_INITIALIZATION_FAILED)
	testing.expect_value(t, end(&p), vk.Result.SUBOPTIMAL_KHR)
	first_sem := fake.wait_sem
	testing.expect_value(t, fake.submit_sem, first_sem)
	testing.expect_value(t, fake.drawn, vk.Image(1))
	testing.expect_value(t, fake.presented, u32(0))

	// Suboptimal from present alone keeps the presenter usable.
	fake.acquire = .SUCCESS
	fake.present = .SUBOPTIMAL_KHR
	_, result = begin(&p)
	testing.expect_value(t, result, vk.Result.SUCCESS)
	testing.expect_value(t, end(&p), vk.Result.SUBOPTIMAL_KHR)
	// A good frame does not repeat the earlier suboptimal result.
	fake.present = .SUCCESS
	_, result = begin(&p)
	testing.expect_value(t, result, vk.Result.SUCCESS)
	testing.expect_value(t, end(&p), vk.Result.SUCCESS)

	fake.acquire_index = 1
	fake.present = .ERROR_OUT_OF_DATE_KHR
	_, result = begin(&p)
	testing.expect_value(t, result, vk.Result.SUCCESS)
	testing.expect_value(t, end(&p), vk.Result.ERROR_OUT_OF_DATE_KHR)
	testing.expect(t, fake.wait_sem != first_sem)
	testing.expect_value(t, fake.submit_sem, fake.wait_sem)
	testing.expect_value(t, fake.drawn, vk.Image(2))
	testing.expect_value(t, fake.presented, u32(1))
	_, result = begin(&p)
	testing.expect_value(t, result, vk.Result.ERROR_INITIALIZATION_FAILED)

	destroy(&p)
	testing.expect_value(t, fake.queue_waits, 1)
	testing.expect_value(t, fake.lock_depth, 0)
	testing.expect(t, !fake.queue_error)
	testing.expect(t, !fake.sync_error)
	testing.expect(t, !fake.destroyed_pending)
	testing.expect_value(t, fake.live, 0)
	testing.expect_value(t, len(tracker.allocation_map), 0)

	// Fail each fallible Vulkan operation used to initialize and present the first frame.
	step_count := 0
	for fail_at := 0; fail_at <= step_count; fail_at += 1 {
		fake = fake_new()
		fake.fail_at = fail_at
		result = init_tracked(&p, h, &tracker)
		if result == .SUCCESS {
			_, result = begin(&p)
		}
		if result == .SUCCESS {
			result = end(&p)
		}
		steps := fake.step
		// A frame that failed at acquire or later leaves the presenter unusable.
		if result != .SUCCESS && fake.acquire_called {
			_, again := begin(&p)
			testing.expect_value(t, again, vk.Result.ERROR_INITIALIZATION_FAILED)
			testing.expect_value(t, fake.step, steps)
		}
		destroy(&p)
		testing.expect_value(t, fake.live, 0)
		testing.expect_value(t, fake.lock_depth, 0)
		testing.expect(t, !fake.queue_error)
		testing.expect(t, !fake.sync_error)
		testing.expect(t, !fake.destroyed_pending)
		testing.expect_value(t, len(tracker.allocation_map), 0)
		if fail_at == 0 {
			testing.expect_value(t, result, vk.Result.SUCCESS)
			step_count = steps
		} else {
			testing.expect_value(t, result, vk.Result.ERROR_DEVICE_LOST)
		}
	}
}

// Fails the allocation that brings left to zero.
Fail_Allocator :: struct {
	backing: mem.Allocator,
	left: int,
}

fail_allocator_proc :: proc(
	data: rawptr,
	mode: mem.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> ([]byte, mem.Allocator_Error) {
	f := cast(^Fail_Allocator)data
	if mode == .Alloc || mode == .Alloc_Non_Zeroed {
		f.left -= 1
		if f.left == 0 do return nil, .Out_Of_Memory
	}
	return f.backing.procedure(f.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

@(test)
init_out_of_memory :: proc(t: ^testing.T) {
	api := fake_device()
	h := fake_handles(&api)
	tracker: mem.Tracking_Allocator
	mem.tracking_allocator_init(&tracker, context.allocator)
	defer mem.tracking_allocator_destroy(&tracker)

	// Surface formats, swapchain images and presenter images; a fourth is never made.
	for n in 1 ..= 4 {
		fake = fake_new()
		failing := Fail_Allocator{mem.tracking_allocator(&tracker), n}
		p: Presenter
		result: vk.Result
		{
			context.allocator = {fail_allocator_proc, &failing}
			result = init(&p, h, 64, 64)
		}
		want := vk.Result.ERROR_OUT_OF_HOST_MEMORY if n <= 3 else vk.Result.SUCCESS
		testing.expectf(t, result == want, "allocation %d: got %v, want %v", n, result, want)
		if n <= 3 {
			// init rolled back by itself.
			testing.expect_value(t, fake.live, 0)
			testing.expect(t, p.h.api == nil)
			testing.expect_value(t, len(tracker.allocation_map), 0)
		}
		destroy(&p)
		testing.expect_value(t, fake.live, 0)
		testing.expect_value(t, len(tracker.allocation_map), 0)
	}
}

@(test)
init_refusals :: proc(t: ^testing.T) {
	api := fake_device()
	h := fake_handles(&api)
	tracker: mem.Tracking_Allocator
	mem.tracking_allocator_init(&tracker, context.allocator)
	defer mem.tracking_allocator_destroy(&tracker)

	cases := [?]struct {change: proc(), want: vk.Result, steps: int}{
		{change = proc() { fake.supported = false }, want = .ERROR_INITIALIZATION_FAILED, steps = 1},
		{change = proc() { fake.caps.supportedUsageFlags = {} }, want = .ERROR_FORMAT_NOT_SUPPORTED, steps = 2},
		{change = proc() { fake.caps.currentExtent = {0, 64} }, want = .ERROR_OUT_OF_DATE_KHR, steps = 2},
		{change = proc() { fake.caps.currentExtent = {64, 0} }, want = .ERROR_OUT_OF_DATE_KHR, steps = 2},
		{change = proc() { fake.format_counts = {0, 0} }, want = .ERROR_FORMAT_NOT_SUPPORTED, steps = 3},
		{change = proc() { fake.format_counts = {1, 0} }, want = .ERROR_FORMAT_NOT_SUPPORTED, steps = 4},
		{change = proc() { fake.caps.supportedCompositeAlpha = {} }, want = .ERROR_INITIALIZATION_FAILED, steps = 4},
		{change = proc() { fake.image_counts = {0, 0} }, want = .ERROR_INITIALIZATION_FAILED, steps = 7},
		{change = proc() { fake.image_counts = {2, 0} }, want = .ERROR_INITIALIZATION_FAILED, steps = 8},
	}
	for c, i in cases {
		fake = fake_new()
		c.change()
		p: Presenter
		defer destroy(&p)
		result := init_tracked(&p, h, &tracker)
		testing.expectf(t, result == c.want, "case %d: got %v, want %v", i, result, c.want)
		testing.expectf(t, fake.step == c.steps, "case %d: got %d steps, want %d", i, fake.step, c.steps)
		testing.expect_value(t, fake.live, 0)
		testing.expect_value(t, len(tracker.allocation_map), 0)
	}

	no_lock := h
	no_lock.lock = nil
	no_unlock := h
	no_unlock.unlock = nil
	for bad in ([?]Handles{no_lock, no_unlock}) {
		fake = fake_new()
		p: Presenter
		result := init_tracked(&p, bad, &tracker)
		testing.expect_value(t, result, vk.Result.ERROR_INITIALIZATION_FAILED)
		testing.expect_value(t, fake.step, 0)
		destroy(&p)
	}
}

@(test)
incomplete_retry :: proc(t: ^testing.T) {
	api := fake_device()
	h := fake_handles(&api)
	tracker: mem.Tracking_Allocator
	mem.tracking_allocator_init(&tracker, context.allocator)
	defer mem.tracking_allocator_destroy(&tracker)

	// Each INCOMPLETE answer costs one extra size query and one extra data query.
	cases := [?]struct {formats, images: bool, extra: int}{{false, false, 0}, {true, false, 2}, {false, true, 2}}
	base: int
	for c, i in cases {
		fake = fake_new()
		fake.formats_incomplete = c.formats
		fake.images_incomplete = c.images
		p: Presenter
		result := init_tracked(&p, h, &tracker)
		testing.expectf(t, result == .SUCCESS, "case %d: got %v", i, result)
		if i == 0 do base = fake.step
		testing.expectf(t, fake.step == base + c.extra, "case %d: got %d steps, want %d", i, fake.step, base + c.extra)
		destroy(&p)
		testing.expect_value(t, fake.live, 0)
		testing.expect_value(t, len(tracker.allocation_map), 0)
	}
}

@(test)
abandoned_frame :: proc(t: ^testing.T) {
	api := fake_device()
	h := fake_handles(&api)
	tracker: mem.Tracking_Allocator
	mem.tracking_allocator_init(&tracker, context.allocator)
	defer mem.tracking_allocator_destroy(&tracker)

	fake = fake_new()
	p: Presenter
	result := init_tracked(&p, h, &tracker)
	testing.expect_value(t, result, vk.Result.SUCCESS)
	if result != .SUCCESS do return
	_, result = begin(&p)
	testing.expect_value(t, result, vk.Result.SUCCESS)
	// The acquire is still pending: the fake must have recorded its fence.
	testing.expect(t, fake.pending_fence != {})
	acquired := fake.pending_fence

	destroy(&p)
	// Destroy waits for the pending acquire before it destroys the fence and semaphore.
	testing.expect_value(t, fake.waited, acquired)
	testing.expect(t, !fake.destroyed_pending)
	testing.expect(t, fake.pending_fence == {})
	testing.expect_value(t, fake.queue_waits, 0)
	testing.expect_value(t, fake.live, 0)
	testing.expect_value(t, len(tracker.allocation_map), 0)
}

@(test)
no_queue_callbacks :: proc(t: ^testing.T) {
	api := fake_device()
	h := fake_handles(&api)
	h.lock = nil
	h.unlock = nil
	tracker: mem.Tracking_Allocator
	mem.tracking_allocator_init(&tracker, context.allocator)
	defer mem.tracking_allocator_destroy(&tracker)

	fake = fake_new()
	fake.want_depth = 0
	p: Presenter
	result := init_tracked(&p, h, &tracker)
	testing.expect_value(t, result, vk.Result.SUCCESS)
	if result != .SUCCESS do return
	_, result = begin(&p)
	testing.expect_value(t, result, vk.Result.SUCCESS)
	testing.expect_value(t, end(&p), vk.Result.SUCCESS)
	destroy(&p)
	testing.expect_value(t, fake.queue_waits, 1)
	testing.expect(t, !fake.queue_error)
	testing.expect_value(t, fake.lock_depth, 0)
	testing.expect_value(t, fake.live, 0)
	testing.expect_value(t, len(tracker.allocation_map), 0)
}

@(test)
swapchain_image_count :: proc(t: ^testing.T) {
	api := fake_device()
	h := fake_handles(&api)
	tracker: mem.Tracking_Allocator
	mem.tracking_allocator_init(&tracker, context.allocator)
	defer mem.tracking_allocator_destroy(&tracker)

	// A maxImageCount of 0 means the surface has no upper limit.
	cases := [?]struct {limit, want: u32}{{2, 2}, {0, 3}, {3, 3}}
	for c, i in cases {
		fake = fake_new()
		fake.caps.maxImageCount = c.limit
		p: Presenter
		result := init_tracked(&p, h, &tracker)
		testing.expectf(t, result == .SUCCESS, "case %d: got %v", i, result)
		testing.expectf(t, fake.swap.minImageCount == c.want, "case %d: got %d images, want %d", i, fake.swap.minImageCount, c.want)
		destroy(&p)
		testing.expect_value(t, fake.live, 0)
	}
}

@(test)
surface_formats :: proc(t: ^testing.T) {
	formats := [?]vk.SurfaceFormatKHR{
		{.A2B10G10R10_UNORM_PACK32, .HDR10_ST2084_EXT},
		{.B8G8R8A8_UNORM, .SRGB_NONLINEAR},
		{.R8G8B8A8_SRGB, .SRGB_NONLINEAR},
	}
	testing.expect_value(t, select_format(formats[:]), formats[2])
	testing.expect_value(t, select_format(formats[:2]), formats[1])
	testing.expect_value(t, select_format(formats[:1]), formats[0])
	// Another colour space never wins, and BGRA goes before RGBA of the same encoding.
	spaces := [?]vk.SurfaceFormatKHR{
		{.B8G8R8A8_SRGB, .DISPLAY_P3_NONLINEAR_EXT},
		{.R8G8B8A8_SRGB, .SRGB_NONLINEAR},
		{.B8G8R8A8_SRGB, .SRGB_NONLINEAR},
	}
	testing.expect_value(t, select_format(spaces[:]), spaces[2])
	testing.expect_value(t, select_format(spaces[:2]), spaces[1])
}

@(test)
surface_extent_rules :: proc(t: ^testing.T) {
	caps := vk.SurfaceCapabilitiesKHR{
		currentExtent  = {640, 480},
		minImageExtent = {100, 100},
		maxImageExtent = {1000, 800},
	}
	// Defined surface size wins over the request.
	testing.expect_value(t, surface_extent(caps, 1, 1), vk.Extent2D{640, 480})
	caps.currentExtent = {max(u32), max(u32)}
	testing.expect_value(t, surface_extent(caps, 50, 2000), vk.Extent2D{100, 800}) // below min, above max
	testing.expect_value(t, surface_extent(caps, 500, 300), vk.Extent2D{500, 300}) // inside
	testing.expect_value(t, surface_extent(caps, 1000, 800), vk.Extent2D{1000, 800}) // on the limits
}
