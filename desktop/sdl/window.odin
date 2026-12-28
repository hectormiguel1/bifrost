// A single-window SDL3 event loop. The application supplies a desktop.View
// and owns its model. SDL owns window management, Bifröst owns presentation.
package sdl

import "base:runtime"
import "core:c"
import s "vendor:sdl3"
import vk "vendor:vulkan"
import desktop ".."
import bf "../.."
import "../../gpu"
import "../../host"
import "../../input"

Options :: struct {
	title:         cstring,
	width, height: int,
	root:          bf.Style,
	decorations:   enum {System, Client},
}

@(private)
Window :: struct {
	handle:  ^s.Window,
	app:     desktop.App,
	view:    desktop.View,
	model:   rawptr,
	style:   bf.Style,
	client:  bool,
	hover, pressed: Control,
	buttons: bit_set[bf.Button],
	keys:    [512]Maybe(input.Key),
	cursors: [s.SystemCursor]^s.Cursor,
	shape:   s.SystemCursor,
}

@(private)
surface :: proc(window: rawptr, instance: vk.Instance, out: ^vk.SurfaceKHR) -> bool {
	return s.Vulkan_CreateSurface(cast(^s.Window)window, instance, nil, out)
}

// Call on the main thread. This loop consumes the SDL event queue.
run :: proc(options: Options, view: desktop.View, model: rawptr = nil) -> vk.Result {
	if view == nil || min(options.width, options.height) <= 0 || max(options.width, options.height) > int(max(c.int)) {
		return .ERROR_INITIALIZATION_FAILED
	}
	if !s.InitSubSystem({.VIDEO}) do return .ERROR_INITIALIZATION_FAILED
	defer s.QuitSubSystem({.VIDEO})

	w := Window{view = view, model = model, style = options.root, client = options.decorations == .Client}
	title := options.title if options.title != nil else ""
	flags := s.WindowFlags{.VULKAN, .RESIZABLE, .HIGH_PIXEL_DENSITY}
	if w.client do flags += {.BORDERLESS}
	win := s.CreateWindow(title, c.int(options.width), c.int(options.height), flags)
	if win == nil do return .ERROR_INITIALIZATION_FAILED
	defer s.DestroyWindow(win)
	w.handle = win
	if w.client {
		w.client = s.SetWindowHitTest(win, hit_test, nil)
		if !w.client && !s.SetWindowBordered(win, true) do return .ERROR_INITIALIZATION_FAILED
		if w.client && !s.SetWindowMinimumSize(win, 176, 72) do return .ERROR_INITIALIZATION_FAILED
	}
	defer {
		reset_cursor(&w)
		for cursor in w.cursors {
			if cursor != nil do s.DestroyCursor(cursor)
		}
	}
	if !s.StartTextInput(win) do return .ERROR_INITIALIZATION_FAILED
	defer _ = s.StopTextInput(win)

	app := &w.app
	count: u32
	ext := s.Vulkan_GetInstanceExtensions(&count)
	if ext == nil do return .ERROR_EXTENSION_NOT_PRESENT
	loader := rawptr(s.Vulkan_GetVkGetInstanceProcAddr())
	host.open_vulkan(&app.host, title, loader, ext[:count], win, surface) or_return
	defer host.close_vulkan(&app.host)
	if !bf.init(&app.ui) do return .ERROR_OUT_OF_HOST_MEMORY
	defer bf.destroy(&app.ui)
	app.ui.updates.wake = proc() {
		ev := s.Event{type = .USER}
		_ = s.PushEvent(&ev)
	}
	app.ui.clipboard = {nil, clipboard_get, clipboard_set}
	app.destination = host.present_handles(&app.host)
	font := &app.ui.font
	app.font_pixels, app.font_width, app.font_height = font.pixels, font.width, font.height
	defer gpu.destroy(&app.renderer)
	defer desktop.graphics_release(&app.graphics)
	return loop(&w)
}

@(private)
loop :: proc(w: ^Window) -> vk.Result {
	ui := &w.app.ui
	retry := false
	for !ui.close_requested {
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		ev: s.Event
		if retry {
			if s.WaitEventTimeout(&ev, 16) do dispatch(w, &ev)
		} else if !ui.dirty && !bf.pending_updates(ui) {
			if !s.WaitEvent(&ev) do return .ERROR_INITIALIZATION_FAILED
			dispatch(w, &ev)
		}
		for !ui.close_requested && s.PollEvent(&ev) do dispatch(w, &ev)
		if ui.close_requested do break
		bf.flush_updates(ui)
		if !retry && !ui.dirty do continue
		retry = false
		width, height, pw, ph: c.int
		if !s.GetWindowSize(w.handle, &width, &height) || !s.GetWindowSizeInPixels(w.handle, &pw, &ph) {
			return .ERROR_INITIALIZATION_FAILED
		}
		if min(width, height, pw, ph) <= 0 || .MINIMIZED in s.GetWindowFlags(w.handle) {
			ui.dirty = false
			continue
		}
		view, model := w.view, w.model
		w.app.root = w.style
		if w.client && .FULLSCREEN not_in s.GetWindowFlags(w.handle) {
			w.app.root = {}
			view, model = build, w
		}
		result := desktop.draw(&w.app, width, height, {u32(pw), u32(ph)}, view, model)
		#partial switch result {
		case .SUCCESS:
		case .TIMEOUT, .NOT_READY, .SUBOPTIMAL_KHR, .ERROR_OUT_OF_DATE_KHR: retry = true
		case: return result
		}
	}
	return .SUCCESS
}
