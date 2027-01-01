// Native event loop for standalone applications. Embedded views can import
// bifrost and gpu directly without creating another window.
package desktop

import "base:runtime"
import "core:c"
import "core:log"
import "core:math"
import "core:sync"
import s "vendor:sdl3"
import vk "vendor:vulkan"
import bifrost ".."
import "../gpu"
import "../host"
import "../input"
import "../present"

Decorations :: enum {System, Client}

// Keep state referenced by root alive until close.
Options :: struct {
	title:               cstring,
	width, height:       int,
	hidden:              bool,
	root:                bifrost.Style,
	decorations:         Decorations,
	fullscreen:          bool,
	fullscreen_shortcut: bool,
}

when ODIN_OS != .Linux {
	@(private) Title_Input :: struct {}
}

View :: #type proc(root: bifrost.Element, model: rawptr)

// Borrowed host callbacks. size returns logical units and drawable pixels,
// with ok=false while minimized. wait dispatches input to app.ui, including
// on a zero-time poll, and sets ui.close_requested on quit. wake must be
// safe on any thread and interrupt a blocked wait.
Driver :: struct {
	user:    rawptr,
	size:    proc(user: rawptr) -> (w, h: c.int, extent: vk.Extent2D, ok: bool),
	wait:    proc(user: rawptr, timeout: f64),
	wake:    proc(),
	drain:   proc(user: rawptr),         // optional: flush driver-queued events before frame/publish
	pending: proc(user: rawptr) -> bool, // optional: true when driver has queued events waiting
}

