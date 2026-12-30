#+build js
package main

import demo "../counter_view"
import "base:runtime"
import "vendor:wgpu"
import ui "../.."
import "../../webgpu"

app_ui: ui.UI
app_upload: webgpu.Quad_Upload
app_device: wgpu.Device
app_queue: wgpu.Queue
app_model: demo.Model
app_ready: bool

@(export)
app_init :: proc "c" (device, queue: u32) -> bool {
	if app_ready do return false
	context = runtime.default_context()
	app_device = wgpu.Device(uintptr(device))
	app_queue = wgpu.Queue(uintptr(queue))
	if app_device == nil || app_queue == nil do return false
	if !ui.init(&app_ui) do return false
	app_model = {}
	app_ready = true
	return true
}

@(export)
app_frame :: proc "c" (width, height, ratio: f32) -> i32 {
	if !app_ready || width <= 0 || height <= 0 do return -1
	context = runtime.default_context()
	free_all(context.temp_allocator)
	root := ui.begin(&app_ui, width, height, {
		align = .Center,
		justify = .Center,
		padding = ui.all(20),
		bg = ui.rgb(0x091321),
	}, ratio)
	demo.view(root, &app_model, "WebGPU  /  WebAssembly")
	quads := ui.finish(&app_ui)
	if !webgpu.upload_quads(app_device, app_queue, &app_upload, quads) do return -1
	return i32(len(quads))
}

@(export)
app_buffer :: proc "c" () -> u32 {
	return u32(uintptr(app_upload.buffer))
}

@(export)
atlas_ptr :: proc "c" () -> uintptr {
	if !app_ready do return 0
	return uintptr(raw_data(app_ui.font.pixels))
}

@(export)
atlas_width :: proc "c" () -> int {
	return app_ui.font.width if app_ready else 0
}

@(export)
atlas_height :: proc "c" () -> int {
	return app_ui.font.height if app_ready else 0
}

@(export)
atlas_generation :: proc "c" () -> u32 {
	return u32(app_ui.font.atlas_gen) if app_ready else 0
}

@(export)
app_event :: proc "c" (kind: i32, x, y: f32) {
	if !app_ready do return
	context = runtime.default_context()
	event: ui.Event
	switch kind {
	case 0: event = {kind = .Move, x = x, y = y}
	case 1: event = {kind = .Down, x = x, y = y}
	case 2: event = {kind = .Up, x = x, y = y}
	case 3: event = {kind = .Key_Down, key = .Tab}
	case 4: event = {kind = .Key_Down, key = .Enter}
	case 5: event = {kind = .Blur}
	case: return
	}
	ui.dispatch(&app_ui, event)
}

@(export)
app_count :: proc "c" () -> int {
	return app_model.count if app_ready else 0
}

@(export)
app_destroy :: proc "c" () {
	if !app_ready do return
	context = runtime.default_context()
	webgpu.free(&app_upload)
	ui.destroy(&app_ui)
	app_device, app_queue = nil, nil
	app_model, app_ready = {}, false
}

main :: proc() {}
