// Opt-in GLFW backend for desktop. SDL3 through package desktop is the default host.
// This package adapts a GLFW window to desktop.Driver and desktop.attach_driver.
package desktop_glfw

import "base:runtime"
import "core:c"
import "core:log"
import g "vendor:glfw"
import vk "vendor:vulkan"
import bifrost "../.."
import desktop ".."
import "../../gpu"
import host_glfw "../../host/glfw"
import "../../present"

// Keep state referenced by root alive until close.
Options :: struct {
	title:         cstring,
	width, height: int,
	hidden:        bool,
	root:          bifrost.Style,
}

// Keep App at a stable address. Call GLFW-facing procedures on the main thread.
App :: struct {
	host:         host_glfw.Host,
	window:       g.WindowHandle,
	app:          desktop.App,
	events:       [dynamic]bifrost.Event,
	callback_ctx: runtime.Context,
	keys:         Key_Map,
}

@(private)
glfw_driver :: proc(w: ^App) -> desktop.Driver {
	return {
		user = w,
		size = proc(user: rawptr) -> (width, height: c.int, extent: vk.Extent2D, ok: bool) {
			app := cast(^App)user
			width, height = g.GetWindowSize(app.window)
			fw, fh := g.GetFramebufferSize(app.window)
			if min(width, height, fw, fh) <= 0 do return
			return width, height, {u32(fw), u32(fh)}, true
		},
		wait = proc(user: rawptr, timeout: f64) {
			app := cast(^App)user
			if timeout == 0 {
				g.PollEvents()
			} else if timeout < 0 {
				g.WaitEvents()
			} else {
				g.WaitEventsTimeout(timeout)
			}
			if app.window != nil && g.WindowShouldClose(app.window) do app.app.ui.close_requested = true
		},
		wake = proc() { g.PostEmptyEvent() },
		drain = proc(user: rawptr) {
			app := cast(^App)user
			for event in app.events do bifrost.dispatch(&app.app.ui, event)
			clear(&app.events)
		},
		pending = proc(user: rawptr) -> bool { return len((cast(^App)user).events) != 0 },
	}
}

// Keep App at a stable address. Call GLFW-facing procedures on the main thread.
open :: proc(w: ^App, options: Options) -> (result: vk.Result) {
	if w == nil || w.window != nil || w.app.driver.size != nil {
		log.warn("desktop_glfw open rejected: nil app or app already open")
		return .ERROR_INITIALIZATION_FAILED
	}
	host_glfw.open(&w.host, options.title, options.width, options.height, !options.hidden) or_return
	result = attach(w, w.host.window, host_glfw.present_handles(&w.host), options.root)
	if result != .SUCCESS {
		log.errorf("desktop_glfw attach failed: %v", result)
		host_glfw.close(&w.host)
	}
	return
}

// Borrow a dedicated GLFW window and the host Vulkan surface and queue. Reserve the
// window user pointer and input callbacks for this app until close. Other renderers
// can use gpu directly.
attach :: proc(
	w: ^App, window: g.WindowHandle, destination: present.Handles,
	root := bifrost.Style{}, images: []vk.DescriptorImageInfo = nil,
) -> vk.Result {
	if w == nil || window == nil || w.window != nil || g.GetWindowUserPointer(window) != nil {
		log.warn("desktop_glfw attach rejected: nil app or window, app already open, or window in use")
		return .ERROR_INITIALIZATION_FAILED
	}
	desktop.attach_driver(&w.app, glfw_driver(w), destination, root, images) or_return
	w.window = window
	w.events = make([dynamic]bifrost.Event, context.allocator)
	w.callback_ctx = context
	connect(w)
	return .SUCCESS
}

// Borrow a dedicated GLFW window and a Vulkan destination through close, and run
// presentation on a render thread. The host keeps its window, surface and device.
// Call pump on the host main thread.
attach_threaded :: proc(
	w: ^App, window: g.WindowHandle, destination: present.Handles,
	root := bifrost.Style{}, images: []vk.DescriptorImageInfo = nil,
	hooks := desktop.Render_Hooks{},
) -> (result: vk.Result) {
	if w == nil || window == nil || w.window != nil || g.GetWindowUserPointer(window) != nil {
		log.warn("desktop_glfw attach_threaded rejected: nil app or window, app already open, or window in use")
		return .ERROR_INITIALIZATION_FAILED
	}
	w.window = window
	w.events = make([dynamic]bifrost.Event, context.allocator)
	w.callback_ctx = context
	result = desktop.attach_driver_threaded(&w.app, glfw_driver(w), destination, root, images, hooks)
	if result != .SUCCESS {
		log.errorf("desktop_glfw attach_threaded failed: %v", result)
		delete(w.events)
		w.events = nil
		w.window = nil
		return
	}
	connect(w)
	return .SUCCESS
}

