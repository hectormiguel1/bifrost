package main

import "core:fmt"
import ui "../.."
import "../../desktop"
import "vendor:glfw"
import vk "vendor:vulkan"

Demo :: struct { a, b: Counter }

view :: proc(root: ui.Element, data: rawptr) {
	d := cast(^Demo)data
	panel(root, &d.a, &d.b)
}

// Loop hooks. The window wires GLFW and desktop.frame; tests substitute fakes.
Loop :: struct {
	app:   ^desktop.App,
	model: rawptr,
	user:  rawptr,
	size:  proc(l: ^Loop) -> bool, // drawable has area
	wait:  proc(l: ^Loop, timeout: f64), // 0 polls, negative blocks, positive waits at most timeout
	frame: proc(l: ^Loop) -> vk.Result,
}

RETRY_LIMIT :: 60 // NOT_READY or TIMEOUT frames in a row before giving up, about 1 s
RETRY_DELAY :: 0.016

// Follows desktop.run with three changes: queued updates drain while the window
// has no drawable area, a minimized window blocks instead of polling, and retries are bounded.
pump :: proc(l: ^Loop) -> vk.Result {
	app := l.app
	retries := 0
	for !app.ui.close_requested {
		if app.ui.dirty || ui.pending_updates(&app.ui) || len(app.events) != 0 {
			l.wait(l, 0)
		} else {
			l.wait(l, -1)
		}
		if app.ui.close_requested do break
		ui.flush_updates(&app.ui)
		if !l.size(l) {
			// Stay dirty so the restored window draws the drained changes.
			retries = 0
			l.wait(l, -1)
			continue
		}
		if !app.ui.dirty && len(app.events) == 0 do continue
		#partial switch result := l.frame(l); result {
		case .SUCCESS, .SUBOPTIMAL_KHR, .ERROR_OUT_OF_DATE_KHR:
			retries = 0
		case .TIMEOUT, .NOT_READY:
			retries += 1
			if retries > RETRY_LIMIT do return result
			ui.notify(&app.ui) // the frame cleared dirty, so the retry must draw again
			l.wait(l, RETRY_DELAY)
		case:
			return result
		}
	}
	return .SUCCESS
}

window_size :: proc(l: ^Loop) -> bool {
	w, h := glfw.GetFramebufferSize(l.app.window)
	return w > 0 && h > 0
}

window_wait :: proc(l: ^Loop, timeout: f64) {
	switch {
	case timeout == 0: glfw.PollEvents()
	case timeout < 0: glfw.WaitEvents()
	case: glfw.WaitEventsTimeout(timeout)
	}
	if glfw.WindowShouldClose(l.app.window) do l.app.ui.close_requested = true
}

window_frame :: proc(l: ^Loop) -> vk.Result {
	return desktop.frame(l.app, view, l.model)
}

main :: proc() {
	if result := run(); result != .SUCCESS do panic(fmt.tprintf("Frame failed %v", result))
}

run :: proc() -> vk.Result {
	d := Demo{new_counter(), new_counter()}
	d.a.title, d.b.title = "Left", "Right"
	app: desktop.App
	if e := desktop.open(&app, {title = "Bifröst / Widget updates", width = 620, height = 472,
		root = root_style()}); e != .SUCCESS do panic(fmt.tprintf("Window open failed %v", e))
	// Workers hold targets into the UI, so join them before desktop.close destroys it.
	defer {
		join_worker(&d.a.work)
		join_worker(&d.b.work)
		desktop.close(&app)
	}
	loop := Loop{app = &app, model = &d, size = window_size, wait = window_wait, frame = window_frame}
	return pump(&loop)
}
