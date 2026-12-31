// Native event loop for standalone applications. Embedded views can import
// bifrost and gpu directly without linking GLFW or creating another window.
package desktop

import "base:runtime"
import "core:c"
import "core:log"
import "vendor:glfw"
import vk "vendor:vulkan"
import bifrost ".."
import "../gpu"
import "../host"
import "../present"

// Keep state referenced by root alive until close.
Options :: struct {
	title:         cstring,
	width, height: int,
	hidden:        bool,
	root:          bifrost.Style,
}

View :: #type proc(root: bifrost.Element, model: rawptr)

// Borrowed host callbacks. size returns logical units and drawable pixels,
// with ok=false while minimized. wait dispatches input to app.ui, including
// on a zero-time poll, and sets ui.close_requested on quit. wake must be
// safe on any thread and interrupt a blocked wait.
Driver :: struct {
	user: rawptr,
	size: proc(user: rawptr) -> (w, h: c.int, extent: vk.Extent2D, ok: bool),
	wait: proc(user: rawptr, timeout: f64),
	wake: proc(),
}

App :: struct {
	host:        host.Host,
	window:      glfw.WindowHandle,
	driver:      Driver, // custom hosts have no GLFW window
	using graphics: Graphics,
	ui:          bifrost.UI,
	root:        bifrost.Style,
	events:      [dynamic]bifrost.Event,
	callback_ctx: runtime.Context,
	render:      ^Render, // nil for the synchronous mode
	keys:        Key_Map, // key sent by each held physical key's press
	frame_built:     u64,
	frame_published: u64,
	frame_submitted: u64, // synchronous mode only
}

Frame_Status :: struct {
	built, published, submitted: u64,
}

// Snapshot frame generations on the UI thread. Submitted means queued for presentation, not shown.
frame_status :: proc(app: ^App) -> Frame_Status {
	if app == nil do return {}
	submitted := app.frame_submitted
	if app.render != nil do submitted = render_submitted(app.render)
	return {built = app.frame_built, published = app.frame_published, submitted = submitted}
}

@(private)
attached :: proc(app: ^App) -> bool {
	return app != nil && app.driver.size != nil
}

@(private)
glfw_driver :: proc(app: ^App) -> Driver {
	return {
		user = app,
		size = proc(user: rawptr) -> (w, h: c.int, extent: vk.Extent2D, ok: bool) {
			window := (cast(^App)user).window
			w, h = glfw.GetWindowSize(window)
			fw, fh := glfw.GetFramebufferSize(window)
			if min(w, h, fw, fh) <= 0 do return
			return w, h, {u32(fw), u32(fh)}, true
		},
		wait = proc(user: rawptr, timeout: f64) {
			app := cast(^App)user
			if timeout == 0 {
				glfw.PollEvents()
			} else if timeout < 0 {
				glfw.WaitEvents()
			} else {
				glfw.WaitEventsTimeout(timeout)
			}
			if app.window != nil && glfw.WindowShouldClose(app.window) do app.ui.close_requested = true
		},
		wake = proc() { glfw.PostEmptyEvent() },
	}
}

// Dispatches queued events to the UI in arrival order, then empties the queue.
@(private)
drain :: proc(app: ^App) {
	for event in app.events do bifrost.dispatch(&app.ui, event)
	clear(&app.events)
}

// Keep app at a stable address. Call GLFW-facing procedures on the main thread.
open :: proc(app: ^App, options: Options) -> (result: vk.Result) {
	if app == nil || attached(app) {
		log.warn("desktop open rejected: app is nil or already attached")
		return .ERROR_INITIALIZATION_FAILED
	}
	log.debugf("desktop open: %dx%d hidden=%v", options.width, options.height, options.hidden)
	host.open(&app.host, options.title, options.width, options.height, !options.hidden) or_return
	h := &app.host
	result = attach(app, h.window, host.present_handles(h), options.root)
	if result != .SUCCESS {
		log.errorf("desktop attach failed: %v", result)
		host.close(h)
	}
	return
}

