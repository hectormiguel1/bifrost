package collection

import "core:fmt"
import ui "../.."
import "../../desktop"
import "vendor:glfw"

view_root :: proc(root: ui.Element, data: rawptr) {
	panel(root, cast(^Demo)data)
}

main :: proc() {
	app: desktop.App
	if e := desktop.open(&app, {
		title = "Bifröst / Stable-ID collection",
		width = 760,
		height = 540,
		root = root_style(),
	}); e != .SUCCESS do panic(fmt.tprintf("Window open failed %v", e))
	d: Demo
	init_demo(&d, &app.ui)
	defer {
		destroy_demo(&d)
		desktop.close(&app)
	}
	retries := 0
	for !glfw.WindowShouldClose(app.window) && !app.ui.close_requested {
		if app.ui.dirty || ui.pending_updates(&app.ui) || len(app.events) > 0 {
			glfw.PollEvents()
		} else if len(d.jobs) > 0 {
			glfw.WaitEventsTimeout(0.016)
		} else {
			glfw.WaitEvents()
		}
		free_all(context.temp_allocator)
		poll_jobs(&d, &app.ui)
		ui.flush_updates(&app.ui)
		w, h := glfw.GetFramebufferSize(app.window)
		if w <= 0 || h <= 0 {
			glfw.WaitEvents()
			continue
		}
		if !app.ui.dirty && len(app.events) == 0 do continue
		e := desktop.frame(&app, view_root, &d)
		#partial switch e {
		case .SUCCESS, .SUBOPTIMAL_KHR:
			retries = 0
			drain_retired(&d)
		case .ERROR_OUT_OF_DATE_KHR, .TIMEOUT, .NOT_READY:
			retries += 1
			if retries > 60 do panic(fmt.tprintf("Frame unavailable %v", e))
			ui.notify(&app.ui)
			glfw.WaitEventsTimeout(0.016)
		case:
			panic(fmt.tprintf("Frame failed %v", e))
		}
	}
}
