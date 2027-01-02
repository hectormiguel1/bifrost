#+test
package present

import "core:log"
import "core:mem"
import "core:testing"
import vk "vendor:vulkan"

ACB :: ^vk.AllocationCallbacks
Fake_Fence :: enum { Unsignaled, Pending, Signaled }

Fake :: struct {
	step, fail_at, live, queue_waits, lock_depth, want_depth, present_waits, acquire_calls: int,
	queue_error, destroyed_pending, sync_error, acquire_called, present_id_enabled, supported: bool,
	acquire, present, pacing:                                                                  vk.Result,
	acquire_index, presented:                                                                  u32,
	acquire_timeout, present_id, waited_present_id, present_timeout:                           u64,
	wait_sem, submit_sem, pending_sem:                                                         vk.Semaphore,
	pending_fence, submission:                                                                 vk.Fence,
	fences:                                                                                    [64]Fake_Fence,
	caps:                                                                                      vk.SurfaceCapabilitiesKHR,
	format_counts, image_counts:                                                               [2]u32,
	formats_incomplete, images_incomplete:                                                     bool,
	swap:                                                                                      vk.SwapchainCreateInfoKHR,
}

@(thread_local) fake: Fake
@(thread_local) fake_api: vk.Device_VTable

fake_new :: proc(fail_at := 0, want_depth := 1) -> Fake {
	return {
		fail_at = fail_at, want_depth = want_depth, supported = true, format_counts = {1, 1}, image_counts = {2, 2}, caps = {
			minImageCount = 2, maxImageCount = 2, currentExtent = {64, 64}, minImageExtent = {32, 32},
			maxImageExtent = {256, 256}, supportedCompositeAlpha = {.PRE_MULTIPLIED}, supportedUsageFlags = {.COLOR_ATTACHMENT},
		},
	}
}

fake_step :: proc "contextless" () -> vk.Result {
	fake.step += 1
	return .ERROR_DEVICE_LOST if fake.step == fake.fail_at else .SUCCESS
}

fake_create :: proc "contextless" (o: ^$T) -> vk.Result {
	res := fake_step()
	if res == .SUCCESS {
		fake.live += 1
		o^ = transmute(T)u64(fake.step)
	}
	return res
}

fake_drop :: proc "contextless" () { fake.live -= 1 }

fake_make :: proc "system" (_: vk.Device, _: rawptr, _: ACB, o: rawptr) -> vk.Result {
	return fake_create(cast(^u64)o)
}

fake_surface_support :: proc "system" (_: vk.PhysicalDevice, _: u32, _: vk.SurfaceKHR, ok: ^b32) -> vk.Result {
	ok^ = b32(fake.supported)
	return fake_step()
}

fake_surface_caps :: proc "system" (
	_: vk.PhysicalDevice, _: vk.SurfaceKHR, caps: [^]vk.SurfaceCapabilitiesKHR,
) -> vk.Result {
	caps[0] = fake.caps
	return fake_step()
}

fake_surface_formats :: proc "system" (
	_: vk.PhysicalDevice, _: vk.SurfaceKHR, n: ^u32, f: [^]vk.SurfaceFormatKHR,
) -> vk.Result {
	n^ = fake.format_counts[0 if f == nil else 1]
	if f != nil && n^ != 0 do f[0] = {.UNDEFINED, .SRGB_NONLINEAR}
	fake_step() or_return
	if f == nil || !fake.formats_incomplete do return .SUCCESS
	fake.formats_incomplete = false
	return .INCOMPLETE
}

fake_memory :: proc "system" (_: vk.PhysicalDevice, props: ^vk.PhysicalDeviceMemoryProperties) {
	props.memoryTypeCount = 3
}