App :: struct {
	host:         host.Host,
	host_owned:   bool,
	window:       ^s.Window,
	window_owned: bool,
	driver:       Driver,
	using graphics: Graphics,
	hud_debug:    Hud_Debug,
	ui:           bifrost.UI,
	root:         bifrost.Style,
	callback_ctx: runtime.Context,
	render:       ^Render, // nil for the synchronous mode
	frame_built:     u64,
	frame_published: u64,
	frame_submitted: u64, // synchronous mode only
	scale:           f32, // zero selects 1
	resize:          proc(app: ^App),
	client, fullscreen_shortcut, native_failed, input_pending, text_input: bool,
	min_scale:       f32,
	view:            View,
	model:           rawptr,
	hover, pressed:  Control,
	title_input:     Title_Input,
	title_press:     Title_Press,
	buttons:         bit_set[bifrost.Button],
	keys:            [512]Maybe(input.Key),
	cursors:         [s.SystemCursor]^s.Cursor,
	shape:           s.SystemCursor,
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
PROP_APP :: "bifrost.desktop.app"

@(private)
has_pending_input :: proc(app: ^App) -> bool {
	return app.input_pending || (app.driver.pending != nil && app.driver.pending(app.driver.user))
}

@(private)
drain_input :: proc(app: ^App) {
	app.input_pending = false
	if app.driver.drain != nil do app.driver.drain(app.driver.user)
}

@(private)
sdl_surface :: proc(window: rawptr, instance: vk.Instance, out: ^vk.SurfaceKHR) -> bool {
	return s.Vulkan_CreateSurface(cast(^s.Window)window, instance, nil, out)
}

@(private)
open_host :: proc(app: ^App) -> vk.Result {
	count: u32
	ext := s.Vulkan_GetInstanceExtensions(&count)
	if ext == nil {
		log.error("SDL Vulkan instance extensions unavailable")
		return .ERROR_EXTENSION_NOT_PRESENT
	}
	loader := rawptr(s.Vulkan_GetVkGetInstanceProcAddr())
	result := host.open_vulkan(&app.host, s.GetWindowTitle(app.window), loader, ext[:count], app.window, sdl_surface)
	if result == .SUCCESS do app.host_owned = true
	return result
}

@(private)
sdl_size :: proc(user: rawptr) -> (w, h: c.int, extent: vk.Extent2D, ok: bool) {
	app := cast(^App)user
	pw, ph: c.int
	if !s.GetWindowSize(app.window, &w, &h) || !s.GetWindowSizeInPixels(app.window, &pw, &ph) {
		log.error("SDL window size query failed")
		app.native_failed = true
		return
	}
	if min(w, h, pw, ph) <= 0 || .MINIMIZED in s.GetWindowFlags(app.window) do return
	w, h = logical_size(w, h, window_scale(app))
	return w, h, {u32(pw), u32(ph)}, true
}

// Reapply the minimum only when the scale changed since the last call.
@(private)
sync_minimum :: proc(app: ^App) -> bool {
	scale := window_scale(app)
	if !app.client || app.window == nil || scale == app.min_scale do return true
	width, height := minimum_size(scale)
	if !s.SetWindowMinimumSize(app.window, width, height) {
		log.errorf("SDL SetWindowMinimumSize(%d, %d) failed for scale=%g", width, height, scale)
		return false
	}
	app.min_scale = scale
	return true
}

@(private)
sdl_wait :: proc(user: rawptr, timeout: f64) {
	app := cast(^App)user
	// Scale may change before pumping or in a resize callback, so sync before blocking.
	if !sync_minimum(app) {
		app.native_failed = true
		return
	}
	ev: s.Event
	// Keep servicing the compositor while close joins the renderer.
	// The application may already have released its input handlers.
	if r := app.render; r != nil && sync.atomic_load(&r.stop) {
		_ = s.WaitEventTimeout(&ev, 5)
		return
	}
	if timeout < 0 {
		if !s.WaitEvent(&ev) {
			log.error("SDL WaitEvent failed")
			app.native_failed = true
			return
		}
		dispatch(app, &ev)
	} else if timeout > 0 {
		ms := i32(min(math.ceil(timeout * 1000), f64(max(i32))))
		if s.WaitEventTimeout(&ev, ms) do dispatch(app, &ev)
	}
	for !app.ui.close_requested && s.PollEvent(&ev) do dispatch(app, &ev)
}

@(private)
sdl_driver :: proc(app: ^App) -> Driver {
	return {user = app, size = sdl_size, wait = sdl_wait, wake = wake}
}

// For window-relative popovers, build this bar in the base layer of the full viewport.
title_bar :: proc(root: bifrost.Element, app: ^App) -> f32 {
	if bar_height(app) == 0 do return 0
	size := root.ui.viewport
	bar := bifrost.div(root, {width = size.w, height = BAR, bg = bifrost.rgb(0x1c2331), direction = .Row, clip = true})
	title := string(s.GetWindowTitle(app.window))
	when ODIN_OS == .Darwin {
		controls(bar, app)
	}
	bifrost.label(bar, title, {
		grow = 1, shrink = 1, height = BAR, padding = bifrost.xy(14, 0),
		font_size = 14, fg = bifrost.rgb(0xe5eaf2), clip = true,
	})
	when ODIN_OS != .Darwin {
		controls(bar, app)
	}
	return BAR
}

bar_height :: proc(app: ^App) -> f32 {
	if app == nil || !app.client || app.window == nil || is_fullscreen(app) do return 0
	return BAR
}

// Query whether SDL reports the window as fullscreen on the main thread.
is_fullscreen :: proc(app: ^App) -> bool {
	return app != nil && app.window != nil && .FULLSCREEN in s.GetWindowFlags(app.window)
}

// Request native desktop fullscreen asynchronously on the main thread.
set_fullscreen :: proc(app: ^App, enabled: bool) -> bool {
	ok := app != nil && app.window != nil && s.SetWindowFullscreen(app.window, enabled)
	log.debugf("SDL fullscreen request: enabled=%v ok=%v", enabled, ok)
	return ok
}

// Flip the fullscreen state reported by SDL; call on the main thread.
toggle_fullscreen :: proc(app: ^App) -> bool {
	return set_fullscreen(app, !is_fullscreen(app))
}

// Wake a waiting main thread from a worker. No window pointer crosses threads.
wake :: proc() {
	ev := s.Event{type = .USER}
	_ = s.PushEvent(&ev)
}

wait :: proc(app: ^App, timeout: f64 = -1) -> bool {
	if !attached(app) || app.driver.wait == nil do return false
	app.native_failed = false
	app.driver.wait(app.driver.user, timeout)
	return !app.native_failed
}

// Keep app at a stable address. Call SDL-facing procedures on the main thread.
// A caller-set scale or resize survives open.
open :: proc(app: ^App, options: Options) -> (result: vk.Result) {
	if app == nil || attached(app) || app.window != nil || min(options.width, options.height) <= 0 || max(options.width, options.height) > int(max(c.int)) {
		log.warnf("desktop open rejected: size=%dx%d", options.width, options.height)
		return .ERROR_INITIALIZATION_FAILED
	}
	log.debugf("desktop open: %dx%d hidden=%v", options.width, options.height, options.hidden)
	scale, resize := app.scale, app.resize
	if !s.InitSubSystem({.VIDEO}) {
		log.error("SDL InitSubSystem(VIDEO) failed")
		return .ERROR_INITIALIZATION_FAILED
	}
	title := options.title if options.title != nil else ""
	flags := s.WindowFlags{.VULKAN, .RESIZABLE, .HIGH_PIXEL_DENSITY}
	if options.decorations == .Client do flags += {.BORDERLESS}
	if options.hidden do flags += {.HIDDEN}
	if options.fullscreen do flags += {.FULLSCREEN}
	win := s.CreateWindow(title, c.int(options.width), c.int(options.height), flags)
	if win == nil {
		log.errorf("SDL CreateWindow failed: %dx%d", options.width, options.height)
		s.QuitSubSystem({.VIDEO})
		return .ERROR_INITIALIZATION_FAILED
	}
	app.window, app.window_owned = win, true
	app.scale, app.resize = scale, resize
	result = attach_sdl(app, win, {}, options.root, nil, options.decorations, options.fullscreen_shortcut)
	if result != .SUCCESS {
		log.errorf("desktop attach failed: %v", result)
		host.close_vulkan(&app.host) // attach rollback already ran when it owned the host
		s.DestroyWindow(win)
		s.QuitSubSystem({.VIDEO})
		app.window, app.window_owned = nil, false
	}
	return
}

// Borrow a dedicated SDL window and the host's Vulkan surface and queue, or an
// empty destination to open a Vulkan host on the window. The window property
// PROP_APP rejects a second attach to the same window. Leave presentation to
// this app until close. Other renderers can use gpu directly.
attach :: proc(
	app: ^App, window: ^s.Window, destination: present.Handles,
	root := bifrost.Style{}, images: []vk.DescriptorImageInfo = nil,
	decorations := Decorations.System, fullscreen_shortcut := false,
) -> vk.Result {
	return attach_sdl(app, window, destination, root, images, decorations, fullscreen_shortcut)
}

// Undo only what attach_sdl initialized. The borrowed window and destination stay with the caller.
@(private)
attach_sdl_rollback :: proc(app: ^App, window: ^s.Window, hit_installed: bool, scale: f32, resize: proc(app: ^App), window_owned: bool) {
	when ODIN_OS == .Linux { stop_title(app) }
	if app.host_owned {
		host.close_vulkan(&app.host)
		app.host_owned = false
	}
	if props := s.GetWindowProperties(window); props != 0 && s.GetPointerProperty(props, PROP_APP, nil) == rawptr(app) {
		_ = s.SetPointerProperty(props, PROP_APP, nil)
	}
	if app.text_input {
		_ = s.StopTextInput(window)
		app.text_input = false
	}
	if hit_installed do _ = s.SetWindowHitTest(window, nil, nil)
	reset_cursor(app)
	for &cursor in app.cursors {
		if cursor != nil do s.DestroyCursor(cursor)
		cursor = nil
	}
	app.window, app.client, app.fullscreen_shortcut, app.min_scale = nil, false, false, 0
	app.driver = {}
	app.scale, app.resize, app.window_owned = scale, resize, window_owned
}

@(private)
attach_sdl :: proc(
	app: ^App, window: ^s.Window, destination: present.Handles,
	root: bifrost.Style, images: []vk.DescriptorImageInfo,
	decorations: Decorations, fullscreen_shortcut: bool,
) -> (result: vk.Result) {
	if app == nil || attached(app) || window == nil {
		log.warn("desktop attach rejected: nil app or window, or app already attached")
		return .ERROR_INITIALIZATION_FAILED
	}
	props := s.GetWindowProperties(window)
	if props != 0 && s.GetPointerProperty(props, PROP_APP, nil) != nil {
		log.warn("desktop attach rejected: window already attached to an app")
		return .ERROR_INITIALIZATION_FAILED
	}
	scale, resize, window_owned := app.scale, app.resize, app.window_owned
	app.window = window
	app.client = decorations == .Client
	app.fullscreen_shortcut = fullscreen_shortcut
	hit_installed := false
	defer if result != .SUCCESS do attach_sdl_rollback(app, window, hit_installed, scale, resize, window_owned)
	if app.client {
		app.client = s.SetWindowHitTest(window, hit_test, app)
		hit_installed = app.client
		if !app.client {
			log.warn("SDL hit test unavailable; falling back to system border")
			if !s.SetWindowBordered(window, true) {
				log.error("SDL SetWindowBordered failed")
				return .ERROR_INITIALIZATION_FAILED
			}
		}
		if app.client && !sync_minimum(app) {
			log.error("SDL SetWindowMinimumSize failed")
			return .ERROR_INITIALIZATION_FAILED
		}
	}
	when ODIN_OS == .Linux {
		if app.client && string(s.GetCurrentVideoDriver()) == "wayland" do observe_title(app)
	}
	if !s.StartTextInput(window) {
		log.error("SDL StartTextInput failed")
		return .ERROR_INITIALIZATION_FAILED
	}
	app.text_input = true
	target := destination
	if target == {} {
		open_host(app) or_return
		target = host.present_handles(&app.host)
	}
	attach_driver(app, sdl_driver(app), target, root, images) or_return
	app.ui.clipboard = {nil, clipboard_get, clipboard_set}
	if props != 0 do _ = s.SetPointerProperty(props, PROP_APP, rawptr(app))
	log.debugf("desktop attached: client=%v images=%d", app.client, len(images))
	return .SUCCESS
}

// Borrow a host event driver and Vulkan destination. The driver keeps its window,
// surface and device; call frame or pump on the driver's UI thread.
attach_driver :: proc(
	app: ^App, driver: Driver, destination: present.Handles,
	root := bifrost.Style{}, images: []vk.DescriptorImageInfo = nil,
) -> vk.Result {
	h := destination
	if app == nil || attached(app) || driver.size == nil || h.instance == nil ||
	   h.physical == nil || h.device == nil || h.queue == nil || h.surface == {} ||
	   h.api == nil || (h.lock == nil) != (h.unlock == nil) || h.resolve == nil {
		log.warn("desktop attach_driver rejected: invalid handles or app attached")
		return .ERROR_INITIALIZATION_FAILED
	}
	if !bifrost.init(&app.ui) {
		log.error("desktop attach_driver failed: bifrost.init failed")
		return .ERROR_INITIALIZATION_FAILED
	}
	app.driver = driver
	app.destination, app.images = destination, images
	app.font_pixels, app.font_width, app.font_height = app.ui.font.pixels, app.ui.font.width, app.ui.font.height
	hud_init(app)
	app.root = root
	app.callback_ctx = context
	app.ui.updates.wake = driver.wake
	log.debugf("desktop driver attached: images=%d", len(images))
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
	when ODIN_OS == .Linux { stop_title(app) }
	if app.render != nil do close_threaded(app)
	release_target(app)
	gpu.destroy(&app.renderer)
	bifrost.destroy(&app.ui)
	if app.host_owned do host.close_vulkan(&app.host)
	if app.window != nil {
		window := app.window
		if props := s.GetWindowProperties(window); props != 0 && s.GetPointerProperty(props, PROP_APP, nil) == rawptr(app) {
			_ = s.SetPointerProperty(props, PROP_APP, nil)
		}
		if app.client do _ = s.SetWindowHitTest(window, nil, nil)
		if app.text_input do _ = s.StopTextInput(window)
		reset_cursor(app)
		for &cursor in app.cursors {
			if cursor != nil do s.DestroyCursor(cursor)
			cursor = nil
		}
		if app.window_owned {
			s.DestroyWindow(window)
			s.QuitSubSystem({.VIDEO})
		}
	}
	app^ = {}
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
frame :: proc(app: ^App, view: View, model: rawptr = nil, manual_bar := false) -> (result: vk.Result) {
	if !attached(app) || view == nil {
		log.warn("desktop frame rejected: app not attached or nil view")
		return .ERROR_INITIALIZATION_FAILED
	}
	if app.render != nil do return publish(app, view, model, manual_bar)
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	drain_input(app)
	w, h, extent, ok := app.driver.size(app.driver.user)
	if !ok {
		log.debug("desktop frame skipped: window has zero area")
		app.ui.dirty = false
		return .NOT_READY
	}
	return draw(app, w, h, extent, view, model, manual_bar)
}

// Draw a synchronous frame for a host that owns event dispatch and the
// window. Width and height are logical units, extent is the drawable in pixels.
draw :: proc(app: ^App, w, h: c.int, extent: vk.Extent2D, view: View, model: rawptr, manual_bar := false) -> (result: vk.Result) {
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
	root_style := bifrost.Style{} if app.client else app.root
	hud_hook_rebuilds(app)
	root := bifrost.begin(&app.ui, f32(w), f32(h), root_style, f32(p.extent.height) / f32(h))
	if app.client && !manual_bar {
		app.view, app.model = view, model
		build(root, app)
	} else {
		view(root, model)
	}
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
	if view == nil {
		log.warn("desktop run rejected: nil view")
		return .ERROR_INITIALIZATION_FAILED
	}
	app: App
	open(&app, options) or_return
	defer close(&app)
	retry := false
	for !app.ui.close_requested {
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		busy := app.ui.dirty || bifrost.pending_updates(&app.ui) || has_pending_input(&app)
		wait(&app, 0.016 if retry else (0 if busy else -1))
		if app.native_failed {
			log.error("desktop run failed: native window error")
			return .ERROR_INITIALIZATION_FAILED
		}
		if app.ui.close_requested do break
		bifrost.flush_updates(&app.ui)
		if !retry && !app.ui.dirty && !has_pending_input(&app) do continue
		retry = false
		result := frame(&app, view, model)
		if app.native_failed {
			log.error("desktop run failed: native window error")
			return .ERROR_INITIALIZATION_FAILED
		}
		#partial switch result {
		case .SUCCESS:
		case .NOT_READY:
			if app.ui.dirty do retry = true
		case .TIMEOUT, .SUBOPTIMAL_KHR, .ERROR_OUT_OF_DATE_KHR:
			retry = true
		case:
			log.errorf("desktop run loop exiting on error: %v", result)
			return result
		}
	}
	log.debug("desktop run loop exited")
	return .SUCCESS
}
