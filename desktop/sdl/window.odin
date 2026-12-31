// A single-window SDL3 event loop. The application supplies a desktop.View
// and owns its model. SDL owns window management, Bifröst owns presentation.
package sdl

import "base:runtime"
import "core:c"
import "core:log"
import "core:math"
import "core:sync"
import s "vendor:sdl3"
import vk "vendor:vulkan"
import desktop ".."
import bf "../.."
import "../../host"
import "../../input"
import "../../present"

Options :: struct {
	title:               cstring,
	width, height:       int,
	root:                bf.Style,
	decorations:         enum {System, Client},
	hidden:              bool,
	fullscreen:          bool,
	fullscreen_shortcut: bool,
}

when ODIN_OS != .Linux {
	@(private) Title_Input :: struct {}
}

// Keep the window at a stable address from create through destroy. SDL's
// native hit test uses it to match the current logical UI scale.
Window :: struct {
	handle:  ^s.Window,
	app:     ^desktop.App,
	client:  bool,
	scale:   f32, // zero selects 1
	resize:  proc(w: ^Window), // optional: runs on size and fullscreen events before the frame and later input
	host:    host.Host, // empty when borrowing the application's Vulkan handles
	view:    desktop.View,
	model:   rawptr,
	style:   bf.Style,
	hover, pressed: Control,
	title_input: Title_Input,
	title_press: Title_Press,
	buttons: bit_set[bf.Button],
	keys:    [512]Maybe(input.Key),
	cursors: [s.SystemCursor]^s.Cursor,
	shape:               s.SystemCursor,
	fullscreen_shortcut: bool,
	native_failed:       bool,
	min_scale:           f32, // scale last applied to SDL's minimum size
}

@(private)
surface :: proc(window: rawptr, instance: vk.Instance, out: ^vk.SurfaceKHR) -> bool {
	return s.Vulkan_CreateSurface(cast(^s.Window)window, instance, nil, out)
}

// Acquire SDL video and the native window on the main thread. The caller
// may use handle to set up a shared Vulkan surface before calling attach.
create :: proc(w: ^Window, options: Options) -> (result: vk.Result) {
	if w == nil || w.handle != nil || min(options.width, options.height) <= 0 || max(options.width, options.height) > int(max(c.int)) {
		log.warnf("SDL create rejected: size=%dx%d", options.width, options.height)
		return .ERROR_INITIALIZATION_FAILED
	}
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
	w^ = {
		handle = win, style = options.root, scale = w.scale, resize = w.resize,
		fullscreen_shortcut = options.fullscreen_shortcut,
	}
	defer if result != .SUCCESS do destroy(w)
	if options.decorations == .Client {
		w.client = s.SetWindowHitTest(win, hit_test, w)
		if !w.client {
			log.warn("SDL hit test unavailable; falling back to system border")
			if !s.SetWindowBordered(win, true) {
				log.error("SDL SetWindowBordered failed")
				return .ERROR_INITIALIZATION_FAILED
			}
		}
		if w.client && !sync_minimum(w) {
			log.error("SDL SetWindowMinimumSize failed")
			return .ERROR_INITIALIZATION_FAILED
		}
	}
	when ODIN_OS == .Linux {
		if w.client && string(s.GetCurrentVideoDriver()) == "wayland" do observe_title(w)
	}
	if !s.StartTextInput(win) {
		log.error("SDL StartTextInput failed")
		return .ERROR_INITIALIZATION_FAILED
	}
	log.infof("SDL window created: %dx%d decorations=%v hidden=%v fullscreen=%v", options.width, options.height, options.decorations, options.hidden, options.fullscreen)
	return .SUCCESS
}

// Call after desktop.close and after releasing any borrowed Vulkan surface.
destroy :: proc(w: ^Window) {
	if w == nil || w.handle == nil do return
	when ODIN_OS == .Linux { stop_title(w) }
	host.close_vulkan(&w.host)
	_ = s.StopTextInput(w.handle)
	reset_cursor(w)
	for cursor in w.cursors {
		if cursor != nil do s.DestroyCursor(cursor)
	}
	s.DestroyWindow(w.handle)
	s.QuitSubSystem({.VIDEO})
	w^ = {}
	log.debug("SDL window destroyed")
}