fake_device :: proc() -> vk.Device_VTable {
	return {
		CreateSwapchainKHR = proc "system" (
			d: vk.Device, i: ^vk.SwapchainCreateInfoKHR, _: ACB, o: ^vk.SwapchainKHR,
		) -> vk.Result {
			fake.swap = i^
			return fake_create(o)
		},
		CreateRenderPass = proc "system" (
			d: vk.Device, _: ^vk.RenderPassCreateInfo, _: ACB, o: [^]vk.RenderPass,
		) -> vk.Result { return fake_create(&o[0]) },
		CreateImageView = auto_cast fake_make,
		CreateFramebuffer = auto_cast fake_make,
		CreateSemaphore = auto_cast fake_make,
		CreateCommandPool = auto_cast fake_make,
		CreateFence = proc "system" (d: vk.Device, i: ^vk.FenceCreateInfo, _: ACB, o: ^vk.Fence) -> vk.Result {
			res := fake_create(o)
			if res == .SUCCESS && .SIGNALED in i.flags do fake.fences[u64(o^)] = .Signaled
			return res
		},
		GetSwapchainImagesKHR = proc "system" (d: vk.Device, _: vk.SwapchainKHR, n: ^u32, o: [^]vk.Image) -> vk.Result {
			n^ = fake.image_counts[0 if o == nil else 1]
			if o != nil do for i in 0 ..< n^ do o[i] = vk.Image(u64(i) + 1)
			fake_step() or_return
			if o == nil || !fake.images_incomplete do return .SUCCESS
			fake.images_incomplete = false
			return .INCOMPLETE
		},
		DestroySwapchainKHR = proc "system" (d: vk.Device, _: vk.SwapchainKHR, _: ACB) { fake_drop() },
		DestroyRenderPass = proc "system" (d: vk.Device, _: vk.RenderPass, _: ACB) { fake_drop() },
		DestroyImageView = proc "system" (d: vk.Device, _: vk.ImageView, _: ACB) { fake_drop() },
		DestroyFramebuffer = proc "system" (d: vk.Device, _: vk.Framebuffer, _: ACB) { fake_drop() },
		DestroyCommandPool = proc "system" (d: vk.Device, _: vk.CommandPool, _: ACB) { fake_drop() },
		DestroySemaphore = proc "system" (d: vk.Device, s: vk.Semaphore, _: ACB) {
			fake.destroyed_pending ||= s == fake.pending_sem
			fake_drop()
		},
		DestroyFence = proc "system" (d: vk.Device, f: vk.Fence, _: ACB) {
			fake.destroyed_pending ||= f == fake.pending_fence
			fake_drop()
		},
		AllocateCommandBuffers = proc "system" (
			d: vk.Device, _: ^vk.CommandBufferAllocateInfo, o: [^]vk.CommandBuffer,
		) -> vk.Result {
			o[0] = vk.CommandBuffer(rawptr(uintptr(1)))
			return fake_step()
		},
		WaitForFences = proc "system" (d: vk.Device, _: u32, f: [^]vk.Fence, _: b32, _: u64) -> vk.Result {
			fake_step() or_return
			st := &fake.fences[u64(f[0])]
			fake.sync_error ||= st^ == .Unsignaled
			st^ = .Signaled
			if f[0] == fake.pending_fence do fake.pending_sem, fake.pending_fence = {}, {}
			return .SUCCESS
		},
		ResetFences = proc "system" (d: vk.Device, _: u32, f: [^]vk.Fence) -> vk.Result {
			fake_step() or_return
			st := &fake.fences[u64(f[0])]
			fake.sync_error ||= st^ == .Pending
			st^ = .Unsignaled
			return .SUCCESS
		},
		ResetCommandPool = proc "system" (d: vk.Device, _: vk.CommandPool, _: vk.CommandPoolResetFlags) -> vk.Result {
			fake.sync_error ||= fake.fences[u64(fake.submission)] == .Pending
			return fake_step()
		},
		AcquireNextImageKHR = proc "system" (
			d: vk.Device, _: vk.SwapchainKHR, t: u64, s: vk.Semaphore, f: vk.Fence, o: ^u32,
		) -> vk.Result {
			fake.acquire_calls += 1
			fake.acquire_timeout, fake.acquire_called = t, true
			o^ = fake.acquire_index
			fake.sync_error ||= fake.fences[u64(f)] != .Unsignaled
			fake_step() or_return
			if fake.acquire == .SUCCESS || fake.acquire == .SUBOPTIMAL_KHR {
				fake.pending_sem, fake.pending_fence, fake.fences[u64(f)] = s, f, .Pending
			}
			return fake.acquire
		},
		BeginCommandBuffer = proc "system" (
			c: vk.CommandBuffer, _: ^vk.CommandBufferBeginInfo,
		) -> vk.Result { return fake_step() },
		CmdBeginRenderPass = proc "system" (c: vk.CommandBuffer, _: ^vk.RenderPassBeginInfo, _: vk.SubpassContents) {},
		CmdEndRenderPass = proc "system" (c: vk.CommandBuffer) {},
		EndCommandBuffer = proc "system" (c: vk.CommandBuffer) -> vk.Result { return fake_step() },
		QueueSubmit = proc "system" (q: vk.Queue, _: u32, i: [^]vk.SubmitInfo, f: vk.Fence) -> vk.Result {
			fake.queue_error ||= fake.lock_depth != fake.want_depth
			fake.submit_sem = i[0].pSignalSemaphores[0]
			if i[0].waitSemaphoreCount != 1 || i[0].pWaitSemaphores[0] != fake.pending_sem do fake.sync_error = true
			fake.sync_error ||= fake.fences[u64(f)] != .Unsignaled
			fake_step() or_return
			fake.submission = f
			fake.fences[u64(f)] = .Pending
			return .SUCCESS
		},
		QueuePresentKHR = proc "system" (q: vk.Queue, i: ^vk.PresentInfoKHR) -> vk.Result {
			fake.queue_error ||= fake.lock_depth != fake.want_depth
			fake.wait_sem = i.pWaitSemaphores[0]
			fake.presented = i.pImageIndices[0]
			fake.present_id_enabled = i.pNext != nil
			if i.pNext != nil do fake.present_id = (cast(^vk.PresentIdKHR)i.pNext).pPresentIds[0]
			fake_step() or_return
			return fake.present
		},
		QueueWaitIdle = proc "system" (q: vk.Queue) -> vk.Result {
			fake.queue_error ||= fake.lock_depth != fake.want_depth
			fake.queue_waits += 1
			return .SUCCESS
		},
		WaitForPresentKHR = proc "system" (d: vk.Device, _: vk.SwapchainKHR, id, t: u64) -> vk.Result {
			fake.present_waits += 1
			fake.waited_present_id, fake.present_timeout = id, t
			fake.queue_error ||= fake.lock_depth != 0
			return fake.pacing
		},
	}
}

