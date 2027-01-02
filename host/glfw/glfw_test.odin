#+test
#+private file
package host_glfw

import "core:log"
import "core:mem"
import "core:sync"
import "core:testing"
import g "vendor:glfw"
import vk "vendor:vulkan"

BIFROST_WSI :: #config(BIFROST_WSI, false)

glfw_test_mu: sync.Mutex
close_log: [4]int
close_log_n: int

expect_no_leaks :: proc(t: ^testing.T, tr: ^mem.Tracking_Allocator, loc := #caller_location) {
	testing.expect_value(t, len(tr.allocation_map), 0, loc = loc)
	testing.expect_value(t, len(tr.bad_free_array), 0, loc = loc)
}

expect_closes :: proc(t: ^testing.T, n: int, want: [4]int, loc := #caller_location) {
	testing.expect_value(t, close_log_n, n, loc = loc)
	testing.expect_value(t, close_log, want, loc = loc)
}

log_close :: proc "contextless" (v: int) {
	if close_log_n < len(close_log) {
		close_log[close_log_n] = v
		close_log_n += 1
	}
}

fake_wait_idle :: proc "system" (_: vk.Device) -> vk.Result {
	log_close(1)
	return .SUCCESS
}

fake_destroy_device :: proc "system" (_: vk.Device, _: ^vk.AllocationCallbacks) { log_close(2) }
fake_destroy_surface :: proc "system" (_: vk.Instance, _: vk.SurfaceKHR, _: ^vk.AllocationCallbacks) {
	log_close(3)
}
fake_destroy_instance :: proc "system" (_: vk.Instance, _: ^vk.AllocationCallbacks) { log_close(4) }

mock_bare_loader :: proc "system" (_: vk.Instance, name: cstring) -> vk.ProcVoidFunction {
	no_exts :: proc "system" (_: cstring, count: ^u32, _: [^]vk.ExtensionProperties) -> vk.Result {
		count^ = 0
		return .SUCCESS
	}
	fail :: proc "system" (
		_: ^vk.InstanceCreateInfo, _: ^vk.AllocationCallbacks, _: ^vk.Instance,
	) -> vk.Result {
		return .ERROR_INCOMPATIBLE_DRIVER
	}
	switch name {
	case "vkEnumerateInstanceExtensionProperties": return vk.ProcVoidFunction(no_exts)
	case "vkCreateInstance":                       return vk.ProcVoidFunction(fail)
	}
	return nil
}

use_bare_null_glfw :: proc() {
	g.InitHint(g.PLATFORM, g.PLATFORM_NULL)
	g.InitVulkanLoader(mock_bare_loader)
}

restore_glfw_platform :: proc() {
	g.InitVulkanLoader(nil)
	g.InitHint(g.PLATFORM, g.ANY_PLATFORM)
}