@(private)
open_host :: proc(w: ^Window) -> vk.Result {
	count: u32
	ext := s.Vulkan_GetInstanceExtensions(&count)
	if ext == nil {
		log.error("SDL Vulkan instance extensions unavailable")
		return .ERROR_EXTENSION_NOT_PRESENT
	}
	loader := rawptr(s.Vulkan_GetVkGetInstanceProcAddr())
	return host.open_vulkan(&w.host, s.GetWindowTitle(w.handle), loader, ext[:count], w.handle, surface)
}

// Start threaded presentation. An empty destination creates a Vulkan host
// owned by the window. All supplied handles remain owned by the caller.
attach :: proc(w: ^Window, app: ^desktop.App, destination: present.Handles, hooks: desktop.Render_Hooks) -> (result: vk.Result) {
	if w == nil || w.handle == nil || w.app != nil || app == nil {
		log.warn("SDL attach rejected: invalid window or app")
		return .ERROR_INITIALIZATION_FAILED
	}
	target := destination
	if target == {} {
		open_host(w) or_return
		target = host.present_handles(&w.host)
	}
	w.app = app
	defer if result != .SUCCESS {
		w.app = nil
		host.close_vulkan(&w.host)
	}
	driver := desktop.Driver{user = w, size = window_size, wait = wait, wake = wake}
	root := w.style
	if w.client do root = {}
	desktop.attach_driver_threaded(app, driver, target, root, hooks) or_return
	app.ui.clipboard = {nil, clipboard_get, clipboard_set}
	return .SUCCESS
}

// Wake a waiting main thread from a worker. No window pointer crosses threads.
wake :: proc() {
	ev := s.Event{type = .USER}
	_ = s.PushEvent(&ev)
}

// For window-relative popovers, build this bar in the base layer of the full viewport.
title_bar :: proc(root: bf.Element, w: ^Window) -> f32 {
	if bar_height(w) == 0 do return 0
	size := root.ui.viewport
	bar := bf.div(root, {width = size.w, height = BAR, bg = bf.rgb(0x1c2331), direction = .Row, clip = true})
	title := string(s.GetWindowTitle(w.handle))
	when ODIN_OS == .Darwin {
		controls(bar, w)
	}
	bf.label(bar, title, {
		grow = 1, shrink = 1, height = BAR, padding = bf.xy(14, 0),
		font_size = 14, fg = bf.rgb(0xe5eaf2), clip = true,
	})
	when ODIN_OS != .Darwin {
		controls(bar, w)
	}
	return BAR
}

bar_height :: proc(w: ^Window) -> f32 {
	if w == nil || !w.client || w.handle == nil || is_fullscreen(w) do return 0
	return BAR
}

// Query whether SDL reports the window as fullscreen on the main thread.
is_fullscreen :: proc(w: ^Window) -> bool {
	return w != nil && w.handle != nil && .FULLSCREEN in s.GetWindowFlags(w.handle)
}

// Request native desktop fullscreen asynchronously on the main thread.
set_fullscreen :: proc(w: ^Window, enabled: bool) -> bool {
	ok := w != nil && w.handle != nil && s.SetWindowFullscreen(w.handle, enabled)
	log.debugf("SDL fullscreen request: enabled=%v ok=%v", enabled, ok)
	return ok
}

// Flip the fullscreen state reported by SDL; call on the main thread.
toggle_fullscreen :: proc(w: ^Window) -> bool {
	return set_fullscreen(w, !is_fullscreen(w))
}

@(private)
window_size :: proc(user: rawptr) -> (width, height: c.int, extent: vk.Extent2D, ok: bool) {
	w := cast(^Window)user
	pw, ph: c.int
	if !s.GetWindowSize(w.handle, &width, &height) || !s.GetWindowSizeInPixels(w.handle, &pw, &ph) {
		log.error("SDL window size query failed")
		w.native_failed = true
		return
	}
	if min(width, height, pw, ph) <= 0 || .MINIMIZED in s.GetWindowFlags(w.handle) do return
	width, height = logical_size(width, height, window_scale(w))
	return width, height, {u32(pw), u32(ph)}, true
}