// Open a GLFW window through host_glfw and run presentation on a render thread.
open_threaded :: proc(w: ^App, options: Options, hooks := desktop.Render_Hooks{}) -> (result: vk.Result) {
	if w == nil || w.window != nil || w.app.driver.size != nil {
		log.warn("desktop_glfw open_threaded rejected: nil app or app already open")
		return .ERROR_INITIALIZATION_FAILED
	}
	host_glfw.open(&w.host, options.title, options.width, options.height, !options.hidden) or_return
	destination := host_glfw.present_handles(&w.host)
	// Safe: close(w) shuts down desktop before closing the host Vulkan table.
	destination.api = (^vk.Device_VTable)(rawptr(destination.api))
	result = attach_threaded(w, w.host.window, destination, options.root, nil, hooks)
	if result != .SUCCESS {
		log.errorf("desktop_glfw attach_threaded failed: %v", result)
		host_glfw.close(&w.host)
	}
	return
}

// Disconnect GLFW callbacks before desktop.close drains input on the render thread stop path.
close :: proc(w: ^App) {
	if w == nil do return
	if w.window != nil do disconnect(w.window)
	desktop.close(&w.app)
	delete(w.events)
	if w.host.glfw_owned do host_glfw.close(&w.host)
	w^ = {}
}

frame :: proc(w: ^App, view: desktop.View, model: rawptr = nil) -> vk.Result {
	if w == nil do return .ERROR_INITIALIZATION_FAILED
	return desktop.frame(&w.app, view, model)
}

publish :: proc(w: ^App, view: desktop.View, model: rawptr = nil) -> vk.Result {
	if w == nil do return .ERROR_INITIALIZATION_FAILED
	return desktop.publish(&w.app, view, model)
}

pump :: proc(w: ^App, view: desktop.View, model: rawptr = nil, timeout: f64 = -1) -> vk.Result {
	if w == nil do return .ERROR_INITIALIZATION_FAILED
	return desktop.pump(&w.app, view, model, timeout)
}

// Borrow this window Vulkan handles. The application retains their lifetime.
handles :: proc(w: ^App) -> gpu.Handles {
	if w == nil do return {}
	return desktop.handles(&w.app)
}

set_image :: proc(w: ^App, index: u32, image: vk.DescriptorImageInfo) -> vk.Result {
	if w == nil do return .ERROR_INITIALIZATION_FAILED
	return desktop.set_image(&w.app, index, image)
}

// Snapshot frame generations on the UI thread.
frame_status :: proc(w: ^App) -> desktop.Frame_Status {
	if w == nil do return {}
	return desktop.frame_status(&w.app)
}

// Demand-driven by default. Call bifrost.notify(root.ui) in view for another frame.
run :: proc(options: Options, view: desktop.View, model: rawptr = nil) -> vk.Result {
	w: App
	open(&w, options) or_return
	defer close(&w)
	for !w.app.ui.close_requested {
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		busy := w.app.ui.dirty || bifrost.pending_updates(&w.app.ui) || len(w.events) != 0
		w.app.driver.wait(w.app.driver.user, 0 if busy else -1)
		if w.app.ui.close_requested do break
		bifrost.flush_updates(&w.app.ui)
		if !w.app.ui.dirty && len(w.events) == 0 do continue
		result := frame(&w, view, model)
		#partial switch result {
		case .SUCCESS, .SUBOPTIMAL_KHR, .ERROR_OUT_OF_DATE_KHR:
		case .TIMEOUT, .NOT_READY:
			w.app.driver.wait(w.app.driver.user, 0.016)
		case:
			log.errorf("desktop_glfw run loop exiting on error: %v", result)
			return result
		}
	}
	log.debug("desktop_glfw run loop exited")
	return .SUCCESS
}

run_threaded :: proc(options: Options, view: desktop.View, model: rawptr = nil, hooks := desktop.Render_Hooks{}) -> vk.Result {
	if view == nil do return .ERROR_INITIALIZATION_FAILED
	w: App
	open_threaded(&w, options, hooks) or_return
	defer close(&w)
	for !w.app.ui.close_requested {
		pump(&w, view, model) or_return
	}
	return .SUCCESS
}