@(test)
args_live_close_glfw :: proc(t: ^testing.T) {
	prev_log := context.logger; context.logger = log.nil_logger(); defer context.logger = prev_log
	sync.mutex_guard(&glfw_test_mu)
	tracker: mem.Tracking_Allocator
	mem.tracking_allocator_init(&tracker, context.allocator)
	defer mem.tracking_allocator_destroy(&tracker)
	context.allocator = mem.tracking_allocator(&tracker)
	saved_destroy_device := vk.DestroyDevice
	defer { vk.DestroyDevice = saved_destroy_device }

	h: Host
	testing.expect_value(t, open(nil, "x", 64, 64, false), vk.Result.ERROR_INITIALIZATION_FAILED)
	for bad in ([?][2]int{{0, 64}, {64, -1}}) {
		testing.expect_value(t, open(&h, "x", bad[0], bad[1], false), vk.Result.ERROR_INITIALIZATION_FAILED)
	}
	when size_of(int) == 8 {
		h.family = 7
		for bad in ([?][2]int{{0x80000000, 64}, {64, 0x80000000}}) {
			testing.expect_value(t, open(&h, "x", bad[0], bad[1], false), vk.Result.ERROR_INITIALIZATION_FAILED)
			testing.expect_value(t, h.family, u32(7))
		}
	}
	h.glfw_owned = true
	testing.expect_value(t, open(&h, "x", 64, 64, false), vk.Result.ERROR_INITIALIZATION_FAILED)
	h = {}
	h.instance = vk.Instance(rawptr(uintptr(1)))
	testing.expect_value(t, open(&h, "x", 64, 64, false), vk.Result.ERROR_INITIALIZATION_FAILED)
	testing.expect_value(t, h.instance, vk.Instance(rawptr(uintptr(1))))
	h = Host{window = g.WindowHandle(rawptr(uintptr(3)))}
	testing.expect_value(t, open(&h, "x", 64, 64, false), vk.Result.ERROR_INITIALIZATION_FAILED)
	testing.expect_value(t, h.window, g.WindowHandle(rawptr(uintptr(3))))
	h = {}
	close(nil)
	close(&h)

	close_log, close_log_n = {}, 0
	h = Host{instance = vk.Instance(rawptr(uintptr(1))), destroy_instance = fake_destroy_instance}
	close(&h)
	expect_closes(t, 1, {4, 0, 0, 0})
	close_log, close_log_n = {}, 0
	vk.DestroyDevice = nil
	h = Host{
		instance = vk.Instance(rawptr(uintptr(1))), surface = vk.SurfaceKHR(2),
		destroy_surface = fake_destroy_surface, destroy_instance = fake_destroy_instance,
		device = vk.Device(rawptr(uintptr(3))),
		vtable = {DeviceWaitIdle = fake_wait_idle, DestroyDevice = fake_destroy_device},
	}
	close(&h)
	expect_closes(t, 4, {1, 2, 3, 4})
	testing.expect(t, h == Host{})
	close(&h)
	testing.expect_value(t, close_log_n, 4)
	close_log, close_log_n = {}, 0
	vk.DestroyDevice = fake_destroy_device
	h = Host{device = vk.Device(rawptr(uintptr(5)))}
	close(&h)
	expect_closes(t, 1, {2, 0, 0, 0})

	use_bare_null_glfw()
	defer restore_glfw_platform()
	release_glfw()
	release_glfw()
	testing.expect(t, acquire_glfw())
	testing.expect(t, acquire_glfw())
	testing.expect_value(t, glfw_refs, 2)
	release_glfw()
	testing.expect_value(t, glfw_refs, 1)
	release_glfw()
	testing.expect_value(t, glfw_refs, 0)
	g.InitHint(g.PLATFORM, g.PLATFORM_NULL)
	if !testing.expect(t, bool(g.Init())) do return
	testing.expect(t, acquire_glfw())
	testing.expect(t, acquire_glfw())
	release_glfw()
	release_glfw()
	testing.expect(t, glfw_refs == 0 && g.GetPlatform() == g.PLATFORM_NULL)
	g.Terminate()
	testing.expect(t, acquire_glfw())
	testing.expect_value(t, g.GetPlatform(), g.PLATFORM_NULL)
	release_glfw()

	sg, sc, se := vk.GetInstanceProcAddr, vk.CreateInstance, vk.EnumerateInstanceExtensionProperties
	defer {
		vk.GetInstanceProcAddr, vk.CreateInstance, vk.EnumerateInstanceExtensionProperties = sg, sc, se
	}
	h = {}
	for _ in 0 ..< 2 {
		testing.expect_value(t, open(&h, "x", 64, 64, false), vk.Result.ERROR_EXTENSION_NOT_PRESENT)
		testing.expect(t, h.window == nil && !h.glfw_owned && glfw_refs == 0)
	}
	expect_no_leaks(t, &tracker)
}

when BIFROST_WSI {
	@(test)
	glfw_acquire_release_refcount :: proc(t: ^testing.T) {
		sync.mutex_guard(&glfw_test_mu)
		release_glfw()
		release_glfw()
		for c in ([?]struct{title: cstring, nest: bool}{
			{"bifrost-glfw-zero", false}, {"bifrost-glfw-nested", true},
		}) {
			testing.expect(t, acquire_glfw())
			if c.nest {
				testing.expect(t, acquire_glfw())
				release_glfw()
			}
			h: Host
			res := open(&h, c.title, 64, 64, visible = false)
			testing.expect_value(t, res, vk.Result.SUCCESS)
			if res == .SUCCESS do close(&h)
			release_glfw()
		}
		testing.expect(t, acquire_glfw())
		h: Host
		res := open(&h, "bifrost-glfw-order-a", 64, 64, visible = false)
		if testing.expect(t, res == .SUCCESS) {
			testing.expect(t, h.glfw_owned)
			close(&h)
		}
		release_glfw()
		res = open(&h, "bifrost-glfw-order-b", 64, 64, visible = false)
		if testing.expect(t, res == .SUCCESS) {
			testing.expect(t, acquire_glfw())
			release_glfw()
			close(&h)
		}
		testing.expect(t, acquire_glfw())
		release_glfw()
	}

	@(test)
	wsi_hidden_window_smoke :: proc(t: ^testing.T) {
		sync.mutex_guard(&glfw_test_mu)
		tracker: mem.Tracking_Allocator
		mem.tracking_allocator_init(&tracker, context.allocator)
		defer mem.tracking_allocator_destroy(&tracker)
		context.allocator = mem.tracking_allocator(&tracker)
		h: Host
		res := open(&h, "bifrost-smoke", 64, 64, visible = false)
		testing.expect_value(t, res, vk.Result.SUCCESS)
		if res != .SUCCESS do return
		defer close(&h)
		ok := h.window != nil && h.instance != nil && h.device != nil && h.glfw_owned
		ok &&= h.vtable.CreateSwapchainKHR != nil
		testing.expect(t, ok)
		want := vk.ProcCreateSwapchainKHR(vk.GetInstanceProcAddr(h.instance, "vkCreateSwapchainKHR"))
		testing.expect_value(t, vk.CreateSwapchainKHR, want)
		expect_no_leaks(t, &tracker)
		h2: Host
		if open(&h2, nil, 32, 32, visible = false) == .SUCCESS do close(&h2)
		close(&h)
		testing.expect(t, h.window == nil && h.instance == nil)
		close(&h)
		expect_no_leaks(t, &tracker)
	}
}