// Borrow a dedicated GLFW window and the host's Vulkan surface and queue.
// Reserve the window user pointer and input callbacks for this app. The host
// loads Vulkan instance procedures and keeps all arguments alive through close.
// Leave presentation to this app until close. Other renderers can use gpu directly.
attach :: proc(
	app: ^App, window: glfw.WindowHandle, destination: present.Handles,
	root := bifrost.Style{}, images: []vk.DescriptorImageInfo = nil,
) -> vk.Result {
	if app == nil || window == nil {
		log.warn("desktop attach rejected: nil app or window")
		return .ERROR_INITIALIZATION_FAILED
	}
	return attach_host(app, window, glfw_driver(app), destination, root, images)
}

@(private)
attach_host :: proc(
	app: ^App, window: glfw.WindowHandle, driver: Driver, destination: present.Handles,
	root: bifrost.Style, images: []vk.DescriptorImageInfo,
) -> vk.Result {
	h := destination
	if app == nil || attached(app) || driver.size == nil || h.instance == nil ||
	   h.physical == nil || h.device == nil || h.queue == nil || h.surface == {} ||
	   h.api == nil || (h.lock == nil) != (h.unlock == nil) ||
	   h.resolve == nil || (window != nil && glfw.GetWindowUserPointer(window) != nil) {
		log.warn("desktop attach_host rejected: invalid handles, app attached, or window user pointer busy")
		return .ERROR_INITIALIZATION_FAILED
	}
	if !bifrost.init(&app.ui) {
		log.error("desktop attach_host failed: bifrost.init failed")
		return .ERROR_INITIALIZATION_FAILED
	}
	app.window, app.driver = window, driver
	app.destination, app.images = destination, images
	app.font_pixels, app.font_width, app.font_height = app.ui.font.pixels, app.ui.font.width, app.ui.font.height
	app.root = root
	app.events = make([dynamic]bifrost.Event, context.allocator)
	app.callback_ctx = context
	app.ui.updates.wake = driver.wake
	if window != nil do connect(app)
	log.debugf("desktop attached: custom_driver=%v images=%d", window == nil, len(images))
	return .SUCCESS
}

@(private)
release_target :: proc(app: ^App) {
	// The presenter waits for pending submissions before freeing the command pool.
	app.ui.quads = nil
	graphics_release(&app.graphics)
}

close :: proc(app: ^App) {
	if !attached(app) do return
	log.debug("desktop closing")
	if app.window != nil do disconnect(app.window)
	if app.render != nil do close_threaded(app)
	release_target(app)
	gpu.destroy(&app.renderer)
	bifrost.destroy(&app.ui)
	delete(app.events)
	if app.window != nil && app.host.glfw_owned do host.close(&app.host)
	app^ = {host = app.host} // a custom host may still need to release its Vulkan objects
}

// Borrow this window's Vulkan handles. The application retains their lifetime.
handles :: proc(app: ^App) -> gpu.Handles {
	if !attached(app) do return {}
	return present.gpu_handles(app.destination)
}

@(private)
target :: proc(app: ^App, extent: vk.Extent2D) -> vk.Result {
	if extent != app.requested do app.ui.quads = nil
	return graphics_target(&app.graphics, extent)
}

// Between frames, replace a sampled view without rebuilding the pipeline.
// Updates the descriptor slice borrowed at attach. On success the previous
// view is no longer used by this app. Other users retire their own work.
set_image :: proc(app: ^App, index: u32, image: vk.DescriptorImageInfo) -> vk.Result {
	if !attached(app) {
		log.warn("desktop set_image rejected: app not attached")
		return .ERROR_INITIALIZATION_FAILED
	}
	graphics_set_image(&app.graphics, index, image) or_return
	bifrost.notify(&app.ui)
	return .SUCCESS
}