queue_gate :: proc(u: rawptr, d: int) {
	fake.queue_error ||= u != rawptr(&fake)
	fake.lock_depth += d
}

fake_handles :: proc() -> Handles {
	fake_api = fake_device()
	return {
		instance = vk.Instance(rawptr(uintptr(1))), physical = vk.PhysicalDevice(rawptr(uintptr(1))),
		device = vk.Device(rawptr(uintptr(1))), queue = vk.Queue(rawptr(uintptr(1))),
		surface = vk.SurfaceKHR(1), api = &fake_api, queue_user = &fake,
		resolve = proc "system" (inst: vk.Instance, name: cstring) -> vk.ProcVoidFunction {
			if inst != vk.Instance(rawptr(uintptr(1))) do return nil
			switch name {
			case "vkGetPhysicalDeviceSurfaceSupportKHR":      return auto_cast fake_surface_support
			case "vkGetPhysicalDeviceSurfaceCapabilitiesKHR": return auto_cast fake_surface_caps
			case "vkGetPhysicalDeviceSurfaceFormatsKHR":      return auto_cast fake_surface_formats
			case "vkGetPhysicalDeviceMemoryProperties":       return auto_cast fake_memory
			}
			return nil
		},
		lock   = proc(u: rawptr) { queue_gate(u, 1) },
		unlock = proc(u: rawptr) { queue_gate(u, -1) },
	}
}

begin_result :: proc(p: ^Presenter) -> (r: vk.Result) {
	_, r = begin(p)
	return
}

init_tracked :: proc(p: ^Presenter, h: Handles, tr: ^mem.Tracking_Allocator, w := u32(64), ht := u32(64)) -> vk.Result {
	context.allocator = mem.tracking_allocator(tr)
	return init(p, h, w, ht)
}

present_done :: proc(t: ^testing.T, p: ^Presenter, tr: ^mem.Tracking_Allocator, loc := #caller_location) {
	destroy(p)
	ok := fake.live == 0 && fake.lock_depth == 0 && !fake.queue_error && !fake.sync_error &&
		!fake.destroyed_pending && len(tr.allocation_map) == 0
	testing.expect(t, ok, loc = loc)
}

