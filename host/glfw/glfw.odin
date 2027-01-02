package host_glfw

import "core:c"
import "core:log"
import g "vendor:glfw"
import vk "vendor:vulkan"
import host ".."
import "../../present"

Host :: struct {
	using vulkan: host.Host,
	window:       g.WindowHandle,
	glfw_owned:   bool,
}

@(private)
glfw_refs: int

// True when the application had initialized GLFW before the first host ref; the host then never terminates it.
@(private)
glfw_borrowed: bool

// True when h holds no GLFW or Vulkan handle. open and open_vulkan refuse any other Host before they touch it.
@(private)
host_is_empty :: proc(h: ^Host) -> bool {
	return h != nil && !h.glfw_owned && h.window == nil && h.instance == nil && h.device == nil && h.surface == 0
}

// Opens a GLFW window, Vulkan 1.0+ instance, surface, graphics+present device, and device vtable.
open :: proc(h: ^Host, title: cstring, width, height: int, visible := true) -> (res: vk.Result) {
	if !host_is_empty(h) || width <= 0 || height <= 0 || width > 0x7fffffff || height > 0x7fffffff {
		log.warnf("host open rejected: empty=%v size=%dx%d", host_is_empty(h), width, height)
		return .ERROR_INITIALIZATION_FAILED
	}
	h^ = {}
	defer if res != .SUCCESS do close(h)

	if !acquire_glfw() {
		log.error("host open failed: GLFW acquisition failed")
		return .ERROR_INITIALIZATION_FAILED
	}
	h.glfw_owned = true

	if !g.VulkanSupported() {
		log.error("host open failed: GLFW Vulkan unsupported")
		return .ERROR_INCOMPATIBLE_DRIVER
	}

	// Prefer the loader's vkGetInstanceProcAddr directly so the calling convention matches "system".
	gipa := g.GetInstanceProcAddress(nil, "vkGetInstanceProcAddr")
	if gipa == nil do gipa = rawptr(g.GetInstanceProcAddress)
	if gipa == nil {
		log.error("host open failed: vkGetInstanceProcAddr unavailable")
		return .ERROR_INITIALIZATION_FAILED
	}
	g.DefaultWindowHints()
	g.WindowHint(g.CLIENT_API, g.NO_API)
	g.WindowHint(g.VISIBLE, b32(visible))
	win_title := title if title != nil else ""
	h.window = g.CreateWindow(c.int(width), c.int(height), win_title, nil, nil)
	if h.window == nil {
		log.errorf("host open failed: GLFW window creation failed (%dx%d)", width, height)
		return .ERROR_INITIALIZATION_FAILED
	}
	log.debugf("host window opened: %dx%d visible=%v", width, height, visible)

	return host.open_vulkan(
		&h.vulkan,
		win_title,
		gipa,
		g.GetRequiredInstanceExtensions(),
		rawptr(h.window),
		create_surface,
	)
}

@(private)
create_surface :: proc(window: rawptr, instance: vk.Instance, out: ^vk.SurfaceKHR) -> bool {
	if res := g.CreateWindowSurface(instance, g.WindowHandle(window), nil, out); res != .SUCCESS {
		log.errorf("GLFW surface creation failed: %v", res)
		return false
	}
	return true
}

// GLFW has no initialized query. Any call that needs it reports NOT_INITIALIZED.
// The caller's error callback stays silent during the probe. Clears the pending GLFW error.
@(private)
glfw_initialized :: proc() -> bool {
	callback := g.SetErrorCallback(nil)
	defer g.SetErrorCallback(callback)
	_, _ = g.GetError()
	_ = g.GetPrimaryMonitor()
	_, code := g.GetError()
	return code != g.NOT_INITIALIZED
}

// acquire_glfw increments the shared host GLFW refcount and initializes GLFW on the first ref.
// Main thread only. Each successful acquire needs one matching release_glfw.
// Shares the count with open/close; release_glfw with zero refs is a no-op.
// Prefer this over raw glfw.Init: if the application already initialized GLFW, the host leaves it running and the application terminates it.
acquire_glfw :: proc() -> bool {
	if glfw_refs == 0 {
		borrowed := glfw_initialized()
		if !borrowed && !g.Init() {
			log.error("glfw.Init failed")
			return false
		}
		glfw_borrowed = borrowed
		log.debugf("GLFW acquired: borrowed=%v", borrowed)
	}
	glfw_refs += 1
	log.debugf("GLFW refcount=%d", glfw_refs)
	return true
}

// release_glfw decrements the shared host GLFW refcount and terminates GLFW on the last ref, unless the application initialized it.
// Main thread only. Release with zero refs is a no-op.
release_glfw :: proc() {
	if glfw_refs <= 0 do return
	glfw_refs -= 1
	log.debugf("GLFW refcount=%d", glfw_refs)
	if glfw_refs == 0 && !glfw_borrowed {
		g.Terminate()
		log.debug("GLFW terminated")
	}
}

close :: proc(h: ^Host) {
	if h == nil do return
	host.close_vulkan(&h.vulkan)
	if h.window != nil {
		log.debug("destroying host window")
		g.DestroyWindow(h.window)
	}
	if h.glfw_owned do release_glfw()
	h^ = {}
}

present_handles :: proc(h: ^Host) -> present.Handles {
	if h == nil do return {}
	return host.present_handles(&h.vulkan)
}