// Reapply the minimum only when the scale changed since the last call.
@(private)
sync_minimum :: proc(w: ^Window) -> bool {
	scale := window_scale(w)
	if !w.client || w.handle == nil || scale == w.min_scale do return true
	width, height := minimum_size(scale)
	if !s.SetWindowMinimumSize(w.handle, width, height) {
		log.errorf("SDL SetWindowMinimumSize(%d, %d) failed for scale=%g", width, height, scale)
		return false
	}
	w.min_scale = scale
	return true
}

@(private)
wait :: proc(user: rawptr, timeout: f64) {
	w := cast(^Window)user
	// Scale may change before pumping or in a resize callback, so sync before blocking.
	if !sync_minimum(w) {
		w.native_failed = true
		return
	}
	ev: s.Event
	// Keep servicing the compositor while desktop.close joins the renderer.
	// The application may already have released its input handlers.
	if r := w.app.render; r != nil && sync.atomic_load(&r.stop) {
		_ = s.WaitEventTimeout(&ev, 5)
		return
	}
	if timeout < 0 {
		if !s.WaitEvent(&ev) {
			log.error("SDL WaitEvent failed")
			w.native_failed = true
			return
		}
		dispatch(w, &ev)
	} else if timeout > 0 {
		ms := i32(min(math.ceil(timeout * 1000), f64(max(i32))))
		if s.WaitEventTimeout(&ev, ms) do dispatch(w, &ev)
	}
	for !w.app.ui.close_requested && s.PollEvent(&ev) do dispatch(w, &ev)
}

// Dispatch SDL events and publish a frame when needed. Timeout is in seconds.
// A negative timeout waits indefinitely and zero only polls.
// With manual_bar the view gets the window root and calls title_bar itself.
pump :: proc(w: ^Window, view: desktop.View, model: rawptr = nil, timeout: f64 = -1, manual_bar := false) -> vk.Result {
	if w == nil || w.app == nil || view == nil {
		log.warn("SDL pump rejected: invalid window, app, or view")
		return .ERROR_INITIALIZATION_FAILED
	}
	w.view, w.model, w.native_failed = view, model, false
	wrap := w.client && !manual_bar
	result := desktop.pump(w.app, build if wrap else view, w if wrap else model, timeout)
	if w.native_failed {
		log.error("SDL pump failed: native window error")
		return .ERROR_INITIALIZATION_FAILED
	}
	return result
}

// Call on the main thread. This loop consumes the SDL event queue.
run :: proc(options: Options, view: desktop.View, model: rawptr = nil) -> vk.Result {
	if view == nil {
		log.warn("SDL run rejected: nil view")
		return .ERROR_INITIALIZATION_FAILED
	}
	w: Window
	create(&w, options) or_return
	defer destroy(&w)
	open_host(&w) or_return
	app: desktop.App
	if !bf.init(&app.ui) {
		log.error("SDL run failed: bifrost.init failed")
		return .ERROR_OUT_OF_HOST_MEMORY
	}
	app.driver = {user = &w, size = window_size, wait = wait, wake = wake}
	app.destination = host.present_handles(&w.host)
	app.font_pixels, app.font_width, app.font_height = app.ui.font.pixels, app.ui.font.width, app.ui.font.height
	app.ui.updates.wake = wake
	app.ui.clipboard = {nil, clipboard_get, clipboard_set}
	defer desktop.close(&app)
	w.app, w.view, w.model = &app, view, model
	ui := &app.ui
	retry := false
	for !ui.close_requested {
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		timeout := 0.016 if retry else (f64(0) if ui.dirty || bf.pending_updates(ui) else -1)
		wait(&w, timeout)
		if w.native_failed do return .ERROR_INITIALIZATION_FAILED
		if ui.close_requested do break
		bf.flush_updates(ui)
		if !retry && !ui.dirty do continue
		retry = false
		v, m := view, model
		app.root = w.style
		if bar_height(&w) > 0 {
			app.root = {}
			v, m = build, &w
		}
		result := desktop.frame(&app, v, m)
		if w.native_failed do return .ERROR_INITIALIZATION_FAILED
		#partial switch result {
		case .SUCCESS:
		case .NOT_READY:
			if ui.dirty do retry = true
		case .TIMEOUT, .SUBOPTIMAL_KHR, .ERROR_OUT_OF_DATE_KHR:
			retry = true
		case:
			log.errorf("SDL run loop exiting on error: %v", result)
			return result
		}
	}
	log.debug("SDL run loop exited")
	return .SUCCESS
}