@(test)
present_wait_and_formats :: proc(t: ^testing.T) {
	prev_log := context.logger; context.logger = log.nil_logger(); defer context.logger = prev_log
	tr: mem.Tracking_Allocator
	mem.tracking_allocator_init(&tr, context.allocator)
	defer mem.tracking_allocator_destroy(&tr)
	h := fake_handles()
	h.present_wait = true
	fake = fake_new()
	p: Presenter
	if !testing.expect_value(t, init_tracked(&p, h, &tr), vk.Result.SUCCESS) do return
	for id in 1 ..= 4 {
		fake.present = .SUBOPTIMAL_KHR if id == 2 else .SUCCESS
		if !testing.expect_value(t, begin_result(&p), vk.Result.SUCCESS) do break
		testing.expect_value(t, fake.present_waits, max(0, id - 2))
		if id >= 3 do testing.expect(t, fake.waited_present_id == u64(id - 2) && fake.present_timeout > 0 &&
			fake.present_timeout < max(u64) && fake.lock_depth == 0)
		want := vk.Result.SUBOPTIMAL_KHR if id == 2 else vk.Result.SUCCESS
		testing.expect(t, end(&p) == want && p.present_id == u64(id) && fake.present_id_enabled && fake.present_id == u64(id))
	}
	fake.pacing = .TIMEOUT
	testing.expect(t, begin_result(&p) == .SUCCESS && end(&p) == .SUCCESS && fake.acquire_calls == 5 && p.present_id == 5)
	fake.pacing = .ERROR_OUT_OF_DATE_KHR
	testing.expect(t, begin_result(&p) == .ERROR_OUT_OF_DATE_KHR && fake.acquire_calls == 5 && !fake.queue_error)
	present_done(t, &p, &tr)
	for c, i in ([?]struct { opt_in, nil_wait, want_wait: bool, present: vk.Result }{
		{false, false, false, .SUCCESS}, {true, true, false, .SUCCESS}, {true, false, true, .ERROR_DEVICE_LOST},
	}) {
		h = fake_handles()
		h.present_wait = c.opt_in
		if c.nil_wait do fake_api.WaitForPresentKHR = nil
		fake = fake_new()
		fake.present = c.present
		if !testing.expect_value(t, init_tracked(&p, h, &tr), vk.Result.SUCCESS) do return
		br, er := begin_result(&p), end(&p)
		testing.expectf(t, br == .SUCCESS && er == c.present && p.h.present_wait == c.want_wait && p.present_id == 0,
			"case %d: br=%v er=%v wait=%v id=%d", i, br, er, p.h.present_wait, p.present_id)
		testing.expect(t, c.want_wait || (!fake.present_id_enabled && fake.present_waits == 0))
		present_done(t, &p, &tr)
	}
	formats := [?]vk.SurfaceFormatKHR{
		{.A2B10G10R10_UNORM_PACK32, .HDR10_ST2084_EXT}, {.B8G8R8A8_UNORM, .SRGB_NONLINEAR},
		{.R8G8B8A8_SRGB, .SRGB_NONLINEAR},
	}
	spaces := [?]vk.SurfaceFormatKHR{
		{.B8G8R8A8_SRGB, .DISPLAY_P3_NONLINEAR_EXT}, {.R8G8B8A8_SRGB, .SRGB_NONLINEAR},
		{.B8G8R8A8_SRGB, .SRGB_NONLINEAR},
	}
	undef := [?]vk.SurfaceFormatKHR{{.UNDEFINED, .SRGB_NONLINEAR}}
	for c in ([?]struct { list: []vk.SurfaceFormatKHR, want: vk.SurfaceFormatKHR }{
		{formats[:], formats[2]}, {formats[:2], formats[1]}, {formats[:1], formats[0]},
		{spaces[:], spaces[2]}, {spaces[:2], spaces[1]},
		{undef[:], {.B8G8R8A8_SRGB, .SRGB_NONLINEAR}},
	}) {
		testing.expect_value(t, select_format(c.list), c.want)
	}
	caps := vk.SurfaceCapabilitiesKHR{
		currentExtent = {640, 480}, minImageExtent = {100, 100}, maxImageExtent = {1000, 800},
	}
	undef_caps := caps
	undef_caps.currentExtent = {max(u32), max(u32)}
	for c in ([?]struct { caps: vk.SurfaceCapabilitiesKHR, w, h: u32, want: vk.Extent2D }{
		{caps, 1, 1, {640, 480}}, {undef_caps, 50, 2000, {100, 800}},
		{undef_caps, 500, 300, {500, 300}}, {undef_caps, 1000, 800, {1000, 800}},
	}) {
		testing.expect_value(t, surface_extent(c.caps, c.w, c.h), c.want)
	}
}
Fail_Allocator :: struct { backing: mem.Allocator, left: int }
fail_allocator_proc :: proc(
	data: rawptr, mode: mem.Allocator_Mode, size, align: int, old: rawptr, old_size: int, loc := #caller_location,
) -> ([]byte, mem.Allocator_Error) {
	f := cast(^Fail_Allocator)data
	if mode == .Alloc || mode == .Alloc_Non_Zeroed {
		f.left -= 1
		if f.left == 0 do return nil, .Out_Of_Memory
	}
	return f.backing.procedure(f.backing.data, mode, size, align, old, old_size, loc)
}
@(test)
lifecycle_init_and_destroy :: proc(t: ^testing.T) {
	prev_log := context.logger; context.logger = log.nil_logger(); defer context.logger = prev_log
	h := fake_handles()
	tr: mem.Tracking_Allocator
	mem.tracking_allocator_init(&tr, context.allocator)
	defer mem.tracking_allocator_destroy(&tr)
	wrong := h
	wrong.instance = vk.Instance(rawptr(uintptr(2)))
	p: Presenter
	testing.expect(t, gpu_handles({}).device == nil && gpu_handles(wrong).device == nil)
	testing.expect(t, gpu_handles(h).memory.memoryTypeCount == 3 && init(&p, {}, 1, 1) == .ERROR_INITIALIZATION_FAILED)
	testing.expect(t, init(&p, wrong, 1, 1) == .ERROR_EXTENSION_NOT_PRESENT && init(&p, h, 0, 1) == .ERROR_OUT_OF_DATE_KHR)
	testing.expect(t, begin_result(&p) == .ERROR_INITIALIZATION_FAILED && end(&p) == .ERROR_INITIALIZATION_FAILED)
	fake = fake_new()
	fake.caps.currentExtent = {max(u32), max(u32)}
	if !testing.expect_value(t, init_tracked(&p, h, &tr, 10, 512), vk.Result.SUCCESS) do return
	testing.expect(t, p.extent == {32, 256} && p.format == .B8G8R8A8_SRGB && fake.swap.imageExtent == {32, 256})
	testing.expect_value(t, init(&p, h, 1, 1), vk.Result.ERROR_INITIALIZATION_FAILED)
	fake.acquire = .TIMEOUT
	testing.expect(t, begin_result(&p) == .TIMEOUT && fake.acquire_timeout > 33_333_334)
	fake.acquire = .SUBOPTIMAL_KHR
	cmd, bres := begin(&p)
	testing.expect(t, cmd != nil && bres == .SUCCESS && begin_result(&p) == .ERROR_INITIALIZATION_FAILED)
	testing.expect(t, end(&p) == .SUBOPTIMAL_KHR && fake.submit_sem == fake.wait_sem)
	first_sem := fake.wait_sem
	fake.acquire, fake.present = .SUCCESS, .SUBOPTIMAL_KHR
	testing.expect(t, begin_result(&p) == .SUCCESS && end(&p) == .SUBOPTIMAL_KHR)
	fake.present = .SUCCESS
	testing.expect(t, begin_result(&p) == .SUCCESS && end(&p) == .SUCCESS)
	fake.acquire_index, fake.present = 1, .ERROR_OUT_OF_DATE_KHR
	testing.expect(t, begin_result(&p) == .SUCCESS && end(&p) == .ERROR_OUT_OF_DATE_KHR)
	testing.expect(t, fake.wait_sem != first_sem && fake.submit_sem == fake.wait_sem && fake.presented == 1)
	testing.expect_value(t, begin_result(&p), vk.Result.ERROR_INITIALIZATION_FAILED)
	present_done(t, &p, &tr)
	testing.expect_value(t, fake.queue_waits, 1)
	fake = fake_new()
	if !testing.expect_value(t, init_tracked(&p, h, &tr), vk.Result.SUCCESS) do return
	if !testing.expect_value(t, begin_result(&p), vk.Result.SUCCESS) do return
	present_done(t, &p, &tr)
	testing.expect(t, fake.pending_fence == {} && fake.queue_waits == 0)
	steps := 0
	for fail_at := 0; fail_at <= steps; fail_at += 1 {
		fake = fake_new(fail_at)
		fres := init_tracked(&p, h, &tr)
		if fres == .SUCCESS do _, fres = begin(&p)
		if fres == .SUCCESS do fres = end(&p)
		n := fake.step
		if fres != .SUCCESS && fake.acquire_called {
			testing.expect(t, begin_result(&p) == .ERROR_INITIALIZATION_FAILED && fake.step == n)
		}
		present_done(t, &p, &tr)
		testing.expect_value(t, fres, vk.Result.SUCCESS if fail_at == 0 else vk.Result.ERROR_DEVICE_LOST)
		if fail_at == 0 do steps = n
	}
	for n in 1 ..= 4 {
		fake = fake_new()
		failing := Fail_Allocator{mem.tracking_allocator(&tr), n}
		p = {}
		context.allocator = {fail_allocator_proc, &failing}
		ires := init(&p, h, 64, 64)
		context.allocator = mem.tracking_allocator(&tr)
		testing.expectf(t, ires == (vk.Result.ERROR_OUT_OF_HOST_MEMORY if n <= 3 else .SUCCESS), "alloc %d: %v", n, ires)
		testing.expect(t, n > 3 || (fake.live == 0 && p.h.api == nil && len(tr.allocation_map) == 0))
		present_done(t, &p, &tr)
	}
	for c, i in ([?]struct { change: proc(), want: vk.Result, steps: int }{
		{proc() { fake.supported = false }, .ERROR_INITIALIZATION_FAILED, 1},
		{proc() { fake.caps.supportedUsageFlags = {} }, .ERROR_FORMAT_NOT_SUPPORTED, 2},
		{proc() { fake.caps.currentExtent = {0, 64} }, .ERROR_OUT_OF_DATE_KHR, 2},
		{proc() { fake.caps.currentExtent = {64, 0} }, .ERROR_OUT_OF_DATE_KHR, 2},
		{proc() { fake.format_counts = {0, 0} }, .ERROR_FORMAT_NOT_SUPPORTED, 3},
		{proc() { fake.format_counts = {1, 0} }, .ERROR_FORMAT_NOT_SUPPORTED, 4},
		{proc() { fake.caps.supportedCompositeAlpha = {} }, .ERROR_INITIALIZATION_FAILED, 4},
		{proc() { fake.image_counts = {0, 0} }, .ERROR_INITIALIZATION_FAILED, 7},
		{proc() { fake.image_counts = {2, 0} }, .ERROR_INITIALIZATION_FAILED, 8},
	}) {
		fake = fake_new()
		c.change()
		p = {}
		res := init_tracked(&p, h, &tr)
		testing.expectf(t, res == c.want && fake.step == c.steps, "refusal %d: %v (%d)", i, res, fake.step)
		present_done(t, &p, &tr)
	}
	no_lock, no_unlock := h, h
	no_lock.lock, no_unlock.unlock = nil, nil
	for bad in ([?]Handles{no_lock, no_unlock}) {
		fake = fake_new()
		p = {}
		testing.expect(t, init_tracked(&p, bad, &tr) == .ERROR_INITIALIZATION_FAILED && fake.step == 0)
	}
	base := 0
	for c, i in ([?]struct { fmts, imgs: bool, extra: int }{{false, false, 0}, {true, false, 2}, {false, true, 2}}) {
		fake = fake_new()
		fake.formats_incomplete, fake.images_incomplete = c.fmts, c.imgs
		p = {}
		testing.expect_value(t, init_tracked(&p, h, &tr), vk.Result.SUCCESS)
		if i == 0 do base = fake.step
		testing.expectf(t, fake.step == base + c.extra, "retry %d: %d want %d", i, fake.step, base + c.extra)
		present_done(t, &p, &tr)
	}
	h.lock, h.unlock = nil, nil
	fake = fake_new(want_depth = 0)
	if !testing.expect_value(t, init_tracked(&p, h, &tr), vk.Result.SUCCESS) do return
	testing.expect(t, begin_result(&p) == .SUCCESS && end(&p) == .SUCCESS)
	present_done(t, &p, &tr)
	testing.expect_value(t, fake.queue_waits, 1)
	h = fake_handles()
	for c in ([?]struct { limit, want: u32 }{{2, 2}, {0, 3}, {3, 3}}) {
		fake = fake_new()
		fake.caps.maxImageCount = c.limit
		testing.expect_value(t, init_tracked(&p, h, &tr), vk.Result.SUCCESS)
		testing.expect_value(t, fake.swap.minImageCount, c.want)
		present_done(t, &p, &tr)
	}
}
