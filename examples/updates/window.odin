package main

import "core:fmt"
import ui "../.."
import "../../desktop"
import "vendor:glfw"

Demo :: struct { a, b: Counter }

view :: proc(root: ui.Element, data: rawptr) {
	d := cast(^Demo)data
	panel(root, &d.a, &d.b)
}

main :: proc() {
	d := Demo{new_counter(), new_counter()}
	d.a.title, d.b.title = "Left", "Right"
	app: desktop.App
	if e := desktop.open(&app, {title = "Bifröst / Widget updates", width = 620, height = 472,
		root = root_style()}); e != .SUCCESS do panic(fmt.tprintf("Window open failed %v", e))
	defer {
		join_worker(&d.a.work)
		join_worker(&d.b.work)
		desktop.close(&app)
	}
	for !glfw.WindowShouldClose(app.window) && !app.ui.close_requested {
		if app.ui.dirty || ui.pending_updates(&app.ui) || len(app.events) > 0 {
			glfw.PollEvents()
		} else {
			glfw.WaitEvents()
		}
		if !app.ui.dirty && !ui.pending_updates(&app.ui) && len(app.events) == 0 do continue
		e := desktop.frame(&app, view, &d)
		#partial switch e {
		case .SUCCESS, .SUBOPTIMAL_KHR:
		case .ERROR_OUT_OF_DATE_KHR, .TIMEOUT, .NOT_READY:
			continue
		case: panic(fmt.tprintf("Frame failed %v", e))
		}
	}
}