// Dispatch one batch against the last tree. A callback that changes what the tree shows
// calls bifrost.invalidate; later events of the batch then only track input. Callbacks
// must guard repeat activation. notify only requests a frame and releases nothing; after
// invalidate and the callback returns, its borrowed state may be freed, otherwise keep it
// alive until the rebuild. The caller controls event pumping.
frame :: proc(app: ^App, view: View, model: rawptr = nil) -> (result: vk.Result) {
	if !attached(app) || view == nil {
		log.warn("desktop frame rejected: app not attached or nil view")
		return .ERROR_INITIALIZATION_FAILED
	}
	if app.render != nil do return publish(app, view, model)
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	drain(app)
	w, h, extent, ok := app.driver.size(app.driver.user)
	if !ok {
		log.debug("desktop frame skipped: window has zero area")
		app.ui.dirty = false
		return .NOT_READY
	}
	return draw(app, w, h, extent, view, model)
}

// Draw a synchronous frame for a host that owns event dispatch and the
// window. Width and height are logical units, extent is the drawable in pixels.
draw :: proc(app: ^App, w, h: c.int, extent: vk.Extent2D, view: View, model: rawptr) -> (result: vk.Result) {
	if app == nil || app.render != nil || view == nil || !app.ui.font.ready {
		log.warn("desktop draw rejected: invalid app state or nil view")
		return .ERROR_INITIALIZATION_FAILED
	}
	if w <= 0 || h <= 0 || extent.width == 0 || extent.height == 0 {
		log.debugf("desktop draw skipped: zero size (%dx%d extent=%dx%d)", w, h, extent.width, extent.height)
		return .NOT_READY
	}
	defer if result == .ERROR_OUT_OF_DATE_KHR {
		log.debug("desktop draw out of date; releasing target")
		release_target(app)
		bifrost.notify(&app.ui)
	}
	target(app, extent) or_return
	p := &app.presenter
	cmd := present.begin(p) or_return
	root := bifrost.begin(&app.ui, f32(w), f32(h), app.root, f32(p.extent.height) / f32(h))
	view(root, model)
	// present.begin waited for the preceding submission to retire.
	output, mapped := gpu.map_stream(&app.renderer, 256)
	if mapped != .SUCCESS {
		log.warnf("gpu.map_stream failed (%v); falling back to CPU quad buffer", mapped)
		// A smaller frame may still fit an existing or smaller stream.
		output = nil
	}
	quads, finished := bifrost.finish_checked(&app.ui, output)
	if !finished {
		log.error("desktop draw failed: UI finish_checked failed")
		result = .ERROR_OUT_OF_HOST_MEMORY
		release_target(app)
		return
	}
	app.frame_built = app.ui.frame_gen
	recorded: bool
	result, recorded = graphics_present(&app.graphics, cmd, f32(w), f32(h), quads, app.ui.font.atlas_gen)
	if !recorded {
		log.errorf("desktop draw failed before present: %v", result)
		app.ui.quads = nil
		return
	}
	app.frame_published = app.ui.frame_gen
	if result == .SUCCESS || result == .SUBOPTIMAL_KHR do app.frame_submitted = app.ui.frame_gen
	#partial switch result {
	case .SUCCESS:
		app.suboptimal = {}
	case .SUBOPTIMAL_KHR:
		if graphics_suboptimal(&app.graphics, extent) {
			bifrost.notify(&app.ui)
		} else {
			result = .SUCCESS // accepted: the frame was presented
		}
	}
	return result
}

// Demand-driven by default. Call bifrost.notify(root.ui) in view for another frame.
run :: proc(options: Options, view: View, model: rawptr = nil) -> vk.Result {
	app: App
	open(&app, options) or_return
	defer close(&app)
	for !app.ui.close_requested {
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		busy := app.ui.dirty || bifrost.pending_updates(&app.ui) || len(app.events) != 0
		app.driver.wait(app.driver.user, 0 if busy else -1)
		if app.ui.close_requested do break
		bifrost.flush_updates(&app.ui)
		if !app.ui.dirty && len(app.events) == 0 do continue
		result := frame(&app, view, model)
		#partial switch result {
		case .SUCCESS, .SUBOPTIMAL_KHR, .ERROR_OUT_OF_DATE_KHR:
		case .TIMEOUT, .NOT_READY:
			app.driver.wait(app.driver.user, 0.016)
		case:
			log.errorf("desktop run loop exiting on error: %v", result)
			return result
		}
	}
	log.debug("desktop run loop exited")
	return .SUCCESS
}
