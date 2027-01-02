package collection

import "core:c"
import "core:fmt"
import ui "../.."
import "../../desktop"
import s "vendor:sdl3"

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
	for !app.ui.close_requested {
		if app.ui.dirty || ui.pending_updates(&app.ui) || app.input_pending {
			_ = desktop.wait(&app, 0)
		} else if len(d.jobs) > 0 {
			_ = desktop.wait(&app, 0.016)
		} else {
			_ = desktop.wait(&app, -1)
		}
		if app.ui.close_requested do break
		free_all(context.temp_allocator)
		poll_jobs(&d, &app.ui)
		ui.flush_updates(&app.ui)
		w, h: c.int
		if !s.GetWindowSizeInPixels(app.window, &w, &h) || w <= 0 || h <= 0 || .MINIMIZED in s.GetWindowFlags(app.window) {
			_ = desktop.wait(&app, -1)
			continue
		}
		if !app.ui.dirty && !app.input_pending do continue
		e := desktop.frame(&app, view_root, &d)
		#partial switch e {
		case .SUCCESS, .SUBOPTIMAL_KHR:
			retries = 0
			drain_retired(&d)
		case .ERROR_OUT_OF_DATE_KHR, .TIMEOUT, .NOT_READY:
			retries += 1
			if retries > 60 do panic(fmt.tprintf("Frame unavailable %v", e))
			ui.notify(&app.ui)
			_ = desktop.wait(&app, 0.016)
		case:
			panic(fmt.tprintf("Frame failed %v", e))
		}
	}
}
